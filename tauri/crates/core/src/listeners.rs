//! Port of `Listeners.swift`.
//!
//! The Swift app keeps its list in `<Caches>/forkhand/listeners/<encoded repo>.json`, with ISO 8601 dates.

use std::collections::{BTreeMap, HashSet};

use chrono::{DateTime, Utc};
use regex::Regex;
use serde::{Deserialize, Serialize};

use crate::jobs::JobKind;
use crate::pull_request::{Checks, Mergeable, PullRequest, Review};
use crate::swift_json;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Trigger {
    CiFails,
    ReviewRequested,
    Conflicts,
    FilesChange,
}

impl Trigger {
    pub const ALL: [Trigger; 4] = [Trigger::CiFails, Trigger::ReviewRequested, Trigger::Conflicts, Trigger::FilesChange];

    pub fn title(self) -> &'static str {
        match self {
            Trigger::CiFails => "CI fails on a pull request of mine",
            Trigger::ReviewRequested => "A review is requested of me",
            Trigger::Conflicts => "A pull request of mine gets merge conflicts",
            Trigger::FilesChange => "Files change in this checkout",
        }
    }

    /// What starts when it happens.
    pub fn job(self) -> JobKind {
        match self {
            Trigger::CiFails => JobKind::FixCI,
            Trigger::ReviewRequested => JobKind::ReviewPR,
            Trigger::Conflicts => JobKind::ResolveConflicts,
            Trigger::FilesChange => JobKind::Wiki,
        }
    }

    pub fn action_title(self) -> &'static str {
        match self {
            Trigger::CiFails => "Fix CI",
            Trigger::ReviewRequested => "Review it",
            Trigger::Conflicts => "Resolve the conflicts",
            Trigger::FilesChange => "Rebuild the wiki",
        }
    }

    fn prefix(self) -> &'static str {
        match self {
            Trigger::CiFails => "ci:",
            Trigger::Conflicts => "conflict:",
            Trigger::ReviewRequested => "review:",
            Trigger::FilesChange => "files:",
        }
    }
}

/// A standing instruction: when something happens to a pull request, start an agent job on it, until a date or a spending
/// limit. Pure rules; the app supplies the pull requests and starts the jobs.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Listener {
    pub id: String,
    pub trigger: Trigger,
    pub enabled: bool,
    #[serde(default, with = "swift_json::iso8601_opt", skip_serializing_if = "Option::is_none")]
    pub expires_at: Option<DateTime<Utc>>,
    /// Stops starting jobs once what they have cost reaches this.
    #[serde(rename = "capUSD", default, skip_serializing_if = "Option::is_none")]
    pub cap_usd: Option<f64>,
    #[serde(with = "swift_json::iso8601")]
    pub created_at: DateTime<Utc>,
    /// The occurrences already acted on ("ci:3640"), so one failure starts one job. Forgotten when the condition clears.
    pub handled: Vec<String>,
    #[serde(rename = "runIDs")]
    pub run_ids: Vec<String>,
    pub fired_count: i64,
    /// For `FilesChange`: which files to watch, such as `docs/**`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pattern: Option<String>,
    /// For `FilesChange`: the commit the checkout was at when last looked at.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_seen: Option<String>,
}

impl Listener {
    pub fn new(trigger: Trigger) -> Self {
        Self {
            id: swift_json::new_id(),
            trigger,
            enabled: true,
            expires_at: None,
            cap_usd: None,
            created_at: Utc::now(),
            handled: Vec::new(),
            run_ids: Vec::new(),
            fired_count: 0,
            pattern: None,
            last_seen: None,
        }
    }

    pub fn title(&self) -> String {
        if self.trigger == Trigger::FilesChange {
            let pattern = self.pattern.as_deref().unwrap_or("docs/**");
            format!("Files matching “{pattern}” change → {}", self.trigger.action_title())
        } else {
            format!("{} → {}", self.trigger.title(), self.trigger.action_title())
        }
    }

    pub fn is_expired(&self, now: DateTime<Utc>) -> bool {
        self.expires_at.is_some_and(|at| at <= now)
    }

