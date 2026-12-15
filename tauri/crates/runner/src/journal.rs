//! The journal on disk: one event per line, written and synced before it counts.

use std::fs::{File, OpenOptions};
use std::io::{self, Write};
use std::path::Path;

use forkhand_engine::{Event, Pack, State};

pub struct Journal {
    file: File,
    pub events: Vec<Event>,
    pub state: State,
}

impl Journal {
    /// Opens the journal and holds its lock, so only one runner writes to it.
    pub fn open(dir: &Path, pack: &Pack) -> io::Result<Journal> {
        std::fs::create_dir_all(dir)?;
        let path = dir.join("journal.jsonl");
        let file = OpenOptions::new().create(true).append(true).open(&path)?;
        file.try_lock()
            .map_err(|_| io::Error::other("another runner is using this state folder"))?;
        let text = std::fs::read_to_string(&path)?;
        // A crash can leave half a line at the end. It never counted, so drop it.
        let whole = text.rfind('\n').map_or(0, |i| i + 1);
        if whole < text.len() {
            file.set_len(whole as u64)?;
        }
        let events = text[..whole]
            .lines()
            .map(serde_json::from_str)
            .collect::<Result<Vec<Event>, _>>()
            .map_err(|e| io::Error::other(format!("journal is damaged: {e}")))?;
        let state = State::replay(pack, &events)
            .map_err(|e| io::Error::other(format!("journal does not fit this pack: {e}")))?;
        Ok(Journal {
            file,
            events,
            state,
        })
    }

    pub fn push(&mut self, pack: &Pack, event: Event) -> io::Result<()> {
        let mut state = self.state.clone();
        state.apply(pack, &event).map_err(io::Error::other)?;
        let mut line = serde_json::to_string(&event).map_err(io::Error::other)?;
        line.push('\n');
        self.file.write_all(line.as_bytes())?;
        self.file.sync_data()?;
        self.state = state;
        self.events.push(event);
        Ok(())
    }

    /// Reservations with no matching settlement: a runner died mid-step.
    pub fn unsettled(&self) -> Vec<(String, u64, u32)> {
        let mut open: Vec<(String, u64, u32)> = Vec::new();
        for event in &self.events {
            match event {
                Event::Reserved { item, cents, day } => open.push((item.clone(), *cents, *day)),
                Event::Settled {
                    item,
                    reserved,
                    day,
                    ..
                } => {
                    if let Some(at) = open
                        .iter()
                        .position(|o| o.0 == *item && o.1 == *reserved && o.2 == *day)
                    {
                        open.remove(at);
                    }
                }
                _ => {}
            }
        }
        open
    }
}
