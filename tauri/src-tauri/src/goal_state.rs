//! Goals: a prompt is planned into steps, you approve the plan, and the board runs each step with its agent, in order, on one
//! branch (`GoalState.swift`).

use std::path::{Path, PathBuf};

use chrono::{TimeDelta, Utc};
use forkhand_core::{
    agent_roster::AgentRoster,
    agent_templates::AgentPersona,
    goals::{Earlier, FactoryAgent, FactoryGoal, GoalPlan, GoalState, GoalStore, Goals, Step},
    job_templates::{JobTemplate, JobTemplateScope},
    jobs::{JobKind, JobRun, JobStatus},
    tasks::{FactoryTask, Hold, JobQuestion, NoteKind, TaskState},
    team::{MessageKind, Team, TeamMessage, TeamSignal},
};

use crate::{
    app::{Slice, State, ToastKind},
    board_state::Mirror,
    run_jobs::RunRequest,
};

fn planner() -> JobTemplate {
    JobTemplate {
        id: Goals::PLAN_TEMPLATE_ID.into(),
        name: "Plan".into(),
        icon: "list.bullet.clipboard".into(),
        summary: "Plans a goal into steps".into(),
        scope: JobTemplateScope::Repository,
        instructions: String::new(),
        can_edit: false,
        budget: None,
        is_global: false,
    }
}

impl State {
    pub fn load_goals(&mut self) {
        let Some(root) = self.r.root() else { return };
        self.r.goals = GoalStore::load(&self.paths.goals_file(&root));
        // A goal that was being planned when the app quit has no planner any more.
        let running: Vec<String> = self
            .r
            .job_runs
            .iter()
            .filter(|r| matches!(r.status, JobStatus::Running | JobStatus::Queued))
            .map(|r| r.id.clone())
            .collect();
        for g in self.r.goals.iter_mut().filter(|g| g.state == GoalState::Planning) {
            if g.plan_run.as_ref().is_some_and(|id| running.contains(id)) {
                continue;
            }
            g.state = GoalState::Failed;
            g.error = Some("The app closed while this was being planned. Plan it again.".into());
        }
        self.mark(Slice::Board);
    }

    fn save_goals(&mut self) {
        if let Some(root) = self.r.root() {
            GoalStore::save(&self.r.goals, &self.paths.goals_file(&root));
        }
        self.mark(Slice::Board);
    }

    pub fn goal(&self, id: &str) -> Option<&FactoryGoal> {
        self.r.goals.iter().find(|g| g.id == id)
    }

    fn change_goal(&mut self, id: &str, f: impl FnOnce(&mut FactoryGoal)) {
        if let Some(g) = self.r.goals.iter_mut().find(|g| g.id == id) {
            f(g);
            self.save_goals();
        }
    }

    // MARK: Templates

    /// An agent as a job: the skills it was given go with every step it takes.
    pub fn agent_template(&self, a: &FactoryAgent, instructions: &str) -> JobTemplate {
        let skills = AgentPersona::skills_text(a.skills.as_deref().unwrap_or_default(), &AgentRoster::skills());
        JobTemplate {
            id: Goals::template_id(&a.id),
            name: a.name.clone(),
            icon: a.icon.clone(),
            summary: a.summary.clone(),
            scope: JobTemplateScope::Repository,
            instructions: if skills.is_empty() { instructions.to_string() } else { format!("{instructions}\n\n{skills}") },
            can_edit: a.can_edit,
            budget: None,
            is_global: false,
        }
    }

