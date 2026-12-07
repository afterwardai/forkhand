//! Port of `Fleet.swift`.
//!
//! Running agents are found with `lsof` and `ps` on macOS, and from the process table (`sysinfo`) on Linux and Windows.

use std::collections::{BTreeSet, HashMap, HashSet};
use std::path::Path;

use chrono::{DateTime, Duration, Utc};
use serde::{Deserialize, Serialize};
use tokio::task::JoinSet;

use crate::activity::GeneratedFiles;
use crate::agent_detector::{AgentDetector, AgentKind};
use crate::git_repository::GitRepository;
use crate::github_client::{GitHubClient, MergedPR};
use crate::models::Worktree;
use crate::process::CommandError;
use crate::session_analysis::looks_windows;

// MARK: Model

/// One worktree, inspected: what is in it, how it relates to the base branch, and which agent (if any) owns it.
#[derive(Debug, Clone, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FleetEntry {
    pub path: String,
    pub name: String,
    pub branch: Option<String>,
    pub head: String,
    pub is_main: bool,
    pub is_locked: bool,
    /// The directory is gone; `git worktree prune` clears it.
    pub is_prunable: bool,
    /// Uncommitted changes.
    pub dirty_files: Vec<String>,
    /// Commits the base doesn't have.
    pub ahead: i64,
    /// Commits on the base this worktree lacks.
    pub behind: i64,
    /// Every commit here is already in the base.
    pub is_merged: bool,
    /// A merged pull request whose head is this worktree's HEAD or a descendant of it: the work landed, even if it was
    /// squashed (which leaves nothing in git's history to find).
    pub pr_landed: Option<i64>,
    pub last_commit: Option<DateTime<Utc>>,
    pub last_subject: String,
    /// Newest of: last commit, newest edited dirty file.
    pub last_activity: Option<DateTime<Utc>>,
    /// Changed against the base, plus uncommitted paths.
    pub changed_files: Vec<String>,
    /// Who owns the worktree: decided by its branch (`claude/…`) or its location (`.claude/worktrees`).
    pub agent: Option<AgentKind>,
    /// A weaker signal: the newest commit has an agent as co-author, whoever owns the worktree.
    pub assisted_by: Option<AgentKind>,
    pub model: Option<String>,
    /// Commits that exist only here. With no upstream, every commit ahead of the base counts.
    pub unpushed: i64,
    /// The branch's remote was deleted, which after a squash-merge is the usual sign the work landed.
    pub upstream_gone: bool,
}

impl FleetEntry {
    /// The same entry, now known to have landed through pull request `number`.
    pub fn landed(&self, number: i64) -> FleetEntry {
        FleetEntry { pr_landed: Some(number), ..self.clone() }
    }

    /// Remote branch deleted, merge unconfirmed: the cases worth asking GitHub about.
    pub fn needs_pr_lookup(&self) -> bool {
        self.upstream_gone && self.pr_landed.is_none() && !self.is_merged && !self.is_main && self.branch.is_some() && self.ahead > 0
    }
}

/// Ordered: the first is the most pressing.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum FleetStatus {
    /// An agent process is working in it right now.
    Running,
    /// Changed in the last 15 minutes.
    Active,
    /// Uncommitted changes, nothing happening.
    Dirty,
    /// Has an open pull request.
    InReview,
    /// Its work landed (commits in the base, a merged PR, or its remote branch was deleted).
    Merged,
    /// Commits that exist nowhere else.
    Unpushed,
    /// Pushed, no PR, untouched for two weeks.
    Stale,
    /// Pushed, no PR yet.
    Pushed,
    Clean,
}

impl FleetStatus {
    pub const ALL: [FleetStatus; 9] = [
        FleetStatus::Running,
        FleetStatus::Active,
        FleetStatus::Dirty,
        FleetStatus::InReview,
        FleetStatus::Merged,
        FleetStatus::Unpushed,
        FleetStatus::Stale,
        FleetStatus::Pushed,
        FleetStatus::Clean,
    ];
}

pub struct Fleet;

