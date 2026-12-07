//! The team as you manage it: who is on it, what each may do and spend, and the work each picks up (`AgentTeamState.swift`).

use std::collections::{BTreeSet, HashSet};

use chrono::{Local, Utc};
use forkhand_core::{
    agent_roster::{AgentDesk, AgentRoster, StandingWork, Summary},
    agent_templates::{AgentPersona, AgentTemplate},
    goals::{FactoryAgent, Goals},
    job_templates::{JobChoice, JobTemplateScope},
    jobs::{JobKind, JobRun},
    tasks::{Brief, FactoryTask, Hold, TaskBoard, TaskState},
};

use crate::{
    app::{Slice, State, ToastKind},
    app_state::pr_number,
    board_state::Mirror,
    run_jobs::RunRequest,
};

impl State {
    pub fn load_team(&mut self) {
        AgentRoster::set(AgentRoster::load(&AgentRoster::file_url(Some(&self.paths.support))));
        self.team = AgentRoster::all();
        self.templates = AgentTemplate::load(&AgentTemplate::file_url(Some(&self.paths.support)));
        self.mark(Slice::Team);
        self.spawn(|app| async move { app.rescan_skills().await });
    }

    pub fn persona_note(&self, agent: &FactoryAgent) -> String {
        AgentPersona::note(agent, &self.r.agent_skills, None)
    }

    /// Keeps an agent as a template, to make more like it.
    pub fn save_template(&mut self, agent_id: &str) {
        let Some(a) = FactoryAgent::named(agent_id) else { return };
        let built_in: HashSet<String> = AgentTemplate::built_in().into_iter().map(|t| t.id).collect();
        let id = AgentRoster::id(&a.name, &built_in);
        self.templates.retain(|t| t.id != id);
        self.templates.push(AgentTemplate::from_agent(&a, &id));
        self.store_templates();
        self.toast(ToastKind::Success, "Saved as a template", a.name);
    }

    pub fn delete_template(&mut self, id: &str) {
        self.templates.retain(|t| t.id != id);
        self.store_templates();
    }

    fn store_templates(&mut self) {
        AgentTemplate::save(&self.templates, &AgentTemplate::file_url(Some(&self.paths.support)));
        self.mark(Slice::Team);
    }

    /// Starts a job as one of the team: with its brief and skills, on its model, within its budget, and listed as its work.
    pub fn run_as(&mut self, job: &str, pr: Option<i64>, task: String, agent_id: Option<&str>) -> Option<String> {
        self.load_jobs();
        let choice = self.job_choice(job)?;
        let mut request = RunRequest { pr_number: pr, task, ..Default::default() };
        match choice {
            JobChoice::Builtin(kind) => request.kind = Some(kind),
            JobChoice::Custom(template) => {
                request.kind = Some(JobKind::Custom);
                request.template = Some(template);
            }
        }
        let Some(agent) = agent_id.and_then(FactoryAgent::named) else {
            return self.run_job(request);
        };
        if !self.may_take(&agent) {
            let title = if agent.is_paused() { format!("{} is paused", agent.name) } else { format!("{} has spent today's budget", agent.name) };
            self.toast(ToastKind::Warning, title, "Resume it or raise its budget on its page.".to_string());
            return None;
        }
        request.note = Some(self.persona_note(&agent));
        request.agent = agent.model.clone();
        request.by = Some(agent.id.clone());
        let id = self.run_job(request)?;
        if let Some(task_id) = self.r.job_run(&id).and_then(|r| r.task_id.clone()) {
            TaskBoard::change(&task_id, &mut self.r.tasks, |t| t.assignee = Some(agent.id.clone()));
            self.save_tasks();
        }
        Some(id)
    }

    pub fn owner_of(&self, run: &JobRun) -> Option<FactoryAgent> {
        AgentPersona::owner(run, &self.r.tasks).and_then(|id| FactoryAgent::named(&id))
    }

    /// Saves one agent: a changed built-in one, or one of yours.
    pub fn save_agent(&mut self, agent: FactoryAgent) {
        let mut all = self.team.clone();
        match all.iter_mut().find(|a| a.id == agent.id) {
            Some(a) => *a = agent,
            None => all.push(agent),
        }
        self.store_team(all);
        // Resuming an agent, or raising its budget, may free work that was waiting for it.
        self.dispatch_tasks();
    }

