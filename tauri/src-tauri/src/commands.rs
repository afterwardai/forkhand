//! Everything the window can ask for. Each command is a thin door onto the state; what it does is in the `*_state` modules.
//! All are async so that work they start has a runtime to run on. Failures the person should see come back as
//! [`Failure`]; most others are reported by a toast the state sends itself.

use std::{path::PathBuf, sync::Arc};

use base64::Engine;
use chrono::{DateTime, Utc};
use forkhand_core::{
    activity::ActivityFilter,
    agent_choice::AgentChoice,
    agent_roster::StandingWork,
    chat::Subject,
    diff_parser::FileDiff,
    goals::FactoryAgent,
    job_templates::JobTemplate,
    jobs::{JobGrants, JobKind},
    jobs_write::WikiPage,
    listeners::Trigger,
    pr_action::PRAction,
    review_inline::InlineDraft,
    review_post::Event,
    tasks::{Brief, JobQuestion},
};
use serde::Serialize;
use serde_json::{json, Value};
use tauri::{AppHandle, State as Held};
use tauri_plugin_dialog::DialogExt;

use crate::{
    app::{App, Ui},
    app_state::{CommitFacts, Failure, GitAction},
    changes_state::CommitRequest,
    chat_state::ChatView,
    diagnostics, keys,
    run_jobs::RunRequest,
    updates,
    worktree_state::ThreadAction,
};

type A<'a> = Held<'a, Arc<App>>;
type R<T = ()> = Result<T, Failure>;

/// Every command the window can call. A command missing from this list cannot be called.
pub fn handler() -> impl Fn(tauri::ipc::Invoke) -> bool + Send + Sync + 'static {
    use crate::{commands, pure};
    tauri::generate_handler![
            commands::put_report,
            commands::snapshot,
            commands::ui_context,
            commands::set_setting,
            commands::get_key,
            commands::set_key,
            commands::copy_text,
            commands::open_url,
            commands::open_path,
            commands::reveal_path,
            commands::pick_folder,
            commands::copy_diagnostics,
            commands::show_crash_reports,
            commands::updates_configured,
            commands::check_for_update,
            commands::install_update,
            commands::open_repository,
            commands::forget_repository,
            commands::reload,
            commands::git,
            commands::file_diff,
            commands::select_commit,
            commands::set_history_scope,
            commands::commit_facts,
            commands::is_valid_ref_name,
            commands::load_pull_preview,
            commands::load_push_preview,
            commands::push_previewed,
            commands::commit,
            commands::discard,
            commands::ignore,
            commands::stash_all,
            commands::load_stashes,
            commands::stash_files,
            commands::restore_stash,
            commands::drop_stash,
            commands::load_author,
            commands::load_branch_rules,
            commands::add_note,
            commands::delete_note,
            commands::get_pr,
            commands::load_pull_requests,
            commands::refresh_pull_requests_quietly,
            commands::refresh_pr,
            commands::open_pr_link,
            commands::load_pr_detail,
            commands::load_feedback,
            commands::refresh_feedback_summaries,
            commands::load_pr_commits,
            commands::commit_diff,
            commands::post_review,
            commands::perform_pr_action,
            commands::act_on_threads,
            commands::scan_risk,
            commands::scan_with_agents,
            commands::scan_prs,
            commands::scan_with_agent,
            commands::head_log,
            commands::clear_models,
            commands::open_file,
            commands::open_report,
            commands::save_report_image,
            commands::open_wiki,
            commands::save_wiki,
            commands::edit_chat,
            commands::remove_chat_message,
            commands::retry_chat,
            commands::note_chat,
            commands::check_conflict,
            commands::load_local_work,
            commands::commit_local,
            commands::push_local,
            commands::get_run,
            commands::run_job,
            commands::run_as,
            commands::start_chat,
            commands::confirm_start,
            commands::undo_start,
            commands::rerun,
            commands::resolve_denials,
            commands::dismiss_denials,
            commands::always_allow,
            commands::allow_rules,
            commands::approve_plan,
            commands::reject_plan,
            commands::stop_run,
            commands::cancel_queued,
            commands::delete_run,
            commands::use_as_result,
            commands::post_job_comment,
            commands::apply_job_description,
            commands::capture_html,
            commands::post_preview,
            commands::post_review_with_comments,
            commands::refresh_worktree,
            commands::worktree_diff,
            commands::worktree_commit_diff,
            commands::commit_worktree,
            commands::push_worktree,
            commands::save_job,
            commands::delete_job,
            commands::get_chat,
            commands::send_chat,
            commands::stop_chat,
            commands::clear_chat,
            commands::set_chat_agent,
            commands::load_work,
            commands::load_factory,
            commands::save_factory_file,
            commands::create_factory_defaults,
            commands::load_factory_history,
            commands::scan_readiness,
            commands::save_board_config,
            commands::check_board,
            commands::create_task,
            commands::answer_task,
            commands::retry_task,
            commands::delete_task,
            commands::suspend_task,
            commands::resume_task,
            commands::resume_held,
            commands::dismiss_launch_banner,
            commands::start_goal,
            commands::approve_goal,
            commands::replan_goal,
            commands::cancel_goal,
            commands::delete_goal,
            commands::post_to_team,
            commands::save_agent,
            commands::add_agent,
            commands::remove_agent,
            commands::set_paused,
            commands::set_standing,
            commands::give_task,
            commands::save_template,
            commands::delete_template,
            commands::hire_team,
            commands::rescan_skills,
            commands::install_skill_pack,
            commands::add_listener,
            commands::delete_listener,
            commands::set_listener_enabled,
            commands::check_file_listeners,
            commands::load_inbox,
            commands::dismiss_inbox,
            commands::restore_dismissed,
            commands::load_fleet,
            commands::remove_worktrees,
            commands::prune_worktrees,
            commands::load_activity,
            commands::fetch_models,
            commands::fetch_open_code_models,
            commands::load_sessions,
            commands::load_wiki_vault,
            commands::write_wiki_vault,
            commands::set_wiki_vault_in_repo,
            commands::reveal_wiki_vault,
            commands::open_wiki_in_obsidian,
            commands::detect_harnesses,
            commands::hand_off,
            commands::open_run_in,
            commands::end_external,
            pure::catalog,
            pure::diff_render,
            pure::parse_patch,
            pure::markdown_parse,
            pure::highlight,
            pure::readable_text,
            pure::plain_text,
            pure::avatar_candidates,
            pure::parse_pr_link,
            pure::parse_reviewers,
            pure::model_maker,
            pure::permission_rules,
            pure::permission_cautions,
            pure::factory_validate,
            pure::board_parse,
            pure::job_problems,
            pure::file_tree,
            pure::conflict_layout,
            pure::model_options,
            pure::model_search,
            pure::insights,
            pure::run_tally,
            pure::run_trends,
            pure::recent_activity,
            pure::shift_log,
            pure::next_jobs,
            pure::work_board,
            pure::pipeline_board,
            pure::owner_groups,
            pure::inbox_groups,
            pure::views_sections,
            pure::fleet_overlaps,
            pure::start_preview,
            pure::pr_sessions,
            pure::commit_sessions,
            pure::worktree_sessions,
            pure::pr_for_commit,
            pure::agent_prompt_pr,
            pure::agent_prompt_worktree,
            pure::review_body,
            pure::review_plan,
            pure::wiki_html,
            pure::review_summary,
            pure::live_note,
    ]
}

