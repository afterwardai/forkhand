//! Port of `ReviewInline.swift`: a review's findings as comments on the lines they are about.

use std::collections::{HashMap, HashSet};

use serde::{Deserialize, Serialize};
use serde_json::json;

use crate::diff_parser::{DiffLineKind, FileDiff};
use crate::github_client::GitHubClient;
use crate::process::{CaptureOptions, CommandError, Shell};
use crate::review_post::{posted, Event};
use crate::review_report::{ReviewCategory, ReviewFinding, ReviewRecord, ReviewSeverity};
use crate::session_analysis::Redactor;

/// One finding turned into a comment on a line of the diff.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct InlineDraft {
    pub id: String,
    pub path: String,
    pub line: i64,
    pub body: String,
    pub severity: ReviewSeverity,
    pub category: ReviewCategory,
    pub badge: String,
    pub title: String,
    /// Hygiene suggestions start unticked: they are opinions, and a reviewer should choose to post them.
    pub include: bool,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Plan {
    pub inline: Vec<InlineDraft>,
    pub general: Vec<ReviewFinding>,
}

pub struct ReviewInline;

/// The diff path a finding's file refers to: the same path, or one that ends the other (agents sometimes drop a leading folder).
fn resolve<'a>(file: &str, paths: &[&'a str]) -> Option<&'a str> {
    paths.iter().find(|p| **p == file).copied().or_else(|| {
        paths.iter().find(|p| p.ends_with(&format!("/{file}")) || file.ends_with(&format!("/{p}"))).copied()
    })
}

impl ReviewInline {
    /// The new-file lines GitHub accepts a comment on: the added and unchanged lines inside the diff's hunks.
    pub fn eligible(diffs: &[FileDiff]) -> HashMap<String, HashSet<i64>> {
        diffs
            .iter()
            .map(|d| {
                let lines = d
                    .hunks()
                    .iter()
                    .flat_map(|h| &h.lines)
                    .filter(|l| !matches!(l.kind, DiffLineKind::Delete | DiffLineKind::NoNewline))
                    .filter_map(|l| l.new_number.map(|n| n as i64))
                    .collect();
                (d.path.clone(), lines)
            })
            .collect()
    }

    /// The comment text: how serious, who raised it, what is wrong and the fix. Secrets are removed in case an agent quoted one.
    pub fn comment_body(f: &ReviewFinding) -> String {
        let tag = f.tag().map(|t| format!(" · {t}")).unwrap_or_default();
        let mut out = vec![format!("**{}{tag}** · {} — **{}**", f.badge(), f.raised_by.join(", "), f.title)];
        if !f.detail.is_empty() {
            out.extend([String::new(), f.detail.clone()]);
        }
        if let Some(fix) = &f.fix {
            let label = if f.category == ReviewCategory::Hygiene { "Simpler" } else { "Suggested fix" };
            out.extend([String::new(), format!("**{label}:** {fix}")]);
        }
        if f.raised_by.len() > 1 {
            out.extend([String::new(), format!("<sub>Raised independently by {} reviewers.</sub>", f.raised_by.len())]);
        }
        Redactor::redact(&out.join("\n"))
    }

    /// Splits the findings into comments that can sit on a line of the diff and those that can't (no file or line, or a line
    /// the PR didn't touch).
    pub fn plan(findings: &[ReviewFinding], diffs: &[FileDiff]) -> Plan {
        let lines = Self::eligible(diffs);
        // In diff order, so a short name that matches two files always picks the same one.
        let paths: Vec<&str> = diffs.iter().map(|d| d.path.as_str()).collect();
        let mut plan = Plan::default();
        let mut used = HashSet::new();
        for f in findings {
            let place = f.file.as_deref().zip(f.line).and_then(|(file, line)| {
                let path = resolve(file, &paths)?;
                lines.get(path)?.contains(&line).then_some((path, line))
            });
            let Some((path, line)) = place else {
                plan.general.push(f.clone());
                continue;
            };
            let id = format!("{path}:{line}:{}", f.title);
            if !used.insert(id.clone()) {
                continue;
            }
            plan.inline.push(InlineDraft {
                id,
                path: path.into(),
                line,
                body: Self::comment_body(f),
                severity: f.severity,
                category: f.category,
                badge: f.badge().into(),
                title: f.title.clone(),
                include: f.category != ReviewCategory::Hygiene,
            });
        }
        plan
    }

