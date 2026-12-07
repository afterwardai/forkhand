//! Port of `PullPreview.swift`: what a pull would bring in and what a push would send, worked out before anything changes.

use std::collections::HashSet;

use serde::Serialize;

use crate::activity::{ActivityParser, CommitStat};
use crate::git_repository::GitRepository;
use crate::process::CommandError;

type Result<T, E = CommandError> = std::result::Result<T, E>;

/// What a pull would bring in.
#[derive(Debug, Clone, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PullPreview {
    /// "origin/main".
    pub upstream: String,
    /// Newest first, capped.
    pub commits: Vec<CommitStat>,
    /// How many are incoming in all.
    pub total_commits: usize,
    /// Totals across the whole incoming range.
    pub files: i64,
    pub additions: i64,
    pub deletions: i64,
    /// Local commits the upstream doesn't have.
    pub ahead: usize,
    /// Uncommitted local changes that overlap incoming files.
    pub conflicting_files: Vec<String>,
}

impl PullPreview {
    /// This app only fast-forwards, so any local-only commit blocks a pull.
    pub fn can_fast_forward(&self) -> bool {
        self.ahead == 0
    }
    /// Pulling would be refused (or fail) for one of the reasons above.
    pub fn is_blocked(&self) -> bool {
        !self.can_fast_forward() || !self.conflicting_files.is_empty()
    }
    pub fn hidden_commits(&self) -> usize {
        self.total_commits.saturating_sub(self.commits.len())
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Totals {
    pub files: i64,
    pub additions: i64,
    pub deletions: i64,
}

pub struct PullPreviewBuilder;

impl PullPreviewBuilder {
    /// Sums `git diff --numstat` lines. Binary files ("-") count as a changed file with no lines.
    pub fn totals(numstat: &str) -> Totals {
        let mut t = Totals::default();
        for line in numstat.lines() {
            let p: Vec<&str> = line.splitn(3, '\t').collect();
            if p.len() != 3 {
                continue;
            }
            t.files += 1;
            t.additions += p[0].parse().unwrap_or(0);
            t.deletions += p[1].parse().unwrap_or(0);
        }
        t
    }

    /// Paths that appear both in the incoming change and in the working tree's uncommitted changes.
    pub fn overlap(incoming: &[String], local: &[String]) -> Vec<String> {
        let local: HashSet<&String> = local.iter().collect();
        let mut both: Vec<String> = incoming.iter().filter(|p| local.contains(p)).cloned().collect();
        both.sort();
        both
    }
}

/// What a push would send, worked out before anything leaves this machine.
#[derive(Debug, Clone, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PushPreview {
    pub branch: String,
    /// "origin/main"; `None` when the branch has never been pushed.
    pub upstream: Option<String>,
    /// Where a first push goes.
    pub remote: String,
    /// Newest first, capped.
    pub commits: Vec<CommitStat>,
    pub total_commits: usize,
    pub files: i64,
    pub additions: i64,
    pub deletions: i64,
    /// Commits the remote has that you don't.
    pub behind: usize,
}

impl PushPreview {
    /// The remote moved on, so a plain push is refused until you pull.
    pub fn is_behind(&self) -> bool {
        self.behind > 0
    }
    pub fn is_first_push(&self) -> bool {
        self.upstream.is_none()
    }
    pub fn can_push(&self) -> bool {
        self.total_commits > 0 && !self.is_behind()
    }
    pub fn hidden_commits(&self) -> usize {
        self.total_commits.saturating_sub(self.commits.len())
    }
    /// Where the commits end up, as a branch name to show.
    pub fn target(&self) -> String {
        self.upstream.clone().unwrap_or_else(|| format!("{}/{}", self.remote, self.branch))
    }
}

impl GitRepository {
    /// Updates remote-tracking refs for the current branch's remote only (cheaper than `fetch --all`).
    pub async fn fetch_upstream(&self) -> Result<()> {
        self.git(&["fetch"]).await.map(drop)
    }