// MARK: Window and system

#[tauri::command]
pub async fn snapshot(app: A<'_>) -> R<Value> {
    Ok(app.snapshot())
}

/// Keeps a page of model-written HTML for a sandboxed frame to load from `report://`.
#[tauri::command]
pub async fn put_report(reports: Held<'_, crate::report::Reports>, html: String) -> R<String> {
    Ok(reports.put(html))
}

/// What the window shows, so live sync watches the right things.
#[tauri::command]
pub async fn ui_context(app: A<'_>, ui: Ui) -> R {
    app.with(|s| s.ui = ui);
    Ok(())
}

#[tauri::command]
pub async fn set_setting(app: A<'_>, key: String, value: Value) -> R {
    let scan = key == "agentScanEnabled" && value.as_bool() == Some(true);
    app.with(|s| {
        s.settings.set(&key, value);
        if scan {
            s.r.agent_scan_error = None;
            s.mark(crate::app::Slice::Prs);
        }
        s.mark(crate::app::Slice::Settings);
    });
    if scan {
        app.scan_with_agents().await;
    }
    Ok(())
}

/// For the Settings field only: `account` is "liquid" or "openCode".
#[tauri::command]
pub async fn get_key(app: A<'_>, account: String) -> R<String> {
    Ok(app.with(|s| if account == "openCode" { s.open_code_key() } else { s.scan_key() }))
}

#[tauri::command]
pub async fn set_key(app: A<'_>, account: String, value: String) -> R {
    let account = if account == "openCode" { keys::OPEN_CODE } else { keys::LIQUID };
    app.with(|s| s.set_key(account, &value));
    Ok(())
}

#[tauri::command]
pub async fn copy_text(app: A<'_>, text: String) -> R {
    app.host.copy_text(&text);
    Ok(())
}

/// Web and mail links only: anything else could start a program.
#[tauri::command]
pub async fn open_url(app: A<'_>, url: String) -> R {
    let allowed = url::Url::parse(&url).is_ok_and(|u| matches!(u.scheme(), "https" | "http" | "mailto" | "obsidian"));
    if allowed {
        app.host.open_url(&url);
    }
    Ok(())
}

/// Opens a folder in the file manager. Files are shown, never run.
#[tauri::command]
pub async fn open_path(app: A<'_>, path: PathBuf) -> R {
    if path.is_dir() {
        app.host.open_path(&path);
    } else {
        app.host.reveal(&path);
    }
    Ok(())
}

#[tauri::command]
pub async fn reveal_path(app: A<'_>, path: PathBuf) -> R {
    app.host.reveal(&path);
    Ok(())
}

#[tauri::command]
pub async fn pick_folder(handle: AppHandle) -> R<Option<PathBuf>> {
    let picked = tokio::task::spawn_blocking(move || handle.dialog().file().blocking_pick_folder()).await.ok().flatten();
    Ok(picked.and_then(|p| p.into_path().ok()))
}

#[tauri::command]
pub async fn copy_diagnostics(app: A<'_>) -> R {
    app.host.copy_text(&diagnostics::text(&app.paths.crashes()));
    app.with(|s| s.toast(crate::app::ToastKind::Success, "Diagnostics copied", None));
    Ok(())
}

