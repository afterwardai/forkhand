//! `AgentRoster.swift`: the team as you manage it, the work it picks up by itself, and what one agent has on its desk.

use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, PoisonError};

use chrono::{DateTime, TimeZone, Utc};
use serde::{Deserialize, Serialize};

use crate::agent_templates::AgentSkill;
use crate::goals::{FactoryAgent, FactoryGoal, Goals};
use crate::inbox::{InboxItem, InboxKind};
use crate::jobs::{prefix, JobRun};
use crate::swift_json;
use crate::tasks::{FactoryTask, NoteKind, TaskBoard, TaskState};

static SAVED: Mutex<Vec<FactoryAgent>> = Mutex::new(Vec::new());
static SKILLS: Mutex<Vec<AgentSkill>> = Mutex::new(Vec::new());

/// The agents the app comes with, your changes to them, and the agents you made. Kept in one file for this computer.
pub struct AgentRoster;

impl AgentRoster {
    /// What was saved. Set when the app loads it and whenever you change the team.
    pub fn set(agents: Vec<FactoryAgent>) {
        *SAVED.lock().unwrap_or_else(PoisonError::into_inner) = agents;
    }

    pub fn all() -> Vec<FactoryAgent> {
        Self::merged(&SAVED.lock().unwrap_or_else(PoisonError::into_inner))
    }

    /// The skills found on this computer, for code that tells an agent about the ones it was given.
    pub fn skills() -> Vec<AgentSkill> {
        SKILLS.lock().unwrap_or_else(PoisonError::into_inner).clone()
    }

    pub fn set_skills(skills: Vec<AgentSkill>) {
        *SKILLS.lock().unwrap_or_else(PoisonError::into_inner) = skills;
    }

    /// The built-in agents in their order, each replaced by its saved version when there is one, then your own.
    pub fn merged(saved: &[FactoryAgent]) -> Vec<FactoryAgent> {
        let built_in = FactoryAgent::built_in();
        let ids: HashSet<String> = built_in.iter().map(|a| a.id.clone()).collect();
        let mut out: Vec<FactoryAgent> =
            built_in.into_iter().map(|b| saved.iter().find(|a| a.id == b.id).cloned().unwrap_or(b)).collect();
        out.extend(saved.iter().filter(|a| !ids.contains(&a.id)).cloned());
        out
    }

    /// An id for a new agent from its name: lower case, words joined by hyphens, and never one that is taken.
    pub fn id(name: &str, taken: &HashSet<String>) -> String {
        let lower = name.to_lowercase();
        let words: Vec<&str> = lower.split(|c: char| !c.is_alphanumeric()).filter(|w| !w.is_empty()).collect();
        let base = if words.is_empty() { "agent".to_string() } else { prefix(&words.join("-"), 32).to_string() };
        if !taken.contains(&base) {
            return base;
        }
        (2..).map(|i| format!("{base}-{i}")).find(|id| !taken.contains(id)).unwrap_or(base)
    }

    /// `base` replaces `<Application Support>/forkhand`.
    pub fn file_url(base: Option<&Path>) -> PathBuf {
        base.map_or_else(swift_json::app_support, Path::to_path_buf).join("agents.json")
    }

    pub fn load(path: &Path) -> Vec<FactoryAgent> {
        std::fs::read(path).ok().and_then(|d| serde_json::from_slice(&d).ok()).unwrap_or_default()
    }

    pub fn save(agents: &[FactoryAgent], path: &Path) {
        if let Ok(data) = serde_json::to_vec_pretty(agents) {
            let _ = swift_json::write_atomic(path, &data);
        }
    }
}

/// Work an agent picks up without being asked, when a pull request of yours (or one waiting on you) needs it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum StandingWork {
    ReviewRequested,
    CiFailing,
    Conflicts,
    ChangesRequested,
}

/// `StandingWork.Pick`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Pick {
    pub agent: String,
    pub work: StandingWork,
    pub pr: i64,
}

impl Pick {
    pub fn key(&self) -> String {
        format!("{}|{}|{}", self.agent, self.work.raw_value(), self.pr)
    }
}

impl StandingWork {
    pub const ALL: [StandingWork; 4] = [Self::ReviewRequested, Self::CiFailing, Self::Conflicts, Self::ChangesRequested];

