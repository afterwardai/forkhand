//! Port of `PRAction.swift`: what you can do to a pull request from its page, as on GitHub. Each is one `gh` command; text goes
//! in on stdin.

use serde::{Deserialize, Serialize};

use crate::github_client::GitHubClient;
use crate::process::{CaptureOptions, CommandError, Shell};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Merge {
    Squash,
    Merge,
    Rebase,
}

impl Merge {
    pub const ALL: [Merge; 3] = [Self::Squash, Self::Merge, Self::Rebase];

    pub fn raw_value(self) -> &'static str {
        match self {
            Self::Squash => "squash",
            Self::Merge => "merge",
            Self::Rebase => "rebase",
        }
    }

    pub fn title(self) -> &'static str {
        match self {
            Self::Squash => "Squash and merge",
            Self::Merge => "Create a merge commit",
            Self::Rebase => "Rebase and merge",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum PRAction {
    Approve(String),
    RequestChanges(String),
    Comment(String),
    Ready,
    Draft,
    Close,
    Reopen,
    /// `method` `None` leaves the choice to the repository, which is what a merge queue needs. `auto` merges once the
    /// requirements are met.
    Merge { method: Option<Merge>, auto: bool },
    UpdateBranch { rebase: bool },
    RequestReview(Vec<String>),
}

fn blank(s: &str) -> bool {
    s.trim().is_empty()
}

impl PRAction {
    pub fn arguments(&self, number: i64) -> Vec<String> {
        let n = number.to_string();
        let mut args: Vec<&str> = vec!["pr"];
        let joined;
        match self {
            Self::Approve(b) => {
                args.extend(["review", &n, "--approve"]);
                if !blank(b) {
                    args.extend(["--body-file", "-"]);
                }
            }
            Self::RequestChanges(_) => args.extend(["review", &n, "--request-changes", "--body-file", "-"]),
            Self::Comment(_) => args.extend(["comment", &n, "--body-file", "-"]),
            Self::Ready => args.extend(["ready", &n]),
            Self::Draft => args.extend(["ready", &n, "--undo"]),
            Self::Close => args.extend(["close", &n]),
            Self::Reopen => args.extend(["reopen", &n]),
            Self::Merge { method, auto } => {
                args.extend(["merge", &n]);
                args.extend(method.map(|m| match m {
                    Merge::Squash => "--squash",
                    Merge::Merge => "--merge",
                    Merge::Rebase => "--rebase",
                }));
                if *auto {
                    args.push("--auto");
                }
            }
            Self::UpdateBranch { rebase } => {
                args.extend(["update-branch", &n]);
                if *rebase {
                    args.push("--rebase");
                }
            }
            Self::RequestReview(who) => {
                joined = who.join(",");
                args.extend(["edit", &n, "--add-reviewer", &joined]);
            }
        }
        args.into_iter().map(String::from).collect()
    }

    pub fn stdin(&self) -> Option<&str> {
        match self {
            Self::Approve(b) => (!blank(b)).then_some(b),
            Self::RequestChanges(b) | Self::Comment(b) => Some(b),
            _ => None,
        }
    }

    /// Request changes and a comment say nothing without text; a reviewer needs a name.
    pub fn valid(&self) -> bool {
        match self {
            Self::RequestChanges(b) | Self::Comment(b) => !blank(b),
            Self::RequestReview(who) => !who.is_empty(),
            _ => true,
        }
    }

    /// Said while it runs.
    pub fn doing(&self) -> &'static str {
        match self {
            Self::Approve(_) => "Approving…",
            Self::RequestChanges(_) => "Requesting changes…",
            Self::Comment(_) => "Commenting…",
            Self::Ready => "Marking ready…",
            Self::Draft => "Converting to draft…",
            Self::Close => "Closing…",
            Self::Reopen => "Reopening…",
            Self::Merge { auto: true, .. } => "Setting it to merge when ready…",
            Self::Merge { .. } => "Merging…",
            Self::UpdateBranch { .. } => "Updating the branch…",
            Self::RequestReview(_) => "Requesting a review…",
        }
    }

    /// Said when it is done.
    pub fn done(&self) -> &'static str {
        match self {
            Self::Approve(_) => "Approved",
            Self::RequestChanges(_) => "Changes requested",
            Self::Comment(_) => "Comment posted",
            Self::Ready => "Ready for review",
            Self::Draft => "Converted to draft",
            Self::Close => "Closed",
            Self::Reopen => "Reopened",
            Self::Merge { auto: true, .. } => "Will merge when ready",
            Self::Merge { .. } => "Merged",
            Self::UpdateBranch { .. } => "Branch updated",
            Self::RequestReview(_) => "Review requested",
        }
    }

    /// Names typed as "ann, @bob  cy" become ["ann", "bob", "cy"].
    pub fn reviewers(text: &str) -> Vec<String> {
        text.split([',', ' ', '\n'])
            .map(|s| s.strip_prefix('@').unwrap_or(s))
            .filter(|s| !s.is_empty())
            .map(String::from)
            .collect()
    }
}

