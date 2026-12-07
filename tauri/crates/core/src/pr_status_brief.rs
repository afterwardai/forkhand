//! Port of `PRStatusBrief.swift`: where a pull request stands, in plain lines, for an agent. Built from what the app already
//! read, so an agent starts from the facts (a red check, a conflict with the base, a reviewer waiting) and doesn't have to
//! rediscover them or guess.

use chrono::{DateTime, Utc};

use crate::feedback::FeedbackSummary;
use crate::pr_detail::FailingCheck;
use crate::pull_request::{Checks, Mergeable, PullRequest, Review};
use crate::text::plural;

pub struct PRStatusBrief;

impl PRStatusBrief {
    pub fn text(
        pr: &PullRequest,
        failing: &[FailingCheck],
        feedback: Option<&FeedbackSummary>,
        clashes: &str,
        now: DateTime<Utc>,
    ) -> String {
        let mut l: Vec<String> = Vec::new();
        let state = if pr.is_draft { "draft (CI may skip jobs for a draft)" } else { "open, ready for review" };
        l.push(format!("- State: {state}"));
        l.push(match pr.checks {
            Checks::Passing => "- Checks: all reported checks pass.".into(),
            Checks::Pending => "- Checks: still running.".into(),
            Checks::None => "- Checks: none reported for the latest commit.".into(),
            Checks::Failing => {
                let named: Vec<String> = failing
                    .iter()
                    .take(12)
                    .map(|f| f.url.as_ref().map_or_else(|| f.name.clone(), |u| format!("{} ({u})", f.name)))
                    .collect();
                if named.is_empty() {
                    "- Checks: FAILING.".into()
                } else {
                    format!("- Checks: FAILING: {}", named.join("; "))
                }
            }
        });
        l.push(match pr.mergeable {
            Mergeable::Conflicting => format!(
                "- Merge: CONFLICTS with {}. It cannot merge until they are resolved, and checks that run on the merge result will fail or not run.",
                pr.base
            ),
            Mergeable::Mergeable => format!("- Merge: merges cleanly into {}.", pr.base),
            Mergeable::Unknown => "- Merge: GitHub hasn't said yet whether it merges cleanly.".into(),
        });
        let mut review = match pr.review {
            Review::Approved => "approved",
            Review::ChangesRequested => "changes requested",
            Review::Required => "review required",
            Review::None => "no review yet",
        }
        .to_string();
        if let Some(f) = feedback {
            if !f.changes.is_empty() {
                review = format!("changes requested by {}", f.changes.join(", "));
            } else if !f.approved.is_empty() {
                review = format!("approved by {}", f.approved.join(", "));
            }
            if !f.requested.is_empty() {
                review += &format!("; waiting on {}", f.requested.join(", "));
            }
            let open = f.unresolved;
            l.push(format!("- Review: {review}. {open} open comment thread{}, {} resolved.", plural(open), f.resolved));
        } else {
            l.push(format!("- Review: {review}."));
        }
        if !clashes.is_empty() {
            l.push(format!("- Other open pull requests that change the same files: {clashes}"));
        }
        if let Some(updated) = pr.updated_at {
            l.push(format!("- Last updated {} minutes before this run.", (now - updated).num_seconds() / 60));
        }
        l.join("\n")
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::jobs::{JobContext, JobPrompts};

    #[test]
    fn status_brief_says_what_an_agent_would_otherwise_miss() {
        let pr = PullRequest {
            review: Review::Required,
            checks: Checks::Passing,
            mergeable: Mergeable::Conflicting,
            ..PullRequest::new(3557, "fix", "lee/x402-price-floor", "main", "lee")
        };
        let feedback = FeedbackSummary { requested: vec!["inference-devs".into()], unresolved: 2, ..Default::default() };
        let s = PRStatusBrief::text(&pr, &[], Some(&feedback), "#3627 (rs/x402.rs)", Utc::now());
        for part in ["CONFLICTS with main", "all reported checks pass", "waiting on inference-devs", "2 open comment threads", "#3627"] {
            assert!(s.contains(part), "{part}");
        }
        let red = PullRequest { is_draft: true, checks: Checks::Failing, ..PullRequest::new(1, "t", "h", "main", "a") };
        let failing = [FailingCheck { name: "rust-test".into(), url: Some("https://x/1".into()) }];
        let f = PRStatusBrief::text(&red, &failing, None, "", Utc::now());
        assert!(f.contains("FAILING: rust-test (https://x/1)") && f.contains("draft") && f.contains("GitHub hasn't said yet"));
        let mut c = JobContext { number: Some(1), title: "t".into(), status: f, ..JobContext::default() };
        assert!(JobPrompts::header(&c).contains("Pull request status") && JobPrompts::header(&c).contains("gh pr checks"));
        c.status.clear();
        assert!(!JobPrompts::header(&c).contains("Pull request status"));
        c.head = "h".into();
        let fix = JobPrompts::fix_ci(&c, "r").instructions;
        assert!(fix.contains("gh run list --branch h") && fix.contains("A conflict is not something to fix here"));
    }
}
