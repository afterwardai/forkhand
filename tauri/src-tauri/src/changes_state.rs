//! The next commit and the working-tree actions on it, and the agent jobs list (`ChangesState.swift`). Which files and lines are
//! ticked lives in the window; it is sent with the commit.

use std::{collections::HashMap, path::Path, sync::Arc};

use forkhand_core::{
    agent_choice::AgentChoice,
    job_templates::{JobTemplate, JobTemplates},
    jobs::{JobGrants, JobKind, JobRun},
    models::FileChange,
    process::{CaptureOptions, Shell},
    working_changes::FileSelection,
};
use serde::Deserialize;

use crate::{
    app::{App, Slice, State, ToastKind},
    app_state::{Failure, Done},
    run_jobs::RunRequest,
};

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CommitRequest {
    pub summary: String,
    pub description: String,
    pub co_authors: Vec<String>,
    /// What is ticked, by path. A path left out is not committed.
    pub selection: HashMap<String, FileSelection>,
}

/// What a commit with no summary typed is called, like GitHub Desktop: "Create x", "Update x", "Delete x".
pub fn summary_placeholder(included: &[&FileChange]) -> String {
    let [f] = included else {
        return if included.is_empty() { "Update files".into() } else { format!("Update {} files", included.len()) };
    };
    let name = Path::new(&f.path).file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_else(|| f.path.clone());
    let verb = if f.is_untracked() || f.index == 'A' {
        "Create"
    } else if f.index == 'D' || f.worktree == 'D' {
        "Delete"
    } else if f.index == 'R' {
        "Rename"
    } else {
        "Update"
    };
    format!("{verb} {name}")
}

pub fn commit_message(request: &CommitRequest, included: &[&FileChange]) -> String {
    let mut message = request.summary.trim().to_string();
    if message.is_empty() {
        message = summary_placeholder(included);
    }
    let body = request.description.trim();
    if !body.is_empty() {
        message = format!("{message}\n\n{body}");
    }
    if !request.co_authors.is_empty() {
        let trailers: Vec<String> = request.co_authors.iter().map(|a| format!("Co-authored-by: {a}")).collect();
        message = format!("{message}\n\n{}", trailers.join("\n"));
    }
    message
}

impl App {
    pub async fn commit(self: &Arc<Self>, request: CommitRequest) -> Done {
        let Some((_, repo)) = self.current() else { return Ok(()) };
        let files = self.read(|s| s.r.changes.clone());
        let included: Vec<&FileChange> = files.iter().filter(|f| request.selection.contains_key(&f.path)).collect();
        if included.is_empty() {
            return Ok(());
        }
        let message = commit_message(&request, &included);
        if let Err(e) = repo.commit_selected(&message, &files, &request.selection).await {
            let _ = self.reload().await;
            return Err(Failure::new("Commit failed", e));
        }
        let detail = match included.as_slice() {
            [one] => one.path.clone(),
            many => format!("{} files", many.len()),
        };
        self.with(|s| {
            let branch = s.r.current_branch().unwrap_or_else(|| "HEAD".into());
            s.toast(ToastKind::Success, format!("Committed to {branch}"), detail);
        });
        self.reload().await
    }

    pub async fn discard(self: &Arc<Self>, paths: Vec<String>) -> Done {
        let Some((_, repo)) = self.current() else { return Ok(()) };
        let files: Vec<FileChange> = self.read(|s| s.r.changes.iter().filter(|f| paths.contains(&f.path)).cloned().collect());
        if files.is_empty() {
            return Ok(());
        }
        let result = repo.discard(&files).await.map_err(|e| Failure::new("Couldn't discard the changes", e));
        if result.is_ok() {
            let title = if files.len() == 1 { "Changes discarded".to_string() } else { format!("{} files discarded", files.len()) };
            let detail = (files.len() == 1).then(|| files[0].path.clone());
            self.with(|s| s.toast(ToastKind::Success, title, detail));
        }
        let _ = self.reload().await;
        result
    }

