//! Port of `SessionAnalysis.swift`.

use std::collections::BTreeSet;
use std::sync::LazyLock;

use chrono::{DateTime, Duration, Utc};
use regex::Regex;
use serde::{Deserialize, Serialize};

use crate::activity::GeneratedFiles;
use crate::sessions::{AgentSession, TestSummary};

/// A drive letter or UNC path: separators vary and case does not matter.
pub(crate) fn looks_windows(path: &str) -> bool {
    let b = path.as_bytes();
    path.starts_with(r"\\") || (b.len() >= 3 && b[0].is_ascii_alphabetic() && b[1] == b':' && (b[2] == b'\\' || b[2] == b'/'))
}

fn comparable(path: &str) -> String {
    if looks_windows(path) {
        path.replace('\\', "/").to_lowercase()
    } else {
        path.to_string()
    }
}

fn regex(pattern: &str) -> Regex {
    Regex::new(pattern).expect("a pattern written in this file")
}

// MARK: Redaction

static SECRETS: LazyLock<Vec<(Regex, &'static str)>> = LazyLock::new(|| {
    [
        (r"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----", "[redacted private key]"),
        (r"sk-ant-[A-Za-z0-9_\-]{16,}", "[redacted]"),
        (r"\bsk-[A-Za-z0-9]{20,}", "[redacted]"),
        (r"\bgh[pousr]_[A-Za-z0-9]{30,}", "[redacted]"),
        (r"\bgithub_pat_[A-Za-z0-9_]{30,}", "[redacted]"),
        (r"\bAKIA[0-9A-Z]{16}\b", "[redacted]"),
        (r"\bxox[abprs]-[A-Za-z0-9\-]{10,}", "[redacted]"),
        (r"\bAIza[0-9A-Za-z_\-]{30,}", "[redacted]"),
        (r"Bearer\s+[A-Za-z0-9._\-]{20,}", "Bearer [redacted]"),
        (r"(postgres(?:ql)?|mysql|mongodb(?:\+srv)?|redis)://([^:/\s@]+):([^@\s]+)@", "${1}://${2}:[redacted]@"),
        (r#"(?i)\b(password|passwd|secret|token|api[_\-]?key|access[_\-]?key)(\s*[:=]\s*)(['"]?)[^\s'",;]{6,}"#, "${1}${2}${3}[redacted]"),
    ]
    .into_iter()
    .map(|(pattern, template)| (regex(pattern), template))
    .collect()
});

/// Strips anything that looks like a credential before a transcript excerpt is shown, copied or stored.
pub struct Redactor;

impl Redactor {
    pub fn redact(text: &str) -> String {
        SECRETS.iter().fold(text.to_string(), |out, (re, template)| re.replace_all(&out, *template).into_owned())
    }
}

// MARK: Prompt cleaning

pub struct PromptCleaner;

impl PromptCleaner {
    /// The user's actual words from a raw message: wrapper tags and harness noise removed. `None` if nothing is left.
    /// `limit` defaults to 600.
    pub fn clean(raw: &str, limit: usize) -> Option<String> {
        static TAG: LazyLock<Regex> = LazyLock::new(|| regex(r"</?[A-Za-z_][\w:\-]*(\s[^>]*)?>"));
        let without_blocks = Self::remove_harness_blocks(raw);
        // Remaining wrapper tags keep their text.
        let without_tags = TAG.replace_all(&without_blocks, "");
        let t = without_tags.trim();
        if t.chars().count() < 4 || ["Caveat:", "[Request interrupted", "<local-command", "API Error"].iter().any(|n| t.starts_with(n)) {
            return None;
        }
        Some(Self::truncate(&Redactor::redact(t), limit))
    }

