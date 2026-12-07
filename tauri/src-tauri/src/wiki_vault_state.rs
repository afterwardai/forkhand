//! The wiki's vault on disk: where it is, reading it, writing it, and opening it in Obsidian (`WikiVaultState.swift`).

use std::path::{Path, PathBuf};

use chrono::Utc;
use forkhand_core::{
    jobs::{JobKind, JobStatus},
    jobs_write::{WikiPage, WikiPages},
    palette::AppTheme,
    wiki_site::WikiSite,
    wiki_vault::WikiVault,
};

use crate::app::{App, Slice, State, ToastKind};

impl State {
    /// On this computer the vault sits in the app's data folder, one per repository. In the repository it is `docs/wiki`.
    pub fn wiki_vault_dir(&self) -> Option<PathBuf> {
        let root = self.r.root()?;
        Some(if self.settings.bool("wikiVaultInRepo", false) {
            Path::new(&root).join("docs/wiki")
        } else {
            self.paths.wiki_vault(&root)
        })
    }

    pub fn last_wiki_run_pages(&self) -> Vec<WikiPage> {
        self.r
            .job_runs
            .iter()
            .find(|r| r.kind == JobKind::Wiki && r.status == JobStatus::Done)
            .and_then(|r| r.output.as_deref())
            .map(WikiPages::decode)
            .unwrap_or_default()
    }

    /// Read from the vault; until one has been written, from the last finished wiki run.
    pub fn wiki_pages(&self) -> Vec<WikiPage> {
        if self.r.vault_pages.is_empty() {
            self.last_wiki_run_pages()
        } else {
            self.r.vault_pages.clone()
        }
    }

    /// The wiki as one web page. With a theme it matches the app; without one it follows whoever opens it.
    pub fn wiki_site(&self, theme: Option<AppTheme>) -> String {
        let run = self.r.job_runs.iter().find(|r| r.kind == JobKind::Wiki && r.status == JobStatus::Done);
        let date = run.and_then(|r| r.finished_at).unwrap_or_else(Utc::now);
        let (name, pages, model) = (self.r.display_name(), self.wiki_pages(), run.and_then(|r| r.model.as_deref()));
        WikiSite::html_themed(&name, &pages, model, date, theme)
    }

    /// The page "Open in browser" and "Save HTML…" write.
    pub fn wiki_export(&self) -> String {
        self.wiki_site(None)
    }

    pub fn wiki_file_name(&self) -> String {
        WikiSite::slug(&self.r.display_name())
    }

    fn last_wiki_model(&self) -> Option<String> {
        self.r.job_runs.iter().find(|r| r.kind == JobKind::Wiki && r.status == JobStatus::Done).and_then(|r| r.model.clone())
    }
}

async fn read_pages(dir: PathBuf) -> Vec<WikiPage> {
    tokio::task::spawn_blocking(move || WikiVault::pages(&WikiVault::read(&dir))).await.unwrap_or_default()
}

impl App {
    /// Reads the vault. With none yet, one is made from the last wiki run's Markdown pages, so an older wiki needn't be rebuilt.
    pub async fn load_wiki_vault(&self) {
        let Some((epoch, _)) = self.current() else { return };
        let Some(dir) = self.read(|s| s.wiki_vault_dir()) else { return };
        let pages = read_pages(dir).await;
        if pages.is_empty() {
            let (last, model) = self.read(|s| (s.last_wiki_run_pages(), s.last_wiki_model()));
            if last.iter().any(|p| p.markdown.is_some()) {
                self.write_wiki_vault(last, model).await;
                return;
            }
        }
        self.with_repo(epoch, |s| {
            s.r.vault_pages = pages;
            s.mark(Slice::Wiki);
        });
    }

    pub async fn write_wiki_vault(&self, pages: Vec<WikiPage>, model: Option<String>) {
        let Some((epoch, _)) = self.current() else { return };
        let found = self.read(|s| s.wiki_vault_dir().map(|d| (d, s.r.display_name())));
        let Some((dir, name)) = found else { return };
        if pages.is_empty() {
            return;
        }
        let files = WikiVault::files(&pages, &name, model.as_deref(), Utc::now());
        let target = dir.clone();
        let written = tokio::task::spawn_blocking(move || WikiVault::write(&files, &target)).await;
        match written {
            Ok(Ok(())) => {
                let pages = read_pages(dir).await;
                self.with_repo(epoch, |s| {
                    s.r.vault_pages = pages;
                    s.mark(Slice::Wiki);
                });
            }
            Ok(Err(e)) => self.with(|s| s.toast(ToastKind::Error, "Couldn't write the wiki's vault", e.to_string())),
            Err(e) => self.with(|s| s.toast(ToastKind::Error, "Couldn't write the wiki's vault", e.to_string())),
        }
    }

    /// Moves the vault between this computer and the repository by writing it in the new place. The old copy is left where it was.
    pub async fn set_wiki_vault_in_repo(&self, in_repo: bool) {
        let change = self.with(|s| {
            if s.settings.bool("wikiVaultInRepo", false) == in_repo {
                return None;
            }
            let pages = s.wiki_pages();
            let model = s.last_wiki_model();
            s.settings.set("wikiVaultInRepo", in_repo);
            s.mark(Slice::Settings);
            s.mark(Slice::Wiki);
            Some((pages, model))
        });
        let Some((pages, model)) = change else { return };
        self.write_wiki_vault(pages, model).await;
        self.with(|s| {
            if in_repo {
                s.toast(ToastKind::Success, "The vault is in docs/wiki", "It will show up as changes to commit.".to_string());
            } else {
                s.toast(
                    ToastKind::Success,
                    "The vault is on this computer",
                    "The copy in docs/wiki was left in place; delete it if you don't want it.".to_string(),
                );
            }
        });
    }

    pub fn reveal_wiki_vault(&self) {
        if let Some(dir) = self.read(|s| s.wiki_vault_dir()) {
            self.host.reveal(&dir.join(WikiVault::INDEX_NAME));
        }
    }

    /// Opens the vault's front page in Obsidian. Obsidian only opens folders it already knows as vaults, so the folder is shown too.
    pub fn open_wiki_in_obsidian(&self) {
        let Some(dir) = self.read(|s| s.wiki_vault_dir()) else { return };
        let index = dir.join(WikiVault::INDEX_NAME).display().to_string();
        let mut url = url::Url::parse("obsidian://open").expect("fixed address");
        url.query_pairs_mut().append_pair("path", &index);
        // Obsidian reads `+` literally, so spaces have to be %20.
        let url = url.to_string().replace('+', "%20");
        self.host.open_url(&url);
        self.with(|s| {
            s.toast(
                ToastKind::Info,
                "Opening in Obsidian",
                "If Obsidian says the vault isn't found, choose Open folder as vault and pick the folder shown in your file manager.".to_string(),
            )
        });
        self.reveal_wiki_vault();
    }
}
