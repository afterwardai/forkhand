//! Port of `ActivityFeed.swift`: what happened lately, newest first. Runs that finished or failed, what they posted to GitHub,
//! questions agents asked and what you answered. The Overview shows it. Pure, so it is tested.

use chrono::{DateTime, Duration, Utc};
use serde::Serialize;

use crate::jobs::{JobRun, JobStatus};
use crate::tasks::{FactoryTask, NoteKind};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Kind {
    Finished,
    Failed,
    Posted,
    Asked,
    Answered,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Event {
    pub id: String,
    #[serde(with = "crate::swift_json::iso8601")]
    pub at: DateTime<Utc>,
    pub kind: Kind,
    pub title: String,
    pub detail: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
    #[serde(rename = "runID", skip_serializing_if = "Option::is_none")]
    pub run_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub pr: Option<i64>,
    #[serde(rename = "taskID", skip_serializing_if = "Option::is_none")]
    pub task_id: Option<String>,
}

fn about(pr: Option<i64>) -> String {
    pr.map(|n| format!(" on #{n}")).unwrap_or_default()
}

pub fn build<'a>(
    runs: impl IntoIterator<Item = &'a JobRun>,
    tasks: impl IntoIterator<Item = &'a FactoryTask>,
    now: DateTime<Utc>,
    days: i64,
    limit: usize,
) -> Vec<Event> {
    let since = now - Duration::days(days);
    let mut out = Vec::new();
    for r in runs {
        let end = r.finished_at.unwrap_or(r.started_at);
        if !matches!(r.status, JobStatus::Done | JobStatus::Failed) || end < since {
            continue;
        }
        let failed = r.status == JobStatus::Failed;
        let event = |id: String, at, kind, title: String, detail: String| Event {
            id,
            at,
            kind,
            title,
            detail,
            agent: r.by.clone(),
            run_id: Some(r.id.clone()),
            pr: r.pr_number,
            task_id: None,
        };
        let detail = if failed {
            r.error.as_deref().and_then(|e| e.split('\n').find(|l| !l.is_empty())).unwrap_or("").to_string()
        } else {
            r.cost_usd.map(|c| format!("${c:.2}")).unwrap_or_default()
        };
        let title = format!("{}{} {}", r.label(), about(r.pr_number), if failed { "failed" } else { "finished" });
        out.push(event(format!("run:{}", r.id), end, if failed { Kind::Failed } else { Kind::Finished }, title, detail));
        for (i, p) in r.posts.iter().enumerate() {
            let what = if p.kind == "comment" { "a comment".to_string() } else { format!("a {}", p.kind) };
            out.push(event(format!("post:{}:{i}", r.id), p.at.max(end), Kind::Posted, format!("Posted {what}{}", about(r.pr_number)), r.label().to_string()));
        }
    }
    for t in tasks {
        for n in t.thread.iter().filter(|n| n.at >= since) {
            let (kind, who) = match n.kind {
                NoteKind::Answer => (Kind::Answered, "You answered"),
                NoteKind::Question => (Kind::Asked, "Asked you"),
                _ => continue,
            };
            out.push(Event {
                id: format!("note:{}", n.id),
                at: n.at,
                kind,
                title: format!("{who}: {}", t.title),
                detail: n.text.chars().take(110).collect(),
                agent: t.assignee.clone(),
                run_id: None,
                pr: t.pr_number,
                task_id: Some(t.id.clone()),
            });
        }
    }
    out.sort_by(|a, b| b.at.cmp(&a.at).then_with(|| a.id.cmp(&b.id)));
    out.truncate(limit);
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::jobs::{JobKind, Post};
    use crate::tasks::Note;

    fn now() -> DateTime<Utc> {
        DateTime::from_timestamp(1_800_000_000, 0).unwrap()
    }

    fn run(id: &str, status: JobStatus, hours_ago: i64, error: Option<&str>) -> JobRun {
        let mut r = JobRun::new(JobKind::ReviewPR, Some(5), "Review");
        r.id = id.into();
        r.status = status;
        r.started_at = now() - Duration::hours(hours_ago) - Duration::seconds(60);
        r.finished_at = Some(now() - Duration::hours(hours_ago));
        r.error = error.map(Into::into);
        r
    }

    #[test]
    fn lists_finished_and_failed_runs_newest_first() {
        let runs = [
            run("a", JobStatus::Done, 5, None),
            run("b", JobStatus::Failed, 1, Some("The checks still fail.\nmore")),
            run("c", JobStatus::Running, 0, None),
        ];
        let events = build(&runs, [], now(), 7, 10);
        assert_eq!(events.iter().map(|e| e.id.as_str()).collect::<Vec<_>>(), ["run:b", "run:a"]);
        assert_eq!(events[0].kind, Kind::Failed);
        assert_eq!(events[0].detail, "The checks still fail.");
        assert!(events[1].title.ends_with("finished"));
    }

    #[test]
    fn what_a_run_posted_is_its_own_line() {
        let mut r = run("a", JobStatus::Done, 2, None);
        r.posts = vec![Post { kind: "preview".into(), url: None, at: now() - Duration::hours(1) }];
        let events = build([&r], [], now(), 7, 10);
        assert!(events.iter().any(|e| e.kind == Kind::Posted && e.title == "Posted a preview on #5"));
    }

    #[test]
    fn old_runs_are_left_out_and_the_list_is_capped() {
        let mut runs: Vec<JobRun> = (0..20).map(|i| run(&format!("r{i}"), JobStatus::Done, i, None)).collect();
        runs.push(run("old", JobStatus::Done, 9 * 24, None));
        let events = build(&runs, [], now(), 7, 6);
        assert_eq!(events.len(), 6);
        assert!(!events.iter().any(|e| e.id == "run:old"));
    }

    #[test]
    fn questions_and_answers_on_tasks_are_listed() {
        let mut task = FactoryTask::new("Implement limiter", "implement", None, Default::default(), Vec::new());
        task.thread = vec![
            Note::new(NoteKind::Question, "Agent", "Per replica or global?", now() - Duration::hours(2)),
            Note::new(NoteKind::Answer, "You", "Per replica.", now() - Duration::hours(1)),
        ];
        let events = build([], [&task], now(), 7, 10);
        assert_eq!(events.iter().map(|e| e.kind).collect::<Vec<_>>(), [Kind::Answered, Kind::Asked]);
        assert_eq!(events[1].detail, "Per replica or global?");
    }
}