    /// The template a goal's run is started from, rebuilt from the run: the planner's, or an agent's with what its step needs.
    pub fn goal_template(&self, run: &JobRun) -> Option<JobTemplate> {
        let template_id = run.custom.as_ref()?.template_id.as_str();
        if template_id == Goals::PLAN_TEMPLATE_ID {
            let mut t = planner();
            t.instructions = Goals::planner_instructions(run.task.as_deref().unwrap_or(""), &self.r.display_name());
            return Some(t);
        }
        let agent = FactoryAgent::named(template_id.strip_prefix("agent-")?)?;
        let step = self.task_for_run(&run.id).and_then(|t| {
            let g = self.goal(t.goal_id.as_deref()?)?;
            let step = g.plan.as_ref()?.steps.iter().find(|s| Some(s.n) == t.step)?;
            Some((g, step))
        });
        let Some((g, step)) = step else {
            let mut t = self.agent_template(&agent, &format!("{}\n\n{}", agent.instructions, run.task.as_deref().unwrap_or("")));
            // A task about a pull request, not a step of a goal.
            if run.custom.as_ref().is_some_and(|c| c.scope == JobTemplateScope::PullRequest.raw_value()) {
                t.scope = JobTemplateScope::PullRequest;
            }
            return Some(t);
        };
        // What the steps this one depends on reported, passed on so it doesn't start from nothing.
        let earlier: Vec<Earlier> = step
            .depends_on
            .iter()
            .filter_map(|n| {
                let s: &Step = g.plan.as_ref()?.steps.iter().find(|s| s.n == *n)?;
                let dep = self.task(g.task_id(*n)?)?;
                let result = dep
                    .thread
                    .iter()
                    .rev()
                    .find(|note| note.kind == NoteKind::Result)
                    .map(|note| note.text.clone())
                    .or_else(|| dep.last_run().and_then(|r| self.r.job_run(r)).and_then(|r| r.output.clone()))
                    .unwrap_or_else(|| "Done.".into());
                Some(Earlier {
                    title: s.title.clone(),
                    agent: FactoryAgent::named(&s.agent).map(|a| a.name).unwrap_or_else(|| s.agent.clone()),
                    result: result.chars().take(1200).collect(),
                })
            })
            .collect();
        Some(self.agent_template(&agent, &Goals::step_instructions(&agent, g, step, &earlier, true)))
    }

    /// The worktree a goal's steps share, once the first step that edits has made it.
    pub fn goal_worktree(&self, run_id: &str) -> Option<PathBuf> {
        let goal = self.task_for_run(run_id)?.goal_id.as_deref()?;
        self.r
            .tasks
            .iter()
            .filter(|t| t.goal_id.as_deref() == Some(goal))
            .flat_map(|t| &t.run_ids)
            .filter_map(|id| self.r.job_run(id)?.worktree.as_ref())
            .find(|p| Path::new(p).exists())
            .map(PathBuf::from)
    }

    // MARK: Lifecycle

    fn needs_key(&mut self) -> bool {
        if self.scan_provider().ready() {
            return false;
        }
        self.toast(ToastKind::Warning, "Add an API key first", "Agents need one in Settings.".to_string());
        true
    }

    fn plan(&mut self, prompt: &str) -> Option<String> {
        self.run_job(RunRequest {
            kind: Some(JobKind::Custom),
            task: prompt.to_string(),
            template: Some(planner()),
            ..Default::default()
        })
    }

    /// Takes a prompt and starts planning it. Nothing is built until you approve the plan.
    pub fn start_goal(&mut self, prompt: &str) -> Option<String> {
        let text = prompt.trim();
        if text.is_empty() || self.r.repo.is_none() {
            return None;
        }
        self.load_jobs();
        if self.needs_key() {
            return None;
        }
        let mut g = FactoryGoal::new(text);
        g.plan_run = self.plan(text);
        if g.plan_run.is_none() {
            g.state = GoalState::Failed;
            g.error = Some("The planner couldn't be started.".into());
        }
        let (id, run) = (g.id.clone(), g.plan_run.clone());
        self.r.goals.insert(0, g);
        self.save_goals();
        if let Some(r) = run.and_then(|r| self.r.job_run(&r).cloned()).filter(|r| r.status == JobStatus::Failed) {
            self.goal_plan_changed(&r);
        }
        Some(id)
    }

