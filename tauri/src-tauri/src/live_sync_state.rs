//! Live sync: what you are looking at on GitHub is asked about every few seconds with a conditional request, which costs nothing
//! while it hasn't changed, and is fetched again the moment it has (`LiveSyncState.swift`). See `SyncPolicy` for the pace.

use std::{
    collections::HashMap,
    sync::Arc,
    time::{Duration, Instant},
};

use chrono::Utc;
use forkhand_core::{
    diff_parser::DiffParser,
    github_client::GitHubClient,
    live_sync::{GitHubReply, RepoEvents, SyncKind, SyncPolicy},
    pull_request::PullRequest,
};

use crate::app::{App, Slice, State};

/// What the sync holds between asks. None of it is drawn.
#[derive(Default)]
pub struct SyncBox {
    etags: HashMap<String, String>,
    next: HashMap<String, Instant>,
    /// The head commit of each pull request being watched, for its checks.
    heads: HashMap<i64, String>,
    last_event: Option<String>,
    events_poll: Option<i64>,
    running: bool,
}

/// The list is a full query each time, so it is only kept fresh while a page that shows it is open.
const LIST_PAGES: [&str; 5] = ["owners", "pipeline", "inbox", "mission", "today"];

impl State {
    /// The repository changed: nothing held about the old one applies.
    pub fn reset_live_sync(&mut self) {
        let running = self.live_sync.running;
        self.live_sync = SyncBox { running, ..Default::default() };
        self.r.live_checked.clear();
    }

    fn watched_pr(&self) -> Option<i64> {
        self.ui.watched_pr.filter(|n| !self.r.closed_prs.contains_key(n))
    }

    /// Whether `key` is due to be asked again, and if so books the next time.
    fn due(&mut self, key: &str, kind: SyncKind) -> bool {
        let every = SyncPolicy::interval(kind, self.ui.active, self.live_remaining, self.live_sync.events_poll);
        let Some(every) = every else { return false };
        let now = Instant::now();
        if self.live_sync.next.get(key).is_some_and(|at| *at > now) {
            return false;
        }
        self.live_sync.next.insert(key.to_string(), now + Duration::from_secs(every));
        true
    }
}

impl App {
    pub fn start_live_sync(self: &Arc<Self>) {
        let start = self.with(|s| !std::mem::replace(&mut s.live_sync.running, true));
        if !start {
            return;
        }
        let weak = Arc::downgrade(self);
        tokio::spawn(async move {
            loop {
                tokio::time::sleep(Duration::from_secs(1)).await;
                let Some(app) = weak.upgrade() else { return };
                app.live_tick().await;
            }
        });
    }

    async fn ask(&self, gh: &GitHubClient, key: &str, path: &str) -> GitHubReply {
        let etag = self.read(|s| s.live_sync.etags.get(key).cloned());
        let reply = gh.conditional(path, etag.as_deref()).await;
        self.with(|s| {
            if let Some(n) = reply.remaining {
                if s.live_remaining != Some(n) {
                    s.mark(Slice::Repo);
                }
                s.live_remaining = Some(n);
                s.live_reset = reply.reset;
            }
            if let Some(e) = reply.etag.clone().filter(|_| reply.ok()) {
                s.live_sync.etags.insert(key.to_string(), e);
            }
        });
        reply
    }

