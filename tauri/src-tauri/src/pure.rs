//! Commands that work something out and change nothing: the core's rules, so the window never writes them a second time.

use std::{
    collections::{BTreeMap, HashMap, HashSet},
    sync::Arc,
};

use chrono::{DateTime, Local, Utc, Weekday};
use forkhand_core::{
    agent_choice::{AgentChoice, Source},
    agent_permissions::{AgentPermissions, SUGGESTIONS},
    agent_roster::StandingWork,
    avatar_source::AvatarSource,
    chat::ChatPrompts,
    commit_actions::ResetMode,
    conflict_radar::{ConflictLayout, GraphEdge},
    diff_parser::{DiffLine, DiffParser, FileDiff, IntralineDiff},
    factory_config::FactoryConfig,
    file_tree::FileTree,
    fleet::{Fleet, FleetEntry, FleetOverlap},
    goal_presets::GoalPresets,
    harness::Harness,
    inbox::{InboxBuilder, InboxKind},
    insights::Insights,
    job_templates::JobTemplates,
    jobs::{JobKind, JobStatus, JobStream},
    listeners::Trigger,
    markdown_blocks::MarkdownBlocks,
    model_maker::ModelMaker,
    model_options::ModelOptions,
    owner_grouping::OwnerGrouping,
    palette::{AppTheme, RGBA},
    pipeline_stage::PipelineStage,
    pr_action::{Merge, PRAction},
    pr_commits::PRForCommit,
    pr_detail::AgentPrompt,
    pr_link::PRLinkParser,
    live_sync::SyncPolicy,
    pr_risk::RiskTier,
    review_inline::ReviewInline,
    review_post::ReviewComposer,
    risk::RiskFile,
    run_ledger::RunLedger,
    activity_feed,
    run_preview::RunPreview,
    run_tally::RunTally,
    run_trend::RunTrend,
    session_analysis::{IntentEvidence, SessionLinker},
    shift_log::{NextJobs, ShiftLog},
    skill_packs::SkillPack,
    syntax_highlighter::{SyntaxHighlighter, SyntaxToken},
    tasks::Column,
    views_list::{Item as ViewItem, Sort, ViewsList},
    work_board::{WorkAttention, WorkBoard, WorkScope},
    working_changes::PatchBuilder,
};
use serde::Serialize;
use serde_json::{json, Value};

use crate::app::{App, State};

type A<'a> = tauri::State<'a, Arc<App>>;
type R<T> = Result<T, String>;

fn tiers(s: &State) -> HashMap<i64, RiskTier> {
    s.r.pr_risks.iter().map(|(n, r)| (*n, r.tier)).collect()
}

/// Serialises each value of an enum with what the UI calls it.
fn titled<T: Serialize + Copy>(all: impl IntoIterator<Item = T>, title: impl Fn(T) -> Value) -> Vec<Value> {
    all.into_iter()
        .map(|v| {
            let mut out = title(v);
            out["id"] = json!(v);
            out
        })
        .collect()
}

/// A palette colour as CSS writes it.
fn css_colour(c: RGBA) -> String {
    if c.alpha >= 1.0 {
        return c.css();
    }
    format!("rgb({} {} {} / {})", c.hex >> 16 & 0xFF, c.hex >> 8 & 0xFF, c.hex & 0xFF, c.alpha)
}

