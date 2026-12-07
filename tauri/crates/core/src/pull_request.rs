//! Port of `PullRequest.swift`. `PullRequest::agent` is in `agent_detector`.

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PullRequest {
    pub number: i64,
    pub title: String,
    pub head: String,
    pub base: String,
    pub author: String,
    pub is_draft: bool,
    pub review: Review,
    pub checks: Checks,
    pub reviewers: Vec<String>,
    pub url: Option<String>,
    pub additions: i64,
    pub deletions: i64,
    pub updated_at: Option<DateTime<Utc>>,
    /// Whether GitHub can merge it cleanly. Only known once the slower second fetch has run.
    pub mergeable: Mergeable,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Review {
    Approved,
    ChangesRequested,
    Required,
    #[default]
    None,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Checks {
    Passing,
    Failing,
    Pending,
    #[default]
    None,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Mergeable {
    Mergeable,
    Conflicting,
    #[default]
    Unknown,
}

/// Where a PR stands, ordered most-urgent first so it sorts sensibly.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Health {
    Blocked,
    Waiting,
    Ready,
    Draft,
    None,
}

impl PullRequest {
    /// The Swift initialiser's required arguments; set the rest with struct update syntax.
    pub fn new(number: i64, title: impl Into<String>, head: impl Into<String>, base: impl Into<String>, author: impl Into<String>) -> Self {
        Self {
            number,
            title: title.into(),
            head: head.into(),
            base: base.into(),
            author: author.into(),
            is_draft: false,
            review: Review::None,
            checks: Checks::None,
            reviewers: Vec::new(),
            url: None,
            additions: 0,
            deletions: 0,
            updated_at: None,
            mergeable: Mergeable::Unknown,
        }
    }

    pub fn id(&self) -> i64 {
        self.number
    }

    pub fn health(&self) -> Health {
        if self.is_draft {
            Health::Draft
        } else if self.checks == Checks::Failing || self.review == Review::ChangesRequested {
            Health::Blocked
        } else if self.review == Review::Approved {
            Health::Ready
        } else if self.review == Review::Required || self.checks == Checks::Pending {
            Health::Waiting
        } else {
            Health::None
        }
    }

    /// Copy with CI status filled in (checks are fetched separately because they are slow).
    pub fn with_checks(&self, checks: Checks, mergeable: Option<Mergeable>) -> PullRequest {
        PullRequest { checks, mergeable: mergeable.unwrap_or(self.mergeable), ..self.clone() }
    }
}

/// A PR plus its position in a stack.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StackEntry {
    pub pr: PullRequest,
    /// 0 for the bottom of the stack (targets the trunk), +1 per level above.
    pub depth: usize,
}

/// Never empty.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PRStack {
    /// Bottom-first, depth-first order.
    pub entries: Vec<StackEntry>,
}

impl PRStack {
    pub fn id(&self) -> i64 {
        self.root().number
    }
    pub fn root(&self) -> &PullRequest {
        &self.entries[0].pr
    }
    pub fn trunk(&self) -> &str {
        &self.root().base
    }
    pub fn is_stacked(&self) -> bool {
        self.entries.len() > 1
    }
    pub fn authors(&self) -> Vec<&str> {
        let mut seen = std::collections::HashSet::new();
        self.entries.iter().map(|e| e.pr.author.as_str()).filter(|a| seen.insert(*a)).collect()
    }
    pub fn additions(&self) -> i64 {
        self.entries.iter().map(|e| e.pr.additions).sum()
    }
    pub fn deletions(&self) -> i64 {
        self.entries.iter().map(|e| e.pr.deletions).sum()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn make(is_draft: bool, review: Review, checks: Checks) -> PullRequest {
        PullRequest { is_draft, review, checks, ..PullRequest::new(1, "t", "h", "main", "a") }
    }

    #[test]
    fn health_classification() {
        assert_eq!(make(true, Review::None, Checks::Failing).health(), Health::Draft);
        assert_eq!(make(false, Review::None, Checks::Failing).health(), Health::Blocked);
        assert_eq!(make(false, Review::ChangesRequested, Checks::None).health(), Health::Blocked);
        assert_eq!(make(false, Review::Approved, Checks::Passing).health(), Health::Ready);
        assert_eq!(make(false, Review::Approved, Checks::Failing).health(), Health::Blocked);
        assert_eq!(make(false, Review::Required, Checks::None).health(), Health::Waiting);
        assert_eq!(make(false, Review::None, Checks::None).health(), Health::None);
    }

    #[test]
    fn health_sorts_most_urgent_first() {
        assert!(Health::Blocked < Health::Waiting);
        assert!(Health::Ready < Health::Draft);
    }

    #[test]
    fn with_checks_keeps_everything_else() {
        let a = PullRequest { reviewers: vec!["bob".into()], ..PullRequest::new(7, "T", "h", "main", "ann") };
        let b = a.with_checks(Checks::Failing, None);
        assert_eq!(b.checks, Checks::Failing);
        assert_eq!(b.number, 7);
        assert_eq!(b.reviewers, ["bob"]);
    }
}
