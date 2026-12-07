//! Where the app reads and writes. The data and cache folders are the Swift app's own, so both apps see the same runs, tasks and
//! chats. `FORKHAND_HOME` moves everything under one folder, for development and tests, and then nothing of the user's is touched.

use std::path::{Path, PathBuf};

use forkhand_core::{session_indexer::SessionIndexer, swift_json};

#[derive(Debug, Clone)]
pub struct Paths {
    /// `<data dir>/forkhand`.
    pub support: PathBuf,
    /// `<cache dir>/forkhand`.
    pub caches: PathBuf,
    pub home: PathBuf,
    /// Set when `FORKHAND_HOME` or a test chose the folders: no keyring, no import from the Swift app.
    pub sandbox: bool,
}

impl Paths {
    pub fn system() -> Self {
        match std::env::var_os("FORKHAND_HOME").filter(|v| !v.is_empty()) {
            Some(root) => Self::under(Path::new(&root)),
            None => Self {
                support: swift_json::app_support(),
                caches: swift_json::caches(),
                home: dirs::home_dir().unwrap_or_else(std::env::temp_dir),
                sandbox: false,
            },
        }
    }

    pub fn under(root: &Path) -> Self {
        Self { support: root.join("data/forkhand"), caches: root.join("cache/forkhand"), home: root.join("home"), sandbox: true }
    }

    pub fn settings_file(&self) -> PathBuf {
        self.support.join("tauri-settings.json")
    }
    pub fn keys_file(&self) -> PathBuf {
        self.support.join("keys.json")
    }
    pub fn crashes(&self) -> PathBuf {
        self.support.join("crashes")
    }
    pub fn hand_off(&self) -> PathBuf {
        self.support.join("handoff")
    }
    pub fn jobs_file(&self, root: &str) -> PathBuf {
        forkhand_core::jobs::JobStore::file_url(root, Some(&self.support.join("jobs")))
    }
    pub fn tasks_file(&self, root: &str) -> PathBuf {
        forkhand_core::tasks::TaskStore::file_url(root, Some(&self.support.join("tasks")))
    }
    pub fn goals_file(&self, root: &str) -> PathBuf {
        forkhand_core::goals::GoalStore::file_url(root, Some(&self.support.join("goals")))
    }
    pub fn chats_file(&self, root: &str) -> PathBuf {
        forkhand_core::chat::ChatStore::file_url(root, Some(&self.support.join("chats")))
    }
    pub fn listeners_file(&self, root: &str) -> PathBuf {
        self.support.join("listeners").join(format!("{}.json", SessionIndexer::encode(root)))
    }
    pub fn global_jobs(&self) -> PathBuf {
        self.support.join("tasks")
    }
    pub fn wiki_vault(&self, root: &str) -> PathBuf {
        self.support.join("wiki").join(SessionIndexer::encode(root))
    }
    pub fn agent_cache(&self, root: &str) -> PathBuf {
        self.caches.join(format!("agent-scans-{}.json", SessionIndexer::encode(root)))
    }
    pub fn session_cache(&self, root: &str) -> PathBuf {
        self.caches.join(format!("sessions-{}.json", SessionIndexer::encode(root)))
    }
}