    /// Drops `<system-reminder>…</system-reminder>` and the like, text and all.
    fn remove_harness_blocks(raw: &str) -> String {
        static OPEN: LazyLock<Regex> =
            LazyLock::new(|| regex(r"<(system-reminder|ide_[a-z_]+|local-command-[a-z]+|command-[a-z]+)[^>]*>"));
        let (mut out, mut copied, mut from) = (String::new(), 0, 0);
        while let Some(open) = OPEN.captures_at(raw, from) {
            let whole = open.get(0).expect("group 0");
            let close = format!("</{}>", &open[1]);
            match raw[whole.end()..].find(&close) {
                Some(at) => {
                    out.push_str(&raw[copied..whole.start()]);
                    copied = whole.end() + at + close.len();
                    from = copied;
                }
                None => from = whole.start() + 1,
            }
        }
        out.push_str(&raw[copied..]);
        out
    }

    pub fn truncate(s: &str, limit: usize) -> String {
        let Some((end, _)) = s.char_indices().nth(limit) else { return s.to_string() };
        let cut = &s[..end];
        match cut.rfind(' ') {
            Some(space) if cut[..space].chars().count() > limit / 2 => format!("{}…", &cut[..space]),
            _ => format!("{cut}…"),
        }
    }
}

// MARK: Tests run by an agent

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum TestResult {
    Passed,
    Failed,
    Unknown,
}

pub struct TestRunner;

impl TestRunner {
    fn segments(command: &str) -> Vec<String> {
        let (mut out, mut current) = (Vec::new(), String::new());
        let mut chars = command.chars().peekable();
        while let Some(c) = chars.next() {
            if (c == '&' || c == '|') && chars.peek() == Some(&c) {
                chars.next();
                out.push(std::mem::take(&mut current));
            } else if c == ';' || c == '|' {
                out.push(std::mem::take(&mut current));
            } else {
                current.push(c);
            }
        }
        out.push(current);
        out
    }

    pub fn is_test_command(command: &str) -> bool {
        // A test runner at the start of a shell segment, so `gh pr create --body "ran cargo test"` or `grep vitest` don't count.
        static RUNNER: LazyLock<Regex> = LazyLock::new(|| {
            regex(r"^((npx|bunx|pnpm\s+exec|pnpm\s+dlx|yarn|uv\s+run|python3?\s+-m|poetry\s+run)\s+)?(cargo\s+(test|nextest)\b|(npm|pnpm|yarn|bun)\s+(run\s+)?test\b|pytest\b|go\s+test\b|swift\s+test\b|vitest\b|jest\b|mvn\s+test\b|gradle\w*\s+test\b|\./gradlew\s+test\b|make\s+test\b)")
        });
        // Leading `FOO=bar`, `time`, `timeout 600`.
        static PREFIX: LazyLock<Regex> = LazyLock::new(|| regex(r"^([A-Za-z_][A-Za-z0-9_]*=\S*|time|timeout\s+\d+\w*)\s+"));
        Self::segments(command).iter().any(|segment| {
            let mut t = segment.trim();
            while let Some(m) = PREFIX.find(t) {
                t = &t[m.end()..];
            }
            RUNNER.is_match(t)
        })
    }

    /// Pass or fail from what the runner printed. A tool result's own error flag is not used: it stays false for failing tests.
    pub fn result(output: &str) -> TestResult {
        let positive = |pattern: &str| {
            regex(pattern).captures_iter(output).any(|c| c.get(1).and_then(|n| n.as_str().parse::<u64>().ok()).is_some_and(|n| n > 0))
        };
        let has = |pattern: &str| regex(pattern).is_match(output);

        // Failure signals first: any one of them wins.
        if has(r"test result: FAILED") || positive(r"(\d+) failed;") // cargo
            || has(r"error\[E\d+\]") || has(r"error: could not compile") // rust compile error
            || positive(r"(\d+) failed\b") // pytest, jest, vitest
            || has(r"(?m)^(FAIL|--- FAIL)\b") // go
            || positive(r"with (\d+) failures?")
        // swift
        {
            return TestResult::Failed;
        }
        // Success signals.
        if has(r"test result: ok\.")
            || positive(r"(\d+) passed")
            || has(r"(?m)^ok\s")
            || positive(r"Executed (\d+) tests?, with 0 failures")
        {
            return TestResult::Passed;
        }
        TestResult::Unknown
    }
}