#[tauri::command]
pub async fn show_crash_reports(app: A<'_>) -> R {
    app.host.open_path(&diagnostics::reports_folder(&app.paths.crashes(), &app.paths.home));
    Ok(())
}

#[tauri::command]
pub async fn updates_configured(handle: AppHandle) -> R<bool> {
    Ok(updates::configured(&handle))
}

#[tauri::command]
pub async fn check_for_update(handle: AppHandle) -> R<Option<updates::Available>> {
    updates::check(&handle).await.map_err(|e| Failure::new("Couldn't check for updates", e))
}

#[tauri::command]
pub async fn install_update(handle: AppHandle) -> R {
    updates::install(&handle).await.map_err(|e| Failure::new("Couldn't install the update", e))
}

// MARK: Repository, history and changes

#[tauri::command]
pub async fn open_repository(app: A<'_>, path: String) -> R {
    app.open_repository(&path).await
}

#[tauri::command]
pub async fn forget_repository(app: A<'_>, path: String) -> R {
    app.with(|s| s.forget(&path));
    Ok(())
}

#[tauri::command]
pub async fn reload(app: A<'_>) -> R {
    app.reload().await
}

#[tauri::command]
pub async fn git(app: A<'_>, action: GitAction) -> R {
    app.git(action).await
}

#[tauri::command]
pub async fn file_diff(app: A<'_>, path: String, staged: Option<bool>, untracked: bool) -> R<FileDiff> {
    Ok(app.file_diff(path, staged, untracked).await)
}

#[tauri::command]
pub async fn select_commit(app: A<'_>, hash: String) -> R<Vec<FileDiff>> {
    Ok(app.select_commit(&hash).await)
}

#[tauri::command]
pub async fn set_history_scope(app: A<'_>, scope: String) -> R {
    app.set_history_scope(scope).await
}

#[tauri::command]
pub async fn commit_facts(app: A<'_>, sha: String) -> R<CommitFacts> {
    Ok(app.commit_facts(&sha).await)
}

#[tauri::command]
pub async fn is_valid_ref_name(app: A<'_>, name: String, tag: bool) -> R<bool> {
    Ok(app.is_valid_ref_name(&name, tag).await)
}

#[tauri::command]
pub async fn load_pull_preview(app: A<'_>) -> R {
    app.load_pull_preview().await;
    Ok(())
}

#[tauri::command]
pub async fn load_push_preview(app: A<'_>) -> R {
    app.load_push_preview().await;
    Ok(())
}

#[tauri::command]
pub async fn push_previewed(app: A<'_>) -> R {
    app.push_previewed().await
}

#[tauri::command]
pub async fn commit(app: A<'_>, request: CommitRequest) -> R {
    app.commit(request).await
}

#[tauri::command]
pub async fn discard(app: A<'_>, paths: Vec<String>) -> R {
    app.discard(paths).await
}

#[tauri::command]
pub async fn ignore(app: A<'_>, pattern: String) -> R {
    app.ignore(pattern).await
}

#[tauri::command]
pub async fn stash_all(app: A<'_>) -> R {
    app.stash_all().await
}

#[tauri::command]
pub async fn load_stashes(app: A<'_>) -> R {
    app.load_stashes().await;
    Ok(())
}

#[tauri::command]
pub async fn stash_files(app: A<'_>, reference: String) -> R<Vec<String>> {
    Ok(app.stash_files(&reference).await)
}

#[tauri::command]
pub async fn restore_stash(app: A<'_>, reference: String) -> R {
    app.restore_stash(reference).await
}

#[tauri::command]
pub async fn drop_stash(app: A<'_>, reference: String) -> R {
    app.drop_stash(reference).await
}

#[tauri::command]
pub async fn load_author(app: A<'_>) -> R {
    app.load_author().await;
    Ok(())
}

#[tauri::command]
pub async fn load_branch_rules(app: A<'_>) -> R {
    app.load_branch_rules().await;
    Ok(())
}

#[tauri::command]
pub async fn add_note(app: A<'_>, path: String, side: String, line: i64, text: String) -> R {
    app.with(|s| s.add_note(path, side, line, &text));
    Ok(())
}

#[tauri::command]
pub async fn delete_note(app: A<'_>, id: String) -> R {
    app.with(|s| s.delete_note(&id));
    Ok(())
}

// MARK: Pull requests

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PrPage {
    detail: Option<forkhand_core::pr_detail::PRDetail>,
    comments: Vec<forkhand_core::pr_detail::InlineComment>,
    patches: Option<Vec<FileDiff>>,
    loading: bool,
    error: Option<String>,
    feedback: Option<forkhand_core::feedback::PRFeedback>,
    feedback_loading: bool,
    feedback_error: Option<String>,
    commits: Option<Vec<forkhand_core::pr_commits::PRCommit>>,
    commits_loading: bool,
    /// The files in reading order: what could hurt most first, generated noise last.
    risk: Vec<forkhand_core::risk::RiskFile>,
}

/// What a pull request's page shows. Ask again on a `pr` event with its number.
#[tauri::command]
pub async fn get_pr(app: A<'_>, number: i64) -> R<PrPage> {
    Ok(app.read(|s| PrPage {
        detail: s.r.pr_details.get(&number).cloned(),
        comments: s.r.pr_comments.get(&number).cloned().unwrap_or_default(),
        patches: s.r.pr_patches.get(&number).cloned(),
        loading: s.r.pr_detail_loading.contains(&number),
        error: s.r.pr_detail_error.get(&number).cloned(),
        feedback: s.r.feedback.get(&number).cloned(),
        feedback_loading: s.r.feedback_loading.contains(&number),
        feedback_error: s.r.feedback_error.get(&number).cloned(),
        commits: s.r.pr_commits.get(&number).cloned(),
        commits_loading: s.r.pr_commits_loading.contains(&number),
        risk: s.r.pr_details.get(&number).map(|d| d.risk()).unwrap_or_default(),
    }))
}

