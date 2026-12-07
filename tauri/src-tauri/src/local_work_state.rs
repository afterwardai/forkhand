//! What this computer has for a pull request that GitHub doesn't (`LocalWorkState.swift`).

use std::{path::Path, sync::Arc};

use forkhand_core::{
    jobs_write::JobWorktree,
    local_work::LocalWorkScan,
    process::{CaptureOptions, CommandError, Shell},
};

use crate::{
    app::{App, Slice, ToastKind},
    app_state::pr_number,
};

fn git_message(error: &CommandError) -> String {
    error.stderr.trim().chars().take(220).collect()
}

impl App {
    pub async fn load_local_work(&self) {
        let Some((epoch, repo)) = self.current() else { return };
        let heads: Vec<String> = self.read(|s| s.r.pull_requests.iter().map(|p| p.head.clone()).collect());
        let found = LocalWorkScan::scan(&repo.url, &heads).await;
        self.with_repo(epoch, |s| {
            s.r.local_work = found;
            s.mark(Slice::Prs);
        });
    }

    /// Marks a pull request busy; `None` when it already is.
    pub fn claim_pr(&self, number: i64, doing: &str) -> bool {
        self.with(|s| {
            if s.r.pr_action_busy.contains_key(&number) {
                return false;
            }
            s.r.pr_action_busy.insert(number, doing.to_string());
            s.mark(Slice::Prs);
            true
        })
    }

    pub fn release_pr(&self, epoch: u64, number: i64) {
        self.with_repo(epoch, |s| {
            s.r.pr_action_busy.remove(&number);
            s.mark(Slice::Prs);
        });
    }

    /// Commits everything changed in the pull request's worktree, and pushes too when asked.
    pub async fn commit_local(self: &Arc<Self>, number: i64, message: String, push: bool) {
        let Some((epoch, _)) = self.current() else { return };
        let found = self.read(|s| {
            let pr = s.r.pull_request(number)?;
            Some((s.r.local_work.get(&pr.head)?.path.clone()?, pr.title.clone()))
        });
        let Some((path, title)) = found else { return };
        if !self.claim_pr(number, "Committing…") {
            return;
        }
        match JobWorktree::commit(Path::new(&path), &message).await {
            Ok(()) => {
                self.with(|s| s.toast(ToastKind::Success, "Committed", format!("{} {title}", pr_number(number))));
                self.load_local_work().await;
                self.release_pr(epoch, number);
                if push {
                    self.push_local(number).await;
                }
            }
            Err(e) => {
                self.with(|s| s.toast(ToastKind::Error, "Git didn't commit that", git_message(&e)));
                self.release_pr(epoch, number);
            }
        }
    }

    /// A plain push of the branch to origin. Git refuses it if the branch moved on GitHub; nothing is forced.
    pub async fn push_local(self: &Arc<Self>, number: i64) {
        let Some((epoch, repo)) = self.current() else { return };
        let Some((head, title)) = self.read(|s| s.r.pull_request(number).map(|p| (p.head.clone(), p.title.clone()))) else { return };
        if !self.claim_pr(number, "Pushing…") {
            return;
        }
        let spec = format!("refs/heads/{head}:refs/heads/{head}");
        match Shell::run("git", &["push", "origin", &spec], &repo.url).await {
            Ok(_) => {
                // So the count of commits not pushed is right again.
                Shell::capture("git", &["fetch", "origin", &head], &repo.url, CaptureOptions::timeout(60)).await;
                self.with(|s| s.toast(ToastKind::Success, "Pushed", format!("{} {title}", pr_number(number))));
                self.load_local_work().await;
                self.load_pull_requests().await;
            }
            Err(e) => self.with(|s| s.toast(ToastKind::Error, "Git didn't push that", git_message(&e))),
        }
        self.release_pr(epoch, number);
    }
}