    async fn upstream_name(&self) -> Option<String> {
        let out = self.git(&["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"]).await.ok()?;
        Some(out.trim().to_string())
    }

    async fn count(&self, args: &[&str]) -> usize {
        self.git(args).await.ok().and_then(|s| s.trim().parse().ok()).unwrap_or(0)
    }

    /// `None` when the current branch has no upstream. The Swift default for `limit` is 100.
    pub async fn pull_preview(&self, limit: usize) -> Result<Option<PullPreview>> {
        let Some(upstream) = self.upstream_name().await else { return Ok(None) };
        let counts = self.git(&["rev-list", "--left-right", "--count", "HEAD...@{u}"]).await?;
        let counts: Vec<usize> = counts.split_whitespace().filter_map(|n| n.parse().ok()).collect();
        let [ahead, behind] = counts[..] else { return Ok(None) };
        if behind == 0 {
            return Ok(Some(PullPreview { upstream, ahead, ..PullPreview::default() }));
        }

        let limit = limit.to_string();
        let format = format!("--format={}", ActivityParser::LOG_FORMAT);
        let log = ["log", "HEAD..@{u}", "--use-mailmap", "--numstat", "-n", &limit, &format];
        // Three dots: only what upstream added since the merge base.
        let (log, numstat, names, local) = tokio::try_join!(
            self.git(&log),
            self.git(&["diff", "--numstat", "HEAD...@{u}"]),
            self.git(&["diff", "--name-only", "HEAD...@{u}"]),
            self.status(),
        )?;

        let t = PullPreviewBuilder::totals(&numstat);
        let incoming: Vec<String> = names.lines().filter(|l| !l.is_empty()).map(String::from).collect();
        let local: Vec<String> = local.into_iter().map(|c| c.path).collect();
        Ok(Some(PullPreview {
            upstream,
            commits: ActivityParser::parse(&log),
            total_commits: behind,
            files: t.files,
            additions: t.additions,
            deletions: t.deletions,
            ahead,
            conflicting_files: PullPreviewBuilder::overlap(&incoming, &local),
        }))
    }

    /// `None` on a detached HEAD, where there is no branch to push. The Swift default for `limit` is 100.
    pub async fn push_preview(&self, limit: usize) -> Result<Option<PushPreview>> {
        let Ok(name) = self.git(&["symbolic-ref", "--short", "-q", "HEAD"]).await else { return Ok(None) };
        let branch = name.trim().to_string();
        if branch.is_empty() {
            return Ok(None);
        }
        let upstream = self.upstream_name().await;
        // A branch never pushed sends every commit no remote branch already has.
        let range: &[&str] = if upstream.is_none() { &["HEAD", "--not", "--remotes"] } else { &["@{u}..HEAD"] };
        let limit = limit.to_string();
        let format = format!("--format={}", ActivityParser::LOG_FORMAT);
        let mut log = vec!["log"];
        log.extend(range);
        log.extend(["--use-mailmap", "--numstat", "-n", &limit, &format]);
        let mut count = vec!["rev-list", "--count"];
        count.extend(range);
        let (log, count) = tokio::try_join!(self.git(&log), self.git(&count))?;
        let commits = ActivityParser::parse(&log);

        let (behind, totals) = if upstream.is_some() {
            let numstat = self.git(&["diff", "--numstat", "@{u}...HEAD"]).await.unwrap_or_default();
            (self.count(&["rev-list", "--count", "HEAD..@{u}"]).await, PullPreviewBuilder::totals(&numstat))
        } else {
            // With nothing on the remote to compare against, the totals are the commits' own, summed.
            let totals = Totals {
                files: commits.iter().map(|c| c.files).sum(),
                additions: commits.iter().map(|c| c.additions).sum(),
                deletions: commits.iter().map(|c| c.deletions).sum(),
            };
            (0, totals)
        };
        Ok(Some(PushPreview {
            branch,
            upstream,
            remote: "origin".into(),
            commits,
            total_commits: count.trim().parse().unwrap_or(0),
            files: totals.files,
            additions: totals.additions,
            deletions: totals.deletions,
            behind,
        }))
    }

