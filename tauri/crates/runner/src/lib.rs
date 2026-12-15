//! Drives one repository through a pack.
//!
//! The runner trusts nothing an agent says. Changed files come from git, checks are run
//! here, and the journal and worktrees live outside the repository.
//!
//! There is no sandbox yet: check commands run code the agent wrote, as you.

mod journal;
mod process;

use std::collections::BTreeMap;
use std::io;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::Duration;

use forkhand_engine::{Check, Event, Item, Next, Pack, Reading, Run, Why};

pub use journal::Journal;

const AGENT_LIMIT: Duration = Duration::from_secs(20 * 60);
const COMMAND_LIMIT: Duration = Duration::from_secs(15 * 60);

pub struct Runner {
    pub pack: Pack,
    pub repo: PathBuf,
    pub dir: PathBuf,
    /// The agent program, normally `claude`.
    pub agent: String,
    pub journal: Journal,
}

/// Why `drive` left an item.
#[derive(Debug, PartialEq, Eq)]
pub enum Stop {
    Asks(Why),
    Done,
    Stopped,
    Expired,
    OutOfBudget,
    Blocked(String),
}

pub fn today() -> u32 {
    let since = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH);
    since.map_or(0, |d| (d.as_secs() / 86_400) as u32)
}

impl Runner {
    pub fn open(pack: Pack, repo: &Path, dir: &Path, agent: &str) -> io::Result<Runner> {
        let repo = repo.canonicalize()?;
        std::fs::create_dir_all(dir)?;
        let dir = dir.canonicalize()?;
        if dir.starts_with(&repo) {
            return Err(io::Error::other(
                "the state folder must be outside the repository",
            ));
        }
        let mut journal = Journal::open(&dir, &pack)?;
        // What a dead step cost is unknown, so charge all of its reservation.
        for (item, cents, day) in journal.unsettled() {
            journal.push(
                &pack,
                Event::Settled {
                    item,
                    reserved: cents,
                    actual: cents,
                    day,
                },
            )?;
        }
        Ok(Runner {
            pack,
            repo,
            dir,
            agent: agent.to_string(),
            journal,
        })
    }

    pub fn add(&mut self, title: &str, mut fields: BTreeMap<String, String>) -> io::Result<String> {
        let id = (self.journal.state.items.len() + 1).to_string();
        fields.insert(
            "base".into(),
            git(&self.repo, &["rev-parse", "HEAD"])?.trim().to_string(),
        );
        let event = Event::Created {
            item: id.clone(),
            title: title.into(),
            fields,
            day: today(),
        };
        self.journal.push(&self.pack, event)?;
        Ok(id)
    }

    /// Allows the first thing an item is waiting for.
    pub fn approve(&mut self, id: &str) -> io::Result<Why> {
        let why = match self
            .journal
            .state
            .next(&self.pack, id, today())
            .map_err(io::Error::other)?
        {
            Next::Ask(why) => why,
            _ => return Err(io::Error::other("that item is not waiting for you")),
        };
        self.journal.push(
            &self.pack,
            Event::Approved {
                item: id.into(),
                why: why.clone(),
            },
        )?;
        Ok(why)
    }

    pub fn stop(&mut self, id: &str, reason: &str) -> io::Result<()> {
        self.journal.push(
            &self.pack,
            Event::Stopped {
                item: id.into(),
                reason: reason.into(),
            },
        )
    }

    pub fn worktree(&self, id: &str) -> PathBuf {
        self.dir.join("work").join(id)
    }

    /// Works on one item until it finishes or something stops it.
    pub fn drive(&mut self, id: &str) -> io::Result<Stop> {
        loop {
            let next = self
                .journal
                .state
                .next(&self.pack, id, today())
                .map_err(io::Error::other)?;
            let stage = match next {
                Next::Run { .. } => self.journal.state.items[id].stage,
                Next::Ask(why) => return Ok(Stop::Asks(why)),
                Next::Done => return Ok(Stop::Done),
                Next::Stopped => return Ok(Stop::Stopped),
                Next::Expired => return Ok(Stop::Expired),
                Next::OutOfBudget => return Ok(Stop::OutOfBudget),
            };
            if let Some(stop) = self.step(id, stage)? {
                return Ok(stop);
            }
        }
    }

