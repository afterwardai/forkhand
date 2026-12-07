//! Port of `BoardMirror.swift`.
//!
//! Mirrors the local task board to a Vercel Board through the `vercel board` CLI, so teammates and agents on other
//! machines see the same tasks. It is off unless the repository's `.factory/board.yml` turns it on, because it sends task
//! text to Vercel. The local board stays the source of truth: a command that fails is reported and never stops local work.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

use crate::process::{find_program, CaptureOptions, Shell};
use crate::session_analysis::Redactor;
use crate::tasks::FactoryTask;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BoardConfig {
    pub enabled: bool,
    pub channel: String,
    /// One of the team's boards; empty means its default board.
    pub name: String,
    /// The Vercel team; empty means the project's or the login's default.
    pub scope: String,
    /// The name the app writes under ("forkhand via you").
    pub profile: String,
    /// Whether mirrored tasks may also go to the platforms the board syncs with (Slack, GitHub, Linear). Off by default.
    pub share_to_platforms: bool,
}

impl Default for BoardConfig {
    fn default() -> Self {
        Self {
            enabled: false,
            channel: "factory".into(),
            name: String::new(),
            scope: String::new(),
            profile: "forkhand".into(),
            share_to_platforms: false,
        }
    }
}

impl BoardConfig {
    pub const PATH: &'static str = "board.yml";
    pub const STARTER: &'static str = r#"# Mirror this repository's tasks to a Vercel Board, so teammates and agents elsewhere see them.
# This sends each task's title, brief, questions and results to Vercel. Diffs and code are never sent.
enabled: false
channel: factory          # the board channel tasks are posted in
profile: forkhand       # the name the app writes under
# name: General           # one of the team's boards; leave out for the default
# scope: acme             # the Vercel team; leave out for the project's or your default
share_to_platforms: false # true also sends tasks to the Slack, GitHub or Linear threads the board syncs with"#;

    /// Reads the file. Unknown keys are reported, and a bad value keeps the safe default.
    pub fn parse(text: &str) -> (BoardConfig, Vec<String>) {
        let mut c = BoardConfig::default();
        let mut problems = Vec::new();
        for raw in text.split('\n') {
            let line = raw.split(" #").next().unwrap_or(raw).trim();
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            let Some((key, value)) = line.split_once(':') else { continue };
            let (key, value) = (key.trim(), value.trim_matches([' ', '"', '\'']));
            match key {
                "enabled" => c.enabled = value == "true",
                "channel" if value.is_empty() || value.contains(' ') => {
                    problems.push("channel must be one word, such as factory or dev/tasks".into());
                }
                "channel" => c.channel = value.into(),
                "name" => c.name = value.into(),
                "scope" => c.scope = value.into(),
                "profile" => {
                    let ok = value.chars().next().is_some_and(char::is_alphabetic)
                        && value.chars().count() <= 32
                        && value.chars().all(|c| c.is_alphanumeric() || c == '-');
                    if ok {
                        c.profile = value.into();
                    } else {
                        problems.push("profile must start with a letter and use up to 32 letters, numbers and hyphens".into());
                    }
                }
                "share_to_platforms" => c.share_to_platforms = value == "true",
                _ => problems.push(format!("Unknown setting: {key}")),
            }
        }
        (c, problems)
    }
}

/// One thing to tell the board.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum BoardOp {
    Whoami,
    Create { key: String, text: String, labels: BTreeMap<String, String>, needs: Vec<String>, claim: bool },
    Claim(String),
    Renew(String),
    Block { id: String, question: String, kind: String },
    Reply { id: String, text: String },
    Unblock(String),
    Complete { id: String, result: String },
    Fail { id: String, reason: String },
    Reopen(String),
    Cancel { id: String, reason: String },
}

pub struct BoardCommand;

fn object(text: &str) -> Option<Map<String, Value>> {
    serde_json::from_str(text).ok()
}