// MARK: Linking sessions to work

pub struct SessionLinker;

fn newest_first(mut sessions: Vec<AgentSession>) -> Vec<AgentSession> {
    sessions.sort_by_key(|s| std::cmp::Reverse(s.end));
    sessions
}

fn on_branch(s: &AgentSession, branch: &str) -> bool {
    s.branches.iter().chain(&s.pushed).any(|b| b == branch)
}

impl SessionLinker {
    /// Sessions that opened, updated or pushed this pull request: matched by PR number the agent recorded, or by branch.
    pub fn sessions_for_pr(all: &[AgentSession], number: i64, branch: Option<&str>) -> Vec<AgentSession> {
        newest_first(all.iter().filter(|s| s.prs.contains(&number) || branch.is_some_and(|b| on_branch(s, b))).cloned().collect())
    }

    /// Sessions that worked inside a worktree: by directory, or by the branch checked out there.
    pub fn sessions_for_worktree(all: &[AgentSession], path: &str, branch: Option<&str>) -> Vec<AgentSession> {
        let path = comparable(path);
        let inside = format!("{path}/");
        let there = |s: &AgentSession| s.cwd.as_deref().map(comparable).is_some_and(|c| c == path || c.starts_with(&inside));
        newest_first(all.iter().filter(|s| there(s) || branch.is_some_and(|b| on_branch(s, b))).cloned().collect())
    }

    /// Sessions active around the time a commit was made. There is no structured commit event in a transcript, so this
    /// is a best guess: callers should say "probably". `branches` (where the commit lives) narrows it when known.
    /// `slack` defaults to 600 seconds.
    pub fn sessions_for_commit(all: &[AgentSession], date: DateTime<Utc>, branches: &[String], slack: Duration) -> Vec<AgentSession> {
        let overlapping: Vec<&AgentSession> = all.iter().filter(|s| s.start - slack <= date && date <= s.end + slack).collect();
        let narrowed: Vec<&AgentSession> =
            overlapping.iter().copied().filter(|s| branches.iter().any(|b| on_branch(s, b))).collect();
        let chosen = if narrowed.is_empty() { overlapping } else { narrowed };
        newest_first(chosen.into_iter().cloned().collect())
    }

    /// A file path from the PR matches a file path the agent edited (the agent's may be absolute).
    pub fn same_path(pr_path: &str, session_path: &str) -> bool {
        let (pr, session) = if looks_windows(session_path) {
            (pr_path.to_lowercase(), comparable(session_path))
        } else {
            (pr_path.to_string(), session_path.to_string())
        };
        session == pr || session.ends_with(&format!("/{pr}"))
    }
}

// MARK: Evidence: does the work match the intent?

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Level {
    Good,
    Info,
    Warn,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct EvidenceItem {
    pub level: Level,
    pub title: String,
    pub detail: String,
}

impl EvidenceItem {
    fn new(level: Level, title: &str, detail: impl Into<String>) -> Self {
        Self { level, title: title.to_string(), detail: detail.into() }
    }
}

pub struct IntentEvidence;

fn plural(n: usize) -> &'static str {
    if n == 1 {
        ""
    } else {
        "s"
    }
}

