//! Port of `Harness.swift`.
//!
//! Handing work to an agent tool that is already on this computer. The tool runs in its own window, under its own account
//! and settings; this app only opens it in the right folder with the task, and then watches that folder for what the tool
//! does. Opening the window is the app's job.

use serde::{Deserialize, Serialize};

use crate::jobs::PRSummary;

/// How the tool is opened. A terminal tool takes the task as its first prompt and tells us when it exits. An app is opened
/// on the folder with the task on the clipboard, and only its commits tell us anything.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum HandOffStyle {
    Terminal,
    App,
}

/// Which shell the terminal window's script is written for.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ScriptKind {
    Zsh,
    Bash,
    PowerShell,
}

impl ScriptKind {
    pub const fn current() -> ScriptKind {
        if cfg!(windows) {
            ScriptKind::PowerShell
        } else if cfg!(target_os = "macos") {
            ScriptKind::Zsh
        } else {
            ScriptKind::Bash
        }
    }

    /// The extension a script file needs.
    pub fn extension(self) -> &'static str {
        match self {
            ScriptKind::Zsh => "command",
            ScriptKind::Bash => "sh",
            ScriptKind::PowerShell => "ps1",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Harness {
    pub id: &'static str,
    pub name: &'static str,
    pub style: HandOffStyle,
    /// The binary, for a terminal tool.
    pub command: Option<&'static str>,
    /// The application's name, for an app: the bundle in /Applications on macOS.
    pub app: Option<&'static str>,
    /// The command that opens an app on a folder where there are no bundles (Linux, Windows).
    pub launcher: Option<&'static str>,
    /// What comes between the command and the task. The task itself is passed as one quoted argument.
    pub prompt_flag: &'static [&'static str],
}

const fn terminal(id: &'static str, name: &'static str, prompt_flag: &'static [&'static str]) -> Harness {
    Harness { id, name, style: HandOffStyle::Terminal, command: Some(id), app: None, launcher: None, prompt_flag }
}

const fn app(id: &'static str, name: &'static str, app: &'static str, launcher: Option<&'static str>) -> Harness {
    Harness { id, name, style: HandOffStyle::App, command: None, app: Some(app), launcher, prompt_flag: &[] }
}

impl Harness {
    pub const KNOWN: [Harness; 7] = [
        terminal("claude", "Claude Code", &[]),
        terminal("codex", "Codex", &[]),
        terminal("opencode", "OpenCode", &["--prompt"]),
        app("cursor", "Cursor", "Cursor", Some("cursor")),
        app("conductor", "Conductor", "Conductor", None),
        app("zed", "Zed", "Zed", Some("zed")),
        app("vscode", "VS Code", "Visual Studio Code", Some("code")),
    ];

    pub fn named(id: &str) -> Option<Harness> {
        Self::KNOWN.into_iter().find(|h| h.id == id)
    }

    /// The known tools that are installed. `has_command` says whether a binary is on the search path; `has_app` whether
    /// the application is there (off macOS, test the tool's `launcher` instead).
    pub fn detect(has_command: impl Fn(&str) -> bool, has_app: impl Fn(&str) -> bool) -> Vec<Harness> {
        Self::KNOWN.into_iter().filter(|h| h.command.is_some_and(&has_command) || h.app.is_some_and(&has_app)).collect()
    }

    /// Quotes a string for a POSIX shell: wrapped in single quotes, with any single quote inside closed, escaped and
    /// reopened.
    pub fn quote(s: &str) -> String {
        format!("'{}'", s.replace('\'', r"'\''"))
    }

    /// Quotes a string for PowerShell, which treats curly single quotes as quotes too: each is doubled.
    pub fn quote_powershell(s: &str) -> String {
        let mut out = String::from("'");
        for c in s.chars() {
            out.push(c);
            if matches!(c, '\'' | '\u{2018}' | '\u{2019}' | '\u{201A}' | '\u{201B}') {
                out.push(c);
            }
        }
        out.push('\'');
        out
    }

    /// The script a terminal window runs: go to the folder, start the tool with the task, and when the tool exits write its
    /// status to `done` so the app knows. The task is read from a file, so nothing in it is ever parsed by the shell.
    ///
    /// PowerShell cannot pass a many-lined task to a `.cmd` shim, so there the tool is told to read the file.
    pub fn script(&self, kind: ScriptKind, dir: &str, prompt_file: &str, done_file: &str) -> Option<String> {
        let command = self.command.filter(|_| self.style == HandOffStyle::Terminal)?;
        let name = self.name;
        let words = |last: &str| [command].iter().chain(self.prompt_flag).copied().chain([last]).collect::<Vec<_>>().join(" ");
        let shell = match kind {
            ScriptKind::Zsh => "zsh",
            ScriptKind::Bash => "bash",
            ScriptKind::PowerShell => {
                let ask = format!("Read the file {prompt_file} and do the task written in it.");
                let call = words(&Self::quote_powershell(&ask));
                let (dir, done) = (Self::quote_powershell(dir), Self::quote_powershell(done_file));
                return Some(format!(
                    "Set-Location -LiteralPath {dir}\nif (-not $?) {{ exit 1 }}\n{call}\nSet-Content -LiteralPath {done} -Value $LASTEXITCODE\nWrite-Host\nWrite-Host \"{name} has exited. forkhand has been told. You can close this window.\"\n"
                ));
            }
        };
        let call = words("\"$TASK\"");
        let (dir, prompt, done) = (Self::quote(dir), Self::quote(prompt_file), Self::quote(done_file));
        Some(format!(
            "#!/bin/{shell} -l\ncd {dir} || exit 1\nTASK=\"$(cat {prompt})\"\n{call}\necho $? > {done}\necho\necho \"{name} has exited. forkhand has been told. You can close this window.\"\n"
        ))
    }
}