    /// The review's own text: the recommendation, who looked at what, and the findings that couldn't be put on a line.
    pub fn body(r: &ReviewRecord, inline_count: usize, general: &[ReviewFinding]) -> String {
        let mut out = vec![format!("### {}", r.recommendation), r.reason.clone(), String::new()];
        out.push("| Reviewer | Verdict | Critical | High | Medium | Low | Tests | Hygiene |".into());
        out.push("| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |".into());
        for b in &r.reviewers {
            let c = |i: usize| b.counts.get(i).copied().unwrap_or(0);
            out.push(format!(
                "| {} | {} | {} | {} | {} | {} | {} | {} |",
                b.name,
                if b.failed { "failed" } else { &b.verdict },
                c(0),
                c(1),
                c(2),
                c(3) + c(4),
                b.tests.unwrap_or(0),
                b.hygiene.unwrap_or(0)
            ));
        }
        if inline_count > 0 {
            let are = if inline_count == 1 { " is" } else { "s are" };
            out.extend([String::new(), format!("{inline_count} finding{are} commented on the lines they are about.")]);
        }
        if !general.is_empty() {
            out.extend([String::new(), "**Not tied to a changed line**".into()]);
            for f in general {
                let location = f.location().map(|l| format!(" (`{l}`)")).unwrap_or_default();
                out.push(format!("- **{}** · {} — **{}**{location}", f.badge(), f.raised_by.join(", "), f.title));
                if !f.detail.is_empty() {
                    out.push(format!("  {}", f.detail.replace('\n', " ")));
                }
                if let Some(fix) = &f.fix {
                    out.push(format!("  Fix: {fix}"));
                }
            }
        }
        out.extend([
            String::new(),
            "<sub>Three agents (risk, tests, hygiene) read the diff and the repository. They can be wrong: check before acting on this.</sub>"
                .into(),
        ]);
        Redactor::redact(&out.join("\n"))
    }
}

