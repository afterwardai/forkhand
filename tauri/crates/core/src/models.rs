//! Port of `Models.swift`.

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};

use crate::agent_detector::Attribution;

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Ref {
    pub name: String,
    pub kind: RefKind,
    pub is_current: bool,
}

/// `Ref.Kind`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum RefKind {
    Head,
    Local,
    Remote,
    Tag,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Commit {
    pub hash: String,
    pub parents: Vec<String>,
    pub author: String,
    pub email: String,
    pub date: DateTime<Utc>,
    pub subject: String,
    pub refs: Vec<Ref>,
    /// Who or what wrote it, read from the commit message and identity.
    #[serde(default)]
    pub attribution: Attribution,
}

impl Commit {
    pub fn id(&self) -> &str {
        &self.hash
    }
    pub fn short_hash(&self) -> String {
        self.hash.chars().take(7).collect()
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Branch {
    pub name: String,
    pub is_remote: bool,
    pub is_current: bool,
    pub upstream: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FileChange {
    pub path: String,
    /// Staged status column.
    pub index: char,
    /// Unstaged status column.
    pub worktree: char,
}

impl FileChange {
    pub fn is_staged(&self) -> bool {
        self.index != ' ' && self.index != '?'
    }
    pub fn is_unstaged(&self) -> bool {
        self.worktree != ' '
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Worktree {
    pub path: String,
    pub head: String,
    /// Short name; `None` when detached.
    pub branch: Option<String>,
    /// The first entry is the main working tree.
    pub is_main: bool,
    pub is_locked: bool,
    pub is_prunable: bool,
}

impl Worktree {
    pub fn name(&self) -> &str {
        crate::text::last_path_component(&self.path)
    }
}