    fn store_team(&mut self, all: Vec<FactoryAgent>) {
        // Only what differs from the app's own agents is kept, so a built-in one you never touched follows the app.
        let built_in = FactoryAgent::built_in();
        let saved: Vec<FactoryAgent> = all.into_iter().filter(|a| !built_in.contains(a)).collect();
        AgentRoster::set(saved.clone());
        AgentRoster::save(&saved, &AgentRoster::file_url(Some(&self.paths.support)));
        self.team = AgentRoster::all();
        self.mark(Slice::Team);
        self.mark(Slice::Board);
    }

    /// Makes a new agent of yours and returns its id.
    pub fn add_agent(&mut self, mut draft: FactoryAgent) -> String {
        let taken: HashSet<String> = self.team.iter().map(|a| a.id.clone()).collect();
        draft.id = AgentRoster::id(&draft.name, &taken);
        draft.custom = Some(true);
        let id = draft.id.clone();
        let mut all = self.team.clone();
        all.push(draft);
        self.store_team(all);
        id
    }

    /// Removes an agent you made, or puts a built-in one back as shipped. Its waiting tasks stay on the board, failed.
    pub fn remove_agent(&mut self, id: &str) {
        let all = self.team.iter().filter(|a| a.id != id).cloned().collect();
        self.store_team(all);
        if FactoryAgent::named(id).is_none() {
            let job = Goals::job(id);
            let waiting: Vec<String> =
                self.r.tasks.iter().filter(|t| t.job == job && t.state == TaskState::Ready).map(|t| t.id.clone()).collect();
            for t in waiting {
                TaskBoard::fail(&t, "Its agent was deleted. Give it to another agent.", &mut self.r.tasks, Utc::now());
            }
            self.save_tasks();
        }
    }

    pub fn set_paused(&mut self, id: &str, paused: bool) {
        if let Some(mut a) = FactoryAgent::named(id) {
            a.paused = paused.then_some(true);
            self.save_agent(a);
        }
        if paused {
            self.suspend_held_for_paused_agents();
        }
    }

    /// A question held for a paused agent has nobody to go back to: it is cancelled and moved to Suspended.
    pub fn suspend_held_for_paused_agents(&mut self) {
        let held: Vec<(String, String)> = self
            .r
            .tasks
            .iter()
            .filter(|t| t.state == TaskState::Blocked && t.hold == Some(Hold::NeedsInput))
            .filter_map(|t| self.agent_for(t).filter(FactoryAgent::is_paused).map(|a| (t.id.clone(), a.name)))
            .collect();
        for (id, name) in &held {
            let why = format!("{name} is paused, so this was cancelled and suspended. Resume it when {name} is back.");
            TaskBoard::suspend(id, &why, &mut self.r.tasks, Utc::now());
        }
        if !held.is_empty() {
            self.save_tasks();
        }
    }

    pub fn suspend_task(&mut self, id: &str, reason: &str) {
        TaskBoard::suspend(id, reason, &mut self.r.tasks, Utc::now());
        self.save_tasks();
    }

    pub fn resume_task(&mut self, id: &str) {
        TaskBoard::resume(id, &mut self.r.tasks);
        self.save_tasks();
    }

    pub fn set_standing(&mut self, id: &str, work: StandingWork, on: bool) {
        let Some(mut a) = FactoryAgent::named(id) else { return };
        let mut list: Vec<String> = a.standing.clone().unwrap_or_default();
        list.retain(|w| w != work.raw_value());
        if on {
            list.push(work.raw_value().to_string());
        }
        a.standing = (!list.is_empty()).then_some(list);
        self.save_agent(a);
        if on {
            self.run_standing_work();
        }
    }

    pub fn agent_for_job(job: &str) -> Option<FactoryAgent> {
        job.strip_prefix("agent:").and_then(FactoryAgent::named)
    }

    pub fn agent_for(&self, t: &FactoryTask) -> Option<FactoryAgent> {
        Self::agent_for_job(&t.job).or_else(|| t.assignee.as_deref().and_then(FactoryAgent::named))
    }

