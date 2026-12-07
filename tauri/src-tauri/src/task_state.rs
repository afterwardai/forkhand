//! The board: tasks, their runs, the follow-ups the app does by itself (`TaskState.swift`, `LaunchHold.swift`).

use std::{
    path::{Path, PathBuf},
    time::Duration,
};

use chrono::{TimeDelta, Utc};
use forkhand_core::{
    agent_scan::AgentScanError,
    goals::FactoryAgent,
    job_templates::JobChoice,
    jobs::{JobKind, JobRun, JobStatus},
    jobs_write::JobWorktree,
    process::Shell,
    pull_request::Checks,
    tasks::{Brief, FactoryTask, FollowUp, Hold, JobQuestion, Note, NoteKind, TaskBoard, TaskState, TaskStore},
};

use crate::{
    app::{App, Open, Slice, State, Toast, ToastKind},
    app_state::pr_number,
    board_state::Mirror,
    run_jobs::RunRequest,
};

pub struct Worktree {
    pub path: PathBuf,
    pub branch: String,
    pub base: String,
    /// The worktree of an earlier attempt, with its work in it.
    pub resumed: bool,
}

/// The first line of a result worth showing on a card.
pub fn result_line(run: &JobRun) -> String {
    if run.is_html() {
        return "Finished: the report is in the run.".into();
    }
    let text = run
        .output
        .as_deref()
        .unwrap_or("")
        .lines()
        .map(str::trim)
        .find(|l| !l.is_empty() && !l.starts_with('#') && !l.starts_with("---"))
        .unwrap_or("Finished.");
    text.chars().take(280).collect()
}

fn prior_worktree<'a>(runs: impl Iterator<Item = &'a JobRun>) -> Option<(PathBuf, String, String)> {
    for r in runs {
        if let (Some(path), Some(branch), Some(base)) = (&r.worktree, &r.branch, &r.base) {
            // The first run that had one decides, as in the Swift app.
            return Path::new(path).exists().then(|| (PathBuf::from(path), branch.clone(), base.clone()));
        }
    }
    None
}

impl State {
    pub fn load_tasks(&mut self) {
        let Some(root) = self.r.root() else { return };
        self.r.tasks = TaskStore::load(&self.paths.tasks_file(&root));
        self.load_board_config();
        // A task that was running when the app quit has no agent any more: mark it failed, so it can be retried.
        let orphaned: Vec<String> = self
            .r
            .tasks
            .iter()
            .filter(|t| t.state == TaskState::Claimed)
            .filter(|t| {
                !matches!(
                    t.last_run().and_then(|id| self.r.job_run(id)).map(|r| r.status),
                    Some(JobStatus::Running | JobStatus::Queued | JobStatus::Done | JobStatus::Failed)
                )
            })
            .map(|t| t.id.clone())
            .collect();
        for id in orphaned {
            TaskBoard::fail(&id, "The app closed while this was running.", &mut self.r.tasks, Utc::now());
        }
        self.save_tasks();
        // What was waiting for a turn when the app was closed stays waiting until you say so.
        self.r.held_at_launch =
            self.r.tasks.iter().filter(|t| t.state == TaskState::Ready && t.assignee.is_some()).map(|t| t.id.clone()).collect();
        self.r.launch_banner_dismissed = false;
        self.suspend_held_for_paused_agents();
        self.untangle_team_waits();
        let epoch = self.epoch;
        self.spawn(move |app| async move {
            // Anything that came due while the app was closed, then every half minute while this repository is open.
            loop {
                if app.read(|s| s.epoch != epoch) {
                    return;
                }
                app.run_due_follow_ups().await;
                app.renew_board_leases().await;
                tokio::time::sleep(Duration::from_secs(30)).await;
            }
        });
    }

    pub fn save_tasks(&mut self) {
        if let Some(root) = self.r.root() {
            TaskStore::save(&self.r.tasks, &self.paths.tasks_file(&root));
        }
        self.mark(Slice::Board);
    }

    pub fn task(&self, id: &str) -> Option<&FactoryTask> {
        self.r.tasks.iter().find(|t| t.id == id)
    }