impl GitHubClient {
    pub async fn perform(&self, action: &PRAction, number: i64) -> Result<(), CommandError> {
        let args = action.arguments(number);
        let mut options = CaptureOptions::timeout(90);
        if let Some(text) = action.stdin() {
            options = options.stdin(text);
        }
        let out = Shell::capture("gh", &args, &self.repo_url, options).await;
        let command = format!("gh {}", args[..2].join(" "));
        if out.timed_out {
            return Err(CommandError { command, status: -1, stderr: "GitHub took too long to answer.".into() });
        }
        if out.status != 0 {
            let said = out.stderr.trim();
            let stderr = if said.is_empty() { out.stdout.clone() } else { said.to_string() };
            return Err(CommandError { command, status: out.status, stderr });
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn args(a: PRAction) -> String {
        a.arguments(7).join(" ")
    }

    #[test]
    fn each_action_is_one_gh_command() {
        let s = String::from;
        assert_eq!(args(PRAction::Approve(s(""))), "pr review 7 --approve");
        assert_eq!(PRAction::Approve(s("  ")).stdin(), None);
        assert_eq!(args(PRAction::Approve(s("lgtm"))), "pr review 7 --approve --body-file -");
        assert_eq!(args(PRAction::RequestChanges(s("fix x"))), "pr review 7 --request-changes --body-file -");
        assert_eq!(PRAction::RequestChanges(s("fix x")).stdin(), Some("fix x"));
        assert_eq!(args(PRAction::Comment(s("hi"))), "pr comment 7 --body-file -");
        assert_eq!(args(PRAction::Ready), "pr ready 7");
        assert_eq!(args(PRAction::Draft), "pr ready 7 --undo");
        assert_eq!(args(PRAction::Close), "pr close 7");
        assert_eq!(args(PRAction::Reopen), "pr reopen 7");
        assert_eq!(args(PRAction::UpdateBranch { rebase: true }), "pr update-branch 7 --rebase");
    }

    #[test]
    fn merge_methods_and_the_queue() {
        let merge = |method, auto| args(PRAction::Merge { method, auto });
        assert_eq!(merge(Some(Merge::Squash), false), "pr merge 7 --squash");
        assert_eq!(merge(Some(Merge::Rebase), true), "pr merge 7 --rebase --auto");
        assert_eq!(merge(None, false), "pr merge 7"); // no method: the repository's merge queue decides
    }

    #[test]
    fn empty_text_is_refused_and_reviewers_are_parsed() {
        assert!(!PRAction::RequestChanges(" \n".into()).valid());
        assert!(!PRAction::Comment(String::new()).valid());
        assert!(PRAction::Approve(String::new()).valid());
        assert!(!PRAction::RequestReview(Vec::new()).valid());
        assert_eq!(PRAction::reviewers("ann, @bob  cy"), ["ann", "bob", "cy"]);
        let two = PRAction::RequestReview(vec!["ann".into(), "bob".into()]);
        assert_eq!(args(two), "pr edit 7 --add-reviewer ann,bob");
    }
}
