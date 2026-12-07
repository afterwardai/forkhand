//! Handing a task to an agent tool that is already installed, and hearing back (`HandOffState.swift`). The tool does the work in its
//! own window; the app opens it in the right folder, then watches that folder for commits and, for a terminal tool, for its exit.

use std::{
    path::{Path, PathBuf},
    process::Command,
    time::Duration,
};

use chrono::Utc;
use forkhand_core::{
    harness::{ExternalRun, HandOff, HandOffStyle, Harness, ScriptKind},
    job_templates::{JobTemplate, JobTemplateScope},
    jobs::{CustomJobInfo, JobEvent, JobEventKind, JobKind, JobRun, JobStatus, PRSummary},
    jobs_write::{Info, JobWorktree},
    process::{find_program, CancelToken, Shell},
};

use crate::{
    app::{App, Slice, State, ToastKind},
    run_jobs::write_summary,
};

pub const HAND_OFF_TEMPLATE_ID: &str = "handoff";

/// Where an app is installed, when it has no command of its own.
fn app_bundle(name: &str) -> Option<PathBuf> {
    if !cfg!(target_os = "macos") {
        return None;
    }
    [Some(PathBuf::from("/Applications")), dirs::home_dir().map(|h| h.join("Applications"))]
        .into_iter()
        .flatten()
        .map(|d| d.join(format!("{name}.app")))
        .find(|p| p.exists())
}

pub fn installed_harnesses() -> Vec<Harness> {
    Harness::detect(
        |command| find_program(command).is_some(),
        |app| {
            let launcher = Harness::KNOWN.iter().find(|h| h.app == Some(app)).and_then(|h| h.launcher);
            app_bundle(app).is_some() || (!cfg!(target_os = "macos") && launcher.is_some_and(|l| find_program(l).is_some()))
        },
    )
}

fn start(command: &mut Command) -> bool {
    command.env("PATH", forkhand_core::process::search_path()).spawn().is_ok()
}

/// Opens a terminal window that runs `script`.
fn open_terminal(script: &Path) -> bool {
    if cfg!(target_os = "macos") {
        // A `.command` file opens in the terminal the user chose for them.
        return Command::new("/usr/bin/open").arg(script).status().is_ok_and(|s| s.success());
    }
    if cfg!(windows) {
        // `start` makes the new window; the empty string is the window's title.
        return start(Command::new("cmd").args(["/C", "start", "", "powershell", "-NoExit", "-ExecutionPolicy", "Bypass", "-File"]).arg(script));
    }
    let chosen = std::env::var("TERMINAL").ok();
    let candidates: [(&str, &str); 6] = [
        (chosen.as_deref().unwrap_or(""), "-e"),
        ("x-terminal-emulator", "-e"),
        ("gnome-terminal", "--"),
        ("konsole", "-e"),
        ("xfce4-terminal", "-x"),
        ("xterm", "-e"),
    ];
    candidates.iter().filter(|(name, _)| !name.is_empty()).any(|(name, flag)| {
        find_program(name).is_some_and(|exe| start(Command::new(exe).arg(flag).arg(script)))
    })
}

/// Opens an editor on a folder.
fn open_app(tool: &Harness, dir: &Path) -> bool {
    if let Some(bundle) = tool.app.and_then(app_bundle) {
        return Command::new("/usr/bin/open").arg("-a").arg(bundle).arg(dir).status().is_ok_and(|s| s.success());
    }
    tool.launcher.and_then(find_program).is_some_and(|exe| start(Command::new(exe).arg(dir)))
}

impl App {
    /// Looks once per launch for the tools we know how to open.
    pub async fn detect_harnesses(&self) {
        let go = self.with(|s| !std::mem::replace(&mut s.harnesses_checked, true));
        if !go {
            return;
        }
        let found = tokio::task::spawn_blocking(installed_harnesses).await.unwrap_or_default();
        self.with(|s| {
            s.harnesses = found;
            s.mark(Slice::Team);
        });
    }

