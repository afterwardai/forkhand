//! Port of `WorkingChanges.swift`: committing chosen lines, discarding, ignoring and stashing.

use std::collections::{HashMap, HashSet};

use serde::{Deserialize, Serialize};

use crate::diff_parser::{DiffLineKind, DiffParser, DiffStatus, FileDiff};
use crate::git_repository::GitRepository;
use crate::models::FileChange;
use crate::process::{CaptureOptions, CommandError, Shell};

type Result<T, E = CommandError> = std::result::Result<T, E>;

/// One changed line of a file's diff: which hunk, and which line within it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LineKey {
    pub hunk: usize,
    pub line: usize,
}

/// What is included in the next commit for one file: all of it, or only the chosen lines.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum FileSelection {
    All,
    Lines(HashSet<LineKey>),
}

pub struct PatchBuilder;

impl PatchBuilder {
    /// Every added or deleted line of the file, in order.
    pub fn changed_keys(file: &FileDiff) -> Vec<LineKey> {
        file.hunks()
            .iter()
            .enumerate()
            .flat_map(|(h, hunk)| {
                hunk.lines.iter().enumerate().filter_map(move |(l, line)| {
                    matches!(line.kind, DiffLineKind::Add | DiffLineKind::Delete).then_some(LineKey { hunk: h, line: l })
                })
            })
            .collect()
    }