impl IntentEvidence {
    /// Facts worth knowing before approving agent work, drawn only from what the transcript recorded and the PR changed.
    pub fn build(sessions: &[AgentSession], pr_files: &[String], now: DateTime<Utc>) -> Vec<EvidenceItem> {
        if sessions.is_empty() {
            return vec![EvidenceItem::new(
                Level::Info,
                "No agent session found",
                "No local transcript is linked to this branch, so this was written by hand, on another machine, or by a tool that isn't recorded.",
            )];
        }
        let mut out = Vec::new();

        // Tests.
        let runs: i64 = sessions.iter().map(|s| s.tests.runs).sum();
        let latest: Option<&TestSummary> =
            sessions.iter().filter(|s| s.tests.last_at.is_some()).max_by_key(|s| s.tests.last_at).map(|s| &s.tests);
        let times = plural(usize::try_from(runs).unwrap_or(0));
        out.push(if runs == 0 {
            EvidenceItem::new(
                Level::Warn,
                "No tests were run",
                format!("The agent never ran a test command in the linked session{}.", plural(sessions.len())),
            )
        } else {
            match latest.and_then(|t| t.last_result) {
                Some(TestResult::Failed) => {
                    let command = latest.and_then(|t| t.last_command.as_ref()).map(|c| format!(" (`{c}`)")).unwrap_or_default();
                    EvidenceItem::new(
                        Level::Warn,
                        "The last test run failed",
                        format!("{runs} test run{times} in all, and the most recent one did not pass{command}."),
                    )
                }
                Some(TestResult::Passed) => {
                    EvidenceItem::new(Level::Good, "Tests passed", format!("{runs} test run{times}; the most recent passed."))
                }
                _ => EvidenceItem::new(
                    Level::Info,
                    "Tests ran, result unclear",
                    format!("{runs} test run{times}, but the output didn't show a clear pass or fail."),
                ),
            }
        });

        // Scope: what the agent edited versus what the PR contains.
        if !pr_files.is_empty() {
            let edited: BTreeSet<&str> = sessions.iter().flat_map(|s| s.files_edited.iter().map(String::as_str)).collect();
            let outside: Vec<&str> = edited
                .iter()
                .copied()
                .filter(|e| !pr_files.iter().any(|p| SessionLinker::same_path(p, e)) && !Self::is_noise(e))
                .collect();
            let untouched: Vec<&str> = pr_files
                .iter()
                .map(String::as_str)
                .filter(|p| !edited.iter().any(|e| SessionLinker::same_path(p, e)) && !GeneratedFiles::is_generated(p))
                .collect();
            if !outside.is_empty() {
                out.push(EvidenceItem::new(
                    Level::Info,
                    "Edited files that aren't in this PR",
                    format!(
                        "{} file{}: {}. They may have been reverted, or belong to another PR.",
                        outside.len(),
                        plural(outside.len()),
                        Self::list(&outside, 3)
                    ),
                ));
            }
            if !untouched.is_empty() {
                out.push(EvidenceItem::new(
                    Level::Warn,
                    "Changes the agent didn't make",
                    format!(
                        "{} of {} files in this PR were never edited in the linked sessions: {}. They were changed by hand, by another session, or by a command.",
                        untouched.len(),
                        pr_files.len(),
                        Self::list(&untouched, 3)
                    ),
                ));
            }
        }

        // Still going?
        if sessions.iter().map(|s| s.end).max().is_some_and(|end| now - end < Duration::minutes(15)) {
            out.push(EvidenceItem::new(Level::Info, "The agent may still be working", "The session was active in the last 15 minutes."));
        }
        out
    }

    fn is_noise(path: &str) -> bool {
        let path = comparable(path);
        path.contains("/.claude/")
            || path.starts_with(".claude/")
            || path.starts_with("/tmp/")
            || path.starts_with("/private/tmp/")
            || (looks_windows(&path) && path.contains("/appdata/local/temp/"))
            || (path.ends_with(".md") && path.contains("plan"))
    }

