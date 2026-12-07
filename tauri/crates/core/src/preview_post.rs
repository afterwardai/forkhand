//! Port of `PreviewPost.swift`: puts a screenshot on a pull request. GitHub has no image-upload API for comments, so the image is
//! committed to a branch of its own in the same repository (`forkhand-previews`, no shared history with the code) and the comment
//! embeds it by URL. That URL shows the image to anyone who can see the repository, private or public.

use std::future::Future;

use base64::Engine;
use chrono::{DateTime, Utc};
use serde_json::{json, Value};

use crate::github_client::GitHubClient;
use crate::jobs::{prefix, JobContext};
use crate::process::{CaptureOptions, CommandError, Shell};
use crate::session_analysis::Redactor;
use crate::text::{encode_path, json_int, json_objects, json_str, Object};

pub struct PreviewPublisher;

fn field(response: &str, pointer: &str) -> Option<String> {
    serde_json::from_str::<Value>(response).ok()?.pointer(pointer)?.as_str().map(String::from)
}

fn required(response: &str, command: &str, what: &str) -> Result<String, CommandError> {
    field(response, "/sha").ok_or_else(|| CommandError {
        command: command.into(),
        status: 1,
        stderr: format!("GitHub didn't return a {what} id."),
    })
}

fn args(parts: &[&str]) -> Vec<String> {
    parts.iter().map(|p| p.to_string()).collect()
}

impl PreviewPublisher {
    pub const BRANCH: &'static str = "forkhand-previews";

    pub fn image_url(slug: &str, path: &str) -> String {
        format!("https://github.com/{slug}/blob/{}/{}?raw=true", Self::BRANCH, encode_path(path))
    }

    /// Adds `png` at `path` on the preview branch (creating the branch the first time) and returns where it can be seen.
    ///
    /// `gh` runs `gh` with arguments and optional stdin and returns stdout. It is passed in so the sequence can be tested;
    /// [`GitHubClient::gh_with_stdin`] is the real one.
    pub async fn publish<F, Fut>(png: &[u8], path: &str, slug: &str, message: &str, gh: F) -> Result<String, CommandError>
    where
        F: Fn(Vec<String>, Option<String>) -> Fut,
        Fut: Future<Output = Result<String, CommandError>>,
    {
        let post = |endpoint: &str, method: &str, body: Value| {
            let path = format!("repos/{slug}/git/{endpoint}");
            gh(args(&["api", "-X", method, &path, "--input", "-"]), Some(body.to_string()))
        };
        let content = base64::engine::general_purpose::STANDARD.encode(png);
        let blob = post("blobs", "POST", json!({ "content": content, "encoding": "base64" })).await?;
        let blob = required(&blob, "gh api blobs", "blob")?;

        // Does the branch exist already? A missing ref is an error from gh, not a failure of ours.
        let (mut parent, mut base_tree) = (None, None);
        let reference = format!("repos/{slug}/git/ref/heads/{}", Self::BRANCH);
        if let Ok(response) = gh(args(&["api", &reference]), None).await {
            if let Some(sha) = field(&response, "/object/sha") {
                let commit = format!("repos/{slug}/git/commits/{sha}");
                if let Ok(commit) = gh(args(&["api", &commit]), None).await {
                    base_tree = field(&commit, "/tree/sha");
                }
                parent = Some(sha);
            }
        }

        let mut tree = json!({ "tree": [{ "path": path, "mode": "100644", "type": "blob", "sha": blob }] });
        if let Some(base) = base_tree {
            tree["base_tree"] = json!(base);
        }
        let tree = required(&post("trees", "POST", tree).await?, "gh api trees", "tree")?;

        let parents: Vec<&String> = parent.iter().collect();
        let commit = json!({ "message": message, "tree": tree, "parents": parents });
        let commit = required(&post("commits", "POST", commit).await?, "gh api commits", "commit")?;

        if parent.is_some() {
            let endpoint = format!("refs/heads/{}", Self::BRANCH);
            post(&endpoint, "PATCH", json!({ "sha": commit, "force": false })).await?;
        } else {
            let reference = format!("refs/heads/{}", Self::BRANCH);
            post("refs", "POST", json!({ "ref": reference, "sha": commit })).await?;
        }
        Ok(Self::image_url(slug, path))
    }

