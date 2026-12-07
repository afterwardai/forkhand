//! Port of `Process.swift`: every external command goes through here.
//!
//! Arguments are always a list, never a shell string. Programs are looked up on an augmented `PATH`, because apps started from the
//! Finder, Start menu or a desktop launcher get a minimal one.
//!
//! Cancelling: pass a [`CancelToken`] in [`CaptureOptions`] to stop a run and still get what it printed, or simply drop the future,
//! which kills the process. These functions need a Tokio runtime (Tauri's async runtime is one).

use std::collections::HashSet;
use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::process::{ExitStatus, Stdio};
use std::sync::OnceLock;
use std::time::Duration;

use tokio::io::{AsyncRead, AsyncReadExt, AsyncWriteExt};
use tokio::process::Command;
pub use tokio_util::sync::CancellationToken as CancelToken;

/// A command that could not be run, or that exited with a failure.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
#[error("{command} failed ({status}): {}", .stderr.trim())]
pub struct CommandError {
    pub command: String,
    pub status: i32,
    pub stderr: String,
}

/// Everything a command printed, whether or not it succeeded.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Output {
    /// The exit code; the signal number when a signal ended it; 127 when it could not be started.
    pub status: i32,
    pub stdout: String,
    pub stderr: String,
    pub timed_out: bool,
}

/// The optional arguments of `Shell.capture` and `Shell.stream`.
#[derive(Debug, Clone)]
pub struct CaptureOptions {
    pub stdin: Option<String>,
    pub timeout: Duration,
    /// Added to (and overriding) the inherited environment.
    pub env: Vec<(String, String)>,
    pub cancel: Option<CancelToken>,
}

impl Default for CaptureOptions {
    fn default() -> Self {
        Self { stdin: None, timeout: Duration::from_secs(300), env: Vec::new(), cancel: None }
    }
}

impl CaptureOptions {
    pub fn timeout(secs: u64) -> Self {
        Self { timeout: Duration::from_secs(secs), ..Self::default() }
    }
    pub fn stdin(mut self, text: impl Into<String>) -> Self {
        self.stdin = Some(text.into());
        self
    }
    pub fn env(mut self, key: impl Into<String>, value: impl Into<String>) -> Self {
        self.env.push((key.into(), value.into()));
        self
    }
    pub fn cancel(mut self, token: CancelToken) -> Self {
        self.cancel = Some(token);
        self
    }
}

/// How long a stopped process gets to end before it is killed outright.
const KILL_GRACE: Duration = Duration::from_secs(2);

pub struct Shell;

impl Shell {
    /// Runs a program found on `PATH` and returns its stdout; a non-zero exit is an error.
    pub async fn run<S: AsRef<str>>(exe: &str, args: &[S], cwd: &Path) -> Result<String, CommandError> {
        let args: Vec<&str> = args.iter().map(AsRef::as_ref).collect();
        let options = CaptureOptions {
            // `Shell.run` has no time limit in the Swift app.
            timeout: Duration::MAX,
            env: vec![("GIT_TERMINAL_PROMPT".into(), "0".into()), ("LC_ALL".into(), "C.UTF-8".into())],
            ..CaptureOptions::default()
        };
        let out = execute(exe, &args, cwd, options, None).await;
        if out.status == 0 {
            return Ok(out.stdout);
        }
        let command = std::iter::once(exe).chain(args.iter().copied()).take(3).collect::<Vec<_>>().join(" ");
        Err(CommandError { command, status: out.status, stderr: out.stderr })
    }

    /// Runs a command with optional stdin and a time limit, and returns whatever it printed even when it fails.
    /// `claude` reports errors as JSON on stdout with a non-zero exit, so an error value would lose the reason.
    pub async fn capture<S: AsRef<str>>(exe: &str, args: &[S], cwd: &Path, options: CaptureOptions) -> Output {
        let args: Vec<&str> = args.iter().map(AsRef::as_ref).collect();
        execute(exe, &args, cwd, options, None).await
    }

    /// Like `capture`, but hands each non-empty line of stdout to `on_line` as it arrives, so a long run can be followed while it
    /// happens. The returned output still holds everything that was printed.
    pub async fn stream<S: AsRef<str>>(
        exe: &str,
        args: &[S],
        cwd: &Path,
        options: CaptureOptions,
        mut on_line: impl FnMut(&str) + Send,
    ) -> Output {
        let args: Vec<&str> = args.iter().map(AsRef::as_ref).collect();
        execute(exe, &args, cwd, options, Some(&mut on_line)).await
    }
}