impl Fleet {
    pub const ACTIVE_WINDOW: Duration = Duration::minutes(15);
    pub const STALE_AFTER: Duration = Duration::days(14);

    /// `trust_remote_gone` (default false): treat a deleted remote branch as proof of merging. Only sensible when PR data
    /// couldn't be loaded, since new local commits made after the branch was deleted would otherwise look merged.
    pub fn status(e: &FleetEntry, running: bool, has_open_pr: bool, trust_remote_gone: bool, now: DateTime<Utc>) -> FleetStatus {
        if running {
            return FleetStatus::Running;
        }
        if e.last_activity.is_some_and(|t| now - t < Self::ACTIVE_WINDOW) {
            return FleetStatus::Active;
        }
        if !e.dirty_files.is_empty() {
            return FleetStatus::Dirty;
        }
        if has_open_pr {
            return FleetStatus::InReview;
        }
        if !e.is_main && (e.is_merged || e.pr_landed.is_some() || (trust_remote_gone && e.upstream_gone)) {
            return FleetStatus::Merged;
        }
        if e.unpushed > 0 {
            return FleetStatus::Unpushed; // the one state where removing the work's only copy matters
        }
        let idle = e.last_activity.is_some_and(|t| now - t > Self::STALE_AFTER);
        if e.ahead > 0 {
            return if idle { FleetStatus::Stale } else { FleetStatus::Pushed };
        }
        if idle && !e.is_main {
            FleetStatus::Stale
        } else {
            FleetStatus::Clean
        }
    }

    /// Removing is only offered when nothing could be lost: nothing uncommitted, nothing running, nothing unique.
    pub fn is_removable(e: &FleetEntry, status: FleetStatus) -> bool {
        status == FleetStatus::Merged && !e.is_main && !e.is_locked && e.dirty_files.is_empty()
    }
}

/// Several worktrees changing the same file: a merge conflict waiting to happen.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FleetOverlap {
    pub file: String,
    /// Names, sorted.
    pub worktrees: Vec<String>,
    /// At least one of them is running, was just edited, or has uncommitted changes, so a clash is imminent.
    pub is_hot: bool,
}

impl FleetOverlap {
    /// Files changed in two or more *live* worktrees (running, active, dirty, in review or unpushed). Merged, stale and
    /// idle worktrees, the main checkout and generated files are ignored. Hot overlaps come first, then the widest.
    pub fn find(entries: &[FleetEntry], status: impl Fn(&FleetEntry) -> FleetStatus) -> Vec<FleetOverlap> {
        let mut by_file: HashMap<&str, Vec<(&str, bool)>> = HashMap::new();
        for e in entries.iter().filter(|e| !e.is_main && !e.is_prunable) {
            let st = status(e);
            if st > FleetStatus::InReview && st != FleetStatus::Unpushed {
                continue;
            }
            let hot = st <= FleetStatus::Dirty;
            for f in e.changed_files.iter().map(String::as_str).collect::<HashSet<_>>() {
                if !GeneratedFiles::is_generated(f) {
                    by_file.entry(f).or_default().push((&e.name, hot));
                }
            }
        }
        let mut out: Vec<FleetOverlap> = by_file
            .into_iter()
            .filter(|(_, list)| list.len() >= 2)
            .map(|(file, list)| {
                let mut worktrees: Vec<String> = list.iter().map(|(n, _)| n.to_string()).collect();
                worktrees.sort();
                FleetOverlap { file: file.to_string(), worktrees, is_hot: list.iter().any(|(_, hot)| *hot) }
            })
            .collect();
        out.sort_by(|a, b| {
            b.is_hot.cmp(&a.is_hot).then(b.worktrees.len().cmp(&a.worktrees.len())).then_with(|| a.file.cmp(&b.file))
        });
        out
    }
}

// MARK: Running agents

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Running {
    pub kind: AgentKind,
    pub cwd: String,
    pub pid: i64,
}

pub struct AgentProcesses;