const SIGNED_OUT: &str = "Not signed in to Vercel. Run `vercel login` in a terminal.";

impl BoardCommand {
    /// How long a claim is held before the board takes the task back. The app renews it while the task runs here.
    pub const LEASE: &'static str = "30m";
    /// A board message holds 10,000 characters.
    pub const LIMIT: usize = 9000;

    /// Secrets are removed and the text is kept inside what a message can hold. `max` is normally [`BoardCommand::LIMIT`].
    pub fn clean(text: &str, max: usize) -> String {
        let redacted = Redactor::redact(text);
        let t = redacted.trim();
        match t.char_indices().nth(max) {
            None => t.to_string(),
            Some(_) => format!("{}…", t.chars().take(max.saturating_sub(1)).collect::<String>()),
        }
    }

    /// What a task says on the board: its title, then its brief.
    pub fn text(task: &FactoryTask) -> String {
        let brief = task.brief.text();
        let text = if brief.is_empty() || brief == task.title { task.title.clone() } else { format!("{}\n\n{brief}", task.title) };
        Self::clean(&text, Self::LIMIT)
    }

    pub fn labels(task: &FactoryTask, repo: &str) -> BTreeMap<String, String> {
        let mut labels: BTreeMap<String, String> = [
            ("job", task.job.replace("custom:", "")),
            ("repo", repo.to_string()),
            ("source", "forkhand".to_string()),
        ]
        .map(|(k, v)| (k.to_string(), v))
        .into();
        if let Some(n) = task.pr_number {
            labels.insert("pr".into(), n.to_string());
        }
        labels
    }

    /// The arguments after `vercel`, for one operation. Every write is made as the app's profile.
    pub fn args(op: &BoardOp, c: &BoardConfig) -> Vec<String> {
        let mut a: Vec<String> = vec!["board".into()];
        let words = |a: &mut Vec<String>, list: &[&str]| a.extend(list.iter().map(|s| s.to_string()));
        match op {
            BoardOp::Whoami => words(&mut a, &["whoami", "--json"]),
            BoardOp::Create { key, text, labels, needs, claim } => {
                words(&mut a, &["tasks", "create", &c.channel, &Self::clean(text, Self::LIMIT)]);
                for (k, v) in labels {
                    words(&mut a, &["--label", &format!("{k}={v}")]);
                }
                for n in needs {
                    words(&mut a, &["--needs", n]);
                }
                if *claim {
                    words(&mut a, &["--claim", "--lease", Self::LEASE]);
                }
                words(&mut a, &["--idempotency-key", key, "--json"]);
                if !c.share_to_platforms {
                    words(&mut a, &["--no-sync"]);
                }
            }
            BoardOp::Claim(id) => words(&mut a, &["tasks", "claim", id, "--lease", Self::LEASE]),
            BoardOp::Renew(id) => words(&mut a, &["tasks", "renew", id]),
            BoardOp::Block { id, question, kind } => {
                words(&mut a, &["tasks", "block", id, &Self::clean(question, 400), "--kind", kind])
            }
            BoardOp::Reply { id, text } => {
                words(&mut a, &["reply", id, &Self::clean(text, Self::LIMIT)]);
                if !c.share_to_platforms {
                    words(&mut a, &["--no-sync"]);
                }
            }
            BoardOp::Unblock(id) => words(&mut a, &["tasks", "unblock", id]),
            BoardOp::Complete { id, result } => words(&mut a, &["tasks", "complete", id, &Self::clean(result, 2000)]),
            BoardOp::Fail { id, reason } => words(&mut a, &["tasks", "fail", id, &Self::clean(reason, 600)]),
            BoardOp::Reopen(id) => words(&mut a, &["tasks", "reopen", id]),
            BoardOp::Cancel { id, reason } => words(&mut a, &["tasks", "cancel", id, &Self::clean(reason, 300)]),
        }
        if !c.name.is_empty() {
            words(&mut a, &["--name", &c.name]);
        }
        if !c.scope.is_empty() {
            words(&mut a, &["--scope", &c.scope]);
        }
        words(&mut a, &["--as", &c.profile]);
        a
    }