    pub fn task_for_run(&self, run_id: &str) -> Option<&FactoryTask> {
        self.r
            .job_run(run_id)
            .and_then(|r| r.task_id.as_deref())
            .and_then(|id| self.task(id))
            .or_else(|| self.r.tasks.iter().find(|t| t.run_ids.iter().any(|r| r == run_id)))
    }

    /// Every run is an attempt at a task. A job started from a button gets its task made here, already claimed.
    pub fn adopt_task(&mut self, run: &JobRun, choice: &str, text: &str) -> String {
        let what = if text.is_empty() {
            run.custom.as_ref().map(|c| c.name.clone()).unwrap_or_else(|| run.kind.summary().to_string())
        } else {
            text.to_string()
        };
        let mut t = FactoryTask::new(run.title.clone(), choice, run.pr_number, Brief::new(what), Vec::new());
        t.state = TaskState::Claimed;
        t.run_ids = vec![run.id.clone()];
        t.thread.push(Note::new(NoteKind::Started, "Agent", "Started.", Utc::now()));
        let id = t.id.clone();
        self.r.tasks.insert(0, t);
        self.save_tasks();
        self.mirror(Mirror::Created { claimed: true }, &id);
        id
    }

    /// A run changed state: move its task. A finished answer that ends in a question holds the task for you.
    pub fn run_status_changed(&mut self, run: &JobRun) {
        self.goal_plan_changed(run);
        if run.status == JobStatus::Done {
            // Before its task is completed, so what it asked for is on the board first.
            self.team_spoke(run);
        }
        self.move_task(run);
        self.refresh_goals();
    }

    fn move_task(&mut self, run: &JobRun) {
        let Some(id) = run.task_id.clone().filter(|id| self.task(id).is_some()) else { return };
        let now = Utc::now();
        match run.status {
            JobStatus::Done => {
                let asked = run.kind.can_ask().then(|| JobQuestion::extract(run.output.as_deref().unwrap_or(""))).flatten();
                if let Some(q) = asked {
                    TaskBoard::block(&id, Hold::NeedsInput, &q.question, &mut self.r.tasks, now);
                    let paused = self.task(&id).and_then(|t| self.agent_for(t)).filter(FactoryAgent::is_paused);
                    if let Some(a) = paused {
                        let why = format!("{} is paused, so this question was cancelled and suspended.", a.name);
                        TaskBoard::suspend(&id, &why, &mut self.r.tasks, now);
                        self.mirror(Mirror::Blocked(q.question, Hold::NeedsInput), &id);
                        self.save_tasks();
                        return;
                    }
                    self.push_toast(Toast {
                        kind: ToastKind::Warning,
                        title: "An agent has a question".into(),
                        detail: Some(q.question.chars().take(120).collect()),
                        open: Some(Open::Decide { focus: Some(format!("task:{id}")) }),
                        undo: Vec::new(),
                    });
                    self.mirror(Mirror::Blocked(q.question, Hold::NeedsInput), &id);
                } else {
                    let line = result_line(run);
                    TaskBoard::complete(&id, &line, &mut self.r.tasks, now);
                    self.mirror(Mirror::Completed(line), &id);
                }
            }
            JobStatus::Failed => {
                let why = run.failure_text();
                TaskBoard::fail(&id, &why, &mut self.r.tasks, now);
                self.mirror(Mirror::Failed(why), &id);
            }
            JobStatus::AwaitingApproval => {
                TaskBoard::block(&id, Hold::AwaitingApproval, "Approve the plan before anything is written.", &mut self.r.tasks, now);
                self.mirror(Mirror::Blocked("A plan is waiting for approval in forkhand.".into(), Hold::AwaitingApproval), &id);
            }
            JobStatus::Running | JobStatus::Queued => {
                let fresh = self
                    .task(&id)
                    .is_none_or(|t| !t.run_ids.contains(&run.id) || t.state != TaskState::Claimed);
                TaskBoard::claim(&id, &run.id, &mut self.r.tasks, now);
                if fresh {
                    self.mirror(Mirror::Claimed, &id);
                }
            }
        }
        self.save_tasks();
        if matches!(run.status, JobStatus::Done | JobStatus::Failed) {
            self.dispatch_tasks();
        }
    }