impl AgentProcesses {
    /// Agent CLIs working in a directory right now, found from each process's working directory.
    #[cfg(target_os = "macos")]
    pub async fn scan() -> Vec<Running> {
        use crate::process::Shell;
        let home = dirs::home_dir().unwrap_or_else(|| "/".into());
        let (lsof, ps) = tokio::join!(
            Shell::run("lsof", &["-nP", "+c", "0", "-d", "cwd", "-Fpcn"], &home),
            Shell::run("ps", &["-axo", "pid=,command="], &home),
        );
        Self::parse(&lsof.unwrap_or_default(), &ps.unwrap_or_default())
    }

    /// Agent CLIs working in a directory right now, found from each process's working directory.
    ///
    /// Windows only reveals the directory of processes you may open, which covers the ones you started.
    #[cfg(not(target_os = "macos"))]
    pub async fn scan() -> Vec<Running> {
        tokio::task::spawn_blocking(Self::from_process_table).await.unwrap_or_default()
    }

    #[cfg(not(target_os = "macos"))]
    fn from_process_table() -> Vec<Running> {
        use sysinfo::{ProcessRefreshKind, ProcessesToUpdate, System, UpdateKind};
        let mut system = System::new();
        system.refresh_processes_specifics(
            ProcessesToUpdate::All,
            true,
            ProcessRefreshKind::nothing().with_cmd(UpdateKind::Always).with_cwd(UpdateKind::Always),
        );
        let mut out: Vec<Running> = system
            .processes()
            .iter()
            // Linux lists threads as processes too.
            .filter(|(_, p)| p.thread_kind().is_none())
            .filter_map(|(pid, p)| {
                let args: Vec<String> = p.cmd().iter().map(|a| a.to_string_lossy().into_owned()).collect();
                let cwd = p.cwd()?.to_string_lossy().into_owned();
                let kind = Self::native_kind(&p.name().to_string_lossy(), &args.join(" "))?;
                Some(Running { kind, cwd, pid: i64::from(pid.as_u32()) })
            })
            .collect();
        out.sort_by_key(|r| r.pid);
        out
    }

    /// [`AgentProcesses::kind`] for a process name and command line as Linux and Windows report them.
    pub fn native_kind(name: &str, args: &str) -> Option<AgentKind> {
        let lower = name.to_lowercase();
        let command = lower.strip_suffix(".exe").unwrap_or(&lower);
        Self::kind(command, &args.replace('\\', "/"))
    }

    pub fn kind(command: &str, args: &str) -> Option<AgentKind> {
        match command {
            "claude" => Some(AgentKind::Claude),
            "codex" => Some(AgentKind::Codex),
            "aider" => Some(AgentKind::Aider),
            "cursor-agent" => Some(AgentKind::Cursor),
            "gemini" => Some(AgentKind::Gemini),
            "node" | "bun" | "python" | "python3" => {
                // npm installs run the CLI through an interpreter; the script path gives it away.
                let a = args.to_lowercase();
                if a.contains("claude-code") || a.contains("/bin/claude") {
                    Some(AgentKind::Claude)
                } else if a.contains("/codex") || a.contains("openai/codex") {
                    Some(AgentKind::Codex)
                } else if a.contains("aider") {
                    Some(AgentKind::Aider)
                } else {
                    None
                }
            }
            _ => None,
        }
    }

    /// Reads `lsof -Fpcn` output, with `ps` giving each process's command line.
    pub fn parse(lsof: &str, ps: &str) -> Vec<Running> {
        let mut args: HashMap<i64, &str> = HashMap::new();
        for line in ps.split('\n') {
            if let Some((pid, rest)) = line.trim_start_matches(' ').split_once(' ') {
                if let Ok(pid) = pid.parse() {
                    args.insert(pid, rest);
                }
            }
        }
        let mut out = Vec::new();
        let (mut pid, mut command) = (0, "");
        for line in lsof.split('\n') {
            let mut chars = line.chars();
            let Some(tag) = chars.next() else { continue };
            let value = chars.as_str();
            match tag {
                'p' => {
                    pid = value.parse().unwrap_or(0);
                    command = "";
                }
                'c' => command = value,
                'n' => {
                    if let Some(kind) = Self::kind(command, args.get(&pid).copied().unwrap_or("")) {
                        out.push(Running { kind, cwd: value.to_string(), pid });
                    }
                }
                _ => {}
            }
        }
        out
    }

