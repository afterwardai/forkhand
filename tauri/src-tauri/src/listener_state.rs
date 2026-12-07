//! Standing instructions that start an agent job when something happens to a pull request (`ListenerState.swift`).

use std::{collections::HashSet, time::Duration};

use chrono::{DateTime, Utc};
use forkhand_core::{
    jobs::{JobKind, JobStatus},
    listeners::{Listener, ListenerEngine, Trigger},
    process::{CaptureOptions, Shell},
};

use crate::{
    app::{App, Slice, State, ToastKind},
    app_state::pr_number,
    run_jobs::RunRequest,
};

fn keep_last(list: &mut Vec<String>, item: String) {
    list.push(item);
    let drop = list.len().saturating_sub(200);
    list.drain(..drop);
}

impl State {
    pub fn load_listeners(&mut self) {
        let Some(root) = self.r.root() else { return };
        self.r.listeners = std::fs::read(self.paths.listeners_file(&root))
            .ok()
            .and_then(|d| serde_json::from_slice(&d).ok())
            .unwrap_or_default();
        self.mark(Slice::Team);
    }

    pub fn save_listeners(&mut self) {
        if let Some(root) = self.r.root() {
            if let Ok(data) = serde_json::to_vec(&self.r.listeners) {
                let _ = forkhand_core::swift_json::write_atomic(&self.paths.listeners_file(&root), &data);
            }
        }
        self.mark(Slice::Team);
    }

    pub fn add_listener(&mut self, trigger: Trigger, expires_at: Option<DateTime<Utc>>, cap_usd: Option<f64>, pattern: Option<String>) {
        self.load_jobs();
        let mut l = Listener::new(trigger);
        l.expires_at = expires_at;
        l.cap_usd = cap_usd;
        l.pattern = pattern;
        self.r.listeners.insert(0, l);
        self.save_listeners();
        self.schedule_listener_check();
    }

    pub fn delete_listener(&mut self, id: &str) {
        self.r.listeners.retain(|l| l.id != id);
        self.save_listeners();
    }

    pub fn set_listener_enabled(&mut self, id: &str, enabled: bool) {
        let Some(l) = self.r.listeners.iter_mut().find(|l| l.id == id) else { return };
        l.enabled = enabled;
        self.save_listeners();
        if enabled {
            self.schedule_listener_check();
        }
    }

    /// What the jobs a listener started have cost so far.
    pub fn listener_spent(&self, l: &Listener) -> f64 {
        l.run_ids.iter().filter_map(|id| self.r.job_run(id).and_then(|r| r.cost_usd)).sum()
    }

    /// Looks at the pull requests a moment after they change.
    pub fn schedule_listener_check(&mut self) {
        if self.r.listeners.is_empty() {
            return;
        }
        self.r.listener_check += 1;
        let (epoch, generation) = (self.epoch, self.r.listener_check);
        self.spawn(move |app| async move {
            tokio::time::sleep(Duration::from_secs(3)).await;
            let current = app
                .with_repo(epoch, |s| {
                    let current = s.r.listener_check == generation;
                    if current {
                        s.evaluate_listeners();
                    }
                    current
                })
                .unwrap_or(false);
            if current {
                app.check_file_listeners().await;
            }
        });
    }

    pub fn evaluate_listeners(&mut self) {
        if self.r.repo.is_none() || self.r.listeners.is_empty() {
            return;
        }
        let busy: HashSet<(JobKind, i64)> = self
            .r
            .job_runs
            .iter()
            .filter(|r| matches!(r.status, JobStatus::Running | JobStatus::Queued))
            .filter_map(|r| r.pr_number.map(|n| (r.kind, n)))
            .collect();
        let out = ListenerEngine::evaluate(
            &self.r.listeners,
            &self.r.pull_requests,
            self.r.github_user.as_deref(),
            |l| self.listener_spent(l),
            |kind, n| busy.contains(&(kind, n)),
            Utc::now(),
        );
        for (id, keys) in &out.forget {
            if let Some(l) = self.r.listeners.iter_mut().find(|l| &l.id == id) {
                l.handled.retain(|k| !keys.contains(k));
            }
        }
        if !self.scan_provider().ready() {
            self.save_listeners();
            return;
        }
        for fire in out.fires {
            let Some(title) = self.r.pull_request(fire.pr_number).map(|p| p.title.clone()) else { continue };
            let Some(run) = self.run_job(RunRequest::new(fire.job, Some(fire.pr_number))) else { continue };
            let Some(l) = self.r.listeners.iter_mut().find(|l| l.id == fire.listener_id) else { continue };
            keep_last(&mut l.handled, fire.key);
            keep_last(&mut l.run_ids, run);
            l.fired_count += 1;
            self.toast(ToastKind::Info, format!("A listener started {}", fire.job.title()), format!("On {}: {title}", pr_number(fire.pr_number)));
        }
        self.save_listeners();
    }
}

impl App {
    /// When the checkout has new commits that touch what a listener watches, start its job. The first look only notes where the
    /// checkout is.
    pub async fn check_file_listeners(&self) {
        let Some((epoch, repo)) = self.current() else { return };
        let watching: Vec<Listener> = self.with(|s| {
            if !s.scan_provider().ready() {
                return Vec::new();
            }
            let now = Utc::now();
            s.r.listeners
                .iter()
                .filter(|l| l.trigger == Trigger::FilesChange && l.enabled && !l.is_expired(now) && !l.is_over_cap(s.listener_spent(l)))
                .cloned()
                .collect()
        });
        for l in watching {
            let head = Shell::capture("git", &["rev-parse", "HEAD"], &repo.url, CaptureOptions::timeout(15)).await.stdout.trim().to_string();
            if head.is_empty() {
                continue;
            }
            let Some(seen) = l.last_seen.clone() else {
                self.with_repo(epoch, |s| s.note_seen(&l.id, &head));
                continue;
            };
            if seen == head {
                continue;
            }
            let diff = Shell::capture("git", &["diff", "--name-only", &seen, &head], &repo.url, CaptureOptions::timeout(30)).await;
            let paths: Vec<String> = diff.stdout.lines().map(str::to_string).collect();
            let pattern = l.pattern.clone().unwrap_or_else(|| "docs/**".into());
            let hit = ListenerEngine::changed_files(&pattern, &paths);
            self.with_repo(epoch, |s| {
                s.note_seen(&l.id, &head);
                let job = l.trigger.job();
                let running = s.r.job_runs.iter().any(|r| r.kind == job && matches!(r.status, JobStatus::Running | JobStatus::Queued));
                if hit.is_empty() || running {
                    return;
                }
                let Some(run) = s.run_job(RunRequest::new(job, None)) else { return };
                if let Some(x) = s.r.listeners.iter_mut().find(|x| x.id == l.id) {
                    keep_last(&mut x.run_ids, run);
                    x.fired_count += 1;
                }
                let plural = if hit.len() == 1 { "" } else { "s" };
                s.toast(ToastKind::Info, format!("A listener started {}", job.title()), format!("{} file{plural} matching {pattern} changed.", hit.len()));
                s.save_listeners();
            });
        }
    }
}

impl State {
    fn note_seen(&mut self, listener: &str, head: &str) {
        if let Some(l) = self.r.listeners.iter_mut().find(|l| l.id == listener) {
            l.last_seen = Some(head.to_string());
            self.save_listeners();
        }
    }
}
