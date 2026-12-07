//! Port of `LiveSync.swift`: keeping what the app shows of GitHub current without spending the hourly request allowance. The
//! trick is the conditional request: ask "has this changed since the version I hold?" with the ETag of that version. GitHub
//! answers 304 when it hasn't, and a 304 is not counted against the allowance, so something open on screen can be asked about
//! every few seconds and only costs when it really changed.

use std::collections::BTreeSet;

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::github_client::GitHubClient;
use crate::process::{CaptureOptions, Shell};
use crate::text::{grouped, json_int, Object};

/// One answer from `gh api -i`: the status line and headers that matter, and the body.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct GitHubReply {
    pub status: u16,
    pub etag: Option<String>,
    /// Requests left this hour.
    pub remaining: Option<i64>,
    /// When the allowance is full again.
    pub reset: Option<DateTime<Utc>>,
    /// Seconds GitHub asks you to wait between polls of this endpoint.
    pub poll_interval: Option<i64>,
    pub body: String,
}

impl GitHubReply {
    pub fn not_modified(&self) -> bool {
        self.status == 304
    }
    pub fn ok(&self) -> bool {
        (200..300).contains(&self.status)
    }

    /// Reads what `gh api -i` prints: a status line, headers, a blank line, then the body.
    pub fn parse(raw: &str) -> GitHubReply {
        let mut r = GitHubReply::default();
        let text = raw.replace("\r\n", "\n");
        let (head, body) = text.split_once("\n\n").unwrap_or((&text, ""));
        r.body = body.to_string();
        for (i, line) in head.split('\n').filter(|l| !l.is_empty()).enumerate() {
            if i == 0 {
                r.status = line.split_whitespace().nth(1).and_then(|s| s.parse().ok()).unwrap_or(0);
                continue;
            }
            let Some((key, value)) = line.split_once(':') else { continue };
            let value = value.trim();
            match key.to_lowercase().as_str() {
                "etag" => r.etag = Some(value.to_string()),
                "x-ratelimit-remaining" => r.remaining = value.parse().ok(),
                "x-ratelimit-reset" => r.reset = value.parse().ok().and_then(|s| DateTime::from_timestamp(s, 0)),
                "x-poll-interval" => r.poll_interval = value.parse().ok(),
                _ => {}
            }
        }
        r
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum SyncKind {
    PullRequest,
    Checks,
    List,
    Events,
}

/// How often each thing is asked about, and how that slows as the allowance runs down or the app goes to the background.
pub struct SyncPolicy;

impl SyncPolicy {
    /// When the allowance is this low, nothing more is asked until it resets: what is left is for what you do by hand.
    pub const RESERVE: i64 = 200;

    /// Seconds between two asks, or `None` to stop asking for now.
    /// - The pull request you are looking at: every 5 seconds, and its checks every 10. Nearly all of those answers are free 304s.
    /// - The list of pull requests: once a minute. It is a full query each time, so it is the one that costs.
    /// - Repository events: as often as GitHub allows (it says, usually every 60 seconds).
    pub fn interval(kind: SyncKind, app_active: bool, remaining: Option<i64>, events_poll: Option<i64>) -> Option<u64> {
        if remaining.is_some_and(|r| r < Self::RESERVE) {
            return None;
        }
        let mut base: u64 = match kind {
            SyncKind::PullRequest => 5,
            SyncKind::Checks => 10,
            SyncKind::List => 60,
            SyncKind::Events => events_poll.unwrap_or(60).max(60) as u64,
        };
        // Nobody is looking: a pull request every 30 seconds, the list every 6 minutes.
        if !app_active {
            base *= 6;
        }
        match remaining {
            Some(r) if r < 1000 => base *= 4,
            Some(r) if r < 2500 => base *= 2,
            _ => {}
        }
        Some(base)
    }

    /// How the pace reads to a person.
    pub fn note(remaining: Option<i64>, reset: Option<DateTime<Utc>>, now: DateTime<Utc>) -> String {
        let Some(remaining) = remaining else { return "Live. Not yet checked.".into() };
        let left = format!("{} GitHub requests left this hour", grouped(remaining));
        if remaining < Self::RESERVE {
            let when = match reset {
                Some(reset) => {
                    let minutes = ((reset - now).num_milliseconds() as f64 / 60_000.0).ceil() as i64;
                    format!(" in {} min.", minutes.max(1))
                }
                None => " when the hour resets.".into(),
            };
            return format!("Paused: only {left}. It starts again{when}");
        }
        if remaining < 1000 {
            format!("Live, four times slower: {left}.")
        } else if remaining < 2500 {
            format!("Live, at half pace: {left}.")
        } else {
            format!("Live. {left}.")
        }
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Change {
    /// Opened, pushed to, reviewed, commented on, merged or closed.
    pub pull_requests: BTreeSet<i64>,
    /// Pushed to.
    pub branches: BTreeSet<String>,
    /// The id of the newest event, to tell new ones from ones already seen.
    pub newest: Option<String>,
}

impl Change {
    pub fn is_empty(&self) -> bool {
        self.pull_requests.is_empty() && self.branches.is_empty()
    }
}

/// What the repository's event feed says changed, so only that is fetched again.
pub struct RepoEvents;

impl RepoEvents {
    /// Reads the feed, newest first, up to (not including) the event with id `since`.
    pub fn changes(json: &str, since: Option<&str>) -> Change {
        let mut out = Change::default();
        let Ok(list) = serde_json::from_str::<Vec<Object>>(json) else { return out };
        let id = |e: &Object| e.get("id").and_then(Value::as_str).map(String::from);
        out.newest = list.first().and_then(id);
        let empty = Object::new();
        for e in &list {
            if since.is_some() && id(e).as_deref() == since {
                break;
            }
            let payload = e.get("payload").and_then(Value::as_object).unwrap_or(&empty);
            match e.get("type").and_then(Value::as_str) {
                Some("PushEvent") => {
                    let branch = payload.get("ref").and_then(Value::as_str).and_then(|r| r.strip_prefix("refs/heads/"));
                    out.branches.extend(branch.map(String::from));
                }
                Some(
                    "PullRequestEvent" | "PullRequestReviewEvent" | "PullRequestReviewCommentEvent"
                    | "PullRequestReviewThreadEvent",
                ) => {
                    let nested = || payload.get("pull_request").and_then(Value::as_object).and_then(|p| json_int(p, "number"));
                    out.pull_requests.extend(json_int(payload, "number").or_else(nested));
                }
                Some("IssueCommentEvent") => {
                    // A comment on a pull request arrives as a comment on an issue that has a pull_request key.
                    if let Some(issue) = payload.get("issue").and_then(Value::as_object) {
                        if issue.contains_key("pull_request") {
                            out.pull_requests.extend(json_int(issue, "number"));
                        }
                    }
                }
                _ => {}
            }
        }
        out
    }
}

impl GitHubClient {
    /// Asks for `path` only if it changed since the version with this ETag. Never fails: a failure is a reply with status 0.
    pub async fn conditional(&self, path: &str, etag: Option<&str>) -> GitHubReply {
        let mut args = vec!["api".to_string(), "-i".into(), path.into()];
        if let Some(etag) = etag {
            args.extend(["-H".into(), format!("If-None-Match: {etag}")]);
        }
        GitHubReply::parse(&Shell::capture("gh", &args, &self.repo_url, CaptureOptions::timeout(20)).await.stdout)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_github_reply_is_read_from_what_gh_prints() {
        let raw = "HTTP/2.0 200 OK\r\nEtag: W/\"abc\"\r\nX-Ratelimit-Remaining: 4980\r\nX-Ratelimit-Reset: 1795243065\r\nX-Poll-Interval: 60\r\n\r\n{\"a\":1}\n\n{\"b\":2}";
        let r = GitHubReply::parse(raw);
        assert!(r.status == 200 && r.ok());
        assert_eq!(r.etag.as_deref(), Some("W/\"abc\""));
        assert_eq!((r.remaining, r.poll_interval), (Some(4980), Some(60)));
        assert_eq!(r.reset, DateTime::from_timestamp(1_795_243_065, 0));
        assert_eq!(r.body, "{\"a\":1}\n\n{\"b\":2}"); // a blank line inside the body is still body
        let unchanged = GitHubReply::parse("HTTP/2.0 304 Not Modified\nX-Ratelimit-Remaining: 4980\n\ngh: HTTP 304");
        assert!(unchanged.not_modified() && !unchanged.ok());
        assert_eq!(GitHubReply::parse("").status, 0); // gh couldn't be run
    }

    #[test]
    fn live_sync_slows_as_the_allowance_runs_down() {
        use SyncKind::*;
        let at = |kind, active, remaining| SyncPolicy::interval(kind, active, remaining, None);
        assert_eq!(at(PullRequest, true, Some(4800)), Some(5));
        assert_eq!(at(Checks, true, None), Some(10));
        assert_eq!(at(List, true, Some(4800)), Some(60));
        assert_eq!(at(PullRequest, false, Some(4800)), Some(30)); // nobody is looking
        assert_eq!(at(PullRequest, true, Some(2000)), Some(10));
        assert_eq!(at(List, true, Some(800)), Some(240));
        assert_eq!(at(PullRequest, true, Some(150)), None); // the rest is for what you do by hand
        assert_eq!(SyncPolicy::interval(Events, true, Some(4800), Some(120)), Some(120));
        assert_eq!(SyncPolicy::interval(Events, true, Some(4800), Some(5)), Some(60)); // never faster than a minute
        let time = |s| DateTime::from_timestamp(s, 0).unwrap();
        assert!(SyncPolicy::note(Some(150), Some(time(600)), time(0)).contains("in 10 min"));
        assert!(SyncPolicy::note(Some(4800), None, Utc::now()).starts_with("Live."));
    }

    #[test]
    fn repository_events_say_what_to_fetch_again() {
        let json = r#"[{"id":"9","type":"PullRequestReviewEvent","payload":{"pull_request":{"number":12}}},
            {"id":"8","type":"IssueCommentEvent","payload":{"issue":{"number":7,"pull_request":{}}}},
            {"id":"7","type":"IssueCommentEvent","payload":{"issue":{"number":3}}},
            {"id":"6","type":"PushEvent","payload":{"ref":"refs/heads/feat/a"}},
            {"id":"5","type":"PullRequestEvent","payload":{"number":40}},
            {"id":"4","type":"WatchEvent","payload":{}}]"#;
        let all = RepoEvents::changes(json, None);
        assert_eq!(all.pull_requests, BTreeSet::from([12, 7, 40]));
        assert_eq!(all.branches, BTreeSet::from(["feat/a".to_string()]));
        assert_eq!(all.newest.as_deref(), Some("9"));
        let new = RepoEvents::changes(json, Some("6"));
        assert_eq!(new.pull_requests, BTreeSet::from([12, 7])); // only what came after the last one seen
        assert!(new.branches.is_empty());
        assert!(RepoEvents::changes(json, Some("9")).is_empty());
        assert!(RepoEvents::changes("not json", None).is_empty());
    }
}
