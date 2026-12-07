//! Port of `ShiftLog.swift`.
//!
//! Mission Control: the last day's runs laid out on lanes, one lane per agent slot, and what a free slot could usefully
//! do next.

use std::collections::{HashMap, HashSet};

use chrono::{DateTime, Duration, Utc};
use serde::{Deserialize, Serialize};

use crate::jobs::{JobKind, JobRun, JobStatus};
use crate::pull_request::{Checks, Mergeable, PullRequest, Review};
use crate::work_board::WorkBoard;

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RunSpan {
    pub id: String,
    pub title: String,
    pub kind: JobKind,
    /// A custom job's own id, so each gets its own colour.
    pub custom: Option<String>,
    pub start: DateTime<Utc>,
    pub end: DateTime<Utc>,
    pub live: bool,
    pub failed: bool,
    pub posted: bool,
}

pub struct ShiftLog;

fn fraction(part: Duration, window: Duration) -> f64 {
    part.num_milliseconds() as f64 / window.num_milliseconds() as f64
}

impl ShiftLog {
    /// The runs that touch the window, as spans. A run still going ends at `now`; one that never started (queued) is left
    /// out. `window` defaults to one day.
    pub fn spans(runs: &[JobRun], now: DateTime<Utc>, window: Duration) -> Vec<RunSpan> {
        let from = now - window;
        let mut spans: Vec<RunSpan> = runs
            .iter()
            .filter(|r| r.status != JobStatus::Queued)
            .filter_map(|r| {
                let live = r.status == JobStatus::Running;
                let end = if live { now } else { r.finished_at.unwrap_or(r.started_at) };
                (end >= from && r.started_at <= now).then(|| RunSpan {
                    id: r.id.clone(),
                    title: r.title.clone(),
                    kind: r.kind,
                    custom: r.custom.as_ref().map(|c| c.template_id.clone()),
                    start: r.started_at.max(from),
                    end: end.max(r.started_at),
                    live,
                    failed: r.status == JobStatus::Failed,
                    posted: !r.posts.is_empty(),
                })
            })
            .collect();
        spans.sort_by_key(|s| s.start);
        spans
    }

    /// Puts each span on the first lane that is free when it starts. Runs don't record which slot they used, so this is
    /// the tidiest layout that never overlaps two runs; if more ran at once than there are lanes, the extra one shares
    /// the lane that frees up soonest.
    pub fn lanes(spans: &[RunSpan], count: usize) -> Vec<Vec<RunSpan>> {
        let n = count.max(1);
        let mut lanes: Vec<Vec<RunSpan>> = vec![Vec::new(); n];
        let mut busy_until = vec![DateTime::<Utc>::MIN_UTC; n];
        let mut sorted = spans.to_vec();
        sorted.sort_by_key(|s| s.start);
        for s in sorted {
            let i = busy_until
                .iter()
                .position(|&until| until <= s.start)
                .or_else(|| (0..n).min_by_key(|&i| busy_until[i]))
                .unwrap_or(0);
            busy_until[i] = busy_until[i].max(s.end);
            lanes[i].push(s);
        }
        lanes
    }

    /// Where a span sits on a lane: how far along it starts and how wide it is, both as fractions of the window
    /// (default one day).
    pub fn place(s: &RunSpan, now: DateTime<Utc>, window: Duration) -> (f64, f64) {
        let x = fraction(s.start - (now - window), window).clamp(0.0, 1.0);
        let width = fraction(s.end - s.start, window).max(0.0).min(1.0 - x);
        (x, width)
    }
}

/// A job worth starting in a free slot, and why.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NextJob {
    pub kind: JobKind,
    pub pr: i64,
    pub title: String,
    pub why: String,
}

impl NextJob {
    pub fn id(&self) -> String {
        NextJobs::key(self.kind, self.pr)
    }
}

pub struct NextJobs;

impl NextJobs {
    pub fn key(kind: JobKind, pr: i64) -> String {
        format!("{}:{pr}", kind.raw_value())
    }

