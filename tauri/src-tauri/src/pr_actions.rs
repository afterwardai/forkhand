//! Doing things to a pull request on GitHub (`PRActions.swift`), the push preview (`PushPreviewView.swift`) and starting agents
//! from a preview (`StartPreview.swift`).

use std::sync::Arc;

use forkhand_core::{github_client::GitHubClient, jobs::JobKind, pr_action::PRAction};

use crate::{
    app::{App, Slice, State, Toast, ToastKind},
    app_state::{pr_number, GitAction, Done},
    run_jobs::RunRequest,
};

impl App {
    /// Does one thing to a pull request, says how it went, and reads the pull request again.
    pub async fn perform_pr_action(self: &Arc<Self>, number: i64, action: PRAction) {
        let Some((epoch, repo)) = self.current() else { return };
        let Some(pr) = self.read(|s| s.r.pull_request(number).cloned()) else { return };
        if !action.valid() || !self.claim_pr(number, action.doing()) {
            return;
        }
        match GitHubClient::new(&repo.url).perform(&action, number).await {
            Ok(()) => {
                self.with_repo(epoch, |s| {
                    s.toast(ToastKind::Success, action.done(), format!("{} {}", pr_number(number), pr.title));
                    // A closed or merged one leaves the open list; its page stays.
                    match &action {
                        PRAction::Close => s.mark_closed(&pr, "Closed"),
                        PRAction::Merge { auto: false, .. } => s.mark_closed(&pr, "Merged"),
                        PRAction::Reopen => {
                            s.r.closed_prs.remove(&number);
                        }
                        _ => {}
                    }
                    s.mark(Slice::Prs);
                });
                self.load_pull_requests().await;
                self.with_repo(epoch, |s| s.reset_pr_page(number));
                self.load_pr_detail(number).await;
                self.load_feedback(number, true).await;
            }
            Err(e) => {
                let message: String = e.stderr.trim().chars().take(220).collect();
                self.with(|s| s.toast(ToastKind::Error, "GitHub didn't accept that", message));
            }
        }
        self.release_pr(epoch, number);
    }

    /// Shows what a push would send: at once from the refs here, then after a fetch that checks whether the remote moved on.
    pub async fn load_push_preview(&self) {
        let Some((epoch, repo)) = self.current() else { return };
        self.with(|s| {
            s.r.push_preview_checking = false;
            s.r.push_preview_loaded = false;
            s.mark(Slice::Repo);
        });
        let preview = repo.push_preview(100).await.ok().flatten();
        let has_upstream = preview.as_ref().is_some_and(|p| p.upstream.is_some());
        self.with_repo(epoch, |s| {
            s.r.push_preview = preview;
            s.r.push_preview_loaded = true;
            s.r.push_preview_checking = has_upstream;
            s.mark(Slice::Repo);
        });
        if !has_upstream {
            return;
        }
        let _ = repo.fetch_upstream().await;
        let preview = repo.push_preview(100).await.ok().flatten();
        self.with_repo(epoch, |s| {
            if let Some(p) = &preview {
                s.r.ahead = p.total_commits as u32;
                s.r.behind = p.behind as u32;
            }
            s.r.push_preview = preview;
            s.r.push_preview_checking = false;
            s.mark(Slice::Repo);
        });
    }

    /// Pushes what the preview showed. A branch that was never pushed is published and linked to its remote branch.
    pub async fn push_previewed(self: &Arc<Self>) -> Done {
        let Some((epoch, repo)) = self.current() else { return Ok(()) };
        let first = self.read(|s| s.r.push_preview.as_ref().filter(|p| p.is_first_push()).map(|p| (p.branch.clone(), p.remote.clone())));
        let Some((branch, remote)) = first else { return self.git(GitAction::Push).await };
        self.with(|s| {
            s.r.pushing = true;
            s.mark(Slice::Repo);
        });
        let result = match repo.publish(&branch, &remote).await {
            Ok(()) => self.reload().await,
            Err(e) => Err(crate::app_state::Failure::new("Push failed", e)),
        };
        self.with_repo(epoch, |s| {
            s.r.pushing = false;
            s.mark(Slice::Repo);
        });
        result
    }
}

impl State {
    fn mark_closed(&mut self, pr: &forkhand_core::pull_request::PullRequest, how: &str) {
        self.r.closed_prs.insert(pr.number, how.to_string());
        self.r.linked_prs.insert(pr.number, pr.clone());
    }

    /// Starts the previewed runs, and lets you take them back for a few seconds.
    pub fn confirm_start(&mut self, kind: JobKind, prs: &[i64]) -> Vec<String> {
        let ids: Vec<String> = prs.iter().filter_map(|n| self.run_job(RunRequest::new(kind, Some(*n)))).collect();
        if ids.is_empty() {
            return ids;
        }
        let title =
            if ids.len() == 1 { format!("Started {}", kind.title().to_lowercase()) } else { format!("Started {} agents", ids.len()) };
        self.push_toast(Toast {
            kind: ToastKind::Success,
            title,
            detail: Some("They work in their own worktrees. Nothing is pushed.".into()),
            open: None,
            undo: ids.clone(),
        });
        ids
    }

    /// Takes back runs just started: the queued are cancelled, the running stopped.
    pub fn undo_start(&mut self, ids: &[String]) {
        for id in ids {
            if self.r.job_run(id).is_some_and(|r| r.status == forkhand_core::jobs::JobStatus::Queued) {
                self.cancel_queued(id);
            } else {
                self.stop_run(id);
            }
        }
    }
}