    pub fn raw_value(self) -> &'static str {
        match self {
            Self::ReviewRequested => "reviewRequested",
            Self::CiFailing => "ciFailing",
            Self::Conflicts => "conflicts",
            Self::ChangesRequested => "changesRequested",
        }
    }

    pub fn from_raw(raw: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|w| w.raw_value() == raw)
    }

    pub fn title(self) -> &'static str {
        match self {
            Self::ReviewRequested => "Review pull requests where my review is requested",
            Self::CiFailing => "Fix CI on my pull requests when checks go red",
            Self::Conflicts => "Resolve merge conflicts on my pull requests",
            Self::ChangesRequested => "Address review feedback on my pull requests",
        }
    }

    /// Fixing needs an agent that may edit; reviewing does not.
    pub fn needs_edit(self) -> bool {
        self != Self::ReviewRequested
    }

    pub fn inbox(self) -> InboxKind {
        match self {
            Self::ReviewRequested => InboxKind::ReviewRequested,
            Self::CiFailing => InboxKind::CiFailing,
            Self::Conflicts => InboxKind::Conflicts,
            Self::ChangesRequested => InboxKind::ChangesRequested,
        }
    }

    pub fn task_title(self, pr: i64) -> String {
        match self {
            Self::ReviewRequested => format!("Review #{pr}"),
            Self::CiFailing => format!("Fix CI on #{pr}"),
            Self::Conflicts => format!("Resolve conflicts on #{pr}"),
            Self::ChangesRequested => format!("Address feedback on #{pr}"),
        }
    }

    pub fn brief(self, pr: i64, title: &str) -> String {
        let what = match self {
            Self::ReviewRequested => "Review this pull request. Read every changed line and report what is wrong by severity, with the file and line, and say whether it is safe to merge. Change no code.",
            Self::CiFailing => "The checks on this pull request are failing. Find the cause in the check output and the code, fix it with the smallest change, run what you can to confirm, and commit. Do not push.",
            Self::Conflicts => "This pull request conflicts with its base branch. Merge the base in, resolve each conflict keeping the intent of both sides, make sure it builds, and commit. Do not push.",
            Self::ChangesRequested => "A reviewer asked for changes on this pull request. Read the review comments, make each change that was asked for, and commit. Say which comments you addressed and which you did not, and why. Do not push.",
        };
        format!("Pull request #{pr}: {title}\n{what}")
    }

    /// What the team should pick up now. Each pull request is taken once per kind of work, by the first agent that does that work
    /// and isn't paused, and never again after that (`done`). Swift default `limit`: 2.
    pub fn due(agents: &[FactoryAgent], items: &[InboxItem], done: &HashSet<String>, limit: usize) -> Vec<Pick> {
        let mut out = Vec::new();
        for work in Self::ALL {
            let Some(agent) = agents.iter().find(|a| !a.is_paused() && a.does(work)) else { continue };
            for item in items.iter().filter(|i| i.kind == work.inbox()) {
                let Some(pr) = item.pr.as_ref().map(|p| p.number) else { continue };
                if out.len() >= limit {
                    continue;
                }
                // Taken once whoever took it, so handing the rule to another agent doesn't start the same work again.
                let suffix = format!("|{}|{pr}", work.raw_value());
                if done.iter().any(|d| d.ends_with(&suffix)) {
                    continue;
                }
                out.push(Pick { agent: agent.id.clone(), work, pr });
            }
        }
        out
    }
}

/// `AgentDesk.Item`.
#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Item {
    /// The task's id.
    pub id: String,
    pub title: String,
    /// The step's number, or the pull request's.
    pub label: String,
    /// "Step 2 of 7, Per-key rate limit".
    pub context: String,
    pub state: TaskState,
    pub question: Option<String>,
    pub can_start: bool,
    pub created_at: DateTime<Utc>,
    pub settled_at: Option<DateTime<Utc>>,
    pub cost: f64,
    pub cost_today: f64,
    /// A reviewer sent this work back to the agent.
    pub sent_back: bool,
    pub result: String,
    #[serde(rename = "runID")]
    pub run_id: Option<String>,
    #[serde(rename = "goalID")]
    pub goal_id: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum DeskStatus {
    Working,
    NeedsYou,
    Free,
    Paused,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize)]