/// The palettes as CSS variables, one block per theme. `src/theme/palettes.css` is this text; a test keeps it so.
pub fn themes_css() -> String {
    let mut out = String::from("/* Generated from the Rust palettes. Change those, then run: UPDATE_THEMES=1 cargo test -p forkhand themes */\n");
    // Any element can carry a theme (the swatches in Settings do). The standard one also covers a page that has none yet, so it
    // comes first, where another theme's rule overrides it.
    let others = AppTheme::ALL.into_iter().filter(|t| *t != AppTheme::STANDARD);
    for theme in std::iter::once(AppTheme::STANDARD).chain(others) {
        let name = theme.raw_value();
        let standard = if theme == AppTheme::STANDARD { ":root, " } else { "" };
        let scheme = if theme.is_dark() { "dark" } else { "light" };
        out.push_str(&format!("{standard}[data-theme=\"{name}\"] {{\n  color-scheme: {scheme};\n"));
        let palette = serde_json::to_value(theme.palette()).unwrap_or_default();
        let Value::Object(fields) = palette else { continue };
        for (field, value) in fields {
            let variable = kebab(&field);
            match serde_json::from_value::<RGBA>(value.clone()) {
                Ok(colour) => out.push_str(&format!("  --{variable}: {};\n", css_colour(colour))),
                Err(_) => {
                    let lanes: Vec<RGBA> = serde_json::from_value(value).unwrap_or_default();
                    for (i, colour) in lanes.iter().enumerate() {
                        out.push_str(&format!("  --lane-{i}: {};\n", css_colour(*colour)));
                    }
                    out.push_str(&format!("  --lane-count: {};\n", lanes.len()));
                }
            }
        }
        out.push_str("}\n");
    }
    out
}

fn kebab(name: &str) -> String {
    name.chars().fold(String::new(), |mut out, c| {
        if c.is_ascii_uppercase() || c == '_' {
            out.push('-');
        }
        if c != '_' {
            out.push(c.to_ascii_lowercase());
        }
        out
    })
}

fn themes() -> Vec<Value> {
    AppTheme::ALL.iter().map(|t| json!({ "id": t, "title": t.title(), "dark": t.is_dark() })).collect()
}