    /// The agent working in `worktree`, matching the process's directory or any directory below it.
    pub fn matching<'a>(running: &'a [Running], worktree: &str) -> Option<&'a Running> {
        let normalise = |p: &str| if looks_windows(p) { p.replace('\\', "/").to_lowercase() } else { p.to_string() };
        let path = normalise(worktree);
        let inside = format!("{path}/");
        running.iter().find(|r| {
            let cwd = normalise(&r.cwd);
            cwd == path || cwd.starts_with(&inside)
        })
    }
}

// MARK: Scanning

pub struct FleetScanner;

impl FleetScanner {
    /// `origin/main`, or whatever `origin/HEAD` points at.
    pub async fn default_base(repo: &GitRepository) -> String {
        if let Ok(out) = repo.git(&["symbolic-ref", "--short", "refs/remotes/origin/HEAD"]).await {
            let t = out.trim();
            if !t.is_empty() {
                return t.to_string();
            }
        }
        for candidate in ["origin/main", "origin/master", "main", "master"] {
            if repo.git(&["rev-parse", "--verify", "--quiet", candidate]).await.is_ok() {
                return candidate.to_string();
            }
        }
        "origin/main".to_string()
    }

    /// Inspects every worktree, `max_concurrent` (default 8) at a time, calling `on_entry` with each finished entry, the
    /// number done and the total. Entries come back in the order they finished.
    pub async fn scan(
        repo: &GitRepository,
        base: &str,
        merged_prs: &HashMap<String, MergedPR>,
        max_concurrent: usize,
        mut on_entry: impl FnMut(&FleetEntry, usize, usize),
    ) -> Vec<FleetEntry> {
        let worktrees = repo.worktrees().await;
        let total = worktrees.len();
        let mut results = Vec::with_capacity(total);
        let mut waiting = worktrees.into_iter();
        let mut group = JoinSet::new();
        let spawn = |group: &mut JoinSet<FleetEntry>, w: Worktree| {
            let base = base.to_string();
            let merged = w.branch.as_ref().and_then(|b| merged_prs.get(b)).cloned();
            group.spawn(async move { Self::inspect(w, &base, merged).await });
        };
        for w in waiting.by_ref().take(max_concurrent.max(1)) {
            spawn(&mut group, w);
        }
        while let Some(done) = group.join_next().await {
            if let Ok(entry) = done {
                results.push(entry);
                on_entry(results.last().expect("just pushed"), results.len(), total);
            }
            if let Some(w) = waiting.next() {
                spawn(&mut group, w);
            }
        }
        results
    }

