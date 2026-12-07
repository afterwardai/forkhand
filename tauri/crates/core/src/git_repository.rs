//! Port of `GitRepository.swift`. Other modules add methods with their own `impl GitRepository` blocks, built on [`GitRepository::git`].

use std::path::{Path, PathBuf};

use chrono::{DateTime, Utc};

use crate::agent_detector::AgentDetector;
use crate::models::{Branch, Commit, FileChange, Ref, RefKind, Worktree};
use crate::process::{CommandError, Shell};

type Result<T, E = CommandError> = std::result::Result<T, E>;

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct GitRepository {
    pub url: PathBuf,
}

impl GitRepository {
    pub fn new(url: impl Into<PathBuf>) -> Self {
        Self { url: url.into() }
    }

    /// Runs `git` in this repository.
    pub async fn git<S: AsRef<str>>(&self, args: &[S]) -> Result<String> {
        Shell::run("git", args, &self.url).await
    }

    pub async fn root(of: &Path) -> Result<GitRepository> {
        let out = Shell::run("git", &["rev-parse", "--show-toplevel"], of).await?;
        Ok(GitRepository::new(out.trim()))
    }

    // MARK: History

    /// `reference` `None` is every branch; otherwise only the commits reachable from that ref ("HEAD" for the current branch).
    /// The Swift default for `limit` is 1000.
    pub async fn log(&self, limit: usize, reference: Option<&str>) -> Result<Vec<Commit>> {
        // The body is last: it can contain newlines.
        let format = "--format=%H%x1f%P%x1f%an%x1f%ae%x1f%at%x1f%D%x1f%s%x1f%b%x1e";
        let limit = limit.to_string();
        let out = self
            .git(&["log", reference.unwrap_or("--all"), "--date-order", "--decorate=full", "-n", &limit, format])
            .await?;
        Ok(Self::parse_log(&out))
    }

    pub fn parse_log(out: &str) -> Vec<Commit> {
        out.split('\u{1e}')
            .filter_map(|record| {
                let f: Vec<&str> = record.splitn(8, '\u{1f}').collect();
                if f.len() != 7 && f.len() != 8 {
                    return None;
                }
                let hash = f[0].trim();
                if hash.is_empty() {
                    return None;
                }
                let seconds = f[4].parse::<f64>().unwrap_or(0.0);
                Some(Commit {
                    hash: hash.to_string(),
                    parents: f[1].split(' ').filter(|p| !p.is_empty()).map(String::from).collect(),
                    author: f[2].to_string(),
                    email: f[3].to_string(),
                    date: DateTime::<Utc>::from_timestamp(seconds as i64, 0).unwrap_or_default(),
                    subject: f[6].to_string(),
                    refs: Self::parse_refs(f[5]),
                    attribution: AgentDetector::attribution(f[2], f[3], f.get(7).copied().unwrap_or("")),
                })
            })
            .collect()
    }

    pub fn parse_refs(s: &str) -> Vec<Ref> {
        let make = |name: &str, kind, is_current| Some(Ref { name: name.to_string(), kind, is_current });
        s.split(',')
            .filter_map(|raw| {
                let mut t = raw.trim();
                let mut current = false;
                if let Some(rest) = t.strip_prefix("HEAD -> ") {
                    current = true;
                    t = rest;
                }
                if t == "HEAD" {
                    return make("HEAD", RefKind::Head, true);
                }
                if let Some(name) = t.strip_prefix("tag: refs/tags/") {
                    return make(name, RefKind::Tag, false);
                }
                if let Some(name) = t.strip_prefix("refs/heads/") {
                    return make(name, RefKind::Local, current);
                }
                match t.strip_prefix("refs/remotes/") {
                    Some(name) if !name.ends_with("/HEAD") => make(name, RefKind::Remote, false),
                    _ => None,
                }
            })
            .collect()
    }

    // MARK: Branches

