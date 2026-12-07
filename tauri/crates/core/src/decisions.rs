//! Port of `Decisions.swift`.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::sync::LazyLock;

use chrono::{DateTime, Utc};
use regex::Regex;
use serde::{Deserialize, Serialize};

use crate::goals::{FactoryGoal, GoalState};
use crate::jobs::{JobRun, JobStatus, PermissionDenial};
use crate::tasks::{FactoryTask, Hold, NoteKind, TaskState};

/// Declared in the order the queue takes them.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum DecisionKind {
    Plan,
    Question,
    Permission,
}

/// One thing an agent was refused, in a permission decision: the run it belongs to and what it tried.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Refusal {
    #[serde(rename = "runID")]
    pub run_id: String,
    /// Which run, in words.
    pub label: String,
    pub command: String,
}

/// Everything that is waiting for one person's decision, as one list: a question an agent stopped to ask, a plan waiting
/// for a yes, and commands an agent was refused.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Decision {
    pub id: String,
    pub kind: DecisionKind,
    pub title: String,
    /// What was asked, without the agent's own recommendation.
    pub body: String,
    /// What the agent suggests, when it said so.
    pub recommendation: Option<String>,
    #[serde(rename = "goalID")]
    pub goal_id: Option<String>,
    pub goal: Option<String>,
    pub agent: Option<String>,
    pub step: Option<i64>,
    #[serde(rename = "taskID")]
    pub task_id: Option<String>,
    pub refusals: Vec<Refusal>,
    pub rule: Option<String>,
    /// When this one decision stands for several rules (the read-only set), all of them. Empty for an ordinary decision.
    pub rules: Vec<String>,
    pub at: DateTime<Utc>,
}

impl Decision {
    fn new(id: String, kind: DecisionKind, title: String, body: String, at: DateTime<Utc>) -> Self {
        Self {
            id,
            kind,
            title,
            body,
            recommendation: None,
            goal_id: None,
            goal: None,
            agent: None,
            step: None,
            task_id: None,
            refusals: Vec::new(),
            rule: None,
            rules: Vec::new(),
            at,
        }
    }
}

/// Commands that only read: they cannot change a file, a branch or the history, so they can be allowed once for every
/// agent. The list is exact on purpose. `git branch` can delete, `sed -i` and `find -exec` can write, `cat >` can
/// redirect, so none of those are here.
pub struct SafeCommands;

