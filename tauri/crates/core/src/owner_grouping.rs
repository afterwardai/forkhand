//! Port of `OwnerGrouping.swift`: open pull requests grouped by author or by requested reviewer, keeping stack shape.

use std::cmp::Reverse;
use std::collections::BTreeMap;

use serde::Serialize;

use crate::pull_request::{Checks, PRStack, PullRequest, Review};
use crate::stack_detector::StackDetector;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum OwnerRole {
    Author,
    Reviewer,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct OwnerGroup {
    pub owner: String,
    pub role: OwnerRole,
    pub stacks: Vec<PRStack>,
}

impl OwnerGroup {
    pub fn id(&self) -> String {
        let role = match self.role {
            OwnerRole::Author => "author",
            OwnerRole::Reviewer => "reviewer",
        };
        format!("{role}:{}", self.owner)
    }
    pub fn prs(&self) -> impl Iterator<Item = &PullRequest> {
        self.stacks.iter().flat_map(|s| s.entries.iter().map(|e| &e.pr))
    }
    pub fn pr_count(&self) -> usize {
        self.prs().count()
    }
    pub fn draft_count(&self) -> usize {
        self.prs().filter(|p| p.is_draft).count()
    }
    pub fn blocked_count(&self) -> usize {
        self.prs().filter(|p| p.checks == Checks::Failing || p.review == Review::ChangesRequested).count()
    }
    pub fn ready_count(&self) -> usize {
        self.prs().filter(|p| !p.is_draft && p.review == Review::Approved && p.checks != Checks::Failing).count()
    }
}

pub struct OwnerGrouping;

impl OwnerGrouping {
    /// Groups by PR author. A stack authored by several people appears once per author,
    /// filtered to that author's PRs but keeping the stack shape (depths preserved).
    pub fn by_author(prs: &[PullRequest]) -> Vec<OwnerGroup> {
        group(prs, OwnerRole::Author, |p| std::slice::from_ref(&p.author))
    }

    /// Groups by requested reviewer: the queue of PRs waiting on each person.
    pub fn by_reviewer(prs: &[PullRequest]) -> Vec<OwnerGroup> {
        group(prs, OwnerRole::Reviewer, |p| &p.reviewers)
    }
}

fn group(prs: &[PullRequest], role: OwnerRole, owners: fn(&PullRequest) -> &[String]) -> Vec<OwnerGroup> {
    let mut per_owner: BTreeMap<String, Vec<PRStack>> = BTreeMap::new();
    for stack in StackDetector::stacks(prs) {
        let mut names: Vec<&String> = stack.entries.iter().flat_map(|e| owners(&e.pr)).collect();
        names.sort();
        names.dedup();
        for name in names {
            let entries = stack.entries.iter().filter(|e| owners(&e.pr).contains(name)).cloned().collect();
            per_owner.entry(name.clone()).or_default().push(PRStack { entries });
        }
    }
    let mut groups: Vec<OwnerGroup> =
        per_owner.into_iter().map(|(owner, stacks)| OwnerGroup { owner, role, stacks }).collect();
    groups.sort_by_key(|g| Reverse(g.pr_count()));
    groups
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pr(number: i64, head: &str, base: &str, author: &str) -> PullRequest {
        PullRequest::new(number, format!("t{number}"), head, base, author)
    }

    #[test]
    fn groups_by_author_keeping_depth() {
        let g = OwnerGrouping::by_author(&[pr(1, "a", "main", "ann"), pr(2, "b", "a", "bob"), pr(3, "c", "main", "ann")]);
        assert_eq!(g.iter().find(|g| g.owner == "ann").unwrap().pr_count(), 2);
        assert_eq!(g.iter().find(|g| g.owner == "bob").unwrap().stacks[0].entries[0].depth, 1);
    }

    #[test]
    fn groups_by_reviewer() {
        let with = |n, head: &str, reviewers: &[&str]| PullRequest {
            reviewers: reviewers.iter().map(|r| r.to_string()).collect(),
            ..pr(n, head, "main", "a")
        };
        let g = OwnerGrouping::by_reviewer(&[with(1, "a", &["zed"]), with(2, "b", &["zed", "amy"])]);
        assert_eq!(g.iter().find(|g| g.owner == "zed").unwrap().pr_count(), 2);
        assert_eq!(g.iter().find(|g| g.owner == "amy").unwrap().pr_count(), 1);
    }
}