    /// The planner's run finished: read its plan, and hold the goal for your approval.
    pub fn goal_plan_changed(&mut self, run: &JobRun) {
        if run.custom.as_ref().map(|c| c.template_id.as_str()) != Some(Goals::PLAN_TEMPLATE_ID) {
            return;
        }
        let found = self.r.goals.iter().find(|g| g.plan_run.as_deref() == Some(&run.id) && g.state == GoalState::Planning);
        let Some((id, title)) = found.map(|g| (g.id.clone(), g.title.clone())) else { return };
        match run.status {
            JobStatus::Done => match GoalPlan::parse(run.output.as_deref().unwrap_or("")) {
                Ok(plan) => {
                    let steps = plan.steps.len();
                    self.change_goal(&id, |g| {
                        g.plan = Some(plan);
                        g.state = GoalState::AwaitingApproval;
                        g.error = None;
                    });
                    self.toast(ToastKind::Info, "A plan is ready", format!("{steps} steps for: {title}"));
                    self.notify("A plan is ready for your approval", &title);
                }
                Err(_) => self.change_goal(&id, |g| {
                    g.state = GoalState::Failed;
                    g.error = Some("The planner's answer couldn't be read as a plan. Plan it again.".into());
                }),
            },
            JobStatus::Failed => {
                let why = match run.error.as_deref() {
                    Some(e) if !e.is_empty() => run.failure_text(),
                    _ => "Planning failed.".into(),
                };
                self.change_goal(&id, |g| {
                    g.state = GoalState::Failed;
                    g.error = Some(why);
                });
            }
            _ => {}
        }
    }

    /// A system notification, shown by the host when the app is in the background.
    pub fn notify(&self, title: &str, body: &str) {
        if let Some(app) = self.app() {
            app.host.notify(title, body);
        }
    }

    /// Makes a step of a goal a task, and records which.
    fn add_step_task(&mut self, goal: &mut FactoryGoal, step: &Step, base: chrono::DateTime<Utc>, needs: Vec<String>) {
        let agent = FactoryAgent::named(&step.agent).unwrap_or_else(FactoryAgent::engineer);
        let mut t = FactoryTask::new(step.title.clone(), Goals::job(&agent.id), None, Goals::brief(step), needs);
        t.goal_id = Some(goal.id.clone());
        t.step = Some(step.n);
        // The plan's order is the board's order.
        t.created_at = base + TimeDelta::milliseconds(step.n);
        let id = t.id.clone();
        self.r.tasks.insert(0, t);
        goal.tasks.insert(step.n.to_string(), id.clone());
        self.mirror(Mirror::Created { claimed: false }, &id);
    }

    /// You approved the plan: every step becomes a task, waiting on the steps it depends on.
    pub fn approve_goal(&mut self, id: &str) {
        let Some(mut g) = self.goal(id).filter(|g| g.state == GoalState::AwaitingApproval).cloned() else { return };
        let Some(plan) = g.plan.clone() else { return };
        let base = Utc::now();
        for s in &plan.steps {
            let needs = s.depends_on.iter().filter_map(|n| g.task_id(*n).map(str::to_string)).collect();
            self.add_step_task(&mut g, s, base, needs);
        }
        g.state = GoalState::Running;
        self.change_goal(id, |old| *old = g);
        self.save_tasks();
        self.dispatch_tasks();
    }

    /// Plans the goal again, with what you want changed about the last plan.
    pub fn replan_goal(&mut self, id: &str, note: &str) {
        let found = self
            .goal(id)
            .filter(|g| matches!(g.state, GoalState::AwaitingApproval | GoalState::Failed) && g.tasks.is_empty())
            .map(|g| g.prompt.clone());
        let Some(old) = found else { return };
        if self.needs_key() {
            return;
        }
        let clean = note.trim();
        let prompt = if clean.is_empty() { old } else { format!("{old}\n\nAbout the last plan, the person said: {clean}") };
        let run = self.plan(&prompt);
        let started = run.clone();
        self.change_goal(id, |g| {
            g.state = if run.is_none() { GoalState::Failed } else { GoalState::Planning };
            g.error = run.is_none().then(|| "The planner couldn't be started.".to_string());
            g.plan_run = run;
            if !clean.is_empty() {
                g.prompt = prompt;
            }
        });
        if let Some(r) = started.and_then(|r| self.r.job_run(&r).cloned()).filter(|r| r.status == JobStatus::Failed) {
            self.goal_plan_changed(&r);
        }
    }