#[tauri::command]
pub async fn load_pull_requests(app: A<'_>) -> R {
    app.load_pull_requests().await;
    Ok(())
}

#[tauri::command]
pub async fn refresh_pull_requests_quietly(app: A<'_>) -> R {
    app.refresh_pull_requests_quietly().await;
    Ok(())
}

#[tauri::command]
pub async fn refresh_pr(app: A<'_>, number: i64) -> R {
    app.refresh_pr(number).await;
    Ok(())
}

#[tauri::command]
pub async fn open_pr_link(app: A<'_>, number: i64, slug: Option<String>) -> R<Option<i64>> {
    Ok(app.open_pr_link(number, slug).await)
}

#[tauri::command]
pub async fn load_pr_detail(app: A<'_>, number: i64) -> R {
    app.load_pr_detail(number).await;
    Ok(())
}

#[tauri::command]
pub async fn load_feedback(app: A<'_>, number: i64, force: bool) -> R {
    app.load_feedback(number, force).await;
    Ok(())
}

#[tauri::command]
pub async fn refresh_feedback_summaries(app: A<'_>) -> R {
    app.refresh_feedback_summaries().await;
    Ok(())
}

#[tauri::command]
pub async fn load_pr_commits(app: A<'_>, number: i64, force: bool) -> R {
    app.load_pr_commits(number, force).await;
    Ok(())
}

#[tauri::command]
pub async fn commit_diff(app: A<'_>, sha: String) -> R<Vec<FileDiff>> {
    Ok(app.commit_diff(&sha).await)
}

#[tauri::command]
pub async fn post_review(app: A<'_>, number: i64, body: String, event: Event) -> R<Option<String>> {
    Ok(app.post_review(number, body, event).await)
}

#[tauri::command]
pub async fn perform_pr_action(app: A<'_>, number: i64, action: PRAction) -> R {
    app.perform_pr_action(number, action).await;
    Ok(())
}

#[tauri::command]
pub async fn act_on_threads(app: A<'_>, number: i64, actions: Vec<ThreadAction>) -> R<Option<String>> {
    Ok(app.act_on_threads(number, actions).await)
}

#[tauri::command]
pub async fn scan_risk(app: A<'_>) -> R {
    app.scan_risk().await;
    Ok(())
}

#[tauri::command]
pub async fn scan_with_agents(app: A<'_>) -> R {
    app.scan_with_agents().await;
    Ok(())
}

#[tauri::command]
pub async fn scan_prs(app: A<'_>, numbers: Vec<i64>) -> R {
    app.scan_prs(numbers).await;
    Ok(())
}

#[tauri::command]
pub async fn scan_with_agent(app: A<'_>, number: i64, retry: Option<bool>) -> R {
    // "Retry" and "Rescan" on the risk card forget what went wrong before.
    if retry == Some(true) {
        app.with(|s| s.forget_scan_failure(number));
    }
    app.scan_with_agent(number).await;
    Ok(())
}

#[tauri::command]
pub async fn check_conflict(app: A<'_>, a: i64, b: i64) -> R {
    app.check_conflict(a, b).await;
    Ok(())
}

#[tauri::command]
pub async fn load_local_work(app: A<'_>) -> R {
    app.load_local_work().await;
    Ok(())
}

#[tauri::command]
pub async fn commit_local(app: A<'_>, number: i64, message: String, push: bool) -> R {
    app.commit_local(number, message, push).await;
    Ok(())
}

#[tauri::command]
pub async fn push_local(app: A<'_>, number: i64) -> R {
    app.push_local(number).await;
    Ok(())
}

// MARK: Agent runs

/// A run whole, with the steps and words of a reply still being written. Ask again on a `run` event with its id.
#[tauri::command]
pub async fn get_run(app: A<'_>, id: String) -> R<Option<Value>> {
    Ok(app.read(|s| {
        let mut run = s.r.job_run(&id)?.clone();
        let live = s.live.get(&id);
        if let Some(live) = live {
            run.events.extend(live.events.iter().cloned());
        }
        // The output without the question it ended with, for "What it has so far".
        let answer = run.output.as_deref().map(|o| JobQuestion::extract(o).map_or_else(|| o.to_string(), |q| q.rest));
        let mut value = json!(run);
        value["denialRules"] = json!(crate::snapshot::denial_rules(&run));
        Some(json!({ "run": value, "reply": live.map(|l| &l.reply), "answer": answer }))
    }))
}

#[tauri::command]
pub async fn run_job(app: A<'_>, request: RunRequest) -> R<Option<String>> {
    Ok(app.with(|s| {
        s.load_jobs();
        let mut request = request;
        if let Some(id) = request.template_id.as_deref() {
            request.template = s.r.custom_jobs.iter().find(|t| t.id == id).cloned();
        }
        s.run_job(request)
    }))
}