    pub async fn branches(&self) -> Result<Vec<Branch>> {
        let out = self
            .git(&["for-each-ref", "--format=%(refname)%1f%(HEAD)%1f%(upstream:short)", "refs/heads", "refs/remotes"])
            .await?;
        Ok(out
            .lines()
            .filter_map(|line| {
                let f: Vec<&str> = line.split('\u{1f}').collect();
                if f.len() != 3 {
                    return None;
                }
                let is_remote = f[0].starts_with("refs/remotes/");
                let name = f[0].strip_prefix(if is_remote { "refs/remotes/" } else { "refs/heads/" }).unwrap_or(f[0]);
                if name.ends_with("/HEAD") {
                    return None;
                }
                Some(Branch {
                    name: name.to_string(),
                    is_remote,
                    is_current: f[1] == "*",
                    upstream: (!f[2].is_empty()).then(|| f[2].to_string()),
                })
            })
            .collect())
    }

    // MARK: Working tree

    pub async fn status(&self) -> Result<Vec<FileChange>> {
        let out = self.git(&["status", "--porcelain=v1", "-z", "--untracked-files=all"]).await?;
        Ok(Self::parse_status(&out))
    }

    fn parse_status(out: &str) -> Vec<FileChange> {
        let mut changes = Vec::new();
        let mut parts = out.split('\0').filter(|p| !p.is_empty());
        while let Some(entry) = parts.next() {
            let mut chars = entry.chars();
            let (Some(x), Some(y), Some(_)) = (chars.next(), chars.next(), chars.next()) else { continue };
            let path = chars.as_str();
            if path.is_empty() {
                continue;
            }
            if x == 'R' || x == 'C' {
                parts.next(); // skip the original path
            }
            changes.push(FileChange { path: path.to_string(), index: x, worktree: y });
        }
        changes
    }

    pub async fn stage(&self, path: &str) -> Result<()> {
        self.git(&["add", "--", path]).await.map(drop)
    }
    pub async fn unstage(&self, path: &str) -> Result<()> {
        self.git(&["restore", "--staged", "--", path]).await.map(drop)
    }
    pub async fn commit(&self, message: &str) -> Result<()> {
        self.git(&["commit", "-m", message]).await.map(drop)
    }
    pub async fn fetch(&self) -> Result<()> {
        self.git(&["fetch", "--all", "--prune"]).await.map(drop)
    }
    /// Fetch, then fast-forward. Deliberately not `git pull`: pull fetches with --update-head-ok, so if any refspec writes into the
    /// checked-out branch, git moves the branch ref first and then dies with "Cannot fast-forward your working tree" when you have
    /// local edits, leaving files out of sync. A plain fetch refuses that case up front, and `merge --ff-only` never half-applies.
    pub async fn pull(&self) -> Result<()> {
        self.git(&["fetch"]).await?;
        self.git(&["merge", "--ff-only", "@{u}"]).await.map(drop)
    }
    pub async fn push(&self) -> Result<()> {
        self.git(&["push"]).await.map(drop)
    }
    pub async fn create_branch(&self, name: &str) -> Result<()> {
        self.git(&["checkout", "-b", name]).await.map(drop)
    }

    /// Commits the current branch is (ahead of, behind) its upstream. `None` without an upstream.
    pub async fn ahead_behind(&self) -> Option<(u32, u32)> {
        let out = self.git(&["rev-list", "--left-right", "--count", "HEAD...@{u}"]).await.ok()?;
        match out.split_whitespace().filter_map(|n| n.parse().ok()).collect::<Vec<u32>>()[..] {
            [ahead, behind] => Some((ahead, behind)),
            _ => None,
        }
    }

    pub async fn checkout(&self, branch: &str) -> Result<()> {
        self.git(&["checkout", branch]).await.map(drop)
    }

    pub async fn diff(&self, path: &str, staged: bool) -> Result<String> {
        let args: &[&str] = if staged { &["diff", "--cached", "--", path] } else { &["diff", "--", path] };
        self.git(args).await
    }

    pub async fn show(&self, hash: &str) -> Result<String> {
        self.git(&["show", "--patch", "-M", "--format=", hash]).await
    }