    pub fn job_choice(&self, job: &str) -> Option<JobChoice> {
        if let Some(id) = job.strip_prefix("custom:") {
            return self.r.custom_jobs.iter().find(|t| t.id == id).cloned().map(JobChoice::Custom);
        }
        if let Some(a) = job.strip_prefix("agent:").and_then(FactoryAgent::named) {
            return Some(JobChoice::Custom(self.agent_template(&a, &a.instructions)));
        }
        JobKind::from_raw(job).map(JobChoice::Builtin)
    }

    /// Puts a task on the board. It starts when everything it needs is done and an agent is free.
    pub fn create_task(&mut self, job: &str, pr: Option<i64>, brief: Brief, needs: Vec<String>, title: Option<String>) -> Option<String> {
        self.load_jobs();
        let choice = self.job_choice(job)?;
        let label = match pr {
            Some(n) => format!("{} · {}", choice.title(), pr_number(n)),
            None => choice.title().to_string(),
        };
        let title = title.unwrap_or_else(|| {
            if brief.what.is_empty() || choice.is_pr() {
                label
            } else {
                format!("{} · {}", choice.title(), brief.what.chars().take(48).collect::<String>())
            }
        });
        let needs = needs.into_iter().filter(|n| self.task(n).is_some()).collect();
        let t = FactoryTask::new(title, choice.id(), pr, brief, needs);
        let id = t.id.clone();
        self.r.tasks.insert(0, t);
        self.save_tasks();
        self.mirror(Mirror::Created { claimed: false }, &id);
        self.dispatch_tasks();
        Some(id)
    }

    /// Starts every task that can start. Slots and the daily budget are enforced by the run itself, which queues or refuses.
    pub fn dispatch_tasks(&mut self) {
        self.untangle_team_waits();
        for t in TaskBoard::next(&self.r.tasks) {
            // The list was taken before anything started; a run refused at once may have dispatched this one already.
            if self.task(&t.id).map(|x| x.state) != Some(TaskState::Ready) || !self.agent_may_take(&t) || self.r.held_at_launch.contains(&t.id) {
                continue;
            }
            let now = Utc::now();
            let Some(choice) = self.agent_choice_for(&t) else {
                TaskBoard::fail(&t.id, "This job no longer exists.", &mut self.r.tasks, now);
                continue;
            };
            let mut pr = None;
            if choice.is_pr() {
                match t.pr_number.filter(|n| self.r.pull_request(*n).is_some()) {
                    Some(n) => pr = Some(n),
                    None => {
                        TaskBoard::fail(&t.id, "Its pull request is closed or not loaded.", &mut self.r.tasks, now);
                        continue;
                    }
                }
            }
            // Mark it before the run exists, so starting it can't start it twice.
            TaskBoard::change(&t.id, &mut self.r.tasks, |t| t.state = TaskState::Claimed);
            let mut request = RunRequest {
                pr_number: pr,
                task: t.brief.text(),
                note: t.assignee.as_deref().and_then(FactoryAgent::named).map(|a| self.persona_note(&a)),
                task_id: Some(t.id.clone()),
                agent: self.agent_for(&t).and_then(|a| a.model),
                by: t.assignee.clone(),
                ..Default::default()
            };
            match choice {
                JobChoice::Builtin(kind) => request.kind = Some(kind),
                JobChoice::Custom(template) => {
                    request.kind = Some(JobKind::Custom);
                    request.template = Some(template);
                }
            }
            match self.run_job(request) {
                Some(run_id) => {
                    // A run refused at once has already moved the task; claiming it again would bring it back to life.
                    let failed = self.r.job_run(&run_id).is_some_and(|r| r.status == JobStatus::Failed);
                    TaskBoard::claim(&t.id, &run_id, &mut self.r.tasks, now);
                    self.mirror(Mirror::Claimed, &t.id);
                    if failed {
                        if let Some(r) = self.r.job_run(&run_id).cloned() {
                            self.run_status_changed(&r);
                        }
                    }
                }
                None => TaskBoard::fail(&t.id, "It couldn't be started.", &mut self.r.tasks, now),
            }
        }
        self.save_tasks();
    }