impl GitHubClient {
    /// Posts one review with its comments attached to lines. If GitHub refuses a line, the whole review is refused, so the
    /// caller checks the lines against the diff first. Returns the review's address on GitHub.
    pub async fn post_review_with_comments(
        &self,
        number: i64,
        slug: &str,
        body: &str,
        event: Event,
        comments: &[InlineDraft],
    ) -> Result<Option<String>, CommandError> {
        let mut payload = json!({ "body": body, "event": event.api_name() });
        if !comments.is_empty() {
            payload["comments"] = comments
                .iter()
                .map(|c| json!({ "path": c.path, "line": c.line, "side": "RIGHT", "body": Redactor::redact(&c.body) }))
                .collect();
        }
        let url = format!("repos/{slug}/pulls/{number}/reviews");
        let args = ["api", &url, "--method", "POST", "--input", "-"];
        let out = Shell::capture("gh", &args, &self.repo_url, CaptureOptions::timeout(90).stdin(payload.to_string())).await;
        let said = posted(out, "gh api", "gh api reviews")?;
        let answer: Option<serde_json::Value> = serde_json::from_str(&said).ok();
        Ok(answer.and_then(|a| a["html_url"].as_str().map(String::from)))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::diff_parser::DiffParser;
    use crate::jobs::{JobKind, JobRun};
    use crate::pr_report::tests::PATCH;
    use crate::review_report::{Brief, ReviewReport};

    fn diffs() -> Vec<FileDiff> {
        DiffParser::parse(PATCH)
    }

    fn finding(file: Option<&str>, line: Option<i64>, title: &str, severity: ReviewSeverity, by: &[&str]) -> ReviewFinding {
        ReviewFinding {
            severity,
            title: title.into(),
            detail: "It matters.".into(),
            file: file.map(String::from),
            line,
            fix: Some("Fix it.".into()),
            raised_by: by.iter().map(|s| s.to_string()).collect(),
            category: ReviewCategory::Risk,
            kind: None,
        }
    }

    #[test]
    fn eligible_lines_are_the_new_file_lines_in_the_hunks() {
        let e = ReviewInline::eligible(&diffs()).remove("src/pay.rs").unwrap_or_default();
        assert!(e.contains(&11) && e.contains(&12) && e.contains(&10));
        assert!(!e.contains(&2) && !e.contains(&99));
    }

    #[test]
    fn plan_splits_what_can_sit_on_a_line() {
        use ReviewSeverity::{High, Low};
        let plan = ReviewInline::plan(
            &[
                finding(Some("src/pay.rs"), Some(11), "Fee floor skips the cap", High, &["QA"]),
                finding(Some("src/pay.rs"), Some(99), "Outside the diff", High, &["QA"]),
                finding(None, None, "General", High, &["QA"]),
                finding(Some("pay.rs"), Some(12), "Short path still resolves", Low, &["QA"]),
                finding(Some("src/pay.rs"), Some(11), "Fee floor skips the cap", High, &["QA"]),
            ],
            &diffs(),
        );
        assert_eq!(plan.inline.iter().map(|d| d.line).collect::<Vec<_>>(), [11, 12]);
        assert_eq!(plan.inline.iter().map(|d| d.path.as_str()).collect::<Vec<_>>(), ["src/pay.rs", "src/pay.rs"]);
        assert_eq!(plan.general.iter().map(|f| f.title.as_str()).collect::<Vec<_>>(), ["Outside the diff", "General"]);
    }

    #[test]
    fn comment_and_review_bodies() {
        let f = finding(Some("src/pay.rs"), Some(11), "Fee floor skips the cap", ReviewSeverity::Critical, &["QA", "Correctness"]);
        let c = ReviewInline::comment_body(&f);
        assert!(c.contains("**Critical**") && c.contains("QA, Correctness"));
        assert!(c.contains("**Suggested fix:** Fix it.") && c.contains("independently"));
        let brief = |name: &str, verdict: &str, failed: bool, summary: &str, counts: [i64; 5]| Brief {
            name: name.into(),
            verdict: verdict.into(),
            failed,
            summary: summary.into(),
            counts: counts.to_vec(),
            tests: None,
            hygiene: None,
        };
        let record = ReviewRecord {
            recommendation: "Don't merge yet".into(),
            reason: "1 finding should be fixed first.".into(),
            findings: vec![f],
            reviewers: vec![
                brief("QA", "concerns", false, "s", [1, 0, 0, 0, 0]),
                brief("Clean code", "pass", true, "timed out", [0; 5]),
            ],
        };
        let general = [finding(None, None, "Docs missing", ReviewSeverity::Low, &["QA"])];
        let b = ReviewInline::body(&record, 1, &general);
        assert!(b.starts_with("### Don't merge yet"));
        assert!(b.contains("| QA | concerns | 1 |") && b.contains("| Clean code | failed |"));
        assert!(b.contains("1 finding is commented") && b.contains("Not tied to a changed line") && b.contains("Docs missing"));
    }

    #[test]
    fn record_survives_saving_with_the_run() {
        let qa = ReviewReport::parse(
            "Correctness",
            r#"{"verdict":"concerns","summary":"s","findings":[{"severity":"high","title":"T","detail":"d","file":"a.rs","line":3,"fix":"f"}],"checked":[],"notChecked":[]}"#,
            None,
        );
        let record = ReviewReport::synthesize(vec![qa]).record();
        let mut run = JobRun::new(JobKind::ReviewPR, Some(4), "x");
        run.review = Some(record.clone());
        let back: JobRun = serde_json::from_str(&serde_json::to_string(&run).unwrap()).unwrap();
        let review = back.review.unwrap();
        assert_eq!(review, record);
        assert_eq!(review.findings[0].severity, ReviewSeverity::High);
        assert_eq!(review.reviewers[0].counts, [0, 1, 0, 0, 0]);
    }
}
