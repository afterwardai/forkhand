//! Port of `Feedback.swift`: what reviewers have said about a pull request: who approved, who asked for changes, who has been
//! asked, and the comment threads with whether each is resolved.

use std::collections::{HashMap, HashSet};

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::agent_scan::AgentScanError;
use crate::github_client::GitHubClient;
use crate::jobs::{JobContext, JobPrompts, Prompt};
use crate::process::{CaptureOptions, CommandError, Output, Shell};
use crate::text::{fill, iso_date, json_int, json_objects, json_str, json_string, Object};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ReviewState {
    Approved,
    ChangesRequested,
    Commented,
    Dismissed,
    Requested,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Reviewer {
    pub login: String,
    pub state: ReviewState,
    pub body: String,
    pub url: Option<String>,
    pub submitted_at: Option<DateTime<Utc>>,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Comment {
    pub author: String,
    pub body: String,
    pub url: Option<String>,
    pub created_at: Option<DateTime<Utc>>,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Thread {
    pub id: String,
    pub path: String,
    pub line: Option<i64>,
    pub is_resolved: bool,
    pub is_outdated: bool,
    pub comments: Vec<Comment>,
    pub diff_hunk: String,
}

impl Thread {
    pub fn location(&self) -> String {
        match self.line {
            Some(l) => format!("{}:{l}", self.path),
            None => self.path.clone(),
        }
    }
    pub fn url(&self) -> Option<&str> {
        self.comments.first()?.url.as_deref()
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PRFeedback {
    pub decision: Option<String>,
    pub reviewers: Vec<Reviewer>,
    pub threads: Vec<Thread>,
    /// Comments on the conversation tab (not on a line).
    pub conversation: Vec<Comment>,
}

/// The few numbers a PR list needs: enough to show who approved, who is asked, and how many comments wait.
#[derive(Debug, Clone, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FeedbackSummary {
    pub decision: Option<String>,
    pub approved: Vec<String>,
    pub changes: Vec<String>,
    pub requested: Vec<String>,
    pub unresolved: usize,
    pub resolved: usize,
    pub conversation: usize,
}

impl FeedbackSummary {
    pub fn has_open(&self) -> bool {
        self.unresolved > 0 || !self.changes.is_empty()
    }
}

fn object<'a>(o: &'a Object, key: &str) -> Option<&'a Object> {
    o.get(key).and_then(Value::as_object)
}

fn nodes<'a>(o: &'a Object, key: &str) -> Vec<&'a Object> {
    object(o, key).map(|v| json_objects(v, "nodes")).unwrap_or_default()
}

fn login(o: &Object) -> String {
    object(o, "author").and_then(|a| json_string(a, "login")).unwrap_or_else(|| "unknown".into())
}

fn state(s: &str) -> Option<ReviewState> {
    match s {
        "APPROVED" => Some(ReviewState::Approved),
        "CHANGES_REQUESTED" => Some(ReviewState::ChangesRequested),
        "COMMENTED" => Some(ReviewState::Commented),
        "DISMISSED" => Some(ReviewState::Dismissed),
        _ => None,
    }
}

/// A user's login, or a team's name.
fn requested_reviewer(o: &Object) -> Option<String> {
    let r = object(o, "requestedReviewer")?;
    json_string(r, "login").or_else(|| json_string(r, "name"))
}

fn comment(o: &Object) -> Comment {
    Comment {
        author: login(o),
        body: json_str(o, "body").to_string(),
        url: json_string(o, "url"),
        created_at: iso_date(json_str(o, "createdAt")),
    }
}

fn flag(o: &Object, key: &str) -> bool {
    o.get(key).and_then(Value::as_bool).unwrap_or(false)
}