    // MARK: Worktrees and fetch state

    pub async fn worktrees(&self) -> Vec<Worktree> {
        match self.git(&["worktree", "list", "--porcelain"]).await {
            Ok(out) => Self::parse_worktrees(&out),
            Err(_) => Vec::new(),
        }
    }

    pub fn parse_worktrees(out: &str) -> Vec<Worktree> {
        let mut result: Vec<Worktree> = Vec::new();
        for block in out.split("\n\n") {
            let (mut path, mut head, mut branch, mut locked, mut prunable) = (None, "", None, false, false);
            for line in block.lines() {
                if let Some(p) = line.strip_prefix("worktree ") {
                    path = Some(p);
                } else if let Some(h) = line.strip_prefix("HEAD ") {
                    head = h;
                } else if let Some(b) = line.strip_prefix("branch ") {
                    branch = Some(b.strip_prefix("refs/heads/").unwrap_or(b).to_string());
                } else if line.starts_with("locked") {
                    locked = true;
                } else if line.starts_with("prunable") {
                    prunable = true;
                }
            }
            if let Some(path) = path {
                let is_main = result.is_empty();
                result.push(Worktree {
                    path: path.to_string(),
                    head: head.to_string(),
                    branch,
                    is_main,
                    is_locked: locked,
                    is_prunable: prunable,
                });
            }
        }
        result
    }

    /// When `git fetch` last updated this repository (FETCH_HEAD's modification time).
    pub async fn last_fetch(&self) -> Option<DateTime<Utc>> {
        let out = self.git(&["rev-parse", "--git-common-dir"]).await.ok()?;
        let dir = self.url.join(out.trim());
        let modified = std::fs::metadata(dir.join("FETCH_HEAD")).ok()?.modified().ok()?;
        Some(modified.into())
    }

