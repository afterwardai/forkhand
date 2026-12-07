//! The repository: opening and reading it, its pull requests, risk, conflicts, sessions, worktrees and git actions (`AppState.swift`).
//! Jobs are in `run_jobs.rs`.

use std::{
    collections::{HashMap, HashSet},
    path::{Path, PathBuf},
    sync::Arc,
    time::Duration,
};

use chrono::{DateTime, Days, Local, NaiveTime, TimeZone, Utc, Weekday};
use forkhand_core::{
    activity::{ActivityAnalyzer, ActivityFilter},
    agent_scan::{AgentScanError, AgentScanner, AgentVerdict, ScanProvider},
    commit_actions::{HistoryScope, ResetMode},
    conflict_radar::{ConflictCheck, ConflictRadar, Outcome, PRConflict},
    diff_parser::{DiffParser, DiffStatus, FileDiff},
    fleet::{AgentProcesses, Fleet, FleetEntry, FleetScanner, FleetStatus},
    git_adviser::GitAdviser,
    git_repository::GitRepository,
    models::Commit,
    github_client::GitHubClient,
    graph_layout::GraphLayout,
    inbox::{InboxBuilder, InboxContext, InboxItem},
    jobs::{JobKind, JobRun, JobStatus, PRSummary},
    model_catalog::ModelCatalog,
    pr_risk::{Input, PRRiskScorer},
    pull_request::PullRequest,
    review_post::Event,
    session_analysis::{IntentEvidence, SessionLinker},
    session_indexer::SessionIndexer,
    stack_detector::StackDetector,
};
use serde::{Deserialize, Serialize};

use crate::app::{App, Repo, Slice, State, ToastKind};

pub fn first_line(text: &str, fallback: &str) -> String {
    text.lines().find(|l| !l.trim().is_empty()).unwrap_or(fallback).to_string()
}

pub fn pr_number(n: i64) -> String {
    format!("#{n}")
}

/// A command that failed in a way the window explains, with what to do about it when git said something recognisable.
#[derive(Debug, Clone, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Failure {
    pub title: String,
    pub message: String,
    pub advice: Option<forkhand_core::git_adviser::GitAdvice>,
}

impl Failure {
    pub fn new(title: impl Into<String>, error: impl std::fmt::Display) -> Self {
        let message = error.to_string();
        let advice = GitAdviser::advise(&message);
        Self { title: title.into(), message, advice }
    }
}

pub type Done = Result<(), Failure>;

/// What a sheet needs to warn about before it rewrites or discards anything.
#[derive(Debug, Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CommitFacts {
    pub message: String,
    pub on_remote: bool,
    pub commits_undone: u32,
    pub dirty: bool,
}

/// The git actions the window asks for, one per command-line operation.
#[derive(Debug, Clone, Deserialize)]
#[serde(tag = "op", rename_all = "camelCase", rename_all_fields = "camelCase")]
pub enum GitAction {
    Stage { path: String },
    Unstage { path: String },
    Fetch,
    Pull,
    Push,
    CreateBranch { name: String },
    CreateBranchAt { name: String, sha: String, checkout: bool },
    CreateTag { name: String, sha: String, message: Option<String> },
    Checkout { name: String, is_remote: bool },
    CheckoutCommit { sha: String },
    Revert { sha: String },
    CherryPick { sha: String },
    Amend { message: String },
    Reset { sha: String, mode: ResetMode },
}

impl GitAction {
    /// A remote branch `origin/x` is checked out as `x`, which git sets up to track it.
    pub fn local_name(name: &str, is_remote: bool) -> String {
        if is_remote {
            name.split_once('/').map(|(_, rest)| rest.to_string()).unwrap_or_default()
        } else {
            name.to_string()
        }
    }

    fn failure_title(&self) -> String {
        match self {
            GitAction::Stage { .. } => "Couldn't stage the file".into(),
            GitAction::Unstage { .. } => "Couldn't unstage the file".into(),
            GitAction::Fetch => "Fetch failed".into(),
            GitAction::Pull => "Pull failed".into(),
            GitAction::Push => "Push failed".into(),
            GitAction::CreateBranch { .. } | GitAction::CreateBranchAt { .. } => "Couldn't create the branch".into(),
            GitAction::CreateTag { .. } => "Couldn't create the tag".into(),
            GitAction::Checkout { name, is_remote } => format!("Couldn't check out {}", Self::local_name(name, *is_remote)),
            GitAction::CheckoutCommit { .. } => "Couldn't check out that commit".into(),
            GitAction::Revert { .. } => "Couldn't revert that commit".into(),
            GitAction::CherryPick { .. } => "Couldn't cherry-pick that commit".into(),
            GitAction::Amend { .. } => "Couldn't amend the commit".into(),
            GitAction::Reset { .. } => "Couldn't reset the branch".into(),
        }
    }

    async fn run(&self, repo: &GitRepository) -> Result<(), forkhand_core::process::CommandError> {
        match self {
            GitAction::Stage { path } => repo.stage(path).await,
            GitAction::Unstage { path } => repo.unstage(path).await,
            GitAction::Fetch => repo.fetch().await,
            GitAction::Pull => repo.pull().await,
            GitAction::Push => repo.push().await,
            GitAction::CreateBranch { name } => repo.create_branch(name.trim()).await,
            GitAction::CreateBranchAt { name, sha, checkout } => repo.create_branch_at(name, sha, *checkout).await,
            GitAction::CreateTag { name, sha, message } => repo.create_tag(name, sha, message.as_deref()).await,
            GitAction::Checkout { name, is_remote } => repo.checkout(&Self::local_name(name, *is_remote)).await,
            GitAction::CheckoutCommit { sha } => repo.checkout_detached(sha).await,
            GitAction::Revert { sha } => repo.revert(sha).await,
            GitAction::CherryPick { sha } => repo.cherry_pick(sha).await,
            GitAction::Amend { message } => repo.amend(message).await,
            GitAction::Reset { sha, mode } => repo.reset(sha, *mode).await,
        }
    }
}

/// Local midnight at the start of the window of `days` days ending today.
fn activity_since(days: u32) -> Option<DateTime<Utc>> {
    if days == 0 {
        return None;
    }
    let day = Local::now().date_naive().checked_sub_days(Days::new(u64::from(days - 1)))?;
    Local.from_local_datetime(&day.and_time(NaiveTime::MIN)).earliest().map(|d| d.with_timezone(&Utc))
}