    /// The steps held since the app opened that are still waiting.
    pub fn launch_held(&self) -> Vec<&FactoryTask> {
        self.r.tasks.iter().filter(|t| self.r.held_at_launch.contains(&t.id) && t.state == TaskState::Ready).collect()
    }

    pub fn resume_held(&mut self) {
        self.r.held_at_launch.clear();
        self.r.launch_banner_dismissed = true;
        self.dispatch_tasks();
    }

    pub fn dismiss_launch_banner(&mut self) {
        self.r.launch_banner_dismissed = true;
        self.mark(Slice::Board);
    }

    /// Your answer to a held task. It goes back to the queue with the question and the answer for the next agent.
    pub fn answer_task(&mut self, id: &str, text: &str) {
        let clean = text.trim();
        let Some(t) = self.task(id) else { return };
        let plan_waiting = t.hold == Some(Hold::AwaitingApproval)
            && t.last_run().and_then(|r| self.r.job_run(r)).is_some_and(|r| r.status == JobStatus::AwaitingApproval);
        if clean.is_empty() || t.state != TaskState::Blocked || plan_waiting {
            return;
        }
        TaskBoard::answer(id, clean, &mut self.r.tasks, Utc::now());
        self.save_tasks();
        self.mirror(Mirror::Answered(clean.to_string()), id);
        self.dispatch_tasks();
    }

    pub fn retry_task(&mut self, id: &str) {
        TaskBoard::retry(id, &mut self.r.tasks);
        self.save_tasks();
        self.mirror(Mirror::Reopened, id);
        self.dispatch_tasks();
    }

    pub fn delete_task(&mut self, id: &str) {
        if let Some(remote) = self.task(id).filter(|t| t.is_open()).and_then(|t| t.board_id.clone()) {
            self.mirror(Mirror::Cancelled { board_id: remote }, id);
        }
        self.r.tasks.retain(|t| t.id != id);
        for t in &mut self.r.tasks {
            t.needs.retain(|n| n != id);
        }
        self.save_tasks();
        self.dispatch_tasks();
    }

    /// After a push: look at the pull request's checks in a few minutes, without anyone asking.
    pub fn schedule_ci_check(&mut self, number: i64, after_seconds: i64) {
        let already = self
            .r
            .tasks
            .iter()
            .any(|t| t.is_open() && t.pr_number == Some(number) && t.follow_up.as_ref().is_some_and(|f| f.action == "check-ci"));
        if already {
            return;
        }
        let n = pr_number(number);
        let mut t = FactoryTask::new(
            format!("Check CI on {n} after the push"),
            "follow-up",
            Some(number),
            Brief::new(format!("Look at the checks on {n} a few minutes after the push. If they fail, offer to run Fix CI.")),
            Vec::new(),
        );
        if let Some(first) = t.thread.first_mut() {
            first.author = "App".into();
        }
        t.follow_up = Some(FollowUp { action: "check-ci".into(), due: Utc::now() + TimeDelta::seconds(after_seconds), tries: 0 });
        self.r.tasks.insert(0, t);
        self.save_tasks();
    }