#[tauri::command]
pub async fn run_as(app: A<'_>, job: String, pr: Option<i64>, task: String, agent_id: Option<String>) -> R<Option<String>> {
    Ok(app.with(|s| s.run_as(&job, pr, task, agent_id.as_deref())))
}

#[tauri::command]
pub async fn start_chat(
    app: A<'_>,
    message: String,
    pr_number: Option<i64>,
    worktree: bool,
    agent: Option<AgentChoice>,
) -> R<Option<String>> {
    Ok(app.with(|s| s.start_chat(&message, pr_number, worktree, agent)))
}

#[tauri::command]
pub async fn confirm_start(app: A<'_>, kind: JobKind, prs: Vec<i64>) -> R<Vec<String>> {
    Ok(app.with(|s| s.confirm_start(kind, &prs)))
}

#[tauri::command]
pub async fn undo_start(app: A<'_>, ids: Vec<String>) -> R {
    app.with(|s| s.undo_start(&ids));
    Ok(())
}

#[tauri::command]
pub async fn rerun(
    app: A<'_>,
    id: String,
    note: Option<String>,
    grants: Option<JobGrants>,
    agent: Option<AgentChoice>,
) -> R<Option<String>> {
    Ok(app.with(|s| s.rerun(&id, note, grants.unwrap_or_default(), agent)))
}

#[tauri::command]
pub async fn resolve_denials(app: A<'_>, id: String, yolo: bool) -> R<Option<String>> {
    Ok(app.with(|s| s.resolve_denials(&id, yolo)))
}

#[tauri::command]
pub async fn dismiss_denials(app: A<'_>, id: String) -> R {
    app.with(|s| s.dismiss_denials(&id));
    Ok(())
}

#[tauri::command]
pub async fn always_allow(app: A<'_>, id: String, for_agent: bool) -> R<Option<String>> {
    Ok(app.with(|s| s.always_allow(&id, for_agent)))
}

#[tauri::command]
pub async fn allow_rules(app: A<'_>, rules: Vec<String>, run_ids: Vec<String>) -> R {
    app.with(|s| s.allow_rules(&rules, &run_ids));
    Ok(())
}

#[tauri::command]
pub async fn approve_plan(app: A<'_>, id: String, plan: String) -> R {
    app.with(|s| s.approve_plan(&id, plan));
    Ok(())
}

#[tauri::command]
pub async fn reject_plan(app: A<'_>, id: String) -> R {
    app.with(|s| s.reject_plan(&id));
    Ok(())
}

#[tauri::command]
pub async fn stop_run(app: A<'_>, id: String) -> R {
    app.with(|s| s.stop_run(&id));
    Ok(())
}

#[tauri::command]
pub async fn cancel_queued(app: A<'_>, id: String) -> R {
    app.with(|s| s.cancel_queued(&id));
    Ok(())
}

#[tauri::command]
pub async fn delete_run(app: A<'_>, id: String) -> R {
    app.with(|s| s.delete_run(&id));
    Ok(())
}

#[tauri::command]
pub async fn use_as_result(app: A<'_>, id: String, text: String) -> R {
    app.with(|s| s.use_as_result(&id, text));
    Ok(())
}

#[tauri::command]
pub async fn post_job_comment(app: A<'_>, id: String, body: String) -> R<Option<String>> {
    Ok(app.post_job_comment(&id, &body).await)
}

#[tauri::command]
pub async fn apply_job_description(app: A<'_>, id: String, body: String) -> R<Option<String>> {
    Ok(app.apply_job_description(&id, &body).await)
}

/// The page as a PNG, base64, for the preview before it is posted.
#[tauri::command]
pub async fn capture_html(handle: AppHandle, html: String) -> R<String> {
    let png = crate::capture::png(&handle, &html).await.map_err(|e| Failure::new("Couldn't capture the preview", e))?;
    Ok(base64::engine::general_purpose::STANDARD.encode(png))
}

#[tauri::command]
pub async fn post_preview(app: A<'_>, id: String, png: String, text: String) -> R<Option<String>> {
    let png = base64::engine::general_purpose::STANDARD.decode(png).map_err(|e| Failure::new("Couldn't post the preview", e))?;
    Ok(app.post_preview(&id, png, &text).await)
}

#[tauri::command]
pub async fn post_review_with_comments(
    app: A<'_>,
    id: String,
    body: String,
    event: Event,
    comments: Vec<InlineDraft>,
) -> R<Option<String>> {
    Ok(app.post_review_with_comments(&id, &body, event, comments).await)
}

#[tauri::command]
pub async fn refresh_worktree(app: A<'_>, id: String) -> R<Value> {
    Ok(crate::snapshot::worktree(&app.refresh_worktree(&id).await))
}

#[tauri::command]
pub async fn worktree_diff(app: A<'_>, id: String) -> R<Vec<FileDiff>> {
    Ok(app.worktree_diff(&id).await)
}

#[tauri::command]
pub async fn worktree_commit_diff(app: A<'_>, id: String, sha: String) -> R<Vec<FileDiff>> {
    Ok(app.worktree_commit_diff(&id, &sha).await)
}

#[tauri::command]
pub async fn commit_worktree(app: A<'_>, id: String, message: String) -> R<Option<String>> {
    Ok(app.commit_worktree(&id, &message).await)
}

#[tauri::command]
pub async fn push_worktree(app: A<'_>, id: String) -> R<Option<String>> {
    Ok(app.push_worktree(&id).await)
}