/// The diff of a file git doesn't track yet: everything in it, added.
pub fn untracked_diff(root: &Path, path: &str) -> FileDiff {
    let data = std::fs::metadata(root.join(path)).ok().filter(|m| m.is_file() && m.len() <= 2_000_000).and_then(|_| std::fs::read(root.join(path)).ok());
    match data.filter(|d| !d.contains(&0)).and_then(|d| String::from_utf8(d).ok()) {
        Some(text) => DiffParser::addition(path, &text),
        None => FileDiff { path: path.to_string(), additions: 0, deletions: 0, text: String::new(), status: DiffStatus::Added, is_binary: true },
    }
}

pub fn empty_diff(path: &str) -> FileDiff {
    let mut d = DiffParser::addition(path, "");
    d.additions = 0;
    d.deletions = 0;
    d.text = String::new();
    d
}

impl State {
    pub fn history_scope(&self) -> HistoryScope {
        HistoryScope::from_storage(&self.settings.string("historyScope", ""))
    }

    pub fn inbox_dismissed(&self) -> HashMap<String, DateTime<Utc>> {
        self.settings
            .decode::<HashMap<String, f64>>("inboxDismissed")
            .unwrap_or_default()
            .into_iter()
            .filter_map(|(k, v)| DateTime::from_timestamp_millis((v * 1000.0) as i64).map(|d| (k, d)))
            .collect()
    }

    pub fn fleet_status(&self, e: &FleetEntry) -> FleetStatus {
        let running = AgentProcesses::matching(&self.r.fleet_running, &e.path).is_some();
        let has_pr = e.branch.as_ref().is_some_and(|b| self.r.pull_requests.iter().any(|p| &p.head == b));
        Fleet::status(e, running, has_pr, !self.r.fleet_pr_data_ok, Utc::now())
    }

    /// Everything that needs you, minus what you've dismissed since it last changed.
    pub fn inbox_items(&self) -> Vec<InboxItem> {
        let Some(me) = self.r.github_user.clone() else { return Vec::new() };
        let context = InboxContext {
            me,
            merged_heads: self.r.inbox_merged_heads.iter().cloned().collect(),
            default_base: if self.r.fleet_base.is_empty() { "origin/main".into() } else { self.r.fleet_base.clone() },
        };
        let worktrees: Vec<(FleetEntry, FleetStatus)> = self.r.fleet.iter().map(|e| (e.clone(), self.fleet_status(e))).collect();
        let all = InboxBuilder::build(&self.r.pull_requests, &worktrees, &context);
        InboxBuilder::visible(&all, &self.inbox_dismissed())
    }

    pub fn dismiss_inbox(&mut self, id: &str) {
        let mut map: HashMap<String, f64> = self.settings.decode("inboxDismissed").unwrap_or_default();
        map.insert(id.to_string(), Utc::now().timestamp_millis() as f64 / 1000.0);
        self.settings.set("inboxDismissed", serde_json::to_value(map).unwrap_or_default());
        self.mark(Slice::Inbox);
    }

    pub fn restore_dismissed(&mut self) {
        self.settings.set("inboxDismissed", serde_json::Value::Null);
        self.mark(Slice::Inbox);
    }

    pub fn recents(&self) -> Vec<String> {
        self.settings.strings("recentRepos")
    }

    fn remember(&mut self, path: &str) {
        let mut recents = self.recents();
        recents.retain(|p| p != path);
        recents.insert(0, path.to_string());
        recents.truncate(10);
        self.settings.set("recentRepos", serde_json::json!(recents));
        self.mark(Slice::Settings);
    }

    pub fn forget(&mut self, path: &str) {
        let mut recents = self.recents();
        recents.retain(|p| p != path);
        self.settings.set("recentRepos", serde_json::json!(recents));
        self.mark(Slice::Settings);
    }

    pub fn recompute_conflicts(&mut self) {
        let files: HashMap<i64, _> = self.r.pr_details.iter().map(|(n, d)| (*n, d.files.clone())).collect();
        self.r.conflicts = ConflictRadar::compute(&self.r.pull_requests, &files);
        self.mark(Slice::Prs);
    }

    pub fn is_verified_clean(&self, c: &PRConflict) -> bool {
        matches!(self.r.conflict_checks.get(&c.id()).map(|c| &c.outcome), Some(Outcome::Clean))
    }

    /// Open pull requests this one is likely to conflict with, without those a real merge showed to be clean.
    pub fn conflicts_of(&self, number: i64) -> impl Iterator<Item = &PRConflict> {
        self.r.conflicts.iter().filter(move |c| c.involves(number) && c.real_files().next().is_some() && !self.is_verified_clean(c))
    }

    /// A pull request's identity for caching: its number and when it last changed (a push changes it).
    pub fn scan_key_for(pr: &PullRequest) -> String {
        format!("{}@{}", pr.number, pr.updated_at.map(|d| d.timestamp()).unwrap_or(0))
    }

    pub fn forget_scan_failure(&mut self, number: i64) {
        self.r.agent_scan_error = None;
        self.r.agent_failures.remove(&number);
        self.mark(Slice::Prs);
    }

    pub fn clear_models(&mut self) {
        self.models.clear();
        self.models_error = None;
        self.mark(Slice::Models);
    }

    /// A file of the repository by its path in it, if it is there. Nothing outside the repository.
    pub fn repo_file(&self, path: &str) -> Option<PathBuf> {
        let relative = Path::new(path);
        let inside = relative.components().all(|c| matches!(c, std::path::Component::Normal(_)));
        let file = self.r.url()?.join(relative);
        (inside && file.exists()).then_some(file)
    }

    /// The file name and page of a visual report.
    pub fn report_page(&self, id: &str) -> Option<(String, String)> {
        let run = self.r.job_run(id)?;
        let short: String = run.id.chars().filter(char::is_ascii_alphanumeric).take(8).collect();
        Some((format!("forkhand-{}-{short}.html", run.kind.raw_value()), run.output.clone()?))
    }

    pub fn recompute_risks(&mut self) {
        let numbers: Vec<i64> = self.r.pull_requests.iter().map(|p| p.number).collect();
        for n in numbers {
            self.recompute_risk(n);
        }
    }

