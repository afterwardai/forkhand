//! Port of `RunTrend.swift`.

use chrono::{DateTime, Duration, Utc};
use serde::{Deserialize, Serialize};

use crate::jobs::{JobKind, JobRun, JobStatus};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Change {
    pub current: usize,
    pub previous: usize,
}

impl Change {
    /// Percent against the stretch before; `None` when there was nothing before to compare with.
    pub fn percent(&self) -> Option<i64> {
        (self.previous > 0).then(|| ((self.current as f64 - self.previous as f64) / self.previous as f64 * 100.0).round() as i64)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Week {
    /// Cleared on each of the last seven days, oldest first.
    pub per_day: Vec<usize>,
    pub previous: usize,
}

impl Week {
    pub fn total(&self) -> usize {
        self.per_day.iter().sum()
    }

    pub fn change(&self) -> Change {
        Change { current: self.total(), previous: self.previous }
    }

    /// Running total by day, for the area under the headline.
    pub fn cumulative(&self) -> Vec<usize> {
        self.per_day
            .iter()
            .scan(0, |sum, n| {
                *sum += n;
                Some(*sum)
            })
            .collect()
    }
}

/// Numbers for the Overview tiles and its conflicts card: how many runs, against the stretch before, and what was cleared
/// this week.
pub struct RunTrend;

impl RunTrend {
    /// Runs started after `from` and no later than `to`.
    fn started(runs: &[JobRun], from: DateTime<Utc>, to: DateTime<Utc>) -> usize {
        runs.iter().filter(|r| r.status != JobStatus::Queued && r.started_at > from && r.started_at <= to).count()
    }

    /// Runs started in the last `days` days, against the same number of days before that.
    pub fn change(runs: &[JobRun], days: i64, now: DateTime<Utc>) -> Change {
        let (mid, start) = (now - Duration::days(days), now - Duration::days(days * 2));
        Change { current: Self::started(runs, mid, now), previous: Self::started(runs, start, mid) }
    }

    /// Runs started in each of the last `weeks` weeks, oldest first, the last one ending now.
    pub fn weekly(runs: &[JobRun], weeks: i64, now: DateTime<Utc>) -> Vec<usize> {
        (0..weeks.max(0))
            .map(|i| {
                let end = now - Duration::weeks(weeks - 1 - i);
                Self::started(runs, end - Duration::weeks(1), end)
            })
            .collect()
    }

    /// Runs of one kind that finished well in the last seven days, by day, and the seven days before.
    pub fn cleared(runs: &[JobRun], kind: JobKind, now: DateTime<Utc>) -> Week {
        let done: Vec<DateTime<Utc>> = runs
            .iter()
            .filter(|r| r.kind == kind && r.status == JobStatus::Done)
            .map(|r| r.finished_at.unwrap_or(r.started_at))
            .collect();
        let count = |from: DateTime<Utc>, to: DateTime<Utc>| done.iter().filter(|&&d| d > from && d <= to).count();
        let per_day = (0..7)
            .map(|i| {
                let end = now - Duration::days(6 - i);
                count(end - Duration::days(1), end)
            })
            .collect();
        Week { per_day, previous: count(now - Duration::days(14), now - Duration::days(7)) }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn now() -> DateTime<Utc> {
        DateTime::from_timestamp(1_800_000_000, 0).unwrap()
    }

    fn run(kind: JobKind, days_ago: f64, status: JobStatus) -> JobRun {
        let mut r = JobRun::new(kind, Some(1), "x");
        r.status = status;
        r.started_at = now() - Duration::seconds((days_ago * 86_400.0).round() as i64);
        r.finished_at = Some(r.started_at + Duration::seconds(60));
        r
    }

    fn review(days_ago: f64) -> JobRun {
        run(JobKind::ReviewPR, days_ago, JobStatus::Done)
    }

    #[test]
    fn runs_are_compared_with_the_same_stretch_before() {
        let mut runs: Vec<_> = (0..6).map(|i| review(f64::from(i) + 1.0)).collect();
        runs.extend((0..4).map(|i| review(31.0 + f64::from(i))));
        let c = RunTrend::change(&runs, 30, now());
        assert_eq!((c.current, c.previous, c.percent()), (6, 4, Some(50)));
    }

    #[test]
    fn there_is_no_percent_with_nothing_before() {
        assert_eq!(RunTrend::change(&[review(2.0)], 30, now()).percent(), None);
    }

    #[test]
    fn queued_runs_have_not_started() {
        assert_eq!(RunTrend::change(&[run(JobKind::ReviewPR, 1.0, JobStatus::Queued)], 30, now()).current, 0);
    }

    #[test]
    fn weekly_buckets_end_at_now() {
        assert_eq!(RunTrend::weekly(&[review(1.0), review(2.0), review(9.0)], 3, now()), [0, 1, 2]);
    }

    #[test]
    fn conflicts_cleared_this_week_are_counted_per_day_and_against_last_week() {
        let mut runs: Vec<_> =
            [0.5, 0.6, 3.5, 8.0, 9.0, 10.0].map(|d| run(JobKind::ResolveConflicts, d, JobStatus::Done)).into();
        runs.push(run(JobKind::ResolveConflicts, 2.0, JobStatus::Failed));
        runs.push(run(JobKind::FixCI, 1.0, JobStatus::Done));
        let w = RunTrend::cleared(&runs, JobKind::ResolveConflicts, now());
        assert_eq!((w.total(), w.previous, w.per_day.len()), (3, 3, 7));
        assert_eq!(w.per_day.last(), Some(&2));
        assert_eq!(w.cumulative().last(), Some(&3));
        assert_eq!(w.change().percent(), Some(0));
    }
}
