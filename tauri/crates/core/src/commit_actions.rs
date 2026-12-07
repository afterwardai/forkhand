//! Port of `CommitActions.swift`: things you do to a commit from the History list, like GitHub Desktop's commit menu. Each one is a
//! plain git command; the ones that can stop halfway (revert, cherry-pick) are rolled back if they hit a conflict, so a failed
//! attempt leaves the repository as it was.

use serde::{Deserialize, Serialize};

use crate::git_repository::GitRepository;
use crate::process::CommandError;

type Result<T, E = CommandError> = std::result::Result<T, E>;

/// What History shows: every branch, the branch you are on, or one other branch.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum HistoryScope {
    #[default]
    All,
    Current,
    Branch(String),
}

impl HistoryScope {
    pub fn storage(&self) -> &str {
        match self {
            Self::All => "",
            Self::Current => "@current",
            Self::Branch(b) => b,
        }
    }

    pub fn from_storage(storage: &str) -> Self {
        match storage {
            "" => Self::All,
            "@current" => Self::Current,
            b => Self::Branch(b.to_string()),
        }
    }

    /// The ref `git log` starts from; `None` means `--all`.
    pub fn reference(&self) -> Option<&str> {
        match self {
            Self::All => None,
            Self::Current => Some("HEAD"),
            Self::Branch(b) => Some(b),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ResetMode {
    Soft,
    Mixed,
    Hard,
}

impl ResetMode {
    pub const ALL: [ResetMode; 3] = [Self::Soft, Self::Mixed, Self::Hard];

    pub fn raw_value(self) -> &'static str {
        match self {
            Self::Soft => "soft",
            Self::Mixed => "mixed",
            Self::Hard => "hard",
        }
    }

    pub fn title(self) -> &'static str {
        match self {
            Self::Soft => "Soft",
            Self::Mixed => "Mixed",
            Self::Hard => "Hard",
        }
    }

    pub fn explanation(self) -> &'static str {
        match self {
            Self::Soft => "Moves the branch back. The undone commits' changes stay staged.",
            Self::Mixed => "Moves the branch back. The undone commits' changes stay in your files, unstaged.",
            Self::Hard => {
                "Moves the branch back and throws the undone commits' changes away, along with any uncommitted changes."
            }
        }
    }
}

fn has_text(output: Result<String>) -> bool {
    output.is_ok_and(|s| !s.trim().is_empty())
}

impl GitRepository {
    pub async fn head_sha(&self) -> Option<String> {
        self.git(&["rev-parse", "HEAD"]).await.ok().map(|s| s.trim().to_string())
    }

    pub async fn is_dirty(&self) -> bool {
        has_text(self.git(&["status", "--porcelain", "--untracked-files=no"]).await)
    }

    /// Is `sha` part of the current branch's history? Reset only makes sense for those.
    pub async fn is_ancestor_of_head(&self, sha: &str) -> bool {
        self.git(&["merge-base", "--is-ancestor", sha, "HEAD"]).await.is_ok()
    }

    /// Has any remote branch got this commit? Rewriting it then needs a force push.
    pub async fn is_on_remote(&self, sha: &str) -> bool {
        has_text(self.git(&["branch", "-r", "--contains", sha]).await)
    }

    pub async fn commits_ahead_of_target(&self, sha: &str) -> u32 {
        let range = format!("{sha}..HEAD");
        let out = self.git(&["rev-list", "--count", &range]).await.unwrap_or_default();
        out.trim().parse().unwrap_or(0)
    }

    pub async fn full_message(&self, sha: &str) -> String {
        self.git(&["log", "-1", "--format=%B", sha]).await.unwrap_or_default().trim().to_string()
    }

    pub async fn is_valid_branch_name(&self, name: &str) -> bool {
        !name.is_empty() && self.git(&["check-ref-format", "--branch", name]).await.is_ok()
    }

    pub async fn is_valid_tag_name(&self, name: &str) -> bool {
        !name.is_empty() && self.git(&["check-ref-format", &format!("refs/tags/{name}")]).await.is_ok()
    }

    /// Rewrites the message of the latest commit (anything staged goes into it too, as with `git commit --amend`).
    pub async fn amend(&self, message: &str) -> Result<()> {
        self.git(&["commit", "--amend", "-m", message]).await.map(drop)
    }

    pub async fn reset(&self, sha: &str, mode: ResetMode) -> Result<()> {
        self.git(&["reset", &format!("--{}", mode.raw_value()), sha]).await.map(drop)
    }

    pub async fn checkout_detached(&self, sha: &str) -> Result<()> {
        self.git(&["checkout", "--detach", sha]).await.map(drop)
    }

    pub async fn create_branch_at(&self, name: &str, sha: &str, checkout: bool) -> Result<()> {
        let args: &[&str] = if checkout { &["checkout", "-b", name, sha] } else { &["branch", name, sha] };
        self.git(args).await.map(drop)
    }