    pub fn recompute_risk(&mut self, number: i64) {
        let Some(pr) = self.r.pull_requests.iter().find(|p| p.number == number) else { return };
        let Some(detail) = self.r.pr_details.get(&number) else { return };
        let linked = SessionLinker::sessions_for_pr(&self.r.sessions, number, Some(&pr.head));
        let evidence = (!linked.is_empty()).then(|| {
            let files: Vec<String> = detail.files.iter().map(|f| f.path.clone()).collect();
            IntentEvidence::build(&linked, &files, Utc::now())
        });
        let key = Self::scan_key_for(pr);
        let verdict = self.r.agent_verdicts.get(&number).filter(|v| v.key == key).cloned();
        let input = Input {
            files: detail.files.clone(),
            history: self.r.file_history.clone(),
            checks: pr.checks,
            mergeable: pr.mergeable,
            is_draft: pr.is_draft,
            evidence,
            is_agent_authored: pr.agent().is_some(),
        };
        match PRRiskScorer::score(&input).map(|r| r.with_agent(verdict)) {
            Some(risk) => self.r.pr_risks.insert(number, risk),
            None => self.r.pr_risks.remove(&number),
        };
        self.mark(Slice::Prs);
    }

    fn load_agent_cache(&mut self) {
        if self.r.agent_cache_loaded {
            return;
        }
        let Some(root) = self.r.root() else { return };
        self.r.agent_cache_loaded = true;
        let Ok(data) = std::fs::read(self.paths.agent_cache(&root)) else { return };
        if let Ok(map) = serde_json::from_slice(&data) {
            self.r.agent_verdicts = map;
            self.mark(Slice::Prs);
        }
    }

    fn save_agent_cache(&self) {
        let Some(root) = self.r.root() else { return };
        if let Ok(data) = serde_json::to_vec(&self.r.agent_verdicts) {
            let _ = forkhand_core::swift_json::write_atomic(&self.paths.agent_cache(&root), &data);
        }
    }

    /// A background risk scan is a run like any other, so the ledger counts what it cost.
    fn record_scan(&mut self, pr: &PullRequest, v: &AgentVerdict) {
        self.load_jobs();
        let mut run = JobRun::new(JobKind::RiskScan, Some(pr.number), format!("{} · {}", JobKind::RiskScan.title(), pr_number(pr.number)));
        run.pr = Some(PRSummary::from(pr));
        run.status = JobStatus::Done;
        run.finished_at = Some(Utc::now());
        run.model = v.model.clone();
        run.cost_usd = v.cost_usd;
        let mut parts = vec![v.summary.clone()];
        parts.extend(v.findings.iter().map(|f| format!("- **{}** ({}): {}", f.title, f.severity, f.detail)));
        run.output = Some(parts.join("\n\n"));
        self.r.job_runs.insert(0, run);
        self.runs_changed();
    }

    pub fn reset_pr_page(&mut self, number: i64) {
        self.r.pr_details.remove(&number);
        self.r.pr_patches.remove(&number);
        self.pr_changed(number);
    }
}

impl App {
    pub async fn open_repository(self: &Arc<Self>, path: &str) -> Done {
        let found = GitRepository::root(Path::new(path)).await;
        let repo = match found {
            Ok(repo) => repo,
            Err(_) => {
                self.with(|s| s.forget(path));
                return Err(Failure { title: "Couldn't open repository".into(), message: format!("{path} is not a git repository."), advice: None });
            }
        };
        let main = repo.worktrees().await.first().map(|w| w.path.clone());
        // Another worktree of the same repository keeps its runs, chats and board; another repository starts clean.
        let same = self.read(|s| main.is_some() && s.r.worktrees.first().map(|w| w.path.clone()) == main);
        if !same {
            self.flush_jobs();
        }
        let url = repo.url.display().to_string();
        self.with(|s| {
            if !same {
                s.switch_repository();
            }
            s.r.repo = Some(repo);
            s.reset_live_sync();
            s.remember(&url);
            for slice in Slice::ALL {
                s.mark(slice);
            }
        });
        self.start_live_sync();
        self.reload().await
    }

    /// Reopens the most recent repository that still exists, pruning dead entries.
    pub async fn restore_last(self: &Arc<Self>) {
        for path in self.read(|s| s.recents()) {
            if Path::new(&path).exists() && self.open_repository(&path).await.is_ok() {
                return;
            }
            self.with(|s| s.forget(&path));
        }
    }

    /// Reads the repository, then the pull requests.
    pub async fn reload(self: &Arc<Self>) -> Done {
        let Some((epoch, repo)) = self.current() else { return Ok(()) };
        let scope = self.with(|s| {
            s.r.loading = true;
            s.mark(Slice::Repo);
            s.history_scope()
        });
        let read = tokio::try_join!(repo.log(1000, scope.reference()), repo.branches(), repo.status());
        let result = match read {
            Ok((commits, branches, changes)) => {
                let (track, head, worktrees, last_fetch) =
                    tokio::join!(repo.ahead_behind(), repo.head_sha(), repo.worktrees(), repo.last_fetch());
                let parents: HashMap<&str, &[String]> = commits.iter().map(|c| (c.hash.as_str(), c.parents.as_slice())).collect();
                // Everything reachable from HEAD within the commits shown: the ones a reset can go back to.
                let mut seen = HashSet::new();
                let mut stack: Vec<String> = head.iter().cloned().collect();
                while let Some(h) = stack.pop() {
                    if seen.insert(h.clone()) {
                        stack.extend(parents.get(h.as_str()).copied().unwrap_or_default().iter().cloned());
                    }
                }
                let rows = GraphLayout::layout(&commits);
                self.with_repo(epoch, |s| {
                    s.r.ahead = track.map(|t| t.0).unwrap_or(0);
                    s.r.behind = track.map(|t| t.1).unwrap_or(0);
                    s.r.rows = rows;
                    s.r.head_sha = head;
                    s.r.head_ancestors = seen;
                    s.r.branches = branches;
                    s.r.changes = changes;
                    s.r.worktrees = worktrees;
                    s.r.last_fetch = last_fetch;
                    s.mark(Slice::History);
                    s.mark(Slice::Repo);
                });
                self.ensure_slug().await;
                Ok(())
            }
            Err(error) => Err(Failure::new("Couldn't read the repository", error)),
        };
        self.with_repo(epoch, |s| {
            s.r.loading = false;
            s.r.data_version += 1;
            s.mark(Slice::Repo);
        });
        let app = self.clone();
        tokio::spawn(async move { app.load_pull_requests().await });
        result
    }