    fn settle_follow_up(&mut self, t: &FactoryTask) {
        let now = Utc::now();
        let found = t.pr_number.and_then(|n| self.r.pull_requests.iter().find(|p| p.number == n).map(|p| (n, p.checks)));
        let Some((number, checks)) = found else {
            TaskBoard::complete(&t.id, "The pull request is no longer open, so there is nothing to check.", &mut self.r.tasks, now);
            return;
        };
        let n = pr_number(number);
        match checks {
            Checks::Passing => {
                TaskBoard::complete(&t.id, &format!("Checks pass on {n}."), &mut self.r.tasks, now);
                self.toast(ToastKind::Success, "Checks pass", format!("On {n}, after your push."));
            }
            Checks::Failing => {
                TaskBoard::complete(&t.id, &format!("Checks are failing on {n}. A Fix CI task is waiting for your go-ahead."), &mut self.r.tasks, now);
                // Fixing costs money and writes code, so it is offered, not started.
                let mut fix = FactoryTask::new(
                    format!("Fix CI · {n}"),
                    JobKind::FixCI.raw_value(),
                    Some(number),
                    Brief::new("The checks failed after the last push. Find the cause and fix it."),
                    Vec::new(),
                );
                if let Some(first) = fix.thread.first_mut() {
                    first.author = "App".into();
                }
                let id = fix.id.clone();
                self.r.tasks.insert(0, fix);
                TaskBoard::block(
                    &id,
                    Hold::NeedsInput,
                    "The checks failed after your push. Run Fix CI? Answer with anything the agent should know, or just \"yes\".",
                    &mut self.r.tasks,
                    now,
                );
                self.toast(ToastKind::Warning, "Checks failed after your push", format!("A Fix CI task on {n} is waiting for your go-ahead."));
            }
            Checks::Pending | Checks::None => {
                TaskBoard::change(&t.id, &mut self.r.tasks, |x| {
                    if let Some(f) = &mut x.follow_up {
                        f.tries += 1;
                        f.due = now + TimeDelta::seconds(180);
                    }
                });
                if self.task(&t.id).and_then(|t| t.follow_up.as_ref()).is_some_and(|f| f.tries >= 8) {
                    TaskBoard::complete(&t.id, "Checks were still running after half an hour. Look at the pull request.", &mut self.r.tasks, now);
                }
            }
        }
    }
}

impl App {
    pub async fn run_due_follow_ups(self: &std::sync::Arc<Self>) {
        let due = self.read(|s| TaskBoard::due(&s.r.tasks, Utc::now()));
        if due.is_empty() {
            return;
        }
        let Some((epoch, _)) = self.current() else { return };
        self.load_pull_requests().await;
        self.with_repo(epoch, |s| {
            for t in &due {
                s.settle_follow_up(t);
            }
            s.save_tasks();
        });
    }

    /// Where a write job works. A task picked up again carries on in the worktree of its earlier attempt, so work done before a
    /// question isn't lost. Otherwise a new worktree is made from the pull request's head, or from HEAD.
    pub async fn worktree_for_run(&self, repo: &Path, run_id: &str, name: &str, pr: Option<i64>) -> Result<Worktree, String> {
        let (goal, earlier) = self.read(|s| {
            let task = s.task_for_run(run_id);
            // Every step of a goal works in the goal's one worktree, on its one branch.
            let goal = task.and_then(|t| t.goal_id.as_ref()).and_then(|goal| {
                prior_worktree(
                    s.r.tasks.iter().filter(|t| t.goal_id.as_ref() == Some(goal)).flat_map(|t| &t.run_ids).filter(|id| *id != run_id).filter_map(|id| s.r.job_run(id)),
                )
            });
            let earlier = task.and_then(|t| prior_worktree(t.run_ids.iter().rev().filter(|id| *id != run_id).filter_map(|id| s.r.job_run(id))));
            (goal, earlier)
        });
        if let Some((path, branch, base)) = goal {
            return Ok(Worktree { path, branch, base, resumed: false });
        }
        if let Some((path, branch, base)) = earlier {
            return Ok(Worktree { path, branch, base, resumed: true });
        }
        let failed = |e: forkhand_core::process::CommandError| AgentScanError::Failed(e.to_string()).to_string();
        let mut reference = "HEAD";
        if let Some(n) = pr {
            let spec = format!("pull/{n}/head");
            Shell::run("git", &["fetch", "origin", &spec], repo).await.map_err(failed)?;
            reference = "FETCH_HEAD";
        }
        let base = Shell::run("git", &["rev-parse", reference], repo).await.map_err(failed)?.trim().to_string();
        let made = JobWorktree::make(repo, name, &base).await.map_err(failed)?;
        Ok(Worktree { path: made.path, branch: made.branch, base, resumed: false })
    }
}