type LineSink<'a> = &'a mut (dyn FnMut(&str) + Send);

async fn execute(exe: &str, args: &[&str], cwd: &Path, options: CaptureOptions, on_line: Option<LineSink<'_>>) -> Output {
    let failed = |message: String| Output { status: 127, stderr: message, ..Output::default() };
    let path = search_path();
    let Some(program) = find_program_in(exe, &path) else {
        return failed(format!("{exe}: No such file or directory"));
    };

    let mut command = Command::new(program);
    command
        .args(args)
        .current_dir(cwd)
        .env("PATH", path)
        // Never take git's optional locks (e.g. the index refresh `git status` does). This app inspects
        // repositories that agents are actively writing to, and must not make their git commands fail.
        .env("GIT_OPTIONAL_LOCKS", "0")
        .envs(options.env.iter().map(|(k, v)| (k, v)))
        .stdin(if options.stdin.is_some() { Stdio::piped() } else { Stdio::null() })
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .kill_on_drop(true);
    // Its own process group, so stopping it also stops what it started.
    #[cfg(unix)]
    command.process_group(0);
    #[cfg(windows)]
    command.creation_flags(0x0800_0000); // CREATE_NO_WINDOW

    let mut child = match command.spawn() {
        Ok(c) => c,
        Err(e) => return failed(e.to_string()),
    };
    let mut group = GroupGuard::new(child.id());
    let stdin = child.stdin.take();
    let stdout = child.stdout.take();
    let stderr = child.stderr.take();

    let mut out = Vec::new();
    let mut err = Vec::new();
    let mut timed_out = false;
    let status = {
        let input = async {
            if let (Some(mut pipe), Some(text)) = (stdin, options.stdin.as_deref()) {
                // A program that exits without reading is not an error here.
                let _ = pipe.write_all(text.as_bytes()).await;
                let _ = pipe.shutdown().await;
            }
        };
        let work = async {
            let (_, _, _, status) = tokio::join!(input, read_lines(stdout, &mut out, on_line), read_all(stderr, &mut err), child.wait());
            status
        };
        tokio::pin!(work);

        let cancel = options.cancel.clone();
        let cancelled = async move {
            match cancel {
                Some(t) => t.cancelled_owned().await,
                None => std::future::pending().await,
            }
        };
        let deadline = async {
            if options.timeout == Duration::MAX {
                std::future::pending::<()>().await
            } else {
                tokio::time::sleep(options.timeout).await
            }
        };

        let finished = tokio::select! {
            s = &mut work => Some(s),
            _ = cancelled => None,
            _ = deadline => { timed_out = true; None }
        };
        match finished {
            Some(s) => s.ok(),
            None => {
                group.terminate();
                match tokio::time::timeout(KILL_GRACE, &mut work).await {
                    Ok(s) => s.ok(),
                    Err(_) => {
                        group.kill();
                        tokio::time::timeout(KILL_GRACE, &mut work).await.ok().and_then(Result::ok)
                    }
                }
            }
        }
    };
    group.disarm();

    Output {
        status: status.map_or(-1, exit_code),
        stdout: String::from_utf8_lossy(&out).into_owned(),
        stderr: String::from_utf8_lossy(&err).into_owned(),
        timed_out,
    }
}

async fn read_all(pipe: Option<impl AsyncRead + Unpin>, into: &mut Vec<u8>) {
    if let Some(mut pipe) = pipe {
        let _ = pipe.read_to_end(into).await;
    }
}

async fn read_lines(pipe: Option<impl AsyncRead + Unpin>, all: &mut Vec<u8>, mut on_line: Option<LineSink<'_>>) {
    let Some(mut pipe) = pipe else { return };
    let mut chunk = [0u8; 8192];
    let mut start = 0;
    let mut emit = |line: &[u8]| {
        let line = line.strip_suffix(b"\r").filter(|_| cfg!(windows)).unwrap_or(line);
        if let (false, Some(sink)) = (line.is_empty(), on_line.as_mut()) {
            sink(&String::from_utf8_lossy(line));
        }
    };
    loop {
        let n = match pipe.read(&mut chunk).await {
            Ok(0) | Err(_) => break,
            Ok(n) => n,
        };
        let mut scanned = all.len();
        all.extend_from_slice(&chunk[..n]);
        while let Some(i) = all[scanned..].iter().position(|&b| b == b'\n') {
            let end = scanned + i;
            emit(&all[start..end]);
            start = end + 1;
            scanned = start;
        }
    }
    emit(&all[start..]);
}