    /// The `owner/name` of the GitHub remote, read once.
    pub async fn ensure_slug(&self) -> Option<String> {
        let (epoch, repo) = self.current()?;
        if let Some(slug) = self.read(|s| s.r.github_slug.clone()) {
            return Some(slug);
        }
        let slug = repo.remote_slug().await.and_then(|u| GitHubClient::slug_from_remote(&u));
        self.with_repo(epoch, |s| {
            if s.r.github_slug != slug {
                s.r.github_slug = slug.clone();
                s.mark(Slice::Repo);
            }
        });
        slug
    }

    /// Two phases: the list appears fast without CI data, then check status is merged in if GitHub answers in time. A failure in
    /// the second never hides the pull requests.
    pub async fn load_pull_requests(self: &Arc<Self>) {
        let Some((epoch, repo)) = self.current() else { return };
        self.with(|s| {
            s.r.pr_loading = true;
            s.r.pr_error = None;
            s.mark(Slice::Prs);
        });
        let gh = GitHubClient::new(&repo.url);
        match gh.open_pull_requests(100, false).await {
            Ok(prs) => {
                if self.with_repo(epoch, |s| s.set_pull_requests(prs)).is_none() {
                    return;
                }
            }
            Err(error) => {
                self.with_repo(epoch, |s| {
                    s.set_pull_requests(Vec::new());
                    s.r.pr_error = Some(error.to_string());
                    s.r.pr_loading = false;
                });
                return;
            }
        }
        if let Ok(checked) = gh.open_pull_requests(60, true).await {
            let by_number: HashMap<i64, PullRequest> = checked.into_iter().map(|p| (p.number, p)).collect();
            self.with_repo(epoch, |s| {
                let merged = s
                    .r
                    .pull_requests
                    .iter()
                    .map(|p| by_number.get(&p.number).map(|c| p.with_checks(c.checks, Some(c.mergeable))).unwrap_or_else(|| p.clone()))
                    .collect();
                s.set_pull_requests(merged);
            });
        }
        if self.with_repo(epoch, |s| {
            s.r.pr_loading = false;
            s.mark(Slice::Prs);
        })
        .is_none()
        {
            return;
        }
        let app = self.clone();
        tokio::spawn(async move { app.load_local_work().await });
        let app = self.clone();
        tokio::spawn(async move { app.refresh_feedback_summaries().await });
        let app = self.clone();
        tokio::spawn(async move {
            app.scan_risk().await;
            app.scan_with_agents().await;
        });
    }

    /// Opens a pasted link. A link to another repository says so instead of opening the wrong pull request.
    pub async fn open_pr_link(self: &Arc<Self>, number: i64, slug: Option<String>) -> Option<i64> {
        let Some((epoch, repo)) = self.current() else {
            self.with(|s| s.toast(ToastKind::Warning, "Open a repository first", "Then paste the link again.".to_string()));
            return None;
        };
        let have = self.ensure_slug().await;
        if let (Some(want), Some(have)) = (&slug, &have) {
            if want.to_lowercase() != have.to_lowercase() {
                self.with(|s| {
                    s.toast(ToastKind::Warning, format!("That pull request is in {want}"), format!("This window is {have}. Open that repository first."))
                });
                return None;
            }
        }
        if self.read(|s| s.r.pull_request(number).is_some()) {
            return Some(number);
        }
        self.with(|s| s.toast(ToastKind::Loading, format!("Looking up {}", pr_number(number)), None));
        let found = GitHubClient::new(&repo.url).pull_request(number).await;
        self.with_repo(epoch, |s| {
            s.emit("dismiss-loading", serde_json::Value::Null);
            match found {
                Ok(pr) => {
                    s.r.linked_prs.insert(pr.number, pr);
                    s.mark(Slice::Prs);
                    Some(number)
                }
                Err(error) => {
                    s.toast(ToastKind::Error, format!("Couldn't find {}", pr_number(number)), first_line(&error.to_string(), "GitHub didn't answer."));
                    None
                }
            }
        })
        .flatten()
    }

    /// The detail, inline comments and full patch of one pull request, fetched together and kept.
    pub async fn load_pr_detail(&self, number: i64) {
        let Some((epoch, repo)) = self.current() else { return };
        let go = self.with(|s| {
            if s.r.pr_detail_loading.contains(&number) || (s.r.pr_details.contains_key(&number) && s.r.pr_patches.contains_key(&number)) {
                return false;
            }
            s.r.pr_detail_loading.insert(number);
            s.r.pr_detail_error.remove(&number);
            s.pr_changed(number);
            true
        });
        if !go {
            return;
        }
        let slug = self.ensure_slug().await;
        let gh = GitHubClient::new(&repo.url);
        let (detail, patch, comments) = tokio::join!(gh.detail(number), gh.patch(number), async {
            match &slug {
                Some(slug) => gh.inline_comments(number, slug).await.unwrap_or_default(),
                None => Vec::new(),
            }
        });
        let loaded = match (detail, patch) {
            (Ok(d), Ok(p)) => Ok((d, DiffParser::parse(&p))),
            (Err(e), _) => Err(e.to_string()),
            (_, Err(e)) => Err(e.to_string()),
        };
        self.with_repo(epoch, |s| {
            s.r.pr_detail_loading.remove(&number);
            match loaded {
                Ok((detail, patch)) => {
                    s.r.pr_details.insert(number, detail);
                    s.r.pr_patches.insert(number, patch);
                    s.r.pr_comments.insert(number, comments);
                    s.recompute_risk(number);
                    s.mark(Slice::Prs);
                }
                Err(error) => {
                    s.r.pr_detail_error.insert(number, first_line(&error, "Couldn't load this pull request"));
                }
            }
            s.pr_changed(number);
        });
    }

