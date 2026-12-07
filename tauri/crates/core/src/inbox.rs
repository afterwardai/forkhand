//! Port of `Inbox.swift`: what needs you, one item per pull request and per agent worktree.

use std::cmp::Reverse;
use std::collections::{HashMap, HashSet};

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};

use crate::fleet::{FleetEntry, FleetStatus};
use crate::pull_request::{Checks, Mergeable, PullRequest, Review};
use crate::text::plural;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum InboxKind {
    /// Someone is waiting on you.
    ReviewRequested,
    /// Your PR can't merge.
    Conflicts,
    /// Your PR was sent back.
    ChangesRequested,
    /// Your PR is red.
    CiFailing,
    /// The PR it was stacked on has merged.
    NeedsRestack,
    /// Approved and green.
    ReadyToMerge,
    /// An agent's commits that exist only on this machine.
    UnpushedWork,
    /// Uncommitted work, no agent running.
    IdleChanges,
}

impl InboxKind {
    pub const ALL: [InboxKind; 8] = [
        InboxKind::ReviewRequested,
        InboxKind::Conflicts,
        InboxKind::ChangesRequested,
        InboxKind::CiFailing,
        InboxKind::NeedsRestack,
        InboxKind::ReadyToMerge,
        InboxKind::UnpushedWork,
        InboxKind::IdleChanges,
    ];

