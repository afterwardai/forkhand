//! Jobs, the factory's rules, readiness and posting results (the second half of `AppState.swift`).

use std::{
    collections::BTreeMap,
    path::{Path, PathBuf},
    sync::Arc,
    time::Duration,
};

use chrono::{DateTime, Local, Utc};
use forkhand_core::{
    agent_choice::AgentChoice,
    agent_scan::AgentScanError,
    diff_parser::DiffParser,
    factory_config::{FactoryConfig, Gate},
    github_client::GitHubClient,
    goals::Goals,
    job_templates::{JobTemplate, JobTemplateScope, JobTemplates},
    jobs::{
        CustomJobInfo, EventSink, Execution, JobContext, JobEvent, JobEventKind, JobGrants, JobKind, JobOutput, JobPrompts, JobRun,
        JobRunner, JobScope, JobStatus, JobStore, JobStream, PRSummary, Post, Prompt, RunOptions, RunResult,
    },
    jobs_write::{JobWorktree, MergeStart, WikiPages},
    pr_report::{self, PRReportFacts},
    pr_status_brief::PRStatusBrief,
    preview_post::PreviewPublisher,
    process::{CancelToken, CaptureOptions, Shell},
    pull_request::{Checks, PullRequest, Review},
    readiness::Readiness,
    run_ledger::RunLedger,
    session_analysis::Redactor,
};
use serde::{Deserialize, Serialize};
use serde_json::json;

use crate::{
    app::{App, Slice, State, ToastKind},
    app_state::{first_line, pr_number},
};

/// Today's money, the way the Mission Control page writes it.
pub fn money(value: f64) -> String {
    if value > 0.0 && value < 0.1 {
        format!("${value:.3}")
    } else {
        format!("${value:.2}")
    }
}

/// What to start a job with.
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct RunRequest {
    pub kind: Option<JobKind>,
    pub pr_number: Option<i64>,
    pub task: String,
    /// A job someone wrote, by id.
    pub template_id: Option<String>,
    #[serde(skip)]
    pub template: Option<JobTemplate>,
    pub note: Option<String>,
    #[serde(skip)]
    pub task_id: Option<String>,
    pub grants: JobGrants,
    pub agent: Option<AgentChoice>,
    /// The agent of the team it runs as.
    pub by: Option<String>,
}