    /// Starts the tool. Returns the file a terminal tool writes when it exits.
    fn launch(&self, tool: &Harness, dir: &Path, prompt: &str, id: &str) -> Result<Option<String>, String> {
        // Always: a paste is the one thing every tool accepts.
        self.host.copy_text(prompt);
        match tool.style {
            HandOffStyle::Terminal => {
                let base = self.paths.hand_off();
                std::fs::create_dir_all(&base).map_err(|e| e.to_string())?;
                let kind = ScriptKind::current();
                let prompt_file = base.join(format!("{id}.txt"));
                let done_file = base.join(format!("{id}.done"));
                let script = base.join(format!("{id}.{}", kind.extension()));
                std::fs::write(&prompt_file, prompt).map_err(|e| e.to_string())?;
                let _ = std::fs::remove_file(&done_file);
                let text = tool
                    .script(kind, &dir.display().to_string(), &prompt_file.display().to_string(), &done_file.display().to_string())
                    .ok_or_else(|| format!("{} has no command to run.", tool.name))?;
                std::fs::write(&script, text).map_err(|e| e.to_string())?;
                #[cfg(unix)]
                {
                    use std::os::unix::fs::PermissionsExt;
                    std::fs::set_permissions(&script, std::fs::Permissions::from_mode(0o700)).map_err(|e| e.to_string())?;
                }
                if !open_terminal(&script) {
                    return Err("No terminal app would open the script.".into());
                }
                Ok(Some(done_file.display().to_string()))
            }
            HandOffStyle::App => {
                if open_app(tool, dir) {
                    Ok(None)
                } else {
                    Err(format!("{} isn't installed.", tool.name))
                }
            }
        }
    }

    /// Opens `tool` on a task. With a worktree the tool gets its own branch; without one it opens the checkout.
    pub async fn hand_off(&self, message: &str, pr_number: Option<i64>, worktree: bool, tool: &str) -> Option<String> {
        let text = message.trim();
        let tool = Harness::named(tool)?;
        let (epoch, repo) = self.current()?;
        if text.is_empty() {
            return None;
        }
        let pr = self.read(|s| pr_number.and_then(|n| s.r.pull_request(n).cloned()));
        let title: String = text.split('\n').find(|l| !l.is_empty()).unwrap_or("Hand-off").chars().take(60).collect();
        let mut run = JobRun::new(JobKind::Custom, pr.as_ref().map(|p| p.number), title);
        run.custom = Some(CustomJobInfo::from(&JobTemplate {
            id: HAND_OFF_TEMPLATE_ID.into(),
            name: tool.name.into(),
            icon: "arrow.up.forward.app".into(),
            summary: format!("Handed to {}", tool.name),
            scope: if pr.is_some() { JobTemplateScope::PullRequest } else { JobTemplateScope::Repository },
            instructions: text.into(),
            can_edit: true,
            budget: None,
            is_global: false,
        }));
        run.task = Some(text.to_string());
        run.pr = pr.as_ref().map(PRSummary::from);
        let opened: Result<(), String> = async {
            let mut dir = repo.url.clone();
            if worktree {
                let name = format!("{}-{}", tool.id, run.id.chars().take(6).collect::<String>());
                let wt = self.worktree_for_run(&repo.url, &run.id, &name, pr.as_ref().map(|p| p.number)).await?;
                run.branch = Some(wt.branch);
                run.worktree = Some(wt.path.display().to_string());
                run.base = Some(wt.base);
                run.push_to = pr.as_ref().map(|p| p.head.clone());
                dir = wt.path;
            } else {
                run.worktree = Some(repo.url.display().to_string());
                let head = Shell::run("git", &["rev-parse", "HEAD"], &repo.url).await.map_err(|e| e.stderr)?;
                run.base = Some(head.trim().to_string());
            }
            let prompt = HandOff::prompt(text, run.pr.as_ref(), worktree);
            let done = self.launch(&tool, &dir, &prompt, &run.id)?;
            run.external = Some(ExternalRun::new(tool.id, dir.display().to_string(), tool.style, done));
            let said = match tool.style {
                HandOffStyle::Terminal => "Opened in a terminal window with the task. This page updates when it commits and when it exits.".to_string(),
                HandOffStyle::App => format!("Opened on the folder. The task is on your clipboard: paste it into {}. This page updates when it commits.", tool.name),
            };
            run.events = vec![JobEvent::new(JobEventKind::Started, None, tool.name, said)];
            Ok(())
        }
        .await;
        match opened {
            Ok(()) => {
                let id = run.id.clone();
                self.with_repo(epoch, |s| {
                    s.insert_run(run);
                    s.watch_external(&id);
                })?;
                Some(id)
            }
            Err(message) => {
                let short: String = message.chars().take(200).collect();
                self.with(|s| s.toast(ToastKind::Error, format!("Couldn't open {}", tool.name), short));
                None
            }
        }
    }