    /// Stops a goal: its running step is stopped, steps not started are removed, and what was built stays on its branch.
    pub fn cancel_goal(&mut self, id: &str) {
        let Some(g) = self.goal(id).filter(|g| g.is_open()).cloned() else { return };
        if g.state == GoalState::Planning {
            if let Some(r) = &g.plan_run {
                self.stop_run(r);
            }
        }
        let steps: Vec<FactoryTask> = self.r.tasks.iter().filter(|t| t.goal_id.as_deref() == Some(id)).cloned().collect();
        for t in steps {
            match (t.state, t.last_run()) {
                (TaskState::Claimed, Some(r)) => self.stop_run(r),
                (TaskState::Ready, _) => self.delete_task(&t.id),
                _ => {}
            }
        }
        self.change_goal(id, |g| {
            g.state = GoalState::Cancelled;
            g.settled_at = Some(Utc::now());
        });
        self.save_tasks();
    }

    pub fn delete_goal(&mut self, id: &str) {
        if self.goal(id).is_some_and(|g| !g.is_open()) {
            self.r.goals.retain(|g| g.id != id);
            self.save_goals();
        }
    }

    // MARK: The team

    /// A step finished. If its agent left word for the team, carry it out.
    pub fn team_spoke(&mut self, run: &JobRun) {
        let Some((goal_id, n)) = self.task_for_run(&run.id).and_then(|t| Some((t.goal_id.clone()?, t.step?))) else { return };
        let Some(mut g) = self.goal(&goal_id).filter(|g| g.state == GoalState::Running).cloned() else { return };
        let Some(extracted) = TeamSignal::extract(run.output.as_deref().unwrap_or("")) else { return };
        // The block is for the app; the report reads without it.
        let rest = extracted.rest.clone();
        self.update_run(&run.id, |r| r.output = Some(rest));
        let asking = run.kind.can_ask() && JobQuestion::extract(&extracted.rest).is_some();
        let out = Team::apply(&extracted.signal, n, &mut g, asking, Utc::now());
        let Some(plan) = g.plan.clone() else { return };
        let base = Utc::now();
        for number in &out.added {
            if let Some(s) = plan.steps.iter().find(|s| s.n == *number) {
                self.add_step_task(&mut g, s, base, Vec::new());
            }
        }
        // What each step not yet started waits on is read again from the plan, which the team may just have changed.
        for s in &plan.steps {
            let Some(id) = g.task_id(s.n).map(str::to_string) else { continue };
            let needs: Vec<String> = s.depends_on.iter().filter_map(|d| g.task_id(*d).map(str::to_string)).collect();
            if let Some(t) = self.r.tasks.iter_mut().find(|t| t.id == id && (t.state == TaskState::Ready || s.n == n)) {
                t.needs = needs;
            }
        }
        let title = g.title.clone();
        self.change_goal(&goal_id, |old| *old = g);
        self.save_tasks();
        if !out.added.is_empty() {
            let plural = if out.added.len() == 1 { "" } else { "s" };
            self.toast(ToastKind::Info, format!("The team added {} step{plural}", out.added.len()), title.clone());
        }
        if out.messages.iter().any(|m| m.to == "you") {
            self.notify("The team needs your decision", &title);
        }
    }