    pub fn desk(&self, id: &str) -> Summary {
        let now = Utc::now();
        let items = AgentDesk::items(id, &self.r.tasks, &self.r.goals, &self.r.job_runs, now, &Local);
        AgentDesk::summary(&items, FactoryAgent::named(id).is_some_and(|a| a.is_paused()), now, &Local)
    }

    fn may_take(&self, agent: &FactoryAgent) -> bool {
        let spent = if agent.per_day_usd.is_none() { 0.0 } else { self.desk(&agent.id).cost_today };
        AgentDesk::may_take(agent, spent)
    }

    /// As far as its agent goes: not paused, and not past its budget for the day.
    pub fn agent_may_take(&self, t: &FactoryTask) -> bool {
        self.agent_for(t).is_none_or(|a| self.may_take(&a))
    }

    /// The agent's own budget for a step, when the run is one of its steps and it has one.
    pub fn agent_budget_for(&self, run: &JobRun) -> Option<f64> {
        self.owner_of(run).and_then(|a| a.per_step_usd)
    }

    /// What a task runs as. A task about a pull request is given the pull request, as a job on one is.
    pub fn agent_choice_for(&self, t: &FactoryTask) -> Option<JobChoice> {
        let Some(a) = Self::agent_for_job(&t.job) else { return self.job_choice(&t.job) };
        let mut template = self.agent_template(&a, &a.instructions);
        if t.pr_number.is_some() {
            template.scope = JobTemplateScope::PullRequest;
        }
        Some(JobChoice::Custom(template))
    }

    /// A task you hand straight to one agent. It starts when the agent is free.
    pub fn give_task(&mut self, text: &str, agent_id: &str) -> Option<String> {
        self.load_jobs();
        let clean = text.trim();
        if clean.is_empty() {
            return None;
        }
        let a = FactoryAgent::named(agent_id)?;
        let title: String = clean.split('\n').find(|l| !l.is_empty()).unwrap_or(clean).chars().take(80).collect();
        let t = FactoryTask::new(title, Goals::job(&a.id), None, Brief::new(clean), Vec::new());
        let id = t.id.clone();
        self.r.tasks.insert(0, t);
        self.save_tasks();
        self.mirror(Mirror::Created { claimed: false }, &id);
        self.dispatch_tasks();
        Some(id)
    }

    // MARK: Standing work

    /// Puts on the board what the team picks up by itself, for the agent you gave that work to. Each pull request is taken once
    /// per kind of work.
    pub fn run_standing_work(&mut self) {
        if self.r.repo.is_none() || !self.scan_provider().ready() {
            return;
        }
        let mut done: BTreeSet<String> = self.settings.strings("standingWorkDone").into_iter().collect();
        let known: HashSet<String> = done.iter().cloned().collect();
        let picks = StandingWork::due(&self.team, &self.inbox_items(), &known, 2);
        if picks.is_empty() {
            return;
        }
        for p in &picks {
            done.insert(p.key());
            let Some(title) = self.r.pull_request(p.pr).map(|pr| pr.title.clone()) else { continue };
            let mut t = FactoryTask::new(
                p.work.task_title(p.pr).replace(&format!("#{}", p.pr), &pr_number(p.pr)),
                Goals::job(&p.agent),
                Some(p.pr),
                Brief::new(p.work.brief(p.pr, &title)),
                Vec::new(),
            );
            if let Some(first) = t.thread.first_mut() {
                first.author = "App".into();
            }
            let (id, task_title) = (t.id.clone(), t.title.clone());
            self.r.tasks.insert(0, t);
            self.mirror(Mirror::Created { claimed: false }, &id);
            let who = FactoryAgent::named(&p.agent).map(|a| a.name).unwrap_or_else(|| "An agent".into());
            self.toast(ToastKind::Info, format!("{who} picked up {task_title}"), title);
        }
        let keep: Vec<String> = done.iter().skip(done.len().saturating_sub(2000)).cloned().collect();
        self.settings.set("standingWorkDone", serde_json::json!(keep));
        self.save_tasks();
        self.dispatch_tasks();
    }
}