    pub fn title(self) -> &'static str {
        match self {
            InboxKind::ReviewRequested => "Review requested",
            InboxKind::Conflicts => "Merge conflicts",
            InboxKind::ChangesRequested => "Changes requested",
            InboxKind::CiFailing => "Checks failing",
            InboxKind::NeedsRestack => "Needs restack",
            InboxKind::ReadyToMerge => "Ready to merge",
            InboxKind::UnpushedWork => "Unpushed agent work",
            InboxKind::IdleChanges => "Uncommitted, agent idle",
        }
    }

    pub fn is_pull_request(self) -> bool {
        self <= InboxKind::ReadyToMerge
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct InboxItem {
    /// "pr:123" or "wt:/path".
    pub id: String,
    pub kind: InboxKind,
    pub title: String,
    /// Why it's here, in a sentence.
    pub detail: String,
    pub pr: Option<PullRequest>,
    pub worktree_path: Option<String>,
    pub worktree_name: Option<String>,
    /// When it last changed. Dismissing hides an item until this moves.
    pub date: Option<DateTime<Utc>>,
}

#[derive(Debug, Clone, Default)]
pub struct InboxContext {
    pub me: String,
    /// Head branches of recently merged PRs, to spot stacks whose parent has landed.
    pub merged_heads: HashSet<String>,
    /// "origin/main" or "main".
    pub default_base: String,
}

pub struct InboxBuilder;

impl InboxBuilder {
    /// One item per pull request (its most urgent reason, with the others in the detail) plus agent worktrees that need you.
    pub fn build(prs: &[PullRequest], worktrees: &[(FleetEntry, FleetStatus)], context: &InboxContext) -> Vec<InboxItem> {
        let mut items = Vec::new();
        let base = &context.default_base;
        let trunk = base.split('/').rfind(|p| !p.is_empty()).unwrap_or(base);
        let me = context.me.to_lowercase();

        for p in prs {
            let mut reasons: Vec<(InboxKind, String)> = Vec::new();
            let mine = p.author.to_lowercase() == me;

            if !mine && !p.is_draft && p.reviewers.iter().any(|r| r.to_lowercase() == me) {
                reasons.push((InboxKind::ReviewRequested, format!("{} asked for your review", p.author)));
            }
            if mine {
                if p.mergeable == Mergeable::Conflicting {
                    reasons.push((InboxKind::Conflicts, format!("It has merge conflicts with {}", p.base)));
                }
                if p.review == Review::ChangesRequested {
                    reasons.push((InboxKind::ChangesRequested, "A reviewer requested changes".into()));
                }
                if !p.is_draft && p.checks == Checks::Failing {
                    reasons.push((InboxKind::CiFailing, "Checks are failing".into()));
                }
                if p.base != trunk && context.merged_heads.contains(&p.base) {
                    let detail = format!("{} was merged; retarget onto {trunk}", p.base);
                    reasons.push((InboxKind::NeedsRestack, detail));
                }
                if !p.is_draft
                    && p.review == Review::Approved
                    && p.checks != Checks::Failing
                    && p.mergeable != Mergeable::Conflicting
                    && reasons.is_empty()
                {
                    let passing = if p.checks == Checks::Passing { " and checks pass" } else { "" };
                    reasons.push((InboxKind::ReadyToMerge, format!("Approved{passing}")));
                }
            }
            let Some((kind, _)) = reasons.iter().min_by_key(|r| r.0) else { continue };
            let kind = *kind;
            reasons.sort_by_key(|r| r.0 != kind);
            items.push(InboxItem {
                id: format!("pr:{}", p.number),
                kind,
                title: p.title.clone(),
                detail: reasons.into_iter().map(|r| r.1).collect::<Vec<_>>().join(". "),
                pr: Some(p.clone()),
                worktree_path: None,
                worktree_name: None,
                date: p.updated_at,
            });
        }

        for (e, status) in worktrees {
            if e.agent.is_none() || e.is_main || !matches!(status, FleetStatus::Unpushed | FleetStatus::Dirty) {
                continue;
            }
            let dirty = e.dirty_files.len();
            // Commits that exist nowhere else are the bigger risk, even when the worktree also has uncommitted edits
            // (status ranks "uncommitted" higher, so check the facts, not the status). Work that already landed isn't at risk.
            let unlanded = e.pr_landed.is_none() && !e.is_merged;
            let (kind, detail) = if e.unpushed > 0 && unlanded {
                let mut detail =
                    format!("{} commit{} exist only on this machine", e.unpushed, plural(e.unpushed as usize));
                if dirty > 0 {
                    detail += &format!(", plus {dirty} uncommitted file{}", plural(dirty));
                }
                (InboxKind::UnpushedWork, detail)
            } else if dirty > 0 {
                let detail = format!("{dirty} uncommitted file{}, no agent running", plural(dirty));
                (InboxKind::IdleChanges, detail)
            } else {
                continue;
            };
            items.push(InboxItem {
                id: format!("wt:{}", e.path),
                kind,
                title: e.name.clone(),
                detail,
                pr: None,
                worktree_path: Some(e.path.clone()),
                worktree_name: Some(e.name.clone()),
                date: e.last_activity,
            });
        }

        // `None` sorts below every date, so it comes last.
        items.sort_by_key(|i| (i.kind, Reverse(i.date)));
        items
    }

    /// Dismissed items stay hidden until they change.
    pub fn visible(items: &[InboxItem], dismissed: &HashMap<String, DateTime<Utc>>) -> Vec<InboxItem> {
        items
            .iter()
            .filter(|item| match dismissed.get(&item.id) {
                None => true,
                Some(at) => item.date.is_some_and(|changed| changed > *at),
            })
            .cloned()
            .collect()
    }

    /// The items to list under one reason. An item has one main reason, but a pull request that was sent back, or that is
    /// approved and still not merged, is also listed under that heading whatever else is wrong with it, so neither is hidden
    /// behind a conflict or a red check.
    pub fn members(kind: InboxKind, items: &[InboxItem], me: Option<&str>) -> Vec<InboxItem> {
        items
            .iter()
            .filter(|item| {
                if item.kind == kind {
                    return true;
                }
                let (Some(pr), Some(me)) = (&item.pr, me) else { return false };
                if pr.author.to_lowercase() != me.to_lowercase() {
                    return false;
                }
                match kind {
                    InboxKind::ChangesRequested => pr.review == Review::ChangesRequested,
                    InboxKind::ReadyToMerge => !pr.is_draft && pr.review == Review::Approved,
                    _ => false,
                }
            })
            .cloned()
            .collect()
    }

    /// Why an approved pull request has not merged yet, for the row that lists it.
    pub fn blocker(pr: &PullRequest) -> Option<String> {
        if pr.mergeable == Mergeable::Conflicting {
            return Some(format!("It conflicts with {}", pr.base));
        }
        match pr.checks {
            Checks::Failing => Some("Its checks are failing".into()),
            Checks::Pending => Some("Its checks are still running".into()),
            _ => None,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::agent_detector::AgentKind;

    fn pr(n: i64) -> PullRequest {
        PullRequest {
            updated_at: DateTime::from_timestamp(100, 0),
            ..PullRequest::new(n, format!("PR {n}"), format!("h{n}"), "main", "sam")
        }
    }

    fn requested(n: i64, author: &str, reviewers: &[&str]) -> PullRequest {
        PullRequest { author: author.into(), reviewers: reviewers.iter().map(|r| r.to_string()).collect(), ..pr(n) }
    }

    fn updated(p: PullRequest, seconds: i64) -> PullRequest {
        PullRequest { updated_at: DateTime::from_timestamp(seconds, 0), ..p }
    }

    fn context() -> InboxContext {
        InboxContext {
            me: "sam".into(),
            merged_heads: HashSet::from(["parent-branch".to_string()]),
            default_base: "origin/main".into(),
        }
    }

    fn build(prs: &[PullRequest]) -> Vec<InboxItem> {
        InboxBuilder::build(prs, &[], &context())
    }

    fn kinds(items: &[InboxItem]) -> Vec<InboxKind> {
        items.iter().map(|i| i.kind).collect()
    }

    fn ids(items: &[InboxItem]) -> Vec<&str> {
        items.iter().map(|i| i.id.as_str()).collect()
    }

    #[test]
    fn review_requested_only_for_others_non_draft_prs() {
        assert_eq!(kinds(&build(&[requested(1, "ann", &["sam"])])), [InboxKind::ReviewRequested]);
        assert!(build(&[PullRequest { is_draft: true, ..requested(2, "ann", &["sam"]) }]).is_empty());
        assert!(build(&[requested(3, "ann", &["bob"])]).is_empty());
        assert!(build(&[requested(4, "sam", &["sam"])]).is_empty()); // your own PR is never "review requested"
    }

    #[test]
    fn my_prs_surface_their_most_urgent_problem_and_list_the_rest() {
        let i = build(&[PullRequest {
            review: Review::ChangesRequested,
            checks: Checks::Failing,
            mergeable: Mergeable::Conflicting,
            ..pr(1)
        }]);
        assert_eq!(i.len(), 1);
        assert_eq!(i[0].kind, InboxKind::Conflicts);
        assert!(i[0].detail.contains("requested changes"));
        assert!(i[0].detail.contains("Checks are failing"));
    }

    #[test]
    fn other_peoples_prs_never_appear_as_problems() {
        let p = PullRequest { author: "ann".into(), review: Review::ChangesRequested, checks: Checks::Failing, ..pr(1) };
        assert!(build(&[p]).is_empty());
    }

    #[test]
    fn drafts_do_not_nag_about_ci() {
        assert!(build(&[PullRequest { is_draft: true, checks: Checks::Failing, ..pr(1) }]).is_empty());
        assert_eq!(kinds(&build(&[PullRequest { checks: Checks::Failing, ..pr(2) }])), [InboxKind::CiFailing]);
    }

    #[test]
    fn stack_whose_parent_merged_needs_restack() {
        let on = |base: &str| PullRequest { base: base.into(), ..pr(1) };
        assert_eq!(kinds(&build(&[on("parent-branch")])), [InboxKind::NeedsRestack]);
        assert!(build(&[on("still-open-parent")]).is_empty());
    }

    #[test]
    fn ready_to_merge_needs_approval_and_no_problems() {
        let approved = |checks| PullRequest { review: Review::Approved, checks, ..pr(1) };
        assert_eq!(kinds(&build(&[approved(Checks::Passing)])), [InboxKind::ReadyToMerge]);
        assert_eq!(kinds(&build(&[approved(Checks::Failing)])), [InboxKind::CiFailing]);
        assert!(build(&[PullRequest { is_draft: true, ..approved(Checks::Passing) }]).is_empty());
    }

    #[test]
    fn sorted_by_urgency_then_recency() {
        let failing = |n| PullRequest { checks: Checks::Failing, ..pr(n) };
        let ready = PullRequest { review: Review::Approved, checks: Checks::Passing, ..pr(1) };
        let i = build(&[
            updated(ready, 900),
            updated(failing(2), 100),
            updated(requested(3, "ann", &["sam"]), 50),
            updated(failing(4), 500),
        ]);
        assert_eq!(ids(&i), ["pr:3", "pr:4", "pr:2", "pr:1"]);
    }

    fn worktree(name: &str, agent: Option<AgentKind>, unpushed: i64, dirty: &[&str]) -> FleetEntry {
        FleetEntry {
            path: format!("/r/{name}"),
            name: name.into(),
            branch: Some(format!("claude/{name}")),
            head: "a".into(),
            dirty_files: dirty.iter().map(|d| d.to_string()).collect(),
            ahead: unpushed,
            agent,
            unpushed,
            ..FleetEntry::default()
        }
    }

    #[test]
    fn agent_worktrees_only_when_at_risk_and_agent_owned() {
        let claude = Some(AgentKind::Claude);
        let main = FleetEntry { is_main: true, ..worktree("main", claude, 0, &["z"]) };
        let items = InboxBuilder::build(
            &[],
            &[
                (worktree("a", claude, 3, &[]), FleetStatus::Unpushed),
                (worktree("b", claude, 0, &["x", "y"]), FleetStatus::Dirty),
                (worktree("c", None, 2, &[]), FleetStatus::Unpushed), // not an agent worktree
                (main, FleetStatus::Dirty),                           // never the main checkout
                (worktree("d", claude, 0, &[]), FleetStatus::Running),
            ],
            &context(),
        );
        assert_eq!(ids(&items), ["wt:/r/a", "wt:/r/b"]);
        assert_eq!(kinds(&items), [InboxKind::UnpushedWork, InboxKind::IdleChanges]);
        assert!(items[0].detail.contains("3 commits"));
    }

    #[test]
    fn unpushed_commits_outrank_uncommitted_edits() {
        let build = |unpushed, dirty: &[&str], pr_landed| {
            let w = FleetEntry { pr_landed, ..worktree("x", Some(AgentKind::Claude), unpushed, dirty) };
            InboxBuilder::build(&[], &[(w, FleetStatus::Dirty)], &context())
        };
        // Status says "dirty" (it outranks unpushed), but 44 commits exist nowhere else: lead with that.
        let both = build(44, &["a", "b"], None);
        assert_eq!(kinds(&both), [InboxKind::UnpushedWork]);
        assert!(both[0].detail.contains("44 commits exist only on this machine"));
        assert!(both[0].detail.contains("plus 2 uncommitted files"));
        // Only uncommitted edits: the lesser item.
        assert_eq!(kinds(&build(0, &["a"], None)), [InboxKind::IdleChanges]);
        // Its work landed through a merged PR: the local commits aren't at risk, so only the edits matter.
        assert_eq!(kinds(&build(5, &["a"], Some(9))), [InboxKind::IdleChanges]);
    }

    #[test]
    fn dismissed_items_return_only_when_they_change() {
        let failing = |n, at| updated(PullRequest { checks: Checks::Failing, ..pr(n) }, at);
        let items = build(&[failing(1, 100), failing(2, 300)]);
        let at = DateTime::from_timestamp(200, 0).unwrap();
        let dismissed = HashMap::from([("pr:1".to_string(), at), ("pr:2".to_string(), at)]);
        assert_eq!(ids(&InboxBuilder::visible(&items, &dismissed)), ["pr:2"]); // pr:2 changed after it was dismissed
        assert_eq!(InboxBuilder::visible(&items, &HashMap::new()).len(), 2);
    }

    #[test]
    fn an_approved_or_sent_back_pr_is_listed_there_even_when_something_else_is_wrong() {
        let item = |n, kind, p: PullRequest| InboxItem {
            id: format!("pr:{n}"),
            kind,
            title: p.title.clone(),
            detail: String::new(),
            pr: Some(PullRequest { number: n, head: "h".into(), ..p }),
            worktree_path: None,
            worktree_name: None,
            date: None,
        };
        let approved = || PullRequest { review: Review::Approved, ..pr(0) };
        let items = [
            item(1, InboxKind::Conflicts, PullRequest { mergeable: Mergeable::Conflicting, ..approved() }),
            item(2, InboxKind::CiFailing, PullRequest { review: Review::ChangesRequested, checks: Checks::Failing, ..pr(2) }),
            item(3, InboxKind::ReadyToMerge, approved()),
            item(4, InboxKind::Conflicts, PullRequest { is_draft: true, ..approved() }),
            item(5, InboxKind::ReviewRequested, PullRequest { author: "ann".into(), ..approved() }),
        ];
        let members = |kind, me| InboxBuilder::members(kind, &items, me).into_iter().map(|i| i.id).collect::<Vec<_>>();
        // not a draft, and not someone else's
        assert_eq!(members(InboxKind::ReadyToMerge, Some("Sam")), ["pr:1", "pr:3"]);
        assert_eq!(members(InboxKind::ChangesRequested, Some("sam")), ["pr:2"]);
        assert_eq!(members(InboxKind::Conflicts, Some("sam")), ["pr:1", "pr:4"]); // its main reason still lists it
        assert_eq!(members(InboxKind::ReadyToMerge, None), ["pr:3"]);
        let blocker = |i: usize| InboxBuilder::blocker(items[i].pr.as_ref().unwrap());
        assert_eq!(blocker(0).as_deref(), Some("It conflicts with main"));
        assert_eq!(blocker(1).as_deref(), Some("Its checks are failing"));
        assert_eq!(blocker(2), None);
    }
}
