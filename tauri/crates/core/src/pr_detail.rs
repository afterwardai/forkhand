//! Port of `PRDetail.swift`: what a reviewer (or an agent fixing the PR) needs beyond the list view, and the prompt built from it.

use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

use crate::github_client::{is_bad_verdict, GitHubClient, GitHubError};
use crate::inbox::InboxKind;
use crate::process::CommandError;
use crate::pull_request::PullRequest;
use crate::risk::{RiskCategory, RiskFile, RiskRanker};

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PRFileStat {
    pub path: String,
    pub additions: i64,
    pub deletions: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FailingCheck {
    pub name: String,
    pub url: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReviewNote {
    pub author: String,
    /// CHANGES_REQUESTED, COMMENTED, APPROVED…
    pub state: String,
    pub body: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct InlineComment {
    pub author: String,
    pub path: String,
    pub line: Option<i64>,
    pub body: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PRDetail {
    pub number: i64,
    pub title: String,
    pub body: String,
    pub head: String,
    pub base: String,
    pub url: Option<String>,
    pub files: Vec<PRFileStat>,
    #[serde(default)]
    pub failing: Vec<FailingCheck>,
    #[serde(default)]
    pub reviews: Vec<ReviewNote>,
}

impl PRDetail {
    pub fn risk(&self) -> Vec<RiskFile> {
        RiskRanker::rank(self.files.iter().map(|f| (f.path.as_str(), f.additions, f.deletions)))
    }
    pub fn changes_requested(&self) -> Vec<&ReviewNote> {
        self.reviews.iter().filter(|r| r.state == "CHANGES_REQUESTED").collect()
    }
}

#[derive(Deserialize)]
struct RawFile {
    path: String,
    additions: Option<i64>,
    deletions: Option<i64>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct RawCheck {
    name: Option<String>,
    context: Option<String>,
    conclusion: Option<String>,
    state: Option<String>,
    details_url: Option<String>,
    target_url: Option<String>,
}

#[derive(Deserialize)]
struct RawUser {
    login: Option<String>,
}

#[derive(Deserialize)]
struct RawReview {
    author: Option<RawUser>,
    state: Option<String>,
    body: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct RawDetail {
    number: i64,
    title: String,
    body: Option<String>,
    head_ref_name: String,
    base_ref_name: String,
    url: Option<String>,
    files: Option<Vec<RawFile>>,
    status_check_rollup: Option<Vec<RawCheck>>,
    reviews: Option<Vec<RawReview>>,
}

#[derive(Deserialize)]
struct RawComment {
    user: Option<RawUser>,
    path: Option<String>,
    line: Option<i64>,
    original_line: Option<i64>,
    body: Option<String>,
    in_reply_to_id: Option<i64>,
}

impl GitHubClient {
    /// The signed-in GitHub user.
    pub async fn current_user(&self) -> Result<String, CommandError> {
        Ok(self.gh(&["api", "user", "--jq", ".login"]).await?.trim().to_string())
    }

    pub async fn detail(&self, number: i64) -> Result<PRDetail, GitHubError> {
        let number = number.to_string();
        let json = self
            .gh(&["pr", "view", &number, "--json", "number,title,body,headRefName,baseRefName,url,files,statusCheckRollup,reviews"])
            .await?;
        Ok(Self::decode_detail(&json)?)
    }

    /// Inline review comments (top-level ones, newest last), via the REST API since `gh pr view` doesn't include them.
    pub async fn inline_comments(&self, number: i64, slug: &str) -> Result<Vec<InlineComment>, GitHubError> {
        let json = self.gh(&["api", &format!("repos/{slug}/pulls/{number}/comments?per_page=100")]).await?;
        Ok(Self::decode_inline_comments(&json)?)
    }

    /// The whole unified patch, to read any file's diff without checking the branch out.
    pub async fn patch(&self, number: i64) -> Result<String, CommandError> {
        self.gh(&["pr", "diff", &number.to_string()]).await
    }

    // MARK: decoding

    pub fn decode_detail(json: &str) -> serde_json::Result<PRDetail> {
        let r: RawDetail = serde_json::from_str(json)?;
        let failing = r
            .status_check_rollup
            .unwrap_or_default()
            .into_iter()
            .filter_map(|c| {
                let verdict = c.conclusion.or(c.state).unwrap_or_default().to_uppercase();
                let name = c.name.or(c.context)?;
                is_bad_verdict(&verdict).then(|| FailingCheck { name, url: c.details_url.or(c.target_url).filter(|u| !u.is_empty()) })
            })
            .collect();
        // Keep each reviewer's latest word, and only reviews that say something.
        let mut latest = BTreeMap::new();
        for review in r.reviews.unwrap_or_default() {
            let (Some(who), Some(state)) = (review.author.and_then(|a| a.login), review.state) else { continue };
            let body = review.body.unwrap_or_default().trim().to_string();
            latest.insert(who.clone(), ReviewNote { author: who, state, body });
        }
        Ok(PRDetail {
            number: r.number,
            title: r.title,
            body: r.body.unwrap_or_default(),
            head: r.head_ref_name,
            base: r.base_ref_name,
            url: r.url.filter(|u| !u.is_empty()),
            files: r
                .files
                .unwrap_or_default()
                .into_iter()
                .map(|f| PRFileStat { path: f.path, additions: f.additions.unwrap_or(0), deletions: f.deletions.unwrap_or(0) })
                .collect(),
            failing,
            reviews: latest.into_values().filter(|n| !n.body.is_empty() || n.state == "CHANGES_REQUESTED").collect(),
        })
    }

    pub fn decode_inline_comments(json: &str) -> serde_json::Result<Vec<InlineComment>> {
        Ok(serde_json::from_str::<Vec<RawComment>>(json)?
            .into_iter()
            .filter_map(|c| {
                if c.in_reply_to_id.is_some() {
                    return None;
                }
                let (path, body) = (c.path?, c.body.filter(|b| !b.is_empty())?);
                Some(InlineComment {
                    author: c.user.and_then(|u| u.login).unwrap_or_else(|| "someone".into()),
                    path,
                    line: c.line.or(c.original_line),
                    body,
                })
            })
            .collect())
    }
}

/// Packs everything an agent needs to act on an inbox item into one prompt: what's wrong, the evidence, where to start.
pub struct AgentPrompt;

impl AgentPrompt {
    pub fn for_pull_request(pr: &PullRequest, kind: InboxKind, detail: Option<&PRDetail>, comments: &[InlineComment], base: &str) -> String {
        let mut out = vec![
            format!("You're working on pull request #{} \"{}\" (branch `{}` into `{}`).", pr.number, pr.title, pr.head, pr.base),
            String::new(),
            Self::goal(kind, pr, base),
        ];
        let section = |out: &mut Vec<String>, title: &str| out.extend([String::new(), title.to_string()]);

        if let Some(d) = detail.filter(|d| !d.failing.is_empty()) {
            section(&mut out, "Failing checks:");
            for f in &d.failing {
                let url = f.url.as_ref().map(|u| format!(" ({u})")).unwrap_or_default();
                out.push(format!("- {}{url}", f.name));
            }
        }
        if let Some(d) = detail {
            let mut feedback = d.changes_requested();
            if feedback.is_empty() {
                feedback = d.reviews.iter().collect();
            }
            if !feedback.is_empty() {
                section(&mut out, "Review feedback:");
                for r in feedback {
                    let body = if r.body.is_empty() { "(no summary)".to_string() } else { r.body.replace('\n', "\n  ") };
                    out.push(format!("- @{} ({}): {body}", r.author, r.state.to_lowercase().replace('_', " ")));
                }
            }
        }
        if !comments.is_empty() {
            section(&mut out, "Inline comments:");
            for c in comments.iter().take(15) {
                let place = c.line.map_or_else(|| c.path.clone(), |l| format!("{}:{l}", c.path));
                out.push(format!("- {place} @{}: {}", c.author, c.body.replace('\n', " ")));
            }
            if comments.len() > 15 {
                out.push(format!("- …and {} more on the PR.", comments.len() - 15));
            }
        }
        if let Some(d) = detail.filter(|d| !d.files.is_empty()) {
            section(&mut out, "Files, riskiest first:");
            for f in d.risk().iter().take(8).filter(|f| f.category != RiskCategory::Generated) {
                let reasons = if f.reasons.is_empty() { String::new() } else { format!(": {}", f.reasons.join(", ")) };
                out.push(format!("- {} ({}, +{} −{}){reasons}", f.path, f.category.raw_value(), f.additions, f.deletions));
            }
        }
        out.extend([String::new(), Self::rules(kind).to_string()]);
        out.join("\n")
    }

    pub fn for_worktree(name: &str, branch: Option<&str>, unpushed: usize, dirty: &[String], base: &str) -> String {
        let on = branch.map(|b| format!(" (branch `{b}`)")).unwrap_or_default();
        let mut out = vec![format!("Pick up the work in the git worktree `{name}`{on}.")];
        if unpushed > 0 {
            let s = if unpushed == 1 { "" } else { "s" };
            out.push(format!("It has {unpushed} commit{s} that exist only on this machine. Review them, then push the branch."));
        }
        if !dirty.is_empty() {
            out.extend([String::new(), "Uncommitted changes:".to_string()]);
            out.extend(dirty.iter().take(15).map(|d| format!("- {d}")));
            if dirty.len() > 15 {
                out.push(format!("- …and {} more.", dirty.len() - 15));
            }
            out.push("Decide whether they belong in a commit; finish them or say why not.".to_string());
        }
        out.extend([
            String::new(),
            format!("When it's in good shape, push and open a pull request into `{base}`."),
            String::new(),
            Self::rules(InboxKind::UnpushedWork).to_string(),
        ]);
        out.join("\n")
    }

    fn goal(kind: InboxKind, pr: &PullRequest, base: &str) -> String {
        match kind {
            InboxKind::ChangesRequested => {
                "Goal: address the review feedback below. Push the fixes to the same branch and reply on the PR.".into()
            }
            InboxKind::CiFailing => "Goal: make the failing checks pass. Reproduce each failure locally before changing anything.".into(),
            InboxKind::Conflicts => format!("Goal: rebase onto `{}` and resolve the merge conflicts, keeping the intent of both sides.", pr.base),
            InboxKind::NeedsRestack => {
                format!("Goal: its parent PR has merged. Rebase onto `{base}` and retarget this PR so it merges cleanly.")
            }
            InboxKind::ReviewRequested => {
                "Goal: review this PR. Read the riskiest files first, run the tests, and write up concrete findings. Do not push changes.".into()
            }
            InboxKind::ReadyToMerge => {
                "Goal: confirm nothing blocks merging (checks, conflicts, stale base), and summarize what the PR changes.".into()
            }
            InboxKind::UnpushedWork | InboxKind::IdleChanges => "Goal: bring this work to a mergeable state.".into(),
        }
    }

    fn rules(kind: InboxKind) -> &'static str {
        if kind == InboxKind::ReviewRequested {
            "Rules: read-only. Don't modify the branch."
        } else {
            "Rules: work on this branch only, in small commits. Don't force-push. Run the tests before pushing."
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const JSON: &str = r#"{"number":3471,"title":"Send the cap","body":"Body text","headRefName":"sam/dispatch-request-cap","baseRefName":"main",
     "url":"https://github.com/o/r/pull/3471",
     "files":[{"path":"rs/a.rs","additions":10,"deletions":2},{"path":"docs/openapi.json","additions":4,"deletions":0}],
     "statusCheckRollup":[
       {"__typename":"CheckRun","name":"rust-tests","conclusion":"FAILURE","status":"COMPLETED","detailsUrl":"https://github.com/o/r/runs/1"},
       {"__typename":"CheckRun","name":"lint","conclusion":"SUCCESS","status":"COMPLETED","detailsUrl":"https://github.com/o/r/runs/2"},
       {"__typename":"StatusContext","context":"ci/deploy","state":"ERROR","targetUrl":"https://ci.example/9"}],
     "reviews":[
       {"author":{"login":"ann"},"state":"COMMENTED","body":"first pass"},
       {"author":{"login":"ann"},"state":"CHANGES_REQUESTED","body":"Please add a test.\nAnd rename x."},
       {"author":{"login":"bob"},"state":"APPROVED","body":""}]}"#;

    #[test]
    fn decodes_files_failing_checks_and_latest_reviews() {
        let d = GitHubClient::decode_detail(JSON).unwrap();
        assert_eq!(d.number, 3471);
        assert_eq!(d.files.len(), 2);
        // CheckRun and StatusContext both understood
        assert_eq!(d.failing.iter().map(|f| f.name.as_str()).collect::<Vec<_>>(), ["rust-tests", "ci/deploy"]);
        assert_eq!(d.failing[0].url.as_deref(), Some("https://github.com/o/r/runs/1"));
        // ann's latest review replaced her first
        assert_eq!(d.changes_requested().iter().map(|r| r.author.as_str()).collect::<Vec<_>>(), ["ann"]);
        assert!(d.changes_requested()[0].body.contains("add a test"));
        // bob's empty approval carries no content
        assert_eq!(d.reviews.iter().map(|r| r.author.as_str()).collect::<Vec<_>>(), ["ann"]);
        assert_eq!(d.risk()[0].path, "docs/openapi.json");
    }

    #[test]
    fn decodes_inline_comments_skipping_replies() {
        let c = r#"[{"user":{"login":"ann"},"path":"rs/a.rs","line":42,"body":"Why not a match?","in_reply_to_id":null},
         {"user":{"login":"sam"},"path":"rs/a.rs","line":42,"body":"Fixed","in_reply_to_id":123},
         {"user":{"login":"ann"},"path":"rs/b.rs","line":null,"original_line":7,"body":"Stale line","in_reply_to_id":null}]"#;
        let r = GitHubClient::decode_inline_comments(c).unwrap();
        assert_eq!(r.iter().map(|c| c.path.as_str()).collect::<Vec<_>>(), ["rs/a.rs", "rs/b.rs"]);
        assert_eq!(r.iter().map(|c| c.line).collect::<Vec<_>>(), [Some(42), Some(7)]);
    }

    fn prompt(kind: InboxKind, comments: &[InlineComment]) -> String {
        let json = r#"{"number":7,"title":"T","body":"","headRefName":"claude/x","baseRefName":"main","files":[{"path":"db/migrations/1.sql","additions":5,"deletions":0},{"path":"package-lock.json","additions":900,"deletions":800}],
         "statusCheckRollup":[{"name":"rust-tests","conclusion":"FAILURE","detailsUrl":"https://x/1"}],
         "reviews":[{"author":{"login":"ann"},"state":"CHANGES_REQUESTED","body":"Add a test"}]}"#;
        let d = GitHubClient::decode_detail(json).unwrap();
        let pr = PullRequest::new(7, "T", "claude/x", "main", "sam");
        AgentPrompt::for_pull_request(&pr, kind, Some(&d), comments, "origin/main")
    }

    #[test]
    fn changes_requested_prompt_carries_feedback_and_risk_order() {
        let comment = InlineComment { author: "ann".into(), path: "rs/a.rs".into(), line: Some(42), body: "Why not a match?".into() };
        let p = prompt(InboxKind::ChangesRequested, &[comment]);
        assert!(p.contains("pull request #7"));
        assert!(p.contains("Goal: address the review feedback"));
        assert!(p.contains("rust-tests (https://x/1)"));
        assert!(p.contains("@ann (changes requested): Add a test"));
        assert!(p.contains("rs/a.rs:42 @ann: Why not a match?"));
        assert!(p.contains("db/migrations/1.sql"));
        assert!(!p.contains("package-lock.json")); // generated files aren't worth reading
        assert!(p.contains("Don't force-push"));
    }

    #[test]
    fn review_prompt_is_read_only() {
        let p = prompt(InboxKind::ReviewRequested, &[]);
        assert!(p.contains("Goal: review this PR"));
        assert!(p.contains("read-only"));
        assert!(!p.contains("Don't force-push"));
    }

    #[test]
    fn worktree_prompt_lists_unpushed_and_dirty() {
        let p = AgentPrompt::for_worktree("brave-x", Some("claude/brave-x"), 3, &["a.rs".into(), "b.rs".into()], "origin/main");
        assert!(p.contains("`brave-x`"));
        assert!(p.contains("3 commits that exist only on this machine"));
        assert!(p.contains("- a.rs"));
        assert!(p.contains("pull request into `origin/main`"));
    }
}