    fn step(&mut self, id: &str, index: usize) -> io::Result<Option<Stop>> {
        let item = self.journal.state.items[id].clone();
        let stage = self.pack.stages[index].clone();
        let tree = self.prepare(id, &item)?;
        match &stage.run {
            Run::Agent { role, prompt } => {
                // Work that already satisfies the check (say, held at a gate) is not redone.
                let done = match &stage.check {
                    Check::Count {
                        metric, at_least, ..
                    } => self
                        .count(&tree, &item, &stage.name, metric)?
                        .is_some_and(|n| n >= *at_least),
                    _ => !self.commits(&tree, &item, &stage.name)?.is_empty(),
                };
                if !done {
                    let prompt = format!("You are the {role}. {prompt}\n\nTask: {}", item.title);
                    if let Some(stop) = self.agent_step(id, &tree, &stage.name, &prompt)? {
                        return Ok(Some(stop));
                    }
                    if !self.journal.state.items[id].waiting.is_empty() {
                        return Ok(None);
                    }
                }
            }
            Run::Command { command } => {
                // The check is the last word, so a failing run step only shows up there.
                self.shell(id, &tree, command)?;
            }
            Run::Person { ask } => return Ok(Some(Stop::Blocked(ask.clone()))),
        }
        let reading = match &stage.check {
            Check::ExitZero { command } => {
                let out = self.shell(id, &tree, command)?;
                if out.code != 0 {
                    // A fix after an earlier test run would ship code that run never saw.
                    let tested = self.pack.stages[..index]
                        .iter()
                        .any(|s| matches!(s.check, Check::ExitZero { .. }));
                    if tested || item.failures + 1 >= stage.tries {
                        self.record(id, Reading::ExitCode(out.code))?;
                        let log = self.log(id, "command");
                        let why = format!("{} failed; see {}", stage.name, log.display());
                        let asks = !self.journal.state.items[id].waiting.is_empty();
                        return Ok((!asks).then_some(Stop::Blocked(why)));
                    }
                    self.record(id, Reading::ExitCode(out.code))?;
                    return self.fix(id, &tree, index, &out.text);
                }
                Reading::ExitCode(out.code)
            }
            Check::Count { source, metric, .. } => {
                let measured = match source.as_str() {
                    "git" => self.count(&tree, &item, &stage.name, metric)?,
                    _ => None,
                };
                let Some(n) = measured else {
                    return Ok(Some(Stop::Blocked(format!(
                        "nothing can measure {source} {metric} yet"
                    ))));
                };
                Reading::Count(n)
            }
            Check::Approval => return Ok(Some(Stop::Blocked("waiting for approval".into()))),
        };
        self.record(id, reading)?;
        if let (Check::Count { at_least, .. }, Reading::Count(n)) = (&stage.check, reading) {
            if n < *at_least {
                return Ok(Some(Stop::Blocked(format!(
                    "{} found {n}, needs {at_least}",
                    stage.name
                ))));
            }
        }
        Ok(None)
    }

    /// Hands a failed check back to the agent that wrote the code.
    fn fix(
        &mut self,
        id: &str,
        tree: &Path,
        index: usize,
        output: &str,
    ) -> io::Result<Option<Stop>> {
        let writer = self.pack.stages[..index]
            .iter()
            .rev()
            .find_map(|s| match &s.run {
                Run::Agent { role, .. } => Some((s.name.clone(), role.clone())),
                _ => None,
            });
        let Some((stage, role)) = writer else {
            return Ok(None);
        };
        let tail: String = {
            let skip = output.chars().count().saturating_sub(4000);
            output.chars().skip(skip).collect()
        };
        let item = self.journal.state.items[id].clone();
        self.prepare(id, &item)?;
        let title = item.title;
        let prompt = format!(
            "You are the {role}. The checks failed. Fix the code, not the tests.\n\nTask: {title}\n\nOutput:\n{tail}"
        );
        self.agent_step(id, tree, &stage, &prompt)
    }

    fn agent_step(
        &mut self,
        id: &str,
        tree: &Path,
        stage: &str,
        prompt: &str,
    ) -> io::Result<Option<Stop>> {
        let day = today();
        let spent_today = self.journal.state.days.get(&day).copied().unwrap_or(0);
        let item = &self.journal.state.items[id];
        let b = self.pack.budget;
        let cents = b
            .per_step_cents
            .min(b.per_day_cents.saturating_sub(spent_today))
            .min(
                b.per_item_cents
                    .saturating_sub(item.spent_cents + item.reserved_cents),
            );
        if cents == 0 {
            return Ok(Some(Stop::OutOfBudget));
        }
        self.journal.push(
            &self.pack,
            Event::Reserved {
                item: id.into(),
                cents,
                day,
            },
        )?;
        let mut command = Command::new(&self.agent);
        command
            .args(["-p", "--output-format", "json", "--max-budget-usd"])
            .arg(format!("{}.{:02}", cents / 100, cents % 100))
            // Files only: no shell and no network. Repository settings and hooks are not loaded.
            .args(["--allowedTools", "Read,Edit,Write,Grep,Glob"])
            .args(["--disallowedTools", "Bash,WebFetch,WebSearch"])
            .args([
                "--permission-mode",
                "acceptEdits",
                "--setting-sources",
                "user",
            ])
            .args([
                "--strict-mcp-config",
                "--no-session-persistence",
                "--disable-slash-commands",
            ]);
        let out = process::run(command, tree, &self.log(id, "agent"), prompt, AGENT_LIMIT);
        let cost = out
            .as_ref()
            .ok()
            .and_then(|o| cost_cents(&o.text))
            .unwrap_or(cents);
        self.journal.push(
            &self.pack,
            Event::Settled {
                item: id.into(),
                reserved: cents,
                actual: cost,
                day,
            },
        )?;
        let out = out?;
        if out.code != 0 {
            // Half-done work is thrown away by the next `prepare`.
            return Ok(Some(Stop::Blocked(format!(
                "the agent exited {}; see {}",
                out.code,
                self.log(id, "agent").display()
            ))));
        }
        git(tree, &["add", "-A"])?;
        let paths = names(&git(
            tree,
            &["diff", "--cached", "--name-only", "--no-renames", "-z"],
        )?);
        if paths.is_empty() {
            return Ok(Some(Stop::Blocked("the agent changed nothing".into())));
        }
        // Recorded before the commit: a crash here redoes the work instead of losing the gate.
        self.journal.push(
            &self.pack,
            Event::Changed {
                item: id.into(),
                paths,
            },
        )?;
        git(tree, &["commit", "--no-verify", "-m", &subject(stage)])?;
        Ok(None)
    }