    pub fn comment_body(title: &str, text: &str, image: &str) -> String {
        let mut out = vec![format!("### {title}"), String::new()];
        if !text.trim().is_empty() {
            out.extend([text.trim().to_string(), String::new()]);
        }
        out.extend([
            format!("[![{title}]({image})]({image})"),
            String::new(),
            "<sub>Generated from the diff and the repository. It can be wrong: check it before relying on it.</sub>".into(),
        ]);
        Redactor::redact(&out.join("\n"))
    }

    /// The file name for a preview: stable per PR, new for each version.
    pub fn path(pr_number: i64, date: DateTime<Utc>) -> String {
        format!("pr-{pr_number}/preview-{}.png", date.format("%Y%m%d-%H%M%S"))
    }
}

impl GitHubClient {
    /// `gh` with stdin in and stdout out; a failure is a [`CommandError`].
    pub async fn gh_with_stdin(&self, args: Vec<String>, stdin: Option<String>) -> Result<String, CommandError> {
        let mut options = CaptureOptions::timeout(90);
        if let Some(text) = stdin {
            options = options.stdin(text);
        }
        let out = Shell::capture("gh", &args, &self.repo_url, options).await;
        if out.status != 0 {
            let said = out.stderr.trim();
            let stderr = if said.is_empty() { out.stdout.clone() } else { said.to_string() };
            let command = format!("gh {}", args.first().map_or("", String::as_str));
            return Err(CommandError { command, status: out.status, stderr });
        }
        Ok(out.stdout)
    }

    /// Posts a comment and returns its address on GitHub (`gh` prints it).
    pub async fn comment(&self, number: i64, body: &str) -> Result<Option<String>, CommandError> {
        let command = args(&["pr", "comment", &number.to_string(), "--body-file", "-"]);
        let out = self.gh_with_stdin(command, Some(body.into())).await?;
        Ok(out.lines().map(str::trim).rfind(|l| l.starts_with("https://")).map(String::from))
    }

    pub async fn set_body(&self, number: i64, body: &str) -> Result<(), CommandError> {
        let command = args(&["pr", "edit", &number.to_string(), "--body-file", "-"]);
        self.gh_with_stdin(command, Some(body.into())).await.map(drop)
    }

    /// What a job needs to know about a PR: its text, commits and the issues it closes, plus the diff.
    pub async fn job_context(&self, number: i64) -> Result<JobContext, CommandError> {
        let fields = "title,body,baseRefName,headRefName,commits,closingIssuesReferences";
        let json = self.gh(&["pr", "view", &number.to_string(), "--json", fields]).await?;
        let (mut c, issues) = Self::parse_job_context(&json);
        c.number = Some(number);
        for n in issues.into_iter().take(3) {
            let Ok(raw) = self.gh(&["issue", "view", &n.to_string(), "--json", "title,body"]).await else { continue };
            if let Ok(o) = serde_json::from_str::<Object>(&raw) {
                c.linked_issues.push(format!("#{n} {}\n{}", json_str(&o, "title"), prefix(json_str(&o, "body"), 4000)));
            }
        }
        c.diff = self.patch(number).await?;
        Ok(c)
    }

