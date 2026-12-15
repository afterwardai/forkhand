//! Runs one program with a time limit.

use std::fs::File;
use std::io::{self, Read, Seek, Write};
use std::path::Path;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

pub struct Output {
    /// -1 when the program was killed or timed out.
    pub code: i32,
    pub text: String,
}

/// Output goes to a file, so a chatty program cannot block on a full pipe.
pub fn run(
    mut command: Command,
    dir: &Path,
    log: &Path,
    input: &str,
    limit: Duration,
) -> io::Result<Output> {
    let out = File::options()
        .create(true)
        .truncate(true)
        .read(true)
        .write(true)
        .open(log)?;
    command
        .current_dir(dir)
        .stdin(Stdio::piped())
        .stdout(out.try_clone()?)
        .stderr(out.try_clone()?);
    #[cfg(unix)]
    std::os::unix::process::CommandExt::process_group(&mut command, 0);
    let mut child = command.spawn()?;
    if let Some(mut stdin) = child.stdin.take() {
        // A program that exits without reading is not an error.
        let _ = stdin.write_all(input.as_bytes());
    }
    let started = Instant::now();
    let code = loop {
        if let Some(status) = child.try_wait()? {
            break status.code().unwrap_or(-1);
        }
        if started.elapsed() > limit {
            // The whole group, or the program's own children would live on.
            #[cfg(unix)]
            let _ = Command::new("kill")
                .args(["-KILL", "--", &format!("-{}", child.id())])
                .status();
            let _ = child.kill();
            child.wait()?;
            break -1;
        }
        std::thread::sleep(Duration::from_millis(50));
    };
    let mut file = out;
    file.rewind()?;
    let mut bytes = Vec::new();
    file.read_to_end(&mut bytes)?;
    Ok(Output {
        code,
        text: String::from_utf8_lossy(&bytes).into_owned(),
    })
}