    /// Opens a run's folder in a tool, to carry on there by hand. Nothing more is tracked.
    pub fn open_run_in(&self, run_id: &str, tool: &str) {
        let Some(tool) = Harness::named(tool) else { return };
        let found = self.read(|s| {
            let run = s.r.job_run(run_id)?;
            let dir = run.worktree.clone().or_else(|| s.r.repo.as_ref().map(|r| r.url.display().to_string()))?;
            let task = run.task.clone().unwrap_or_else(|| run.title.clone());
            Some((dir, HandOff::prompt(&task, run.pr.as_ref(), run.branch.is_some())))
        });
        let Some((dir, prompt)) = found else { return };
        let launched = self.launch(&tool, Path::new(&dir), &prompt, &format!("{run_id}-{}", tool.id));
        self.with(|s| match launched {
            Ok(_) => s.toast(ToastKind::Info, format!("Opened in {}", tool.name), "The task is on your clipboard.".to_string()),
            Err(e) => s.toast(ToastKind::Error, format!("Couldn't open {}", tool.name), e),
        });
    }

    async fn external_info(&self, run: &JobRun, dir: &str) -> Info {
        let push_to = run.push_to.as_deref().or(run.branch.as_deref());
        match &run.base {
            Some(base) => JobWorktree::info(Path::new(dir), base, push_to).await,
            None => Info::default(),
        }
    }

    /// Looks at the folder every few seconds while the run is open: new commits are reported as they land, and a terminal tool's
    /// exit ends the run.
    async fn watch(&self, id: String, epoch: u64, stop: CancelToken) {
        loop {
            let run = self.read(|s| {
                s.r.job_run(&id).filter(|r| s.epoch == epoch && r.status == JobStatus::Running && r.base.is_some()).cloned()
            });
            let Some((run, ext)) = run.and_then(|r| r.external.clone().map(|e| (r, e))) else { break };
            let info = self.external_info(&run, &ext.dir).await;
            if stop.is_cancelled() {
                break;
            }
            let exited = ext.done_file.as_ref().is_some_and(|f| Path::new(f).exists());
            self.with_repo(epoch, |s| {
                let seen = s.r.job_run(&id).and_then(|r| r.external.as_ref()).map(|e| e.seen).unwrap_or(0);
                let news = HandOff::news(&info.commits, seen).to_vec();
                s.r.worktree_info.insert(id.clone(), info.clone());
                s.mark(Slice::Runs);
                if !news.is_empty() {
                    for line in news.iter().rev() {
                        s.append_job_event(&id, JobEvent::new(JobEventKind::Tool, None, "Commit", line.clone()));
                    }
                    let count = info.commits.len();
                    s.update_run(&id, |r| {
                        if let Some(e) = &mut r.external {
                            e.seen = count;
                        }
                    });
                    let name = Harness::named(&ext.tool).map(|h| h.name).unwrap_or("The tool");
                    let body = if news.len() == 1 {
                        news[0].chars().skip(8).take(120).collect()
                    } else {
                        format!("{} commits on {}", news.len(), run.title)
                    };
                    self.host.notify(&format!("{name} committed"), &body);
                }
            });
            if exited {
                self.end_external(&id, epoch, true).await;
                break;
            }
            tokio::select! {
                _ = stop.cancelled() => break,
                _ = tokio::time::sleep(Duration::from_secs(8)) => {}
            }
        }
        self.with_repo(epoch, |s| s.external_watch.remove(&id));
    }