pub struct Day {
    pub done: usize,
    pub back: usize,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Summary {
    pub now: Vec<Item>,
    pub next: Vec<Item>,
    pub finished: Vec<Item>,
    pub status: DeskStatus,
    pub done_today: usize,
    pub back_today: usize,
    pub cost_today: f64,
    pub cost_week: f64,
    /// Seven days, oldest first, today last.
    pub week: Vec<Day>,
}

impl Summary {
    pub fn done_week(&self) -> usize {
        self.week.iter().map(|d| d.done).sum()
    }

    pub fn back_week(&self) -> usize {
        self.week.iter().map(|d| d.back).sum()
    }

    /// Of what it finished this week, the share that was work sent back to it.
    pub fn back_rate(&self) -> f64 {
        match self.done_week() {
            0 => 0.0,
            done => self.back_week() as f64 / done as f64,
        }
    }
}

/// What one agent is doing, has queued and has done, read from the board. Pure: the caller passes the time and the time zone
/// (`chrono::Local` in the app).
pub struct AgentDesk;

impl AgentDesk {
    pub fn job(agent: &str) -> String {
        Goals::job(agent)
    }

    /// The agent's tasks, with what the page says about each.
    pub fn items<Tz: TimeZone>(
        agent: &str,
        tasks: &[FactoryTask],
        goals: &[FactoryGoal],
        runs: &[JobRun],
        now: DateTime<Utc>,
        tz: &Tz,
    ) -> Vec<Item> {
        let day = |d: DateTime<Utc>| d.with_timezone(tz).date_naive();
        let today = day(now);
        let job = Self::job(agent);
        tasks
            .iter()
            .filter(|t| t.job == job || t.assignee.as_deref() == Some(agent))
            .map(|t| {
                let goal = t.goal_id.as_ref().and_then(|id| goals.iter().find(|g| &g.id == id));
                let plan = goal.and_then(|g| g.plan.as_ref());
                let step = plan.and_then(|p| p.steps.iter().find(|s| Some(s.n) == t.step));
                let mine: Vec<&JobRun> = runs.iter().filter(|r| t.run_ids.contains(&r.id)).collect();
                let context = match (goal, t.step, t.pr_number) {
                    (Some(g), Some(n), _) => {
                        let total = g.plan.as_ref().map_or(n, |p| p.steps.len() as i64);
                        format!("Step {n} of {total}, {}", g.title)
                    }
                    (_, _, Some(pr)) => format!("Pull request #{pr}"),
                    _ => "A task you gave it".to_string(),
                };
                Item {
                    id: t.id.clone(),
                    title: t.title.clone(),
                    label: t.step.map(|n| n.to_string()).or_else(|| t.pr_number.map(|n| format!("#{n}"))).unwrap_or_default(),
                    context,
                    state: t.state,
                    question: t.question.clone(),
                    can_start: TaskBoard::can_start(t, tasks),
                    created_at: t.created_at,
                    settled_at: t.settled_at,
                    cost: mine.iter().filter_map(|r| r.cost_usd).sum(),
                    cost_today: mine.iter().filter(|r| day(r.started_at) >= today).filter_map(|r| r.cost_usd).sum(),
                    sent_back: step
                        .is_some_and(|s| s.round.is_some() && s.added_by.as_ref().is_some_and(|by| by != agent)),
                    result: t
                        .thread
                        .iter()
                        .rev()
                        .find(|n| matches!(n.kind, NoteKind::Result | NoteKind::Failed))
                        .map(|n| n.text.clone())
                        .unwrap_or_default(),
                    run_id: t.last_run().map(str::to_string),
                    goal_id: t.goal_id.clone(),
                }
            })
            .collect()
    }

    pub fn summary<Tz: TimeZone>(items: &[Item], paused: bool, now: DateTime<Utc>, tz: &Tz) -> Summary {
        let pick = |wanted: &[TaskState]| -> Vec<Item> {
            items.iter().filter(|i| wanted.contains(&i.state)).cloned().collect()
        };
        let mut current = pick(&[TaskState::Claimed, TaskState::Blocked]);
        current.sort_by_key(|i| i.created_at);
        let mut next = pick(&[TaskState::Ready]);
        next.sort_by_key(|i| (!i.can_start, i.created_at));
        let mut finished = pick(&[TaskState::Done, TaskState::Failed]);
        finished.sort_by_key(|i| std::cmp::Reverse(i.settled_at.unwrap_or(i.created_at)));
        let status = if paused {
            DeskStatus::Paused
        } else if current.iter().any(|i| i.state == TaskState::Blocked) {
            DeskStatus::NeedsYou
        } else if current.is_empty() {
            DeskStatus::Free
        } else {
            DeskStatus::Working
        };
        let day = |d: DateTime<Utc>| d.with_timezone(tz).date_naive();
        let today = day(now);
        let mut week = vec![Day::default(); 7];
        let mut cost_week = 0.0;
        for item in finished.iter().filter(|i| i.state == TaskState::Done) {
            let Some(at) = item.settled_at else { continue };
            let ago = (today - day(at)).num_days();
            if !(0..7).contains(&ago) {
                continue;
            }
            let slot = &mut week[6 - ago as usize];
            slot.done += 1;
            if item.sent_back {
                slot.back += 1;
            }
            cost_week += item.cost;
        }
        Summary {
            done_today: week[6].done,
            back_today: week[6].back,
            cost_today: items.iter().map(|i| i.cost_today).sum(),
            cost_week,
            week,
            status,
            now: current,
            next,
            finished,
        }
    }

