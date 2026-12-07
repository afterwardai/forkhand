//! Port of `RunTally.swift`.

use std::collections::HashMap;

use chrono::{DateTime, Duration, TimeZone, Utc};
use serde::{Deserialize, Serialize};

use crate::jobs::{JobRun, JobStatus};
use crate::run_ledger::midnight;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Bucket {
    /// Midnight at the start of the day.
    pub day: DateTime<Utc>,
    pub series: String,
    pub count: usize,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TallyResult {
    pub buckets: Vec<Bucket>,
    /// The names in the chart, most runs first; the ones past the limit are folded into "Other", which comes last.
    pub series: Vec<String>,
    pub total: usize,
    pub days: Vec<DateTime<Utc>>,
}

/// How many runs started each day, split by who ran them: the data behind the activity chart.
pub struct RunTally;

impl RunTally {
    pub const OTHER: &'static str = "Other";

    /// `days` defaults to 30 and `max_series` to 7; `tz` is normally `chrono::Local`.
    pub fn by_day<Tz: TimeZone>(
        runs: &[JobRun],
        days: usize,
        now: DateTime<Utc>,
        tz: &Tz,
        max_series: usize,
        name: impl Fn(&JobRun) -> String,
    ) -> TallyResult {
        if days == 0 {
            return TallyResult::default();
        }
        let today = now.with_timezone(tz).date_naive();
        let first = today - Duration::days(days as i64 - 1);
        let window: Vec<DateTime<Utc>> = first.iter_days().take(days).map(|d| midnight(d, tz)).collect();
        let (from, until) = (window[0], midnight(today + Duration::days(1), tz));
        let in_window: Vec<&JobRun> =
            runs.iter().filter(|r| r.status != JobStatus::Queued && r.started_at >= from && r.started_at < until).collect();

        let mut totals: HashMap<String, usize> = HashMap::new();
        for r in &in_window {
            *totals.entry(name(r)).or_insert(0) += 1;
        }
        let mut ranked: Vec<(String, usize)> = totals.into_iter().collect();
        ranked.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.cmp(&b.0)));
        let folded = ranked.len() > max_series;
        let mut series: Vec<String> = ranked.into_iter().take(max_series).map(|(n, _)| n).collect();

        let mut counts: HashMap<(DateTime<Utc>, String), usize> = HashMap::new();
        for r in &in_window {
            let n = name(r);
            let s = if series.contains(&n) { n } else { Self::OTHER.to_string() };
            let day = midnight(r.started_at.with_timezone(tz).date_naive(), tz);
            *counts.entry((day, s)).or_insert(0) += 1;
        }
        if folded {
            series.push(Self::OTHER.to_string());
        }
        let mut buckets = Vec::new();
        for &day in &window {
            for s in &series {
                if let Some(&count) = counts.get(&(day, s.clone())) {
                    buckets.push(Bucket { day, series: s.clone(), count });
                }
            }
        }
        TallyResult { buckets, series, total: in_window.len(), days: window }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::jobs::JobKind;
    use chrono::Local;

    fn noon() -> DateTime<Utc> {
        midnight(Local::now().date_naive(), &Local) + Duration::hours(12)
    }

    fn run(days_ago: i64, status: JobStatus, title: &str) -> JobRun {
        let mut r = JobRun::new(JobKind::Custom, None, title);
        r.started_at = noon() - Duration::days(days_ago) + Duration::hours(1);
        r.status = status;
        r
    }

    fn tally(runs: &[JobRun], days: usize, max_series: usize) -> TallyResult {
        RunTally::by_day(runs, days, noon(), &Local, max_series, |r| r.title.clone())
    }

    #[test]
    fn runs_are_counted_per_day_and_per_series() {
        let runs: Vec<_> = [(0, "a"), (0, "a"), (0, "b"), (2, "a")].map(|(d, t)| run(d, JobStatus::Done, t)).into();
        let t = tally(&runs, 7, 7);
        assert_eq!(t.total, 4);
        assert_eq!(t.series, ["a", "b"]);
        assert_eq!(t.days.len(), 7);
        let mut counts: Vec<_> = t.buckets.iter().filter(|b| b.series == "a").map(|b| b.count).collect();
        counts.sort();
        assert_eq!(counts, [1, 2]);
    }

    #[test]
    fn queued_runs_and_runs_outside_the_window_are_left_out() {
        let runs = [run(0, JobStatus::Queued, "x"), run(40, JobStatus::Done, "x"), run(1, JobStatus::Done, "x")];
        assert_eq!(tally(&runs, 30, 7).total, 1);
    }

    #[test]
    fn the_smallest_series_are_folded_into_other() {
        let runs: Vec<_> = ["a", "a", "a", "b", "b", "c", "d"].map(|t| run(0, JobStatus::Done, t)).into();
        let t = tally(&runs, 3, 2);
        assert_eq!(t.series, ["a", "b", "Other"]);
        assert_eq!(t.buckets.iter().find(|b| b.series == "Other").map(|b| b.count), Some(2));
    }
}
