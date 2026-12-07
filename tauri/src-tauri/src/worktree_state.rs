//! A write job's worktree, and the commits and review threads of a pull request (`WorktreeState.swift`).

use std::{path::Path, sync::Arc};

use forkhand_core::{
    diff_parser::{DiffParser, FileDiff},
    github_client::GitHubClient,
    jobs::JobRun,
    jobs_write::{Info, JobWorktree},
    process::{CaptureOptions, Shell},
};
use serde::Deserialize;

use crate::{
    app::{App, Slice, ToastKind},
    app_state::{first_line, pr_number},
};

#[derive(Debug, Clone, Deserialize)]
pub struct ThreadAction {
    pub id: String,
    pub resolve: bool,
    pub reply: String,
}

/// The oldest commit a run's summary lists, for runs saved before the starting commit was.
pub fn oldest_listed_commit(output: &str) -> Option<String> {
    output
        .lines()
        .filter_map(|l| l.strip_prefix("- `").and_then(|rest| rest.split_once('`')).map(|(sha, _)| sha.to_string()))
        .next_back()
}

impl App {
    fn run_with_id(&self, id: &str) -> Option<(u64, JobRun)> {
        self.read(|s| s.r.job_run(id).map(|r| (s.epoch, r.clone())))
    }

    /// The commit a run started from. Where it wasn't saved, it is the parent of the oldest commit the run lists.
    async fn recover_base(&self, epoch: u64, run: &JobRun, dir: &Path) -> Option<String> {
        if let Some(b) = &run.base {
            return Some(b.clone());
        }
        let parent = format!("{}^", oldest_listed_commit(run.output.as_deref().unwrap_or(""))?);
        let out = Shell::capture("git", &["rev-parse", &parent], dir, CaptureOptions::timeout(10)).await;
        let base = out.stdout.trim().to_string();
        if out.status != 0 || base.is_empty() {
            return None;
        }
        let saved = base.clone();
        self.with_repo(epoch, |s| {
            s.update_run(&run.id, |r| {
                r.base = Some(saved);
                if r.push_to.is_none() {
                    r.push_to = r.pr.as_ref().map(|p| p.head.clone());
                }
            })
        });
        Some(base)
    }

    pub async fn refresh_worktree(&self, run_id: &str) -> Info {
        let Some((epoch, run)) = self.run_with_id(run_id) else { return Info::default() };
        let dir = run.worktree.as_ref().map(Path::new).filter(|p| p.exists());
        let mut info = Info::default();
        if let Some(dir) = dir {
            if let Some(base) = self.recover_base(epoch, &run, dir).await {
                let push_to = self.run_with_id(run_id).and_then(|(_, r)| r.push_to).or(run.push_to).or(run.branch);
                info = JobWorktree::info(dir, &base, push_to.as_deref()).await;
            }
        }
        self.with_repo(epoch, |s| {
            s.r.worktree_info.insert(run_id.to_string(), info.clone());
            s.mark(Slice::Runs);
        });
        info
    }

    pub async fn worktree_diff(&self, run_id: &str) -> Vec<FileDiff> {
        let Some((epoch, run)) = self.run_with_id(run_id) else { return Vec::new() };
        let Some(dir) = run.worktree.as_ref().map(Path::new) else { return Vec::new() };
        let Some(base) = self.recover_base(epoch, &run, dir).await else { return Vec::new() };
        DiffParser::parse(&JobWorktree::diff(dir, &base).await)
    }

    /// One commit of a run's worktree.
    pub async fn worktree_commit_diff(&self, run_id: &str, sha: &str) -> Vec<FileDiff> {
        let Some((_, run)) = self.run_with_id(run_id) else { return Vec::new() };
        let Some(dir) = run.worktree.as_ref().map(Path::new) else { return Vec::new() };
        let out = Shell::capture("git", &["show", "--format=", "--end-of-options", sha], dir, CaptureOptions::timeout(30)).await;
        DiffParser::parse(&out.stdout)
    }

    fn claim_worktree(&self, run_id: &str) -> bool {
        self.with(|s| {
            let fresh = s.r.worktree_busy.insert(run_id.to_string());
            s.mark(Slice::Runs);
            fresh
        })
    }

    fn release_worktree(&self, epoch: u64, run_id: &str) {
        self.with_repo(epoch, |s| {
            s.r.worktree_busy.remove(run_id);
            s.mark(Slice::Runs);
        });
    }