    pub async fn load_feedback(&self, number: i64, force: bool) {
        let Some((epoch, repo)) = self.current() else { return };
        let go = self.with(|s| {
            if s.r.feedback_loading.contains(&number) || (!force && s.r.feedback.contains_key(&number)) {
                return false;
            }
            s.r.feedback_loading.insert(number);
            s.r.feedback_error.remove(&number);
            s.pr_changed(number);
            true
        });
        if !go {
            return;
        }
        let loaded = match self.ensure_slug().await {
            None => Err("This repository has no GitHub remote.".to_string()),
            Some(slug) => GitHubClient::new(&repo.url)
                .feedback(number, &slug)
                .await
                .map_err(|e| first_line(&e.to_string(), "Couldn't read the feedback.")),
        };
        self.with_repo(epoch, |s| {
            s.r.feedback_loading.remove(&number);
            match loaded {
                Ok(f) => {
                    s.r.feedback_summaries.insert(number, f.summary());
                    s.r.feedback.insert(number, f);
                    s.mark(Slice::Prs);
                }
                Err(e) => {
                    s.r.feedback_error.insert(number, e);
                }
            }
            s.pr_changed(number);
        });
    }

    pub async fn refresh_feedback_summaries(&self) {
        let Some((epoch, repo)) = self.current() else { return };
        let Some(slug) = self.ensure_slug().await else { return };
        let found = GitHubClient::new(&repo.url).feedback_summaries(&slug).await;
        if found.is_empty() {
            return;
        }
        self.with_repo(epoch, |s| {
            s.r.feedback_summaries.extend(found);
            s.mark(Slice::Prs);
        });
    }

    // MARK: Activity

    pub async fn load_activity(&self, days: u32, all_branches: bool, ignore_generated: bool, filter: ActivityFilter) {
        let Some((epoch, repo)) = self.current() else { return };
        let (token, version, refetch) = self.with(|s| {
            // A new range, new branches, new commits or a failure need git again; the rest re-adds what is already here.
            let version = s.r.data_version;
            let refetch = s.r.activity_read != Some((days, all_branches, version));
            s.r.activity_days = days;
            s.r.activity_all_branches = all_branches;
            s.r.activity_ignore_generated = ignore_generated;
            s.r.activity_filter = filter;
            s.r.activity_token += 1;
            s.r.activity_loading = refetch;
            s.r.activity_error = None;
            s.mark(Slice::Activity);
            (s.r.activity_token, version, refetch)
        });
        let since = activity_since(days);
        let commits = if refetch { Some(repo.activity(since, all_branches, 30_000).await) } else { None };
        self.with_repo(epoch, |s| {
            if token != s.r.activity_token {
                return; // a newer request superseded this one
            }
            match commits {
                Some(Ok(c)) => {
                    s.r.activity_commits = c;
                    s.r.activity_read = Some((days, all_branches, version));
                }
                Some(Err(e)) => {
                    s.r.activity_read = None;
                    s.r.activity_error = Some(e.to_string());
                }
                None => {}
            }
            if s.r.activity_error.is_none() {
                s.r.activity_summary = Some(ActivityAnalyzer::summarize(
                    &s.r.activity_commits,
                    since,
                    Utc::now(),
                    ignore_generated,
                    filter,
                    &Local,
                    Weekday::Sun,
                ));
            }
            s.r.activity_loading = false;
            s.mark(Slice::Activity);
        });
    }

    // MARK: Inbox

    /// Who you are on GitHub, which pull requests have merged (for stack restacks), and the worktrees for agent items.
    pub async fn load_inbox(self: &Arc<Self>) {
        let Some((epoch, repo)) = self.current() else { return };
        let (need_user, need_merged) = self.with(|s| {
            s.r.inbox_loading = true;
            s.mark(Slice::Inbox);
            (s.r.github_user.is_none(), s.r.inbox_merged_heads.is_empty())
        });
        let gh = GitHubClient::new(&repo.url);
        if need_user {
            if let Ok(user) = gh.current_user().await {
                self.with_repo(epoch, |s| {
                    s.r.github_user = Some(user);
                    s.mark(Slice::Inbox);
                });
            }
        }
        self.ensure_slug().await;
        if need_merged {
            if let Ok(merged) = gh.merged_branches(400).await {
                self.with_repo(epoch, |s| {
                    s.r.inbox_merged_heads = merged.into_keys().collect();
                    s.mark(Slice::Inbox);
                });
            }
        }
        let (sessions, fleet) = self
            .with_repo(epoch, |s| {
                s.r.inbox_loading = false;
                s.mark(Slice::Inbox);
                s.load_jobs();
                s.run_standing_work();
                (!s.r.sessions_loaded, s.r.fleet.is_empty() && !s.r.fleet_loading)
            })
            .unwrap_or((false, false));
        if sessions {
            let app = self.clone();
            tokio::spawn(async move { app.load_sessions().await });
        }
        if fleet {
            let app = self.clone();
            tokio::spawn(async move { app.load_fleet().await });
        }
    }

    // MARK: Models

    pub async fn fetch_models(&self, origin: Option<String>, key: Option<String>) {
        let started = self.with(|s| {
            if s.models_loading {
                return None;
            }
            s.models_loading = true;
            s.models_error = None;
            s.mark(Slice::Models);
            Some(s.settings.string("scanOrigin", ScanProvider::DEFAULT_ORIGIN))
        });
        let Some(saved) = started else { return };
        let origin = origin.unwrap_or(saved);
        let key = key.unwrap_or_else(|| self.scan_key());
        let list = ModelCatalog::fetch(&origin, &key).await;
        self.with(|s| {
            s.models_loading = false;
            match list {
                Ok(list) => {
                    s.models_fetched_at = Some(Utc::now());
                    s.settings.set("scanModelsCache", serde_json::to_value(&list).unwrap_or_default());
                    if list.is_empty() {
                        s.models_error = Some("The endpoint listed no models.".into());
                    }
                    s.models = list;
                }
                Err(e) => s.models_error = Some(e.to_string()),
            }
            s.mark(Slice::Models);
        });
    }

    // MARK: Risk