#[tauri::command]
pub async fn save_job(app: A<'_>, template: JobTemplate, was_global: Option<bool>) -> R {
    app.with(|s| s.save_job(template, was_global)).map_err(|e| Failure::new("Couldn't save the job", e))
}

#[tauri::command]
pub async fn delete_job(app: A<'_>, id: String) -> R {
    app.with(|s| s.delete_job(&id));
    Ok(())
}

// MARK: Chat

#[tauri::command]
pub async fn get_chat(app: A<'_>, key: String) -> R<ChatView> {
    Ok(app.with(|s| {
        s.load_chats();
        s.chat_view(&key)
    }))
}

#[tauri::command]
pub async fn send_chat(
    app: A<'_>,
    key: String,
    subject: Subject,
    pr_number: Option<i64>,
    question: String,
    agent: Option<AgentChoice>,
) -> R {
    app.with(|s| s.send_chat(&key, subject, pr_number, &question, agent));
    Ok(())
}

#[tauri::command]
pub async fn stop_chat(app: A<'_>, key: String) -> R {
    app.with(|s| s.stop_chat(&key));
    Ok(())
}

#[tauri::command]
pub async fn clear_chat(app: A<'_>, key: String) -> R {
    app.with(|s| s.clear_chat(&key));
    Ok(())
}

#[tauri::command]
pub async fn set_chat_agent(app: A<'_>, key: String, agent: Option<AgentChoice>) -> R {
    app.with(|s| {
        s.set_chat_agent(&key, agent);
        s.chat_changed(&key);
    });
    Ok(())
}

/// Takes a message and everything after it out of the thread, so its words can be changed and sent again.
#[tauri::command]
pub async fn edit_chat(app: A<'_>, key: String, id: String) -> R {
    app.with(|s| s.edit_chat(&key, &id));
    Ok(())
}

#[tauri::command]
pub async fn remove_chat_message(app: A<'_>, key: String, id: String) -> R {
    app.with(|s| s.remove_chat_message(&key, &id));
    Ok(())
}

/// Asks the question again in place of the reply `id`.
#[tauri::command]
pub async fn retry_chat(
    app: A<'_>,
    key: String,
    id: String,
    subject: Subject,
    pr_number: Option<i64>,
    question: String,
    agent: Option<AgentChoice>,
) -> R {
    app.with(|s| s.retry_chat(&key, &id, subject, pr_number, &question, agent));
    Ok(())
}

/// Writes what the person asked the agent to do into the thread, so it shows why the next attempt started.
#[tauri::command]
pub async fn note_chat(app: A<'_>, key: String, text: String) -> R {
    app.with(|s| s.note_chat(&key, &text));
    Ok(())
}

// MARK: Files

/// The commits on the branch you are on, newest first.
#[tauri::command]
pub async fn head_log(app: A<'_>) -> R<Vec<forkhand_core::models::Commit>> {
    Ok(app.head_log().await)
}

/// The list belongs to the endpoint it came from: forgotten when another is chosen.
#[tauri::command]
pub async fn clear_models(app: A<'_>) -> R {
    app.with(|s| s.clear_models());
    Ok(())
}

/// "Open with Default Program" on a changed file. Only for files inside the repository, by their path in it.
#[tauri::command]
pub async fn open_file(app: A<'_>, path: String) -> R {
    if let Some(file) = app.read(|s| s.repo_file(&path)) {
        app.host.open_path(&file);
    }
    Ok(())
}

/// A visual report in the web browser.
#[tauri::command]
pub async fn open_report(app: A<'_>, id: String) -> R {
    let page = app.read(|s| s.report_page(&id));
    if let Some((name, html)) = page {
        app.open_page(&name, &html).map_err(|e| Failure::new("Couldn't open the report", e))?;
    }
    Ok(())
}

#[tauri::command]
pub async fn open_wiki(app: A<'_>) -> R {
    let (name, html) = app.read(|s| (s.wiki_file_name(), s.wiki_export()));
    app.open_page(&format!("forkhand-wiki-{name}.html"), &html).map_err(|e| Failure::new("Couldn't open the wiki", e))
}

/// Asks where to save; `None` when the person cancels.
async fn save_panel(handle: &AppHandle, kind: &'static str, extension: &'static str, name: String) -> Option<PathBuf> {
    let handle = handle.clone();
    let picked = tokio::task::spawn_blocking(move || {
        handle.dialog().file().add_filter(kind, &[extension]).set_file_name(name).blocking_save_file()
    });
    picked.await.ok().flatten().and_then(|p| p.into_path().ok())
}

#[tauri::command]
pub async fn save_report_image(handle: AppHandle, app: A<'_>, id: String) -> R {
    let found = app.read(|s| {
        let run = s.r.job_run(&id)?;
        let on = run.pr_number.map_or_else(|| "repo".to_string(), |n| n.to_string());
        Some((format!("{}-{on}.png", run.kind.raw_value()), run.output.clone()?))
    });
    let Some((name, html)) = found else { return Ok(()) };
    let Some(file) = save_panel(&handle, "PNG image", "png", name).await else { return Ok(()) };
    let failed = |e: String| Failure::new("Couldn't save the image", e);
    let png = crate::capture::png(&handle, &html).await.map_err(failed)?;
    std::fs::write(file, png).map_err(|e| failed(e.to_string()))
}