    fn list(items: &[&str], max: usize) -> String {
        let shown = items.iter().take(max).map(|i| format!("`{i}`")).collect::<Vec<_>>().join(", ");
        if items.len() > max {
            format!("{shown} and {} more", items.len() - max)
        } else {
            shown
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn at(seconds: i64) -> DateTime<Utc> {
        DateTime::from_timestamp(seconds, 0).unwrap()
    }

    fn strings(list: &[&str]) -> Vec<String> {
        list.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn test_output_classification() {
        use TestResult::{Failed, Passed, Unknown};
        for (output, expected) in [
            ("test result: ok. 12 passed; 0 failed", Passed),
            ("test result: ok. 12 passed; 0 failed\ntest result: FAILED. 1 passed; 2 failed", Failed),
            ("error[E0308]: mismatched types", Failed),
            ("==== 2 failed, 40 passed in 3.2s ====", Failed),
            ("==== 40 passed in 3.2s ====", Passed),
            ("Tests:       1 failed, 5 passed, 6 total", Failed),
            ("--- FAIL: TestX (0.00s)\nFAIL", Failed),
            ("ok  \tpkg/x\t0.012s", Passed),
            ("Executed 12 tests, with 0 failures (0 unexpected)", Passed),
            ("Executed 12 tests, with 2 failures", Failed),
            ("compiling…", Unknown),
        ] {
            assert_eq!(TestRunner::result(output), expected, "{output}");
        }
        assert!(TestRunner::is_test_command("cd x && cargo test -p order --lib"));
        assert!(TestRunner::is_test_command("pnpm run test"));
        assert!(TestRunner::is_test_command("RUST_LOG=debug cargo nextest run && echo done"));
        assert!(TestRunner::is_test_command("cd web && npx vitest run"));
        assert!(!TestRunner::is_test_command("gh pr create --body \"ran cargo test and pytest\""));
        assert!(!TestRunner::is_test_command("grep -n vitest package.json"));
        assert!(!TestRunner::is_test_command("cargo build"));
        assert!(!TestRunner::is_test_command("git commit -m 'add tests'"));
    }

    #[test]
    fn redactor_removes_credentials_but_not_prose() {
        let secrets = [
            "sk-ant-api03-abcdefghijklmnopqrstuvwx",
            "ghp_abcdefghijklmnopqrstuvwxyz0123456789",
            "AKIAABCDEFGHIJKLMNOP",
            "Bearer abcdefghijklmnopqrstuvwxyz012345",
            "xoxb-1234567890-abcdef",
            "api_key = 'zzzzzzzzzzzz'",
        ];
        for s in secrets {
            assert!(!Redactor::redact(&format!("use {s} now")).contains(&s[s.len() - 10..]), "{s}");
        }
        assert_eq!(Redactor::redact("postgres://app:s3cretpw@db.internal/x"), "postgres://app:[redacted]@db.internal/x");
        assert!(Redactor::redact("-----BEGIN RSA PRIVATE KEY-----\nabc\n-----END RSA PRIVATE KEY-----").contains("[redacted private key]"));
        let prose = "Rename the token bucket to leaky bucket and fix the password field label.";
        assert_eq!(Redactor::redact(prose), prose);
    }

    #[test]
    fn prompt_cleaning() {
        let clean = |s: &str| PromptCleaner::clean(s, 600);
        assert_eq!(clean("<system-reminder>x</system-reminder>"), None);
        assert_eq!(clean("Caveat: The messages below were generated by the user while running local commands"), None);
        assert_eq!(clean("[Request interrupted by user]"), None);
        assert_eq!(clean("<pasted_content id=\"1\">Fix the tests</pasted_content>").as_deref(), Some("Fix the tests"));
        assert_eq!(clean("hi"), None);
        assert!(clean(&"word ".repeat(400)).unwrap().ends_with('…'));
    }

    #[test]
    fn linking_by_pr_branch_worktree_and_time() {
        let s = |id: &str, prs: &[i64], branches: &[&str], cwd: &str, start: i64, end: i64| {
            let mut a = AgentSession::new(id, format!("/t/{id}.jsonl"), at(start), at(end));
            a.prs = prs.to_vec();
            a.branches = strings(branches);
            a.cwd = Some(cwd.to_string());
            a
        };
        let all = [
            s("a", &[7], &["claude/x"], "/r/wt-a", 0, 100),
            s("b", &[], &["claude/x"], "/r/wt-a/sub", 200, 300),
            s("c", &[9], &["other"], "/r/wt-c", 1000, 1100),
        ];
        let ids = |list: Vec<AgentSession>| list.into_iter().map(|s| s.id).collect::<Vec<_>>();
        let none: [&str; 0] = [];
        // Newest first; b matches by branch.
        assert_eq!(ids(SessionLinker::sessions_for_pr(&all, 7, Some("claude/x"))), ["b", "a"]);
        assert_eq!(ids(SessionLinker::sessions_for_pr(&all, 9, None)), ["c"]);
        assert_eq!(ids(SessionLinker::sessions_for_worktree(&all, "/r/wt-a", None)), ["b", "a"]); // a subfolder counts
        assert_eq!(ids(SessionLinker::sessions_for_worktree(&all, "/r/wt", None)), none); // a name prefix is not a match
        let commit = |t: i64, branches: &[&str], slack: i64| {
            ids(SessionLinker::sessions_for_commit(&all, at(t), &strings(branches), Duration::seconds(slack)))
        };
        assert_eq!(commit(50, &[], 10), ["a"]);
        assert_eq!(commit(150, &[], 100), ["b", "a"]); // inside the slack of both
        assert_eq!(commit(150, &["claude/x"], 600), ["b", "a"]);
        assert_eq!(commit(5000, &[], 10), none);
        assert!(SessionLinker::same_path("rs/a.rs", "/r/wt/rs/a.rs"));
        assert!(!SessionLinker::same_path("rs/a.rs", "/r/wt/xrs/a.rs"));
        assert!(SessionLinker::same_path("rs/a.rs", r"C:\r\wt\rs\a.rs"));
    }

    #[test]
    fn evidence_from_sessions_and_pr_files() {
        let mut s = AgentSession::new("s", "/t/s.jsonl", at(0), at(3600));
        s.files_edited = strings(&["rs/a.rs", "rs/extra.rs", "/r/wt/.claude/notes.md"]);
        s.tests = TestSummary {
            runs: 3,
            failed_runs: 1,
            last_result: Some(TestResult::Failed),
            last_command: Some("cargo test".into()),
            last_at: Some(at(3000)),
        };
        let one = std::slice::from_ref(&s);
        let e = IntentEvidence::build(one, &strings(&["rs/a.rs", "rs/hand_edit.rs", "Cargo.lock"]), at(100_000));
        assert_eq!(
            e.iter().map(|e| e.title.as_str()).collect::<Vec<_>>(),
            ["The last test run failed", "Edited files that aren't in this PR", "Changes the agent didn't make"]
        );
        assert!(e[1].detail.contains("rs/extra.rs"));
        assert!(!e[1].detail.contains(".claude")); // harness files aren't scope creep
        assert!(e[2].detail.contains("rs/hand_edit.rs"));
        assert!(!e[2].detail.contains("Cargo.lock")); // generated files are never "hand edits"
        assert_eq!(e[0].level, Level::Warn);

        let mut passing = s.clone();
        passing.tests = TestSummary { runs: 2, last_result: Some(TestResult::Passed), last_at: Some(at(3000)), ..Default::default() };
        assert_eq!(IntentEvidence::build(&[passing], &[], at(100_000))[0].level, Level::Good);
        let mut none = s.clone();
        none.tests = TestSummary::default();
        assert_eq!(IntentEvidence::build(&[none], &[], at(100_000))[0].title, "No tests were run");
        assert_eq!(IntentEvidence::build(&[], &strings(&["a"]), Utc::now())[0].title, "No agent session found");
        assert!(IntentEvidence::build(one, &[], at(3700)).iter().any(|e| e.title == "The agent may still be working"));
    }
}