    pub async fn ignore(self: &Arc<Self>, pattern: String) -> Done {
        let Some((_, repo)) = self.current() else { return Ok(()) };
        repo.ignore(&pattern).map_err(|e| Failure::new("Couldn't update .gitignore", e))?;
        self.with(|s| s.toast(ToastKind::Success, "Added to .gitignore", pattern));
        self.reload().await
    }

    pub async fn stash_all(self: &Arc<Self>) -> Done {
        let Some((_, repo)) = self.current() else { return Ok(()) };
        let branch = self.read(|s| s.r.current_branch()).unwrap_or_else(|| "HEAD".into());
        repo.stash_all(&format!("forkhand: changes on {branch}")).await.map_err(|e| Failure::new("Couldn't stash the changes", e))?;
        self.with(|s| s.toast(ToastKind::Success, "Changes stashed", "Restore them from Stashed Changes.".to_string()));
        let result = self.reload().await;
        self.load_stashes().await;
        result
    }

    pub async fn load_stashes(&self) {
        let Some((epoch, repo)) = self.current() else { return };
        let stashes = repo.stashes().await;
        self.with_repo(epoch, |s| {
            s.r.stashes = stashes;
            s.mark(Slice::Repo);
        });
    }

    pub async fn stash_files(&self, reference: &str) -> Vec<String> {
        match self.current() {
            Some((_, repo)) => repo.stash_files(reference).await,
            None => Vec::new(),
        }
    }

    pub async fn restore_stash(self: &Arc<Self>, reference: String) -> Done {
        let Some((_, repo)) = self.current() else { return Ok(()) };
        let result = repo.stash_pop(&reference).await.map_err(|e| Failure::new("Couldn't restore the stash", e));
        let _ = self.reload().await;
        self.load_stashes().await;
        result
    }

    pub async fn drop_stash(&self, reference: String) -> Done {
        let Some((_, repo)) = self.current() else { return Ok(()) };
        let result = repo.stash_drop(&reference).await.map_err(|e| Failure::new("Couldn't discard the stash", e));
        self.load_stashes().await;
        result
    }

    pub async fn load_author(&self) {
        let Some((epoch, repo)) = self.current() else { return };
        let read = |key: &'static str| {
            let url = repo.url.clone();
            async move { Shell::run("git", &["config", key], &url).await.map(|s| s.trim().to_string()).unwrap_or_default() }
        };
        let (name, email) = tokio::join!(read("user.name"), read("user.email"));
        self.with_repo(epoch, |s| {
            s.r.author_name = name;
            s.r.author_email = email;
            s.mark(Slice::Repo);
        });
    }

    /// How many repository rules apply to the branch. GitHub can't say from here whether you may bypass them.
    pub async fn load_branch_rules(&self) {
        let Some((epoch, repo)) = self.current() else { return };
        let found = self.read(|s| {
            let branch = s.r.current_branch()?;
            (!s.r.branch_rules.contains_key(&branch)).then_some(())?;
            Some((s.r.github_slug.clone()?, branch))
        });
        let Some((slug, branch)) = found else { return };
        let path = format!("repos/{slug}/rules/branches/{branch}");
        let out = Shell::capture("gh", &["api", &path], &repo.url, CaptureOptions::timeout(20)).await;
        if out.status != 0 {
            return;
        }
        let Ok(rules) = serde_json::from_str::<Vec<serde_json::Value>>(&out.stdout) else { return };
        self.with_repo(epoch, |s| {
            s.r.branch_rules.insert(branch, rules.len());
            s.mark(Slice::Repo);
        });
    }
}

// Agent jobs: starting, saving and removing them.

