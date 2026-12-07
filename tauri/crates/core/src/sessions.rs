//! Port of `Sessions.swift`.
//!
//! [`AgentSession`] serializes the way the Swift app's cache file does: dates are seconds since 2001-01-01.

use std::collections::BTreeMap;
use std::fs::File;
use std::io::{self, BufRead, BufReader, Seek, SeekFrom};
use std::path::Path;

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::session_analysis::{looks_windows, PromptCleaner, Redactor, TestResult, TestRunner};
use crate::swift_json::{from_reference, reference, reference_opt};

#[derive(Debug, Clone, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TokenUsage {
    pub input: i64,
    pub output: i64,
    pub cache_read: i64,
    pub cache_write: i64,
}

impl TokenUsage {
    pub fn total(&self) -> i64 {
        self.input + self.output + self.cache_read + self.cache_write
    }
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TestSummary {
    pub runs: i64,
    pub failed_runs: i64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_result: Option<TestResult>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_command: Option<String>,
    #[serde(default, with = "reference_opt", skip_serializing_if = "Option::is_none")]
    pub last_at: Option<DateTime<Utc>>,
}

/// One agent conversation, reduced to what a reviewer wants to know: what it was asked, what it said it did,
/// where it ran, which files it touched, which tests it ran, and which pull requests and branches it produced.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AgentSession {
    pub id: String,
    /// The transcript file.
    pub path: String,
    /// The session's own title, if it has one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    /// The first real prompt, cleaned and redacted.
    pub goal: String,
    /// The agent's last message, cleaned and redacted.
    pub outcome: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cwd: Option<String>,
    pub branches: Vec<String>,
    #[serde(with = "reference")]
    pub start: DateTime<Utc>,
    #[serde(with = "reference")]
    pub end: DateTime<Utc>,
    pub models: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub entrypoint: Option<String>,
    pub user_turns: i64,
    pub assistant_turns: i64,
    pub tool_counts: BTreeMap<String, i64>,
    pub files_edited: Vec<String>,
    pub tests: TestSummary,
    pub prs: Vec<i64>,
    pub pushed: Vec<String>,
    pub tokens: TokenUsage,
    /// Bytes of the transcript already read, so a growing file is only read from here on.
    pub scanned_bytes: u64,
}

impl AgentSession {
    pub fn new(id: impl Into<String>, path: impl Into<String>, start: DateTime<Utc>, end: DateTime<Utc>) -> Self {
        Self {
            id: id.into(),
            path: path.into(),
            title: None,
            goal: String::new(),
            outcome: String::new(),
            cwd: None,
            branches: Vec::new(),
            start,
            end,
            models: Vec::new(),
            entrypoint: None,
            user_turns: 0,
            assistant_turns: 0,
            tool_counts: BTreeMap::new(),
            files_edited: Vec::new(),
            tests: TestSummary::default(),
            prs: Vec::new(),
            pushed: Vec::new(),
            tokens: TokenUsage::default(),
            scanned_bytes: 0,
        }
    }

    /// Seconds from the first event to the last.
    pub fn duration(&self) -> f64 {
        ((self.end - self.start).num_milliseconds() as f64 / 1000.0).max(0.0)
    }

    pub fn display_title(&self) -> String {
        match &self.title {
            Some(title) => title.clone(),
            None if self.goal.is_empty() => "Untitled session".to_string(),
            None => PromptCleaner::truncate(&self.goal, 80),
        }
    }

    pub fn tool_call_total(&self) -> i64 {
        self.tool_counts.values().sum()
    }
}

/// Multi-MB lines are base64 screenshots and API blobs.
const LONGEST_LINE: usize = 4_000_000;
const EDIT_TOOLS: [&str; 4] = ["Edit", "Write", "MultiEdit", "NotebookEdit"];

/// Bash commands still waiting for their result, by tool use id.
type Pending = std::collections::HashMap<String, String>;