    /// `merged` is the merged pull request opened from this worktree's branch, if there is one.
    pub async fn inspect(w: Worktree, base: &str, merged: Option<MergedPR>) -> FleetEntry {
        let bare = FleetEntry {
            path: w.path.clone(),
            name: w.name().to_string(),
            branch: w.branch.clone(),
            head: w.head.clone(),
            is_main: w.is_main,
            is_locked: w.is_locked,
            is_prunable: w.is_prunable,
            agent: w.branch.as_deref().and_then(AgentDetector::agent_for_branch).or_else(|| AgentDetector::agent_for_path(&w.path)),
            ..Default::default()
        };
        if w.is_prunable || !Path::new(&w.path).exists() {
            return bare;
        }

        let g = GitRepository::new(&w.path);
        let range = format!("HEAD...{base}");
        let diff_range = format!("{base}...HEAD");
        let head_ref = format!("refs/heads/{}", w.branch.as_deref().unwrap_or(""));
        let counting = ["rev-list", "--left-right", "--count", range.as_str()];
        let committed_files = ["diff", "--name-only", diff_range.as_str()];
        let tracking = ["for-each-ref", "--format=%(upstream:track)", head_ref.as_str()];
        let (status, last_out, count_out, diff_out, is_merged, unpushed_out, track_out) = tokio::join!(
            g.status(),
            g.git(&["log", "-1", "--format=%ct%x1f%s%x1f%aN%x1f%aE%x1f%b"]),
            g.git(&counting),
            g.git(&committed_files),
            g.is_ancestor("HEAD", base),
            g.git(&["rev-list", "--count", "@{u}..HEAD"]), // fails when there is no upstream
            g.git(&tracking),
        );

        let dirty: Vec<String> = status.unwrap_or_default().into_iter().map(|c| c.path).collect();
        let (mut last, mut subject, mut model, mut assisted) = (None, String::new(), None, None);
        if let Ok(l) = last_out {
            let f: Vec<&str> = l.splitn(5, '\u{1f}').collect();
            if f.len() >= 4 {
                last = f[0].trim().parse().ok().and_then(|t| DateTime::from_timestamp(t, 0));
                subject = f[1].to_string();
                let a = AgentDetector::attribution(f[2], f[3], f.get(4).copied().unwrap_or(""));
                if a.is_agent_involved() {
                    assisted = a.agent;
                    model = a.model;
                }
            }
        }
        let counts: Vec<i64> = count_out.unwrap_or_default().split_whitespace().filter_map(|n| n.parse().ok()).collect();
        let committed = diff_out.unwrap_or_default();

        // The newest edit to an uncommitted file shows an agent is still busy even before it commits.
        let mut activity = last;
        for p in dirty.iter().take(40) {
            if let Ok(modified) = std::fs::metadata(Path::new(&w.path).join(p)).and_then(|m| m.modified()) {
                let modified: DateTime<Utc> = modified.into();
                activity = Some(activity.map_or(modified, |a| a.max(modified)));
            }
        }
        let ahead = if counts.len() == 2 { counts[0] } else { 0 };
        // No upstream: all of it is unpushed.
        let unpushed = unpushed_out.ok().and_then(|s| s.trim().parse().ok()).unwrap_or(ahead);
        let gone = track_out.unwrap_or_default().contains("gone");
        // Landed by PR only if HEAD is the merged tip or behind it. Commits made after the merge are new work.
        let mut landed = None;
        if let Some(pr) = merged {
            if g.is_ancestor("HEAD", &pr.head_oid).await {
                landed = Some(pr.number);
            }
        }
        let changed: BTreeSet<String> = committed.split('\n').filter(|l| !l.is_empty()).map(String::from).chain(dirty.clone()).collect();
        FleetEntry {
            dirty_files: dirty,
            ahead,
            behind: if counts.len() == 2 { counts[1] } else { 0 },
            is_merged,
            pr_landed: landed,
            last_commit: last,
            last_subject: subject,
            last_activity: activity,
            changed_files: changed.into_iter().collect(),
            assisted_by: assisted,
            model,
            unpushed,
            upstream_gone: gone,
            ..bare
        }
    }

    /// For worktrees whose remote branch is gone but whose merge isn't confirmed, ask GitHub for the PRs on exactly that
    /// branch and accept a merged one only if its tip contains this worktree's HEAD. Anything else stays unconfirmed.
    /// `max_concurrent` defaults to 6.
    pub async fn settle_deleted_branches(entries: Vec<FleetEntry>, gh: &GitHubClient, max_concurrent: usize) -> Vec<FleetEntry> {
        let candidates: Vec<(String, String)> =
            entries.iter().filter(|e| e.needs_pr_lookup()).filter_map(|e| Some((e.path.clone(), e.branch.clone()?))).collect();
        if candidates.is_empty() {
            return entries;
        }
        let mut landed: HashMap<String, i64> = HashMap::new();
        let mut waiting = candidates.into_iter();
        let mut group = JoinSet::new();
        let spawn = |group: &mut JoinSet<(String, Option<i64>)>, (path, branch): (String, String)| {
            let gh = gh.clone();
            group.spawn(async move {
                let Ok(prs) = gh.pull_requests_for_head(&branch).await else { return (path, None) };
                let g = GitRepository::new(&path);
                for pr in prs.iter().filter(|p| p.state == "MERGED") {
                    if g.is_ancestor("HEAD", &pr.head_oid).await {
                        return (path, Some(pr.number));
                    }
                }
                (path, None)
            });
        };
        for c in waiting.by_ref().take(max_concurrent.max(1)) {
            spawn(&mut group, c);
        }
        while let Some(done) = group.join_next().await {
            if let Ok((path, Some(number))) = done {
                landed.insert(path, number);
            }
            if let Some(c) = waiting.next() {
                spawn(&mut group, c);
            }
        }
        entries.into_iter().map(|e| landed.get(&e.path).map(|&n| e.landed(n)).unwrap_or(e)).collect()
    }
}