    /// Ends a handed-off run: by the tool exiting, or by you saying it is done.
    pub async fn end_external(&self, id: &str, epoch: u64, exited: bool) {
        let Some(run) = self.read(|s| s.r.job_run(id).filter(|r| s.epoch == epoch && r.status == JobStatus::Running).cloned()) else { return };
        let Some(ext) = run.external.clone() else { return };
        let name = Harness::named(&ext.tool).map(|h| h.name).unwrap_or("The tool");
        let info = self.external_info(&run, &ext.dir).await;
        let plural = |n: usize| if n == 1 { "" } else { "s" };
        let (commits, dirty) = (info.commits.len(), info.dirty.len());
        let what = if commits == 0 {
            if dirty == 0 {
                "It left no changes.".to_string()
            } else {
                format!("It left {dirty} uncommitted file{}.", plural(dirty))
            }
        } else {
            let tail = if dirty == 0 {
                String::new()
            } else {
                format!(" {dirty} file{} uncommitted.", if dirty == 1 { " is" } else { "s are" })
            };
            format!("It made {commits} commit{}.{tail}", plural(commits))
        };
        let how = if exited { format!("{name} exited.") } else { "You marked this done.".to_string() };
        let body = format!("{how} {what}");
        self.with_repo(epoch, |s| {
            // Someone else may have ended it while the folder was being read.
            if s.r.job_run(id).map(|r| r.status) != Some(JobStatus::Running) {
                return;
            }
            let output = match &run.branch {
                Some(branch) => write_summary(&body, branch, &info.commits, &info.stat, run.push_to.as_deref()),
                None => body.clone(),
            };
            s.r.worktree_info.insert(id.to_string(), info.clone());
            s.update_run(id, |r| {
                r.status = JobStatus::Done;
                r.finished_at = Some(Utc::now());
                if let Some(e) = &mut r.external {
                    e.seen = commits;
                }
                r.output = Some(output);
            });
            if let Some(watch) = s.external_watch.get(id) {
                watch.cancel();
            }
            if exited {
                self.host.notify(&format!("{name} finished"), &format!("{}. {what}", run.title));
                s.toast(ToastKind::Success, format!("{name} finished"), what.clone());
            }
        });
    }
}

impl State {
    pub fn watch_external(&mut self, id: &str) {
        if self.external_watch.contains_key(id) || self.r.job_run(id).is_none_or(|r| r.external.is_none()) {
            return;
        }
        let stop = CancelToken::new();
        self.external_watch.insert(id.to_string(), stop.clone());
        let (id, epoch) = (id.to_string(), self.epoch);
        self.spawn(move |app| async move { app.watch(id, epoch, stop).await });
    }

    pub fn finish_external(&mut self, id: &str) {
        let (id, epoch) = (id.to_string(), self.epoch);
        self.spawn(move |app| async move { app.end_external(&id, epoch, false).await });
    }

    /// Watches again, after a restart, whatever was still out with another tool.
    pub fn resume_external_watches(&mut self) {
        let out: Vec<String> =
            self.r.job_runs.iter().filter(|r| r.status == JobStatus::Running && r.external.is_some()).map(|r| r.id.clone()).collect();
        for id in out {
            self.watch_external(&id);
        }
    }
}