#[tauri::command]
pub async fn save_wiki(handle: AppHandle, app: A<'_>) -> R {
    let (name, html) = app.read(|s| (s.wiki_file_name(), s.wiki_export()));
    let Some(file) = save_panel(&handle, "HTML page", "html", format!("{name}-wiki.html")).await else { return Ok(()) };
    std::fs::write(file, html).map_err(|e| Failure::new("Couldn't save the wiki", e))
}

// MARK: Factory and board

/// Reads the repository's runs, tasks, goals, listeners, chats and factory files, as the pages that show them appear.
#[tauri::command]
pub async fn load_work(app: A<'_>) -> R {
    app.with(|s| {
        s.load_jobs();
        s.load_factory();
        s.load_chats();
    });
    Ok(())
}

#[tauri::command]
pub async fn load_factory(app: A<'_>) -> R {
    app.with(|s| s.load_factory());
    Ok(())
}

/// `path` is inside `.factory/`.
#[tauri::command]
pub async fn save_factory_file(app: A<'_>, path: String, text: String) -> R {
    app.with(|s| s.save_factory_file(&path, &text)).map_err(|e| Failure::new("Couldn't save the file", e))
}

#[tauri::command]
pub async fn create_factory_defaults(app: A<'_>) -> R {
    app.with(|s| s.create_factory_defaults());
    Ok(())
}

#[tauri::command]
pub async fn load_factory_history(app: A<'_>) -> R {
    app.load_factory_history().await;
    Ok(())
}

#[tauri::command]
pub async fn scan_readiness(app: A<'_>) -> R {
    app.scan_readiness().await;
    Ok(())
}

#[tauri::command]
pub async fn save_board_config(app: A<'_>, text: String) -> R {
    app.with(|s| s.save_board_config(&text)).map_err(|e| Failure::new("Couldn't save the board settings", e))
}

#[tauri::command]
pub async fn check_board(app: A<'_>, text: Option<String>) -> R {
    match text {
        Some(text) => app.check_board_form(&text).await,
        None => app.check_board().await,
    }
    Ok(())
}

// MARK: Tasks, goals, team and listeners

#[tauri::command]
pub async fn create_task(
    app: A<'_>,
    job: String,
    pr: Option<i64>,
    brief: Brief,
    needs: Vec<String>,
    title: Option<String>,
) -> R<Option<String>> {
    Ok(app.with(|s| s.create_task(&job, pr, brief, needs, title)))
}

#[tauri::command]
pub async fn answer_task(app: A<'_>, id: String, text: String) -> R {
    app.with(|s| s.answer_task(&id, &text));
    Ok(())
}

#[tauri::command]
pub async fn retry_task(app: A<'_>, id: String) -> R {
    app.with(|s| s.retry_task(&id));
    Ok(())
}

#[tauri::command]
pub async fn delete_task(app: A<'_>, id: String) -> R {
    app.with(|s| s.delete_task(&id));
    Ok(())
}

#[tauri::command]
pub async fn suspend_task(app: A<'_>, id: String, reason: String) -> R {
    app.with(|s| s.suspend_task(&id, &reason));
    Ok(())
}

#[tauri::command]
pub async fn resume_task(app: A<'_>, id: String) -> R {
    app.with(|s| s.resume_task(&id));
    Ok(())
}

#[tauri::command]
pub async fn resume_held(app: A<'_>) -> R {
    app.with(|s| s.resume_held());
    Ok(())
}

#[tauri::command]
pub async fn dismiss_launch_banner(app: A<'_>) -> R {
    app.with(|s| s.dismiss_launch_banner());
    Ok(())
}

#[tauri::command]
pub async fn start_goal(app: A<'_>, prompt: String) -> R<Option<String>> {
    Ok(app.with(|s| s.start_goal(&prompt)))
}

#[tauri::command]
pub async fn approve_goal(app: A<'_>, id: String) -> R {
    app.with(|s| s.approve_goal(&id));
    Ok(())
}

#[tauri::command]
pub async fn replan_goal(app: A<'_>, id: String, note: String) -> R {
    app.with(|s| s.replan_goal(&id, &note));
    Ok(())
}

#[tauri::command]
pub async fn cancel_goal(app: A<'_>, id: String) -> R {
    app.with(|s| s.cancel_goal(&id));
    Ok(())
}

#[tauri::command]
pub async fn delete_goal(app: A<'_>, id: String) -> R {
    app.with(|s| s.delete_goal(&id));
    Ok(())
}

#[tauri::command]
pub async fn post_to_team(app: A<'_>, goal_id: String, text: String, to: String) -> R {
    app.with(|s| s.post_to_team(&goal_id, &text, &to));
    Ok(())
}

#[tauri::command]
pub async fn save_agent(app: A<'_>, agent: FactoryAgent) -> R {
    app.with(|s| s.save_agent(agent));
    Ok(())
}

#[tauri::command]
pub async fn add_agent(app: A<'_>, draft: FactoryAgent) -> R<String> {
    Ok(app.with(|s| s.add_agent(draft)))
}

#[tauri::command]
pub async fn remove_agent(app: A<'_>, id: String) -> R {
    app.with(|s| s.remove_agent(&id));
    Ok(())
}

#[tauri::command]
pub async fn set_paused(app: A<'_>, id: String, paused: bool) -> R {
    app.with(|s| s.set_paused(&id, paused));
    Ok(())
}