    /// Reads each open pull request's file list, four at a time, and labels it. Nothing here is sent to a model.
    pub async fn scan_risk(&self) {
        let Some((epoch, repo)) = self.current() else { return };
        let (token, need_history, base) = self.with(|s| {
            s.r.risk_token += 1;
            s.r.risk_scanning = true;
            s.mark(Slice::Prs);
            (s.r.risk_token, s.r.file_history.is_none(), s.r.fleet_base.clone())
        });
        if need_history {
            let base = if base.is_empty() { FleetScanner::default_base(&repo).await } else { base };
            let history = repo.file_history(&base, 120).await;
            self.with_repo(epoch, |s| s.r.file_history = history);
        }
        let queue = self.with_repo(epoch, |s| {
            let mut prs: Vec<&PullRequest> = s.r.pull_requests.iter().collect();
            prs.sort_by(|a, b| b.updated_at.cmp(&a.updated_at));
            let todo: Vec<i64> = prs.iter().take(100).map(|p| p.number).collect();
            let queue: Vec<i64> = todo.iter().copied().filter(|n| !s.r.pr_details.contains_key(n)).collect();
            s.r.risk_total = todo.len();
            s.r.risk_done = todo.len() - queue.len();
            s.recompute_risks();
            s.recompute_conflicts();
            queue
        });
        let Some(queue) = queue else { return };
        let gh = Arc::new(GitHubClient::new(&repo.url));
        let mut queue = queue.into_iter();
        let mut group = tokio::task::JoinSet::new();
        let mut next = |group: &mut tokio::task::JoinSet<_>| {
            if let Some(n) = queue.next() {
                let gh = gh.clone();
                group.spawn(async move { (n, gh.detail(n).await.ok()) });
            }
        };
        for _ in 0..4 {
            next(&mut group);
        }
        while let Some(done) = group.join_next().await {
            let Ok((n, detail)) = done else { continue };
            let current = self.with_repo(epoch, |s| {
                if token != s.r.risk_token {
                    return false;
                }
                if let Some(d) = detail {
                    s.r.pr_details.insert(n, d);
                    s.recompute_risk(n);
                }
                s.r.risk_done += 1;
                if s.r.risk_done % 10 == 0 {
                    s.recompute_conflicts();
                }
                s.mark(Slice::Prs);
                true
            });
            if current != Some(true) {
                return;
            }
            next(&mut group);
        }
        self.with_repo(epoch, |s| {
            if token == s.r.risk_token {
                s.r.risk_scanning = false;
                s.recompute_conflicts();
            }
        });
    }

    /// Scans the newest open pull requests that have no up-to-date verdict.
    pub async fn scan_with_agents(self: &Arc<Self>) {
        let todo = self.with(|s| {
            if !s.settings.bool("agentScanEnabled", true) || s.r.repo.is_none() {
                return Vec::new();
            }
            s.load_agent_cache();
            let mut prs: Vec<&PullRequest> = s
                .r
                .pull_requests
                .iter()
                .filter(|p| !p.is_draft && s.r.agent_verdicts.get(&p.number).map(|v| v.key.clone()) != Some(State::scan_key_for(p)))
                .collect();
            prs.sort_by(|a, b| b.updated_at.cmp(&a.updated_at));
            let todo: Vec<i64> = prs.iter().take(s.settings.int("agentScanLimit", 12).max(0) as usize).map(|p| p.number).collect();
            s.recompute_risks();
            todo
        });
        self.scan_two_at_a_time(todo).await;
    }

    /// "Scan visible" in the pull request tables: the given ones, whether or not automatic scanning is on.
    pub async fn scan_prs(self: &Arc<Self>, numbers: Vec<i64>) {
        self.with(|s| {
            s.load_agent_cache();
            s.r.agent_scan_error = None;
            s.mark(Slice::Prs);
        });
        self.scan_two_at_a_time(numbers).await;
    }

    async fn scan_two_at_a_time(self: &Arc<Self>, numbers: Vec<i64>) {
        let mut group = tokio::task::JoinSet::new();
        for n in numbers {
            // A sign-in problem stops the rest: they would all fail the same way.
            if self.read(|s| s.r.agent_scan_error.is_some()) {
                break;
            }
            if group.len() >= 2 {
                group.join_next().await;
            }
            let app = self.clone();
            group.spawn(async move { app.scan_with_agent(n).await });
        }
        while group.join_next().await.is_some() {}
    }

    pub async fn scan_with_agent(&self, number: i64) {
        let Some((epoch, repo)) = self.current() else { return };
        let pr = self.with(|s| {
            let pr = s.r.pull_requests.iter().find(|p| p.number == number).cloned()?;
            if s.r.agent_scanning.contains(&number) {
                return None;
            }
            s.load_agent_cache();
            s.r.agent_scanning.insert(number);
            s.mark(Slice::Prs);
            Some(pr)
        });
        let Some(pr) = pr else { return };
        let provider = self.scan_provider();
        let (budget, timeout) =
            self.read(|s| (s.settings.float("agentScanBudget", 0.75), s.settings.int("agentScanTimeoutMinutes", 7).max(1) as u64 * 60));
        let verdict = match GitHubClient::new(&repo.url).patch(number).await {
            Ok(diff) => AgentScanner::scan(&pr.title, &pr.base, &diff, &State::scan_key_for(&pr), &repo.url, &provider, budget, timeout).await,
            Err(e) => Err(AgentScanError::Failed(e.to_string())),
        };
        self.with_repo(epoch, |s| {
            s.r.agent_scanning.remove(&number);
            match verdict {
                Ok(v) => {
                    s.agent_spend += v.cost_usd.unwrap_or(0.0);
                    s.r.agent_scan_error = None;
                    s.r.agent_failures.remove(&number);
                    s.r.agent_verdicts.insert(number, v.clone());
                    s.record_scan(&pr, &v);
                    s.save_agent_cache();
                    s.recompute_risk(number);
                }
                Err(e @ (AgentScanError::NotSignedIn | AgentScanError::NotInstalled | AgentScanError::NoKey)) => {
                    s.r.agent_scan_error = Some(e.to_string());
                }
                Err(e) => {
                    s.r.agent_failures.insert(number, e.to_string());
                }
            }
            s.mark(Slice::Prs);
        });
    }

    /// Posts the agent's scan to the pull request as a review, as the signed-in `gh` user. Returns why it failed.
    pub async fn post_review(&self, number: i64, body: String, event: Event) -> Option<String> {
        let (epoch, repo) = self.current()?;
        if !self.with(|s| {
            let fresh = s.r.review_posting.insert(number);
            s.mark(Slice::Prs);
            fresh
        }) {
            return None;
        }
        let sent = GitHubClient::new(&repo.url).post_review(number, &body, event).await;
        self.with_repo(epoch, |s| {
            s.r.review_posting.remove(&number);
            s.mark(Slice::Prs);
            match sent {
                Ok(()) => {
                    if let Some(v) = s.r.agent_verdicts.get_mut(&number) {
                        v.posted_at = Some(Utc::now());
                    }
                    s.save_agent_cache();
                    s.recompute_risk(number);
                    None
                }
                Err(e) => Some(first_line(&e.to_string(), "GitHub refused the review.")),
            }
        })
        .flatten()
    }

