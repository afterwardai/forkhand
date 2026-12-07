//! `Tasks.swift`. A task is what a person asks for; a run is one attempt by an agent to do it. A task can wait for other tasks, be
//! held for a person's answer, and be tried again, and it keeps one thread with everything that was said about it.

use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};

use crate::jobs::{prefix, JobKind, Prompt};
use crate::swift_json;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum TaskState {
    Ready,
    Claimed,
    Blocked,
    Done,
    Failed,
    Suspended,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Hold {
    NeedsInput,
    AwaitingApproval,
}

/// What a stranger needs to do the work.
#[derive(Debug, Clone, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Brief {
    pub what: String,
    pub owns: Vec<String>,
    pub out_of_scope: String,
    pub done_when: String,
}

impl Brief {
    pub fn new(what: impl Into<String>) -> Self {
        Self { what: what.into(), ..Default::default() }
    }

    /// The brief as the agent reads it.
    pub fn text(&self) -> String {
        let mut out = vec![self.what.trim().to_string()];
        if !self.owns.is_empty() {
            out.push(format!("Files you own (change nothing outside them): {}", self.owns.join(", ")));
        }
        if !self.out_of_scope.trim().is_empty() {
            out.push(format!("Out of scope: {}", self.out_of_scope));
        }
        if !self.done_when.trim().is_empty() {
            out.push(format!("Done when: {}", self.done_when));
        }
        out.join("\n")
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum NoteKind {
    Brief,
    Started,
    Question,
    Answer,
    Result,
    Failed,
    FollowUp,
    Suspended,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct Note {
    pub id: String,
    pub kind: NoteKind,
    /// "You", "Agent" or "App".
    pub author: String,
    pub text: String,
    #[serde(with = "swift_json::iso8601")]
    pub at: DateTime<Utc>,
}

impl Note {
    pub fn new(kind: NoteKind, author: &str, text: impl Into<String>, at: DateTime<Utc>) -> Self {
        Self { id: swift_json::new_id(), kind, author: author.into(), text: text.into(), at }
    }
}

/// Something the app does by itself later, such as checking CI a few minutes after a push.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct FollowUp {
    /// "check-ci".
    pub action: String,
    #[serde(with = "swift_json::iso8601")]
    pub due: DateTime<Utc>,
    pub tries: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FactoryTask {
    pub id: String,
    pub title: String,
    /// A `JobChoice` id ("reviewPR", "custom:x"), or "follow-up" for something the app does itself.
    pub job: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pr_number: Option<i64>,
    pub brief: Brief,
    pub state: TaskState,
    /// Ids of tasks that must be done first.
    pub needs: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub hold: Option<Hold>,
    /// What it is held for, in one line.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub question: Option<String>,
    #[serde(rename = "runIDs")]
    pub run_ids: Vec<String>,
    pub thread: Vec<Note>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub follow_up: Option<FollowUp>,
    /// This task on the Vercel Board, when the repository mirrors there.
    #[serde(rename = "boardID", default, skip_serializing_if = "Option::is_none")]
    pub board_id: Option<String>,
    /// The goal this is a step of, when the factory planned it.
    #[serde(rename = "goalID", default, skip_serializing_if = "Option::is_none")]
    pub goal_id: Option<String>,
    /// Which step of that goal's plan.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub step: Option<i64>,
    /// The agent of the team it was given to, when the job itself isn't an agent's.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub assignee: Option<String>,
    #[serde(with = "swift_json::iso8601")]
    pub created_at: DateTime<Utc>,
    #[serde(default, with = "swift_json::iso8601_opt", skip_serializing_if = "Option::is_none")]
    pub settled_at: Option<DateTime<Utc>>,
}

impl FactoryTask {
    pub fn new(
        title: impl Into<String>,
        job: impl Into<String>,
        pr_number: Option<i64>,
        brief: Brief,
        needs: Vec<String>,
    ) -> Self {
        let now = Utc::now();
        Self {
            id: swift_json::new_id(),
            title: title.into(),
            job: job.into(),
            pr_number,
            thread: vec![Note::new(NoteKind::Brief, "You", brief.text(), now)],
            brief,
            state: TaskState::Ready,
            needs,
            hold: None,
            question: None,
            run_ids: Vec::new(),
            follow_up: None,
            board_id: None,
            goal_id: None,
            step: None,
            assignee: None,
            created_at: now,
            settled_at: None,
        }
    }

    pub fn is_open(&self) -> bool {
        !matches!(self.state, TaskState::Done | TaskState::Failed)
    }

    pub fn last_run(&self) -> Option<&str> {
        self.run_ids.last().map(String::as_str)
    }

    /// The question and the answer so far, for the agent that takes the task up again.
    pub fn answers(&self) -> String {
        self.thread
            .iter()
            .filter_map(|n| match n.kind {
                NoteKind::Question => Some(format!("You asked: {}", n.text)),
                NoteKind::Answer => Some(format!("The person answered: {}", n.text)),
                _ => None,
            })
            .collect::<Vec<_>>()
            .join("\n")
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Column {
    Waiting,
    Ready,
    Running,
    NeedsYou,
    Suspended,
    Done,
}

impl Column {
    pub const ALL: [Column; 6] = [Self::Waiting, Self::Ready, Self::Running, Self::NeedsYou, Self::Suspended, Self::Done];

    pub fn title(self) -> &'static str {
        match self {
            Self::Waiting => "Waiting",
            Self::Ready => "Ready",
            Self::Running => "Running",
            Self::NeedsYou => "Needs you",
            Self::Suspended => "Suspended",
            Self::Done => "Done",
        }
    }

    pub fn hint(self) -> &'static str {
        match self {
            Self::Waiting => "On another task or a timer",
            Self::Ready => "Next free agent",
            Self::Running => "An agent has it",
            Self::NeedsYou => "A question or an approval",
            Self::Suspended => "Cancelled while its agent is paused",
            Self::Done => "Finished or failed",
        }
    }
}

/// The rules of the board. Pure, so they are tested without an app.
pub struct TaskBoard;

impl TaskBoard {
    /// The tasks a task still waits on: the ones it needs that are not done.
    pub fn waiting_on<'a>(t: &FactoryTask, all: &'a [FactoryTask]) -> Vec<&'a FactoryTask> {
        t.needs
            .iter()
            .filter_map(|id| all.iter().find(|o| &o.id == id))
            .filter(|o| o.state != TaskState::Done)
            .collect()
    }

    /// A needed task failed, so this one can't start until someone retries it or removes the link.
    pub fn is_stuck(t: &FactoryTask, all: &[FactoryTask]) -> bool {
        Self::waiting_on(t, all).iter().any(|o| o.state == TaskState::Failed)
    }

    /// Can an agent take it now.
    pub fn can_start(t: &FactoryTask, all: &[FactoryTask]) -> bool {
        t.state == TaskState::Ready && t.follow_up.is_none() && Self::waiting_on(t, all).is_empty()
    }

    /// The tasks to start next, oldest first. The steps of one goal share a worktree, so they run one at a time.
    pub fn next(all: &[FactoryTask]) -> Vec<FactoryTask> {
        let busy: HashSet<&str> =
            all.iter().filter(|t| t.state == TaskState::Claimed).filter_map(|t| t.goal_id.as_deref()).collect();
        let mut ready: Vec<&FactoryTask> = all.iter().filter(|t| Self::can_start(t, all)).collect();
        ready.sort_by_key(|t| (t.created_at, t.step.unwrap_or(0)));
        let mut taken = HashSet::new();
        ready
            .into_iter()
            .filter(|t| match t.goal_id.as_deref() {
                Some(goal) => !busy.contains(goal) && taken.insert(goal),
                None => true,
            })
            .cloned()
            .collect()
    }

    pub fn column(t: &FactoryTask, all: &[FactoryTask]) -> Column {
        match t.state {
            TaskState::Done | TaskState::Failed => Column::Done,
            TaskState::Blocked => Column::NeedsYou,
            TaskState::Suspended => Column::Suspended,
            TaskState::Claimed => Column::Running,
            TaskState::Ready if Self::can_start(t, all) => Column::Ready,
            TaskState::Ready => Column::Waiting,
        }
    }

    /// Every column, with its tasks in the order they are shown.
    pub fn columns(all: &[FactoryTask]) -> HashMap<Column, Vec<FactoryTask>> {
        let mut out: HashMap<Column, Vec<FactoryTask>> = Column::ALL.into_iter().map(|c| (c, Vec::new())).collect();
        for t in all {
            out.entry(Self::column(t, all)).or_default().push(t.clone());
        }
        for (column, tasks) in &mut out {
            if *column == Column::Done {
                tasks.sort_by_key(|t| std::cmp::Reverse(t.settled_at.unwrap_or(t.created_at)));
            } else {
                tasks.sort_by_key(|t| t.created_at);
            }
        }
        out
    }

    /// Would making `task` wait for `need` create a loop?
    pub fn would_loop(task: &str, need: &str, all: &[FactoryTask]) -> bool {
        if task == need {
            return true;
        }
        let mut seen = HashSet::new();
        let mut stack = vec![need];
        while let Some(id) = stack.pop() {
            if !seen.insert(id) {
                continue;
            }
            let Some(t) = all.iter().find(|t| t.id == id) else { continue };
            if t.needs.iter().any(|n| n == task) {
                return true;
            }
            stack.extend(t.needs.iter().map(String::as_str));
        }
        false
    }

    // Changes.

    pub fn change(id: &str, all: &mut [FactoryTask], f: impl FnOnce(&mut FactoryTask)) {
        if let Some(t) = all.iter_mut().find(|t| t.id == id) {
            f(t);
        }
    }

    pub fn claim(id: &str, run: &str, all: &mut [FactoryTask], at: DateTime<Utc>) {
        Self::change(id, all, |t| {
            t.state = TaskState::Claimed;
            t.hold = None;
            t.question = None;
            if !t.run_ids.iter().any(|r| r == run) {
                t.run_ids.push(run.to_string());
                let text = if t.run_ids.len() == 1 {
                    "Started.".to_string()
                } else {
                    format!("Started again (attempt {}).", t.run_ids.len())
                };
                t.thread.push(Note::new(NoteKind::Started, "Agent", text, at));
            }
        });
    }

    pub fn complete(id: &str, result: &str, all: &mut [FactoryTask], at: DateTime<Utc>) {
        Self::change(id, all, |t| {
            t.state = TaskState::Done;
            t.hold = None;
            t.question = None;
            t.settled_at = Some(at);
            t.thread.push(Note::new(NoteKind::Result, "Agent", result, at));
        });
    }

    pub fn fail(id: &str, reason: &str, all: &mut [FactoryTask], at: DateTime<Utc>) {
        Self::change(id, all, |t| {
            t.state = TaskState::Failed;
            t.hold = None;
            t.settled_at = Some(at);
            t.thread.push(Note::new(NoteKind::Failed, "App", reason, at));
        });
    }

    /// Holds a task for a person. The agent's slot is free again; the task goes nowhere until it is answered.
    pub fn block(id: &str, hold: Hold, question: &str, all: &mut [FactoryTask], at: DateTime<Utc>) {
        Self::change(id, all, |t| {
            t.state = TaskState::Blocked;
            t.hold = Some(hold);
            t.question = Some(question.to_string());
            t.thread.push(Note::new(NoteKind::Question, "Agent", question, at));
        });
    }

    /// Cancels what a task was waiting for, because nobody can act on it now. The question stays on it.
    pub fn suspend(id: &str, reason: &str, all: &mut [FactoryTask], at: DateTime<Utc>) {
        Self::change(id, all, |t| {
            if matches!(t.state, TaskState::Blocked | TaskState::Claimed | TaskState::Ready) {
                t.state = TaskState::Suspended;
                t.thread.push(Note::new(NoteKind::Suspended, "App", reason, at));
            }
        });
    }

    /// Takes a suspended task up again: back to the question it was held for, or back to the queue.
    pub fn resume(id: &str, all: &mut [FactoryTask]) {
        Self::change(id, all, |t| {
            if t.state == TaskState::Suspended {
                t.state = if t.hold.is_some() && t.question.is_some() { TaskState::Blocked } else { TaskState::Ready };
            }
        });
    }

    /// The person answered: the task goes back to the queue, and the next agent reads the question and the answer.
    pub fn answer(id: &str, text: &str, all: &mut [FactoryTask], at: DateTime<Utc>) {
        Self::change(id, all, |t| {
            if t.state == TaskState::Blocked {
                t.thread.push(Note::new(NoteKind::Answer, "You", text, at));
                t.state = TaskState::Ready;
                t.hold = None;
                t.question = None;
            }
        });
    }

    pub fn retry(id: &str, all: &mut [FactoryTask]) {
        Self::change(id, all, |t| {
            if t.state == TaskState::Failed {
                t.state = TaskState::Ready;
                t.settled_at = None;
            }
        });
    }

    /// Follow-ups whose time has come.
    pub fn due(all: &[FactoryTask], now: DateTime<Utc>) -> Vec<FactoryTask> {
        all.iter()
            .filter(|t| t.state == TaskState::Ready && t.follow_up.as_ref().is_some_and(|f| f.due <= now))
            .cloned()
            .collect()
    }
}

/// How an agent says "I need a person to decide this" and stops, instead of guessing.
pub struct JobQuestion;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Asked {
    pub question: String,
    /// The answer without the question.
    pub rest: String,
}

impl JobQuestion {
    pub const MARKER: &'static str = "NEEDS_INPUT:";