    /// The item's worktree, with anything uncommitted thrown away.
    fn prepare(&self, id: &str, item: &Item) -> io::Result<PathBuf> {
        let tree = self.worktree(id);
        if tree.exists() {
            git(&tree, &["reset", "--hard", "-q"])?;
            git(&tree, &["clean", "-fdq"])?;
        } else {
            std::fs::create_dir_all(self.dir.join("work"))?;
            let branch = format!("forkhand/{id}-{}", &base(item)?[..8]);
            git(
                &self.repo,
                &[
                    "worktree",
                    "add",
                    "-q",
                    "-b",
                    &branch,
                    &tree.to_string_lossy(),
                    base(item)?,
                ],
            )?;
        }
        Ok(tree)
    }

    fn commits(&self, tree: &Path, item: &Item, stage: &str) -> io::Result<Vec<String>> {
        let range = format!("{}..HEAD", base(item)?);
        let log = git(tree, &["log", "--format=%H %s", &range])?;
        let wanted = subject(stage);
        Ok(log
            .lines()
            .filter_map(|l| l.split_once(' '))
            .filter(|(_, s)| *s == wanted)
            .map(|(hash, _)| hash.to_string())
            .collect())
    }

    /// A `git` metric for a stage, if it is one the runner knows.
    fn count(
        &self,
        tree: &Path,
        item: &Item,
        stage: &str,
        metric: &str,
    ) -> io::Result<Option<u64>> {
        let files = self.files(tree, item, stage)?;
        let n = match metric {
            "changed_files" => files.len(),
            "changed_test_files" => files
                .iter()
                .filter(|f| f.to_lowercase().contains("test"))
                .count(),
            _ => return Ok(None),
        };
        Ok(Some(n as u64))
    }

    /// Files changed by this stage's commits.
    fn files(&self, tree: &Path, item: &Item, stage: &str) -> io::Result<Vec<String>> {
        let mut files = Vec::new();
        for hash in self.commits(tree, item, stage)? {
            files.extend(names(&git(
                tree,
                &[
                    "show",
                    "--format=",
                    "--name-only",
                    "--no-renames",
                    "-z",
                    &hash,
                ],
            )?));
        }
        files.sort();
        files.dedup();
        Ok(files)
    }

    fn shell(&self, id: &str, tree: &Path, command: &str) -> io::Result<process::Output> {
        let mut sh = Command::new("sh");
        sh.args(["-c", command]);
        process::run(sh, tree, &self.log(id, "command"), "", COMMAND_LIMIT)
    }

    fn log(&self, id: &str, kind: &str) -> PathBuf {
        self.dir.join(format!("{id}-{kind}.log"))
    }

    fn record(&mut self, id: &str, reading: Reading) -> io::Result<()> {
        self.journal.push(
            &self.pack,
            Event::Measured {
                item: id.into(),
                reading,
            },
        )
    }
}

fn subject(stage: &str) -> String {
    format!("forkhand: {stage}")
}

fn base(item: &Item) -> io::Result<&str> {
    item.fields
        .get("base")
        .filter(|b| b.len() >= 8 && b.chars().all(|c| c.is_ascii_hexdigit()))
        .map(String::as_str)
        .ok_or_else(|| io::Error::other("item has no base commit"))
}

fn names(z: &str) -> Vec<String> {
    z.split(['\0', '\n'])
        .filter(|n| !n.is_empty())
        .map(str::to_string)
        .collect()
}

/// The last line of JSON output that reports a cost.
fn cost_cents(output: &str) -> Option<u64> {
    output.lines().rev().find_map(|line| {
        let value: serde_json::Value = serde_json::from_str(line).ok()?;
        let usd = value.get("total_cost_usd")?.as_f64()?;
        (usd >= 0.0).then(|| (usd * 100.0).ceil() as u64)
    })
}

/// Git with hooks off, so nothing in the repository runs as a side effect.
pub fn git(dir: &Path, args: &[&str]) -> io::Result<String> {
    let out = Command::new("git")
        .arg("-C")
        .arg(dir)
        .args(["-c", "core.hooksPath=/dev/null"])
        .args(args)
        .output()?;
    if !out.status.success() {
        return Err(io::Error::other(format!(
            "git {}: {}",
            args.join(" "),
            String::from_utf8_lossy(&out.stderr).trim()
        )));
    }
    Ok(String::from_utf8_lossy(&out.stdout).into_owned())
}