fn exit_code(status: ExitStatus) -> i32 {
    if let Some(code) = status.code() {
        return code;
    }
    #[cfg(unix)]
    {
        use std::os::unix::process::ExitStatusExt;
        if let Some(signal) = status.signal() {
            return signal;
        }
    }
    -1
}

/// Stops the child's whole process group; also on drop, so an abandoned future leaves nothing running.
struct GroupGuard {
    pid: Option<u32>,
}

impl GroupGuard {
    fn new(pid: Option<u32>) -> Self {
        Self { pid }
    }
    fn disarm(&mut self) {
        self.pid = None;
    }
    #[cfg(unix)]
    fn signal(&self, signal: i32) {
        if let Some(pid) = self.pid.and_then(|p| i32::try_from(p).ok()).filter(|p| *p > 1) {
            // SAFETY: `kill` takes plain integers; a negative pid addresses the group this child leads.
            unsafe { libc::kill(-pid, signal) };
        }
    }
    #[cfg(unix)]
    fn terminate(&self) {
        self.signal(libc::SIGTERM);
    }
    #[cfg(unix)]
    fn kill(&self) {
        self.signal(libc::SIGKILL);
    }
    #[cfg(windows)]
    fn terminate(&self) {
        self.kill();
    }
    #[cfg(windows)]
    fn kill(&self) {
        use std::os::windows::process::CommandExt;
        if let Some(pid) = self.pid {
            let _ = std::process::Command::new("taskkill")
                .args(["/T", "/F", "/PID", &pid.to_string()])
                .creation_flags(0x0800_0000)
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .status();
        }
    }
}

impl Drop for GroupGuard {
    fn drop(&mut self) {
        if self.pid.is_some() {
            self.terminate();
        }
    }
}

// MARK: finding programs

/// The `PATH` commands run with: the inherited one, then the login shell's (macOS and Linux), then the usual install locations.
pub fn search_path() -> OsString {
    static PATH: OnceLock<OsString> = OnceLock::new();
    PATH.get_or_init(|| {
        let mut dirs: Vec<PathBuf> = std::env::var_os("PATH").map(|p| std::env::split_paths(&p).collect()).unwrap_or_default();
        if let Some(p) = login_shell_path() {
            dirs.extend(std::env::split_paths(&p));
        }
        dirs.extend(fallback_dirs());
        let mut seen = HashSet::new();
        dirs.retain(|d| !d.as_os_str().is_empty() && seen.insert(d.clone()));
        std::env::join_paths(dirs).unwrap_or_else(|_| std::env::var_os("PATH").unwrap_or_default())
    })
    .clone()
}

fn fallback_dirs() -> Vec<PathBuf> {
    let mut dirs = Vec::new();
    let home = dirs::home_dir();
    if cfg!(windows) {
        if let Some(roaming) = dirs::config_dir() {
            dirs.push(roaming.join("npm"));
        }
        for var in ["ProgramFiles", "ProgramFiles(x86)"] {
            if let Some(root) = std::env::var_os(var).map(PathBuf::from) {
                dirs.push(root.join("Git").join("cmd"));
                dirs.push(root.join("GitHub CLI"));
            }
        }
    } else {
        dirs.extend(["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"].map(PathBuf::from));
    }
    if let Some(home) = home {
        dirs.push(home.join(".local").join("bin"));
        dirs.push(home.join(".claude").join("local"));
    }
    dirs
}

/// What `PATH` is in a login shell, so tools installed by Homebrew, nvm and the like are found. `None` on Windows or on any trouble.
fn login_shell_path() -> Option<OsString> {
    if cfg!(windows) {
        return None;
    }
    let shell = std::env::var_os("SHELL")?;
    let mut child = std::process::Command::new(shell)
        .args(["-l", "-c", "command printenv PATH"])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .ok()?;
    let mut pipe = child.stdout.take()?;
    let (send, receive) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        let mut text = String::new();
        let _ = std::io::Read::read_to_string(&mut pipe, &mut text);
        let _ = send.send(text);
    });
    let text = receive.recv_timeout(Duration::from_secs(5));
    if text.is_err() {
        let _ = child.kill();
    }
    let _ = child.wait();
    // Profile scripts may print their own lines first.
    text.ok()?.lines().rev().find(|l| !l.trim().is_empty()).map(|l| OsString::from(l.trim()))
}