impl State {
    /// Starts the same job again with the same input.
    pub fn rerun(&mut self, run_id: &str, note: Option<String>, grants: JobGrants, agent: Option<AgentChoice>) -> Option<String> {
        let r: JobRun = self.r.job_run(run_id)?.clone();
        let mut request = RunRequest {
            kind: Some(r.kind),
            pr_number: r.pr_number,
            task: r.task.clone().unwrap_or_default(),
            note: note.or_else(|| r.note.clone()),
            // The new attempt belongs to the same task, so a job that edits carries on in the worktree of the earlier one.
            task_id: r.task_id.clone(),
            grants,
            agent: agent.or_else(|| r.agent.clone()),
            by: r.by.clone(),
            ..Default::default()
        };
        if r.kind == JobKind::Custom {
            let id = r.custom.as_ref().map(|c| c.template_id.as_str());
            let template = self
                .r
                .custom_jobs
                .iter()
                .find(|t| Some(t.id.as_str()) == id)
                .cloned()
                .or_else(|| self.chat_template(&r))
                .or_else(|| self.goal_template(&r));
            let Some(template) = template else {
                self.toast(ToastKind::Error, "That job no longer exists", "Its file in .factory/tasks/ was deleted.".to_string());
                return None;
            };
            request.template = Some(template);
        }
        self.run_job(request)
    }

    /// The person's answer to refused commands: allow just those (`yolo: false`), or run with every check off. Either way the job
    /// runs again as a new run, keeping this one.
    pub fn resolve_denials(&mut self, run_id: &str, yolo: bool) -> Option<String> {
        let r = self.r.job_run(run_id)?.clone();
        let mut grants = r.grants.clone();
        if yolo {
            grants.yolo = true;
        } else {
            for rule in r.denials.iter().map(|d| d.rule()) {
                if !grants.allow.contains(&rule) {
                    grants.allow.push(rule);
                }
            }
        }
        let note = if yolo {
            "Every permission check is off for this run, so commands that were refused before will now run. Carry on from the start and finish the job.".to_string()
        } else {
            let commands: Vec<String> = r.denials.iter().map(|d| format!("`{}`", d.command)).collect();
            format!("These commands were refused last time and are now approved: {}. Use them to finish the job.", commands.join("; "))
        };
        let note = match &r.note {
            Some(old) => format!("{old}\n\n{note}"),
            None => note,
        };
        let id = self.rerun(run_id, Some(note), grants, None)?;
        self.dismiss_denials(run_id);
        Some(id)
    }

    /// Leaves the refusals as they are: the person will do those steps themselves.
    pub fn dismiss_denials(&mut self, run_id: &str) {
        self.update_run(run_id, |r| r.denials = Vec::new());
    }

    /// Saves a job where it says it lives: in this repository's `.factory/tasks/`, or on this computer for every repository.
    pub fn save_job(&mut self, mut t: JobTemplate, was_global: Option<bool>) -> Result<(), String> {
        // The id names the file, so it must not be able to name another folder.
        t.id = JobTemplates::slug(&t.id);
        if t.id.is_empty() {
            return Err("Give the job a name.".into());
        }
        let text = JobTemplates::serialize(&t);
        let global = self.paths.global_jobs().join(format!("{}.yml", t.id));
        if t.is_global {
            if let Err(e) = forkhand_core::swift_json::write_atomic(&global, text.as_bytes()) {
                self.toast(ToastKind::Error, "Couldn't save the job", e.to_string());
                return Err(e.to_string());
            }
            if was_global == Some(false) {
                if let Some(root) = self.factory_root() {
                    let _ = std::fs::remove_file(root.join(t.path()));
                }
            }
            self.load_factory();
            self.toast(ToastKind::Success, "Job saved", format!("{} is kept on this computer, for every repository.", t.name));
        } else {
            if was_global == Some(true) {
                let _ = std::fs::remove_file(global);
            }
            self.save_factory_file(&t.path(), &text)?;
            self.toast(ToastKind::Success, "Job saved", format!("{} is in .factory/tasks/{}.yml", t.name, t.id));
        }
        Ok(())
    }

    pub fn delete_job(&mut self, id: &str) {
        // Only a job in the list can be deleted, so the id is a name that was read from disk.
        let Some(global) = self.r.custom_jobs.iter().find(|t| t.id == id).map(|t| t.is_global) else { return };
        let file = format!("{id}.yml");
        if global {
            let _ = std::fs::remove_file(self.paths.global_jobs().join(file));
        } else if let Some(root) = self.factory_root() {
            let _ = std::fs::remove_file(root.join("tasks").join(file));
        }
        self.load_factory();
        self.toast(ToastKind::Success, "Job deleted", None);
    }
}