    /// The URL of `origin`.
    pub async fn remote_slug(&self) -> Option<String> {
        let out = self.git(&["remote", "get-url", "origin"]).await.ok()?;
        Some(out.trim().to_string())
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    #[test]
    fn parses_decorated_log() {
        let raw = "abc\u{1f}def\u{1f}Ann\u{1f}a@x\u{1f}1700000000\u{1f}HEAD -> refs/heads/main, refs/remotes/origin/main, tag: refs/tags/v1\u{1f}Hello, world\u{1e}\n";
        let cs = GitRepository::parse_log(raw);
        assert_eq!(cs.len(), 1);
        assert_eq!(cs[0].subject, "Hello, world");
        assert_eq!(cs[0].parents, ["def"]);
        assert_eq!(cs[0].refs.iter().map(|r| r.kind).collect::<Vec<_>>(), [RefKind::Local, RefKind::Remote, RefKind::Tag]);
        assert!(cs[0].refs[0].is_current);
        assert_eq!(cs[0].date.timestamp(), 1_700_000_000);
    }

    #[test]
    fn log_parser_carries_attribution_from_multiline_body() {
        let record = "abc\u{1f}def\u{1f}Sam\u{1f}t@x\u{1f}1700000000\u{1f}HEAD -> refs/heads/main\u{1f}Subject\u{1f}Body\n\nCo-authored-by: Claude Fable 5.2 <noreply@anthropic.com>\n\u{1e}";
        let c = GitRepository::parse_log(record);
        assert_eq!(c.len(), 1);
        assert_eq!(c[0].attribution.model.as_deref(), Some("Claude Fable 5.2"));
        assert_eq!(c[0].subject, "Subject");
    }

    #[test]
    fn parses_porcelain_worktree_list() {
        let out = "worktree /repo/liquid\nHEAD aaa111\nbranch refs/heads/main\n\n\
                   worktree /repo/liquid/.claude/worktrees/redesign\nHEAD bbb222\nbranch refs/heads/claude/redesign\n\n\
                   worktree /tmp/detached\nHEAD ccc333\ndetached\nlocked\n";
        let w = GitRepository::parse_worktrees(out);
        assert_eq!(w.iter().map(Worktree::name).collect::<Vec<_>>(), ["liquid", "redesign", "detached"]);
        assert!(w[0].is_main);
        assert_eq!(w[1].branch.as_deref(), Some("claude/redesign"));
        assert_eq!(w[2].branch, None);
        assert!(w[2].is_locked);
        assert!(!w[1].is_main);
    }

    #[test]
    fn status_skips_the_original_path_of_a_rename() {
        let s = GitRepository::parse_status("R  new.rs\0old.rs\0 M a b.rs\0?? c\0");
        assert_eq!(s.iter().map(|c| c.path.as_str()).collect::<Vec<_>>(), ["new.rs", "a b.rs", "c"]);
        assert!(s[0].is_staged() && !s[0].is_unstaged());
        assert!(!s[1].is_staged() && s[1].is_unstaged());
        assert!(!s[2].is_staged());
    }

    /// A throwaway repository. main: A (a.txt) -> B (b.txt) -> C (a.txt edited).
    pub(crate) async fn sample_repo() -> (tempfile::TempDir, GitRepository) {
        let dir = tempfile::tempdir().unwrap();
        let repo = GitRepository::new(dir.path());
        for args in [&["init", "-q", "-b", "main"][..], &["config", "user.email", "t@x.io"], &["config", "user.name", "T"], &["config", "commit.gpgsign", "false"]] {
            repo.git(args).await.unwrap();
        }
        for (file, text, message) in [("a.txt", "one\n", "A"), ("b.txt", "b\n", "B"), ("a.txt", "one\ntwo\n", "C")] {
            std::fs::write(dir.path().join(file), text).unwrap();
            repo.git(&["add", "-A"]).await.unwrap();
            repo.commit(message).await.unwrap();
        }
        (dir, repo)
    }

    fn subjects(commits: Vec<Commit>) -> std::collections::BTreeSet<String> {
        commits.into_iter().map(|c| c.subject).collect()
    }

    #[tokio::test]
    async fn log_can_be_limited_to_one_branch() {
        let (dir, repo) = sample_repo().await;
        repo.git(&["checkout", "-q", "-b", "feature", "HEAD~2"]).await.unwrap();
        std::fs::write(dir.path().join("f.txt"), "f\n").unwrap();
        repo.git(&["add", "-A"]).await.unwrap();
        repo.commit("F").await.unwrap();
        let set = |v: &[&str]| v.iter().map(|s| s.to_string()).collect::<std::collections::BTreeSet<_>>();
        assert_eq!(subjects(repo.log(1000, None).await.unwrap()), set(&["A", "B", "C", "F"]));
        assert_eq!(subjects(repo.log(1000, Some("HEAD")).await.unwrap()), set(&["A", "F"]));
        assert_eq!(subjects(repo.log(1000, Some("main")).await.unwrap()), set(&["A", "B", "C"]));
    }

    #[tokio::test]
    async fn reads_a_real_repository() {
        let (dir, repo) = sample_repo().await;
        let root = GitRepository::root(dir.path()).await.unwrap();
        assert_eq!(root.url.canonicalize().unwrap(), dir.path().canonicalize().unwrap());
        let branches = repo.branches().await.unwrap();
        assert_eq!((branches.len(), branches[0].name.as_str(), branches[0].is_current), (1, "main", true));
        std::fs::write(dir.path().join("a.txt"), "changed\n").unwrap();
        assert_eq!(repo.status().await.unwrap().len(), 1);
        assert!(repo.diff("a.txt", false).await.unwrap().contains("+changed"));
        repo.stage("a.txt").await.unwrap();
        assert!(repo.diff("a.txt", true).await.unwrap().contains("+changed"));
        repo.unstage("a.txt").await.unwrap();
        assert!(repo.diff("a.txt", true).await.unwrap().is_empty());
        assert_eq!(repo.worktrees().await.len(), 1);
        assert_eq!(repo.ahead_behind().await, None);
        assert_eq!(repo.remote_slug().await, None);
        assert_eq!(repo.last_fetch().await, None);
    }
}