    async fn live_tick(&self) {
        // One tick at a time: the loop awaits this before sleeping again.
        let started = self.with(|s| {
            if !s.settings.bool("liveSync", true) {
                return None;
            }
            let repo = s.r.url()?;
            let slug = s.r.github_slug.clone()?;
            // Once the allowance has reset, the count held from before no longer applies.
            if s.live_reset.is_some_and(|r| r <= Utc::now()) {
                s.live_remaining = None;
                s.live_reset = None;
            }
            Some((s.epoch, repo, slug, s.watched_pr()))
        });
        let Some((epoch, repo, slug, watched)) = started else { return };
        let gh = GitHubClient::new(&repo);

        if let Some(n) = watched {
            let key = format!("pr:{n}");
            if self.with(|s| s.due(&key, SyncKind::PullRequest)) {
                let r = self.ask(&gh, &key, &format!("repos/{slug}/pulls/{n}")).await;
                if r.ok() || r.not_modified() {
                    self.with_repo(epoch, |s| {
                        s.r.live_checked.insert(n, Utc::now());
                        s.mark(Slice::Repo);
                    });
                }
                if r.ok() {
                    let sha = serde_json::from_str::<serde_json::Value>(&r.body)
                        .ok()
                        .and_then(|v| v["head"]["sha"].as_str().map(str::to_string));
                    // The first answer is only the version to compare against; the page has just loaded the same thing.
                    let first = self.with(|s| {
                        let first = !s.live_sync.heads.contains_key(&n);
                        if let Some(sha) = sha {
                            s.live_sync.heads.insert(n, sha);
                        }
                        first
                    });
                    if !first {
                        self.refresh_pr(n).await;
                        self.refresh_pull_requests_quietly().await;
                    }
                }
            }
            if let Some(sha) = self.read(|s| s.live_sync.heads.get(&n).cloned()) {
                let key = format!("checks:{n}:{sha}");
                if self.with(|s| s.due(&format!("checks:{n}"), SyncKind::Checks)) {
                    let had = self.read(|s| s.live_sync.etags.contains_key(&key));
                    let r = self.ask(&gh, &key, &format!("repos/{slug}/commits/{sha}/check-runs?per_page=100")).await;
                    if r.ok() && had {
                        self.refresh_pull_requests_quietly().await;
                        if let Ok(d) = gh.detail(n).await {
                            self.with_repo(epoch, |s| {
                                s.r.pr_details.insert(n, d);
                                s.recompute_risk(n);
                                s.pr_changed(n);
                            });
                        }
                    }
                }
            }
        }

        if self.with(|s| s.due("events", SyncKind::Events)) {
            let r = self.ask(&gh, "events", &format!("repos/{slug}/events?per_page=50")).await;
            self.with(|s| {
                if let Some(p) = r.poll_interval {
                    s.live_sync.events_poll = Some(p);
                }
            });
            if r.ok() {
                let seen = self.read(|s| s.live_sync.last_event.clone());
                let change = RepoEvents::changes(&r.body, seen.as_deref());
                self.with(|s| s.live_sync.last_event = change.newest.clone().or(seen.clone()));
                // The first read only marks where the feed stands.
                if seen.is_some() && !change.is_empty() {
                    self.with_repo(epoch, |s| {
                        // Read again when next opened.
                        for n in change.pull_requests.iter().filter(|n| Some(**n) != watched) {
                            s.r.pr_details.remove(n);
                            s.r.pr_patches.remove(n);
                            s.r.feedback.remove(n);
                            s.r.pr_commits.remove(n);
                            s.pr_changed(*n);
                        }
                    });
                    if let Some(n) = watched.filter(|n| change.pull_requests.contains(n)) {
                        self.refresh_pr(n).await;
                    }
                    self.refresh_pull_requests_quietly().await;
                    self.with(|s| s.live_sync.next.insert("list".into(), Instant::now() + Duration::from_secs(60)));
                }
            }
        }

        let list = self.with(|s| s.ui.watched_pr.is_none() && LIST_PAGES.contains(&s.ui.section.as_str()) && s.due("list", SyncKind::List));
        if list {
            self.refresh_pull_requests_quietly().await;
        }
    }

    /// Reads one pull request again and swaps the new version in, so the page never blanks while it loads.
    pub async fn refresh_pr(&self, n: i64) {
        let Some((epoch, repo)) = self.current() else { return };
        let gh = GitHubClient::new(&repo.url);
        let (detail, patch) = tokio::join!(gh.detail(n), gh.patch(n));
        let comments = match self.read(|s| s.r.github_slug.clone()) {
            Some(slug) => gh.inline_comments(n, &slug).await.ok(),
            None => None,
        };
        self.with_repo(epoch, |s| {
            if let Ok(d) = detail {
                s.r.pr_details.insert(n, d);
                s.recompute_risk(n);
            }
            if let Ok(p) = patch {
                s.r.pr_patches.insert(n, DiffParser::parse(&p));
            }
            if let Some(c) = comments {
                s.r.pr_comments.insert(n, c);
            }
            s.pr_changed(n);
        });
        self.load_feedback(n, true).await;
        self.load_pr_commits(n, true).await;
    }

    /// The open pull requests, read again without the spinner and without starting any scan.
    pub async fn refresh_pull_requests_quietly(&self) {
        let Some((epoch, repo)) = self.current() else { return };
        if self.read(|s| s.r.pr_loading) {
            return;
        }
        let gh = GitHubClient::new(&repo.url);
        let Ok(all) = gh.open_pull_requests(100, false).await else { return };
        let checked = gh.open_pull_requests(60, true).await.unwrap_or_default();
        let fresh: HashMap<i64, PullRequest> = checked.into_iter().map(|p| (p.number, p)).collect();
        let changed = self.with_repo(epoch, |s| {
            let old: HashMap<i64, &PullRequest> = s.r.pull_requests.iter().map(|p| (p.number, p)).collect();
            // Checks are only read for the newest sixty; the rest keep what was known about them.
            let merged: Vec<PullRequest> = all
                .iter()
                .map(|p| match fresh.get(&p.number).or_else(|| old.get(&p.number).copied()) {
                    Some(known) => p.with_checks(known.checks, Some(known.mergeable)),
                    None => p.clone(),
                })
                .collect();
            if merged == s.r.pull_requests {
                return false;
            }
            s.set_pull_requests(merged);
            true
        });
        if changed == Some(true) {
            self.load_local_work().await;
        }
    }
}
