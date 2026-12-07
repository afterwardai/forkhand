//! Port of `RunLedger.swift`.
//!
//! Functions that depend on the calendar take the time zone, normally `chrono::Local`.

use std::cmp::Reverse;
use std::collections::HashMap;

use chrono::{DateTime, Duration, NaiveDate, TimeZone, Utc};
use serde::{Deserialize, Serialize};

use crate::inbox::{InboxItem, InboxKind};
use crate::jobs::{JobKind, JobRun, JobStatus};
use crate::pr_risk::RiskTier;

/// Midnight at the start of `day`, or the first moment of it where the clocks skip midnight.
pub(crate) fn midnight<Tz: TimeZone>(day: NaiveDate, tz: &Tz) -> DateTime<Utc> {
    let start = day.and_time(chrono::NaiveTime::MIN);
    (0..=3)
        .find_map(|hours| tz.from_local_datetime(&(start + Duration::hours(hours))).earliest())
        .map_or_else(|| start.and_utc(), |d| d.with_timezone(&Utc))
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Totals {
    pub runs: usize,
    pub failed: usize,
    pub posted: usize,
    pub cost: f64,
}

/// What the factory has been doing, read from the runs it recorded: how much it spent, what is running, what finished.
/// Every agent run, a job or a background risk scan, is one entry, so these numbers are exact for what the app ran.
pub struct RunLedger;

impl RunLedger {
    pub fn start_of_day<Tz: TimeZone>(date: DateTime<Utc>, tz: &Tz) -> DateTime<Utc> {
        midnight(date.with_timezone(tz).date_naive(), tz)
    }

    /// Runs an agent of ours is working on. Work handed to another tool doesn't take one of our slots.
    pub fn running(runs: &[JobRun]) -> Vec<JobRun> {
        let mut out: Vec<JobRun> = runs.iter().filter(|r| r.status == JobStatus::Running && r.external.is_none()).cloned().collect();
        out.sort_by_key(|r| Reverse(r.started_at));
        out
    }

    /// Runs that started at or after `since`.
    pub fn totals(runs: &[JobRun], since: DateTime<Utc>) -> Totals {
        let mut t = Totals::default();
        for r in runs.iter().filter(|r| r.started_at >= since) {
            t.runs += 1;
            t.cost += r.cost_usd.unwrap_or(0.0);
            if r.status == JobStatus::Failed {
                t.failed += 1;
            }
            t.posted += r.posts.len();
        }
        t
    }

    /// Spend by kind since `since`, biggest first.
    pub fn spend_by_kind(runs: &[JobRun], since: DateTime<Utc>) -> Vec<(JobKind, f64)> {
        let mut by: HashMap<JobKind, f64> = HashMap::new();
        for r in runs.iter().filter(|r| r.started_at >= since) {
            *by.entry(r.kind).or_insert(0.0) += r.cost_usd.unwrap_or(0.0);
        }
        let mut out: Vec<(JobKind, f64)> = by.into_iter().filter(|(_, cost)| *cost > 0.0).collect();
        out.sort_by(|a, b| b.1.total_cmp(&a.1).then_with(|| a.0.raw_value().cmp(b.0.raw_value())));
        out
    }

    /// `limit` defaults to 8.
    pub fn recent(runs: &[JobRun], limit: usize) -> Vec<JobRun> {
        let mut out = runs.to_vec();
        out.sort_by_key(|r| Reverse(r.started_at));
        out.truncate(limit);
        out
    }
}

/// What needs a person, in the order to look at it: sent-back and red PRs first, then reviews asked of you, then
/// conflicts; within a kind the riskiest first.
pub struct NeedsYou;

impl NeedsYou {
    const KINDS: [InboxKind; 4] =
        [InboxKind::ChangesRequested, InboxKind::CiFailing, InboxKind::ReviewRequested, InboxKind::Conflicts];

    pub fn rank(items: &[InboxItem], risk: &HashMap<i64, RiskTier>) -> Vec<InboxItem> {
        let position = |i: &InboxItem| Self::KINDS.iter().position(|&k| k == i.kind);
        let tier = |i: &InboxItem| i.pr.as_ref().and_then(|p| risk.get(&p.number).copied());
        let mut out: Vec<InboxItem> = items.iter().filter(|i| position(i).is_some()).cloned().collect();
        out.sort_by(|a, b| position(a).cmp(&position(b)).then_with(|| tier(b).cmp(&tier(a))).then_with(|| b.date.cmp(&a.date)));
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::jobs::{JobOutputKind, Post};
    use crate::pull_request::PullRequest;

    fn at(seconds: i64) -> DateTime<Utc> {
        DateTime::from_timestamp(seconds, 0).unwrap()
    }

    fn run(kind: JobKind, status: JobStatus, cost: Option<f64>, start: i64, posts: usize) -> JobRun {
        let mut r = JobRun::new(kind, Some(1), "t");
        r.status = status;
        r.cost_usd = cost;
        r.started_at = at(start);
        r.posts = (0..posts).map(|_| Post { kind: "comment".into(), url: None, at: at(start) }).collect();
        r
    }

    #[test]
    fn totals_count_only_what_started_since_the_cutoff() {
        let runs = [
            run(JobKind::ReviewPR, JobStatus::Done, Some(0.62), 1000, 1),
            run(JobKind::VisualizePR, JobStatus::Done, Some(0.88), 2000, 0),
            run(JobKind::RiskScan, JobStatus::Failed, None, 3000, 0),
            run(JobKind::ReviewPR, JobStatus::Done, Some(5.0), 10, 0), // before the cutoff
        ];
        let t = RunLedger::totals(&runs, at(500));
        assert_eq!(t.runs, 3);
        assert!((t.cost - 1.50).abs() < 0.001);
        assert_eq!(t.failed, 1);
        assert_eq!(t.posted, 1);
        assert_eq!(RunLedger::totals(&[], DateTime::<Utc>::MIN_UTC), Totals::default());
        let by = RunLedger::spend_by_kind(&runs, at(500));
        // Biggest first, kinds with no cost left out.
        assert_eq!(by.iter().map(|b| b.0).collect::<Vec<_>>(), [JobKind::VisualizePR, JobKind::ReviewPR]);
        assert!((by[0].1 - 0.88).abs() < 0.001);
    }

    #[test]
    fn running_and_recent() {
        let runs = [
            run(JobKind::ReviewPR, JobStatus::Running, None, 100, 0),
            run(JobKind::VisualizePR, JobStatus::Done, Some(1.0), 300, 0),
            run(JobKind::RiskScan, JobStatus::Running, None, 200, 0),
        ];
        let kinds = |list: Vec<JobRun>| list.into_iter().map(|r| r.kind).collect::<Vec<_>>();
        assert_eq!(kinds(RunLedger::running(&runs)), [JobKind::RiskScan, JobKind::ReviewPR]); // newest first
        assert_eq!(kinds(RunLedger::recent(&runs, 2)), [JobKind::VisualizePR, JobKind::RiskScan]);
        assert_eq!(RunLedger::start_of_day(at(86_400 * 3 + 5000), &Utc), at(86_400 * 3));
        assert!(!JobKind::listed().contains(&JobKind::RiskScan));
        assert_eq!(JobKind::listed().len(), JobKind::ALL.len() - 3);
        assert_eq!(JobKind::RiskScan.output(), JobOutputKind::Markdown);
    }

    #[test]
    fn needs_you_orders_by_severity_then_risk() {
        let item = |n: i64, kind: InboxKind, age: i64| InboxItem {
            id: format!("pr:{n}"),
            kind,
            title: "t".into(),
            detail: "d".into(),
            pr: Some(PullRequest::new(n, format!("t{n}"), format!("h{n}"), "main", "a")),
            worktree_path: None,
            worktree_name: None,
            date: Some(at(age)),
        };
        let items = [
            item(1, InboxKind::ReviewRequested, 10),
            item(2, InboxKind::ReviewRequested, 20),
            item(3, InboxKind::ReadyToMerge, 30),
            item(4, InboxKind::ChangesRequested, 5),
            item(5, InboxKind::CiFailing, 5),
            item(6, InboxKind::Conflicts, 5),
            item(7, InboxKind::IdleChanges, 99),
        ];
        let risk = HashMap::from([(1, RiskTier::High), (2, RiskTier::Low)]);
        let ids = |list: Vec<InboxItem>| list.into_iter().map(|i| i.id).collect::<Vec<_>>();
        // Sent back, red, then reviews riskiest first, then conflicts; merge-ready and idle work are not "needs you".
        assert_eq!(ids(NeedsYou::rank(&items, &risk)), ["pr:4", "pr:5", "pr:1", "pr:2", "pr:6"]);
        assert_eq!(ids(NeedsYou::rank(&items, &HashMap::new()))[..2], ["pr:4", "pr:5"]);
        assert!(NeedsYou::rank(&[], &HashMap::new()).is_empty());
    }
}