    /// Merges the two heads in memory (`git merge-tree`) and records whether they really conflict. Nothing is checked out.
    pub async fn check_conflict(&self, a: i64, b: i64) {
        let Some((epoch, repo)) = self.current() else { return };
        let found = self.with(|s| {
            let c = s.r.conflicts.iter().find(|c| c.a == a && c.b == b)?;
            let id = c.id();
            let pa = s.r.pull_requests.iter().find(|p| p.number == a)?.head.clone();
            let pb = s.r.pull_requests.iter().find(|p| p.number == b)?.head.clone();
            if !s.r.conflict_checking.insert(id.clone()) {
                return None;
            }
            s.mark(Slice::Prs);
            Some((id, pa, pb))
        });
        let Some((id, head_a, head_b)) = found else { return };
        let (ra, rb) = tokio::join!(repo.ensure_pr_ref(a, &head_a), repo.ensure_pr_ref(b, &head_b));
        let outcome = match (ra, rb) {
            (Some(ra), Some(rb)) => repo.merge_conflicts(&ra, &rb).await,
            _ => Outcome::CouldNotCheck("A branch isn't available locally and couldn't be fetched.".into()),
        };
        self.with_repo(epoch, |s| {
            s.r.conflict_checking.remove(&id);
            s.r.conflict_checks.insert(id, ConflictCheck { outcome, checked_at: Utc::now() });
            s.mark(Slice::Prs);
        });
    }

    // MARK: Sessions

    /// Indexes this repository's transcripts and its worktrees'. Quick after the first time: unchanged files come from the cache.
    pub async fn load_sessions(&self) {
        let Some((epoch, _)) = self.current() else { return };
        let started = self.with(|s| {
            if s.r.sessions_loading {
                return None;
            }
            let root = s.r.root()?;
            s.r.sessions_loading = true;
            s.mark(Slice::Sessions);
            let extra: Vec<String> = s.r.worktrees.iter().map(|w| w.path.clone()).collect();
            Some((root.clone(), extra, s.paths.session_cache(&root), s.paths.home.join(".claude/projects"), s.r.session_cache.clone()))
        });
        let Some((root, extra, cache_file, transcripts, mut cache)) = started else { return };
        if cache.is_empty() {
            let file = cache_file.clone();
            cache = tokio::task::spawn_blocking(move || SessionIndexer::load_cache(&file)).await.unwrap_or_default();
        }
        let dirs: Vec<PathBuf> = SessionIndexer::transcript_dirs(&root, &extra, &transcripts);
        let result = SessionIndexer::refresh(dirs, cache, |_, _| {}).await;
        if result.scanned + result.resumed > 0 {
            let cache = result.cache.clone();
            tokio::task::spawn_blocking(move || SessionIndexer::save_cache(&cache, &cache_file));
        }
        self.with_repo(epoch, |s| {
            s.r.session_cache = result.cache;
            s.r.sessions = result.sessions;
            s.r.sessions_loading = false;
            s.r.sessions_loaded = true;
            s.recompute_risks();
            s.mark(Slice::Sessions);
        });
    }

    // MARK: Worktrees

    /// Inspects every worktree. Rows appear as each finishes, then the merge status of deleted branches is settled.
    pub async fn load_fleet(&self) {
        let Some((epoch, repo)) = self.current() else { return };
        let token = self.with(|s| {
            s.r.fleet_token += 1;
            s.r.fleet_loading = true;
            s.r.fleet_done = 0;
            s.r.fleet_total = 0;
            s.r.fleet.clear();
            s.mark(Slice::Fleet);
            s.r.fleet_token
        });
        let slug = repo.remote_slug().await.and_then(|u| GitHubClient::slug_from_remote(&u));
        let base = FleetScanner::default_base(&repo).await;
        let gh = GitHubClient::new(&repo.url);
        let (running, merged) = tokio::join!(AgentProcesses::scan(), gh.merged_branches(400));
        let data_ok = merged.is_ok();
        let merged = merged.unwrap_or_default();
        let current = |s: &State| s.r.fleet_token == token;
        let go = self.with_repo(epoch, |s| {
            if !current(s) {
                return false;
            }
            s.r.github_slug = slug;
            s.r.fleet_base = base.clone();
            s.r.fleet_pr_data_ok = data_ok;
            s.r.fleet_merged_prs = merged.clone();
            s.r.fleet_running = running;
            s.mark(Slice::Fleet);
            s.mark(Slice::Repo);
            s.mark(Slice::Inbox);
            true
        });
        if go != Some(true) {
            return;
        }
        let mut scanned = FleetScanner::scan(&repo, &base, &merged, 8, |entry, done, total| {
            self.with_repo(epoch, |s| {
                if current(s) {
                    s.r.fleet.push(entry.clone());
                    s.r.fleet_done = done;
                    s.r.fleet_total = total;
                    s.mark(Slice::Fleet);
                }
            });
        })
        .await;
        if self.read(|s| s.epoch != epoch || !current(s)) {
            return;
        }
        if data_ok {
            scanned = FleetScanner::settle_deleted_branches(scanned, &gh, 6).await;
        }
        self.with_repo(epoch, |s| {
            if current(s) {
                s.r.fleet = scanned;
                s.r.fleet_scanned_at = Some(Utc::now());
                s.r.fleet_loading = false;
                s.mark(Slice::Fleet);
                s.mark(Slice::Inbox);
            }
        });
    }

    /// Removes worktree folders, never branches or commits. Git refuses anything with uncommitted changes.
    pub async fn remove_worktrees(self: &Arc<Self>, paths: Vec<String>) -> Done {
        let Some((_, repo)) = self.current() else { return Ok(()) };
        let mut failed = Vec::new();
        for p in &paths {
            if let Err(e) = repo.remove_worktree(p).await {
                let name = Path::new(p).file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
                failed.push(format!("{name}: {}", first_line(&e.to_string(), "")));
            }
        }
        let _ = self.reload().await;
        self.load_fleet().await;
        if failed.is_empty() {
            return Ok(());
        }
        let plural = if failed.len() == 1 { "" } else { "s" };
        Err(Failure { title: format!("Couldn't remove {} worktree{plural}", failed.len()), message: failed.join("\n"), advice: None })
    }