    pub fn instruction() -> String {
        let marker = Self::MARKER;
        format!(
            "If you reach a decision that is a person's to make (a trade-off the task doesn't settle, something that can't be undone, a requirement you would have to guess), do not guess. \
Stop, leave your work in the worktree as it is (unfinished work may stay uncommitted), and end your answer with one line that starts with `{marker}` followed by the question and your recommendation. \
A person answers and the task is picked up again with the answer. Use it only when you are truly blocked, never for something you can find out by reading the code."
        )
    }

    /// The question an answer ends with, and the answer without it.
    pub fn extract(text: &str) -> Option<Asked> {
        const DECORATION: &[char] = &[' ', '*', '_', '`', '>', '-', '\r'];
        let lines: Vec<&str> = text.split('\n').map(|l| l.strip_suffix('\r').unwrap_or(l)).collect();
        let i = lines.iter().rposition(|l| l.trim_matches(DECORATION).starts_with(Self::MARKER))?;
        let first = &lines[i].trim_matches(DECORATION)[Self::MARKER.len()..];
        // The question may run on for a line or two; it ends at the first blank line or rule.
        let more = lines[i + 1..].iter().take_while(|l| !l.trim().is_empty() && !l.starts_with("---")).take(4);
        let joined = std::iter::once(first).chain(more.copied()).collect::<Vec<_>>().join(" ");
        let question = joined.trim_matches([' ', '*', '_', '`', '\n']);
        if question.is_empty() {
            return None;
        }
        Some(Asked { question: prefix(question, 600).to_string(), rest: lines[..i].join("\n").trim().to_string() })
    }
}

impl JobKind {
    /// Jobs whose answer is prose or code, so a question at the end of it can be read.
    pub fn can_ask(self) -> bool {
        matches!(
            self,
            Self::Implement | Self::FixCI | Self::ResolveFeedback | Self::ResolveConflicts | Self::Custom | Self::WriteDescription
        )
    }
}

impl Prompt {
    pub fn asking(&self) -> Prompt {
        Prompt::new(format!("{}\n\n{}", self.instructions, JobQuestion::instruction()), self.stdin.clone())
    }

