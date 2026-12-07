//! The state against throwaway repositories. Nothing here starts a model, posts anywhere or reads the real app's data: every
//! path is under a temporary folder, a job is only asked for with the day's budget at zero, so it is refused before it starts.

use std::{collections::HashMap, path::Path, process::Command, sync::Arc};

use forkhand_core::{jobs::JobKind, working_changes::FileSelection};
use tempfile::TempDir;

use crate::{
    app::App,
    app_state::GitAction,
    changes_state::{commit_message, summary_placeholder, CommitRequest},
    host::Recorder,
    paths::Paths,
    run_jobs::RunRequest,
    settings::Settings,
};

fn git(repo: &Path, args: &[&str]) {
    let ok = Command::new("git").args(args).current_dir(repo).output().is_ok_and(|o| o.status.success());
    assert!(ok, "git {args:?}");
}

struct Fixture {
    app: Arc<App>,
    host: Arc<Recorder>,
    repo: std::path::PathBuf,
    _dir: TempDir,
}

async fn fixture() -> Fixture {
    let dir = tempfile::tempdir().unwrap();
    let repo = dir.path().join("repo");
    std::fs::create_dir_all(&repo).unwrap();
    git(&repo, &["init", "-b", "main"]);
    git(&repo, &["config", "user.name", "Test"]);
    git(&repo, &["config", "user.email", "test@example.com"]);
    git(&repo, &["config", "commit.gpgsign", "false"]);
    std::fs::write(repo.join("a.txt"), "one\n").unwrap();
    git(&repo, &["add", "-A"]);
    git(&repo, &["commit", "-m", "first"]);

    let paths = Paths::under(&dir.path().join("sandbox"));
    let settings = Settings::load(paths.settings_file());
    let host = Arc::new(Recorder::default());
    let app = App::new(paths, settings, host.clone());
    app.open_repository(&repo.display().to_string()).await.unwrap();
    Fixture { app, host, repo, _dir: dir }
}

fn all_changes(app: &App) -> HashMap<String, FileSelection> {
    app.read(|s| s.r.changes.iter().map(|c| (c.path.clone(), FileSelection::All)).collect())
}

fn titles(host: &Recorder) -> Vec<String> {
    host.named("toast").iter().filter_map(|t| t["title"].as_str().map(str::to_string)).collect()
}

#[tokio::test(flavor = "multi_thread")]
async fn opening_a_repository_fills_the_snapshot() {
    let f = fixture().await;
    let snapshot = f.app.snapshot();
    let slices = &snapshot["slices"];
    assert_eq!(slices["repo"]["currentBranch"], "main");
    assert_eq!(slices["history"]["rows"].as_array().unwrap().len(), 1);
    assert_eq!(slices["settings"]["recents"].as_array().unwrap().len(), 1);
    assert_eq!(slices.as_object().unwrap().len(), crate::app::Slice::ALL.len());
    assert!(f.host.named("state").iter().any(|e| e["slice"] == "repo"));
}

#[tokio::test(flavor = "multi_thread")]
async fn commits_only_what_is_ticked() {
    let f = fixture().await;
    std::fs::write(f.repo.join("a.txt"), "two\n").unwrap();
    std::fs::write(f.repo.join("b.txt"), "new\n").unwrap();
    f.app.reload().await.unwrap();
    let selection = HashMap::from([("b.txt".to_string(), FileSelection::All)]);
    f.app.commit(CommitRequest { selection, ..Default::default() }).await.unwrap();

    let left: Vec<String> = f.app.read(|s| s.r.changes.iter().map(|c| c.path.clone()).collect());
    assert_eq!(left, ["a.txt"]);
    assert_eq!(f.app.read(|s| s.r.rows[0].commit.subject.clone()), "Create b.txt");
    assert!(titles(&f.host).contains(&"Committed to main".to_string()));
}

