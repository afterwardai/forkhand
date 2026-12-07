//! Port of `SessionIndexer.swift`.

use std::collections::{BTreeMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Mutex;
use std::time::UNIX_EPOCH;

use serde::{Deserialize, Serialize};

use crate::session_analysis::looks_windows;
use crate::sessions::{AgentSession, SessionScanner};
use crate::swift_json;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct CacheEntry {
    pub size: u64,
    /// Seconds since 1970.
    pub modified: f64,
    pub session: AgentSession,
}

pub type Cache = BTreeMap<String, CacheEntry>;

#[derive(Debug, Clone, Default, PartialEq)]
pub struct IndexResult {
    pub sessions: Vec<AgentSession>,
    pub cache: Cache,
    /// Read from disk (new or changed).
    pub scanned: usize,
    /// Changed files continued from their saved offset.
    pub resumed: usize,
    /// Unchanged, served from the cache.
    pub reused: usize,
}

pub struct SessionIndexer;

impl SessionIndexer {
    /// Where Claude Code keeps transcripts: one folder per working directory.
    pub fn default_root() -> PathBuf {
        dirs::home_dir().unwrap_or_default().join(".claude").join("projects")
    }

    /// How Claude Code names the folder for a working directory: every character that isn't a letter or digit becomes `-`.
    pub fn encode(path: &str) -> String {
        path.chars().map(|c| if c.is_alphanumeric() { c } else { '-' }).collect()
    }

    /// The Swift app's cache file for a repository.
    pub fn cache_file(root: &str) -> PathBuf {
        swift_json::caches().join(format!("sessions-{}.json", Self::encode(root)))
    }

    /// Transcript folders for a repository: its own, every folder that starts with it (which covers `.claude/worktrees/*`),
    /// and the exact folders of any other worktree paths. `base` is normally [`SessionIndexer::default_root`].
    pub fn transcript_dirs(root: &str, extra_paths: &[String], base: &Path) -> Vec<PathBuf> {
        let Ok(entries) = std::fs::read_dir(base) else { return Vec::new() };
        // Windows drive letters are written in either case.
        let ignore_case = looks_windows(root);
        let fold = |s: &str| if ignore_case { s.to_lowercase() } else { s.to_string() };
        let root_key = fold(&Self::encode(root));
        let prefix = format!("{root_key}-");
        let extra: HashSet<String> = extra_paths.iter().map(|p| fold(&Self::encode(p))).collect();
        let mut names: Vec<String> = entries
            .flatten()
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .filter(|name| {
                let key = fold(name);
                key == root_key || key.starts_with(&prefix) || extra.contains(&key)
            })
            .collect();
        names.sort();
        names.into_iter().map(|n| base.join(n)).collect()
    }

    /// Reads every transcript, in parallel, skipping the ones that haven't changed since `cache` was written.
    /// `progress` gets the number done and the total.
    pub fn refresh_blocking(dirs: &[PathBuf], cache: &Cache, progress: &(dyn Fn(usize, usize) + Sync)) -> IndexResult {
        let mut files: Vec<(PathBuf, u64, f64)> = Vec::new();
        for dir in dirs {
            for entry in std::fs::read_dir(dir).into_iter().flatten().flatten() {
                let path = entry.path();
                if !path.to_string_lossy().ends_with(".jsonl") {
                    continue;
                }
                let Ok(meta) = std::fs::metadata(&path) else { continue };
                if meta.len() == 0 {
                    continue;
                }
                let modified = meta.modified().ok().and_then(|m| m.duration_since(UNIX_EPOCH).ok()).map_or(0.0, |d| d.as_secs_f64());
                files.push((path, meta.len(), modified));
            }
        }

        let out = Mutex::new((IndexResult::default(), 0usize));
        let next = AtomicUsize::new(0);
        let workers = std::thread::available_parallelism().map_or(4, |n| n.get()).min(files.len());
        std::thread::scope(|scope| {
            for _ in 0..workers {
                scope.spawn(|| {
                    while let Some((path, size, modified)) = files.get(next.fetch_add(1, Ordering::Relaxed)) {
                        let key = path.to_string_lossy().into_owned();
                        let cached = cache.get(&key);
                        let (entry, kind) = match cached.filter(|c| c.size == *size && c.modified == *modified) {
                            Some(c) => (Some(c.clone()), 2),
                            None => {
                                let previous = cached.filter(|c| c.size <= *size).map(|c| &c.session);
                                let entry = SessionScanner::scan(path, previous)
                                    .ok()
                                    .flatten()
                                    .map(|session| CacheEntry { size: *size, modified: *modified, session });
                                let resumed = entry.is_some() && previous.is_some();
                                (entry, usize::from(resumed))
                            }
                        };
                        let mut guard = out.lock().unwrap_or_else(|e| e.into_inner());
                        let (result, done) = &mut *guard;
                        if let Some(entry) = entry {
                            result.sessions.push(entry.session.clone());
                            result.cache.insert(key, entry);
                        }
                        match kind {
                            0 => result.scanned += 1,
                            1 => result.resumed += 1,
                            _ => result.reused += 1,
                        }
                        *done += 1;
                        let done = *done;
                        drop(guard);
                        progress(done, files.len());
                    }
                });
            }
        });
        let mut result = out.into_inner().unwrap_or_else(|e| e.into_inner()).0;
        result.sessions.sort_by(|a, b| b.end.cmp(&a.end).then_with(|| a.path.cmp(&b.path)));
        result
    }

    pub async fn refresh(dirs: Vec<PathBuf>, cache: Cache, progress: impl Fn(usize, usize) + Send + Sync + 'static) -> IndexResult {
        tokio::task::spawn_blocking(move || Self::refresh_blocking(&dirs, &cache, &progress)).await.unwrap_or_default()
    }

    // MARK: cache file

    pub fn load_cache(path: &Path) -> Cache {
        std::fs::read(path).ok().and_then(|data| serde_json::from_slice(&data).ok()).unwrap_or_default()
    }

    pub fn save_cache(cache: &Cache, path: &Path) {
        if let Ok(data) = serde_json::to_vec(cache) {
            let _ = swift_json::write_atomic(path, &data);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn discovery_and_cache_reuse() {
        let base = tempfile::tempdir().unwrap();
        let root = "/Users/me/Developer/acme";
        let worktree = format!("{root}/.claude/worktrees/brave-x");
        let lines = crate::sessions::tests::lines().join("\n") + "\n";
        for name in [SessionIndexer::encode(root), SessionIndexer::encode(&worktree), "-Users-me-Developer-other".to_string()] {
            let dir = base.path().join(&name);
            std::fs::create_dir_all(&dir).unwrap();
            std::fs::write(dir.join(format!("{}.jsonl", &name[name.len() - 6..])), &lines).unwrap();
        }
        assert_eq!(SessionIndexer::encode("/Users/sam.example/Developer/acme"), "-Users-sam-example-Developer-acme");
        assert_eq!(SessionIndexer::encode(&worktree), "-Users-me-Developer-acme--claude-worktrees-brave-x");
        let dirs = SessionIndexer::transcript_dirs(root, &[], base.path());
        assert_eq!(dirs.len(), 2); // the unrelated project is left alone

        let quiet = |_: usize, _: usize| {};
        let first = SessionIndexer::refresh_blocking(&dirs, &Cache::new(), &quiet);
        assert_eq!(first.sessions.len(), 2);
        assert_eq!(first.scanned, 2);
        let second = SessionIndexer::refresh_blocking(&dirs, &first.cache, &quiet);
        assert_eq!(second.reused, 2); // nothing re-read
        assert_eq!(second.scanned, 0);

        // Persisted cache round-trips.
        let file = base.path().join("cache.json");
        SessionIndexer::save_cache(&first.cache, &file);
        assert_eq!(SessionIndexer::load_cache(&file).len(), 2);
    }
}