    /// The same prompt for a task that was held for a person and has now been answered. `resumed` says the earlier attempt's work
    /// is still in the worktree. Swift default: false.
    pub fn answered(&self, qa: &str, resumed: bool) -> Prompt {
        let mut extra = Vec::new();
        if !qa.is_empty() {
            extra.push(format!("This task was started before and stopped for a decision. Continue from the answer:\n{qa}"));
        }
        if resumed {
            extra.push("You are in the same worktree as the earlier attempt. Its work is still here, committed or not: run `git status` and `git log --oneline -5` first, and carry on from it instead of starting over.".to_string());
        }
        if extra.is_empty() {
            return self.clone();
        }
        Prompt::new(format!("{}\n\n{}", self.instructions, extra.join("\n\n")), self.stdin.clone())
    }
}

/// Tasks are kept as one JSON file per repository, beside the runs.
pub struct TaskStore;

impl TaskStore {
    pub const KEEP: usize = 200;

    pub fn file_url(repo_root: &str, base: Option<&Path>) -> PathBuf {
        let dir = base.map_or_else(|| swift_json::app_support().join("tasks"), Path::to_path_buf);
        let mut safe = repo_root.replace('/', "_");
        if cfg!(windows) {
            safe = safe.replace(['\\', ':'], "_");
        }
        dir.join(format!("{safe}.json"))
    }