    /// May the agent take new work now: it isn't paused, and it hasn't spent its day's budget.
    pub fn may_take(agent: &FactoryAgent, cost_today: f64) -> bool {
        !agent.is_paused() && agent.per_day_usd.is_none_or(|limit| cost_today < limit)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::goals::{GoalPlan, Step};
    use crate::jobs::JobKind;
    use crate::pull_request::PullRequest;
    use crate::tasks::Brief;

    #[test]
    fn the_roster_keeps_built_in_agents_and_adds_yours() {
        let mut eng = FactoryAgent::engineer();
        eng.paused = Some(true);
        eng.per_day_usd = Some(5.0);
        let mut mine = FactoryAgent::new(
            "security-reviewer",
            "Security Reviewer",
            "shield",
            "Reads auth changes",
            "Look for holes.",
            false,
        );
        mine.custom = Some(true);
        let team = AgentRoster::merged(&[mine, eng.clone()]);
        let ids: Vec<&str> = team.iter().map(|a| a.id.as_str()).collect();
        assert_eq!(ids, ["researcher", "staff", "engineer", "qa", "security-reviewer"]);
        assert!(team[2].is_paused()); // your change to a built-in agent replaces it
        assert!(!team[0].is_paused());
        let taken = |ids: &[&str]| ids.iter().map(|s| s.to_string()).collect::<HashSet<_>>();
        assert_eq!(AgentRoster::id("Security Reviewer!", &taken(&[])), "security-reviewer");
        assert_eq!(AgentRoster::id("QA", &taken(&["qa", "qa-2"])), "qa-3");
        assert_eq!(AgentRoster::id("  ", &taken(&[])), "agent");
        let old: FactoryAgent = serde_json::from_str(
            r#"{"id":"x","name":"X","icon":"cpu","summary":"s","instructions":"i","canEdit":false}"#,
        )
        .unwrap();
        assert!(!old.is_custom()); // an agent saved without the new settings still loads
        assert!(AgentDesk::may_take(&FactoryAgent::qa(), 100.0));
        assert!(!AgentDesk::may_take(&eng, 0.0));
        eng.paused = Some(false);
        assert!(AgentDesk::may_take(&eng, 4.99));
        assert!(!AgentDesk::may_take(&eng, 5.0));
    }

    #[test]
    fn an_agents_desk_is_read_from_the_board() {
        let now = DateTime::from_timestamp(1_800_000_000, 0).unwrap();
        let after = |s: i64| now + chrono::Duration::seconds(s);
        let mut goal = FactoryGoal::new("Per-key rate limit");
        let mut plan = GoalPlan {
            steps: (1..=4)
                .map(|n| Step {
                    n,
                    title: format!("s{n}"),
                    agent: "engineer".into(),
                    description: String::new(),
                    acceptance: vec![],
                    verification: String::new(),
                    depends_on: if n == 3 { vec![2] } else { vec![] },
                    files: vec![],
                    size: "S".into(),
                    added_by: None,
                    round: None,
                })
                .collect(),
            ..Default::default()
        };
        plan.steps[3].added_by = Some("qa".into());
        plan.steps[3].round = Some(1);
        goal.plan = Some(plan);
        let task = |n: i64, state: TaskState, settled: Option<i64>| {
            let mut t = FactoryTask::new(format!("s{n}"), "agent:engineer", None, Brief::new("x"), vec![]);
            t.goal_id = Some(goal.id.clone());
            t.step = Some(n);
            t.state = state;
            t.created_at = after(n);
            t.settled_at = settled.map(after);
            t
        };
        let mut tasks = vec![
            task(1, TaskState::Done, Some(-3600)),
            task(2, TaskState::Claimed, None),
            task(3, TaskState::Ready, None),
            task(4, TaskState::Done, Some(-86400 * 2)),
        ];
        tasks[2].needs = vec![tasks[1].id.clone()];
        let mut other = FactoryTask::new("not mine", "agent:qa", None, Brief::new("x"), vec![]);
        other.state = TaskState::Claimed;
        tasks.push(other);
        let mut run = JobRun::new(JobKind::Custom, None, "r");
        run.cost_usd = Some(0.4);
        run.started_at = after(-3700);
        tasks[0].run_ids = vec![run.id.clone()];
        let goals = [goal.clone()];
        let items = AgentDesk::items("engineer", &tasks, &goals, &[run], now, &Utc);
        assert_eq!(items.len(), 4);
        assert_eq!(items[1].context, "Step 2 of 4, Per-key rate limit");
        let s = AgentDesk::summary(&items, false, now, &Utc);
        assert_eq!(s.status, DeskStatus::Working);
        assert_eq!(s.now.iter().map(|i| i.title.as_str()).collect::<Vec<_>>(), ["s2"]);
        assert_eq!(s.next.iter().map(|i| i.title.as_str()).collect::<Vec<_>>(), ["s3"]);
        assert!(!s.next[0].can_start); // it waits on the step under way
        assert_eq!(s.done_today, 1);
        assert_eq!(s.week.iter().map(|d| d.done).collect::<Vec<_>>(), [0, 0, 0, 0, 1, 0, 1]);
        assert_eq!(s.back_week(), 1); // step 4 was QA sending work back
        assert!((s.back_rate() - 0.5).abs() < 0.001);
        assert!((s.cost_today - 0.4).abs() < 0.001);
        assert_eq!(AgentDesk::summary(&items, true, now, &Utc).status, DeskStatus::Paused);
        tasks[1].state = TaskState::Blocked;
        tasks[1].question = Some("one store or two?".into());
        let items = AgentDesk::items("engineer", &tasks, &goals, &[], now, &Utc);
        assert_eq!(AgentDesk::summary(&items, false, now, &Utc).status, DeskStatus::NeedsYou);
        assert_eq!(AgentDesk::summary(&[], false, now, &Utc).status, DeskStatus::Free);
    }

    #[test]
    fn standing_work_is_taken_once_per_pull_request() {
        let item = |n: i64, kind: InboxKind| InboxItem {
            id: format!("pr:{n}"),
            kind,
            title: "t".into(),
            detail: String::new(),
            pr: Some(PullRequest::new(n, format!("t{n}"), format!("h{n}"), "main", "me")),
            worktree_path: None,
            worktree_name: None,
            date: None,
        };
        let mut eng = FactoryAgent::engineer();
        eng.standing = Some(vec!["ciFailing".into()]);
        let mut staff = FactoryAgent::staff();
        // Conflicts needs an agent that may edit.
        staff.standing = Some(vec!["reviewRequested".into(), "conflicts".into()]);
        let items = [
            item(1, InboxKind::CiFailing),
            item(2, InboxKind::ReviewRequested),
            item(3, InboxKind::Conflicts),
            item(4, InboxKind::CiFailing),
            item(5, InboxKind::CiFailing),
        ];
        let agents = [staff.clone(), eng.clone()];
        let picks = StandingWork::due(&agents, &items, &HashSet::new(), 5);
        assert_eq!(
            picks.iter().map(Pick::key).collect::<Vec<_>>(),
            ["staff|reviewRequested|2", "engineer|ciFailing|1", "engineer|ciFailing|4", "engineer|ciFailing|5"]
        );
        let done = HashSet::from(["qa|ciFailing|1".to_string()]);
        // Taken before, by anyone; and no more than the limit.
        let prs: Vec<i64> = StandingWork::due(&agents, &items, &done, 2).iter().map(|p| p.pr).collect();
        assert_eq!(prs, [2, 4]);
        eng.paused = Some(true);
        let prs: Vec<i64> = StandingWork::due(&[staff, eng], &items, &HashSet::new(), 5).iter().map(|p| p.pr).collect();
        assert_eq!(prs, [2]);
        assert!(StandingWork::CiFailing.brief(7, "x").contains("Do not push"));
    }
}