/// A run that happens in another tool. Kept on the run so it can be watched again after the app restarts.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ExternalRun {
    /// `Harness.id`.
    pub tool: String,
    pub dir: String,
    pub style: HandOffStyle,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub done_file: Option<String>,
    /// Commits already reported.
    pub seen: usize,
}

impl ExternalRun {
    pub fn new(tool: impl Into<String>, dir: impl Into<String>, style: HandOffStyle, done_file: Option<String>) -> Self {
        Self { tool: tool.into(), dir: dir.into(), style, done_file, seen: 0 }
    }
}

pub struct HandOff;

impl HandOff {
    /// What the other tool is told: the task, where it is, and the two house rules that keep its work reviewable from here.
    pub fn prompt(task: &str, pr: Option<&PRSummary>, worktree: bool) -> String {
        let mut out = vec![task.trim().to_string()];
        if let Some(pr) = pr {
            out.push(format!(
                "Context: this folder is checked out at pull request #{}, \"{}\" ({} into {}).",
                pr.number, pr.title, pr.head, pr.base
            ));
        }
        out.push(
            if worktree {
                "You are in a git worktree on its own branch. Commit your work here when it is done. Do not push."
            } else {
                "This is the main checkout. Read and answer; do not change files unless asked to above."
            }
            .to_string(),
        );
        out.join("\n\n")
    }

    /// What changed since the last look, as the lines to report. `commits` is newest first.
    pub fn news(commits: &[String], seen: usize) -> &[String] {
        &commits[..commits.len().saturating_sub(seen)]
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::jobs::{JobKind, JobRun, JobStatus};
    use crate::run_ledger::RunLedger;

    #[test]
    fn only_installed_tools_are_offered() {
        let found = Harness::detect(|c| c == "claude", |a| a == "Cursor");
        assert_eq!(found.iter().map(|h| h.id).collect::<Vec<_>>(), ["claude", "cursor"]);
        assert!(Harness::detect(|_| false, |_| false).is_empty());
    }

    #[test]
    fn the_script_never_lets_the_shell_read_the_task() {
        let script = |id: &str, dir: &str, prompt: &str, done: &str| {
            Harness::named(id).unwrap().script(ScriptKind::Zsh, dir, prompt, done)
        };
        let s = script("opencode", "/tmp/it's here", "/tmp/p.txt", "/tmp/d").unwrap();
        assert!(s.contains(r"cd '/tmp/it'\''s here' || exit 1"));
        assert!(s.contains("TASK=\"$(cat '/tmp/p.txt')\""));
        assert!(s.contains("opencode --prompt \"$TASK\""));
        assert!(s.contains("echo $? > '/tmp/d'"));
        assert!(script("claude", "/a", "/p", "/d").unwrap().contains("\nclaude \"$TASK\"\n"));
        assert_eq!(script("cursor", "/a", "/p", "/d"), None);
    }

    #[test]
    fn the_windows_script_quotes_for_powershell() {
        let codex = Harness::named("codex").unwrap();
        let s = codex.script(ScriptKind::PowerShell, "C:\\it's \u{2019}here", "C:\\p.txt", "C:\\d").unwrap();
        assert!(s.starts_with("Set-Location -LiteralPath 'C:\\it''s \u{2019}\u{2019}here'\n"));
        assert!(s.contains("\ncodex 'Read the file C:\\p.txt and do the task written in it.'\n"));
        assert!(s.contains("Set-Content -LiteralPath 'C:\\d' -Value $LASTEXITCODE"));
    }

    #[test]
    fn the_prompt_says_where_it_is_and_what_not_to_do() {
        let run: PRSummary = serde_json::from_value(serde_json::json!({
            "number": 7, "title": "Add a cap", "author": "ann", "head": "ann/cap", "base": "main", "additions": 1, "deletions": 0
        }))
        .unwrap();
        let w = HandOff::prompt(" Fix the clamp \n", Some(&run), true);
        assert!(w.starts_with("Fix the clamp\n\n"));
        assert!(w.contains("pull request #7"));
        assert!(w.contains("Do not push."));
        assert!(HandOff::prompt("Why?", None, false).contains("do not change files"));
    }

    #[test]
    fn only_new_commits_are_reported_and_handed_off_work_takes_no_slot() {
        let commits = ["c3", "c2", "c1"].map(String::from);
        assert_eq!(HandOff::news(&commits, 1), ["c3", "c2"]);
        assert!(HandOff::news(&commits[2..], 1).is_empty());
        let mut mine = JobRun::new(JobKind::ReviewPR, Some(1), "a");
        let mut theirs = JobRun::new(JobKind::Custom, Some(1), "b");
        theirs.external = Some(ExternalRun::new("cursor", "/x", HandOffStyle::App, None));
        mine.status = JobStatus::Running;
        theirs.status = JobStatus::Running;
        let running = RunLedger::running(&[mine, theirs.clone()]);
        assert_eq!(running.iter().map(|r| r.title.as_str()).collect::<Vec<_>>(), ["a"]);
        let back: JobRun = serde_json::from_slice(&serde_json::to_vec(&theirs).unwrap()).unwrap();
        assert_eq!(back.external, theirs.external);
    }
}
