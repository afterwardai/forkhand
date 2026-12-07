//! The state the Swift `AppState` held, and the one way to change it.
//!
//! `AppState` lives on the main actor: one thread changes it, and async work interleaves at each `await`. Here that is a mutex held
//! only for short synchronous sections, never across an `await`. Every change goes through [`App::with`], which then tells the window
//! which slices changed. Work that outlives a repository switch is dropped by comparing `epoch`.

use std::{
    collections::{BTreeMap, BTreeSet, HashMap, HashSet},
    path::PathBuf,
    sync::{Arc, Mutex, MutexGuard, Weak},
    time::{Duration, Instant},
};

use chrono::{DateTime, Utc};
use forkhand_core::{
    activity::{ActivityFilter, ActivitySummary, CommitStat},
    agent_choice::AgentChoice,
    agent_roster::AgentRoster,
    agent_scan::AgentVerdict,
    agent_templates::{AgentSkill, AgentTemplate},
    chat::{ChatThread, LiveReply},
    conflict_radar::{ConflictCheck, PRConflict},
    diff_parser::FileDiff,
    factory_config::FactoryConfig,
    feedback::{FeedbackSummary, PRFeedback},
    fleet::{FleetEntry, Running},
    git_repository::GitRepository,
    github_client::MergedPR,
    goals::{FactoryAgent, FactoryGoal},
    graph_layout::GraphRow,
    harness::Harness,
    job_templates::JobTemplate,
    jobs::{JobContext, JobEvent, JobKind, JobRun},
    jobs_write::{Info, WikiPage},
    listeners::Listener,
    local_work::LocalWork,
    model_catalog::ModelInfo,
    models::{Branch, FileChange, Worktree},
    pr_commits::PRCommit,
    pr_detail::{InlineComment, PRDetail},
    pr_risk::{FileHistory, PRRisk},
    process::CancelToken,
    pull_preview::{PullPreview, PushPreview},
    pull_request::{PRStack, PullRequest},
    readiness::ReadinessReport,
    save_coalescer::SaveCoalescer,
    session_indexer::Cache,
    sessions::AgentSession,
    tasks::FactoryTask,
    working_changes::StashEntry,
};
use serde::Serialize;
use serde_json::{json, Value};

use crate::{host::Host, paths::Paths, settings::Settings};

/// The parts of the state the window mirrors. Each is sent whole when anything in it changes.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Slice {
    Settings,
    Repo,
    History,
    Prs,
    Runs,
    Factory,
    Board,
    Team,
    Inbox,
    Fleet,
    Activity,
    Models,
    Sessions,
    Wiki,
    Notes,
}

impl Slice {
    pub const ALL: [Slice; 15] = [
        Slice::Settings,
        Slice::Repo,
        Slice::History,
        Slice::Prs,
        Slice::Runs,
        Slice::Factory,
        Slice::Board,
        Slice::Team,
        Slice::Inbox,
        Slice::Fleet,
        Slice::Activity,
        Slice::Models,
        Slice::Sessions,
        Slice::Wiki,
        Slice::Notes,
    ];

    /// Other slices with values derived from this one, sent along with it.
    fn also(self) -> &'static [Slice] {
        match self {
            // Posted reviews, desks, decisions, goal reviews and wiki pages are all read from the runs.
            Slice::Runs => &[Slice::Prs, Slice::Team, Slice::Inbox, Slice::Factory, Slice::Wiki],
            // Marked when tasks, goals or the board link change.
            Slice::Board => &[Slice::Factory, Slice::Team, Slice::Inbox],
            // Marked when agents or listeners change, or tools are found.
            Slice::Team => &[Slice::Factory, Slice::Settings],
            Slice::Prs => &[Slice::Repo, Slice::Inbox, Slice::Fleet],
            _ => &[],
        }
    }

    pub fn name(self) -> &'static str {
        match self {
            Slice::Settings => "settings",
            Slice::Repo => "repo",
            Slice::History => "history",
            Slice::Prs => "prs",
            Slice::Runs => "runs",
            Slice::Factory => "factory",
            Slice::Board => "board",
            Slice::Team => "team",
            Slice::Inbox => "inbox",
            Slice::Fleet => "fleet",
            Slice::Activity => "activity",
            Slice::Models => "models",
            Slice::Sessions => "sessions",
            Slice::Wiki => "wiki",
            Slice::Notes => "notes",
        }
    }
}