    /// A message that is not blank makes an annotated tag.
    pub async fn create_tag(&self, name: &str, sha: &str, message: Option<&str>) -> Result<()> {
        match message.filter(|m| !m.trim().is_empty()) {
            Some(m) => self.git(&["tag", "-a", name, "-m", m, sha]).await.map(drop),
            None => self.git(&["tag", name, sha]).await.map(drop),
        }
    }

    async fn parent_count(&self, sha: &str) -> usize {
        let out = self.git(&["rev-list", "--parents", "-n", "1", sha]).await.unwrap_or_default();
        out.split_whitespace().count().saturating_sub(1)
    }

    /// A new commit that undoes `sha`. A merge commit is reverted against its first parent. On a conflict nothing is left half
    /// done.
    pub async fn revert(&self, sha: &str) -> Result<()> {
        let mut args = vec!["revert", "--no-edit"];
        if self.parent_count(sha).await > 1 {
            args.extend(["-m", "1"]);
        }
        args.push(sha);
        match self.git(&args).await {
            Ok(_) => Ok(()),
            Err(e) => Err(self.abort("revert", "REVERT_HEAD", e).await),
        }
    }

    /// Applies `sha` to the current branch as a new commit.
    pub async fn cherry_pick(&self, sha: &str) -> Result<()> {
        let mut args = vec!["cherry-pick"];
        if self.parent_count(sha).await > 1 {
            args.extend(["-m", "1"]);
        }
        args.push(sha);
        match self.git(&args).await {
            Ok(_) => Ok(()),
            Err(e) => Err(self.abort("cherry-pick", "CHERRY_PICK_HEAD", e).await),
        }
    }