/// Reads a Claude Code transcript (JSON Lines). Only `user`, `assistant` and `custom-title` events are decoded; the rest
/// (API request blobs, attachments, snapshots) are skipped without parsing, which is most of the bytes.
pub struct SessionScanner;

impl SessionScanner {
    /// Scans `path`, continuing from `existing` if the file only grew. A shrunken or replaced file is read again from the top.
    pub fn scan(path: &Path, existing: Option<&AgentSession>) -> io::Result<Option<AgentSession>> {
        let mut file = File::open(path)?;
        let length = file.metadata()?.len();
        let name = path.to_string_lossy().into_owned();
        let existing = existing.filter(|s| s.scanned_bytes <= length && s.path == name);
        let mut session = existing.cloned();
        let mut consumed = existing.map_or(0, |s| s.scanned_bytes);
        file.seek(SeekFrom::Start(consumed))?;

        let mut reader = BufReader::with_capacity(64 * 1024, file);
        let mut pending = Pending::new();
        let mut line = Vec::new();
        loop {
            line.clear();
            let read = reader.read_until(b'\n', &mut line)?;
            if line.last() != Some(&b'\n') {
                break; // a partial last line waits for next time
            }
            consumed += read as u64;
            line.pop();
            if !line.is_empty() && line.len() < LONGEST_LINE && Self::wants_decoding(&line) {
                Self::ingest(&line, &mut session, &mut pending, path);
            }
        }
        if let Some(s) = &mut session {
            s.scanned_bytes = consumed;
            if s.start > s.end {
                // Never saw a timestamp: fall back to the file's date.
                let modified = std::fs::metadata(path).and_then(|m| m.modified()).map_or_else(|_| Utc::now(), DateTime::<Utc>::from);
                s.start = modified;
                s.end = modified;
            }
        }
        Ok(session)
    }

