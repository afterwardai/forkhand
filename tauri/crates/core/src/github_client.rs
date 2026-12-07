//! Port of `GitHubClient.swift`: fetches PRs through the `gh` CLI, which reuses the user's existing GitHub auth.
//! Other modules add methods with their own `impl GitHubClient` blocks, built on [`GitHubClient::gh`].

use std::collections::HashMap;
use std::path::PathBuf;
use std::time::Duration;

use chrono::{DateTime, Utc};
use serde::Deserialize;

use crate::process::{CommandError, Shell};
use crate::pull_request::{Checks, Mergeable, PullRequest, Review};

#[derive(Debug, thiserror::Error)]
pub enum GitHubError {
    #[error(transparent)]
    Command(#[from] CommandError),
    #[error("gh printed something unexpected: {0}")]
    Decode(#[from] serde_json::Error),
}

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct MergedPR {
    pub number: i64,
    /// The branch tip when the PR merged.
    pub head_oid: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct HeadPR {
    pub number: i64,
    /// OPEN, CLOSED or MERGED.
    pub state: String,
    pub head_oid: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct GitHubClient {
    pub repo_url: PathBuf,
}

impl GitHubClient {
    pub fn new(repo_url: impl Into<PathBuf>) -> Self {
        Self { repo_url: repo_url.into() }
    }

    /// Runs `gh` in this repository.
    pub async fn gh<S: AsRef<str>>(&self, args: &[S]) -> Result<String, CommandError> {
        Shell::run("gh", args, &self.repo_url).await
    }

    /// `include_checks: false` skips `statusCheckRollup`, the costliest GraphQL field, which times out (HTTP 504) on repos with many
    /// PRs. Transient 5xx errors are retried once. The Swift defaults are `limit` 100 with checks.
    pub async fn open_pull_requests(&self, limit: usize, include_checks: bool) -> Result<Vec<PullRequest>, GitHubError> {
        let mut fields = String::from(
            "number,title,headRefName,baseRefName,author,isDraft,reviewDecision,reviewRequests,url,additions,deletions,updatedAt",
        );
        if include_checks {
            fields.push_str(",statusCheckRollup,mergeable");
        }
        let limit = limit.to_string();
        let args = ["pr", "list", "--state", "open", "--limit", &limit, "--json", &fields];
        let json = match self.gh(&args).await {
            Err(e) if e.stderr.contains("HTTP 5") => {
                tokio::time::sleep(Duration::from_secs(1)).await;
                self.gh(&args).await?
            }
            other => other?,
        };
        Ok(Self::decode(&json)?)
    }

    /// Recently merged PRs by head branch. Squash merges leave the branch's commits unreachable from the base, so this is how a
    /// worktree whose work landed is recognised. The head commit lets a reused branch name be told apart from the work that was
    /// actually merged. The Swift default for `limit` is 400.
    pub async fn merged_branches(&self, limit: usize) -> Result<HashMap<String, MergedPR>, GitHubError> {
        let limit = limit.to_string();
        let json = self.gh(&["pr", "list", "--state", "merged", "--limit", &limit, "--json", "number,headRefName,headRefOid"]).await?;
        Ok(Self::decode_merged(&json)?)
    }

    fn decode_merged(json: &str) -> serde_json::Result<HashMap<String, MergedPR>> {
        let mut map: HashMap<String, MergedPR> = HashMap::new();
        for row in serde_json::from_str::<Vec<HeadRow>>(json)? {
            let newer = map.get(&row.head_ref_name).is_none_or(|old| row.number >= old.number);
            if newer {
                map.insert(row.head_ref_name, MergedPR { number: row.number, head_oid: row.head_ref_oid });
            }
        }
        Ok(map)
    }

    /// Every PR (any state) opened from one branch. Used to settle worktrees whose remote branch was deleted.
    pub async fn pull_requests_for_head(&self, branch: &str) -> Result<Vec<HeadPR>, GitHubError> {
        let json = self
            .gh(&["pr", "list", "--head", branch, "--state", "all", "--limit", "8", "--json", "number,state,headRefOid"])
            .await?;
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Row {
            number: i64,
            state: String,
            head_ref_oid: String,
        }
        Ok(serde_json::from_str::<Vec<Row>>(&json)?
            .into_iter()
            .map(|r| HeadPR { number: r.number, state: r.state, head_oid: r.head_ref_oid })
            .collect())
    }

    /// "owner/repo" from an origin URL (https or ssh), or `None` if it isn't a GitHub remote.
    pub fn slug_from_remote(url: &str) -> Option<String> {
        let rest = ["https://github.com/", "http://github.com/", "git@github.com:", "ssh://git@github.com/", "git://github.com/"]
            .iter()
            .find_map(|prefix| url.trim().strip_prefix(prefix))?;
        let rest = rest.strip_suffix(".git").unwrap_or(rest);
        let parts: Vec<&str> = rest.split('/').filter(|p| !p.is_empty()).collect();
        (parts.len() == 2).then(|| parts.join("/"))
    }

    // MARK: Decoding (lenient: gh's shapes vary by field and version)

    pub fn decode(json: &str) -> serde_json::Result<Vec<PullRequest>> {
        let raws: Vec<Raw> = serde_json::from_str(json)?;
        Ok(raws
            .into_iter()
            .map(|r| PullRequest {
                number: r.number,
                title: r.title,
                head: r.head_ref_name,
                base: r.base_ref_name,
                author: r.author.and_then(|a| a.login).unwrap_or_else(|| "unknown".into()),
                is_draft: r.is_draft.unwrap_or(false),
                review: Self::review(r.review_decision.as_deref()),
                checks: Self::checks(&r.status_check_rollup.unwrap_or_default()),
                reviewers: r.review_requests.unwrap_or_default().into_iter().filter_map(|q| q.login.or(q.slug).or(q.name)).collect(),
                url: r.url.filter(|u| !u.is_empty()),
                additions: r.additions.unwrap_or(0),
                deletions: r.deletions.unwrap_or(0),
                updated_at: r
                    .updated_at
                    .and_then(|d| DateTime::parse_from_rfc3339(&d).ok())
                    .map(|d| d.with_timezone(&Utc)),
                mergeable: match r.mergeable.unwrap_or_default().to_lowercase().as_str() {
                    "mergeable" => Mergeable::Mergeable,
                    "conflicting" => Mergeable::Conflicting,
                    _ => Mergeable::Unknown,
                },
            })
            .collect())
    }

    fn review(decision: Option<&str>) -> Review {
        match decision {
            Some("APPROVED") => Review::Approved,
            Some("CHANGES_REQUESTED") => Review::ChangesRequested,
            Some("REVIEW_REQUIRED") => Review::Required,
            _ => Review::None,
        }
    }

    fn checks(checks: &[RawCheck]) -> Checks {
        if checks.is_empty() {
            return Checks::None;
        }
        let mut pending = false;
        for c in checks {
            let verdict = c.conclusion.as_deref().or(c.state.as_deref()).unwrap_or("").to_uppercase();
            if is_bad_verdict(&verdict) {
                return Checks::Failing;
            }
            if verdict.is_empty() || verdict == "PENDING" || verdict == "EXPECTED" {
                pending = true;
            }
            if let Some(status) = &c.status {
                if status.to_uppercase() != "COMPLETED" && c.conclusion.as_deref().unwrap_or("").is_empty() {
                    pending = true;
                }
            }
        }
        if pending {
            Checks::Pending
        } else {
            Checks::Passing
        }
    }
}

pub(crate) fn is_bad_verdict(verdict: &str) -> bool {
    ["FAILURE", "ERROR", "TIMED_OUT", "CANCELLED", "STARTUP_FAILURE", "ACTION_REQUIRED"].contains(&verdict)
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct HeadRow {
    number: i64,
    head_ref_name: String,
    head_ref_oid: String,
}

#[derive(Deserialize)]
struct RawAuthor {
    login: Option<String>,
}

#[derive(Deserialize)]
struct RawRequest {
    login: Option<String>,
    slug: Option<String>,
    name: Option<String>,
}

#[derive(Deserialize)]
struct RawCheck {
    status: Option<String>,
    conclusion: Option<String>,
    state: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Raw {
    number: i64,
    title: String,
    head_ref_name: String,
    base_ref_name: String,
    author: Option<RawAuthor>,
    is_draft: Option<bool>,
    review_decision: Option<String>,
    review_requests: Option<Vec<RawRequest>>,
    url: Option<String>,
    additions: Option<i64>,
    deletions: Option<i64>,
    updated_at: Option<String>,
    status_check_rollup: Option<Vec<RawCheck>>,
    mergeable: Option<String>,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn decodes_gh_json() {
        let json = r#"[{"number":5,"title":"T","headRefName":"h","baseRefName":"main","author":{"login":"ann"},
          "isDraft":false,"reviewDecision":"APPROVED","reviewRequests":[{"login":"bob"},{"slug":"core"}],
          "url":"https://github.com/o/r/pull/5","additions":3,"deletions":1,"updatedAt":"2026-01-01T00:00:00Z",
          "statusCheckRollup":[{"status":"COMPLETED","conclusion":"SUCCESS"},{"state":"FAILURE"}]}]"#;
        let prs = GitHubClient::decode(json).unwrap();
        assert_eq!(prs[0].author, "ann");
        assert_eq!(prs[0].review, Review::Approved);
        assert_eq!(prs[0].reviewers, ["bob", "core"]);
        assert_eq!(prs[0].checks, Checks::Failing);
        assert!(prs[0].updated_at.is_some());
    }

    #[test]
    fn unfinished_checks_are_pending_and_finished_ones_pass() {
        let pr = |rollup: &str| {
            let json = format!(r#"[{{"number":1,"title":"t","headRefName":"h","baseRefName":"b","statusCheckRollup":{rollup},"mergeable":"CONFLICTING"}}]"#);
            GitHubClient::decode(&json).unwrap().remove(0)
        };
        assert_eq!(pr(r#"[{"status":"IN_PROGRESS","conclusion":""}]"#).checks, Checks::Pending);
        assert_eq!(pr(r#"[{"state":"SUCCESS"}]"#).checks, Checks::Passing);
        assert_eq!(pr("[]").checks, Checks::None);
        assert_eq!(pr("null").mergeable, Mergeable::Conflicting);
        assert_eq!(pr("null").author, "unknown");
    }

    #[test]
    fn a_reused_branch_name_keeps_the_newest_merge() {
        let m = GitHubClient::decode_merged(
            r#"[{"number":9,"headRefName":"x","headRefOid":"b"},{"number":3,"headRefName":"x","headRefOid":"a"}]"#,
        )
        .unwrap();
        assert_eq!(m["x"], MergedPR { number: 9, head_oid: "b".into() });
    }

    #[test]
    fn slug_from_remote_urls() {
        let slug = GitHubClient::slug_from_remote;
        assert_eq!(slug("https://github.com/architect-xyz/liquid.git\n").as_deref(), Some("architect-xyz/liquid"));
        assert_eq!(slug("git@github.com:architect-xyz/liquid.git").as_deref(), Some("architect-xyz/liquid"));
        assert_eq!(slug("ssh://git@github.com/o/r").as_deref(), Some("o/r"));
        assert_eq!(slug("https://gitlab.com/o/r.git"), None);
        assert_eq!(slug("https://github.com/onlyowner"), None);
    }
}