#[tauri::command]
pub async fn set_standing(app: A<'_>, id: String, work: StandingWork, on: bool) -> R {
    app.with(|s| s.set_standing(&id, work, on));
    Ok(())
}

#[tauri::command]
pub async fn give_task(app: A<'_>, text: String, agent_id: String) -> R<Option<String>> {
    Ok(app.with(|s| s.give_task(&text, &agent_id)))
}

#[tauri::command]
pub async fn save_template(app: A<'_>, agent_id: String) -> R {
    app.with(|s| s.save_template(&agent_id));
    Ok(())
}

#[tauri::command]
pub async fn delete_template(app: A<'_>, id: String) -> R {
    app.with(|s| s.delete_template(&id));
    Ok(())
}

#[tauri::command]
pub async fn hire_team(app: A<'_>, team: String) -> R<usize> {
    Ok(app.with(|s| s.hire_team(&team)))
}

#[tauri::command]
pub async fn rescan_skills(app: A<'_>) -> R {
    app.rescan_skills().await;
    Ok(())
}

#[tauri::command]
pub async fn install_skill_pack(app: A<'_>, id: String) -> R {
    app.install_skill_pack(&id).await;
    Ok(())
}

#[tauri::command]
pub async fn add_listener(
    app: A<'_>,
    trigger: Trigger,
    expires_at: Option<DateTime<Utc>>,
    cap_usd: Option<f64>,
    pattern: Option<String>,
) -> R {
    app.with(|s| s.add_listener(trigger, expires_at, cap_usd, pattern));
    Ok(())
}

#[tauri::command]
pub async fn delete_listener(app: A<'_>, id: String) -> R {
    app.with(|s| s.delete_listener(&id));
    Ok(())
}

#[tauri::command]
pub async fn set_listener_enabled(app: A<'_>, id: String, enabled: bool) -> R {
    app.with(|s| s.set_listener_enabled(&id, enabled));
    Ok(())
}

#[tauri::command]
pub async fn check_file_listeners(app: A<'_>) -> R {
    app.check_file_listeners().await;
    Ok(())
}

// MARK: Inbox, worktrees, activity, models, sessions, wiki and other tools

#[tauri::command]
pub async fn load_inbox(app: A<'_>) -> R {
    app.load_inbox().await;
    Ok(())
}

#[tauri::command]
pub async fn dismiss_inbox(app: A<'_>, id: String) -> R {
    app.with(|s| s.dismiss_inbox(&id));
    Ok(())
}

#[tauri::command]
pub async fn restore_dismissed(app: A<'_>) -> R {
    app.with(|s| s.restore_dismissed());
    Ok(())
}

#[tauri::command]
pub async fn load_fleet(app: A<'_>) -> R {
    app.load_fleet().await;
    Ok(())
}

#[tauri::command]
pub async fn remove_worktrees(app: A<'_>, paths: Vec<String>) -> R {
    app.remove_worktrees(paths).await
}

#[tauri::command]
pub async fn prune_worktrees(app: A<'_>) -> R {
    app.prune_worktrees().await
}

#[tauri::command]
pub async fn load_activity(app: A<'_>, days: u32, all_branches: bool, ignore_generated: bool, filter: ActivityFilter) -> R {
    app.load_activity(days, all_branches, ignore_generated, filter).await;
    Ok(())
}

#[tauri::command]
pub async fn fetch_models(app: A<'_>, origin: Option<String>, key: Option<String>) -> R {
    app.fetch_models(origin, key).await;
    Ok(())
}

#[tauri::command]
pub async fn fetch_open_code_models(app: A<'_>) -> R {
    app.fetch_open_code_models().await;
    Ok(())
}

#[tauri::command]
pub async fn load_sessions(app: A<'_>) -> R {
    app.load_sessions().await;
    Ok(())
}

#[tauri::command]
pub async fn load_wiki_vault(app: A<'_>) -> R {
    app.load_wiki_vault().await;
    Ok(())
}

#[tauri::command]
pub async fn write_wiki_vault(app: A<'_>, pages: Vec<WikiPage>, model: Option<String>) -> R {
    app.write_wiki_vault(pages, model).await;
    Ok(())
}

#[tauri::command]
pub async fn set_wiki_vault_in_repo(app: A<'_>, in_repo: bool) -> R {
    app.set_wiki_vault_in_repo(in_repo).await;
    Ok(())
}

#[tauri::command]
pub async fn reveal_wiki_vault(app: A<'_>) -> R {
    app.reveal_wiki_vault();
    Ok(())
}

#[tauri::command]
pub async fn open_wiki_in_obsidian(app: A<'_>) -> R {
    app.open_wiki_in_obsidian();
    Ok(())
}

#[tauri::command]
pub async fn detect_harnesses(app: A<'_>) -> R {
    app.detect_harnesses().await;
    Ok(())
}

#[tauri::command]
pub async fn hand_off(app: A<'_>, message: String, pr_number: Option<i64>, worktree: bool, tool: String) -> R<Option<String>> {
    Ok(app.hand_off(&message, pr_number, worktree, &tool).await)
}

#[tauri::command]
pub async fn open_run_in(app: A<'_>, id: String, tool: String) -> R {
    app.open_run_in(&id, &tool);
    Ok(())
}

#[tauri::command]
pub async fn end_external(app: A<'_>, id: String) -> R {
    let epoch = app.read(|s| s.epoch);
    app.end_external(&id, epoch, false).await;
    Ok(())
}