    /// The ID `tasks create` printed. IDs are opaque, so this only finds the value; it never builds or changes one.
    pub fn task_id(output: &str) -> Option<String> {
        if let Some(o) = object(output) {
            let o = Value::Object(o);
            for d in [&o, &o["data"], &o["message"], &o["task"], &o["data"]["message"], &o["data"]["task"]] {
                let id = match &d["id"] {
                    Value::String(s) => s.clone(),
                    Value::Number(n) if n.is_i64() => n.to_string(),
                    _ => continue,
                };
                if !id.is_empty() {
                    return Some(id);
                }
            }
            if o["status"] == "error" {
                return None;
            }
        }
        if let Some(token) = output.split([' ', '\n', '\t', '"', ',', '\r']).find(|t| t.starts_with("msg_")) {
            return Some(token.trim_matches(['.', ':', ';', ')']).to_string());
        }
        let last = output.split('\n').map(str::trim).rfind(|l| !l.is_empty())?;
        (!last.contains(' ') && !last.starts_with('{') && !last.starts_with('}')).then(|| last.to_string())
    }

    /// What `whoami --json` says, in a line: the board and who the app writes as. Tolerant of shape, since the CLI is
    /// experimental.
    pub fn identity(whoami: &str) -> Option<String> {
        let o = Value::Object(object(whoami)?);
        let first = |d: &Value, keys: &[&str]| keys.iter().filter_map(|&k| d[k].as_str()).find(|s| !s.is_empty()).map(String::from);
        let board = first(&o["board"], &["name", "url", "id"]).or_else(|| first(&o, &["board", "boardName", "url"]));
        let who = first(&o["actor"], &["handle", "name", "id"]).or_else(|| first(&o, &["handle", "profile", "user", "name"]));
        let parts: Vec<String> =
            [board.map(|b| format!("Board {b}")), who.map(|w| format!("writing as {w}"))].into_iter().flatten().collect();
        (!parts.is_empty()).then(|| parts.join(", "))
    }