/// The full path of `name` on the search path, trying `.exe`, `.cmd` and `.bat` on Windows.
pub fn find_program(name: &str) -> Option<PathBuf> {
    find_program_in(name, &search_path())
}

fn find_program_in(name: &str, path: &std::ffi::OsStr) -> Option<PathBuf> {
    let direct = Path::new(name);
    if direct.components().count() > 1 {
        return executable(direct);
    }
    std::env::split_paths(path).find_map(|dir| executable(&dir.join(name)))
}

fn executable(candidate: &Path) -> Option<PathBuf> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let meta = std::fs::metadata(candidate).ok()?;
        (meta.is_file() && meta.permissions().mode() & 0o111 != 0).then(|| candidate.to_path_buf())
    }
    #[cfg(not(unix))]
    {
        if candidate.extension().is_some() && candidate.is_file() {
            return Some(candidate.to_path_buf());
        }
        ["exe", "cmd", "bat"].iter().find_map(|ext| {
            let mut with = candidate.as_os_str().to_owned();
            with.push(".");
            with.push(ext);
            let with = PathBuf::from(with);
            with.is_file().then_some(with)
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Instant;

    fn tmp() -> PathBuf {
        std::env::temp_dir()
    }

    #[tokio::test]
    async fn a_missing_program_says_so_with_127() {
        let out = Shell::capture("forkhand-no-such-tool", &["x"], &tmp(), CaptureOptions::default()).await;
        assert_eq!(out.status, 127);
        assert!(out.stderr.contains("No such file"));
        let err = Shell::run("forkhand-no-such-tool", &["a", "b", "c"], &tmp()).await.unwrap_err();
        assert_eq!(err.command, "forkhand-no-such-tool a b");
        assert_eq!(err.status, 127);
    }

    #[test]
    fn the_error_reads_like_the_swift_one() {
        let e = CommandError { command: "git push".into(), status: 1, stderr: "  rejected\n".into() };
        assert_eq!(e.to_string(), "git push failed (1): rejected");
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn stdin_env_and_exit_status_come_through() {
        let out = Shell::capture(
            "sh",
            &["-c", "cat; printf %s \"$FH_TEST\" >&2; exit 3"],
            &tmp(),
            CaptureOptions::timeout(20).stdin("hello").env("FH_TEST", "there"),
        )
        .await;
        assert_eq!((out.status, out.stdout.as_str(), out.stderr.as_str(), out.timed_out), (3, "hello", "there", false));
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn a_stream_hands_over_each_line_and_keeps_everything() {
        let mut lines = Vec::new();
        let out = Shell::stream("printf", &["one\\n\\ntwo\\nlast"], &tmp(), CaptureOptions::default(), |l| lines.push(l.to_string())).await;
        assert_eq!(lines, ["one", "two", "last"]);
        assert_eq!(out.stdout, "one\n\ntwo\nlast");
        assert_eq!(out.status, 0);
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn a_stream_stops_when_it_is_cancelled() {
        let started = Instant::now();
        let token = CancelToken::new();
        let stop = token.clone();
        tokio::spawn(async move {
            tokio::time::sleep(Duration::from_millis(300)).await;
            stop.cancel();
        });
        let out = Shell::stream("sleep", &["30"], &tmp(), CaptureOptions::timeout(60).cancel(token), |_| {}).await;
        assert!(started.elapsed() < Duration::from_secs(10));
        assert_ne!(out.status, 0);
        assert!(!out.timed_out);
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn a_run_past_its_time_limit_is_stopped_with_what_it_started() {
        let started = Instant::now();
        let options = CaptureOptions { timeout: Duration::from_millis(300), ..CaptureOptions::default() };
        let out = Shell::capture("sh", &["-c", "sleep 30 & echo started; wait"], &tmp(), options).await;
        assert!(out.timed_out);
        assert_eq!(out.stdout, "started\n");
        assert!(started.elapsed() < Duration::from_secs(10));
    }

    #[tokio::test]
    async fn a_run_can_be_sent_to_another_thread() {
        fn send<T: Send>(_: &T) {}
        let cwd = tmp();
        let run = Shell::run("git", &["--version"], &cwd);
        send(&run);
        assert!(run.await.unwrap().starts_with("git version"));
    }
}