    /// A first push: publishes the branch and links it, so later pushes and pulls know where to go. The Swift default for
    /// `remote` is "origin".
    pub async fn publish(&self, branch: &str, remote: &str) -> Result<()> {
        self.git(&["push", "-u", remote, branch]).await.map(drop)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn totals_count_binaries_as_files_without_lines() {
        let t = PullPreviewBuilder::totals("10\t2\ta.rs\n-\t-\timg.png\n5\t0\tb.md\n");
        assert_eq!(t, Totals { files: 3, additions: 15, deletions: 2 });
    }

    #[test]
    fn overlap_finds_local_changes_that_incoming_touches() {
        let v = |a: &[&str]| a.iter().map(|s| s.to_string()).collect::<Vec<_>>();
        let both = PullPreviewBuilder::overlap(&v(&["b.rs", "a.rs", "c.rs"]), &v(&["a.rs", "z.rs", "c.rs"]));
        assert_eq!(both, ["a.rs", "c.rs"]);
        assert!(PullPreviewBuilder::overlap(&v(&["a.rs"]), &[]).is_empty());
    }

    #[test]
    fn blocked_when_diverged_or_overlapping() {
        let make = |ahead, conflicts: &[&str]| PullPreview {
            upstream: "origin/main".into(),
            total_commits: 3,
            files: 1,
            additions: 1,
            ahead,
            conflicting_files: conflicts.iter().map(|s| s.to_string()).collect(),
            ..PullPreview::default()
        };
        assert!(!make(0, &[]).is_blocked());
        assert!(make(1, &[]).is_blocked());
        assert!(make(0, &["a"]).is_blocked());
        assert!(!make(1, &[]).can_fast_forward());
    }

    #[test]
    fn a_push_preview_says_whether_the_push_can_go() {
        let make = |branch: &str, upstream: Option<&str>, total_commits, behind| PushPreview {
            branch: branch.into(),
            upstream: upstream.map(String::from),
            remote: "origin".into(),
            total_commits,
            behind,
            ..PushPreview::default()
        };
        let ok = make("feat", Some("origin/feat"), 2, 0);
        assert!(ok.can_push() && !ok.is_first_push());
        assert_eq!(ok.target(), "origin/feat");
        let behind = make("feat", Some("origin/feat"), 2, 4);
        assert!(!behind.can_push() && behind.is_behind());
        let first = make("new", None, 1, 0);
        assert!(first.is_first_push() && first.can_push());
        assert_eq!(first.target(), "origin/new");
        assert!(!make("feat", Some("origin/feat"), 0, 0).can_push());
    }

    #[tokio::test]
    async fn previews_against_a_real_remote() {
        let (dir, repo) = crate::git_repository::tests::sample_repo().await;
        assert_eq!(repo.pull_preview(100).await.unwrap(), None); // no upstream
        let first = repo.push_preview(100).await.unwrap().unwrap();
        assert_eq!((first.branch.as_str(), first.is_first_push(), first.total_commits), ("main", true, 3));
        let remote = tempfile::tempdir().unwrap();
        repo.git(&["init", "-q", "--bare", &remote.path().to_string_lossy()]).await.unwrap();
        repo.git(&["remote", "add", "origin", &remote.path().to_string_lossy()]).await.unwrap();
        repo.publish("main", "origin").await.unwrap();
        std::fs::write(dir.path().join("n.txt"), "n\n").unwrap();
        repo.git(&["add", "-A"]).await.unwrap();
        repo.commit("N").await.unwrap();
        let push = repo.push_preview(100).await.unwrap().unwrap();
        assert_eq!((push.target(), push.total_commits, push.files, push.behind), ("origin/main".to_string(), 1, 1, 0));
        let pull = repo.pull_preview(100).await.unwrap().unwrap();
        assert_eq!((pull.ahead, pull.total_commits), (1, 0));
    }
}