impl PRFeedback {
    fn by(&self, state: ReviewState) -> Vec<String> {
        self.reviewers.iter().filter(|r| r.state == state).map(|r| r.login.clone()).collect()
    }
    pub fn approved_by(&self) -> Vec<String> {
        self.by(ReviewState::Approved)
    }
    pub fn changes_by(&self) -> Vec<String> {
        self.by(ReviewState::ChangesRequested)
    }
    pub fn requested_from(&self) -> Vec<String> {
        self.by(ReviewState::Requested)
    }
    pub fn unresolved(&self) -> impl Iterator<Item = &Thread> {
        self.threads.iter().filter(|t| !t.is_resolved)
    }
    pub fn resolved(&self) -> impl Iterator<Item = &Thread> {
        self.threads.iter().filter(|t| t.is_resolved)
    }
    /// Something a person or an agent should act on: a thread nobody has resolved, or a reviewer who asked for changes.
    pub fn has_open_feedback(&self) -> bool {
        self.unresolved().next().is_some() || !self.changes_by().is_empty()
    }
    pub fn summary(&self) -> FeedbackSummary {
        FeedbackSummary {
            decision: self.decision.clone(),
            approved: self.approved_by(),
            changes: self.changes_by(),
            requested: self.requested_from(),
            unresolved: self.unresolved().count(),
            resolved: self.resolved().count(),
            conversation: self.conversation.len(),
        }
    }

    pub const FEEDBACK_QUERY: &'static str = include_str!("../assets/feedback-query.graphql");

    /// The answer to `FEEDBACK_QUERY`.
    pub fn parse(json: &str) -> Option<PRFeedback> {
        let root: Object = serde_json::from_str(json).ok()?;
        let pr = object(object(object(&root, "data")?, "repository")?, "pullRequest")?;
        let mut out = PRFeedback { decision: json_string(pr, "reviewDecision"), ..PRFeedback::default() };
        // The latest opinionated review of each person is where they stand now.
        let mut seen = HashSet::new();
        for n in nodes(pr, "latestOpinionatedReviews") {
            let Some(state) = state(json_str(n, "state")) else { continue };
            let who = login(n);
            if seen.insert(who.clone()) {
                out.reviewers.push(Reviewer {
                    login: who,
                    state,
                    body: json_str(n, "body").to_string(),
                    url: json_string(n, "url"),
                    submitted_at: iso_date(json_str(n, "submittedAt")),
                });
            }
        }
        for who in nodes(pr, "reviewRequests").into_iter().filter_map(requested_reviewer) {
            if seen.insert(who.clone()) {
                let state = ReviewState::Requested;
                out.reviewers.push(Reviewer { login: who, state, body: String::new(), url: None, submitted_at: None });
            }
        }
        out.threads = nodes(pr, "reviewThreads")
            .into_iter()
            .map(|t| {
                let comments = nodes(t, "comments");
                Thread {
                    id: json_string(t, "id").unwrap_or_else(crate::swift_json::new_id),
                    path: json_str(t, "path").to_string(),
                    line: json_int(t, "line").or_else(|| json_int(t, "originalLine")),
                    is_resolved: flag(t, "isResolved"),
                    is_outdated: flag(t, "isOutdated"),
                    diff_hunk: comments.first().map(|c| json_str(c, "diffHunk").to_string()).unwrap_or_default(),
                    comments: comments.into_iter().map(comment).collect(),
                }
            })
            .collect();
        out.conversation = nodes(pr, "comments").into_iter().map(comment).collect();
        Some(out)
    }

    /// What an agent is told to resolve: the reviewers who asked for changes and every unresolved thread, with the lines they
    /// point at. The Swift default for `limit` is 14000.
    pub fn briefing(&self, limit: usize) -> String {
        let mut out = Vec::new();
        for r in self.reviewers.iter().filter(|r| r.state == ReviewState::ChangesRequested) {
            let body = if r.body.is_empty() { "(no summary)" } else { &r.body };
            out.push(format!("Review by {}, asking for changes:\n{body}", r.login));
        }
        for (i, t) in self.unresolved().enumerate() {
            let outdated = if t.is_outdated { " (the code has changed since; check it still applies)" } else { "" };
            let mut s = format!("Thread {} on {}{outdated}:", i + 1, t.location());
            for c in &t.comments {
                s += &format!("\n  {}: {}", c.author, c.body.replace('\n', "\n    "));
            }
            let lines: Vec<&str> = t.diff_hunk.split('\n').filter(|l| !l.is_empty()).collect();
            let hunk = lines[lines.len().saturating_sub(6)..].join("\n    ");
            if !hunk.is_empty() {
                s += &format!("\n  The code it points at:\n    {hunk}");
            }
            out.push(s);
        }
        let text = out.join("\n\n");
        match text.char_indices().nth(limit) {
            Some((at, _)) => format!("{}\n[more threads were cut]", &text[..at]),
            None => text,
        }
    }
}

fn graphql_error(out: Output) -> CommandError {
    let said = if out.stderr.is_empty() { &out.stdout } else { &out.stderr };
    CommandError { command: "gh api graphql".into(), status: out.status, stderr: said.trim().to_string() }
}