impl GitRepository {
    /// True when `rev` is already part of `base` (exit status 0 from `merge-base --is-ancestor`).
    pub(crate) async fn is_ancestor(&self, rev: &str, base: &str) -> bool {
        self.git(&["merge-base", "--is-ancestor", rev, base]).await.is_ok()
    }

    /// Removes a worktree. Git itself refuses if it has uncommitted changes or is locked, which is the safety net.
    pub async fn remove_worktree(&self, path: &str) -> Result<(), CommandError> {
        self.git(&["worktree", "remove", "--", path]).await.map(drop)
    }

    /// Clears records of worktrees whose directories no longer exist.
    pub async fn prune_worktrees(&self) -> Result<(), CommandError> {
        self.git(&["worktree", "prune"]).await.map(drop)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn now() -> DateTime<Utc> {
        DateTime::from_timestamp(1_800_000_000, 0).unwrap()
    }

    /// An entry as the Swift test helper builds it: named `wt`, last touched an hour ago.
    fn entry() -> FleetEntry {
        named("wt")
    }

    fn named(name: &str) -> FleetEntry {
        FleetEntry {
            path: format!("/r/{name}"),
            name: name.into(),
            branch: Some(format!("claude/{name}")),
            head: "abc".into(),
            last_activity: Some(now() - Duration::seconds(3600)),
            agent: Some(AgentKind::Claude),
            ..Default::default()
        }
    }

    fn ahead(mut e: FleetEntry, ahead: i64, unpushed: i64) -> FleetEntry {
        e.ahead = ahead;
        e.unpushed = unpushed;
        e
    }

    fn ago(mut e: FleetEntry, seconds: i64) -> FleetEntry {
        e.last_activity = Some(now() - Duration::seconds(seconds));
        e
    }

    fn files(list: &[&str]) -> Vec<String> {
        list.iter().map(|s| s.to_string()).collect()
    }

    fn status(e: &FleetEntry) -> FleetStatus {
        Fleet::status(e, false, false, false, now())
    }

    #[test]
    fn status_priority() {
        let merged = FleetEntry { is_merged: true, ..entry() };
        assert_eq!(Fleet::status(&merged, true, false, false, now()), FleetStatus::Running);
        assert_eq!(status(&ago(entry(), 60)), FleetStatus::Active);
        assert_eq!(status(&ago(FleetEntry { dirty_files: files(&["a.rs"]), ..entry() }, 3 * 3600)), FleetStatus::Dirty);
        assert_eq!(Fleet::status(&ahead(entry(), 2, 2), false, true, false, now()), FleetStatus::InReview);
        assert_eq!(status(&merged), FleetStatus::Merged);
        assert_eq!(status(&ahead(entry(), 2, 2)), FleetStatus::Unpushed);
        assert_eq!(status(&ahead(entry(), 2, 0)), FleetStatus::Pushed); // on the remote, no PR yet
        assert_eq!(status(&ago(ahead(entry(), 2, 0), 20 * 86_400)), FleetStatus::Stale);
        assert_eq!(status(&ago(ahead(entry(), 2, 2), 20 * 86_400)), FleetStatus::Unpushed); // old but at risk: still flagged
        assert_eq!(status(&entry()), FleetStatus::Clean);
    }

    #[test]
    fn squash_merged_work_is_recognised_from_the_merged_pr() {
        let pushed = FleetEntry { pr_landed: Some(412), ..ahead(entry(), 3, 0) };
        assert_eq!(status(&pushed), FleetStatus::Merged); // not a git ancestor, but its PR merged
        let deleted = FleetEntry { pr_landed: Some(412), ..ahead(entry(), 3, 3) };
        assert_eq!(status(&deleted), FleetStatus::Merged); // remote branch deleted after the merge
    }

    #[test]
    fn landed_by_copies_everything_else() {
        let e = FleetEntry { dirty_files: files(&["a"]), upstream_gone: true, ..ahead(named("x"), 3, 3) };
        assert!(!e.needs_pr_lookup() || e.dirty_files.len() == 1); // dirty entries still copy through intact
        let l = e.landed(99);
        assert_eq!(l.pr_landed, Some(99));
        assert_eq!(l.dirty_files, ["a"]);
        assert_eq!(l.unpushed, 3);
        assert_eq!(l.name, "x");
        assert!(!l.needs_pr_lookup());
    }

    #[test]
    fn only_deleted_unconfirmed_branches_need_a_lookup() {
        let gone = FleetEntry { upstream_gone: true, ..ahead(entry(), 2, 2) };
        assert!(gone.needs_pr_lookup());
        assert!(!gone.landed(5).needs_pr_lookup()); // already confirmed
        assert!(!ahead(entry(), 2, 2).needs_pr_lookup()); // remote still exists
        assert!(!FleetEntry { upstream_gone: true, ..entry() }.needs_pr_lookup()); // nothing unique to protect
        assert!(!FleetEntry { is_main: true, ..gone }.needs_pr_lookup());
    }

    #[test]
    fn deleted_remote_alone_is_not_proof_unless_pr_data_is_missing() {
        // Could be new commits made after the branch was deleted.
        let gone = FleetEntry { upstream_gone: true, ..ahead(entry(), 3, 3) };
        assert_eq!(status(&gone), FleetStatus::Unpushed);
        // gh unavailable: best available evidence.
        assert_eq!(Fleet::status(&gone, false, false, true, now()), FleetStatus::Merged);
    }

    #[test]
    fn dirty_merged_worktree_is_never_merged_or_removable() {
        let e = ago(FleetEntry { dirty_files: files(&["a.rs"]), is_merged: true, ..entry() }, 3 * 3600);
        assert_eq!(status(&e), FleetStatus::Dirty);
        assert!(!Fleet::is_removable(&e, status(&e)));
    }

    #[test]
    fn removable_only_when_nothing_can_be_lost() {
        let merged = FleetEntry { is_merged: true, ..entry() };
        assert!(Fleet::is_removable(&merged, status(&merged)));
        assert!(!Fleet::is_removable(&FleetEntry { is_main: true, ..merged.clone() }, FleetStatus::Merged));
        assert!(!Fleet::is_removable(&FleetEntry { is_locked: true, ..merged }, FleetStatus::Merged));
        assert!(!Fleet::is_removable(&ahead(entry(), 3, 3), FleetStatus::Unpushed));
    }

    #[test]
    fn overlap_is_scoped_to_live_worktrees_and_hot_first() {
        let changed = |e: FleetEntry, list: &[&str]| FleetEntry { changed_files: files(list), ..e };
        let list = [
            changed(FleetEntry { dirty_files: files(&["src/lib.rs"]), ..named("run") }, &["src/lib.rs", "docs/x.md", "package-lock.json"]),
            changed(ahead(named("rev"), 1, 0), &["src/lib.rs", "docs/x.md"]),
            changed(ago(ahead(named("old"), 1, 0), 30 * 86_400), &["src/lib.rs", "docs/x.md"]), // stale: ignored
            changed(FleetEntry { is_merged: true, ..named("landed") }, &["src/lib.rs"]),        // merged: ignored
            changed(FleetEntry { is_main: true, ..named("main") }, &["src/lib.rs"]),
            changed(ago(ahead(named("p1"), 1, 1), 5 * 86_400), &["api.rs"]),
            changed(ago(ahead(named("p2"), 1, 1), 5 * 86_400), &["api.rs"]),
        ];
        let o = FleetOverlap::find(&list, |e| Fleet::status(e, false, e.name == "rev", false, now()));
        // Hot first, then widest, then by name; lockfile and stale ignored.
        assert_eq!(o.iter().map(|o| o.file.as_str()).collect::<Vec<_>>(), ["docs/x.md", "src/lib.rs", "api.rs"]);
        assert_eq!(o[0].worktrees, ["rev", "run"]);
        assert!(o[0].is_hot);
        assert!(!o[2].is_hot); // p1/p2 are unpushed but idle
    }

    #[test]
    fn parses_lsof_and_finds_agents_by_process() {
        let lsof = "p100\ncclaude\nn/Users/t/acme/.claude/worktrees/brave\n\
                    p200\ncnode\nn/Users/t/acme/.claude/worktrees/quick/gui\n\
                    p300\ncSafari\nn/Users/t\n\
                    p400\ncClaude\nn/Applications/Claude.app\n";
        let ps = "  100 /Users/t/Library/claude-code/claude --output\n  \
                  200 /usr/local/bin/node /usr/lib/node_modules/@anthropic-ai/claude-code/cli.js\n  300 /Applications/Safari\n";
        let r = AgentProcesses::parse(lsof, ps);
        assert_eq!(r.iter().map(|r| r.kind).collect::<Vec<_>>(), [AgentKind::Claude, AgentKind::Claude]);
        assert_eq!(r.iter().map(|r| r.pid).collect::<Vec<_>>(), [100, 200]);
        let pid = |w: &str| AgentProcesses::matching(&r, w).map(|r| r.pid);
        assert_eq!(pid("/Users/t/acme/.claude/worktrees/quick"), Some(200)); // cwd is a subfolder
        assert_eq!(pid("/Users/t/acme/.claude/worktrees/brave"), Some(100));
        assert_eq!(pid("/Users/t/acme/.claude/worktrees/brav"), None); // prefix of a name is not a match
    }

    #[test]
    fn recognises_windows_processes_and_paths() {
        let script = r"node.exe C:\Users\t\AppData\Roaming\npm\node_modules\@anthropic-ai\claude-code\cli.js";
        assert_eq!(AgentProcesses::native_kind("node.exe", script), Some(AgentKind::Claude));
        assert_eq!(AgentProcesses::native_kind("Codex.exe", ""), Some(AgentKind::Codex));
        let r = [Running { kind: AgentKind::Claude, cwd: r"C:\Work\App\sub".into(), pid: 1 }];
        assert!(AgentProcesses::matching(&r, "c:/work/app").is_some());
        assert!(AgentProcesses::matching(&r, "c:/work/ap").is_none());
    }

    #[tokio::test]
    async fn scans_a_real_repository() {
        let dir = tempfile::tempdir().unwrap();
        let repo = GitRepository::new(dir.path());
        for args in [&["init", "-q", "-b", "main"][..], &["config", "user.email", "t@example.com"], &["config", "user.name", "t"]] {
            repo.git(args).await.unwrap();
        }
        std::fs::write(dir.path().join("a.txt"), "a").unwrap();
        repo.git(&["add", "-A"]).await.unwrap();
        repo.git(&["commit", "-q", "-m", "first"]).await.unwrap();
        std::fs::write(dir.path().join("b.txt"), "b").unwrap();
        assert_eq!(FleetScanner::default_base(&repo).await, "main");
        let mut seen = 0;
        let entries = FleetScanner::scan(&repo, "main", &HashMap::new(), 8, |_, done, total| seen = done * 10 + total).await;
        assert_eq!(seen, 11);
        assert_eq!(entries[0].dirty_files, ["b.txt"]);
        assert_eq!(entries[0].last_subject, "first");
        assert!(entries[0].is_main && entries[0].is_merged);
    }
}