    pub(crate) fn parse_job_context(json: &str) -> (JobContext, Vec<i64>) {
        let mut c = JobContext::default();
        let Ok(o) = serde_json::from_str::<Object>(json) else { return (c, Vec::new()) };
        c.title = json_str(&o, "title").into();
        c.body = json_str(&o, "body").into();
        c.base = json_str(&o, "baseRefName").into();
        c.head = json_str(&o, "headRefName").into();
        c.commits = json_objects(&o, "commits")
            .into_iter()
            .filter_map(|x| x.get("messageHeadline")?.as_str().map(String::from))
            .collect();
        let issues = json_objects(&o, "closingIssuesReferences").into_iter().filter_map(|x| json_int(x, "number")).collect();
        (c, issues)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;

    #[test]
    fn pr_context_is_read_from_gh_json() {
        let json = r##"{"title":"Add cap","body":"Closes #7","baseRefName":"main","headRefName":"sam/cap","commits":[{"messageHeadline":"Add cap"},{"messageHeadline":"Fix test"}],"closingIssuesReferences":[{"number":7},{"number":9}]}"##;
        let (c, issues) = GitHubClient::parse_job_context(json);
        assert_eq!(c.title, "Add cap");
        assert_eq!(c.head, "sam/cap");
        assert_eq!(c.commits, ["Add cap", "Fix test"]);
        assert_eq!(issues, [7, 9]);
        assert!(GitHubClient::parse_job_context("nope").1.is_empty());
    }

    type Call = (String, Option<String>);

    /// Publishes against a fake `gh` and returns the URL and every call made.
    async fn publish(branch_exists: bool) -> (String, Vec<Call>) {
        let calls: Mutex<Vec<Call>> = Mutex::new(Vec::new());
        let url = PreviewPublisher::publish(&[1, 2, 3], "pr-5/preview.png", "o/r", "m", |args, stdin| {
            let joined = args.join(" ");
            calls.lock().unwrap().push((joined.clone(), stdin));
            async move {
                let answer = |s: &str| Ok(s.to_string());
                if joined.contains("git/blobs") {
                    answer(r#"{"sha":"blob1"}"#)
                } else if joined.contains("git/ref/heads/") {
                    if branch_exists {
                        answer(r#"{"object":{"sha":"oldcommit"}}"#)
                    } else {
                        Err(CommandError { command: "gh api".into(), status: 1, stderr: "Not Found (HTTP 404)".into() })
                    }
                } else if joined.contains("git/commits/oldcommit") {
                    answer(r#"{"tree":{"sha":"oldtree"}}"#)
                } else if joined.contains("git/trees") {
                    answer(r#"{"sha":"tree1"}"#)
                } else if joined.contains("git/commits") {
                    answer(r#"{"sha":"commit1"}"#)
                } else {
                    answer("{}")
                }
            }
        })
        .await
        .unwrap();
        (url, calls.into_inner().unwrap())
    }

    fn stdin(calls: &[Call], matching: impl Fn(&str) -> bool) -> &str {
        calls.iter().find(|c| matching(&c.0)).unwrap().1.as_deref().unwrap()
    }

    #[tokio::test]
    async fn first_preview_creates_the_branch_with_no_parent() {
        let (url, calls) = publish(false).await;
        assert_eq!(url, "https://github.com/o/r/blob/forkhand-previews/pr-5/preview.png?raw=true");
        assert!(calls.iter().any(|c| c.0.contains("-X POST repos/o/r/git/refs")));
        assert!(!calls.iter().any(|c| c.0.contains("-X PATCH")));
        assert!(stdin(&calls, |a| a.ends_with("git/commits --input -")).contains("\"parents\":[]"));
        assert!(!stdin(&calls, |a| a.contains("git/trees")).contains("base_tree"));
        // the image goes up as base64, not in an argument
        assert!(calls[0].1.as_deref().unwrap().contains("\"encoding\":\"base64\""));
    }

    #[tokio::test]
    async fn later_previews_add_to_the_branch_and_keep_earlier_ones() {
        let (_, calls) = publish(true).await;
        assert!(calls.iter().any(|c| c.0.contains("-X PATCH repos/o/r/git/refs/heads/forkhand-previews")));
        assert!(!calls.iter().any(|c| c.0.contains("-X POST repos/o/r/git/refs")));
        assert!(stdin(&calls, |a| a.contains("git/trees")).contains("\"base_tree\":\"oldtree\""));
        assert!(stdin(&calls, |a| a.ends_with("git/commits --input -")).contains("\"parents\":[\"oldcommit\"]"));
        assert!(stdin(&calls, |a| a.contains("PATCH")).contains("\"force\":false")); // never rewrites history
    }

    #[test]
    fn comment_and_path() {
        let image = PreviewPublisher::image_url("o/r", "pr-5/preview-1.png");
        let body = PreviewPublisher::comment_body("PR preview", "A summary.", &image);
        assert!(body.starts_with("### PR preview\n\nA summary."));
        assert!(body.contains(&format!("![PR preview]({image})")));
        assert!(body.contains("can be wrong"));
        let date = DateTime::from_timestamp(1_700_000_000, 0).unwrap();
        assert_eq!(PreviewPublisher::path(7, date), "pr-7/preview-20231114-221320.png");
        assert_eq!(
            PreviewPublisher::image_url("o/r", "pr 1/a b.png"),
            "https://github.com/o/r/blob/forkhand-previews/pr%201/a%20b.png?raw=true"
        );
    }
}