    pub fn is_over_cap(&self, spent: f64) -> bool {
        self.cap_usd.is_some_and(|cap| spent >= cap)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Fire {
    #[serde(rename = "listenerID")]
    pub listener_id: String,
    pub key: String,
    pub pr_number: i64,
    pub job: JobKind,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Outcome {
    pub fires: Vec<Fire>,
    /// Handled occurrences whose condition is gone, to forget so the next one counts. Keyed by listener id.
    pub forget: BTreeMap<String, Vec<String>>,
}

pub struct ListenerEngine;

impl ListenerEngine {
    /// Which pull requests a trigger is about, each with its key.
    fn matches<'a>(trigger: Trigger, prs: &'a [PullRequest], me: Option<&str>) -> Vec<(String, &'a PullRequest)> {
        let is_me = |login: &str| me.is_some_and(|me| me.to_lowercase() == login.to_lowercase());
        prs.iter()
            .filter(|p| match trigger {
                Trigger::CiFails => is_me(&p.author) && p.checks == Checks::Failing,
                Trigger::Conflicts => is_me(&p.author) && !p.is_draft && p.mergeable == Mergeable::Conflicting,
                Trigger::ReviewRequested => !p.is_draft && p.review != Review::Approved && p.reviewers.iter().any(|r| is_me(r)),
                // About files, not pull requests: see `changed_files`.
                Trigger::FilesChange => false,
            })
            .map(|p| (format!("{}{}", trigger.prefix(), p.number), p))
            .collect()
    }

    /// What to do now. At most one job per listener each time, so a burst of failures is worked through in turn, and none
    /// for a listener that is off, past its date, over its limit, or whose job is already running on that pull request.
    pub fn evaluate(
        listeners: &[Listener],
        prs: &[PullRequest],
        me: Option<&str>,
        spent: impl Fn(&Listener) -> f64,
        busy: impl Fn(JobKind, i64) -> bool,
        now: DateTime<Utc>,
    ) -> Outcome {
        let mut out = Outcome::default();
        for l in listeners {
            let mut hits = Self::matches(l.trigger, prs, me);
            let live: HashSet<&str> = hits.iter().map(|(key, _)| key.as_str()).collect();
            let stale: Vec<String> =
                l.handled.iter().filter(|k| !live.contains(k.as_str()) && k.starts_with(l.trigger.prefix())).cloned().collect();
            if !stale.is_empty() {
                out.forget.insert(l.id.clone(), stale);
            }
            if !l.enabled || l.is_expired(now) || l.is_over_cap(spent(l)) {
                continue;
            }
            hits.sort_by_key(|(_, p)| p.number);
            if let Some((key, pr)) = hits.into_iter().find(|(key, p)| !l.handled.contains(key) && !busy(l.trigger.job(), p.number)) {
                out.fires.push(Fire { listener_id: l.id.clone(), key, pr_number: pr.number, job: l.trigger.job() });
            }
        }
        out
    }

    /// The files, from a list of changed paths, that a pattern covers. `**` matches any folders, `*` anything inside one
    /// name, `?` one character.
    pub fn changed_files(pattern: &str, paths: &[String]) -> Vec<String> {
        paths.iter().filter(|p| Self::glob(pattern, p)).cloned().collect()
    }

    pub fn glob(pattern: &str, path: &str) -> bool {
        let mut expression = String::from("^");
        let mut chars = pattern.trim().chars().peekable();
        while let Some(c) = chars.next() {
            match c {
                '*' if chars.next_if_eq(&'*').is_some() => {
                    expression.push_str(if chars.next_if_eq(&'/').is_some() { "(?:.*/)?" } else { ".*" });
                }
                '*' => expression.push_str("[^/]*"),
                '?' => expression.push_str("[^/]"),
                c => expression.push_str(&regex::escape(c.encode_utf8(&mut [0; 4]))),
            }
        }
        expression.push('$');
        Regex::new(&expression).is_ok_and(|re| re.is_match(path))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::Duration;

    fn pr(n: i64) -> PullRequest {
        PullRequest { checks: Checks::Passing, mergeable: Mergeable::Mergeable, ..PullRequest::new(n, format!("t{n}"), format!("h{n}"), "main", "sam") }
    }

    fn failing(n: i64) -> PullRequest {
        PullRequest { checks: Checks::Failing, ..pr(n) }
    }

    fn run_with(l: &[Listener], prs: &[PullRequest], busy: impl Fn(JobKind, i64) -> bool, spent: f64) -> Outcome {
        ListenerEngine::evaluate(l, prs, Some("Sam"), |_| spent, busy, Utc::now())
    }

    fn run(l: &[Listener], prs: &[PullRequest]) -> Outcome {
        run_with(l, prs, |_, _| false, 0.0)
    }

    fn numbers(o: &Outcome) -> Vec<i64> {
        o.fires.iter().map(|f| f.pr_number).collect()
    }

    #[test]
    fn a_failing_pull_request_of_mine_starts_the_fixer() {
        let o = run(&[Listener::new(Trigger::CiFails)], &[failing(1), PullRequest { author: "sam".into(), ..failing(2) }, pr(3)]);
        let expected = Fire { listener_id: o.fires[0].listener_id.clone(), key: "ci:1".into(), pr_number: 1, job: JobKind::FixCI };
        assert_eq!(o.fires, [expected]);
    }

    #[test]
    fn one_failure_starts_one_job_until_it_clears() {
        let mut l = Listener::new(Trigger::CiFails);
        l.handled = vec!["ci:1".into()];
        let id = l.id.clone();
        let one = [l];
        assert!(run(&one, &[failing(1)]).fires.is_empty(), "already acted on");
        let cleared = run(&one, &[pr(1)]);
        assert_eq!(cleared.forget.get(&id), Some(&vec!["ci:1".to_string()]), "forgotten once it passes, so the next failure counts");
    }

    #[test]
    fn one_job_at_a_time_per_listener() {
        let o = run(&[Listener::new(Trigger::CiFails)], &[failing(5), failing(2)]);
        assert_eq!(numbers(&o), [2]);
    }

    #[test]
    fn a_job_already_running_on_the_pull_request_is_not_started_twice() {
        let o = run_with(&[Listener::new(Trigger::CiFails)], &[failing(1), failing(2)], |_, n| n == 1, 0.0);
        assert_eq!(numbers(&o), [2]);
    }

    #[test]
    fn an_off_expired_or_over_budget_listener_does_nothing() {
        let mut off = Listener::new(Trigger::CiFails);
        off.enabled = false;
        let expired = Listener { expires_at: Some(Utc::now() - Duration::seconds(60)), ..Listener::new(Trigger::CiFails) };
        let capped = [Listener { cap_usd: Some(5.0), ..Listener::new(Trigger::CiFails) }];
        let prs = [failing(1)];
        assert!(run(&[off], &prs).fires.is_empty());
        assert!(run(&[expired], &prs).fires.is_empty());
        assert!(run_with(&capped, &prs, |_, _| false, 5.0).fires.is_empty());
        assert!(!run_with(&capped, &prs, |_, _| false, 4.99).fires.is_empty());
    }

    #[test]
    fn a_review_requested_of_me_starts_a_review_but_not_on_a_draft_or_an_approved_one() {
        let asked = |n: i64, who: &str| PullRequest { author: "sam".into(), reviewers: vec![who.into()], ..pr(n) };
        let prs = [
            asked(1, "sam"),
            PullRequest { is_draft: true, ..asked(2, "sam") },
            PullRequest { review: Review::Approved, ..asked(3, "sam") },
            asked(4, "lee"),
        ];
        let o = run(&[Listener::new(Trigger::ReviewRequested)], &prs);
        assert_eq!(numbers(&o), [1]);
        assert_eq!(o.fires[0].job, JobKind::ReviewPR);
    }

    #[test]
    fn conflicts_on_my_ready_pull_request_start_the_resolver() {
        let conflicting = |n: i64| PullRequest { mergeable: Mergeable::Conflicting, ..pr(n) };
        let o = run(&[Listener::new(Trigger::Conflicts)], &[PullRequest { is_draft: true, ..conflicting(1) }, conflicting(2)]);
        assert_eq!(numbers(&o), [2]);
        assert_eq!(o.fires[0].job, JobKind::ResolveConflicts);
    }

    #[test]
    fn a_pattern_covers_the_files_it_names() {
        assert!(ListenerEngine::glob("docs/**", "docs/research/a.md"));
        assert!(ListenerEngine::glob("docs/**", "docs/a.md"));
        assert!(!ListenerEngine::glob("docs/**", "src/docs/a.md"));
        assert!(ListenerEngine::glob("**/*.rs", "rs/api-gateway/src/lib.rs"));
        assert!(ListenerEngine::glob("**/*.rs", "lib.rs"));
        assert!(!ListenerEngine::glob("*.md", "docs/a.md"), "a single star stays inside one folder");
        assert!(ListenerEngine::glob("rs/?/x.rs", "rs/a/x.rs"));
        assert_eq!(ListenerEngine::changed_files("docs/**", &["docs/a.md".into(), "src/b.rs".into()]), ["docs/a.md"]);
    }

    #[test]
    fn a_file_listener_is_not_about_pull_requests() {
        let l = Listener { pattern: Some("docs/**".into()), ..Listener::new(Trigger::FilesChange) };
        assert!(run(std::slice::from_ref(&l), &[failing(1)]).fires.is_empty());
        assert_eq!(l.title(), "Files matching “docs/**” change → Rebuild the wiki");
    }
}
