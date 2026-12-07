//! Port of `LocalWork.swift`.

use std::collections::{HashMap, HashSet};
use std::path::Path;

use serde::{Deserialize, Serialize};

use crate::git_repository::GitRepository;
use crate::process::{CaptureOptions, Shell};

/// What this computer has for a pull request's branch that GitHub doesn't: files changed but not committed, and commits
/// not pushed.
#[derive(Debug, Clone, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LocalWork {
    pub branch: String,
    /// Where the branch is checked out, if it is. Only a checked-out branch can have uncommitted changes.
    pub path: Option<String>,
    pub uncommitted: usize,
    pub unpushed: usize,
}

impl LocalWork {
    pub fn is_clean(&self) -> bool {
        self.uncommitted == 0 && self.unpushed == 0
    }

    pub fn uncommitted_text(&self) -> Option<String> {
        let n = self.uncommitted;
        (n > 0).then(|| format!("{n} uncommitted file{}", if n == 1 { "" } else { "s" }))
    }

    pub fn unpushed_text(&self) -> Option<String> {
        let n = self.unpushed;
        (n > 0).then(|| format!("{n} commit{} not pushed", if n == 1 { "" } else { "s" }))
    }

    /// "3 uncommitted files, 2 commits not pushed", or `None` when GitHub has everything.
    pub fn summary(&self) -> Option<String> {
        let parts: Vec<String> = [self.uncommitted_text(), self.unpushed_text()].into_iter().flatten().collect();
        (!parts.is_empty()).then(|| parts.join(", "))
    }
}

/// A branch worth asking git about.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct ScanItem {
    pub branch: String,
    pub path: Option<String>,
    /// Origin has it, so unpushed commits can be counted.
    pub compare: bool,
}

pub struct LocalWorkScan;

impl LocalWorkScan {
    /// The branches worth asking git about: pull request heads that exist here. `remote` holds the branches origin is known
    /// to have.
    pub fn plan(
        heads: &[String],
        local: &HashSet<String>,
        remote: &HashSet<String>,
        worktrees: &HashMap<String, String>,
    ) -> Vec<ScanItem> {
        let mut seen = HashSet::new();
        heads
            .iter()
            .filter(|h| seen.insert(h.as_str()) && (local.contains(*h) || worktrees.contains_key(*h)))
            .map(|h| ScanItem { branch: h.clone(), path: worktrees.get(h).cloned(), compare: remote.contains(h) })
            .collect()
    }

    /// Lines of `git status --porcelain`, one per changed file.
    pub fn changed_count(porcelain: &str) -> usize {
        porcelain.split('\n').filter(|l| !l.trim().is_empty()).count()
    }

    /// Reads the local state of each pull request head. Branches that aren't here are left out.
    pub async fn scan(repo: &Path, heads: &[String]) -> HashMap<String, LocalWork> {
        let (refs, trees) = tokio::join!(
            Shell::capture(
                "git",
                &["for-each-ref", "--format=%(refname)", "refs/heads", "refs/remotes/origin"],
                repo,
                CaptureOptions::timeout(30)
            ),
            Shell::capture("git", &["worktree", "list", "--porcelain"], repo, CaptureOptions::timeout(30)),
        );
        let (mut local, mut remote) = (HashSet::new(), HashSet::new());
        for line in refs.stdout.lines() {
            if let Some(branch) = line.strip_prefix("refs/heads/") {
                local.insert(branch.to_string());
            } else if let Some(branch) = line.strip_prefix("refs/remotes/origin/") {
                remote.insert(branch.to_string());
            }
        }
        let worktrees: HashMap<String, String> = GitRepository::parse_worktrees(&trees.stdout)
            .into_iter()
            .filter(|w| !w.is_prunable)
            .filter_map(|w| Some((w.branch?, w.path)))
            .collect();
        let mut out = HashMap::new();
        for item in Self::plan(heads, &local, &remote, &worktrees) {
            let mut work = LocalWork { branch: item.branch.clone(), path: item.path.clone(), ..Default::default() };
            if item.compare {
                let range = format!("refs/remotes/origin/{0}..refs/heads/{0}", item.branch);
                let n = Shell::capture("git", &["rev-list", "--count", range.as_str()], repo, CaptureOptions::timeout(20)).await;
                work.unpushed = n.stdout.trim().parse().unwrap_or(0);
            }
            if let Some(path) = &item.path {
                let status = Shell::capture("git", &["status", "--porcelain"], Path::new(path), CaptureOptions::timeout(20)).await;
                work.uncommitted = Self::changed_count(&status.stdout);
            }
            out.insert(item.branch, work);
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn set(list: &[&str]) -> HashSet<String> {
        list.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn the_summary_says_what_github_does_not_have() {
        let work = |uncommitted, unpushed| LocalWork { branch: "a".into(), uncommitted, unpushed, ..Default::default() };
        assert_eq!(work(0, 0).summary(), None);
        assert_eq!(work(1, 0).summary().as_deref(), Some("1 uncommitted file"));
        assert_eq!(work(3, 2).summary().as_deref(), Some("3 uncommitted files, 2 commits not pushed"));
    }

    #[test]
    fn only_heads_that_are_here_are_asked_about() {
        assert_eq!(LocalWorkScan::changed_count(" M a.swift\n?? b.swift\n\n"), 2);
        let heads = ["a", "b", "c", "a"].map(String::from);
        let worktrees = HashMap::from([("b".to_string(), "/w/b".to_string())]);
        let plan = LocalWorkScan::plan(&heads, &set(&["a", "b", "main"]), &set(&["a"]), &worktrees);
        assert_eq!(plan.iter().map(|p| p.branch.as_str()).collect::<Vec<_>>(), ["a", "b"]);
        assert_eq!(plan.iter().map(|p| p.compare).collect::<Vec<_>>(), [true, false]);
        assert_eq!(plan.iter().map(|p| p.path.as_deref()).collect::<Vec<_>>(), [None, Some("/w/b")]);
    }
}
