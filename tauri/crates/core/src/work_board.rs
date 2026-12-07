//! Port of `WorkBoard.swift`.
//!
//! One board for all open work. A card is a pull request, with the agent tasks on it shown on the card, or a task that
//! has no pull request yet. Cards sit in the lane that says what the work waits for, grouped inside it, and whatever
//! waits for you is also listed first.

use std::cmp::Ordering;
use std::collections::{BTreeMap, HashMap, HashSet};

use chrono::{DateTime, Duration, Utc};
use serde::{Deserialize, Serialize};

use crate::pipeline_stage::PipelineStage;
use crate::pr_risk::RiskTier;
use crate::pull_request::{Checks, Mergeable, PullRequest, Review};
use crate::tasks::{FactoryTask, Hold, TaskState};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum WorkLane {
    Building,
    Checks,
    Review,
    Ready,
}

impl WorkLane {
    pub const ALL: [WorkLane; 4] = [WorkLane::Building, WorkLane::Checks, WorkLane::Review, WorkLane::Ready];

    pub fn title(self) -> &'static str {
        match self {
            WorkLane::Building => "In progress",
            WorkLane::Checks => "Checks",
            WorkLane::Review => "In review",
            WorkLane::Ready => "Ready to merge",
        }
    }

    pub fn hint(self) -> &'static str {
        match self {
            WorkLane::Building => "Being written",
            WorkLane::Checks => "Waiting on CI or a conflict",
            WorkLane::Review => "Waiting on a reviewer",
            WorkLane::Ready => "Approved and green",
        }
    }

    pub fn lane(pr: &PullRequest) -> WorkLane {
        match PipelineStage::stage(pr) {
            PipelineStage::Implement => WorkLane::Building,
            PipelineStage::Validate => WorkLane::Checks,
            PipelineStage::Review => WorkLane::Review,
            PipelineStage::Ready => WorkLane::Ready,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum WorkScope {
    Mine,
    Team,
}

/// Why a card waits for you, most pressing first.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum WorkAttention {
    Question { task: String, text: String },
    Approval { task: String },
    ChangesRequested,
    ChecksFailing,
    Conflicts,
    ReviewRequested,
}

impl WorkAttention {
    pub fn rank(&self) -> u8 {
        match self {
            WorkAttention::Question { .. } => 0,
            WorkAttention::Approval { .. } => 1,
            WorkAttention::ChangesRequested => 2,
            WorkAttention::ChecksFailing => 3,
            WorkAttention::Conflicts => 4,
            WorkAttention::ReviewRequested => 5,
        }
    }

    pub fn label(&self) -> &'static str {
        match self {
            WorkAttention::Question { .. } => "An agent asks",
            WorkAttention::Approval { .. } => "Approve a plan",
            WorkAttention::ChangesRequested => "Changes requested",
            WorkAttention::ChecksFailing => "Checks failing",
            WorkAttention::Conflicts => "Conflicts",
            WorkAttention::ReviewRequested => "Your review",
        }
    }

    pub fn detail(&self) -> &str {
        match self {
            WorkAttention::Question { text, .. } => text,
            WorkAttention::Approval { .. } => "Nothing is written until you approve.",
            WorkAttention::ChangesRequested => "A reviewer asked for changes on your pull request.",
            WorkAttention::ChecksFailing => "CI is red on your pull request.",
            WorkAttention::Conflicts => "Your pull request no longer merges cleanly.",
            WorkAttention::ReviewRequested => "You were asked to review this.",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WorkItem {
    /// "pr:12" or "task:<id>".
    pub id: String,
    pub pr: Option<PullRequest>,
    /// The agent tasks on this pull request (open ones, and ones that finished recently), or the one task this card is.
    pub tasks: Vec<FactoryTask>,
    pub lane: WorkLane,
    pub mine: bool,
    pub attention: Option<WorkAttention>,
}

impl WorkItem {
    /// The task this card is, when it has no pull request.
    pub fn task(&self) -> Option<&FactoryTask> {
        if self.pr.is_none() {
            self.tasks.first()
        } else {
            None
        }
    }

    /// An agent is on it right now.
    pub fn working(&self) -> bool {
        self.tasks.iter().any(|t| t.state == TaskState::Claimed)
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LaneGroup {
    pub id: String,
    pub title: String,
    pub items: Vec<WorkItem>,
    /// Long lists of things nobody is acting on start folded.
    pub folded: bool,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WorkBoardModel {
    pub needs_you: Vec<WorkItem>,
    pub lanes: BTreeMap<WorkLane, Vec<LaneGroup>>,
    pub mine_count: usize,
    pub team_count: usize,
}

impl WorkBoardModel {
    /// Only the cards that carry one of these tasks: the board as one goal sees it.
    pub fn only(&self, task_ids: &HashSet<String>) -> WorkBoardModel {
        let keep = |i: &WorkItem| i.tasks.iter().any(|t| task_ids.contains(&t.id));
        let mut out = self.clone();
        out.needs_you.retain(keep);
        for groups in out.lanes.values_mut() {
            for group in groups.iter_mut() {
                group.items.retain(keep);
                group.folded = false;
            }
            groups.retain(|g| !g.items.is_empty());
        }
        out
    }

    pub fn count(&self, lane: WorkLane) -> usize {
        self.lanes.get(&lane).map_or(0, |groups| groups.iter().map(|g| g.items.len()).sum())
    }
}

pub struct WorkBoard;

impl WorkBoard {
    fn same(a: &str, b: Option<&str>) -> bool {
        b.is_some_and(|b| b.to_lowercase() == a.to_lowercase())
    }

    pub fn is_author(pr: &PullRequest, me: Option<&str>) -> bool {
        Self::same(&pr.author, me)
    }

    pub fn is_reviewer(pr: &PullRequest, me: Option<&str>) -> bool {
        pr.reviewers.iter().any(|r| Self::same(r, me))
    }

    pub fn is_mine(pr: &PullRequest, me: Option<&str>) -> bool {
        Self::is_author(pr, me) || Self::is_reviewer(pr, me)
    }

    /// A task is shown while it is open, and for a day after it settles, so a result isn't lost the moment it arrives.
    fn visible(t: &FactoryTask, now: DateTime<Utc>) -> bool {
        t.is_open() || now - t.settled_at.unwrap_or(t.created_at) < Duration::days(1)
    }

    fn held(t: &FactoryTask) -> WorkAttention {
        if t.hold == Some(Hold::AwaitingApproval) {
            WorkAttention::Approval { task: t.id.clone() }
        } else {
            let text = t.question.clone().unwrap_or_else(|| "An agent stopped to ask you.".to_string());
            WorkAttention::Question { task: t.id.clone(), text }
        }
    }

    fn attention(pr: &PullRequest, tasks: &[FactoryTask], me: Option<&str>) -> Option<WorkAttention> {
        if let Some(t) = tasks.iter().find(|t| t.state == TaskState::Blocked) {
            return Some(Self::held(t));
        }
        if Self::is_author(pr, me) && !pr.is_draft {
            if pr.review == Review::ChangesRequested {
                return Some(WorkAttention::ChangesRequested);
            }
            if pr.checks == Checks::Failing {
                return Some(WorkAttention::ChecksFailing);
            }
            if pr.mergeable == Mergeable::Conflicting {
                return Some(WorkAttention::Conflicts);
            }
        }
        (Self::is_reviewer(pr, me) && !pr.is_draft && pr.review != Review::Approved).then_some(WorkAttention::ReviewRequested)
    }

    pub fn build(
        prs: &[PullRequest],
        tasks: &[FactoryTask],
        me: Option<&str>,
        scope: WorkScope,
        risk: &HashMap<i64, RiskTier>,
        now: DateTime<Utc>,
    ) -> WorkBoardModel {
        let mut model = WorkBoardModel::default();
        let shown: Vec<&FactoryTask> = tasks.iter().filter(|t| Self::visible(t, now) && t.job != "follow-up").collect();
        let open: HashSet<i64> = prs.iter().map(|p| p.number).collect();
        let mut all = Vec::new();
        for pr in prs {
            let mut on_it: Vec<FactoryTask> =
                shown.iter().filter(|t| t.pr_number == Some(pr.number)).map(|&t| t.clone()).collect();
            on_it.sort_by_key(|t| std::cmp::Reverse(t.created_at));
            all.push(WorkItem {
                id: format!("pr:{}", pr.number),
                lane: WorkLane::lane(pr),
                mine: Self::is_mine(pr, me) || !on_it.is_empty(),
                attention: Self::attention(pr, &on_it, me),
                pr: Some(pr.clone()),
                tasks: on_it,
            });
        }
        // Tasks with no open pull request are cards of their own. They are always yours: you asked for them here.
        for &t in shown.iter().filter(|t| t.pr_number.is_none_or(|n| !open.contains(&n))) {
            all.push(WorkItem {
                id: format!("task:{}", t.id),
                pr: None,
                tasks: vec![t.clone()],
                lane: WorkLane::Building,
                mine: true,
                attention: (t.state == TaskState::Blocked).then(|| Self::held(t)),
            });
        }
        model.mine_count = all.iter().filter(|i| i.mine).count();
        model.team_count = all.len();

        // Yours first, then the riskiest, then the newest.
        let order = |a: &WorkItem, b: &WorkItem| -> Ordering {
            let tier = |i: &WorkItem| i.pr.as_ref().and_then(|p| risk.get(&p.number).copied());
            let date = |i: &WorkItem| i.pr.as_ref().and_then(|p| p.updated_at).or_else(|| i.tasks.first().map(|t| t.created_at));
            b.mine.cmp(&a.mine).then_with(|| tier(b).cmp(&tier(a))).then_with(|| date(b).cmp(&date(a)))
        };
        model.needs_you = all.iter().filter(|i| i.attention.is_some()).cloned().collect();
        let rank = |i: &WorkItem| i.attention.as_ref().map_or(u8::MAX, WorkAttention::rank);
        model.needs_you.sort_by(|a, b| rank(a).cmp(&rank(b)).then_with(|| order(a, b)));

        if scope == WorkScope::Mine {
            all.retain(|i| i.mine);
        }
        for lane in WorkLane::ALL {
            let items: Vec<WorkItem> = all.iter().filter(|i| i.lane == lane).cloned().collect();
            let groups: Vec<(&str, &str, Vec<WorkItem>, Option<usize>)> = match lane {
                WorkLane::Building => {
                    let on_it = |i: &WorkItem| match &i.pr {
                        None => i.tasks.first().is_some_and(FactoryTask::is_open),
                        Some(_) => i.tasks.iter().any(FactoryTask::is_open),
                    };
                    let (agents, rest): (Vec<_>, Vec<_>) = items.into_iter().partition(on_it);
                    let (finished, drafts): (Vec<_>, Vec<_>) =
                        rest.into_iter().partition(|i| i.task().is_some_and(|t| !t.is_open()));
                    vec![
                        ("agents", "Agents on it", agents, None),
                        ("drafts", "Drafts", drafts, Some(8)),
                        ("finished", "Finished today", finished, Some(4)),
                    ]
                }
                WorkLane::Checks => {
                    let (red, running): (Vec<_>, Vec<_>) = items.into_iter().partition(|i| {
                        i.pr.as_ref().is_some_and(|p| p.checks == Checks::Failing || p.mergeable == Mergeable::Conflicting)
                    });
                    vec![("red", "Failing or conflicting", red, None), ("running", "Checks running", running, None)]
                }
                WorkLane::Review => {
                    let (changes, waiting): (Vec<_>, Vec<_>) = items
                        .into_iter()
                        .partition(|i| i.pr.as_ref().is_some_and(|p| p.review == Review::ChangesRequested));
                    vec![("changes", "Changes requested", changes, None), ("waiting", "Waiting for a review", waiting, Some(12))]
                }
                WorkLane::Ready => vec![("ready", "", items, None)],
            };
            let groups = groups
                .into_iter()
                .filter(|(_, _, items, _)| !items.is_empty())
                .map(|(id, title, mut items, fold_over)| {
                    items.sort_by(order);
                    let folded = fold_over.is_some_and(|n| items.len() > n);
                    LaneGroup { id: id.to_string(), title: title.to_string(), items, folded }
                })
                .collect();
            model.lanes.insert(lane, groups);
        }
        model
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tasks::{Brief, FollowUp, TaskBoard};

    fn pr(n: i64, author: &str) -> PullRequest {
        PullRequest {
            review: Review::Required,
            checks: Checks::Passing,
            mergeable: Mergeable::Mergeable,
            ..PullRequest::new(n, format!("PR {n}"), format!("h{n}"), "main", author)
        }
    }

    fn task(title: &str, job: &str, pr: Option<i64>) -> FactoryTask {
        FactoryTask::new(title, job, pr, Brief::new("x"), Vec::new())
    }

    fn build(prs: &[PullRequest], tasks: &[FactoryTask], me: Option<&str>, scope: WorkScope) -> WorkBoardModel {
        WorkBoard::build(prs, tasks, me, scope, &HashMap::new(), Utc::now())
    }

    fn ids(items: &[WorkItem]) -> Vec<&str> {
        items.iter().map(|i| i.id.as_str()).collect()
    }

    fn titles(groups: &[LaneGroup]) -> Vec<&str> {
        groups.iter().map(|g| g.title.as_str()).collect()
    }

    #[test]
    fn one_pull_request_is_one_card_with_its_tasks_on_it() {
        let fix = task("Resolve feedback · #1", "resolveFeedback", Some(1));
        let solo = task("Implement · limiter", "implement", None);
        let mut timer = task("Check CI", "follow-up", Some(1));
        timer.follow_up = Some(FollowUp { action: "check-ci".into(), due: Utc::now(), tries: 0 });
        let (fix_id, solo_id) = (fix.id.clone(), solo.id.clone());
        let mut all = vec![fix, solo, timer];
        TaskBoard::claim(&fix_id, "r", &mut all, Utc::now());
        TaskBoard::claim(&solo_id, "r2", &mut all, Utc::now());
        TaskBoard::block(&solo_id, Hold::NeedsInput, "100 or 500?", &mut all, Utc::now());
        let prs = [
            pr(1, "Me"),
            PullRequest { is_draft: true, ..pr(2, "bob") },
            PullRequest { reviewers: vec!["me".into()], ..pr(3, "bob") },
            PullRequest { review: Review::Approved, ..pr(4, "amy") },
        ];
        let m = build(&prs, &all, Some("me"), WorkScope::Team);
        assert_eq!(m.team_count, 5); // four pull requests and one task with none; the timer is not a card
        let one = m.lanes[&WorkLane::Review].iter().flat_map(|g| &g.items).find(|i| i.id == "pr:1").unwrap();
        assert_eq!(one.tasks.iter().map(|t| &t.id).collect::<Vec<_>>(), [&fix_id]);
        assert!(one.working());
        assert!(one.mine);
        assert_eq!(titles(&m.lanes[&WorkLane::Building]), ["Agents on it", "Drafts"]);
        let solo_card = format!("task:{solo_id}");
        assert_eq!(ids(&m.lanes[&WorkLane::Building][0].items), [solo_card.as_str()]);
        assert_eq!(m.count(WorkLane::Ready), 1);
        // What waits for you comes first: the agent's question, then the review you were asked for.
        assert_eq!(ids(&m.needs_you), [solo_card.as_str(), "pr:3"]);
        assert_eq!(m.needs_you[0].attention, Some(WorkAttention::Question { task: solo_id, text: "100 or 500?".into() }));
        assert_eq!(m.needs_you[1].attention, Some(WorkAttention::ReviewRequested));
    }

    #[test]
    fn a_goal_sees_only_the_cards_that_carry_its_tasks() {
        let part = task("Part", "implement", None);
        let other = task("Other", "implement", None);
        let id = part.id.clone();
        let m = build(&[pr(1, "me")], &[part, other], Some("me"), WorkScope::Team);
        let narrowed = m.only(&HashSet::from([id.clone()]));
        let shown: Vec<&str> = narrowed.lanes.values().flatten().flat_map(|g| &g.items).map(|i| i.id.as_str()).collect();
        assert_eq!(shown, [format!("task:{id}")]);
        assert!(narrowed.lanes.values().flatten().all(|g| !g.folded && !g.items.is_empty()));
    }

    #[test]
    fn mine_hides_other_peoples_work_but_not_what_waits_for_you() {
        let prs = [
            PullRequest { review: Review::ChangesRequested, ..pr(1, "me") },
            pr(2, "bob"),
            PullRequest { is_draft: true, ..pr(3, "bob") },
            PullRequest { checks: Checks::Failing, ..pr(5, "me") },
            PullRequest { mergeable: Mergeable::Conflicting, ..pr(6, "me") },
        ];
        let mine = build(&prs, &[], Some("me"), WorkScope::Mine);
        assert_eq!(mine.mine_count, 3);
        assert_eq!(mine.team_count, 5);
        let shown: HashSet<&str> = mine.lanes.values().flatten().flat_map(|g| &g.items).map(|i| i.id.as_str()).collect();
        assert_eq!(shown, HashSet::from(["pr:1", "pr:5", "pr:6"]));
        let labels: Vec<_> = mine.needs_you.iter().map(|i| i.attention.as_ref().unwrap().label()).collect();
        assert_eq!(labels, ["Changes requested", "Checks failing", "Conflicts"]);
        assert_eq!(titles(&mine.lanes[&WorkLane::Review]), ["Changes requested"]);
        assert_eq!(titles(&mine.lanes[&WorkLane::Checks]), ["Failing or conflicting"]);
        // Without knowing who you are, nothing is "yours", and nobody else's red build is your problem.
        let anon = build(&prs, &[], None, WorkScope::Team);
        assert!(anon.needs_you.is_empty());
        assert_eq!(anon.mine_count, 0);
    }

    #[test]
    fn long_lists_fold_and_finished_tasks_age_out() {
        let drafts: Vec<_> = (1..=12).map(|n| PullRequest { is_draft: true, ..pr(n, "bob") }).collect();
        let risk = HashMap::from([(5, RiskTier::High)]);
        let m = WorkBoard::build(&drafts, &[], Some("me"), WorkScope::Team, &risk, Utc::now());
        assert!(m.lanes[&WorkLane::Building][0].folded);
        assert_eq!(m.lanes[&WorkLane::Building][0].items[0].id, "pr:5"); // riskiest first
        let done = task("Wiki", "wiki", None);
        let id = done.id.clone();
        let mut all = vec![done];
        let at = |s: i64| DateTime::from_timestamp(s, 0).unwrap();
        TaskBoard::claim(&id, "r", &mut all, Utc::now());
        TaskBoard::complete(&id, "ok", &mut all, at(1000));
        let soon = WorkBoard::build(&[], &all, Some("me"), WorkScope::Mine, &HashMap::new(), at(2000));
        assert_eq!(soon.lanes[&WorkLane::Building][0].title, "Finished today");
        let later = WorkBoard::build(&[], &all, Some("me"), WorkScope::Mine, &HashMap::new(), at(200_000));
        assert_eq!(later.team_count, 0);
    }
}
