//! Port of `PRLink.swift`: a pull request named by text someone pasted: a GitHub link (any tab: /changes, /files, /commits),
//! `owner/repo#123`, `#123` or just `123`.

use serde::Serialize;

use crate::github_client::{GitHubClient, GitHubError};
use crate::process::CommandError;
use crate::pull_request::PullRequest;

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PRLink {
    /// "owner/repo", when the text said which repository.
    pub slug: Option<String>,
    pub number: i64,
    pub is_url: bool,
}

fn positive(s: &str) -> Option<i64> {
    s.parse().ok().filter(|n| *n > 0)
}

pub struct PRLinkParser;

impl PRLinkParser {
    pub fn parse(text: &str) -> Option<PRLink> {
        let t = text.trim();
        if t.is_empty() || t.chars().count() >= 400 || t.contains(' ') {
            return None;
        }
        // https://github.com/owner/repo/pull/3003/changes?w=1#diff-abc
        // Lowercasing ASCII keeps every byte offset.
        if let Some(at) = t.to_ascii_lowercase().find("github.com/") {
            let rest = &t[at + "github.com/".len()..];
            let parts: Vec<&str> = rest.split(['/', '?', '#']).filter(|p| !p.is_empty()).collect();
            return match parts[..] {
                [owner, repo, "pull", n, ..] => {
                    positive(n).map(|number| PRLink { slug: Some(format!("{owner}/{repo}")), number, is_url: true })
                }
                _ => None,
            };
        }
        // owner/repo#123
        if let Some((repo, n)) = t.split_once('#').filter(|(repo, _)| !repo.is_empty()) {
            let two = repo.split('/').filter(|p| !p.is_empty()).count() == 2;
            return positive(n).filter(|_| two).map(|number| PRLink { slug: Some(repo.into()), number, is_url: false });
        }
        // #123 or 123
        let digits = t.strip_prefix('#').unwrap_or(t);
        positive(digits)
            .filter(|_| digits.chars().all(|c| c.is_ascii_digit()))
            .map(|number| PRLink { slug: None, number, is_url: false })
    }
}

impl GitHubClient {
    /// One pull request in any state, for a link to something the open list doesn't hold (merged, closed, or just not loaded
    /// yet).
    pub async fn pull_request(&self, number: i64) -> Result<PullRequest, GitHubError> {
        let fields = "number,title,headRefName,baseRefName,author,isDraft,reviewDecision,reviewRequests,url,additions,deletions,updatedAt,statusCheckRollup,mergeable";
        let json = self.gh(&["pr", "view", &number.to_string(), "--json", fields]).await?;
        Self::decode(&format!("[{json}]"))?.into_iter().next().ok_or_else(|| {
            let stderr = format!("Pull request #{number} wasn't found.");
            CommandError { command: "gh pr view".into(), status: 1, stderr }.into()
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn link(slug: Option<&str>, number: i64, is_url: bool) -> Option<PRLink> {
        Some(PRLink { slug: slug.map(String::from), number, is_url })
    }

    #[test]
    fn urls() {
        let p = PRLinkParser::parse;
        assert_eq!(p("https://github.com/architect-xyz/liquid/pull/3003/changes"), link(Some("architect-xyz/liquid"), 3003, true));
        assert_eq!(p("  https://github.com/o/r/pull/12/files?w=1#diff-abc  ").unwrap().number, 12);
        assert_eq!(p("github.com/o/r/pull/7/commits/abc").unwrap().slug.as_deref(), Some("o/r"));
        assert_eq!(p("https://github.com/o/r/issues/12"), None);
        assert_eq!(p("https://github.com/o/r"), None);
    }

    #[test]
    fn short_forms() {
        let p = PRLinkParser::parse;
        assert_eq!(p("#3003"), link(None, 3003, false));
        assert_eq!(p("3003").unwrap().number, 3003);
        assert_eq!(p("o/r#44"), link(Some("o/r"), 44, false));
        for no in ["0", "review", "fix the bug #3", ""] {
            assert_eq!(p(no), None, "{no}");
        }
    }
}
