//! Port of `ReviewPost.swift`: what gets written to a pull request when the agent's scan is posted as a review.

use serde::{Deserialize, Serialize};

use crate::agent_scan::AgentVerdict;
use crate::github_client::GitHubClient;
use crate::pr_risk::{PRRisk, RiskTier};
use crate::process::{CaptureOptions, CommandError, Output, Shell};
use crate::session_analysis::Redactor;

pub struct ReviewComposer;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Event {
    Comment,
    RequestChanges,
}

impl Event {
    pub const ALL: [Event; 2] = [Self::Comment, Self::RequestChanges];

    pub fn title(self) -> &'static str {
        match self {
            Self::Comment => "Comment",
            Self::RequestChanges => "Request changes",
        }
    }

    fn flag(self) -> &'static str {
        match self {
            Self::Comment => "--comment",
            Self::RequestChanges => "--request-changes",
        }
    }

    pub(crate) fn api_name(self) -> &'static str {
        match self {
            Self::Comment => "COMMENT",
            Self::RequestChanges => "REQUEST_CHANGES",
        }
    }
}

impl ReviewComposer {
    /// A review body in Markdown: the verdict, what the agent found (file named, severity marked), what it says is affected,
    /// and where the review came from. Secrets are removed again in case the agent quoted one. `floors` is true in Swift unless
    /// the caller says otherwise.
    pub fn body(risk: &PRRisk, v: &AgentVerdict, floors: bool) -> String {
        let mut out = vec![format!("### Risk scan: {}", risk.tier.title()), String::new(), v.summary.clone()];
        if v.behaviour_change {
            out.extend([String::new(), "**Changes behaviour** for existing callers or users.".into()]);
        }
        if floors && !risk.floors.is_empty() {
            out.extend([String::new(), "**Needs a person:**".into()]);
            out.extend(risk.floors.iter().map(|f| format!("- {f}")));
        }
        if !v.findings.is_empty() {
            out.extend([String::new(), "**Findings**".into()]);
            for f in &v.findings {
                let mark = match f.level() {
                    RiskTier::High => "🔴",
                    RiskTier::Medium => "🟠",
                    RiskTier::Low => "🟢",
                };
                let mut line = format!("- {mark} **{}**", f.title);
                if let Some(file) = f.file.as_deref().filter(|f| !f.is_empty()) {
                    line.push_str(&format!(" (`{file}`)"));
                }
                out.push(line);
                if !f.detail.is_empty() {
                    out.push(format!("  {}", f.detail.replace('\n', " ")));
                }
            }
        }
        if !v.affected.is_empty() {
            out.extend([String::new(), "**Affected**".into()]);
            out.extend(v.affected.iter().map(|a| format!("- `{a}`")));
        }
        let model = v.model.as_ref().map(|m| format!(" by {m}")).unwrap_or_default();
        out.extend([
            String::new(),
            format!("<sub>Generated{model} from the diff and the repository. It can be wrong: check the findings before relying on them.</sub>"),
        ]);
        Redactor::redact(&out.join("\n"))
    }
}

/// A `gh` call that posts something: it says so when GitHub is too slow.
pub(crate) fn posted(out: Output, timed_out: &str, failed: &str) -> Result<String, CommandError> {
    if out.timed_out {
        return Err(CommandError { command: timed_out.into(), status: -1, stderr: "GitHub took too long to answer.".into() });
    }
    if out.status != 0 {
        let said = if out.stderr.trim().is_empty() { out.stdout.trim() } else { out.stderr.trim() };
        return Err(CommandError { command: failed.into(), status: out.status, stderr: said.into() });
    }
    Ok(out.stdout)
}

impl GitHubClient {
    /// Posts a review. The body goes in on stdin, so it never appears in a process listing and has no length limit.
    pub async fn post_review(&self, number: i64, body: &str, event: Event) -> Result<(), CommandError> {
        let number = number.to_string();
        let args = ["pr", "review", &number, event.flag(), "--body-file", "-"];
        let out = Shell::capture("gh", &args, &self.repo_url, CaptureOptions::timeout(60).stdin(body)).await;
        posted(out, "gh pr review", "gh pr review").map(drop)
    }
}

#[cfg(test)]
mod tests {
    use chrono::{TimeZone, Utc};

    use super::*;
    use crate::agent_scan::Finding;
    use crate::pr_detail::PRFileStat;
    use crate::pr_risk::{FileHistory, Input, PRRiskScorer};
    use crate::pull_request::Checks;

    fn verdict(json: &str) -> AgentVerdict {
        serde_json::from_str(json).unwrap()
    }

    #[test]
    fn body_lists_findings_files_and_affected_without_secrets() {
        let mut v = verdict(r#"{"tier":"high","summary":"Adds a spend cap.","behaviour_change":true,"findings":[],"affected":["rs/node/src/limits.rs"]}"#);
        v.findings = vec![
            Finding {
                title: "Cap skipped on retry".into(),
                detail: "retry path\nbuilds no cap. token=abcdef123456789".into(),
                file: Some("rs/a/src/x.rs".into()),
                severity: "high".into(),
            },
            Finding { title: "Minor".into(), detail: String::new(), file: None, severity: "low".into() },
        ];
        v.model = Some("cc.anthropic/sonnet-5-5".into());
        let input = Input {
            files: vec![PRFileStat { path: "db/migrations/0042.sql".into(), additions: 3, deletions: 0 }],
            history: Some(FileHistory::default()),
            checks: Checks::Passing,
            ..Input::default()
        };
        let risk = PRRiskScorer::score(&input).unwrap().with_agent(Some(v.clone()));
        let body = ReviewComposer::body(&risk, &v, true);
        assert!(body.starts_with("### Risk scan: High"));
        assert!(body.contains("Adds a spend cap."));
        assert!(body.contains("**Changes behaviour**"));
        assert!(body.contains("- 🔴 **Cap skipped on retry** (`rs/a/src/x.rs`)"));
        assert!(body.contains("  retry path builds no cap."));
        assert!(!body.contains("abcdef123456789"));
        assert!(body.contains("- 🟢 **Minor**") && !body.contains("**Minor** ("));
        assert!(body.contains("**Needs a person:**") && body.contains("Database schema or migration"));
        assert!(body.contains("- `rs/node/src/limits.rs`"));
        assert!(body.contains("by cc.anthropic/sonnet-5-5"));
        assert!(!ReviewComposer::body(&risk, &v, false).contains("Needs a person"));
        assert_eq!(Event::ALL.map(Event::title), ["Comment", "Request changes"]);
    }

    #[test]
    fn posted_at_survives_the_cache() {
        let mut v = verdict(r#"{"tier":"low","summary":"s","behaviour_change":false,"findings":[],"affected":[]}"#);
        v.posted_at = Utc.timestamp_opt(1_700_000_000, 0).single();
        let back = verdict(&serde_json::to_string(&v).unwrap());
        assert_eq!(back.posted_at, v.posted_at);
        // Verdicts cached before this existed still load.
        let old = verdict(r#"{"tier":"low","summary":"s","behaviour_change":false,"findings":[],"affected":[]}"#);
        assert!(old.posted_at.is_none());
    }
}