    pub fn load(path: &Path) -> Vec<FactoryTask> {
        std::fs::read(path).ok().and_then(|d| serde_json::from_slice(&d).ok()).unwrap_or_default()
    }

    /// Open tasks are always kept; finished ones are trimmed, oldest first.
    pub fn save(tasks: &[FactoryTask], path: &Path) {
        let mut kept: Vec<&FactoryTask> = tasks.iter().filter(|t| t.is_open()).collect();
        let mut closed: Vec<&FactoryTask> = tasks.iter().filter(|t| !t.is_open()).collect();
        closed.sort_by_key(|t| std::cmp::Reverse(t.settled_at.unwrap_or(t.created_at)));
        closed.truncate(Self::KEEP.saturating_sub(kept.len()));
        kept.extend(closed);
        if let Ok(data) = serde_json::to_vec(&kept) {
            let _ = swift_json::write_atomic(path, &data);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn task(title: &str, needs: &[&str]) -> FactoryTask {
        let needs = needs.iter().map(|s| s.to_string()).collect();
        FactoryTask::new(title, "fixCI", Some(1), Brief::new(title), needs)
    }

    fn titles(tasks: &[FactoryTask]) -> Vec<&str> {
        tasks.iter().map(|t| t.title.as_str()).collect()
    }

    fn now() -> DateTime<Utc> {
        Utc::now()
    }

    #[test]
    fn a_task_waits_for_what_it_needs() {
        let fix = task("fix", &[]);
        let review = task("review", &[&fix.id]);
        let mut all = vec![fix.clone(), review.clone()];
        assert_eq!(titles(&TaskBoard::next(&all)), ["fix"]);
        assert_eq!(TaskBoard::column(&review, &all), Column::Waiting);
        assert_eq!(TaskBoard::column(&fix, &all), Column::Ready);
        TaskBoard::claim(&fix.id, "r1", &mut all, now());
        assert_eq!(TaskBoard::column(&all[0], &all), Column::Running);
        assert!(TaskBoard::next(&all).is_empty());
        TaskBoard::complete(&fix.id, "ok", &mut all, now());
        assert_eq!(titles(&TaskBoard::next(&all)), ["review"]); // the review is free once its fix is done
        let kinds: Vec<NoteKind> = all[0].thread.iter().map(|n| n.kind).collect();
        assert_eq!(kinds, [NoteKind::Brief, NoteKind::Started, NoteKind::Result]);
    }

    #[test]
    fn a_failed_need_leaves_the_next_task_stuck_until_retried() {
        let fix = task("fix", &[]);
        let review = task("review", &[&fix.id]);
        let mut all = vec![fix.clone(), review];
        TaskBoard::claim(&fix.id, "r1", &mut all, now());
        TaskBoard::fail(&fix.id, "boom", &mut all, now());
        assert!(TaskBoard::is_stuck(&all[1], &all));
        assert!(TaskBoard::next(&all).is_empty());
        TaskBoard::retry(&fix.id, &mut all);
        assert_eq!(titles(&TaskBoard::next(&all)), ["fix"]);
        assert!(!TaskBoard::is_stuck(&all[1], &all));
    }

    #[test]
    fn a_question_holds_the_task_and_the_answer_returns_it() {
        let mut all = vec![task("fix", &[])];
        let id = all[0].id.clone();
        TaskBoard::claim(&id, "r1", &mut all, now());
        TaskBoard::block(&id, Hold::NeedsInput, "100 or 500 a minute?", &mut all, now());
        assert_eq!(TaskBoard::column(&all[0], &all), Column::NeedsYou);
        assert_eq!(all[0].question.as_deref(), Some("100 or 500 a minute?"));
        assert!(TaskBoard::next(&all).is_empty());
        TaskBoard::answer(&id, "100", &mut all, now());
        assert_eq!(all[0].state, TaskState::Ready);
        assert!(all[0].question.is_none());
        assert_eq!(all[0].answers(), "You asked: 100 or 500 a minute?\nThe person answered: 100");
        TaskBoard::claim(&id, "r2", &mut all, now());
        assert_eq!(all[0].run_ids, ["r1", "r2"]);
        assert!(all[0].thread.last().unwrap().text.contains("attempt 2"));
        TaskBoard::answer(&id, "ignored", &mut all, now());
        assert_eq!(all[0].state, TaskState::Claimed); // only a held task takes an answer
    }

    #[test]
    fn a_suspended_task_returns_to_its_question() {
        let mut all = vec![task("fix", &[])];
        let id = all[0].id.clone();
        TaskBoard::block(&id, Hold::NeedsInput, "which?", &mut all, now());
        TaskBoard::suspend(&id, "paused", &mut all, now());
        assert_eq!(TaskBoard::column(&all[0], &all), Column::Suspended);
        TaskBoard::resume(&id, &mut all);
        assert_eq!(all[0].state, TaskState::Blocked);
    }

    #[test]
    fn loops_are_refused() {
        let a = task("a", &[]);
        let b = task("b", &[&a.id]);
        let c = task("c", &[&b.id]);
        let all = [a.clone(), b, c.clone()];
        assert!(TaskBoard::would_loop(&a.id, &c.id, &all));
        assert!(TaskBoard::would_loop(&a.id, &a.id, &all));
        assert!(!TaskBoard::would_loop(&c.id, &a.id, &all));
    }

    #[test]
    fn follow_ups_wait_for_their_time() {
        let at = |s| DateTime::from_timestamp(s, 0).unwrap();
        let mut t = task("check", &[]);
        t.follow_up = Some(FollowUp { action: "check-ci".into(), due: at(1000), tries: 0 });
        let all = [t.clone()];
        assert!(TaskBoard::next(&all).is_empty()); // the app does it; no agent takes it
        assert_eq!(TaskBoard::column(&t, &all), Column::Waiting);
        assert!(TaskBoard::due(&all, at(999)).is_empty());
        assert_eq!(TaskBoard::due(&all, at(1001)).len(), 1);
    }

    #[test]
    fn question_is_read_from_the_end_of_an_answer() {
        let out = "I changed the limiter.\n\nNEEDS_INPUT: Ship at 100 or 500 requests a minute? I recommend 100,\nbecause the store is untested above it.\n\n---\n\n**Branch** `factory/x`";
        let q = JobQuestion::extract(out).unwrap();
        assert_eq!(
            q.question,
            "Ship at 100 or 500 requests a minute? I recommend 100, because the store is untested above it."
        );
        assert_eq!(q.rest, "I changed the limiter.");
        assert_eq!(JobQuestion::extract("**NEEDS_INPUT:** which one?").unwrap().question, "which one?");
        assert!(JobQuestion::extract("All done. Nothing needs input.").is_none());
        assert!(JobQuestion::extract("NEEDS_INPUT:").is_none());
        assert!(JobKind::FixCI.can_ask());
        assert!(!JobKind::ReviewPR.can_ask());
        let base = Prompt::new("Do it.", "");
        let p = base.answered("You asked: a?\nThe person answered: b", false).asking();
        assert!(p.instructions.contains("The person answered: b") && p.instructions.contains("NEEDS_INPUT:"));
        let again = base.answered("", true);
        assert!(again.instructions.contains("same worktree") && !again.instructions.contains("stopped for a decision"));
        assert_eq!(base.answered("", false).instructions, "Do it.");
    }

    #[test]
    fn brief_and_store() {
        let b = Brief {
            what: "Add a rate limiter.".into(),
            owns: vec!["apps/api/checkout/".into()],
            out_of_scope: "the store".into(),
            done_when: "pnpm test passes".into(),
        };
        assert_eq!(b.text(), "Add a rate limiter.\nFiles you own (change nothing outside them): apps/api/checkout/\nOut of scope: the store\nDone when: pnpm test passes");
        let dir = tempfile::tempdir().unwrap();
        let url = TaskStore::file_url("/a/b", Some(dir.path()));
        let mut all: Vec<FactoryTask> = (0..5).map(|i| task(&format!("t{i}"), &[])).collect();
        let first = all[0].id.clone();
        TaskBoard::claim(&first, "r", &mut all, now());
        TaskBoard::complete(&first, "ok", &mut all, now());
        TaskStore::save(&all, &url);
        let back = TaskStore::load(&url);
        assert_eq!(back.len(), 5);
        let done: Vec<_> = back.iter().filter(|t| t.state == TaskState::Done).collect();
        assert_eq!(done.len(), 1);
        assert_eq!(done[0].thread.len(), 3);
        let text = std::fs::read_to_string(&url).unwrap();
        assert!(text.contains("\"runIDs\"") && text.contains("\"outOfScope\"") && text.contains("\"prNumber\":1"));
    }
}