    /// The most useful jobs to start now, best first: your red checks, then feedback left on your pull requests, then
    /// reviews asked of you, then your own pull requests no agent has reviewed. `skip` holds the kind-and-PR pairs that
    /// already ran recently or are running. `limit` defaults to 4.
    pub fn suggest(
        prs: &[PullRequest],
        unresolved: &HashMap<i64, i64>,
        me: Option<&str>,
        skip: &HashSet<String>,
        limit: usize,
    ) -> Vec<NextJob> {
        let mut out: Vec<NextJob> = Vec::new();
        let mut add = |kind: JobKind, pr: &PullRequest, title: &str, why: String| {
            if !skip.contains(&Self::key(kind, pr.number)) && !out.iter().any(|j| j.pr == pr.number) {
                out.push(NextJob { kind, pr: pr.number, title: format!("{title} on #{}", pr.number), why });
            }
        };
        let mut newest: Vec<&PullRequest> = prs.iter().collect();
        newest.sort_by_key(|p| std::cmp::Reverse(p.updated_at));
        let mine: Vec<&PullRequest> = newest.iter().copied().filter(|p| WorkBoard::is_author(p, me)).collect();
        for p in mine.iter().filter(|p| p.mergeable == Mergeable::Conflicting) {
            add(JobKind::ResolveConflicts, p, "Resolve merge conflicts", format!("It no longer merges into {}", p.base));
        }
        for p in mine.iter().filter(|p| p.checks == Checks::Failing) {
            add(JobKind::FixCI, p, "Fix CI", "Its checks are failing".into());
        }
        for p in &mine {
            let n = unresolved.get(&p.number).copied().unwrap_or(0);
            if n > 0 {
                let why = if n == 1 { "1 comment thread is open".into() } else { format!("{n} comment threads are open") };
                add(JobKind::ResolveFeedback, p, "Resolve feedback", why);
            }
        }
        for p in newest.iter().filter(|p| WorkBoard::is_reviewer(p, me) && !p.is_draft && p.review != Review::Approved) {
            add(JobKind::ReviewPR, p, "Review PR", "You were asked to review it".into());
        }
        for p in mine.iter().filter(|p| !p.is_draft) {
            add(JobKind::ReviewPR, p, "Review PR", "No agent has reviewed it yet".into());
        }
        out.truncate(limit);
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::jobs::Post;

    fn now() -> DateTime<Utc> {
        DateTime::from_timestamp(1_800_000_000, 0).unwrap()
    }

    fn span(id: &str, start_ago_hours: f64, minutes: f64) -> RunSpan {
        let start = now() - Duration::seconds((start_ago_hours * 3600.0).round() as i64);
        RunSpan {
            id: id.into(),
            title: id.into(),
            kind: JobKind::ReviewPR,
            custom: None,
            start,
            end: start + Duration::seconds((minutes * 60.0).round() as i64),
            live: false,
            failed: false,
            posted: false,
        }
    }

    fn ids(lane: &[RunSpan]) -> Vec<&str> {
        lane.iter().map(|s| s.id.as_str()).collect()
    }

    #[test]
    fn runs_that_overlap_go_on_different_lanes() {
        let lanes = ShiftLog::lanes(&[span("a", 5.0, 30.0), span("b", 4.9, 10.0), span("c", 4.0, 5.0)], 4);
        assert_eq!(ids(&lanes[0]), ["a", "c"]);
        assert_eq!(ids(&lanes[1]), ["b"]);
        assert!(lanes[2].is_empty());
    }

    #[test]
    fn more_runs_than_lanes_share_the_lane_that_frees_first() {
        let lanes = ShiftLog::lanes(&[span("a", 5.0, 60.0), span("b", 5.0, 10.0), span("c", 4.95, 5.0)], 2);
        assert_eq!(ids(&lanes[0]), ["a"]);
        assert_eq!(ids(&lanes[1]), ["b", "c"]);
        assert_eq!(ShiftLog::lanes(&[span("a", 1.0, 1.0)], 0).len(), 1);
    }

    #[test]
    fn spans_come_from_runs_in_the_window() {
        let run = |kind, n: i64, title: &str, start: i64, finish: Option<i64>, status| {
            let mut r = JobRun::new(kind, Some(n), title);
            r.started_at = now() - Duration::seconds(start);
            r.finished_at = finish.map(|f| now() - Duration::seconds(f));
            r.status = status;
            r
        };
        let old = run(JobKind::ReviewPR, 1, "old", 30 * 3600, Some(29 * 3600), JobStatus::Done);
        let done = run(JobKind::FixCI, 2, "done", 7200, Some(6600), JobStatus::Failed);
        let mut live = run(JobKind::ReviewPR, 3, "live", 300, None, JobStatus::Running);
        live.posts = vec![Post { kind: "review".into(), url: None, at: now() }];
        let queued = run(JobKind::ReviewPR, 4, "queued", 60, None, JobStatus::Queued);
        let spans = ShiftLog::spans(&[old, done, live, queued], now(), Duration::days(1));
        assert_eq!(spans.iter().map(|s| s.title.as_str()).collect::<Vec<_>>(), ["done", "live"]);
        assert!(spans[0].failed);
        assert!(spans[1].live);
        assert!(spans[1].posted);
        assert_eq!(spans[1].end, now());
    }

    #[test]
    fn placement_is_a_fraction_of_the_day() {
        let (x, width) = ShiftLog::place(&span("a", 12.0, 72.0), now(), Duration::days(1));
        assert!((x - 0.5).abs() < 0.0001);
        assert!((width - 0.05).abs() < 0.0001);
        let (x, width) = ShiftLog::place(&span("b", 0.5, 120.0), now(), Duration::days(1));
        assert!((x + width - 1.0).abs() < 0.0001);
    }

    fn pr(n: i64, author: &str, ago: i64) -> PullRequest {
        PullRequest {
            updated_at: DateTime::from_timestamp(1_800_000_000 - ago, 0),
            ..PullRequest::new(n, format!("t{n}"), format!("h{n}"), "main", author)
        }
    }

    fn suggest(prs: &[PullRequest], unresolved: &[(i64, i64)], me: Option<&str>, skip: &[&str], limit: usize) -> Vec<NextJob> {
        let skip = skip.iter().map(|s| s.to_string()).collect();
        NextJobs::suggest(prs, &unresolved.iter().copied().collect(), me, &skip, limit)
    }

    fn keys(jobs: &[NextJob]) -> Vec<String> {
        jobs.iter().map(NextJob::id).collect()
    }

    #[test]
    fn red_checks_come_first_then_feedback_then_reviews_asked_of_you() {
        let prs = [
            pr(1, "sam", 50),
            PullRequest { checks: Checks::Failing, ..pr(2, "sam", 40) },
            PullRequest { reviewers: vec!["Sam".into()], ..pr(3, "ann", 30) },
            pr(4, "sam", 20),
        ];
        let out = suggest(&prs, &[(4, 2)], Some("sam"), &[], 4);
        assert_eq!(keys(&out), ["fixCI:2", "resolveFeedback:4", "reviewPR:3", "reviewPR:1"]);
        assert_eq!(out[1].why, "2 comment threads are open");
        assert_eq!(out[2].why, "You were asked to review it");
    }

    #[test]
    fn what_already_ran_is_skipped_and_a_pull_request_is_suggested_once() {
        let prs = [
            PullRequest { checks: Checks::Failing, ..pr(2, "sam", 0) },
            PullRequest { is_draft: true, reviewers: vec!["sam".into()], ..pr(5, "ann", 0) },
            pr(6, "ann", 0),
        ];
        assert_eq!(keys(&suggest(&prs, &[(2, 1)], Some("sam"), &["fixCI:2"], 4)), ["resolveFeedback:2"]);
        assert!(suggest(&prs, &[], None, &[], 4).is_empty());
        let nine: Vec<_> = (1..=9).map(|n| PullRequest { checks: Checks::Failing, ..pr(n, "sam", 0) }).collect();
        assert_eq!(suggest(&nine, &[], Some("sam"), &[], 3).len(), 3);
    }

    #[test]
    fn a_conflicting_pull_request_of_yours_is_suggested_first() {
        let prs = [
            PullRequest { checks: Checks::Failing, ..PullRequest::new(1, "a", "h1", "main", "sam") },
            PullRequest { mergeable: Mergeable::Conflicting, ..PullRequest::new(2, "b", "h2", "main", "sam") },
            PullRequest { mergeable: Mergeable::Conflicting, ..PullRequest::new(3, "c", "h3", "main", "ann") },
        ];
        let out = suggest(&prs, &[], Some("sam"), &[], 4);
        assert_eq!(keys(&out), ["resolveConflicts:2", "fixCI:1"]);
        assert_eq!(out[0].why, "It no longer merges into main");
    }
}