    /// Commits what the agent left uncommitted in its worktree. Returns why it failed.
    pub async fn commit_worktree(&self, run_id: &str, message: &str) -> Option<String> {
        let (epoch, run) = self.run_with_id(run_id)?;
        let dir = run.worktree.clone()?;
        if !self.claim_worktree(run_id) {
            return None;
        }
        let result = match JobWorktree::commit(Path::new(&dir), message).await {
            Ok(()) => {
                self.refresh_worktree(run_id).await;
                let branch = run.branch.clone().unwrap_or_else(|| "its branch".into());
                self.with(|s| s.toast(ToastKind::Success, "Committed", format!("In the worktree on {branch}.")));
                None
            }
            Err(e) => Some(first_line(&e.to_string(), "Git refused the commit.")),
        };
        self.release_worktree(epoch, run_id);
        result
    }

    /// Pushes the job's commits to the pull request's branch, or to a branch of the same name. Returns why it failed.
    pub async fn push_worktree(self: &Arc<Self>, run_id: &str) -> Option<String> {
        let (epoch, run) = self.run_with_id(run_id)?;
        let dir = run.worktree.clone()?;
        if !self.claim_worktree(run_id) {
            return None;
        }
        let target = run.push_to.clone().or_else(|| run.branch.clone()).unwrap_or_default();
        let result = match JobWorktree::push(Path::new(&dir), &target).await {
            Ok(_) => {
                self.with_repo(epoch, |s| {
                    let url = run.pr_number.and_then(|n| s.r.pr_url(n));
                    s.record_post(run_id, "push", url);
                    let detail = match run.pr_number {
                        Some(n) => format!("To {target}. {} now has the changes.", pr_number(n)),
                        None => format!("To {target} on origin."),
                    };
                    s.toast(ToastKind::Success, "Pushed", detail);
                });
                self.refresh_worktree(run_id).await;
                if let Some(n) = run.pr_number {
                    self.with_repo(epoch, |s| {
                        s.schedule_ci_check(n, 300);
                        s.r.pr_commits.remove(&n);
                        s.reset_pr_page(n);
                    });
                    self.load_pull_requests().await;
                    self.load_feedback(n, true).await;
                }
                None
            }
            Err(e) => {
                let message = e.to_string();
                Some(if message.contains("rejected") || message.contains("non-fast-forward") {
                    "GitHub refused it: the pull request's branch has new commits. Run the job again on the latest branch.".to_string()
                } else {
                    first_line(&message, "Git refused the push.")
                })
            }
        };
        self.release_worktree(epoch, run_id);
        result
    }

    pub async fn load_pr_commits(&self, number: i64, force: bool) {
        let Some((epoch, repo)) = self.current() else { return };
        let go = self.with(|s| {
            if s.r.pr_commits_loading.contains(&number) || (!force && s.r.pr_commits.contains_key(&number)) {
                return false;
            }
            s.r.pr_commits_loading.insert(number);
            s.pr_changed(number);
            true
        });
        if !go {
            return;
        }
        let commits = GitHubClient::new(&repo.url).commits(number).await;
        self.with_repo(epoch, |s| {
            s.r.pr_commits_loading.remove(&number);
            if let Ok(c) = commits {
                s.r.pr_commits.insert(number, c);
            }
            s.pr_changed(number);
        });
    }

    pub async fn commit_diff(&self, sha: &str) -> Vec<FileDiff> {
        let Some((_, repo)) = self.current() else { return Vec::new() };
        let Some(slug) = self.ensure_slug().await else { return Vec::new() };
        GitHubClient::new(&repo.url).commit_diff(sha, &slug).await.map(|t| DiffParser::parse(&t)).unwrap_or_default()
    }

    /// Replies in and resolves review threads, as the signed-in user. Each on its own, so one failing doesn't stop the rest.
    pub async fn act_on_threads(&self, number: i64, actions: Vec<ThreadAction>) -> Option<String> {
        let (_, repo) = self.current()?;
        let gh = GitHubClient::new(&repo.url);
        let (mut failed, mut done) = (0, 0);
        for a in actions {
            let result = async {
                if !a.reply.trim().is_empty() {
                    gh.reply_to_thread(&a.id, &a.reply).await?;
                }
                if a.resolve {
                    gh.resolve_thread(&a.id).await?;
                }
                Ok::<(), forkhand_core::process::CommandError>(())
            }
            .await;
            match result {
                Ok(()) => done += 1,
                Err(_) => failed += 1,
            }
        }
        self.load_feedback(number, true).await;
        let plural = |n: i32| if n == 1 { "" } else { "s" };
        if done > 0 {
            self.with(|s| s.toast(ToastKind::Success, "Feedback updated", format!("{done} thread{} on {}.", plural(done), pr_number(number))));
        }
        (failed > 0).then(|| format!("{failed} thread{} couldn't be updated. GitHub may have refused it.", plural(failed)))
    }
}