    /// If the command stopped on a conflict, roll it back and say so; otherwise return the error as it was.
    async fn abort(&self, op: &str, marker: &str, error: CommandError) -> CommandError {
        if self.git(&["rev-parse", "--verify", "--quiet", marker]).await.is_err() {
            return error;
        }
        let _ = self.git(&[op, "--abort"]).await;
        CommandError {
            command: format!("git {op}"),
            status: 1,
            stderr: format!(
                "It conflicts with the current branch, so nothing was changed. Resolve it by hand in a terminal with `git {op}`."
            ),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::git_repository::tests::sample_repo;

    struct Fixture {
        dir: tempfile::TempDir,
        repo: GitRepository,
        /// A, B, C.
        shas: Vec<String>,
    }

    async fn fixture() -> Fixture {
        let (dir, repo) = sample_repo().await;
        repo.git(&["config", "core.autocrlf", "false"]).await.unwrap();
        let shas = repo.git(&["log", "--format=%H", "--reverse"]).await.unwrap().lines().map(String::from).collect();
        Fixture { dir, repo, shas }
    }

    impl Fixture {
        async fn sh(&self, args: &[&str]) -> String {
            self.repo.git(args).await.unwrap().trim().to_string()
        }
        fn write(&self, name: &str, text: &str) {
            std::fs::write(self.dir.path().join(name), text).unwrap();
        }
        fn read(&self, name: &str) -> String {
            std::fs::read_to_string(self.dir.path().join(name)).unwrap_or_default()
        }
        async fn commit_all(&self, message: &str) {
            self.sh(&["add", "-A"]).await;
            self.sh(&["commit", "-q", "-m", message]).await;
        }
    }

    #[test]
    fn history_scope_round_trips() {
        assert_eq!(HistoryScope::from_storage(HistoryScope::Current.storage()), HistoryScope::Current);
        let branch = HistoryScope::Branch("x/y".into());
        assert_eq!(HistoryScope::from_storage(branch.storage()), branch);
        assert_eq!(HistoryScope::All.reference(), None);
        assert_eq!(HistoryScope::Current.reference(), Some("HEAD"));
    }

    #[tokio::test]
    async fn revert_makes_a_new_commit_that_undoes_the_old_one() {
        let f = fixture().await;
        f.repo.revert(&f.shas[1]).await.unwrap(); // undo B
        assert!(!f.dir.path().join("b.txt").exists());
        assert!(f.sh(&["log", "-1", "--format=%s"]).await.starts_with("Revert \"B\""));
        assert_eq!(f.sh(&["rev-list", "--count", "HEAD"]).await, "4"); // history was added to, not rewritten
    }

    #[tokio::test]
    async fn a_conflicting_revert_is_rolled_back_and_explained() {
        let f = fixture().await;
        f.write("a.txt", "one\nthree\n");
        f.commit_all("D").await; // builds on C, so undoing C conflicts
        let before = f.sh(&["rev-parse", "HEAD"]).await;
        let err = f.repo.revert(&f.shas[2]).await.unwrap_err();
        assert!(err.stderr.contains("nothing was changed"));
        assert_eq!(f.sh(&["rev-parse", "HEAD"]).await, before);
        assert_eq!(f.sh(&["status", "--porcelain"]).await, ""); // no half-finished revert left behind
        assert_eq!(f.read("a.txt"), "one\nthree\n");
    }

    #[tokio::test]
    async fn reset_modes_keep_or_discard_the_undone_work() {
        for (mode, staged, file_has_text) in
            [(ResetMode::Soft, true, true), (ResetMode::Mixed, false, true), (ResetMode::Hard, false, false)]
        {
            let f = fixture().await;
            f.repo.reset(&f.shas[1], mode).await.unwrap();
            assert_eq!(f.sh(&["rev-parse", "HEAD"]).await, f.shas[1]);
            assert_eq!(!f.sh(&["diff", "--cached", "--name-only"]).await.is_empty(), staged);
            assert_eq!(f.read("a.txt").contains("two"), file_has_text);
        }
        assert_eq!(ResetMode::ALL.len(), 3);
    }

    #[tokio::test]
    async fn amend_rewrites_the_latest_message() {
        let f = fixture().await;
        f.repo.amend("C, better worded").await.unwrap();
        assert_eq!(f.sh(&["log", "-1", "--format=%s"]).await, "C, better worded");
        assert_eq!(f.sh(&["rev-list", "--count", "HEAD"]).await, "3");
        assert_eq!(f.repo.full_message("HEAD").await, "C, better worded");
    }

    #[tokio::test]
    async fn cherry_pick_branch_and_tag_and_detached_checkout() {
        let f = fixture().await;
        f.sh(&["checkout", "-q", "-b", "other", &f.shas[0]]).await;
        f.write("o.txt", "o\n");
        f.commit_all("O").await;
        let o = f.sh(&["rev-parse", "HEAD"]).await;
        f.sh(&["checkout", "-q", "main"]).await;
        f.repo.cherry_pick(&o).await.unwrap();
        assert_eq!(f.read("o.txt"), "o\n");
        assert_eq!(f.sh(&["log", "-1", "--format=%s"]).await, "O");

        f.repo.create_branch_at("from-b", &f.shas[1], false).await.unwrap();
        assert_eq!(f.sh(&["rev-parse", "from-b"]).await, f.shas[1]);
        assert_eq!(f.sh(&["branch", "--show-current"]).await, "main"); // not checked out unless asked
        f.repo.create_branch_at("and-go", &f.shas[1], true).await.unwrap();
        assert_eq!(f.sh(&["branch", "--show-current"]).await, "and-go");

        f.repo.create_tag("v1", &f.shas[0], None).await.unwrap();
        f.repo.create_tag("v2", &f.shas[1], Some("second")).await.unwrap();
        assert_eq!(f.sh(&["rev-parse", "v1^{commit}"]).await, f.shas[0]);
        assert_eq!(f.sh(&["cat-file", "-t", "v2"]).await, "tag"); // a message makes an annotated tag
        assert_eq!(f.sh(&["cat-file", "-t", "v1"]).await, "commit");

        f.repo.checkout_detached(&f.shas[0]).await.unwrap();
        assert_eq!(f.sh(&["branch", "--show-current"]).await, "");
        assert_eq!(f.sh(&["rev-parse", "HEAD"]).await, f.shas[0]);
    }

    #[tokio::test]
    async fn questions_about_a_commit() {
        let f = fixture().await;
        assert_eq!(f.repo.head_sha().await, Some(f.shas[2].clone()));
        assert!(f.repo.is_ancestor_of_head(&f.shas[0]).await);
        assert_eq!(f.repo.commits_ahead_of_target(&f.shas[0]).await, 2);
        assert!(!f.repo.is_dirty().await);
        f.write("a.txt", "changed\n");
        assert!(f.repo.is_dirty().await);
        f.sh(&["checkout", "--", "a.txt"]).await;
        f.sh(&["checkout", "-q", "-b", "side", &f.shas[0]]).await;
        f.write("s.txt", "s\n");
        f.commit_all("S").await;
        let side = f.sh(&["rev-parse", "HEAD"]).await;
        f.sh(&["checkout", "-q", "-f", "main"]).await;
        assert!(!f.repo.is_ancestor_of_head(&side).await); // another branch's commit can't be reset to
        assert!(!f.repo.is_on_remote(&f.shas[2]).await); // no remote here
        assert!(f.repo.is_valid_branch_name("feature/x-1").await);
        assert!(!f.repo.is_valid_branch_name("bad name").await);
        assert!(!f.repo.is_valid_branch_name("").await);
        assert!(f.repo.is_valid_tag_name("v1.2.3").await);
        assert!(!f.repo.is_valid_tag_name("a..b").await);
    }
}