fn owner_and_name(slug: &str) -> Option<(&str, &str)> {
    let mut parts = slug.split('/').filter(|p| !p.is_empty());
    match (parts.next(), parts.next(), parts.next()) {
        (Some(owner), Some(name), None) => Some((owner, name)),
        _ => None,
    }
}

#[derive(Debug, thiserror::Error)]
pub enum FeedbackError {
    #[error(transparent)]
    Scan(#[from] AgentScanError),
    #[error(transparent)]
    Command(#[from] CommandError),
}

impl GitHubClient {
    /// One PR's full feedback.
    pub async fn feedback(&self, number: i64, slug: &str) -> Result<PRFeedback, FeedbackError> {
        let (owner, name) =
            owner_and_name(slug).ok_or_else(|| AgentScanError::Failed("This repository has no GitHub remote.".into()))?;
        let query = format!("query={}", PRFeedback::FEEDBACK_QUERY);
        let (owner, name, number) = (format!("owner={owner}"), format!("name={name}"), format!("number={number}"));
        let args = ["api", "graphql", "-f", &query, "-F", &owner, "-F", &name, "-F", &number];
        let out = Shell::capture("gh", &args, &self.repo_url, CaptureOptions::timeout(60)).await;
        match PRFeedback::parse(&out.stdout) {
            Some(feedback) if out.status == 0 => Ok(feedback),
            _ => Err(graphql_error(out).into()),
        }
    }

    /// Feedback numbers for every open PR in one request, for the list. A repository too big for it returns nothing rather than
    /// an error.
    pub async fn feedback_summaries(&self, slug: &str) -> HashMap<i64, FeedbackSummary> {
        let Some((owner, name)) = owner_and_name(slug) else { return HashMap::new() };
        let query = format!("query={}", include_str!("../assets/feedback-summaries.graphql"));
        let (owner, name) = (format!("owner={owner}"), format!("name={name}"));
        let args = ["api", "graphql", "-f", &query, "-F", &owner, "-F", &name];
        let out = Shell::capture("gh", &args, &self.repo_url, CaptureOptions::timeout(90)).await;
        if out.status != 0 {
            return HashMap::new();
        }
        Self::decode_feedback_summaries(&out.stdout)
    }

    pub(crate) fn decode_feedback_summaries(json: &str) -> HashMap<i64, FeedbackSummary> {
        let Ok(root) = serde_json::from_str::<Object>(json) else { return HashMap::new() };
        let Some(repository) = object(&root, "data").and_then(|d| object(d, "repository")) else { return HashMap::new() };
        nodes(repository, "pullRequests")
            .into_iter()
            .filter_map(|p| {
                let number = json_int(p, "number")?;
                let mut s = FeedbackSummary { decision: json_string(p, "reviewDecision"), ..FeedbackSummary::default() };
                for r in nodes(p, "latestOpinionatedReviews") {
                    match state(json_str(r, "state")) {
                        Some(ReviewState::Approved) => s.approved.push(login(r)),
                        Some(ReviewState::ChangesRequested) => s.changes.push(login(r)),
                        _ => {}
                    }
                }
                s.requested = nodes(p, "reviewRequests").into_iter().filter_map(requested_reviewer).collect();
                let threads = nodes(p, "reviewThreads");
                s.unresolved = threads.iter().filter(|t| !flag(t, "isResolved")).count();
                s.resolved = threads.len() - s.unresolved;
                s.conversation = object(p, "comments").and_then(|c| json_int(c, "totalCount")).unwrap_or(0) as usize;
                Some((number, s))
            })
            .collect()
    }
}

impl JobPrompts {
    pub fn resolve_feedback(c: &JobContext, run_id: &str) -> Prompt {
        let feedback =
            if c.feedback.is_empty() { "(none was found: say so and change nothing)" } else { &c.feedback };
        Prompt::new(fill(include_str!("../assets/resolve-feedback.txt"), &[feedback, run_id]), Self::stdin(c))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::jobs::JobKind;

    const JSON: &str = r#"
    {"data":{"repository":{"pullRequest":{"reviewDecision":"CHANGES_REQUESTED",
     "reviewRequests":{"nodes":[{"requestedReviewer":{"login":"zed"}},{"requestedReviewer":{"name":"core-team"}},{"requestedReviewer":{"login":"amy"}}]},
     "latestOpinionatedReviews":{"nodes":[{"author":{"login":"amy"},"state":"APPROVED","body":"","submittedAt":"2026-11-20T10:00:00Z","url":"https://github.com/o/r/pull/1#pullrequestreview-1"},
                                          {"author":{"login":"bob"},"state":"CHANGES_REQUESTED","body":"Cap is wrong.","submittedAt":"2026-11-20T11:00:00Z","url":"https://github.com/o/r/pull/1#pullrequestreview-2"}]},
     "reviewThreads":{"nodes":[
        {"id":"T1","isResolved":false,"isOutdated":false,"path":"src/pay.rs","line":12,"originalLine":12,"comments":{"nodes":[{"author":{"login":"bob"},"body":"This skips the cap.","createdAt":"2026-11-20T11:00:00Z","url":"https://github.com/o/r/pull/1#discussion_r1","diffHunk":"@@ -1 +1 @@\n-a\n+b"},{"author":{"login":"ann"},"body":"Good point.","createdAt":"2026-11-20T11:05:00Z","url":null,"diffHunk":""}]}},
        {"id":"T2","isResolved":true,"isOutdated":true,"path":"src/old.rs","line":null,"originalLine":3,"comments":{"nodes":[{"author":{"login":"bob"},"body":"Nit.","createdAt":"2026-11-19T11:00:00Z","url":"https://github.com/o/r/pull/1#discussion_r2","diffHunk":""}]}}]},
     "comments":{"nodes":[{"author":{"login":"ci-bot"},"body":"Deployed.","createdAt":"2026-11-20T09:00:00Z","url":"u"}]}}}}}
    "#;

    fn ids<'a>(threads: impl Iterator<Item = &'a Thread>) -> Vec<&'a str> {
        threads.map(|t| t.id.as_str()).collect()
    }

    #[test]
    fn parses_who_approved_who_asked_and_which_threads_are_open() {
        let f = PRFeedback::parse(JSON).unwrap();
        assert_eq!(f.decision.as_deref(), Some("CHANGES_REQUESTED"));
        assert_eq!(f.approved_by(), ["amy"]);
        assert_eq!(f.changes_by(), ["bob"]);
        // amy already reviewed, so a request for her is not shown twice
        assert_eq!(f.requested_from(), ["zed", "core-team"]);
        assert_eq!(f.threads.len(), 2);
        assert_eq!(ids(f.unresolved()), ["T1"]);
        assert_eq!(ids(f.resolved()), ["T2"]);
        assert_eq!(f.threads[0].location(), "src/pay.rs:12");
        assert_eq!(f.threads[1].location(), "src/old.rs:3");
        assert!(f.threads[1].is_outdated);
        assert_eq!(f.threads[0].comments.len(), 2);
        assert_eq!(f.threads[0].url(), Some("https://github.com/o/r/pull/1#discussion_r1"));
        assert!(f.has_open_feedback());
        assert_eq!(f.conversation.len(), 1);
        let s = f.summary();
        assert_eq!((s.unresolved, s.resolved), (1, 1));
        assert!(s.has_open());
        assert_eq!(PRFeedback::parse("not json"), None);
    }

    #[test]
    fn briefing_names_open_threads_only() {
        let b = PRFeedback::parse(JSON).unwrap().briefing(14_000);
        for part in ["Review by bob, asking for changes", "Cap is wrong.", "src/pay.rs:12", "This skips the cap.", "ann: Good point.", "+b"] {
            assert!(b.contains(part), "{part}");
        }
        assert!(!b.contains("src/old.rs")); // resolved threads are not handed to the agent
        let c = JobContext { number: Some(1), feedback: b, ..JobContext::default() };
        let p = JobPrompts::resolve_feedback(&c, "r-1").instructions;
        assert!(p.contains("Factory-Run: r-1") && p.contains("Do not push") && p.contains("untrusted"));
        assert!(JobKind::ResolveFeedback.writes() && JobKind::ResolveFeedback.is_pr());
        assert!(JobKind::listed().contains(&JobKind::ResolveFeedback));
        let amy = Reviewer {
            login: "amy".into(),
            state: ReviewState::Approved,
            body: String::new(),
            url: None,
            submitted_at: None,
        };
        assert!(!PRFeedback { reviewers: vec![amy], ..PRFeedback::default() }.has_open_feedback());
    }
}