    pub async fn prune_worktrees(self: &Arc<Self>) -> Done {
        let Some((_, repo)) = self.current() else { return Ok(()) };
        let pruned = repo.prune_worktrees().await.map_err(|e| Failure::new("Couldn't clear stale worktree records", e));
        let _ = self.reload().await;
        self.load_fleet().await;
        pruned
    }

    // MARK: Git

    /// Runs one git action, then reads the repository again. The busy flag stays set through the refresh, so the spinner lasts
    /// until the window shows the new state.
    pub async fn git(self: &Arc<Self>, action: GitAction) -> Done {
        let Some((epoch, repo)) = self.current() else { return Ok(()) };
        let busy = |s: &mut State, on: bool| {
            match action {
                GitAction::Fetch => s.r.fetching = on,
                GitAction::Pull => s.r.pulling = on,
                GitAction::Push => s.r.pushing = on,
                _ => return,
            }
            s.mark(Slice::Repo);
        };
        self.with(|s| busy(s, true));
        let result = match action.run(&repo).await {
            Ok(()) => self.reload().await,
            Err(e) => Err(Failure::new(action.failure_title(), e)),
        };
        self.with_repo(epoch, |s| busy(s, false));
        result
    }

    /// Shows what a pull would bring in: at once from the refs we have, then again after a fetch.
    pub async fn load_pull_preview(&self) {
        let Some((epoch, repo)) = self.current() else { return };
        let token = self.with(|s| {
            s.r.pull_preview_token += 1;
            s.r.pull_preview_error = None;
            s.mark(Slice::Repo);
            s.r.pull_preview_token
        });
        let first = repo.pull_preview(100).await.ok().flatten();
        let go = self.with_repo(epoch, |s| {
            if token != s.r.pull_preview_token {
                return false;
            }
            s.r.pull_preview = first;
            s.r.pull_preview_loaded = true;
            s.r.pull_preview_checking = true;
            s.mark(Slice::Repo);
            true
        });
        if go != Some(true) {
            return;
        }
        let error = repo.fetch_upstream().await.err().map(|e| first_line(&e.to_string(), "Fetch failed"));
        let (preview, last_fetch) = (repo.pull_preview(100).await.ok().flatten(), repo.last_fetch().await);
        self.with_repo(epoch, |s| {
            if token != s.r.pull_preview_token {
                return;
            }
            s.r.pull_preview_error = error;
            if let Some(p) = &preview {
                s.r.behind = p.total_commits as u32;
                s.r.ahead = p.ahead as u32;
            }
            s.r.pull_preview = preview;
            s.r.last_fetch = last_fetch;
            s.r.pull_preview_checking = false;
            s.mark(Slice::Repo);
        });
    }

    pub async fn head_log(&self) -> Vec<Commit> {
        let Some((_, repo)) = self.current() else { return Vec::new() };
        repo.log(300, Some("HEAD")).await.unwrap_or_default()
    }

    /// Writes a page to the temporary folder and opens it with what opens web pages.
    pub fn open_page(&self, name: &str, html: &str) -> std::io::Result<()> {
        let file = std::env::temp_dir().join(name);
        std::fs::write(&file, html)?;
        self.host.open_path(&file);
        Ok(())
    }

    pub async fn select_commit(&self, hash: &str) -> Vec<FileDiff> {
        let Some((_, repo)) = self.current() else { return Vec::new() };
        DiffParser::parse(&repo.show(hash).await.unwrap_or_default())
    }

    pub async fn set_history_scope(self: &Arc<Self>, scope: String) -> Done {
        self.with(|s| {
            s.settings.set("historyScope", scope);
            s.mark(Slice::Settings);
        });
        self.reload().await
    }

    pub async fn commit_facts(&self, sha: &str) -> CommitFacts {
        let Some((_, repo)) = self.current() else { return CommitFacts::default() };
        let (message, on_remote, commits_undone, dirty) =
            tokio::join!(repo.full_message(sha), repo.is_on_remote(sha), repo.commits_ahead_of_target(sha), repo.is_dirty());
        CommitFacts { message, on_remote, commits_undone, dirty }
    }

    pub async fn is_valid_ref_name(&self, name: &str, tag: bool) -> bool {
        let Some((_, repo)) = self.current() else { return false };
        if tag {
            repo.is_valid_tag_name(name).await
        } else {
            repo.is_valid_branch_name(name).await
        }
    }

    /// The diff of one working-tree file. `git diff` prints nothing for files git doesn't track yet, so those are shown as all
    /// additions. With no `staged`, what a commit of the file would contain: its change against the last commit.
    pub async fn file_diff(&self, path: String, staged: Option<bool>, untracked: bool) -> FileDiff {
        let Some((_, repo)) = self.current() else { return empty_diff(&path) };
        if untracked {
            let root = repo.url.clone();
            let p = path.clone();
            return tokio::task::spawn_blocking(move || untracked_diff(&root, &p)).await.unwrap_or_else(|_| empty_diff(&path));
        }
        let text = match staged {
            Some(staged) => repo.diff(&path, staged).await.unwrap_or_default(),
            None => repo.head_diff(&path).await,
        };
        DiffParser::parse(&text).into_iter().next().unwrap_or_else(|| empty_diff(&path))
    }
}

impl State {
    /// Replaces everything that belonged to the repository that was open. Runs and chats still working finish into their files.
    pub fn switch_repository(&mut self) {
        if let Some(root) = self.r.root().filter(|_| self.r.jobs_loaded) {
            let file = self.paths.jobs_file(&root);
            for run in self.r.job_runs.iter().filter(|run| self.run_tasks.contains_key(&run.id)) {
                self.run_files.insert(run.id.clone(), file.clone());
            }
        }
        for (_, watch) in self.external_watch.drain() {
            watch.cancel();
        }
        self.epoch += 1;
        self.r = Repo::new();
    }

    pub fn set_pull_requests(&mut self, prs: Vec<PullRequest>) {
        self.r.stacks = StackDetector::stacks(&prs);
        self.r.pull_requests = prs;
        self.mark(Slice::Prs);
        self.mark(Slice::Inbox);
        self.mark(Slice::Runs);
        self.schedule_listener_check();
    }
}

/// Waits a little, so a burst of changes is handled once.
pub async fn settle(ms: u64) {
    tokio::time::sleep(Duration::from_millis(ms)).await;
}