    fn wants_decoding(line: &[u8]) -> bool {
        let has = |needle: &str| line.windows(needle.len()).any(|w| w == needle.as_bytes());
        has(r#""type":"user""#) || has(r#""type":"assistant""#) || has(r#""type":"custom-title""#)
    }

    fn ingest(line: &[u8], session: &mut Option<AgentSession>, pending: &mut Pending, path: &Path) {
        let Ok(o) = serde_json::from_slice::<Value>(line) else { return };
        let Some(kind) = o["type"].as_str() else { return };
        let stamp = o["timestamp"].as_str().and_then(|t| DateTime::parse_from_rfc3339(t).ok()).map(|d| d.with_timezone(&Utc));

        // Some events (titles) carry no timestamp; start from an empty range so the first real one sets it.
        let s = session.get_or_insert_with(|| {
            let id = o["sessionId"]
                .as_str()
                .map_or_else(|| path.file_stem().unwrap_or_default().to_string_lossy().into_owned(), String::from);
            let distant_future = from_reference(63_113_904_000.0).unwrap_or(DateTime::<Utc>::MAX_UTC);
            let distant_past = from_reference(-63_114_076_800.0).unwrap_or(DateTime::<Utc>::MIN_UTC);
            AgentSession::new(id, path.to_string_lossy(), stamp.unwrap_or(distant_future), stamp.unwrap_or(distant_past))
        });
        if let Some(t) = stamp {
            s.start = s.start.min(t);
            s.end = s.end.max(t);
        }
        if kind == "custom-title" {
            if let Some(title) = o["customTitle"].as_str().filter(|t| !t.is_empty()) {
                s.title = Some(Redactor::redact(title));
            }
            return;
        }
        if s.cwd.is_none() {
            s.cwd = o["cwd"].as_str().map(String::from);
        }
        if let Some(b) = o["gitBranch"].as_str().filter(|b| !b.is_empty() && *b != "HEAD") {
            push_new(&mut s.branches, b);
        }
        if s.entrypoint.is_none() {
            s.entrypoint = o["entrypoint"].as_str().map(String::from);
        }
        let sidechain = o["isSidechain"].as_bool().unwrap_or(false);
        let message = &o["message"];
        let content = &message["content"];

        if kind == "assistant" {
            if !sidechain {
                s.assistant_turns += 1;
            }
            if let Some(m) = message["model"].as_str().filter(|m| *m != "<synthetic>") {
                push_new(&mut s.models, m);
            }
            let usage = &message["usage"];
            let count = |key: &str| usage[key].as_i64().unwrap_or(0);
            s.tokens.input += count("input_tokens");
            s.tokens.output += count("output_tokens");
            s.tokens.cache_read += count("cache_read_input_tokens");
            s.tokens.cache_write += count("cache_creation_input_tokens");
            for block in content.as_array().into_iter().flatten() {
                match block["type"].as_str() {
                    Some("text") if !sidechain => {
                        if let Some(cleaned) = block["text"].as_str().and_then(|t| PromptCleaner::clean(t, 900)) {
                            s.outcome = cleaned;
                        }
                    }
                    Some("tool_use") => {
                        let name = block["name"].as_str().unwrap_or("?");
                        *s.tool_counts.entry(name.to_string()).or_insert(0) += 1;
                        let input = &block["input"];
                        if EDIT_TOOLS.contains(&name) {
                            if let Some(p) = input["file_path"].as_str().or_else(|| input["notebook_path"].as_str()) {
                                let relative = Self::relative(p, s.cwd.as_deref());
                                push_new(&mut s.files_edited, &relative);
                            }
                        }
                        if name == "Bash" {
                            if let (Some(id), Some(command)) = (block["id"].as_str(), input["command"].as_str()) {
                                pending.insert(id.to_string(), command.to_string());
                            }
                        }
                    }
                    _ => {}
                }
            }
            return;
        }

        // type == "user"
        if let Some(text) = content.as_str() {
            if !sidechain {
                if let Some(goal) = PromptCleaner::clean(text, 600) {
                    Self::note_user_prompt(goal, s);
                }
            }
            return;
        }
        let tool_result = &o["toolUseResult"];
        let mut saw_result = false;
        for block in content.as_array().into_iter().flatten() {
            match block["type"].as_str() {
                Some("text") if !sidechain => {
                    if let Some(goal) = block["text"].as_str().and_then(|t| PromptCleaner::clean(t, 600)) {
                        Self::note_user_prompt(goal, s);
                    }
                }
                Some("tool_result") => {
                    saw_result = true;
                    let Some(command) = block["tool_use_id"].as_str().and_then(|id| pending.remove(id)) else { continue };
                    if !TestRunner::is_test_command(&command) {
                        continue;
                    }
                    let output = format!("{} {}", Self::result_text(&block["content"]), tool_result["stdout"].as_str().unwrap_or(""));
                    let result = TestRunner::result(&output);
                    s.tests.runs += 1;
                    if result == TestResult::Failed {
                        s.tests.failed_runs += 1;
                    }
                    s.tests.last_result = Some(result);
                    let first = command.split('\n').find(|l| !l.is_empty()).unwrap_or(&command);
                    s.tests.last_command = Some(PromptCleaner::truncate(&Redactor::redact(first), 80));
                    s.tests.last_at = stamp;
                }
                _ => {}
            }
        }
        if saw_result {
            let operation = &tool_result["gitOperation"];
            if let Some(n) = operation["pr"]["number"].as_i64() {
                if !s.prs.contains(&n) {
                    s.prs.push(n);
                }
            }
            if let Some(b) = operation["push"]["branch"].as_str() {
                push_new(&mut s.pushed, b);
            }
        }
    }

    fn note_user_prompt(cleaned: String, session: &mut AgentSession) {
        session.user_turns += 1;
        if session.goal.is_empty() {
            session.goal = cleaned;
        }
    }

    fn result_text(content: &Value) -> String {
        match content {
            Value::String(s) => s.clone(),
            Value::Array(parts) => parts.iter().filter_map(|p| p["text"].as_str()).collect::<Vec<_>>().join("\n"),
            _ => String::new(),
        }
    }

    /// `path` below `cwd`, if it is. Windows paths come back with forward slashes, matching how git names files.
    fn relative(path: &str, cwd: Option<&str>) -> String {
        let Some(cwd) = cwd else { return path.to_string() };
        if looks_windows(path) {
            let (path, cwd) = (path.replace('\\', "/"), cwd.replace('\\', "/"));
            let prefix = format!("{cwd}/");
            return match path.get(..prefix.len()) {
                Some(head) if head.eq_ignore_ascii_case(&prefix) => path[prefix.len()..].to_string(),
                _ => path,
            };
        }
        path.strip_prefix(cwd).and_then(|rest| rest.strip_prefix('/')).unwrap_or(path).to_string()
    }
}

fn push_new(list: &mut Vec<String>, value: &str) {
    if !list.iter().any(|v| v == value) {
        list.push(value.to_string());
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    // Lines shaped like the real transcripts: compact JSON, one event per line, many event types we must skip.
    pub(crate) fn lines() -> Vec<&'static str> {
        vec![
            r#"{"type":"custom-title","customTitle":"Send the cap in the dispatch body","sessionId":"s1"}"#,
            r#"{"type":"api-request","sessionId":"s1","blob":"xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"}"#,
            r#"{"type":"user","sessionId":"s1","isSidechain":false,"cwd":"/r/wt","gitBranch":"claude/x","timestamp":"2026-11-19T04:00:00.000Z","message":{"role":"user","content":"<system-reminder>ignore me</system-reminder>"}}"#,
            r#"{"type":"user","sessionId":"s1","isSidechain":false,"cwd":"/r/wt","gitBranch":"claude/x","entrypoint":"claude-desktop","timestamp":"2026-11-19T04:01:00.000Z","message":{"role":"user","content":"Add the cap to the dispatch body. password=hunter2hunter2 please"}}"#,
            r#"{"type":"assistant","sessionId":"s1","cwd":"/r/wt","gitBranch":"claude/x","timestamp":"2026-11-19T04:02:00.000Z","message":{"role":"assistant","model":"claude-opus-5-5","usage":{"input_tokens":10,"output_tokens":20,"cache_read_input_tokens":100,"cache_creation_input_tokens":5},"content":[{"type":"text","text":"I'll add it now."},{"type":"tool_use","id":"t1","name":"Edit","input":{"file_path":"/r/wt/rs/a.rs"}},{"type":"tool_use","id":"t2","name":"Bash","input":{"command":"cargo test -p order"}}]}}"#,
            r#"{"type":"user","sessionId":"s1","cwd":"/r/wt","gitBranch":"claude/x","timestamp":"2026-11-19T04:03:00.000Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t2","content":"running 4 tests\ntest result: FAILED. 3 passed; 1 failed; 0 ignored"}]},"toolUseResult":{"stdout":"","stderr":"","interrupted":false}}"#,
            r#"{"type":"assistant","sessionId":"s1","cwd":"/r/wt","gitBranch":"claude/x","timestamp":"2026-11-19T04:04:00.000Z","message":{"role":"assistant","model":"claude-opus-5-5","usage":{"input_tokens":1,"output_tokens":2},"content":[{"type":"tool_use","id":"t3","name":"Bash","input":{"command":"cargo test -p order"}},{"type":"tool_use","id":"t4","name":"Bash","input":{"command":"gh pr create --title x"}}]}}"#,
            r#"{"type":"user","sessionId":"s1","cwd":"/r/wt","gitBranch":"claude/x","timestamp":"2026-11-19T04:05:00.000Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t3","content":"test result: ok. 4 passed; 0 failed"}]},"toolUseResult":{"stdout":"","interrupted":false}}"#,
            r#"{"type":"user","sessionId":"s1","cwd":"/r/wt","gitBranch":"claude/x","timestamp":"2026-11-19T04:06:00.000Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t4","content":"https://github.com/o/r/pull/3471"}]},"toolUseResult":{"stdout":"","gitOperation":{"pr":{"action":"created","number":3471,"url":"https://github.com/o/r/pull/3471"},"push":{"branch":"claude/x"}}}}"#,
            r#"{"type":"assistant","sessionId":"s1","cwd":"/r/wt","gitBranch":"claude/x","timestamp":"2026-11-19T04:07:00.000Z","message":{"role":"assistant","model":"claude-opus-5-5","usage":{"input_tokens":1,"output_tokens":1},"content":[{"type":"text","text":"Done. The cap is sent and the tests pass."}]}}"#,
        ]
    }

    fn write(lines: &[&str], path: &Path, trailing_newline: bool) {
        std::fs::write(path, lines.join("\n") + if trailing_newline { "\n" } else { "" }).unwrap();
    }

    #[test]
    fn scan_extracts_what_a_reviewer_needs() {
        let dir = tempfile::tempdir().unwrap();
        let f = dir.path().join("s1.jsonl");
        write(&lines(), &f, true);
        let s = SessionScanner::scan(&f, None).unwrap().unwrap();
        assert_eq!(s.id, "s1");
        assert_eq!(s.title.as_deref(), Some("Send the cap in the dispatch body"));
        assert_eq!(s.goal, "Add the cap to the dispatch body. password=[redacted] please"); // credential-shaped value removed
        assert_eq!(s.user_turns, 1); // the system-reminder-only message isn't a prompt
        assert_eq!(s.assistant_turns, 3);
        assert_eq!(s.cwd.as_deref(), Some("/r/wt"));
        assert_eq!(s.branches, ["claude/x"]);
        assert_eq!(s.models, ["claude-opus-5-5"]);
        assert_eq!(s.entrypoint.as_deref(), Some("claude-desktop"));
        assert_eq!(s.files_edited, ["rs/a.rs"]); // relative to the session's directory
        assert_eq!(s.tool_counts.get("Bash"), Some(&3));
        assert_eq!(s.tests.runs, 2);
        assert_eq!(s.tests.failed_runs, 1);
        assert_eq!(s.tests.last_result, Some(TestResult::Passed)); // the later run passed
        assert_eq!(s.prs, [3471]);
        assert_eq!(s.pushed, ["claude/x"]);
        assert_eq!(s.outcome, "Done. The cap is sent and the tests pass.");
        assert_eq!(s.tokens.input, 12);
        assert_eq!(s.tokens.cache_read, 100);
        assert_eq!(s.tokens.cache_write, 5);
        assert!((s.duration() - 7.0 * 60.0).abs() <= 1.0);
    }

    #[test]
    fn growing_file_is_resumed_without_double_counting() {
        let dir = tempfile::tempdir().unwrap();
        let f = dir.path().join("s1.jsonl");
        let all = lines();
        // The last line is half-written, as it can be while an agent is working.
        let mut half = all[..all.len() - 1].to_vec();
        half.push(&all[all.len() - 1][..40]);
        write(&half, &f, false);
        let first = SessionScanner::scan(&f, None).unwrap().unwrap();
        assert_eq!(first.assistant_turns, 2);
        assert_eq!(first.outcome, "I'll add it now.");
        write(&all, &f, true); // now complete
        let second = SessionScanner::scan(&f, Some(&first)).unwrap().unwrap();
        assert_eq!(second.assistant_turns, 3);
        assert_eq!(second.user_turns, 1);
        assert_eq!(second.tests.runs, 2);
        assert_eq!(second.outcome, "Done. The cap is sent and the tests pass.");
        assert_eq!(second.prs, [3471]);
    }

    #[test]
    fn windows_paths_are_made_relative() {
        assert_eq!(SessionScanner::relative(r"C:\work\wt\src\a.rs", Some(r"c:\work\wt")), "src/a.rs");
        assert_eq!(SessionScanner::relative(r"C:\other\a.rs", Some(r"C:\work\wt")), "C:/other/a.rs");
        assert_eq!(SessionScanner::relative("/r/wtx/a.rs", Some("/r/wt")), "/r/wtx/a.rs");
    }
}