/// Everything fixed: names, titles and lists the window would otherwise have to copy.
pub fn catalog_value() -> Value {
    let job = |k: JobKind| {
        json!({
            "title": k.title(), "summary": k.summary(), "icon": k.icon(), "scope": k.scope(),
            "writes": k.writes(), "output": k.output(), "isPr": k.is_pr(), "listed": JobKind::listed().contains(&k),
        })
    };
    json!({
        "jobKinds": titled(JobKind::ALL, job),
        "builtinJobs": JobKind::ALL.iter().filter_map(|k| JobTemplates::builtin_copy(*k)).collect::<Vec<_>>(),
        "starterJobs": JobTemplates::starters(),
        "inboxKinds": titled(InboxKind::ALL, |k| json!({ "title": k.title(), "isPr": k.is_pull_request() })),
        "columns": titled(Column::ALL, |c| json!({ "title": c.title(), "hint": c.hint() })),
        "stages": titled(PipelineStage::ALL, |p| json!({ "title": p.title(), "waitsFor": p.waits_for() })),
        "triggers": titled(Trigger::ALL, |t| json!({ "title": t.title(), "job": t.job(), "actionTitle": t.action_title() })),
        "standingWork": titled(StandingWork::ALL, |w| json!({ "title": w.title(), "needsEdit": w.needs_edit() })),
        "mergeMethods": titled(Merge::ALL, |m| json!({ "title": m.title() })),
        "resetModes": titled(ResetMode::ALL, |m| json!({ "title": m.title(), "explanation": m.explanation() })),
        "agentSources": titled(Source::ALL, |s| json!({ "title": s.title() })),
        "claudeModels": AgentChoice::CLAUDE_MODELS.iter().map(|(id, name)| json!({ "id": id, "name": name })).collect::<Vec<_>>(),
        "openCodeFallback": AgentChoice::OPEN_CODE_FALLBACK,
        "openCodeOrigin": AgentChoice::OPEN_CODE_ORIGIN,
        "permissionSuggestions": SUGGESTIONS.iter().map(|(label, rule)| json!([label, rule])).collect::<Vec<_>>(),
        "chatSuggestions": { "pr": ChatPrompts::PR_SUGGESTIONS, "result": ChatPrompts::RESULT_SUGGESTIONS },
        "goalPresets": GoalPresets::ALL,
        "skillPacks": [SkillPack::MARKETING],
        "harnesses": Harness::KNOWN,
        "factory": {
            "dir": FactoryConfig::DIR,
            "files": FactoryConfig::FILES,
            "starters": FactoryConfig::FILES.iter().map(|f| (f.to_string(), FactoryConfig::starter(f))).collect::<BTreeMap<_, _>>(),
            "builtinGates": FactoryConfig::builtin_gates(),
        },
        "boardStarter": forkhand_core::board_mirror::BoardConfig::STARTER,
        "themes": themes(),
        "standardTheme": AppTheme::STANDARD,
    })
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RenderLine {
    #[serde(flatten)]
    line: DiffLine,
    /// Character ranges that changed within the line. Offsets count Unicode scalars, as `Array.from(line)` does.
    changed: Vec<std::ops::Range<usize>>,
    tokens: Vec<SyntaxToken>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RenderHunk {
    header: String,
    context: String,
    lines: Vec<RenderLine>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RenderedDiff {
    hunks: Vec<RenderHunk>,
    changed_keys: Vec<forkhand_core::working_changes::LineKey>,
}

pub fn render_diff(file: &FileDiff) -> RenderedDiff {
    let language = SyntaxHighlighter::language(&file.path);
    let hunks = file
        .hunks()
        .into_iter()
        .map(|h| {
            let changed = IntralineDiff::annotate(&h.lines);
            let lines = h
                .lines
                .into_iter()
                .zip(changed)
                .map(|(line, changed)| {
                    let tokens = SyntaxHighlighter::tokenize(&line.text, language);
                    RenderLine { line, changed, tokens }
                })
                .collect();
            RenderHunk { header: h.header, context: h.context, lines }
        })
        .collect();
    RenderedDiff { hunks, changed_keys: PatchBuilder::changed_keys(file) }
}

#[tauri::command]
pub async fn catalog() -> R<Value> {
    Ok(catalog_value())
}

#[tauri::command]
pub async fn diff_render(file: FileDiff) -> R<RenderedDiff> {
    Ok(render_diff(&file))
}

#[tauri::command]
pub async fn parse_patch(patch: String) -> R<Vec<FileDiff>> {
    Ok(DiffParser::parse(&patch))
}

#[tauri::command]
pub async fn markdown_parse(text: String) -> R<Value> {
    Ok(json!(MarkdownBlocks::parse(&text)))
}

#[tauri::command]
pub async fn highlight(path: String, lines: Vec<String>) -> R<Vec<Vec<SyntaxToken>>> {
    let language = SyntaxHighlighter::language(&path);
    Ok(lines.iter().map(|l| SyntaxHighlighter::tokenize(l, language)).collect())
}

#[tauri::command]
pub async fn readable_text(text: String) -> R<String> {
    Ok(JobStream::readable(&text))
}

#[tauri::command]
pub async fn plain_text(html: String, limit: usize) -> R<String> {
    Ok(ChatPrompts::plain_text(&html, limit))
}

#[tauri::command]
pub async fn avatar_candidates(name: String, email: Option<String>, gravatar: bool, pixels: u32) -> R<Vec<String>> {
    Ok(AvatarSource::candidates(&name, email.as_deref(), gravatar, pixels))
}

#[tauri::command]
pub async fn parse_pr_link(text: String) -> R<Value> {
    Ok(json!(PRLinkParser::parse(&text)))
}

#[tauri::command]
pub async fn parse_reviewers(text: String) -> R<Vec<String>> {
    Ok(PRAction::reviewers(&text))
}

#[tauri::command]
pub async fn model_maker(models: Vec<String>) -> R<Vec<Option<ModelMaker>>> {
    Ok(models.iter().map(|m| ModelMaker::of(m)).collect())
}

#[tauri::command]
pub async fn permission_rules(text: String) -> R<Value> {
    let rules: Vec<Value> =
        AgentPermissions::rules(&text).into_iter().map(|r| json!({ "rule": r, "caution": AgentPermissions::caution(&r) })).collect();
    Ok(json!({ "rules": rules, "path": AgentPermissions::clean_path(&text) }))
}

#[tauri::command]
pub async fn permission_cautions(rules: Vec<String>) -> R<Vec<Option<&'static str>>> {
    Ok(rules.iter().map(|r| AgentPermissions::caution(r)).collect())
}

#[tauri::command]
pub async fn factory_validate(path: String, text: String) -> R<Vec<String>> {
    Ok(match path.as_str() {
        "budgets.yml" => FactoryConfig::parse_budgets(&text).1,
        "gates.yml" => FactoryConfig::parse_gates(&text).1,
        "board.yml" => forkhand_core::board_mirror::BoardConfig::parse(&text).1,
        p if p.starts_with("tasks/") => FactoryConfig::validate_task(&text),
        _ => Vec::new(),
    })
}

#[tauri::command]
pub async fn board_parse(text: String) -> R<Value> {
    let (config, problems) = forkhand_core::board_mirror::BoardConfig::parse(&text);
    Ok(json!({ "config": config, "problems": problems }))
}

#[tauri::command]
pub async fn job_problems(template: forkhand_core::job_templates::JobTemplate) -> R<Value> {
    Ok(json!({ "problems": template.problems(), "slug": JobTemplates::slug(&template.name), "yaml": JobTemplates::serialize(&template) }))
}

#[tauri::command]
pub async fn file_tree(files: Vec<RiskFile>, collapsed: HashSet<String>) -> R<Value> {
    Ok(json!({ "rows": FileTree::rows(&files, &collapsed), "folders": FileTree::folder_paths(&files) }))
}

#[tauri::command]
pub async fn conflict_layout(nodes: Vec<i64>, edges: Vec<GraphEdge>) -> R<Value> {
    Ok(json!(ConflictLayout::layout(&nodes, &edges, 300)))
}

#[tauri::command]
pub async fn model_options(app: A<'_>, text_only: bool, liquid_fallback: Option<String>) -> R<Value> {
    let (mut liquid, zen, model) = app.read(|s| (s.models.clone(), s.open_code_models.clone(), s.scan_model()));
    if text_only {
        liquid.retain(|m| m.is_text());
    }
    let options = ModelOptions::make(&liquid, &liquid_fallback.unwrap_or(model), &zen, &AgentChoice::OPEN_CODE_FALLBACK);
    Ok(json!({
        "all": ModelOptions::advised_first(&options),
        "suggested": ModelOptions::suggested(&options),
    }))
}

#[tauri::command]
pub async fn model_search(app: A<'_>, query: String, text_only: bool) -> R<Value> {
    let (mut liquid, zen, model) = app.read(|s| (s.models.clone(), s.open_code_models.clone(), s.scan_model()));
    if text_only {
        liquid.retain(|m| m.is_text());
    }
    let options = ModelOptions::make(&liquid, &model, &zen, &AgentChoice::OPEN_CODE_FALLBACK);
    Ok(json!(ModelOptions::search(&options, &query)))
}

#[tauri::command]
pub async fn insights(app: A<'_>, days: u32) -> R<Value> {
    Ok(json!(app.read(|s| Insights::summarize(&s.r.job_runs, days, Utc::now(), &Local, Weekday::Sun))))
}

/// Runs per day, split by who did them (`by` = "agent") or by job.
#[tauri::command]
pub async fn run_tally(app: A<'_>, days: usize, by: String) -> R<Value> {
    Ok(json!(app.read(|s| {
        RunTally::by_day(&s.r.job_runs, days, Utc::now(), &Local, 6, |r| {
            if by == "agent" {
                s.owner_of(r).map(|a| a.name).unwrap_or_else(|| "Direct".into())
            } else {
                r.custom.as_ref().map(|c| c.name.clone()).unwrap_or_else(|| r.kind.title().to_string())
            }
        })
    })))
}

#[tauri::command]
pub async fn run_trends(app: A<'_>) -> R<Value> {
    Ok(app.read(|s| {
        let runs = &s.r.job_runs;
        let now = Utc::now();
        let start = RunLedger::start_of_day(now, &Local);
        let change = RunTrend::change(runs, 30, now);
        let cleared = |kind| {
            let w = RunTrend::cleared(runs, kind, now);
            json!({ "week": w, "total": w.total(), "change": w.change(), "percent": w.change().percent(), "cumulative": w.cumulative() })
        };
        json!({
            "change": change,
            "percent": change.percent(),
            "weekly": RunTrend::weekly(runs, 13, now),
            "cleared": JobKind::ALL.iter().map(|&k| (k.raw_value().to_string(), cleared(k))).collect::<BTreeMap<_, _>>(),
            "today": RunLedger::totals(runs, start),
            "spendByKind": RunLedger::spend_by_kind(runs, start),
        })
    }))
}

/// The Overview's "Recent actions": what agents did lately, and what you decided.
#[tauri::command]
pub async fn recent_activity(app: A<'_>, limit: usize) -> R<Vec<activity_feed::Event>> {
    Ok(app.read(|s| activity_feed::build(&s.r.job_runs, &s.r.tasks, Utc::now(), 7, limit)))
}

/// The shift timeline: which run was on which slot, as fractions of the window.
#[tauri::command]
pub async fn shift_log(app: A<'_>, hours: u64) -> R<Value> {
    Ok(app.read(|s| {
        let now = Utc::now();
        let window = chrono::Duration::hours(hours as i64);
        let spans = ShiftLog::spans(&s.r.job_runs, now, window);
        let lanes: Vec<Vec<Value>> = ShiftLog::lanes(&spans, s.r.factory.slots.max(1) as usize)
            .iter()
            .map(|lane| {
                lane.iter()
                    .map(|span| {
                        let (x, width) = ShiftLog::place(span, now, window);
                        json!({ "span": span, "x": x, "width": width })
                    })
                    .collect()
            })
            .collect();
        json!(lanes)
    }))
}

#[tauri::command]
pub async fn next_jobs(app: A<'_>, limit: usize, recent_hours: i64) -> R<Value> {
    Ok(app.read(|s| {
        let cutoff = Utc::now() - chrono::Duration::hours(recent_hours);
        let skip: HashSet<String> = s
            .r
            .job_runs
            .iter()
            .filter(|r| r.started_at >= cutoff || matches!(r.status, JobStatus::Running | JobStatus::Queued))
            .filter_map(|r| r.pr_number.map(|n| NextJobs::key(r.kind, n)))
            .collect();
        let unresolved = s.r.feedback_summaries.iter().map(|(n, f)| (*n, f.unresolved as i64)).collect();
        json!(NextJobs::suggest(&s.r.pull_requests, &unresolved, s.r.github_user.as_deref(), &skip, limit))
    }))
}

#[tauri::command]
pub async fn work_board(app: A<'_>, scope: WorkScope, goal: Option<String>) -> R<Value> {
    Ok(app.read(|s| board_value(s, scope, goal.as_deref())))
}

/// The board, or the board as one goal sees it, with what each card says about why it waits.
pub fn board_value(s: &State, scope: WorkScope, goal: Option<&str>) -> Value {
    let mut model = WorkBoard::build(&s.r.pull_requests, &s.r.tasks, s.r.github_user.as_deref(), scope, &tiers(s), Utc::now());
    if let Some(goal) = goal.and_then(|id| s.r.goals.iter().find(|g| g.id == id)) {
        model = model.only(&goal.tasks.values().cloned().collect());
    }
    let mut value = json!(model);
    label_attention(&mut value);
    value
}

fn label_attention(value: &mut Value) {
    match value {
        Value::Object(map) => {
            if let Some(a) = map.get_mut("attention") {
                if let Ok(why) = serde_json::from_value::<WorkAttention>(a.clone()) {
                    a["label"] = json!(why.label());
                    a["detail"] = json!(why.detail());
                }
            }
            map.values_mut().for_each(label_attention);
        }
        Value::Array(items) => items.iter_mut().for_each(label_attention),
        _ => {}
    }
}

#[tauri::command]
pub async fn pipeline_board(app: A<'_>) -> R<Value> {
    Ok(app.read(|s| json!(PipelineStage::board(&s.r.pull_requests, &tiers(s)))))
}

#[tauri::command]
pub async fn owner_groups(app: A<'_>, by: String) -> R<Value> {
    Ok(app.read(|s| {
        if by == "reviewer" {
            json!(OwnerGrouping::by_reviewer(&s.r.pull_requests))
        } else {
            json!(OwnerGrouping::by_author(&s.r.pull_requests))
        }
    }))
}

/// The inbox kinds' members, and why each pull request cannot merge yet.
#[tauri::command]
pub async fn inbox_groups(app: A<'_>) -> R<Value> {
    Ok(app.read(|s| {
        let items = s.inbox_items();
        let me = s.r.github_user.as_deref();
        let members: Vec<Value> = InboxKind::ALL
            .iter()
            .map(|&k| json!({ "kind": k, "items": InboxBuilder::members(k, &items, me) }))
            .collect();
        let blockers: BTreeMap<i64, String> =
            s.r.pull_requests.iter().filter_map(|p| InboxBuilder::blocker(p).map(|b| (p.number, b))).collect();
        json!({ "members": members, "blockers": blockers })
    }))
}

#[tauri::command]
pub async fn views_sections(app: A<'_>, items: Vec<ViewItem>, query: String, sort: Sort) -> R<Value> {
    Ok(app.read(|s| json!(ViewsList::sections(&items, &s.r.pull_requests, &query, sort))))
}

#[tauri::command]
pub async fn fleet_overlaps(app: A<'_>) -> R<Value> {
    Ok(app.read(|s| {
        let overlaps = FleetOverlap::find(&s.r.fleet, |e| s.fleet_status(e));
        let removable: Vec<&str> =
            s.r.fleet.iter().filter(|e: &&FleetEntry| Fleet::is_removable(e, s.fleet_status(e))).map(|e| e.path.as_str()).collect();
        json!({ "overlaps": overlaps, "removable": removable })
    }))
}

/// What starting this job on these pull requests would cost, and whether today's budget covers it.
#[tauri::command]
pub async fn start_preview(app: A<'_>, kind: JobKind, count: usize) -> R<Value> {
    // Reads the key if the provider needs one, off the lock.
    let ready = app.scan_provider().ready();
    Ok(app.read(|s| {
        let each = RunPreview::estimate(kind, &s.r.job_runs, s.r.factory.per_run_usd);
        let spent = s.spent_today();
        let cap = s.r.factory.daily_usd;
        json!({
            "each": each,
            "total": each * count as f64,
            "spent": spent,
            "cap": cap,
            "overBudget": RunPreview::over_budget(spent, each, count, cap),
            "slots": s.r.factory.slots,
            "running": s.running_count(),
            "grants": s.effective_grants(&Default::default(), None),
            "providerReady": ready,
        })
    }))
}

/// The sessions on this computer behind a pull request, and what they show about it.
#[tauri::command]
pub async fn pr_sessions(app: A<'_>, number: i64) -> R<Value> {
    Ok(app.read(|s| {
        let branch = s.r.pull_request(number).map(|p| p.head.as_str());
        let linked = SessionLinker::sessions_for_pr(&s.r.sessions, number, branch);
        let evidence = s.r.pr_details.get(&number).map(|d| {
            let files: Vec<String> = d.files.iter().map(|f| f.path.clone()).collect();
            IntentEvidence::build(&linked, &files, Utc::now())
        });
        json!({ "sessions": linked, "evidence": evidence })
    }))
}

#[tauri::command]
pub async fn commit_sessions(app: A<'_>, date: DateTime<Utc>, branches: Vec<String>) -> R<Value> {
    let slack = chrono::Duration::minutes(30);
    Ok(app.read(|s| json!(SessionLinker::sessions_for_commit(&s.r.sessions, date, &branches, slack))))
}

#[tauri::command]
pub async fn worktree_sessions(app: A<'_>, path: String, branch: Option<String>) -> R<Value> {
    Ok(app.read(|s| json!(SessionLinker::sessions_for_worktree(&s.r.sessions, &path, branch.as_deref()))))
}

/// The pull request a commit in the history belongs to.
#[tauri::command]
pub async fn pr_for_commit(app: A<'_>, hash: String) -> R<Option<i64>> {
    Ok(app.read(|s| {
        let commit = &s.r.rows.iter().find(|r| r.commit.hash == hash)?.commit;
        let refs: Vec<&str> = commit
            .refs
            .iter()
            .filter(|r| r.kind != forkhand_core::models::RefKind::Tag)
            .map(|r| r.name.as_str())
            .collect();
        let prs: Vec<(i64, &str)> = s.r.pull_requests.iter().map(|p| (p.number, p.head.as_str())).collect();
        let commits = s.r.pr_commits.iter().map(|(n, c)| (*n, c.iter().map(|c| c.oid.clone()).collect())).collect();
        PRForCommit::number(&hash, &commit.subject, &refs, &prs, &commits)
    }))
}

/// One prompt with what is wrong and where to start, for pasting into an agent.
#[tauri::command]
pub async fn agent_prompt_pr(app: A<'_>, number: i64, kind: InboxKind) -> R<Option<String>> {
    Ok(app.read(|s| {
        let pr = s.r.pull_request(number)?;
        let comments = s.r.pr_comments.get(&number).map(Vec::as_slice).unwrap_or_default();
        let base = if s.r.fleet_base.is_empty() { "origin/main" } else { &s.r.fleet_base };
        Some(AgentPrompt::for_pull_request(pr, kind, s.r.pr_details.get(&number), comments, base))
    }))
}

#[tauri::command]
pub async fn agent_prompt_worktree(app: A<'_>, path: String) -> R<Option<String>> {
    Ok(app.read(|s| {
        let e = s.r.fleet.iter().find(|e| e.path == path)?;
        let base = if s.r.fleet_base.is_empty() { "origin/main" } else { &s.r.fleet_base };
        Some(AgentPrompt::for_worktree(&e.name, e.branch.as_deref(), e.unpushed.max(0) as usize, &e.dirty_files, base))
    }))
}

/// The body of the review posted from a risk verdict.
#[tauri::command]
pub async fn review_body(app: A<'_>, number: i64, floors: bool) -> R<Option<String>> {
    Ok(app.read(|s| {
        let risk = s.r.pr_risks.get(&number)?;
        let verdict = risk.agent.as_ref().or_else(|| s.r.agent_verdicts.get(&number))?;
        Some(ReviewComposer::body(risk, verdict, floors))
    }))
}

/// A review run's findings split into comments on lines of the diff and the rest.
#[tauri::command]
pub async fn review_plan(app: A<'_>, run_id: String) -> R<Value> {
    Ok(app.read(|s| {
        let Some(run) = s.r.job_run(&run_id) else { return Value::Null };
        let (Some(record), Some(number)) = (run.review.as_ref(), run.pr_number) else { return Value::Null };
        let diffs = s.r.pr_patches.get(&number).map(Vec::as_slice).unwrap_or_default();
        let plan = ReviewInline::plan(&record.findings, diffs);
        let included = plan.inline.iter().filter(|d| d.include).count();
        json!({ "plan": plan, "body": ReviewInline::body(record, included, &plan.general) })
    }))
}

/// The review's summary when `included` of its findings are posted on their lines.
#[tauri::command]
pub async fn review_summary(app: A<'_>, run_id: String, included: usize) -> R<Option<String>> {
    Ok(app.read(|s| {
        let run = s.r.job_run(&run_id)?;
        let (record, number) = (run.review.as_ref()?, run.pr_number?);
        let diffs = s.r.pr_patches.get(&number).map(Vec::as_slice).unwrap_or_default();
        Some(ReviewInline::body(record, included, &ReviewInline::plan(&record.findings, diffs).general))
    }))
}

/// How live updates are doing, for the badge on a pull request.
#[tauri::command]
pub async fn live_note(app: A<'_>) -> R<String> {
    Ok(app.read(|s| SyncPolicy::note(s.live_remaining, s.live_reset, Utc::now())))
}

/// The wiki as one page of HTML, in the app's own theme. Drawn in a sandboxed frame.
#[tauri::command]
pub async fn wiki_html(app: A<'_>, theme: Option<AppTheme>) -> R<String> {
    Ok(app.read(|s| s.wiki_site(theme)))
}