impl SafeCommands {
    const GIT: [&'static str; 10] =
        ["status", "rev-parse", "diff", "log", "show", "ls-files", "merge-base", "rev-list", "cat-file", "blame"];
    const SHELL: [&'static str; 8] = ["pwd", "ls", "cd", "grep", "rg", "wc", "head", "tail"];

    /// The command a Bash rule allows: `Bash(git status:*)` is `git status`. `None` for anything that is not a Bash rule.
    pub fn command(rule: &str) -> Option<String> {
        Some(rule.strip_prefix("Bash(")?.strip_suffix(":*)")?.trim().to_string())
    }

    pub fn is_read_only(rule: &str) -> bool {
        let Some(command) = Self::command(rule) else { return false };
        let words: Vec<&str> = command.split(' ').filter(|w| !w.is_empty()).collect();
        match words[..] {
            [one] => Self::SHELL.contains(&one),
            ["git", sub] => Self::GIT.contains(&sub),
            _ => false,
        }
    }
}

pub struct DecisionQueue;

impl DecisionQueue {
    /// Splits a question from the recommendation an agent ends it with ("… I recommend X."), so the two can be shown and
    /// acted on apart.
    pub fn split(text: &str) -> (String, Option<String>) {
        static MARKER: LazyLock<Regex> = LazyLock::new(|| {
            Regex::new("(?i)I recommend |I suggest |My recommendation is |I would recommend |I'd recommend ")
                .expect("a pattern written in this file")
        });
        let t = text.trim();
        let whole = || (t.to_string(), None);
        let Some(found) = MARKER.find(t) else { return whole() };
        let ask = t[..found.start()].trim();
        let rest = t[found.end()..].trim();
        // "I recommend yes, because …" keeps its reason; a trailing full stop is dropped so it reads as a phrase.
        let recommendation = rest.strip_suffix('.').unwrap_or(rest);
        if recommendation.is_empty() {
            return whole();
        }
        (if ask.is_empty() { t } else { ask }.to_string(), Some(recommendation.to_string()))
    }

    /// The list, in the order to take it: plans first, then questions, then permissions; inside each, by goal and then
    /// oldest first.
    pub fn build(
        tasks: &[FactoryTask],
        goals: &[FactoryGoal],
        runs: &[JobRun],
        agent_name: impl Fn(&FactoryTask) -> Option<String>,
    ) -> Vec<Decision> {
        let mut out = Vec::new();
        let mut goal_by_id: HashMap<&str, &FactoryGoal> = HashMap::new();
        for g in goals {
            goal_by_id.entry(&g.id).or_insert(g);
        }

        for g in goals.iter().filter(|g| g.state == GoalState::AwaitingApproval) {
            let n = g.plan.as_ref().map_or(0, |p| p.steps.len());
            let body = match g.plan.as_ref().filter(|p| !p.summary.is_empty()) {
                Some(plan) => plan.summary.clone(),
                None => format!(
                    "The planner proposes {n} step{}. Nothing is built until you approve.",
                    if n == 1 { "" } else { "s" }
                ),
            };
            let mut d = Decision::new(
                format!("plan:{}", g.id),
                DecisionKind::Plan,
                format!("Approve the plan for “{}”", g.title),
                body,
                g.created_at,
            );
            d.goal_id = Some(g.id.clone());
            d.goal = Some(g.title.clone());
            d.agent = Some("Planner".to_string());
            out.push(d);
        }

        for t in tasks.iter().filter(|t| t.state == TaskState::Blocked && t.hold == Some(Hold::NeedsInput)) {
            let (ask, recommendation) = Self::split(t.question.as_deref().unwrap_or("An agent stopped to ask you."));
            let g = t.goal_id.as_deref().and_then(|id| goal_by_id.get(id));
            let at = t.thread.iter().rev().find(|n| n.kind == NoteKind::Question).map_or(t.created_at, |n| n.at);
            let mut d = Decision::new(format!("task:{}", t.id), DecisionKind::Question, Self::headline(&ask), ask, at);
            d.recommendation = recommendation;
            d.goal_id = g.map(|g| g.id.clone());
            d.goal = Some(g.map_or(&t.title, |g| &g.title).clone());
            d.agent = agent_name(t);
            d.step = t.step;
            d.task_id = Some(t.id.clone());
            out.push(d);
        }

        // Refused commands, one decision for each rule, however many runs hit it, so five agents stopped on `git fetch`
        // are one question.
        let mut by_rule: BTreeMap<String, Vec<(&JobRun, &PermissionDenial)>> = BTreeMap::new();
        for r in runs.iter().filter(|r| r.status == JobStatus::Done) {
            for d in &r.denials {
                by_rule.entry(d.rule()).or_default().push((r, d));
            }
        }
        for (rule, mut hits) in by_rule {
            hits.sort_by_key(|(r, _)| r.started_at);
            let mut seen = HashSet::new();
            let refusals: Vec<Refusal> = hits
                .iter()
                .filter(|(r, d)| seen.insert((r.id.as_str(), d.command.as_str())))
                .map(|(r, d)| Refusal { run_id: r.id.clone(), label: r.label().to_string(), command: d.command.clone() })
                .collect();
            let run_count = refusals.iter().map(|r| r.run_id.as_str()).collect::<HashSet<_>>().len();
            let name = rule.strip_prefix("Bash(").map_or(rule.as_str(), |rest| rest.strip_suffix(":*)").unwrap_or(rest));
            let title = if run_count == 1 {
                format!("An agent wants to run {name}")
            } else {
                format!("{run_count} agents want to run {name}")
            };
            let at = hits.iter().map(|(r, _)| r.finished_at.unwrap_or(r.started_at)).min().unwrap_or_else(Utc::now);
            let body = "These were refused because a background run has nobody to ask, so each stopped short. Allowing the rule lets them carry on.";
            let mut d = Decision::new(format!("perm:{rule}"), DecisionKind::Permission, title, body.to_string(), at);
            d.goal = Some("Permissions".to_string());
            d.refusals = refusals;
            d.rule = Some(rule);
            out.push(d);
        }

        // Read-only commands are one decision, not one each: allowing them is safe and the queue stays about real choices.
        let is_safe = |d: &Decision| d.kind == DecisionKind::Permission && d.rule.as_deref().is_some_and(SafeCommands::is_read_only);
        if out.iter().filter(|d| is_safe(d)).count() >= 2 {
            let (safe, mut rest): (Vec<Decision>, Vec<Decision>) = out.into_iter().partition(is_safe);
            let mut rules: Vec<String> = safe.iter().filter_map(|d| d.rule.clone()).collect();
            rules.sort();
            let names: Vec<String> = rules.iter().filter_map(|r| SafeCommands::command(r)).collect();
            let refusals: Vec<Refusal> = safe.iter().flat_map(|d| d.refusals.iter().cloned()).collect();
            let agents = refusals.iter().map(|r| r.run_id.as_str()).collect::<HashSet<_>>().len();
            let body = format!(
                "{agents} agent{} stopped on {}. None of them change files, branches or history, so they can be allowed once for everyone.",
                if agents == 1 { "" } else { "s" },
                names.join(", ")
            );
            let at = safe.iter().map(|d| d.at).min().unwrap_or_else(Utc::now);
            let title = format!("Allow {} read-only commands for every agent", rules.len());
            let mut d = Decision::new("perm:read-only".to_string(), DecisionKind::Permission, title, body, at);
            d.goal = Some("Permissions".to_string());
            d.refusals = refusals;
            d.rules = rules;
            rest.push(d);
            out = rest;
        }

        out.sort_by(|a, b| {
            a.kind
                .cmp(&b.kind)
                .then_with(|| a.goal.as_deref().unwrap_or("").cmp(b.goal.as_deref().unwrap_or("")))
                .then_with(|| a.at.cmp(&b.at))
        });
        out
    }

    /// The first sentence of a question, as a heading, shortened at a word.
    pub fn headline(ask: &str) -> String {
        const MARKS: [char; 3] = ['?', '.', '!'];
        let first = ask.split(MARKS).find(|part| !part.is_empty()).unwrap_or(ask);
        let mark = ask.chars().nth(first.chars().count()).filter(|c| MARKS.contains(c));
        let mut sentence = first.to_string();
        sentence.extend(mark);
        let Some((end, _)) = sentence.char_indices().nth(90) else { return sentence };
        let cut = &sentence[..end];
        format!("{}…", cut.rfind(' ').map_or(cut, |space| &cut[..space]))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::agent_permissions::AgentPermissions;
    use crate::jobs::{JobGrants, JobKind};
    use crate::tasks::Brief;

    #[test]
    fn a_question_is_split_from_its_recommendation() {
        let (ask, recommendation) = DecisionQueue::split(
            "Where is the survey? The file is not in this worktree. I recommend the researcher writes it here, then I run just docs.",
        );
        assert_eq!(ask, "Where is the survey? The file is not in this worktree.");
        assert_eq!(recommendation.as_deref(), Some("the researcher writes it here, then I run just docs"));
    }

    #[test]
    fn a_question_without_a_recommendation_is_kept_whole() {
        assert_eq!(DecisionQueue::split("Which branch should I use?"), ("Which branch should I use?".to_string(), None));
    }

    #[test]
    fn an_empty_recommendation_is_not_one() {
        assert_eq!(DecisionQueue::split("Ready? I recommend ").1, None);
    }

    #[test]
    fn a_headline_is_the_first_sentence_cut_at_a_word() {
        assert_eq!(DecisionQueue::headline("Where is the survey? It is missing."), "Where is the survey?");
        let h = DecisionQueue::headline(&"word ".repeat(40));
        assert!(h.ends_with('…'));
        assert!(h.chars().count() <= 92);
    }

    fn task(title: &str) -> FactoryTask {
        FactoryTask::new(title, "agent:engineer", None, Brief::new("x"), Vec::new())
    }

    fn refused(n: i64, commands: &[&str]) -> JobRun {
        let mut r = JobRun::new(JobKind::Custom, Some(n), format!("Fix #{n}"));
        r.status = JobStatus::Done;
        r.denials = commands.iter().map(|c| PermissionDenial::new("Bash", *c)).collect();
        r
    }

    fn queue(runs: &[JobRun]) -> Vec<Decision> {
        DecisionQueue::build(&[], &[], runs, |_| None)
    }

    #[test]
    fn blocked_tasks_plans_and_refusals_are_all_in_the_queue_in_order() {
        let mut held = task("Apply edits");
        held.state = TaskState::Blocked;
        held.hold = Some(Hold::NeedsInput);
        held.question = Some("Can I merge? I recommend yes.".into());
        let mut approval = task("Plan");
        approval.state = TaskState::Blocked;
        approval.hold = Some(Hold::AwaitingApproval); // approvals of a single run are not this queue's
        let mut goal = FactoryGoal::new("Do a thing");
        goal.state = GoalState::AwaitingApproval;
        let mut run = JobRun::new(JobKind::Custom, None, "Fix");
        run.status = JobStatus::Done;
        run.denials = vec![PermissionDenial::new("Bash", "git fetch origin main")];

        let q = DecisionQueue::build(&[held, approval], &[goal], &[run], |_| Some("Software Engineer".into()));
        assert_eq!(
            q.iter().map(|d| d.kind).collect::<Vec<_>>(),
            [DecisionKind::Plan, DecisionKind::Question, DecisionKind::Permission]
        );
        assert_eq!(q[1].recommendation.as_deref(), Some("yes"));
        assert_eq!(q[1].agent.as_deref(), Some("Software Engineer"));
        assert_eq!(q[2].rule.as_deref(), Some("Bash(git fetch:*)"));
    }

    #[test]
    fn the_same_refusal_from_several_runs_is_one_decision() {
        let runs: Vec<_> = (1..=3).map(|n| refused(n, &["git fetch origin main"])).collect();
        let q = queue(&runs);
        assert_eq!(q.len(), 1);
        assert_eq!(q[0].refusals.len(), 3);
        assert!(q[0].title.starts_with("3 agents"));
    }

    #[test]
    fn read_only_commands_are_one_decision_and_the_rest_stay_apart() {
        let runs = [
            refused(1, &["git status", "git fetch origin main"]),
            refused(2, &["git rev-parse HEAD", "grep -r token rs"]),
            refused(3, &["git status --short"]),
        ];
        let q = queue(&runs);
        let safe: Vec<_> = q.iter().filter(|d| !d.rules.is_empty()).collect();
        assert_eq!(safe.len(), 1);
        assert_eq!(safe[0].rules, ["Bash(git rev-parse:*)", "Bash(git status:*)", "Bash(grep:*)"]);
        assert_eq!(safe[0].title, "Allow 3 read-only commands for every agent");
        assert_eq!(
            safe[0].refusals.iter().map(|r| r.command.as_str()).collect::<HashSet<_>>(),
            HashSet::from(["git status", "git rev-parse HEAD", "grep -r token rs", "git status --short"])
        );
        // git fetch changes the repository, so it is still its own question.
        assert_eq!(q.iter().filter(|d| d.rule.as_deref() == Some("Bash(git fetch:*)")).count(), 1);
        assert_eq!(q.len(), 2);
    }

    #[test]
    fn a_single_read_only_command_is_not_batched() {
        let q = queue(&[refused(1, &["git status"]), refused(2, &["git status"])]);
        assert_eq!(q.len(), 1);
        assert!(q[0].rules.is_empty());
        assert_eq!(q[0].rule.as_deref(), Some("Bash(git status:*)"));
    }

    #[test]
    fn only_commands_that_cannot_write_are_read_only() {
        for ok in ["git status:*", "git diff:*", "git log:*", "grep:*", "cd:*", "ls:*"] {
            assert!(SafeCommands::is_read_only(&format!("Bash({ok})")), "{ok}");
        }
        for no in [
            "Bash(git branch:*)",
            "Bash(git fetch:*)",
            "Bash(git merge:*)",
            "Bash(git switch:*)",
            "Bash(sed:*)",
            "Bash(find:*)",
            "Bash(cat:*)",
            "Bash(python3:*)",
            "Edit(a.rs)",
            "Bash",
        ] {
            assert!(!SafeCommands::is_read_only(no), "{no}");
        }
    }

    #[test]
    fn a_run_that_is_still_running_has_no_decision() {
        let mut r = refused(1, &["git fetch"]);
        r.status = JobStatus::Running;
        assert!(queue(&[r]).is_empty());
    }

    #[test]
    fn an_edit_refused_on_one_file_is_allowed_for_that_file_only() {
        let d = PermissionDenial::new("Edit", "/Users/me/acme/.claude/worktrees/agent-1/docs/research/survey.md");
        assert_eq!(d.rule(), "Edit(docs/research/survey.md)");
        assert_eq!(PermissionDenial::new("MultiEdit", "docs/a.md").rule(), "Edit(docs/a.md)");
        assert_eq!(PermissionDenial::new("Write", "").rule(), "Write");
    }

    fn paths(list: &[&str]) -> Option<Vec<String>> {
        Some(list.iter().map(|s| s.to_string()).collect())
    }

    #[test]
    fn a_run_limited_to_paths_gets_scoped_edit_rules() {
        assert_eq!(AgentPermissions::edit_rules(&JobGrants::default()), ["Edit", "Write"]);
        let scoped = JobGrants { edit_paths: paths(&["docs/**"]), ..Default::default() };
        assert_eq!(AgentPermissions::edit_rules(&scoped), ["Edit(docs/**)", "Write(docs/**)"]);
        let yolo = JobGrants { yolo: true, ..scoped };
        assert_eq!(AgentPermissions::edit_rules(&yolo), ["Edit", "Write"], "YOLO skips every check");
    }

    #[test]
    fn only_an_agents_own_paths_narrow_a_run() {
        let global = AgentPermissions::default();
        let narrowed = |agent: Option<&AgentPermissions>| AgentPermissions::effective(&global, agent, &JobGrants::default()).edit_paths;
        let agent = |list: &[&str]| AgentPermissions { edit_paths: paths(list), ..Default::default() };
        assert_eq!(narrowed(Some(&agent(&["docs/**"]))), paths(&["docs/**"]));
        assert_eq!(narrowed(Some(&agent(&[]))), None);
        assert_eq!(narrowed(None), None);
    }

    #[test]
    fn paths_are_cleaned_before_they_become_rules() {
        assert_eq!(AgentPermissions::clean_path(" ./docs/** ").as_deref(), Some("docs/**"));
        for bad in ["/etc/passwd", "../secrets", "docs/(x)", ""] {
            assert_eq!(AgentPermissions::clean_path(bad), None, "{bad}");
        }
    }
}