/// Where a toast or notification leads when clicked.
#[derive(Debug, Clone, Serialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum Open {
    Decide { focus: Option<String> },
    Run { id: String },
    Pr { number: i64 },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum ToastKind {
    Success,
    Info,
    Warning,
    Error,
    Loading,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Toast {
    pub kind: ToastKind,
    pub title: String,
    pub detail: Option<String>,
    pub open: Option<Open>,
    /// Runs that can still be taken back from the toast: cancelled while queued, stopped once running.
    pub undo: Vec<String>,
}

/// Words of a run that has not stopped yet. They join the run when it does.
#[derive(Debug, Default, Clone)]
pub struct Live {
    pub events: Vec<JobEvent>,
    pub reply: LiveReply,
}

/// Everything that belongs to the open repository. Replaced when another repository is opened.
#[derive(Default)]
pub struct Repo {
    pub repo: Option<GitRepository>,
    pub rows: Vec<GraphRow>,
    pub head_sha: Option<String>,
    pub head_ancestors: HashSet<String>,
    pub branches: Vec<Branch>,
    pub changes: Vec<FileChange>,
    pub ahead: u32,
    pub behind: u32,
    pub worktrees: Vec<Worktree>,
    pub last_fetch: Option<DateTime<Utc>>,
    pub fetching: bool,
    pub pulling: bool,
    pub pushing: bool,
    pub loading: bool,
    pub data_version: u64,
    pub pull_preview: Option<PullPreview>,
    pub pull_preview_checking: bool,
    pub pull_preview_loaded: bool,
    pub pull_preview_error: Option<String>,
    pub pull_preview_token: u64,
    pub push_preview: Option<PushPreview>,
    pub push_preview_checking: bool,
    pub push_preview_loaded: bool,
    pub stashes: Vec<StashEntry>,
    pub branch_rules: HashMap<String, usize>,
    pub author_name: String,
    pub author_email: String,
    pub github_slug: Option<String>,

    pub pull_requests: Vec<PullRequest>,
    pub stacks: Vec<PRStack>,
    pub pr_error: Option<String>,
    pub pr_loading: bool,
    pub pr_risks: BTreeMap<i64, PRRisk>,
    pub risk_scanning: bool,
    pub risk_done: usize,
    pub risk_total: usize,
    pub risk_token: u64,
    pub file_history: Option<FileHistory>,
    pub conflicts: Vec<PRConflict>,
    pub conflict_checks: BTreeMap<String, ConflictCheck>,
    pub conflict_checking: BTreeSet<String>,
    pub linked_prs: BTreeMap<i64, PullRequest>,
    pub pr_details: BTreeMap<i64, PRDetail>,
    pub pr_comments: BTreeMap<i64, Vec<InlineComment>>,
    pub pr_patches: BTreeMap<i64, Vec<FileDiff>>,
    pub pr_detail_loading: BTreeSet<i64>,
    pub pr_detail_error: BTreeMap<i64, String>,
    pub feedback: BTreeMap<i64, PRFeedback>,
    pub feedback_summaries: BTreeMap<i64, FeedbackSummary>,
    pub feedback_loading: BTreeSet<i64>,
    pub feedback_error: BTreeMap<i64, String>,
    pub pr_commits: BTreeMap<i64, Vec<PRCommit>>,
    pub pr_commits_loading: BTreeSet<i64>,
    pub review_posting: BTreeSet<i64>,
    pub agent_verdicts: BTreeMap<i64, AgentVerdict>,
    pub agent_scanning: BTreeSet<i64>,
    pub agent_scan_error: Option<String>,
    pub agent_cache_loaded: bool,
    pub agent_failures: BTreeMap<i64, String>,
    pub pr_action_busy: BTreeMap<i64, String>,
    pub local_work: HashMap<String, LocalWork>,
    pub closed_prs: BTreeMap<i64, String>,
    pub chat_contexts: HashMap<i64, JobContext>,
    pub live_checked: BTreeMap<i64, DateTime<Utc>>,

    pub job_runs: Vec<JobRun>,
    pub jobs_loaded: bool,
    pub queued_jobs: HashMap<String, (JobKind, Option<PullRequest>)>,
    pub job_posting: BTreeSet<String>,
    pub worktree_info: BTreeMap<String, Info>,
    pub worktree_busy: BTreeSet<String>,

    pub factory: FactoryConfig,
    pub factory_files: BTreeMap<String, String>,
    pub factory_has_budgets: bool,
    pub custom_jobs: Vec<JobTemplate>,
    pub factory_history: Vec<String>,
    pub readiness: Option<ReadinessReport>,
    pub readiness_scanning: bool,

    pub goals: Vec<FactoryGoal>,
    pub tasks: Vec<FactoryTask>,
    pub held_at_launch: BTreeSet<String>,
    pub launch_banner_dismissed: bool,
    pub listeners: Vec<Listener>,
    /// Goes up at each change, so a burst of changes is one look.
    pub listener_check: u64,
    pub board: crate::board_state::BoardLink,
    pub agent_skills: Vec<AgentSkill>,

    pub chats: BTreeMap<String, ChatThread>,
    pub chats_loaded: bool,
    pub chat_agents: HashMap<String, AgentChoice>,

    pub github_user: Option<String>,
    pub inbox_merged_heads: BTreeSet<String>,
    pub inbox_loading: bool,

    pub fleet: Vec<FleetEntry>,
    pub fleet_running: Vec<Running>,
    pub fleet_merged_prs: HashMap<String, MergedPR>,
    pub fleet_pr_data_ok: bool,
    pub fleet_base: String,
    pub fleet_loading: bool,
    pub fleet_done: usize,
    pub fleet_total: usize,
    pub fleet_scanned_at: Option<DateTime<Utc>>,
    pub fleet_token: u64,

    pub activity_days: u32,
    pub activity_all_branches: bool,
    pub activity_ignore_generated: bool,
    pub activity_filter: ActivityFilter,
    pub activity_loading: bool,
    pub activity_error: Option<String>,
    pub activity_summary: Option<ActivitySummary>,
    pub activity_commits: Vec<CommitStat>,
    pub activity_token: u64,
    /// The range, branches and data version `activity_commits` was read for.
    pub activity_read: Option<(u32, bool, u64)>,

    pub sessions: Vec<AgentSession>,
    pub sessions_loading: bool,
    pub sessions_loaded: bool,
    pub session_cache: Cache,

    pub vault_pages: Vec<WikiPage>,
}

impl Repo {
    pub fn new() -> Self {
        Self { activity_days: 30, activity_all_branches: true, activity_ignore_generated: true, fleet_pr_data_ok: true, ..Default::default() }
    }

    /// The main working tree, which names the repository and keys its stored files.
    pub fn root(&self) -> Option<String> {
        self.worktrees.first().map(|w| w.path.clone()).or_else(|| self.repo.as_ref().map(|r| r.url.display().to_string()))
    }

    pub fn url(&self) -> Option<PathBuf> {
        self.repo.as_ref().map(|r| r.url.clone())
    }

    pub fn name(&self) -> String {
        self.repo.as_ref().and_then(|r| r.url.file_name()).map(|n| n.to_string_lossy().into_owned()).unwrap_or_else(|| "No repository".into())
    }

    /// The repository's name is its main working tree's folder; worktrees are named by their own folder.
    pub fn display_name(&self) -> String {
        self.worktrees.first().map(|w| w.name().to_string()).unwrap_or_else(|| self.name())
    }

    pub fn current_branch(&self) -> Option<String> {
        self.branches.iter().find(|b| !b.is_remote && b.is_current).map(|b| b.name.clone())
    }

    pub fn current_pr(&self) -> Option<&PullRequest> {
        let branch = self.current_branch()?;
        self.pull_requests.iter().find(|p| p.head == branch)
    }

    pub fn pull_request(&self, number: i64) -> Option<&PullRequest> {
        self.pull_requests.iter().find(|p| p.number == number).or_else(|| self.linked_prs.get(&number))
    }

    pub fn job_run(&self, id: &str) -> Option<&JobRun> {
        self.job_runs.iter().find(|r| r.id == id)
    }

    pub fn pr_url(&self, number: i64) -> Option<String> {
        self.github_slug.as_ref().map(|s| format!("https://github.com/{s}/pull/{number}"))
    }
}

pub struct State {
    pub app: Weak<App>,
    pub paths: Paths,
    pub settings: Settings,
    /// Goes up when another repository is opened.
    pub epoch: u64,
    pub r: Repo,

    pub team: Vec<FactoryAgent>,
    pub templates: Vec<AgentTemplate>,
    pub skill_pack_busy: Option<String>,

    pub models: Vec<ModelInfo>,
    pub models_loading: bool,
    pub models_error: Option<String>,
    pub models_fetched_at: Option<DateTime<Utc>>,
    pub open_code_models: Vec<ModelInfo>,
    /// Read once per launch: every keyring read of an unsigned build can raise a password prompt.
    pub scan_key: Option<String>,
    pub open_code_key: Option<String>,

    pub agent_spend: f64,
    pub harnesses: Vec<Harness>,
    pub harnesses_checked: bool,

    /// The work behind each running run and chat reply, kept so it can be stopped. Survives a repository switch.
    pub run_tasks: HashMap<String, CancelToken>,
    /// Runs started in a repository that is no longer open, and the file each is saved in.
    pub run_files: HashMap<String, PathBuf>,
    pub live: HashMap<String, Live>,
    pub pending_events: HashMap<String, Vec<JobEvent>>,
    pub flush_scheduled: bool,
    pub chat_tasks: HashMap<String, CancelToken>,
    pub chat_busy: HashMap<String, String>,
    pub chat_live: HashMap<String, LiveReply>,
    pub external_watch: HashMap<String, CancelToken>,

    pub live_remaining: Option<i64>,
    pub live_reset: Option<DateTime<Utc>>,
    pub live_sync: crate::live_sync_state::SyncBox,

    /// What the window is showing, for live sync.
    pub ui: Ui,

    dirty: BTreeSet<Slice>,
    outbox: Vec<(&'static str, Value)>,
}

#[derive(Debug, Default, Clone, serde::Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Ui {
    pub watched_pr: Option<i64>,
    pub section: String,
    pub active: bool,
}

impl State {
    pub fn mark(&mut self, slice: Slice) {
        self.dirty.insert(slice);
    }

    pub fn emit(&mut self, event: &'static str, payload: Value) {
        self.outbox.push((event, payload));
    }

    /// A strong handle for work started from inside a locked section.
    pub fn app(&self) -> Option<Arc<App>> {
        self.app.upgrade()
    }

    /// Starts async work that needs the app.
    pub fn spawn<F, Fut>(&self, work: F)
    where
        F: FnOnce(Arc<App>) -> Fut + Send + 'static,
        Fut: std::future::Future<Output = ()> + Send + 'static,
    {
        if let Some(app) = self.app() {
            tokio::spawn(work(app));
        }
    }

    /// Confirms something that finished. The window decides how long it stays.
    pub fn toast(&mut self, kind: ToastKind, title: impl Into<String>, detail: impl Into<Option<String>>) {
        self.push_toast(Toast { kind, title: title.into(), detail: detail.into(), open: None, undo: Vec::new() });
    }

    pub fn push_toast(&mut self, toast: Toast) {
        let payload = serde_json::to_value(&toast).unwrap_or(Value::Null);
        self.emit("toast", payload);
    }

    /// A pull request's detail, patch or feedback changed.
    pub fn pr_changed(&mut self, number: i64) {
        self.emit("pr", json!({ "number": number }));
    }

    pub fn chat_changed(&mut self, key: &str) {
        self.emit("chat", json!({ "key": key }));
    }
}

pub struct App {
    state: Mutex<State>,
    pub host: Arc<dyn Host>,
    pub paths: Paths,
    saver: SaveCoalescer,
    /// Orders writes of the jobs file.
    jobs_write: Arc<Mutex<()>>,
    rev: std::sync::atomic::AtomicU64,
    started: Instant,
}

impl App {
    pub fn new(paths: Paths, settings: Settings, host: Arc<dyn Host>) -> Arc<App> {
        Arc::new_cyclic(|weak: &Weak<App>| {
            let saved = weak.clone();
            let templates = AgentTemplate::load(&AgentTemplate::file_url(Some(&paths.support)));
            let state = State {
                app: weak.clone(),
                paths: paths.clone(),
                epoch: 0,
                r: Repo::new(),
                team: AgentRoster::all(),
                templates,
                skill_pack_busy: None,
                models: settings.decode("scanModelsCache").unwrap_or_default(),
                models_loading: false,
                models_error: None,
                models_fetched_at: None,
                open_code_models: settings.decode("openCodeModelsCache").unwrap_or_default(),
                scan_key: None,
                open_code_key: None,
                agent_spend: 0.0,
                harnesses: Vec::new(),
                harnesses_checked: false,
                run_tasks: HashMap::new(),
                run_files: HashMap::new(),
                live: HashMap::new(),
                pending_events: HashMap::new(),
                flush_scheduled: false,
                chat_tasks: HashMap::new(),
                chat_busy: HashMap::new(),
                chat_live: HashMap::new(),
                external_watch: HashMap::new(),
                live_remaining: None,
                live_reset: None,
                live_sync: Default::default(),
                ui: Ui { active: true, ..Default::default() },
                dirty: BTreeSet::new(),
                outbox: Vec::new(),
                settings,
            };
            App {
                state: Mutex::new(state),
                host,
                paths,
                saver: SaveCoalescer::new(Duration::from_secs(1), move || {
                    if let Some(app) = saved.upgrade() {
                        app.write_jobs();
                    }
                }),
                jobs_write: Arc::new(Mutex::new(())),
                rev: Default::default(),
                started: Instant::now(),
            }
        })
    }

    pub fn uptime(&self) -> Duration {
        self.started.elapsed()
    }

    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// Reads without telling the window anything.
    pub fn read<R>(&self, f: impl FnOnce(&State) -> R) -> R {
        f(&self.lock())
    }

    /// Changes the state, then sends what changed. Each slice carries a number that only goes up, so a late event never
    /// overwrites a newer one.
    pub fn with<R>(&self, f: impl FnOnce(&mut State) -> R) -> R {
        let (result, events) = {
            let mut state = self.lock();
            let result = f(&mut state);
            let mut events: Vec<(&'static str, Value)> = Vec::new();
            let mut dirty = std::mem::take(&mut state.dirty);
            for slice in dirty.clone() {
                dirty.extend(slice.also());
            }
            for slice in dirty {
                let rev = self.rev.fetch_add(1, std::sync::atomic::Ordering::SeqCst) + 1;
                events.push(("state", json!({ "slice": slice.name(), "rev": rev, "data": crate::snapshot::slice(&state, slice) })));
            }
            events.append(&mut state.outbox);
            (result, events)
        };
        for (name, payload) in events {
            self.host.emit(name, payload);
        }
        result
    }

    /// Like `with`, but only when the same repository is still open.
    pub fn with_repo<R>(&self, epoch: u64, f: impl FnOnce(&mut State) -> R) -> Option<R> {
        self.with(|s| (s.epoch == epoch).then(|| f(s)))
    }

    /// The open repository and the number that says it is still the same one.
    pub fn current(&self) -> Option<(u64, GitRepository)> {
        self.read(|s| s.r.repo.clone().map(|r| (s.epoch, r)))
    }

    pub fn snapshot(&self) -> Value {
        let state = self.lock();
        let rev = self.rev.load(std::sync::atomic::Ordering::SeqCst);
        let slices: serde_json::Map<String, Value> =
            Slice::ALL.iter().map(|&s| (s.name().to_string(), crate::snapshot::slice(&state, s))).collect();
        json!({ "rev": rev, "slices": slices })
    }

    /// Asks for the runs to be saved; a burst of changes becomes one write a second.
    pub fn save_jobs(&self) {
        self.saver.request();
    }

    /// Writes any save that is waiting. Never call this inside `with`.
    pub fn flush_jobs(&self) {
        self.saver.flush();
        drop(self.jobs_write.lock());
    }

    fn write_jobs(&self) {
        // Held from the copy to the write, so two saves land in the order they were taken.
        let _order = self.jobs_write.lock().unwrap_or_else(|p| p.into_inner());
        let data = self.read(|s| s.r.root().filter(|_| s.r.jobs_loaded).map(|root| (s.paths.jobs_file(&root), s.r.job_runs.clone())));
        if let Some((path, runs)) = data {
            forkhand_core::jobs::JobStore::save(&runs, &path);
        }
    }
}
