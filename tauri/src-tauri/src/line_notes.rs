//! Notes you wrote on lines of a diff (`LineNotes.swift`). Kept on this computer; nothing is sent anywhere.

use chrono::Utc;
use serde::{Deserialize, Serialize};

use crate::{
    app::{Slice, State},
    run_jobs::REFERENCE_EPOCH,
};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct LineNote {
    pub id: String,
    pub repo: String,
    pub path: String,
    /// "R" for a line in the new file (added or unchanged), "L" for a removed line.
    pub side: String,
    pub line: i64,
    pub text: String,
    /// Seconds since 2001, as Swift's `JSONEncoder` writes a date.
    pub date: f64,
}

const KEY: &str = "lineNotes.v1";

impl State {
    pub fn line_notes(&self) -> Vec<LineNote> {
        self.settings.decode(KEY).unwrap_or_default()
    }

    /// The notes of the open repository.
    pub fn repo_notes(&self) -> Vec<LineNote> {
        let repo = self.r.repo.as_ref().map(|r| r.url.display().to_string()).unwrap_or_default();
        self.line_notes().into_iter().filter(|n| n.repo == repo).collect()
    }

    fn store_notes(&mut self, notes: &[LineNote]) {
        self.settings.set(KEY, serde_json::to_value(notes).unwrap_or_default());
        self.mark(Slice::Notes);
    }

    pub fn add_note(&mut self, path: String, side: String, line: i64, text: &str) {
        let text = text.trim();
        let Some(repo) = self.r.repo.as_ref().map(|r| r.url.display().to_string()) else { return };
        if text.is_empty() {
            return;
        }
        let mut notes = self.line_notes();
        notes.push(LineNote {
            id: forkhand_core::swift_json::new_id(),
            repo,
            path,
            side,
            line,
            text: text.to_string(),
            date: Utc::now().timestamp_millis() as f64 / 1000.0 - REFERENCE_EPOCH,
        });
        self.store_notes(&notes);
    }

    pub fn delete_note(&mut self, id: &str) {
        let mut notes = self.line_notes();
        notes.retain(|n| n.id != id);
        self.store_notes(&notes);
    }
}