#[tokio::test(flavor = "multi_thread")]
async fn stash_discard_and_ignore() {
    let f = fixture().await;
    std::fs::write(f.repo.join("a.txt"), "two\n").unwrap();
    f.app.reload().await.unwrap();
    f.app.stash_all().await.unwrap();
    let stash = f.app.read(|s| s.r.stashes[0].reference.clone());
    assert_eq!(f.app.stash_files(&stash).await, ["a.txt"]);
    f.app.restore_stash(stash).await.unwrap();
    assert_eq!(all_changes(&f.app).len(), 1);

    f.app.discard(vec!["a.txt".into()]).await.unwrap();
    assert!(all_changes(&f.app).is_empty());

    f.app.ignore("*.log".into()).await.unwrap();
    assert!(std::fs::read_to_string(f.repo.join(".gitignore")).unwrap().contains("*.log"));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_failed_git_action_says_why() {
    let f = fixture().await;
    let failure = f.app.git(GitAction::Checkout { name: "nope".into(), is_remote: false }).await.unwrap_err();
    assert!(!failure.title.is_empty() && !failure.message.is_empty());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_spent_budget_starts_nothing() {
    let f = fixture().await;
    let started = f.app.with(|s| {
        s.load_jobs();
        s.load_factory();
        // The file cannot say zero, so it is set here.
        s.r.factory.daily_usd = 0.0;
        s.run_job(RunRequest::new(JobKind::Wiki, None))
    });
    f.app.read(|s| {
        let run = s.r.job_run(&started.unwrap()).unwrap();
        assert_eq!(run.status, forkhand_core::jobs::JobStatus::Failed);
        assert!(run.error.as_deref().unwrap().starts_with("Today's budget"));
        assert!(s.run_tasks.is_empty());
    });
}

#[tokio::test(flavor = "multi_thread")]
async fn tasks_goals_and_listeners_are_saved_in_the_sandbox() {
    let f = fixture().await;
    f.app.with(|s| {
        s.load_jobs();
        s.add_listener(forkhand_core::listeners::Trigger::CiFails, None, Some(1.0), None);
        s.add_note("a.txt".into(), "R".into(), 1, "  look here  ");
    });
    let (listeners, notes, file) = f.app.read(|s| {
        let root = s.r.root().unwrap();
        (s.r.listeners.len(), s.repo_notes(), s.paths.listeners_file(&root))
    });
    assert_eq!(listeners, 1);
    assert_eq!(notes[0].text, "look here");
    assert!(file.starts_with(f._dir.path()) && file.exists());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_job_cannot_be_saved_outside_its_folder() {
    let f = fixture().await;
    let mut template = forkhand_core::job_templates::JobTemplate::new("x", "do it");
    template.id = "../../escape".into();
    f.app.with(|s| s.save_job(template, None)).unwrap();
    let ids: Vec<String> = f.app.read(|s| s.r.custom_jobs.iter().map(|t| t.id.clone()).collect());
    assert_eq!(ids.len(), 1);
    assert!(!ids[0].contains(['/', '.']));
    assert!(f.repo.join(format!(".factory/tasks/{}.yml", ids[0])).exists());
}

#[tokio::test(flavor = "multi_thread")]
async fn activity_reads_git_again_after_new_commits() {
    let f = fixture().await;
    let load = || f.app.load_activity(30, true, true, forkhand_core::activity::ActivityFilter::All);
    load().await;
    assert_eq!(f.app.read(|s| s.r.activity_commits.len()), 1);
    std::fs::write(f.repo.join("b.txt"), "new\n").unwrap();
    git(&f.repo, &["add", "-A"]);
    git(&f.repo, &["commit", "-m", "second"]);
    f.app.reload().await.unwrap();
    load().await;
    assert_eq!(f.app.read(|s| s.r.activity_commits.len()), 2);
    assert_eq!(f.app.head_log().await.len(), 2);
}

#[tokio::test(flavor = "multi_thread")]
async fn chat_messages_are_removed_and_noted_by_hand() {
    let f = fixture().await;
    let texts = || f.app.read(|s| s.chat_view("pr:1").thread.messages.iter().map(|m| (m.id.clone(), m.text.clone())).collect::<Vec<_>>());
    let say = |t: &str| f.app.with(|s| s.note_chat("pr:1", t));
    for t in ["one", "two", "three", "  "] {
        say(t);
    }
    assert_eq!(texts().len(), 3);
    let second = texts()[1].0.clone();
    f.app.with(|s| s.remove_chat_message("pr:1", &second));
    assert_eq!(texts().iter().map(|t| t.1.as_str()).collect::<Vec<_>>(), ["one", "three"]);
    let first = texts()[0].0.clone();
    f.app.with(|s| s.edit_chat("pr:1", &first));
    assert!(texts().is_empty());
}

#[tokio::test(flavor = "multi_thread")]
async fn only_files_of_the_repository_open_with_their_program() {
    let f = fixture().await;
    assert!(f.app.read(|s| s.repo_file("a.txt")).is_some());
    for outside in ["../a.txt", "/etc/hosts", "missing.txt"] {
        assert!(f.app.read(|s| s.repo_file(outside)).is_none(), "{outside}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn reading_a_key_tells_the_window() {
    let f = fixture().await;
    assert!(f.app.snapshot()["slices"]["settings"]["hasScanKey"].is_null());
    let before = f.host.named("state").iter().filter(|e| e["slice"] == "settings").count();
    f.app.scan_key();
    assert!(f.host.named("state").iter().filter(|e| e["slice"] == "settings").count() > before);
    assert!(!f.app.snapshot()["slices"]["settings"]["hasScanKey"].is_null());
}

#[test]
fn an_empty_summary_is_named_after_the_file() {
    use forkhand_core::models::FileChange;
    let added = FileChange { path: "dir/new.rs".into(), index: '?', worktree: '?' };
    let gone = FileChange { path: "old.rs".into(), index: ' ', worktree: 'D' };
    assert_eq!(summary_placeholder(&[&added]), "Create new.rs");
    assert_eq!(summary_placeholder(&[&gone]), "Delete old.rs");
    assert_eq!(summary_placeholder(&[&added, &gone]), "Update 2 files");
    assert_eq!(summary_placeholder(&[]), "Update files");
    let request = CommitRequest { description: "why".into(), co_authors: vec!["A <a@b.c>".into()], ..Default::default() };
    assert_eq!(commit_message(&request, &[&gone]), "Delete old.rs\n\nwhy\n\nCo-authored-by: A <a@b.c>");
}

#[test]
fn themes_css_is_current() {
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("../src/theme/palettes.css");
    let css = crate::pure::themes_css();
    if std::env::var_os("UPDATE_THEMES").is_some() {
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(&path, &css).unwrap();
    }
    assert_eq!(std::fs::read_to_string(&path).unwrap_or_default(), css, "run: UPDATE_THEMES=1 cargo test -p forkhand themes");
}

#[tokio::test(flavor = "multi_thread")]
async fn the_apps_own_agent_templates_are_offered_beside_yours() {
    let f = fixture().await;
    let sent = &f.app.snapshot()["slices"]["team"]["templates"];
    assert_eq!(sent.as_array().unwrap().len(), forkhand_core::agent_templates::AgentTemplate::built_in().len());
}
