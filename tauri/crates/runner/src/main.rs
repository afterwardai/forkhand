use std::collections::BTreeMap;
use std::io;
use std::path::{Path, PathBuf};

use forkhand_engine::Pack;
use forkhand_runner::Runner;

const USAGE: &str = "forkhandd <command> --repo PATH [--pack FILE] [--state DIR] [--agent PROGRAM]

  add \"title\"           queue one piece of work
  run                   work until everything is done or waiting for you
  status                show every item
  approve ID            allow what an item is asking for
  stop ID \"reason\"      give up on an item

No sandbox yet: checks run code the agent wrote, as you. Use it on your own repositories only.";

fn main() {
    if let Err(error) = go(std::env::args().skip(1).collect()) {
        eprintln!("{error}");
        std::process::exit(1);
    }
}

fn go(args: Vec<String>) -> io::Result<()> {
    let mut words = Vec::new();
    let mut flags = BTreeMap::new();
    let mut rest = args.into_iter();
    while let Some(arg) = rest.next() {
        match arg.strip_prefix("--") {
            Some(name @ ("repo" | "pack" | "state" | "agent")) => {
                let value = rest
                    .next()
                    .ok_or_else(|| io::Error::other(format!("--{name} needs a value")))?;
                flags.insert(name.to_string(), value);
            }
            Some(_) => return Err(io::Error::other(USAGE)),
            None => words.push(arg),
        }
    }
    let Some(repo) = flags.get("repo") else {
        return Err(io::Error::other(USAGE));
    };
    let repo = Path::new(repo).canonicalize()?;
    let text = match flags.get("pack") {
        Some(path) => std::fs::read_to_string(path)?,
        None => include_str!("../../engine/packs/product-care.toml").to_string(),
    };
    let pack = Pack::parse(&text).map_err(io::Error::other)?;
    let dir = match flags.get("state") {
        Some(dir) => PathBuf::from(dir),
        None => default_state(&repo)?,
    };
    let agent = flags.get("agent").map_or("claude", String::as_str);
    let mut runner = Runner::open(pack, &repo, &dir, agent)?;
    let words: Vec<&str> = words.iter().map(String::as_str).collect();
    match words[..] {
        ["add", title] => println!("added {}", runner.add(title, BTreeMap::new())?),
        ["approve", id] => println!("approved {:?}", runner.approve(id)?),
        ["stop", id, reason] => runner.stop(id, reason)?,
        ["status"] => {
            for (id, item) in &runner.journal.state.items {
                let stage = runner
                    .pack
                    .stages
                    .get(item.stage)
                    .map_or("Done", |s| &s.name);
                let note = item
                    .stopped
                    .clone()
                    .map_or_else(String::new, |r| format!("stopped: {r}"));
                let waits = if item.waiting.is_empty() {
                    String::new()
                } else {
                    format!("waiting {:?}", item.waiting)
                };
                println!(
                    "{id}  {stage:<8} ${:.2}  {}  {note}{waits}",
                    item.spent_cents as f64 / 100.0,
                    item.title
                );
                println!("    {}", runner.worktree(id).display());
            }
        }
        ["run"] => {
            let ids: Vec<String> = runner.journal.state.items.keys().cloned().collect();
            for id in ids {
                println!("{id}: {:?}", runner.drive(&id)?);
            }
        }
        _ => return Err(io::Error::other(USAGE)),
    }
    Ok(())
}

/// One folder per repository, outside it.
fn default_state(repo: &Path) -> io::Result<PathBuf> {
    let home =
        std::env::var("HOME").map_err(|_| io::Error::other("HOME is not set; pass --state"))?;
    let name: String = repo
        .to_string_lossy()
        .chars()
        .map(|c| if c.is_alphanumeric() { c } else { '-' })
        .collect();
    Ok(Path::new(&home)
        .join(".forkhand-engine")
        .join(name.trim_matches('-')))
}
