//! Port of `RunPreview.swift`.

use std::cmp::Reverse;

use crate::jobs::{JobKind, JobRun, JobStatus};

/// What to tell someone before an agent starts: roughly what it will cost, and whether that goes past the day's budget.
pub struct RunPreview;

impl RunPreview {
    /// What one run of this kind usually costs: the mean of the last ten finished runs that cost something, else the
    /// per-run cap.
    pub fn estimate(kind: JobKind, runs: &[JobRun], fallback: f64) -> f64 {
        let mut finished: Vec<&JobRun> = runs
            .iter()
            .filter(|r| {
                r.kind == kind && matches!(r.status, JobStatus::Done | JobStatus::Failed) && r.cost_usd.unwrap_or(0.0) > 0.0
            })
            .collect();
        finished.sort_by_key(|r| Reverse(r.started_at));
        let costs: Vec<f64> = finished.iter().take(10).map(|r| r.cost_usd.unwrap_or(0.0)).collect();
        if costs.is_empty() {
            fallback
        } else {
            costs.iter().sum::<f64>() / costs.len() as f64
        }
    }

    /// Starting `count` runs would take the day's spend past the cap.
    pub fn over_budget(spent: f64, estimate: f64, count: usize, cap: f64) -> bool {
        cap > 0.0 && spent + estimate * count as f64 > cap
    }

    /// The first `limit` of a list for a sheet, and how many were left out.
    pub fn head<T>(items: &[T], limit: usize) -> (&[T], usize) {
        (&items[..items.len().min(limit)], items.len().saturating_sub(limit))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::{Duration, Utc};

    fn run(kind: JobKind, cost: f64, days_ago: i64, status: JobStatus) -> JobRun {
        let mut r = JobRun::new(kind, Some(1), "x");
        r.status = status;
        r.cost_usd = Some(cost);
        r.started_at = Utc::now() - Duration::days(days_ago);
        r
    }

    fn done(kind: JobKind, cost: f64, days_ago: i64) -> JobRun {
        run(kind, cost, days_ago, JobStatus::Done)
    }

    fn estimate(runs: &[JobRun]) -> f64 {
        RunPreview::estimate(JobKind::FixCI, runs, 1.5)
    }

    #[test]
    fn the_estimate_is_the_mean_of_recent_runs_of_that_kind() {
        let runs = [done(JobKind::FixCI, 1.0, 0), done(JobKind::FixCI, 2.0, 0), done(JobKind::ResolveConflicts, 9.0, 0)];
        assert!((estimate(&runs) - 1.5).abs() < 0.001);
    }

    #[test]
    fn without_history_the_estimate_is_the_per_run_cap() {
        assert!((estimate(&[]) - 1.5).abs() < 0.001);
        assert!((estimate(&[done(JobKind::FixCI, 0.0, 0)]) - 1.5).abs() < 0.001);
        assert!((estimate(&[run(JobKind::FixCI, 3.0, 0, JobStatus::Running)]) - 1.5).abs() < 0.001);
    }

    #[test]
    fn only_the_last_ten_runs_count() {
        let mut runs: Vec<_> = (0..5).map(|i| done(JobKind::FixCI, 100.0, 30 + i)).collect();
        runs.extend((0..10).map(|i| done(JobKind::FixCI, 1.0, i)));
        assert!((estimate(&runs) - 1.0).abs() < 0.001);
    }

    #[test]
    fn the_cap_is_crossed_only_when_the_total_goes_past_it() {
        assert!(!RunPreview::over_budget(36.0, 1.0, 4, 40.0));
        assert!(RunPreview::over_budget(36.0, 1.5, 4, 40.0));
        assert!(!RunPreview::over_budget(99.0, 5.0, 1, 0.0));
    }

    #[test]
    fn a_list_is_cut_for_a_sheet() {
        assert_eq!(RunPreview::head(&[1, 2, 3, 4, 5, 6], 4), (&[1, 2, 3, 4][..], 2));
        assert_eq!(RunPreview::head(&[1], 4).1, 0);
    }
}