impl RunRequest {
    pub fn new(kind: JobKind, pr_number: Option<i64>) -> Self {
        Self { kind: Some(kind), pr_number, ..Default::default() }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ReadinessPoint {
    /// Seconds since 2001, as Swift's `JSONEncoder` writes a date.
    pub date: f64,
    pub level: i64,
}

pub const REFERENCE_EPOCH: f64 = 978_307_200.0;

/// What a write job leaves behind, as markdown: the agent's own summary, then the branch, the commits and how to take them.
pub fn write_summary(text: &str, branch: &str, commits: &[String], stat: &str, pr_head: Option<&str>) -> String {
    let mut s = format!("{}\n\n---\n\n**Branch** `{branch}`\n\n", JobOutput::markdown(text));
    if commits.is_empty() {
        return s + "The agent made no commits, so there is nothing to push.";
    }
    let lines: Vec<String> = commits
        .iter()
        .map(|c| format!("- `{}` {}", c.chars().take(7).collect::<String>(), c.chars().skip(8).collect::<String>()))
        .collect();
    s += &lines.join("\n");
    if !stat.is_empty() {
        s += &format!("\n\n{stat}");
    }
    match pr_head {
        Some(head) => s += &format!("\n\nTo update the pull request, run `git push origin {branch}:{head}` from the worktree."),
        None => s += "\n\nNothing was pushed. Review the branch, then push it and open a pull request.",
    }
    s
}

fn short_id(id: &str, n: usize) -> String {
    id.chars().take(n).collect()
}

impl State {
    // MARK: Storing runs

    pub fn load_jobs(&mut self) {
        if self.r.jobs_loaded {
            return;
        }
        let Some(root) = self.r.root() else { return };
        self.r.jobs_loaded = true;
        self.r.job_runs = JobStore::load(&self.paths.jobs_file(&root));
        self.mark(Slice::Runs);
        self.load_team();
        self.load_goals();
        self.load_listeners();
        self.resume_external_watches();
        self.spawn(|app| async move { app.load_wiki_vault().await });
        self.load_tasks();
        self.load_factory();
    }

    pub fn runs_changed(&mut self) {
        self.mark(Slice::Runs);
        self.mark(Slice::Board);
        if let Some(app) = self.app() {
            app.save_jobs();
        }
    }

    /// Adds a run that this app does not drive itself (work handed to another tool).
    pub fn insert_run(&mut self, run: JobRun) {
        self.load_jobs();
        self.r.job_runs.insert(0, run);
        self.runs_changed();
    }

    pub fn update_run(&mut self, id: &str, change: impl FnOnce(&mut JobRun)) {
        self.flush_job_events();
        let Some(i) = self.r.job_runs.iter().position(|r| r.id == id) else {
            self.update_run_elsewhere(id, change);
            return;
        };
        let before = self.r.job_runs[i].status;
        change(&mut self.r.job_runs[i]);
        // A run that has stopped keeps what it did.
        if self.r.job_runs[i].status != JobStatus::Running {
            if let Some(live) = self.live.remove(id) {
                self.r.job_runs[i].events.extend(live.events);
            }
        }
        self.emit("run", json!({ "id": id }));
        self.runs_changed();
        if self.r.job_runs[i].status != before {
            let run = self.r.job_runs[i].clone();
            self.run_status_changed(&run);
        }
    }

    /// A run of a repository that is no longer open still finishes into its own file.
    fn update_run_elsewhere(&mut self, id: &str, change: impl FnOnce(&mut JobRun)) {
        let Some(file) = self.run_files.get(id).cloned() else { return };
        let mut runs = JobStore::load(&file);
        let Some(run) = runs.iter_mut().find(|r| r.id == id) else { return };
        change(run);
        if run.status != JobStatus::Running {
            if let Some(live) = self.live.remove(id) {
                run.events.extend(live.events);
            }
            self.run_files.remove(id);
        }
        JobStore::save(&runs, &file);
    }

    pub fn running_count(&self) -> usize {
        RunLedger::running(&self.r.job_runs).len()
    }

    pub fn chat_cost_today(&self) -> f64 {
        let start = RunLedger::start_of_day(Utc::now(), &Local);
        self.r.chats.values().flat_map(|t| &t.messages).filter(|m| m.at >= start).filter_map(|m| m.cost_usd).sum()
    }

    pub fn spent_today(&self) -> f64 {
        RunLedger::totals(&self.r.job_runs, RunLedger::start_of_day(Utc::now(), &Local)).cost + self.chat_cost_today()
    }

    /// The pull request a run is about: the one saved with it, or, for older runs, the open one with that number.
    pub fn pr_summary(&self, run: &JobRun) -> Option<PRSummary> {
        if run.pr.is_some() {
            return run.pr.clone();
        }
        let n = run.pr_number?;
        self.r.pull_requests.iter().find(|p| p.number == n).map(PRSummary::from)
    }

    // MARK: Live steps

    /// Steps and the words being written arrive many times a second; they are gathered and sent together five times a second.
    /// Not saved until the run ends, so a long run doesn't rewrite the file on every step.
    pub fn append_job_event(&mut self, id: &str, event: JobEvent) {
        self.pending_events.entry(id.to_string()).or_default().push(event);
        if self.flush_scheduled {
            return;
        }
        self.flush_scheduled = true;
        self.spawn(|app| async move {
            tokio::time::sleep(Duration::from_millis(200)).await;
            app.with(|s| s.flush_job_events());
        });
    }

    pub fn flush_job_events(&mut self) {
        self.flush_scheduled = false;
        for (id, events) in std::mem::take(&mut self.pending_events) {
            let saved = self.r.job_runs.iter().find(|r| r.id == id).map(|r| r.events.len()).unwrap_or(0);
            let live = self.live.entry(id.clone()).or_default();
            let mut kept = Vec::new();
            for e in events {
                // Words still being written are shown, not kept: the whole message follows as a step of its own.
                live.reply.take(&e, false);
                if e.kind != JobEventKind::Partial && saved + live.events.len() + kept.len() < JobStream::MAX_EVENTS {
                    kept.push(e);
                }
            }
            live.events.extend(kept.iter().cloned());
            let payload = json!({ "runId": id, "events": kept, "reply": live.reply });
            self.emit("run-events", payload);
        }
    }

    // MARK: Factory as code

    pub fn factory_root(&self) -> Option<PathBuf> {
        self.r.root().map(|r| Path::new(&r).join(FactoryConfig::DIR))
    }

    /// Reads `.factory/`. Budgets come from the working copy; gates come from the base branch when it has them, so a pull request
    /// can't loosen its own rules.
    pub fn load_factory(&mut self) {
        let Some(root) = self.factory_root() else { return };
        let mut files = BTreeMap::new();
        for f in FactoryConfig::FILES {
            if let Ok(text) = std::fs::read_to_string(root.join(f)) {
                files.insert(f.to_string(), text);
            }
        }
        // Any other task file is a job someone wrote.
        let task_dir = root.join("tasks");
        let mut names: Vec<String> = std::fs::read_dir(&task_dir)
            .map(|d| d.flatten().map(|e| e.file_name().to_string_lossy().into_owned()).filter(|n| n.ends_with(".yml")).collect())
            .unwrap_or_default();
        names.sort();
        let mut jobs = Vec::new();
        for name in names {
            let Ok(text) = std::fs::read_to_string(task_dir.join(&name)) else { continue };
            if let Some(t) = JobTemplates::parse(name.trim_end_matches(".yml"), &text) {
                jobs.push(t);
            }
            files.insert(format!("tasks/{name}"), text);
        }
        let global = JobTemplates::load(&self.paths.global_jobs(), true);
        self.r.custom_jobs = JobTemplates::merge(&jobs, &global);
        self.r.factory_has_budgets = files.contains_key("budgets.yml");
        let mut config = files.get("budgets.yml").map(|t| FactoryConfig::parse_budgets(t).0).unwrap_or_default();
        if let Some(g) = files.get("gates.yml") {
            config.gates = FactoryConfig::parse_gates(g).0;
        }
        self.r.factory = config;
        self.r.factory_files = files;
        self.mark(Slice::Factory);

        let Some(repo) = self.r.url() else { return };
        let base = self.r.current_branch().and(self.r.pull_requests.first().map(|p| p.base.clone())).unwrap_or_else(|| "main".into());
        let epoch = self.epoch;
        self.spawn(move |app| async move {
            let spec = format!("origin/{base}:.factory/gates.yml");
            let out = Shell::capture("git", &["show", &spec], &repo, CaptureOptions::timeout(15)).await;
            if out.status == 0 {
                let gates = FactoryConfig::parse_gates(&out.stdout).0;
                if !gates.is_empty() {
                    app.with_repo(epoch, |s| {
                        s.r.factory.gates = gates;
                        s.mark(Slice::Factory);
                        s.mark(Slice::Prs);
                    });
                }
            }
        });
    }

    /// A path inside `.factory/`, refusing anything that would leave it.
    fn factory_path(&self, relative: &str) -> Option<PathBuf> {
        let path = Path::new(relative);
        let inside = path.components().all(|c| matches!(c, std::path::Component::Normal(_)));
        self.factory_root().filter(|_| inside && !relative.is_empty()).map(|r| r.join(path))
    }

    pub fn save_factory_file(&mut self, relative: &str, text: &str) -> Result<(), String> {
        let path = self.factory_path(relative).ok_or("That is not a file in .factory/.")?;
        forkhand_core::swift_json::write_atomic(&path, text.as_bytes()).map_err(|e| e.to_string())?;
        self.load_factory();
        Ok(())
    }

    pub fn create_factory_defaults(&mut self) {
        for f in FactoryConfig::FILES {
            if !self.r.factory_files.contains_key(f) {
                let _ = self.save_factory_file(f, &FactoryConfig::starter(f));
            }
        }
    }

    /// The gates a pull request trips, from its changed files (known once its details are loaded).
    pub fn gate_hits(&self, number: i64) -> Vec<Gate> {
        let files: Vec<String> = self.r.pr_details.get(&number).map(|d| d.files.iter().map(|f| f.path.clone()).collect()).unwrap_or_default();
        self.r.factory.hits(&files)
    }

    pub fn readiness_history(&self) -> Vec<ReadinessPoint> {
        let key = format!("readinessHistory:{}", self.r.repo.as_ref().map(|r| r.url.display().to_string()).unwrap_or_default());
        self.settings.decode(&key).unwrap_or_default()
    }

    // MARK: Jobs

    /// What the app already worked out about a pull request, so a job doesn't have to rediscover it.
    pub fn risk_summary(&self, number: i64) -> String {
        let Some(r) = self.r.pr_risks.get(&number) else { return String::new() };
        let mut lines = vec![format!("Risk: {} (file signals {}).", r.tier.title(), r.score)];
        lines.extend(r.signals.iter().take(5).map(|s| format!("- {}{} {}: {}", if s.points > 0 { "+" } else { "" }, s.points, s.title, s.detail)));
        lines.extend(r.floors.iter().take(3).map(|f| format!("- Needs a person: {f}")));
        if let Some(a) = &r.agent {
            lines.push(format!("A previous scan said: {}", a.summary));
        }
        lines.join("\n")
    }

    pub fn conflict_summary(&self, number: i64) -> String {
        self.conflicts_of(number)
            .take(6)
            .map(|c| {
                let files: Vec<&str> = c.real_files().take(3).map(|f| f.path.as_str()).collect();
                format!("#{} ({})", c.other(number), files.join(", "))
            })
            .collect::<Vec<_>>()
            .join("; ")
    }

    fn template_for(&self, run: &JobRun) -> Option<JobTemplate> {
        let id = run.custom.as_ref().map(|c| c.template_id.as_str());
        self.r
            .custom_jobs
            .iter()
            .find(|t| Some(t.id.as_str()) == id)
            .cloned()
            .or_else(|| self.chat_template(run))
            .or_else(|| self.goal_template(run))
    }

    /// Starts a job and returns its run id at once; the run fills in when the agent finishes. If every slot is busy it waits in the
    /// queue, and if today's budget is spent it is refused.
    pub fn run_job(&mut self, request: RunRequest) -> Option<String> {
        self.r.repo.as_ref()?;
        self.load_jobs();
        let template = request.template.clone().or_else(|| {
            request.template_id.as_ref().and_then(|id| self.r.custom_jobs.iter().find(|t| &t.id == id).cloned())
        });
        let kind = request.kind.unwrap_or(JobKind::Custom);
        if kind == JobKind::Custom && template.is_none() {
            return None;
        }
        let pr = request.pr_number.and_then(|n| self.r.pull_request(n).cloned());
        let is_pr = template.as_ref().map(|t| t.scope == JobTemplateScope::PullRequest).unwrap_or(kind.scope() == JobScope::PullRequest);
        let label = template.as_ref().map(|t| t.name.clone()).unwrap_or_else(|| kind.title().to_string());
        let title = if is_pr {
            format!("{label} · {}", pr_number(pr.as_ref().map(|p| p.number).unwrap_or(0)))
        } else {
            format!("{label} · {}", self.r.display_name())
        };
        let mut run = JobRun::new(kind, pr.as_ref().map(|p| p.number), title);
        run.custom = template.as_ref().map(CustomJobInfo::from);
        // What the run may do, kept on the run so its page shows what it had.
        run.note = request.note.clone();
        run.grants = self.effective_grants(&request.grants, request.by.as_deref());
        run.agent = request.agent.clone();
        run.by = request.by.clone();
        if is_pr {
            run.pr = pr.as_ref().map(PRSummary::from);
        }
        let task = request.task.as_str();
        let first = task.split('\n').find(|l| !l.is_empty());
        if kind == JobKind::Implement {
            run.task = Some(task.to_string());
            run.title = format!("Implement · {}", short_id(task, 48));
        }
        let template_id = template.as_ref().map(|t| t.id.clone());
        if template_id.as_deref() == Some(crate::agent_choice_state::CHAT_TEMPLATE_ID) {
            run.task = Some(task.to_string());
            run.title = first.map(|l| short_id(l, 60)).unwrap_or_else(|| "Chat".into());
        }
        // A step of a goal, or the planning of one: the run keeps what it was asked, so it can be started again from the run alone.
        if let Some(tid) = &template_id {
            if tid == Goals::PLAN_TEMPLATE_ID || tid.starts_with("agent-") {
                run.task = Some(task.to_string());
                run.title = if tid == Goals::PLAN_TEMPLATE_ID {
                    format!("Plan · {}", first.map(|l| short_id(l, 52)).unwrap_or_else(|| "goal".into()))
                } else {
                    let step = request.task_id.as_deref().and_then(|id| self.task(id)).map(|t| t.title.clone()).unwrap_or_else(|| "step".into());
                    format!("{} · {step}", template.as_ref().map(|t| t.name.as_str()).unwrap_or("Agent"))
                };
            }
        }
        let id = run.id.clone();
        run.task_id = Some(match &request.task_id {
            Some(t) => t.clone(),
            None => {
                let choice = template_id.as_ref().map(|t| format!("custom:{t}")).unwrap_or_else(|| kind.raw_value().to_string());
                self.adopt_task(&run, &choice, task)
            }
        });
        let daily = self.r.factory.daily_usd;
        if self.spent_today() >= daily {
            run.status = JobStatus::Failed;
            run.finished_at = Some(Utc::now());
            run.error = Some(format!("Today's budget of {} is spent. Raise daily_usd in .factory/budgets.yml to run more.", money(daily)));
            self.r.job_runs.insert(0, run.clone());
            self.runs_changed();
            self.run_status_changed(&run);
            return Some(id);
        }
        if self.running_count() as i64 >= self.r.factory.slots {
            run.status = JobStatus::Queued;
            self.r.queued_jobs.insert(id.clone(), (kind, pr));
            self.r.job_runs.insert(0, run);
            self.runs_changed();
            return Some(id);
        }
        self.r.job_runs.insert(0, run);
        self.runs_changed();
        self.start_run(&id, kind, pr, template);
        Some(id)
    }

    /// Starts the oldest queued runs while there are free slots.
    pub fn drain_queue(&mut self) {
        while (self.running_count() as i64) < self.r.factory.slots && self.spent_today() < self.r.factory.daily_usd {
            let next = self
                .r
                .job_runs
                .iter()
                .filter(|r| r.status == JobStatus::Queued && self.r.queued_jobs.contains_key(&r.id))
                .min_by_key(|r| r.started_at)
                .map(|r| r.id.clone());
            let Some(id) = next else { break };
            let Some((kind, pr)) = self.r.queued_jobs.remove(&id) else { break };
            self.update_run(&id, |r| {
                r.status = JobStatus::Running;
                r.started_at = Utc::now();
            });
            self.start_run(&id, kind, pr, None);
        }
    }

    pub fn cancel_queued(&mut self, id: &str) {
        self.r.queued_jobs.remove(id);
        self.update_run(id, |r| fail_run(r, "Cancelled before it started."));
    }

    fn start_run(&mut self, id: &str, kind: JobKind, pr: Option<PullRequest>, given: Option<JobTemplate>) {
        let Some(repo) = self.r.url() else { return };
        let Some(run) = self.r.job_run(id).cloned() else { return };
        let budget = self.agent_budget_for(&run).unwrap_or_else(|| {
            if self.r.factory_has_budgets {
                self.r.factory.per_run_usd
            } else {
                (self.settings.float("agentScanBudget", 0.75) * 2.0).max(1.0)
            }
        });
        let work = Work {
            id: id.to_string(),
            kind,
            repo,
            name: self.r.display_name(),
            budget,
            task: run.task.clone().unwrap_or_default(),
            note: run.note.clone(),
            grants: run.grants.clone(),
            agent: run.agent.clone(),
            answers: self.task_for_run(id).map(|t| t.answers()).unwrap_or_default(),
            wiki: WikiPages::context(&self.wiki_pages(), 9000),
            is_pr: run.is_pr_scope(),
            template: self.template_for(&run).or(given),
            pr,
            epoch: self.epoch,
            cancel: CancelToken::new(),
        };
        self.run_tasks.insert(id.to_string(), work.cancel.clone());
        self.spawn(move |app| async move { app.perform_run(work).await });
    }

    /// The person approved (or edited) the plan: now the agent may write, in its own worktree.
    pub fn approve_plan(&mut self, id: &str, plan: String) {
        let Some(repo) = self.r.url() else { return };
        let Some(run) = self.r.job_run(id).cloned().filter(|r| r.status == JobStatus::AwaitingApproval) else { return };
        let budget = if self.r.factory_has_budgets {
            self.r.factory.per_run_usd * 2.0
        } else {
            (self.settings.float("agentScanBudget", 0.75) * 3.0).max(2.0)
        };
        let wiki = WikiPages::context(&self.wiki_pages(), 9000);
        let prior = run.cost_usd.unwrap_or(0.0);
        let cancel = CancelToken::new();
        self.run_tasks.insert(id.to_string(), cancel.clone());
        self.update_run(id, |r| {
            r.status = JobStatus::Running;
            r.output = Some(plan.clone());
        });
        let id = id.to_string();
        self.spawn(move |app| async move {
            let built = tokio::select! {
                _ = cancel.cancelled() => Err("You stopped it.".to_string()),
                r = app.implement(&id, &repo, &run, &plan, &wiki, budget, prior, cancel.clone()) => r,
            };
            app.finish_run(&id, built.err());
        });
    }

    /// Stops a running run. Its agent is ended at once; what it had already written stays in its worktree.
    pub fn stop_run(&mut self, id: &str) {
        // Work in another tool: stop watching it, the tool is yours to close.
        if self.r.job_run(id).is_some_and(|r| r.external.is_some()) {
            self.finish_external(id);
            return;
        }
        if let Some(token) = self.run_tasks.get(id) {
            token.cancel();
        }
    }

    pub fn reject_plan(&mut self, id: &str) {
        self.update_run(id, |r| fail_run(r, "You declined the plan."));
    }

    pub fn delete_run(&mut self, id: &str) {
        self.r.job_runs.retain(|r| r.id != id);
        self.live.remove(id);
        self.r.queued_jobs.remove(id);
        self.runs_changed();
    }

    pub fn record_post(&mut self, id: &str, kind: &str, url: Option<String>) {
        self.update_run(id, |r| r.posts.push(Post { kind: kind.to_string(), url, at: Utc::now() }));
    }
}

fn fail_run(r: &mut JobRun, why: &str) {
    r.status = JobStatus::Failed;
    r.error = Some(why.to_string());
    r.finished_at = Some(Utc::now());
}

fn finish(r: &mut JobRun, output: String, result: &RunResult) {
    r.status = JobStatus::Done;
    r.output = Some(output);
    r.model = result.model.clone();
    r.cost_usd = result.cost;
    r.denials = result.denials.clone();
    r.finished_at = Some(Utc::now());
}

/// Everything a run needs, taken when it starts so a change of repository or settings doesn't reach into it.
struct Work {
    id: String,
    kind: JobKind,
    repo: PathBuf,
    name: String,
    budget: f64,
    task: String,
    note: Option<String>,
    grants: JobGrants,
    agent: Option<AgentChoice>,
    answers: String,
    wiki: String,
    is_pr: bool,
    template: Option<JobTemplate>,
    pr: Option<PullRequest>,
    epoch: u64,
    cancel: CancelToken,
}

impl App {
    pub fn event_sink(self: &Arc<Self>, id: &str) -> EventSink {
        let app = Arc::downgrade(self);
        let id = id.to_string();
        Arc::new(move |event| {
            if let Some(app) = app.upgrade() {
                app.with(|s| s.append_job_event(&id, event));
            }
        })
    }

    fn finish_run(&self, id: &str, error: Option<String>) {
        self.with(|s| {
            s.run_tasks.remove(id);
            if let Some(message) = error {
                s.update_run(id, |r| fail_run(r, &first_line(&message, "The job failed.")));
            }
            s.drain_queue();
        });
    }

    async fn perform_run(self: Arc<Self>, work: Work) {
        let cancel = work.cancel.clone();
        let done = tokio::select! {
            _ = cancel.cancelled() => Err("You stopped it.".to_string()),
            r = self.run_work(&work) => r,
        };
        // A run stopped part-way also ends the process it started.
        let done = if cancel.is_cancelled() { Err("You stopped it.".to_string()) } else { done };
        self.finish_run(&work.id, done.err());
    }

    async fn run_prompt(
        self: &Arc<Self>,
        work: &Work,
        prompt: &Prompt,
        budget: f64,
        cwd: Option<PathBuf>,
        write: bool,
    ) -> Result<RunResult, String> {
        let provider = self.provider_for(work.agent.as_ref());
        let mut options = RunOptions::new(budget);
        options.cwd = cwd;
        options.write = write;
        options.grants = work.grants.clone();
        options.cancel = Some(work.cancel.clone());
        let sink = self.event_sink(&work.id);
        JobRunner::run(prompt, work.kind, &work.repo, &provider, options, move |e| sink(e)).await.map_err(|e| e.to_string())
    }

    /// Records a finished run and counts what it cost.
    fn complete(&self, id: &str, output: String, result: &RunResult) {
        self.with(|s| {
            s.agent_spend += result.cost.unwrap_or(0.0);
            s.update_run(id, |r| finish(r, output, result));
        });
    }

    fn set_worktree(&self, id: &str, branch: &str, path: &Path, base: &str, push_to: Option<String>) {
        let (branch, path, base) = (branch.to_string(), path.display().to_string(), base.to_string());
        self.with(|s| {
            s.update_run(id, |r| {
                r.branch = Some(branch);
                r.worktree = Some(path);
                r.base = Some(base);
                r.push_to = push_to;
            })
        });
    }

    async fn run_work(self: &Arc<Self>, work: &Work) -> Result<(), String> {
        let gh = GitHubClient::new(&work.repo);
        let id = work.id.as_str();
        let run_id = format!("r-{}", short_id(id, 6));
        let note = work.note.as_deref();
        let qa = work.answers.as_str();
        let mut ctx = JobContext::default();
        if let Some(pr) = work.pr.as_ref().filter(|_| work.is_pr) {
            ctx = gh.job_context(pr.number).await.map_err(|e| e.to_string())?;
            (ctx.risk_summary, ctx.conflict_summary) = self.read(|s| (s.risk_summary(pr.number), s.conflict_summary(pr.number)));
            ctx.status = self.status_brief(pr).await;
            if matches!(work.kind, JobKind::VisualizePR | JobKind::ReviewPR) {
                ctx.report = Some(self.report_facts(pr, &ctx, &work.repo).await);
            }
        }
        ctx.repo_name = work.name.clone();
        let need_pr = |why: &str| work.pr.clone().ok_or_else(|| why.to_string());

        match work.kind {
            JobKind::Custom => {
                let Some(t) = &work.template else {
                    return Err(AgentScanError::Failed("This job's file in .factory/tasks/ was deleted or can't be read.".into()).to_string());
                };
                let mut prompt = JobPrompts::custom(t, &ctx, &run_id).with(note).answered(qa, false).asking();
                if !work.wiki.is_empty() {
                    prompt = Prompt::new(format!("{}\n\nWiki context:\n{}", prompt.instructions, work.wiki), prompt.stdin);
                }
                let budget = t.budget.unwrap_or(work.budget);
                if !t.can_edit {
                    // A read-only step of a goal reads the goal's worktree, so it sees what the steps before it built.
                    let cwd = self.read(|s| s.goal_worktree(id));
                    let r = self.run_prompt(work, &prompt, budget, cwd, false).await?;
                    self.complete(id, JobOutput::markdown(&r.text), &r);
                } else {
                    // A job that edits works in its own worktree. Nothing is pushed.
                    let head = work.pr.as_ref().filter(|_| work.is_pr).map(|p| p.head.clone());
                    let number = work.pr.as_ref().filter(|_| work.is_pr).map(|p| p.number);
                    let name = format!("{}-{}", t.id, short_id(id, 6));
                    let wt = self.worktree_for_run(&work.repo, id, &name, number).await?;
                    if wt.resumed {
                        prompt = prompt.answered("", true);
                    }
                    self.set_worktree(id, &wt.branch, &wt.path, &wt.base, head.clone());
                    let r = self.run_prompt(work, &prompt, budget, Some(wt.path.clone()), true).await?;
                    let (commits, stat) = JobWorktree::result(&wt.path, &wt.base).await;
                    self.complete(id, write_summary(&r.text, &wt.branch, &commits, &stat, head.as_deref()), &r);
                }
            }
            JobKind::Implement => {
                // Step one is read-only: a plan. Nothing is written until the person approves it.
                let prompt = JobPrompts::plan(&work.task, &work.wiki).with(note).answered(qa, false).asking();
                let r = self.run_prompt(work, &prompt, work.budget, None, false).await?;
                self.with(|s| {
                    s.agent_spend += r.cost.unwrap_or(0.0);
                    s.update_run(id, |run| {
                        run.status = JobStatus::AwaitingApproval;
                        run.output = Some(JobOutput::markdown(&r.text));
                        run.model = r.model.clone();
                        run.cost_usd = r.cost;
                        run.denials = r.denials.clone();
                    });
                });
            }
            JobKind::ResolveFeedback => {
                let pr = need_pr("Choose a pull request to resolve feedback on.")?;
                self.load_feedback(pr.number, true).await;
                let briefing = self.read(|s| s.r.feedback.get(&pr.number).filter(|f| f.has_open_feedback()).map(|f| f.briefing(14_000)));
                ctx.feedback = briefing.ok_or("There is no unresolved feedback on this pull request.")?;
                let name = format!("feedback-{}-{}", pr.number, short_id(id, 6));
                let wt = self.worktree_for_run(&work.repo, id, &name, Some(pr.number)).await?;
                self.set_worktree(id, &wt.branch, &wt.path, &wt.base, Some(pr.head.clone()));
                let prompt = JobPrompts::resolve_feedback(&ctx, &run_id).with(note).answered(qa, wt.resumed).asking();
                let r = self.run_prompt(work, &prompt, work.budget, Some(wt.path.clone()), true).await?;
                let (commits, stat) = JobWorktree::result(&wt.path, &wt.base).await;
                self.complete(id, write_summary(&r.text, &wt.branch, &commits, &stat, Some(&pr.head)), &r);
            }
            JobKind::ResolveConflicts => {
                let pr = need_pr("Choose a pull request to resolve.")?;
                let name = format!("conflicts-{}-{}", pr.number, short_id(id, 6));
                let wt = self.worktree_for_run(&work.repo, id, &name, Some(pr.number)).await?;
                self.set_worktree(id, &wt.branch, &wt.path, &wt.base, Some(pr.head.clone()));
                let sink = self.event_sink(id);
                // The merge itself is done here, so the agent is never given permission to merge: it only edits what stopped it.
                sink(JobEvent::new(JobEventKind::Tool, None, "Merge", format!("{} into {}", pr.base, pr.head)));
                match JobWorktree::start_merge(&wt.path, &pr.base).await.map_err(|e| e.to_string())? {
                    MergeStart::UpToDate => {
                        let text = format!("The branch already has everything on `{}`, so there is nothing to merge. If GitHub still shows a conflict, fetch and look again: it may be out of date.", pr.base);
                        self.with(|s| {
                            s.update_run(id, |r| {
                                r.status = JobStatus::Done;
                                r.output = Some(text);
                                r.finished_at = Some(Utc::now());
                            })
                        });
                    }
                    MergeStart::Clean => {
                        let (commits, stat) = JobWorktree::result(&wt.path, &wt.base).await;
                        let said = format!("`{}` merged into the branch with no conflicts, so no agent was needed.", pr.base);
                        let output = write_summary(&said, &wt.branch, &commits, &stat, Some(&pr.head));
                        self.with(|s| {
                            s.update_run(id, |r| {
                                r.status = JobStatus::Done;
                                r.output = Some(output);
                                r.cost_usd = Some(0.0);
                                r.finished_at = Some(Utc::now());
                            })
                        });
                    }
                    MergeStart::Conflicts(files) => {
                        let plural = if files.len() == 1 { "" } else { "s" };
                        sink(JobEvent::new(
                            JobEventKind::ToolResult,
                            None,
                            "Result",
                            format!("Conflicts in {} file{plural}:\n{}", files.len(), files.join("\n")),
                        ));
                        let prompt = JobPrompts::resolve_conflicts(&ctx, &files, &run_id).with(note).answered(qa, false).asking();
                        let r = self.run_prompt(work, &prompt, work.budget, Some(wt.path.clone()), true).await?;
                        let left = JobWorktree::unmerged_at(&wt.path).await;
                        let (commits, stat) = JobWorktree::result(&wt.path, &wt.base).await;
                        let still = if left.is_empty() {
                            String::new()
                        } else {
                            let names: Vec<String> = left.iter().map(|f| format!("`{f}`")).collect();
                            format!("\n\n**Still conflicted:** {}. The merge is not committed.", names.join(", "))
                        };
                        let output = write_summary(&format!("{}{still}", r.text), &wt.branch, &commits, &stat, Some(&pr.head));
                        self.complete(id, output, &r);
                    }
                }
            }
            JobKind::FixCI => {
                let pr = need_pr("Choose a pull request to fix.")?;
                let mut detail = self.read(|s| s.r.pr_details.get(&pr.number).cloned());
                if detail.is_none() {
                    detail = gh.detail(pr.number).await.ok();
                }
                ctx.failing = detail.map(|d| d.failing.into_iter().map(|f| f.name).collect()).unwrap_or_default();
                let name = format!("fix-ci-{}-{}", pr.number, short_id(id, 6));
                let wt = self.worktree_for_run(&work.repo, id, &name, Some(pr.number)).await?;
                self.set_worktree(id, &wt.branch, &wt.path, &wt.base, Some(pr.head.clone()));
                let prompt = JobPrompts::fix_ci(&ctx, &run_id).with(note).answered(qa, wt.resumed).asking();
                let r = self.run_prompt(work, &prompt, work.budget, Some(wt.path.clone()), true).await?;
                let (commits, stat) = JobWorktree::result(&wt.path, &wt.base).await;
                self.complete(id, write_summary(&r.text, &wt.branch, &commits, &stat, Some(&pr.head)), &r);
            }
            kind => {
                let execution = Execution {
                    repo_name: work.name.clone(),
                    repo: work.repo.clone(),
                    provider: self.provider_for(work.agent.as_ref()),
                    budget_usd: work.budget,
                    note: work.note.clone(),
                    cancel: Some(work.cancel.clone()),
                    on_event: self.event_sink(id),
                };
                let result = JobRunner::execute(kind, &ctx, &execution).await.map_err(|e| e.to_string())?;
                let (output, model) = (result.output.clone(), result.model.clone());
                self.with(|s| {
                    s.agent_spend += result.cost;
                    s.update_run(id, |r| {
                        r.status = JobStatus::Done;
                        r.output = Some(result.output);
                        r.text = result.text;
                        r.review = result.review;
                        r.model = result.model;
                        r.cost_usd = Some(result.cost);
                        r.finished_at = Some(Utc::now());
                    });
                });
                // A finished wiki is written to its vault, which is what the Wiki page reads from then on.
                if kind == JobKind::Wiki && self.read(|s| s.epoch == work.epoch) {
                    self.write_wiki_vault(WikiPages::decode(&output), model).await;
                }
            }
        }
        Ok(())
    }

    #[allow(clippy::too_many_arguments)]
    async fn implement(
        self: &Arc<Self>,
        id: &str,
        repo: &Path,
        run: &JobRun,
        plan: &str,
        wiki: &str,
        budget: f64,
        prior: f64,
        cancel: CancelToken,
    ) -> Result<(), String> {
        let base = Shell::run("git", &["rev-parse", "HEAD"], repo).await.map_err(|e| e.to_string())?.trim().to_string();
        let made = JobWorktree::make(repo, &format!("implement-{}", short_id(id, 8)), &base).await.map_err(|e| e.to_string())?;
        self.set_worktree(id, &made.branch, &made.path, &base, None);
        let prompt = JobPrompts::implement(run.task.as_deref().unwrap_or(""), plan, &format!("r-{}", short_id(id, 6)), wiki).asking();
        let mut options = RunOptions::new(budget);
        options.cwd = Some(made.path.clone());
        options.write = true;
        options.grants = run.grants.clone();
        options.cancel = Some(cancel);
        let provider = self.provider_for(run.agent.as_ref());
        let sink = self.event_sink(id);
        let r = JobRunner::run(&prompt, JobKind::Implement, repo, &provider, options, move |e| sink(e)).await.map_err(|e| e.to_string())?;
        let (commits, stat) = JobWorktree::result(&made.path, &base).await;
        let output = write_summary(&r.text, &made.branch, &commits, &stat, None);
        self.with(|s| {
            s.agent_spend += r.cost.unwrap_or(0.0);
            s.update_run(id, |run| {
                finish(run, output, &r);
                run.cost_usd = Some(prior + r.cost.unwrap_or(0.0));
            });
        });
        Ok(())
    }

    /// A line or two about where a pull request stands, for a prompt.
    pub async fn status_brief(&self, pr: &PullRequest) -> String {
        let (live, mut failing, feedback, clashes, repo) = self.read(|s| {
            (
                s.r.pull_request(pr.number).cloned().unwrap_or_else(|| pr.clone()),
                s.r.pr_details.get(&pr.number).map(|d| d.failing.clone()).unwrap_or_default(),
                s.r.feedback_summaries.get(&pr.number).cloned(),
                s.conflict_summary(pr.number),
                s.r.url(),
            )
        });
        if live.checks == Checks::Failing && failing.is_empty() {
            if let Some(repo) = repo {
                if let Ok(d) = GitHubClient::new(repo).detail(pr.number).await {
                    failing = d.failing;
                }
            }
        }
        PRStatusBrief::text(&live, &failing, feedback.as_ref(), &clashes, Utc::now())
    }

    /// The numbers behind a pull request visual: what the app already knows, plus the file list if it hasn't been read yet.
    async fn report_facts(&self, pr: &PullRequest, ctx: &JobContext, repo: &Path) -> PRReportFacts {
        let gh = GitHubClient::new(repo);
        let (mut detail, patches) = self.read(|s| (s.r.pr_details.get(&pr.number).cloned(), s.r.pr_patches.get(&pr.number).cloned()));
        if detail.is_none() {
            detail = gh.detail(pr.number).await.ok();
        }
        // The code shown in the report comes from the diff, so make sure it is here.
        let diffs = match patches.filter(|p| !p.is_empty()) {
            Some(p) => Some(p),
            None => match gh.patch(pr.number).await {
                Ok(text) => {
                    let parsed = DiffParser::parse(&text);
                    self.with(|s| s.r.pr_patches.insert(pr.number, parsed.clone()));
                    Some(parsed)
                }
                Err(_) => None,
            },
        };
        let mut f = PRReportFacts::new(pr.number, &pr.title, &pr.author, &pr.base, &pr.head, pr.additions, pr.deletions, ctx.commits.len() as i64);
        f.files = detail
            .map(|d| {
                d.risk()
                    .into_iter()
                    .map(|r| pr_report::File { path: r.path, additions: r.additions, deletions: r.deletions, category: r.category, score: r.score })
                    .collect()
            })
            .unwrap_or_default();
        f.checks = match pr.checks {
            Checks::Passing => "Passing",
            Checks::Failing => "Failing",
            Checks::Pending => "Running",
            Checks::None => "None reported",
        }
        .to_string()
        .into();
        f.review = match pr.review {
            Review::Approved => "Approved",
            Review::ChangesRequested => "Changes requested",
            Review::Required => "Review required",
            Review::None => "No review yet",
        }
        .to_string()
        .into();
        f.is_draft = pr.is_draft;
        if let Some(d) = diffs {
            f.diffs = d;
        }
        self.read(|s| {
            f.risk = s.r.pr_risks.get(&pr.number).cloned();
            if let Some(stack) = s.r.stacks.iter().find(|st| st.is_stacked() && st.entries.iter().any(|e| e.pr.number == pr.number)) {
                f.stack = stack
                    .entries
                    .iter()
                    .map(|e| pr_report::StackPeer { number: e.pr.number, title: e.pr.title.clone(), current: e.pr.number == pr.number })
                    .collect();
            }
            f.clashes = s
                .conflicts_of(pr.number)
                .take(6)
                .map(|c| {
                    let other = c.other(pr.number);
                    pr_report::Clash {
                        number: other,
                        title: s.r.pull_requests.iter().find(|p| p.number == other).map(|p| p.title.clone()).unwrap_or_default(),
                        files: c.real_files().map(|x| x.path.clone()).collect(),
                    }
                })
                .collect();
        });
        f
    }

    // MARK: Posting a result

    fn begin_posting(&self, run_id: &str) -> Option<(u64, PathBuf, i64)> {
        self.with(|s| {
            let repo = s.r.url()?;
            let n = s.r.job_run(run_id)?.pr_number?;
            if !s.r.job_posting.insert(run_id.to_string()) {
                return None;
            }
            s.mark(Slice::Runs);
            Some((s.epoch, repo, n))
        })
    }

    /// Ends a post: records it and says so, or returns why GitHub refused it.
    fn end_posting(&self, epoch: u64, run_id: &str, kind: &str, done: Result<Option<String>, String>, title: &str, number: i64) -> Option<String> {
        self.with_repo(epoch, |s| {
            s.r.job_posting.remove(run_id);
            s.mark(Slice::Runs);
            match done {
                Ok(link) => {
                    let url = link.or_else(|| s.r.pr_url(number));
                    s.record_post(run_id, kind, url);
                    s.toast(ToastKind::Success, title, format!("On {}.", pr_number(number)));
                    None
                }
                Err(e) => Some(e),
            }
        })
        .flatten()
    }

    /// Posts markdown to the pull request as a comment. Returns why it failed.
    pub async fn post_job_comment(&self, run_id: &str, body: &str) -> Option<String> {
        let (epoch, repo, n) = self.begin_posting(run_id)?;
        let done = GitHubClient::new(&repo)
            .comment(n, &Redactor::redact(body))
            .await
            .map_err(|e| first_line(&e.to_string(), "GitHub refused the comment."));
        self.end_posting(epoch, run_id, "comment", done, "Comment posted", n)
    }

    /// Replaces the pull request's description.
    pub async fn apply_job_description(&self, run_id: &str, body: &str) -> Option<String> {
        let (epoch, repo, n) = self.begin_posting(run_id)?;
        let done = GitHubClient::new(&repo)
            .set_body(n, &Redactor::redact(body))
            .await
            .map(|()| None)
            .map_err(|e| first_line(&e.to_string(), "GitHub refused the change."));
        self.end_posting(epoch, run_id, "description", done, "Description updated", n)
    }

    /// Publishes the captured image to the repository's preview branch and comments on the pull request with it.
    pub async fn post_preview(&self, run_id: &str, png: Vec<u8>, text: &str) -> Option<String> {
        let (epoch, repo, n) = self.begin_posting(run_id)?;
        let done = match self.ensure_slug().await {
            None => Err("This repository has no GitHub remote, so there is nowhere to post the preview.".to_string()),
            Some(slug) => {
                let gh = GitHubClient::new(&repo);
                let path = PreviewPublisher::path(n, Utc::now());
                let message = format!("Preview of #{n}");
                let call = |args: Vec<String>, stdin: Option<String>| {
                    let gh = &gh;
                    async move { gh.gh_with_stdin(args, stdin).await }
                };
                let published = PreviewPublisher::publish(&png, &path, &slug, &message, call).await;
                match published {
                    Ok(url) => gh.comment(n, &PreviewPublisher::comment_body("PR preview", text, &url)).await,
                    Err(e) => Err(e),
                }
                .map_err(|e| first_line(&e.to_string(), "GitHub refused the preview."))
            }
        };
        self.end_posting(epoch, run_id, "preview", done, "Preview posted", n)
    }

    // MARK: Readiness and history

    /// Scores the repository from its files, off the runtime's threads, and remembers the level so the chart can show it.
    pub async fn scan_readiness(&self) {
        let Some((epoch, repo)) = self.current() else { return };
        let go = self.with(|s| {
            if s.r.readiness_scanning {
                return false;
            }
            s.r.readiness_scanning = true;
            s.mark(Slice::Factory);
            true
        });
        if !go {
            return;
        }
        let url = repo.url.clone();
        let report = tokio::task::spawn_blocking(move || Readiness::scan(&url, 20_000)).await.ok();
        self.with_repo(epoch, |s| {
            s.r.readiness_scanning = false;
            if let Some(report) = report {
                let key = format!("readinessHistory:{}", repo.url.display());
                let mut history = s.readiness_history();
                let today = |p: &ReadinessPoint| {
                    DateTime::from_timestamp((p.date + REFERENCE_EPOCH) as i64, 0)
                        .is_some_and(|d| d.with_timezone(&Local).date_naive() == Local::now().date_naive())
                };
                if history.last().is_some_and(today) {
                    history.pop();
                }
                history.push(ReadinessPoint { date: Utc::now().timestamp_millis() as f64 / 1000.0 - REFERENCE_EPOCH, level: report.level() as i64 });
                let start = history.len().saturating_sub(60);
                s.settings.set(&key, serde_json::to_value(&history[start..]).unwrap_or_default());
                s.r.readiness = Some(report);
            }
            s.mark(Slice::Factory);
        });
    }

    /// The last few changes to `.factory/`, for the Factory page.
    pub async fn load_factory_history(&self) {
        let Some((epoch, repo)) = self.current() else { return };
        let out = Shell::capture(
            "git",
            &["log", "-6", "--format=%h|%s|%an|%ar", "--", FactoryConfig::DIR],
            &repo.url,
            CaptureOptions::timeout(15),
        )
        .await;
        self.with_repo(epoch, |s| {
            s.r.factory_history = out.stdout.lines().map(str::to_string).collect();
            s.mark(Slice::Factory);
        });
    }
}
