//! Port of `PRCommits.swift`: a pull request's commits, its review threads, and which pull request a commit belongs to.

use std::collections::{HashMap, HashSet};

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};

use crate::github_client::GitHubClient;
use crate::process::{CaptureOptions, CommandError, Shell};
use crate::session_analysis::Redactor;
use crate::text::{iso_date, json_objects, json_str, Object};

/// One commit of a pull request.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PRCommit {
    pub oid: String,
    pub headline: String,
    pub body: String,
    pub authors: Vec<String>,
    pub date: Option<DateTime<Utc>>,
}

impl PRCommit {
    pub fn short(&self) -> &str {
        crate::jobs::prefix(&self.oid, 7)
    }
}

impl GitHubClient {
    pub fn decode_commits(json: &str) -> Vec<PRCommit> {
        let Ok(root) = serde_json::from_str::<Object>(json) else { return Vec::new() };
        json_objects(&root, "commits")
            .into_iter()
            .filter_map(|c| {
                let oid = c.get("oid")?.as_str()?.to_string();
                let authors = json_objects(c, "authors")
                    .into_iter()
                    .filter_map(|a| {
                        let login = Some(json_str(a, "login")).filter(|l| !l.is_empty());
                        login.or_else(|| a.get("name")?.as_str()).map(String::from)
                    })
                    .collect();
                Some(PRCommit {
                    oid,
                    headline: json_str(c, "messageHeadline").to_string(),
                    body: json_str(c, "messageBody").trim().to_string(),
                    authors,
                    date: iso_date(json_str(c, "authoredDate")),
                })
            })
            .collect()
    }

    pub async fn commits(&self, number: i64) -> Result<Vec<PRCommit>, CommandError> {
        let json = self.gh(&["pr", "view", &number.to_string(), "--json", "commits"]).await?;
        Ok(Self::decode_commits(&json))
    }

    /// One commit's diff, read from GitHub so the commit needn't be fetched.
    pub async fn commit_diff(&self, sha: &str, slug: &str) -> Result<String, CommandError> {
        let path = format!("repos/{slug}/commits/{sha}");
        self.gh(&["api", &path, "-H", "Accept: application/vnd.github.diff"]).await
    }

    /// Marks a review thread resolved on GitHub.
    pub async fn resolve_thread(&self, id: &str) -> Result<(), CommandError> {
        let query = "mutation($id:ID!){resolveReviewThread(input:{threadId:$id}){thread{isResolved}}}";
        self.gql(query, &[("id", id)], None).await.map(drop)
    }

    /// Replies in a review thread.
    pub async fn reply_to_thread(&self, id: &str, body: &str) -> Result<(), CommandError> {
        let query = "mutation($id:ID!,$body:String!){addPullRequestReviewThreadReply(input:{pullRequestReviewThreadId:$id,body:$body}){comment{url}}}";
        self.gql(query, &[("id", id)], Some(("body", &Redactor::redact(body)))).await.map(drop)
    }

    /// `text` is a variable sent on stdin, so a long body never goes through an argument.
    async fn gql(&self, query: &str, vars: &[(&str, &str)], text: Option<(&str, &str)>) -> Result<String, CommandError> {
        let mut args = vec!["api".to_string(), "graphql".into(), "-f".into(), format!("query={query}")];
        for (k, v) in vars {
            args.extend(["-f".into(), format!("{k}={v}")]);
        }
        let mut options = CaptureOptions::timeout(60);
        if let Some((key, value)) = text {
            args.extend(["-F".into(), format!("{key}=@-")]);
            options = options.stdin(value);
        }
        let out = Shell::capture("gh", &args, &self.repo_url, options).await;
        if out.status != 0 || out.stdout.contains("\"errors\"") {
            let said = if out.stderr.is_empty() { &out.stdout } else { &out.stderr };
            return Err(CommandError { command: "gh api graphql".into(), status: out.status, stderr: said.trim().to_string() });
        }
        Ok(out.stdout)
    }
}

/// Which open pull request a commit belongs to, so History can show the pull request beside it.
pub struct PRForCommit;

impl PRForCommit {
    /// By the pull request's own commit list when it has been read, by a branch on the commit that is the pull request's head,
    /// or by the "(#12)" a squash merge leaves at the end of the subject. `prs` is (number, head branch).
    pub fn number(
        hash: &str,
        subject: &str,
        refs: &[&str],
        prs: &[(i64, &str)],
        commits: &HashMap<i64, Vec<String>>,
    ) -> Option<i64> {
        if let Some((n, _)) = prs.iter().find(|(n, _)| commits.get(n).is_some_and(|c| c.iter().any(|h| h == hash))) {
            return Some(*n);
        }
        let names: HashSet<&str> =
            refs.iter().map(|r| r.strip_prefix("origin/").filter(|rest| !rest.is_empty()).unwrap_or(r)).collect();
        if let Some((n, _)) = prs.iter().find(|(_, head)| names.contains(head)) {
            return Some(*n);
        }
        let n: i64 = subject.strip_suffix(')')?.rsplit_once("(#")?.1.parse().ok()?;
        prs.iter().any(|(number, _)| *number == n).then_some(n)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn decodes_pull_request_commits() {
        let json = r#"{"commits":[{"oid":"e483b9337aaa","messageHeadline":"fix: x","messageBody":"why\n","authoredDate":"2026-11-20T10:00:00Z","authors":[{"login":"ann","name":"Ann"}]},{"oid":"abc1234ffff","messageHeadline":"feat: y","messageBody":"","authoredDate":"bad","authors":[{"login":"","name":"Bob"}]},{"nope":1}]}"#;
        let cs = GitHubClient::decode_commits(json);
        assert_eq!(cs.iter().map(PRCommit::short).collect::<Vec<_>>(), ["e483b93", "abc1234"]);
        assert_eq!(cs[0].authors, ["ann"]);
        assert_eq!(cs[1].authors, ["Bob"]);
        assert!(cs[0].date.is_some() && cs[1].date.is_none());
        assert_eq!(cs[0].body, "why");
        assert!(GitHubClient::decode_commits("[]").is_empty());
    }

    #[test]
    fn a_commit_finds_its_pull_request() {
        let prs = [(7, "feat/a"), (9, "fix/b")];
        let find = |hash: &str, subject: &str, refs: &[&str]| PRForCommit::number(hash, subject, refs, &prs, &HashMap::new());
        assert_eq!(find("aaa", "work", &["origin/feat/a"]), Some(7)); // the head branch, as the remote names it
        assert_eq!(find("aaa", "work", &["fix/b"]), Some(9));
        // an older commit of the pull request, once its commits are read
        let commits = HashMap::from([(9, vec!["bbb".to_string(), "ccc".to_string()])]);
        assert_eq!(PRForCommit::number("bbb", "earlier work", &[], &prs, &commits), Some(9));
        assert_eq!(find("ddd", "fix the thing (#7)", &[]), Some(7));
        assert_eq!(find("ddd", "fix the thing (#8)", &[]), None); // a pull request that isn't open here
        assert_eq!(find("eee", "work", &["main"]), None);
    }
}
