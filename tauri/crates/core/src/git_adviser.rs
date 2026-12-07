//! Port of `GitAdviser.swift`: turns git's own error text into a plain explanation. Patterns come from real git 2.50 output.

use regex::Regex;
use serde::Serialize;

use crate::text::last_path_component;

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct GitAdvice {
    /// Plain-language explanation of what happened and what to do.
    pub summary: String,
    /// Commands to run, in order, when there is a concrete recovery. Shown to the user, never run by the app.
    pub commands: Vec<String>,
    /// A worktree the user can open to resolve the problem.
    pub worktree_path: Option<String>,
}

impl GitAdvice {
    fn new(summary: impl Into<String>, commands: &[&str], worktree_path: Option<String>) -> Self {
        Self { summary: summary.into(), commands: commands.iter().map(|c| c.to_string()).collect(), worktree_path }
    }
}

fn group(pattern: &str, text: &str) -> Option<String> {
    Regex::new(pattern).expect("fixed pattern").captures(text).map(|c| c[1].to_string())
}

pub struct GitAdviser;

impl GitAdviser {
    pub fn advise(output: &str) -> Option<GitAdvice> {
        // A fetch tried to write into a branch that is checked out. `git pull` would have moved the branch
        // and then failed; a plain fetch refuses up front and names the worktree.
        if let Some(branch) = group(r"refusing to fetch into branch '([^']+)'", output) {
            let name = branch.replace("refs/heads/", "");
            let path = group(r"checked out at '([^']+)'", output);
            let place = path
                .as_ref()
                .map(|p| format!(" in the worktree “{}”", last_path_component(p)))
                .unwrap_or_default();
            let summary = format!(
                "Something is configured to fetch straight into {name}, which is checked out{place}, so git won't update it. \
                 This is usually a refspec like +refs/heads/{name}:refs/heads/{name} under remote.origin.fetch, or a script running \
                 `git fetch origin {name}:{name}`. Pull only needs the default +refs/heads/*:refs/remotes/origin/* refspec. \
                 If your repository uses per-worktree config, check that as well."
            );
            let commands =
                ["git config --show-origin --get-all remote.origin.fetch", "git config --worktree --get-all remote.origin.fetch"];
            return Some(GitAdvice::new(summary, &commands, path));
        }

        // The failure that `git pull` produced: branch ref already moved, working tree could not follow.
        if output.contains("Cannot fast-forward your working tree") {
            let old = group(r"git diff ([0-9a-f]{7,40})", output).unwrap_or_else(|| "<old commit>".into());
            return Some(GitAdvice::new(
                "Git moved your branch to the new commit, but couldn't update your files because of local changes. \
                 Your files are now out of sync with the branch, so they can look reverted. \
                 Save your edits as a patch, reset, then re-apply them.",
                &[&format!("git diff {old} > ~/recover.patch"), "git reset --hard", "git apply ~/recover.patch"],
                None,
            ));
        }

        if let Some(path) = group(r"(?:already checked out at|already used by worktree at) '([^']+)'", output) {
            let summary = format!(
                "That branch is already checked out in the worktree “{}”. A branch can only be open in one worktree at a time. \
                 Open that worktree to work on the branch, or check out a different branch here.",
                last_path_component(&path)
            );
            return Some(GitAdvice::new(summary, &[], Some(path)));
        }

        if output.contains("would be overwritten by merge") || output.contains("would be overwritten by checkout") {
            return Some(GitAdvice::new(
                "You have local changes to files that this update also changes. Commit or stash them, then try again.",
                &["git stash"],
                None,
            ));
        }

        if output.contains("Not possible to fast-forward") {
            return Some(GitAdvice::new(
                "Your branch and its remote branch have diverged, so it can't simply move forward. \
                 This app only fast-forwards; combine the two histories with a rebase or a merge.",
                &["git pull --rebase"],
                None,
            ));
        }

        if output.contains("no upstream configured") || output.contains("no tracking information") {
            return Some(GitAdvice::new(
                "This branch isn't linked to a remote branch yet. Push it first to publish it, then pull and push will work.",
                &["git push --set-upstream origin HEAD"],
                None,
            ));
        }
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn summary(output: &str) -> String {
        GitAdviser::advise(output).unwrap().summary
    }

    #[test]
    fn refusing_to_fetch_into_checked_out_branch() {
        let a = GitAdviser::advise("fatal: refusing to fetch into branch 'refs/heads/main' checked out at '/work/liquid'").unwrap();
        assert_eq!(a.worktree_path.as_deref(), Some("/work/liquid"));
        assert!(a.summary.contains("main"));
        assert!(a.summary.contains("“liquid”"));
        assert_eq!(a.commands.len(), 2);
    }

    #[test]
    fn cannot_fast_forward_working_tree_extracts_old_commit() {
        let msg = "git pull --ff-only failed (128): warning: fetch updated the current branch head.\n\
                   fast-forwarding your working tree from\ncommit 0cd373a5b317cf253356bd1680e43056e085ab1f.\n\
                   fatal: Cannot fast-forward your working tree.\nAfter making sure that you saved anything precious from\n\
                   $ git diff 0cd373a5b317cf253356bd1680e43056e085ab1f\noutput, run\n$ git reset --hard\nto recover.";
        let a = GitAdviser::advise(msg).unwrap();
        assert_eq!(a.commands[0], "git diff 0cd373a5b317cf253356bd1680e43056e085ab1f > ~/recover.patch");
        assert_eq!(a.commands.len(), 3);
        assert_eq!(a.worktree_path, None);
    }

    #[test]
    fn branch_already_used_by_worktree() {
        let a = GitAdviser::advise("fatal: 'other' is already used by worktree at '/work/liquid-wt'").unwrap();
        assert_eq!(a.worktree_path.as_deref(), Some("/work/liquid-wt"));
        let b = GitAdviser::advise("fatal: 'main' is already checked out at '/work/liquid'").unwrap();
        assert_eq!(b.worktree_path.as_deref(), Some("/work/liquid"));
    }

    #[test]
    fn diverged_and_no_upstream_and_dirty() {
        assert!(summary("fatal: Not possible to fast-forward, aborting.").contains("diverged"));
        assert!(summary("fatal: no upstream configured for branch 'lone'").contains("isn't linked"));
        assert!(summary("error: Your local changes to the following files would be overwritten by merge:").contains("stash"));
    }

    #[test]
    fn unknown_error_gives_no_advice() {
        assert_eq!(GitAdviser::advise("fatal: unable to access 'https://x': Could not resolve host"), None);
    }
}
