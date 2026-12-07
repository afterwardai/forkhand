//! Port of `PipelineStage.swift`.

use std::cmp::Reverse;
use std::collections::{BTreeMap, HashMap};

use serde::{Deserialize, Serialize};

use crate::pr_risk::RiskTier;
use crate::pull_request::{Checks, Mergeable, PullRequest, Review};

/// The board's columns, left to right. A pull request sits in the one that says who or what it waits for.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum PipelineStage {
    Implement,
    Validate,
    Review,
    Ready,
}

impl PipelineStage {
    pub const ALL: [PipelineStage; 4] =
        [PipelineStage::Implement, PipelineStage::Validate, PipelineStage::Review, PipelineStage::Ready];

    pub fn title(self) -> &'static str {
        match self {
            PipelineStage::Implement => "Implement",
            PipelineStage::Validate => "Validate",
            PipelineStage::Review => "Review",
            PipelineStage::Ready => "Ready to ship",
        }
    }

    pub fn waits_for(self) -> &'static str {
        match self {
            PipelineStage::Implement => "Author or agent",
            PipelineStage::Validate => "Checks",
            PipelineStage::Review => "You",
            PipelineStage::Ready => "Merge order",
        }
    }

    /// Draft: still being written. Red or running checks, or a conflict: validating. Approved, green and clean: ready.
    /// Otherwise it waits for a review.
    pub fn stage(pr: &PullRequest) -> PipelineStage {
        if pr.is_draft {
            PipelineStage::Implement
        } else if matches!(pr.checks, Checks::Failing | Checks::Pending) || pr.mergeable == Mergeable::Conflicting {
            PipelineStage::Validate
        } else if pr.review == Review::Approved && pr.checks == Checks::Passing {
            PipelineStage::Ready
        } else {
            PipelineStage::Review
        }
    }

    /// Open PRs grouped by stage, each column riskiest first (then most recently updated).
    pub fn board(prs: &[PullRequest], risk: &HashMap<i64, RiskTier>) -> BTreeMap<PipelineStage, Vec<PullRequest>> {
        let mut out: BTreeMap<PipelineStage, Vec<PullRequest>> = BTreeMap::new();
        for pr in prs {
            out.entry(Self::stage(pr)).or_default().push(pr.clone());
        }
        for column in out.values_mut() {
            column.sort_by_key(|p| Reverse((risk.get(&p.number).copied(), p.updated_at)));
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pr(n: i64, review: Review, checks: Checks, mergeable: Mergeable) -> PullRequest {
        PullRequest { review, checks, mergeable, ..PullRequest::new(n, "t", "h", "main", "a") }
    }

    #[test]
    fn stages() {
        use Mergeable::Unknown;
        let draft = PullRequest { is_draft: true, ..pr(1, Review::None, Checks::None, Unknown) };
        assert_eq!(PipelineStage::stage(&draft), PipelineStage::Implement);
        for (p, expected) in [
            (pr(2, Review::None, Checks::Failing, Unknown), PipelineStage::Validate),
            (pr(3, Review::None, Checks::Pending, Unknown), PipelineStage::Validate),
            (pr(4, Review::Approved, Checks::Passing, Mergeable::Conflicting), PipelineStage::Validate),
            (pr(5, Review::Approved, Checks::Passing, Mergeable::Mergeable), PipelineStage::Ready),
            (pr(6, Review::Required, Checks::Passing, Unknown), PipelineStage::Review),
        ] {
            assert_eq!(PipelineStage::stage(&p), expected, "#{}", p.number);
        }
    }

    #[test]
    fn board_sorts_riskiest_first() {
        let prs = [1, 2].map(|n| pr(n, Review::None, Checks::Passing, Mergeable::Unknown));
        let b = PipelineStage::board(&prs, &HashMap::from([(1, RiskTier::Low), (2, RiskTier::High)]));
        assert_eq!(b[&PipelineStage::Review].iter().map(|p| p.number).collect::<Vec<_>>(), [2, 1]);
    }
}
