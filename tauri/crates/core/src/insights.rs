//! Port of `Insights.swift`: what the factory cost and what it got, read from the run ledger. Only counts runs the app itself
//! recorded.

use std::collections::BTreeMap;

use chrono::{DateTime, Duration, TimeZone, Utc, Weekday};
use serde::Serialize;

use crate::activity::{ActivityAnalyzer, BucketUnit};
use crate::jobs::{JobKind, JobOutputKind, JobRun, JobScope, JobStatus};
use crate::run_ledger::midnight;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Tone {
    Save,
    Fix,
    Learn,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Suggestion {
    pub tone: Tone,
    pub title: String,
    pub detail: String,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Week {
    pub start: DateTime<Utc>,
    pub runs: usize,
    pub failed: usize,
    pub cost: f64,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct KindSpend {
    pub kind: JobKind,
    pub cost: f64,
    pub runs: usize,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct InsightsSummary {
    pub days: u32,
    pub runs: usize,
    pub failed: usize,
    pub posted: usize,
    pub finished: usize,
    pub cost: f64,
    pub by_kind: Vec<KindSpend>,
    pub weeks: Vec<Week>,
    pub suggestions: Vec<Suggestion>,
}

fn share(part: f64, whole: usize) -> f64 {
    if whole == 0 {
        0.0
    } else {
        part / whole as f64
    }
}

impl InsightsSummary {
    pub fn avg_cost(&self) -> f64 {
        share(self.cost, self.runs)
    }
    /// Share of finished runs whose result was posted to GitHub.
    pub fn posted_rate(&self) -> f64 {
        share(self.posted as f64, self.finished)
    }
    pub fn failure_rate(&self) -> f64 {
        share(self.failed as f64, self.runs)
    }
}

#[derive(Default)]
struct Tally {
    cost: f64,
    runs: usize,
    failed: usize,
    finished: usize,
    posted: usize,
}

pub struct Insights;

impl Insights {
    pub fn summarize<Tz: TimeZone>(
        all: &[JobRun],
        days: u32,
        now: DateTime<Utc>,
        tz: &Tz,
        week_start: Weekday,
    ) -> InsightsSummary {
        let since = midnight(now.with_timezone(tz).date_naive() - Duration::days(i64::from(days)), tz);
        let mut s = InsightsSummary { days, ..InsightsSummary::default() };
        // Keyed by raw value, so ties and suggestions come out in the same order every time.
        let mut kinds: BTreeMap<&'static str, (JobKind, Tally)> = BTreeMap::new();
        let mut weeks: BTreeMap<DateTime<Utc>, Week> = BTreeMap::new();
        for r in all.iter().filter(|r| r.started_at >= since) {
            let cost = r.cost_usd.unwrap_or(0.0);
            let failed = usize::from(r.status == JobStatus::Failed);
            let finished = usize::from(r.status != JobStatus::Running);
            let posted = usize::from(!r.posts.is_empty());
            s.runs += 1;
            s.cost += cost;
            s.failed += failed;
            s.finished += finished;
            s.posted += posted;
            let (_, k) = kinds.entry(r.kind.raw_value()).or_insert_with(|| (r.kind, Tally::default()));
            k.cost += cost;
            k.runs += 1;
            k.failed += failed;
            k.finished += finished;
            k.posted += posted;
            // Weekly buckets, oldest first, ending with the week of `now`.
            let start = ActivityAnalyzer::bucket_start(r.started_at, BucketUnit::WeekOfYear, tz, week_start);
            let week = weeks.entry(start).or_insert(Week { start, runs: 0, failed: 0, cost: 0.0 });
            week.runs += 1;
            week.cost += cost;
            week.failed += failed;
        }
        s.by_kind = kinds.values().map(|(kind, k)| KindSpend { kind: *kind, cost: k.cost, runs: k.runs }).collect();
        s.by_kind.sort_by(|a, b| b.cost.total_cmp(&a.cost));
        s.weeks = weeks.into_values().collect();

        // Suggestions: only what the numbers actually say.
        for (kind, k) in kinds.values() {
            if k.runs >= 3 && k.failed as f64 / k.runs as f64 >= 0.4 {
                s.suggestions.push(Suggestion {
                    tone: Tone::Fix,
                    title: format!("{} fails {} times in {}", kind.title(), k.failed, k.runs),
                    detail: "Open its failed runs to see where the agent stops. A missing key, a budget that is too low or a timeout are the usual causes.".into(),
                });
            }
            let postable = kind.output() == JobOutputKind::Markdown || *kind == JobKind::ReviewPR;
            if postable && kind.scope() == JobScope::PullRequest && k.finished >= 5 && k.posted == 0 {
                s.suggestions.push(Suggestion {
                    tone: Tone::Learn,
                    title: format!("{} {} runs finished and none were posted", k.finished, kind.title().to_lowercase()),
                    detail: "Either the results are not useful yet, or posting takes too many steps. Check one result and tighten the task's instructions.".into(),
                });
            }
        }
        if let Some(top) = s.by_kind.first().filter(|_| s.cost > 0.0 && s.by_kind.len() > 1) {
            if top.cost / s.cost >= 0.6 {
                let percent = (top.cost / s.cost * 100.0).round() as i64;
                s.suggestions.push(Suggestion {
                    tone: Tone::Save,
                    title: format!("{} is {percent}% of the spend", top.kind.title()),
                    detail: "Try a cheaper model for it, or lower its budget in .factory/budgets.yml.".into(),
                });
            }
        }
        s
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::jobs::Post;

    fn run(kind: JobKind, status: JobStatus, cost: f64) -> JobRun {
        let mut r = JobRun::new(kind, Some(1), "t");
        r.status = status;
        r.cost_usd = Some(cost);
        r
    }

    fn summarize(runs: &[JobRun]) -> InsightsSummary {
        Insights::summarize(runs, 30, Utc::now(), &Utc, Weekday::Sun)
    }

    #[test]
    fn insights_totals_and_window() {
        let mut posted = run(JobKind::ReviewPR, JobStatus::Done, 0.5);
        posted.posts = vec![Post { kind: "comment".into(), url: None, at: Utc::now() }];
        let mut old = run(JobKind::ReviewPR, JobStatus::Done, 9.0);
        old.started_at = Utc::now() - Duration::days(60);
        let s = summarize(&[
            posted,
            run(JobKind::ReviewPR, JobStatus::Failed, 0.1),
            run(JobKind::VisualizePR, JobStatus::Done, 0.4),
            old,
        ]);
        assert_eq!((s.runs, s.failed, s.posted), (3, 1, 1));
        assert!((s.cost - 1.0).abs() < 0.001);
        assert_eq!(s.by_kind[0].kind, JobKind::ReviewPR);
    }

    #[test]
    fn insights_suggestions() {
        let has = |runs: &[JobRun], tone| summarize(runs).suggestions.iter().any(|s| s.tone == tone);
        let review = |status| run(JobKind::ReviewPR, status, 0.1);
        let mut fails: Vec<JobRun> = (0..4).map(|_| review(JobStatus::Failed)).collect();
        fails.push(review(JobStatus::Done));
        assert!(has(&fails, Tone::Fix));
        let unposted: Vec<JobRun> = (0..5).map(|_| review(JobStatus::Done)).collect();
        assert!(has(&unposted, Tone::Learn));
        let heavy = [run(JobKind::ReviewPR, JobStatus::Done, 9.0), run(JobKind::VisualizePR, JobStatus::Done, 1.0)];
        assert!(has(&heavy, Tone::Save));
        assert!(summarize(&[]).suggestions.is_empty());
    }
}