    /// A step the team added for a step that is waiting on you cannot wait for that step: it is what that step asked for.
    pub fn untangle_team_waits(&mut self) {
        let mut changed = false;
        for g in self.r.goals.iter().filter(|g| g.state == GoalState::Running) {
            let Some(plan) = &g.plan else { continue };
            let held: Vec<String> = self
                .r
                .tasks
                .iter()
                .filter(|t| t.goal_id.as_deref() == Some(&g.id) && t.state == TaskState::Blocked && t.hold == Some(Hold::NeedsInput))
                .map(|t| t.id.clone())
                .collect();
            if held.is_empty() {
                continue;
            }
            for s in plan.steps.iter().filter(|s| s.added_by.is_some()) {
                let Some(id) = g.task_id(s.n) else { continue };
                if let Some(t) = self.r.tasks.iter_mut().find(|t| t.id == id && t.state == TaskState::Ready) {
                    let before = t.needs.len();
                    t.needs.retain(|n| !held.contains(n));
                    changed |= t.needs.len() != before;
                }
            }
        }
        if changed {
            self.save_tasks();
        }
    }

    /// Your word to the team, or to one agent. It is in the brief of every step that starts after this.
    pub fn post_to_team(&mut self, goal_id: &str, text: &str, to: &str) {
        let clean = text.trim();
        if clean.is_empty() {
            return;
        }
        let Some(open) = self.goal(goal_id).map(|g| g.is_open()) else { return };
        let short: String = clean.chars().take(1200).collect();
        self.change_goal(goal_id, |g| {
            let mut messages = g.messages().to_vec();
            messages.push(TeamMessage::new("you", to, MessageKind::Note, short));
            g.channel = Some(messages);
        });
        // A step that stopped to ask you only runs again when you answer, so what you write to the team is its answer.
        let held = self
            .r
            .tasks
            .iter()
            .find(|t| open && t.goal_id.as_deref() == Some(goal_id) && t.state == TaskState::Blocked && t.hold == Some(Hold::NeedsInput))
            .map(|t| (t.id.clone(), t.title.clone()));
        if let Some((id, title)) = held {
            self.answer_task(&id, clean);
            self.toast(ToastKind::Info, "Sent as the answer", format!("{title} is waiting for you, so your message answers it."));
        }
    }

    /// Brings each running goal's state up to date with its tasks, and says so when one finishes or gets stuck.
    pub fn refresh_goals(&mut self) {
        self.untangle_team_waits();
        // A stuck goal is looked at again too, so retrying its failed step sets it going.
        let watched: Vec<FactoryGoal> = self
            .r
            .goals
            .iter()
            .filter(|g| g.state == GoalState::Running || (g.state == GoalState::Failed && !g.tasks.is_empty()))
            .cloned()
            .collect();
        for g in watched {
            let p = Goals::progress(&g, &self.r.tasks);
            if p.state == g.state {
                continue;
            }
            self.change_goal(&g.id, |x| {
                x.state = p.state;
                if p.state != GoalState::Running {
                    x.settled_at = Some(Utc::now());
                }
            });
            if p.state == GoalState::Done {
                self.toast(ToastKind::Success, "Goal finished", g.title.clone());
                self.notify("The factory finished a goal", &format!("{}. {} steps done. Its branch is ready for you to review.", g.title, p.total));
            } else if p.state == GoalState::Failed {
                self.toast(ToastKind::Warning, "A goal is stuck", format!("A step failed in: {}", g.title));
                self.notify("A goal needs you", &format!("A step failed in: {}", g.title));
            }
        }
    }

    /// The run to open to review what a goal built: the last step that worked in its worktree.
    pub fn goal_review_run(&self, goal_id: &str) -> Option<String> {
        let mut steps: Vec<&FactoryTask> = self.r.tasks.iter().filter(|t| t.goal_id.as_deref() == Some(goal_id)).collect();
        steps.sort_by_key(|t| std::cmp::Reverse(t.step.unwrap_or(0)));
        steps
            .into_iter()
            .flat_map(|t| t.run_ids.iter().rev())
            .filter_map(|id| self.r.job_run(id))
            .find(|r| r.worktree.is_some() && r.branch.is_some())
            .map(|r| r.id.clone())
    }
}