    /// A failure in words: the CLI's own reason when it gave one. With --json the CLI prints the failure as JSON, on either
    /// stream.
    pub fn failure(stderr: &str, stdout: &str) -> String {
        let short = |s: &str| s.chars().take(200).collect::<String>();
        for text in [stdout, stderr] {
            let Some(o) = object(text) else { continue };
            let Some(reason) = o.get("reason").and_then(Value::as_str) else { continue };
            return match reason {
                "login_required" => SIGNED_OUT.into(),
                "board_not_found" => "The board wasn't found. Check `name` and `scope` in .factory/board.yml.".into(),
                "task_claimed" => "Another agent on the board took this task.".into(),
                "claim_lost" => "The board gave this task back to its queue (its lease ran out).".into(),
                _ => o.get("message").and_then(Value::as_str).map_or_else(
                    || format!("The board refused it: {}.", reason.replace('_', " ")),
                    short,
                ),
            };
        }
        let text = if stderr.trim().is_empty() { stdout } else { stderr };
        let line = text.lines().find(|l| !l.trim().is_empty()).unwrap_or("The board command failed.");
        if line.to_lowercase().contains("not logged in") || line.to_lowercase().contains("login") {
            return SIGNED_OUT.into();
        }
        short(line)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
#[error("{message}")]
pub struct BoardFailure {
    pub message: String,
}

#[derive(Debug, Clone)]
pub struct BoardClient {
    pub repo: PathBuf,
    pub config: BoardConfig,
}

impl BoardClient {
    pub fn new(repo: impl Into<PathBuf>, config: BoardConfig) -> Self {
        Self { repo: repo.into(), config }
    }

    /// Is the Vercel CLI there? `Some` says how to get it.
    pub async fn cli_status(cwd: &Path) -> Option<&'static str> {
        let v = Shell::capture("vercel", &["--version"], cwd, CaptureOptions::timeout(20)).await;
        (v.status != 0).then_some("The Vercel CLI isn't installed. Run `npm install --global vercel@latest`, then `vercel login`.")
    }

    pub async fn run(&self, op: &BoardOp) -> Result<String, BoardFailure> {
        let mut args = BoardCommand::args(op, &self.config);
        // npm's Windows shim is a batch file, which cannot take an argument with a line break.
        let is_batch = find_program("vercel")
            .and_then(|p| p.extension().map(|e| e.eq_ignore_ascii_case("cmd") || e.eq_ignore_ascii_case("bat")))
            .unwrap_or(false);
        if is_batch {
            args = args.iter().map(|a| a.replace(['\r', '\n'], " ")).collect();
        }
        let out = Shell::capture("vercel", &args, &self.repo, CaptureOptions::timeout(60)).await;
        let failure = |message: String| Err(BoardFailure { message });
        if out.timed_out {
            return failure("The board took too long to answer.".into());
        }
        let failed_in_json = object(&out.stdout).is_some_and(|o| o.get("status").and_then(Value::as_str) == Some("error"));
        if out.status != 0 || failed_in_json {
            return failure(BoardCommand::failure(&out.stderr, &out.stdout));
        }
        Ok(out.stdout)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tasks::Brief;

    #[test]
    fn config_is_off_unless_the_file_turns_it_on() {
        let (starter, problems) = BoardConfig::parse(BoardConfig::STARTER);
        assert!(!starter.enabled);
        assert!(problems.is_empty());
        let (c, p) = BoardConfig::parse(
            "enabled: true\nchannel: dev/tasks   # where\nprofile: fx-1\nname: \"Security\"\nscope: acme\nshare_to_platforms: true\nnope: 1\n",
        );
        assert!(c.enabled);
        assert_eq!((c.channel.as_str(), c.profile.as_str()), ("dev/tasks", "fx-1"));
        assert_eq!((c.name.as_str(), c.scope.as_str()), ("Security", "acme"));
        assert!(c.share_to_platforms);
        assert_eq!(p, ["Unknown setting: nope"]);
        let (bad, problems) = BoardConfig::parse("profile: 9lives\nchannel: two words\n");
        assert_eq!(problems.len(), 2);
        assert_eq!((bad.profile.as_str(), bad.channel.as_str()), ("forkhand", "factory"));
    }

    fn words(list: &str) -> Vec<String> {
        list.split(' ').map(String::from).collect()
    }

    #[test]
    fn commands_are_written_as_the_profile_and_kept_off_other_platforms() {
        let mut c = BoardConfig::default();
        let text = "Fix CI · #3\n\nThe lint check fails.";
        let create = BoardCommand::args(
            &BoardOp::Create {
                key: "k1".into(),
                text: text.into(),
                labels: [("job", "fixCI"), ("pr", "3")].map(|(k, v)| (k.to_string(), v.to_string())).into(),
                needs: vec!["msg_a".into()],
                claim: true,
            },
            &c,
        );
        let mut expected = words("board tasks create factory");
        expected.push(text.into());
        expected.extend(words(
            "--label job=fixCI --label pr=3 --needs msg_a --claim --lease 30m --idempotency-key k1 --json --no-sync --as forkhand",
        ));
        assert_eq!(create, expected);
        assert_eq!(
            BoardCommand::args(&BoardOp::Claim("812".into()), &c),
            words("board tasks claim 812 --lease 30m --as forkhand")
        );
        let block = BoardOp::Block { id: "msg_1".into(), question: "100 or 500?".into(), kind: "needs_input".into() };
        let args = BoardCommand::args(&block, &c);
        assert_eq!(args[..4], words("board tasks block msg_1")[..]);
        assert_eq!(args[4..], ["100 or 500?", "--kind", "needs_input", "--as", "forkhand"]);
        let reply = BoardOp::Reply { id: "msg_1".into(), text: "100".into() };
        assert_eq!(BoardCommand::args(&reply, &c), words("board reply msg_1 100 --no-sync --as forkhand"));
        c.share_to_platforms = true;
        c.name = "Security".into();
        c.scope = "acme".into();
        assert_eq!(BoardCommand::args(&reply, &c), words("board reply msg_1 100 --name Security --scope acme --as forkhand"));
        assert_eq!(BoardCommand::args(&BoardOp::Whoami, &c)[..3], words("board whoami --json")[..]);
        let complete = BoardOp::Complete { id: "m".into(), result: "ok".into() };
        assert_eq!(BoardCommand::args(&complete, &BoardConfig::default())[..5], words("board tasks complete m ok")[..]);
    }

    #[test]
    fn text_is_redacted_and_capped() {
        let brief = Brief {
            done_when: "tests pass".into(),
            ..Brief::new("Use key sk-ant-api03-abcdefghijklmnopqrstuvwxyz0123456789 for it.")
        };
        let mut t = FactoryTask::new("Implement · limiter", "implement", None, brief, Vec::new());
        let text = BoardCommand::text(&t);
        assert!(text.starts_with("Implement · limiter\n\n"));
        assert!(!text.contains("abcdefghijklmnopqrstuvwxyz0123456789"));
        assert!(text.contains("Done when: tests pass"));
        assert_eq!(BoardCommand::clean(&"a".repeat(12000), BoardCommand::LIMIT).chars().count(), BoardCommand::LIMIT);
        t.pr_number = Some(7);
        let expected: BTreeMap<String, String> = [("job", "implement"), ("pr", "7"), ("repo", "acme"), ("source", "forkhand")]
            .map(|(k, v)| (k.to_string(), v.to_string()))
            .into();
        assert_eq!(BoardCommand::labels(&t, "acme"), expected);
    }

    #[test]
    fn reads_what_the_cli_prints() {
        let id = |s: &str| BoardCommand::task_id(s);
        assert_eq!(id("created msg_01HZX9 in factory\n").as_deref(), Some("msg_01HZX9"));
        assert_eq!(id("{\"id\":\"msg_abc\",\"state\":\"ready\"}").as_deref(), Some("msg_abc"));
        assert_eq!(id("\n812\n").as_deref(), Some("812"));
        assert_eq!(id("something went wrong here"), None);
        assert_eq!(
            BoardCommand::identity(r#"{"board":{"name":"General"},"actor":{"handle":"ada/forkhand"}}"#).as_deref(),
            Some("Board General, writing as ada/forkhand")
        );
        assert_eq!(BoardCommand::identity("nope"), None);
        assert_eq!(
            BoardCommand::failure("", r#"{"reason":"board_not_found","next":[]}"#),
            "The board wasn't found. Check `name` and `scope` in .factory/board.yml."
        );
        assert_eq!(BoardCommand::failure(r#"{"reason":"task_waiting"}"#, ""), "The board refused it: task waiting.");
        // What the real CLI prints when signed out: JSON on stdout, a banner on stderr.
        assert_eq!(
            BoardCommand::failure(
                "Vercel CLI 66.5.0",
                r#"{"status":"error","reason":"login_required","message":"You're not logged in to Vercel."}"#
            ),
            SIGNED_OUT
        );
        assert_eq!(id(r#"{"status":"error","reason":"login_required"}"#), None);
        assert_eq!(id(r#"{"status":"ok","data":{"message":{"id":"812"}}}"#).as_deref(), Some("812"));
        assert_eq!(id(r#"{"id":813}"#).as_deref(), Some("813"));
        assert!(BoardCommand::failure("Error: Not logged in. Run vercel login", "").contains("vercel login"));
    }
}