    /// A patch that applies only the chosen lines to the file as it is now in the index. A chosen addition is added, a chosen
    /// deletion is removed. An addition that wasn't chosen is left out; a deletion that wasn't chosen becomes an ordinary
    /// unchanged line. Hunks left with no change are dropped.
    pub fn patch(file: &FileDiff, selected: &HashSet<LineKey>) -> Option<String> {
        let mut out: Vec<String> =
            file.text.split('\n').take_while(|l| !l.starts_with("@@")).map(String::from).collect();
        let (mut delta, mut wrote) = (0i64, false);
        for (hi, hunk) in file.hunks().iter().enumerate() {
            let (old_start, _, context) = DiffParser::parse_hunk_header(&hunk.header);
            let mut lines = Vec::new();
            let (mut old_n, mut new_n, mut changed, mut last_kept) = (0i64, 0i64, false, false);
            for (li, l) in hunk.lines.iter().enumerate() {
                let chosen = selected.contains(&LineKey { hunk: hi, line: li });
                match l.kind {
                    DiffLineKind::Context => {
                        lines.push(format!(" {}", l.text));
                        old_n += 1;
                        new_n += 1;
                        last_kept = true;
                    }
                    DiffLineKind::Add => {
                        if chosen {
                            lines.push(format!("+{}", l.text));
                            new_n += 1;
                            changed = true;
                        }
                        last_kept = chosen;
                    }
                    DiffLineKind::Delete => {
                        if chosen {
                            lines.push(format!("-{}", l.text));
                            old_n += 1;
                            changed = true;
                        } else {
                            lines.push(format!(" {}", l.text));
                            old_n += 1;
                            new_n += 1;
                        }
                        last_kept = true;
                    }
                    DiffLineKind::NoNewline => {
                        if last_kept {
                            lines.push("\\ No newline at end of file".into());
                        }
                    }
                }
            }
            if !changed {
                continue;
            }
            let new_start = if old_start == 0 { 1 } else { old_start as i64 + delta };
            let tail = if context.is_empty() { context } else { format!(" {context}") };
            out.push(format!("@@ -{old_start},{old_n} +{new_start},{new_n} @@{tail}"));
            out.append(&mut lines);
            delta += new_n - old_n;
            wrote = true;
        }
        wrote.then(|| out.join("\n") + "\n")
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StashEntry {
    /// `stash@{0}`.
    pub reference: String,
    pub message: String,
    /// "2 hours ago".
    pub when: String,
}

impl FileChange {
    pub fn is_untracked(&self) -> bool {
        self.index == '?' && self.worktree == '?'
    }
}

impl GitRepository {
    async fn has_head(&self) -> bool {
        self.git(&["rev-parse", "--verify", "-q", "HEAD"]).await.is_ok()
    }

    /// The change of one file against the last commit: what a commit of it would contain.
    pub async fn head_diff(&self, path: &str) -> String {
        let against = if self.has_head().await { "HEAD" } else { "--cached" };
        self.git(&["diff", against, "--", path]).await.unwrap_or_default()
    }

    async fn apply_to_index(&self, patch: &str) -> Result<()> {
        let args = ["apply", "--cached", "--recount", "--whitespace=nowarn", "-"];
        let out = Shell::capture("git", &args, &self.url, CaptureOptions::timeout(30).stdin(patch)).await;
        if out.status != 0 {
            return Err(CommandError { command: "git apply --cached".into(), status: out.status, stderr: out.stderr });
        }
        Ok(())
    }

    /// Commits exactly what is selected. The index is rebuilt from the selection first, so anything staged by hand but not
    /// selected stays out. `files` are every changed file; a path not in `selection` is left out.
    pub async fn commit_selected(
        &self,
        message: &str,
        files: &[FileChange],
        selection: &HashMap<String, FileSelection>,
    ) -> Result<()> {
        let everything = !files.is_empty() && files.iter().all(|f| selection.get(&f.path) == Some(&FileSelection::All));
        if self.has_head().await {
            self.git(&["reset", "-q"]).await?;
        } else {
            let _ = self.git(&["rm", "-r", "--cached", "-q", "--ignore-unmatch", "."]).await;
        }
        if everything {
            self.git(&["add", "-A"]).await?;
        } else {
            for f in files {
                match selection.get(&f.path) {
                    None => {}
                    Some(FileSelection::All) => {
                        self.git(&["add", "-A", "--", &f.path]).await?;
                    }
                    Some(FileSelection::Lines(keys)) => {
                        let diff = if f.is_untracked() {
                            let text = std::fs::read_to_string(self.url.join(&f.path)).unwrap_or_default();
                            DiffParser::addition(&f.path, &text)
                        } else {
                            DiffParser::parse(&self.head_diff(&f.path).await).into_iter().next().unwrap_or(FileDiff {
                                path: f.path.clone(),
                                additions: 0,
                                deletions: 0,
                                text: String::new(),
                                status: DiffStatus::Modified,
                                is_binary: false,
                            })
                        };
                        if let Some(patch) = PatchBuilder::patch(&diff, keys) {
                            self.apply_to_index(&patch).await?;
                        }
                    }
                }
            }
        }
        self.git(&["commit", "-m", message]).await.map(drop)
    }

    // Discard, ignore

    /// Throws away local changes to these files. Tracked files go back to the last commit; untracked files are deleted.
    pub async fn discard(&self, files: &[FileChange]) -> Result<()> {
        let head = self.has_head().await;
        for f in files {
            if f.is_untracked() {
                self.git(&["clean", "-fd", "--", &f.path]).await?;
            } else if head {
                self.git(&["restore", "--source=HEAD", "--staged", "--worktree", "--", &f.path]).await?;
            } else {
                self.git(&["rm", "-f", "--cached", "-q", "--", &f.path]).await?;
                let _ = std::fs::remove_file(self.url.join(&f.path));
            }
        }
        Ok(())
    }

    /// Adds a line to .gitignore, creating the file if needed.
    pub fn ignore(&self, pattern: &str) -> std::io::Result<()> {
        let file = self.url.join(".gitignore");
        let mut text = std::fs::read_to_string(&file).unwrap_or_default();
        if text.lines().any(|l| l == pattern) {
            return Ok(());
        }
        if !text.is_empty() && !text.ends_with('\n') {
            text.push('\n');
        }
        text.push_str(pattern);
        text.push('\n');
        std::fs::write(file, text)
    }

    // Stash

    pub async fn stashes(&self) -> Vec<StashEntry> {
        let Ok(out) = self.git(&["stash", "list", "--format=%gd%x1f%s%x1f%cr"]).await else { return Vec::new() };
        out.lines()
            .filter_map(|line| match line.split('\u{1f}').collect::<Vec<_>>()[..] {
                [reference, message, when] => {
                    Some(StashEntry { reference: reference.into(), message: message.into(), when: when.into() })
                }
                _ => None,
            })
            .collect()
    }

    pub async fn stash_all(&self, message: &str) -> Result<()> {
        self.git(&["stash", "push", "--include-untracked", "-m", message]).await.map(drop)
    }

    pub async fn stash_files(&self, reference: &str) -> Vec<String> {
        let args = ["stash", "show", "--include-untracked", "--name-only", reference];
        let mut out = self.git(&args).await.unwrap_or_default();
        if out.is_empty() {
            out = self.git(&["stash", "show", "--name-only", reference]).await.unwrap_or_default();
        }
        out.lines().filter(|l| !l.is_empty()).map(String::from).collect()
    }

    pub async fn stash_pop(&self, reference: &str) -> Result<()> {
        self.git(&["stash", "pop", reference]).await.map(drop)
    }

    pub async fn stash_drop(&self, reference: &str) -> Result<()> {
        self.git(&["stash", "drop", reference]).await.map(drop)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    async fn repo() -> (tempfile::TempDir, GitRepository) {
        let dir = tempfile::tempdir().unwrap();
        let repo = GitRepository::new(dir.path());
        for args in [
            &["init", "-q", "-b", "main"][..],
            &["config", "user.name", "t"],
            &["config", "user.email", "t@t"],
            &["config", "commit.gpgsign", "false"],
            &["config", "core.autocrlf", "false"],
        ] {
            repo.git(args).await.unwrap();
        }
        (dir, repo)
    }

    fn write(dir: &tempfile::TempDir, name: &str, text: &str) {
        std::fs::write(dir.path().join(name), text).unwrap();
    }

    fn read(dir: &tempfile::TempDir, name: &str) -> String {
        std::fs::read_to_string(dir.path().join(name)).unwrap()
    }

    async fn commit_one(repo: &GitRepository) {
        repo.git(&["add", "."]).await.unwrap();
        repo.git(&["commit", "-q", "-m", "one"]).await.unwrap();
    }

    const TEN: &str = "1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n";
    const EDITED: &str = "1\nTWO\n3\n4\n5\n6\n7\n8\nNINE\n10\n"; // two separate edits

    async fn diff_of(repo: &GitRepository, path: &str) -> FileDiff {
        DiffParser::parse(&repo.head_diff(path).await).remove(0)
    }

    fn keys_with(diff: &FileDiff, texts: &[&str]) -> HashSet<LineKey> {
        let hunks = diff.hunks();
        PatchBuilder::changed_keys(diff)
            .into_iter()
            .filter(|k| texts.contains(&hunks[k.hunk].lines[k.line].text.as_str()))
            .collect()
    }

    #[tokio::test]
    async fn patch_keeps_only_selected_lines() {
        let (d, r) = repo().await;
        write(&d, "a.txt", TEN);
        commit_one(&r).await;
        write(&d, "a.txt", EDITED);
        let diff = diff_of(&r, "a.txt").await;
        assert_eq!(PatchBuilder::changed_keys(&diff).len(), 4);
        let patch = PatchBuilder::patch(&diff, &keys_with(&diff, &["2", "TWO"])).unwrap();
        assert!(patch.contains("+TWO"));
        assert!(!patch.contains("+NINE"));
    }

    #[tokio::test]
    async fn commit_only_selected_lines() {
        let (d, r) = repo().await;
        write(&d, "a.txt", TEN);
        commit_one(&r).await;
        write(&d, "a.txt", EDITED);
        let files = r.status().await.unwrap();
        let diff = diff_of(&r, "a.txt").await;
        let selection = HashMap::from([("a.txt".to_string(), FileSelection::Lines(keys_with(&diff, &["2", "TWO"])))]);
        r.commit_selected("partial", &files, &selection).await.unwrap();
        let committed = r.git(&["show", "HEAD:a.txt"]).await.unwrap();
        assert!(committed.contains("TWO"));
        assert!(!committed.contains("NINE"));
        assert_eq!(r.status().await.unwrap().len(), 1); // the other edit is still a change
        assert!(read(&d, "a.txt").contains("NINE"));
    }

    #[tokio::test]
    async fn partial_deletion_and_new_file() {
        let (d, r) = repo().await;
        write(&d, "a.txt", "a\nb\nc\nd\n");
        commit_one(&r).await;
        write(&d, "a.txt", "a\nc\n"); // deletes b and d
        write(&d, "new.txt", "x\ny\nz\n"); // untracked
        let files = r.status().await.unwrap();
        let diff = diff_of(&r, "a.txt").await;
        let new_keys = HashSet::from([LineKey { hunk: 0, line: 0 }, LineKey { hunk: 0, line: 2 }]);
        let selection = HashMap::from([
            ("a.txt".to_string(), FileSelection::Lines(keys_with(&diff, &["b"]))),
            ("new.txt".to_string(), FileSelection::Lines(new_keys)),
        ]);
        r.commit_selected("two", &files, &selection).await.unwrap();
        assert_eq!(r.git(&["show", "HEAD:a.txt"]).await.unwrap(), "a\nc\nd\n");
        assert_eq!(r.git(&["show", "HEAD:new.txt"]).await.unwrap(), "x\nz\n");
    }

    #[tokio::test]
    async fn commit_everything_and_exclude() {
        let (d, r) = repo().await;
        write(&d, "a.txt", "a\n");
        write(&d, "b.txt", "b\n");
        let files = r.status().await.unwrap();
        let selection = HashMap::from([("a.txt".to_string(), FileSelection::All)]);
        r.commit_selected("only a", &files, &selection).await.unwrap();
        assert_eq!(r.git(&["ls-tree", "-r", "--name-only", "HEAD"]).await.unwrap().trim(), "a.txt");
    }

    #[tokio::test]
    async fn discard_ignore_stash() {
        let (d, r) = repo().await;
        write(&d, "a.txt", "a\n");
        commit_one(&r).await;
        write(&d, "a.txt", "changed\n");
        write(&d, "junk.txt", "junk\n");
        r.discard(&r.status().await.unwrap()).await.unwrap();
        assert_eq!(read(&d, "a.txt"), "a\n");
        assert!(!d.path().join("junk.txt").exists());
        r.ignore("*.log").unwrap();
        r.ignore("*.log").unwrap();
        assert_eq!(read(&d, ".gitignore"), "*.log\n");
        write(&d, "a.txt", "stash me\n");
        write(&d, "u.txt", "u\n");
        r.stash_all("wip").await.unwrap();
        let list = r.stashes().await;
        assert_eq!(list.len(), 1);
        assert_eq!(list[0].reference, "stash@{0}");
        assert!(r.stash_files("stash@{0}").await.contains(&"a.txt".to_string()));
        assert!(r.status().await.unwrap().is_empty()); // everything, .gitignore included, is stashed
        r.stash_pop("stash@{0}").await.unwrap();
        assert!(r.stashes().await.is_empty());
        assert_eq!(read(&d, "a.txt"), "stash me\n");
    }
}
