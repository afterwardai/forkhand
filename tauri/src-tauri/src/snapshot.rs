//! What the window is sent. Each slice is the part of the state one area of the UI draws, with the derived values Swift computed
//! in its views' extensions, so the same rule is not written twice. Keys are camelCase; values from the core keep the shape of
//! their saved JSON.

use std::collections::{BTreeMap, HashMap};

use forkhand_core::{
    decisions::{Decision, DecisionQueue},
    goals::FactoryAgent,
    jobs::{JobEvent, JobRun, PermissionDenial},
    jobs_write::Info,
    live_sync::SyncPolicy,
    readiness::ReadinessReport,
    run_ledger::NeedsYou,
    tasks::TaskBoard,
};
use serde_json::{json, Map, Value};

use crate::app::{Slice, State};

pub fn slice(s: &State, which: Slice) -> Value {
    match which {
        Slice::Settings => settings(s),
        Slice::Repo => repo(s),
        Slice::History => history(s),
        Slice::Prs => prs(s),
        Slice::Runs => runs(s),
        Slice::Factory => factory(s),
        Slice::Board => json!(s.r.board.view()),
        Slice::Team => team(s),
        Slice::Inbox => inbox(s),
        Slice::Fleet => fleet(s),
        Slice::Activity => activity(s),
        Slice::Models => models(s),
        Slice::Sessions => json!({ "sessions": s.r.sessions, "loading": s.r.sessions_loading, "loaded": s.r.sessions_loaded }),
        Slice::Wiki => wiki(s),
        Slice::Notes => json!(s.repo_notes()),
    }
}

fn wiki(s: &State) -> Value {
    let pages: Vec<Value> = s
        .wiki_pages()
        .iter()
        .map(|p| {
            let mut v = json!(p);
            v["body"] = json!(p.body());
            v
        })
        .collect();
    json!({
        "pages": pages,
        "vaultDir": s.wiki_vault_dir(),
        "inRepo": s.settings.bool("wikiVaultInRepo", false),
    })
}

fn readiness(report: &ReadinessReport) -> Value {
    let categories: Vec<Value> = report
        .categories
        .iter()
        .map(|c| {
            let mut v = json!(c);
            v["level"] = json!(c.level());
            v["passed"] = json!(c.passed());
            v
        })
        .collect();
    let steps: Vec<Value> =
        report.next_steps(4).into_iter().map(|(category, check)| json!({ "category": category, "check": check })).collect();
    json!({ "categories": categories, "level": report.level(), "progress": report.progress(), "nextSteps": steps })
}

/// The permission rule that would let each refused call through.
pub fn denial_rules(run: &JobRun) -> Vec<String> {
    run.denials.iter().map(PermissionDenial::rule).collect()
}

pub fn worktree(info: &Info) -> Value {
    let mut v = json!(info);
    v["pushed"] = json!(info.pushed());
    v
}

fn settings(s: &State) -> Value {
    json!({
        // Only what has been set; the window applies the defaults.
        "values": s.settings.map.iter().filter(|(k, _)| !k.ends_with("Cache") && k.as_str() != "lineNotes.v1").collect::<BTreeMap<_, _>>(),
        "recents": s.recents(),
        // Null until a key has been read: reading the keyring can raise a password prompt, so a snapshot never does it.
        "hasScanKey": s.scan_key.as_ref().map(|k| !k.is_empty()),
        "hasOpenCodeKey": s.open_code_key.as_ref().map(|k| !k.is_empty()),
        "platform": std::env::consts::OS,
        "sandbox": s.paths.sandbox,
        "harnesses": s.harnesses,
        "harnessesChecked": s.harnesses_checked,
        "defaultAgent": s.default_agent(),
        "scanKind": s.scan_kind(),
        "scanModel": s.scan_model(),
        "globalPermissions": s.global_permissions(),
    })
}

fn repo(s: &State) -> Value {
    let r = &s.r;
    json!({
        "repo": r.repo.as_ref().map(|repo| json!({
            "path": repo.url,
            "name": r.name(),
            "displayName": r.display_name(),
            "root": r.root(),
        })),
        "currentBranch": r.current_branch(),
        "headSha": r.head_sha,
        "branches": r.branches,
        "changes": r.changes,
        "ahead": r.ahead,
        "behind": r.behind,
        "worktrees": r.worktrees,
        "lastFetch": r.last_fetch,
        "fetching": r.fetching,
        "pulling": r.pulling,
        "pushing": r.pushing,
        "loading": r.loading,
        "dataVersion": r.data_version,
        "pullPreview": r.pull_preview,
        "pullPreviewChecking": r.pull_preview_checking,
        "pullPreviewLoaded": r.pull_preview_loaded,
        "pullPreviewError": r.pull_preview_error,
        "pushPreview": r.push_preview,
        "pushPreviewChecking": r.push_preview_checking,
        "pushPreviewLoaded": r.push_preview_loaded,
        "stashes": r.stashes,
        "branchRules": r.branch_rules,
        "authorName": r.author_name,
        "authorEmail": r.author_email,
        "githubSlug": r.github_slug,
        "localWork": r.local_work,
    })
}

fn history(s: &State) -> Value {
    json!({
        "rows": s.r.rows,
        "headSha": s.r.head_sha,
        "headAncestors": s.r.head_ancestors,
        "scope": s.settings.string("historyScope", ""),
    })
}

fn prs(s: &State) -> Value {
    let r = &s.r;
    let all = || r.pull_requests.iter().chain(r.linked_prs.values());
    let health: BTreeMap<i64, Value> = all().map(|p| (p.number, json!(p.health()))).collect();
    let agents: BTreeMap<i64, Value> = all().filter_map(|p| p.agent().map(|a| (p.number, json!(a)))).collect();
    let gates: BTreeMap<i64, Value> =
        all().map(|p| (p.number, s.gate_hits(p.number))).filter(|(_, g)| !g.is_empty()).map(|(n, g)| (n, json!(g))).collect();
    let posted: BTreeMap<i64, Value> =
        all().map(|p| (p.number, s.posted(p.number))).filter(|(_, p)| !p.is_empty()).map(|(n, p)| (n, json!(p))).collect();
    let conflicts: Vec<Value> = r
        .conflicts
        .iter()
        .map(|c| {
            let mut v = json!(c);
            v["verifiedClean"] = json!(s.is_verified_clean(c));
            v
        })
        .collect();
    json!({
        "pullRequests": r.pull_requests,
        "linked": r.linked_prs,
        "closed": r.closed_prs,
        "stacks": r.stacks,
        "currentPr": r.current_pr().map(|p| p.number),
        "error": r.pr_error,
        "loading": r.pr_loading,
        "health": health,
        "agents": agents,
        "gates": gates,
        "posted": posted,
        "risks": r.pr_risks,
        "riskScanning": r.risk_scanning,
        "riskDone": r.risk_done,
        "riskTotal": r.risk_total,
        "conflicts": conflicts,
        "conflictChecks": r.conflict_checks,
        "conflictChecking": r.conflict_checking,
        "feedbackSummaries": r.feedback_summaries,
        "reviewPosting": r.review_posting,
        "agentVerdicts": r.agent_verdicts,
        "agentScanning": r.agent_scanning,
        "agentScanError": r.agent_scan_error,
        "agentFailures": r.agent_failures,
        "actionBusy": r.pr_action_busy,
        "liveChecked": r.live_checked,
        "liveRemaining": s.live_remaining,
        "liveReset": s.live_reset,
        "livePaused": s.live_remaining.is_some_and(|r| r < SyncPolicy::RESERVE),
        // Verdicts about the pull request as it is now.
        "freshVerdicts": all()
            .filter(|p| r.agent_verdicts.get(&p.number).is_some_and(|v| v.key == State::scan_key_for(p)))
            .map(|p| p.number)
            .collect::<Vec<_>>(),
    })
}

/// A run without what can be long: its steps, output and text come from `get_run`.
pub fn run_summary(r: &JobRun, live: Option<&JobEvent>) -> Value {
    let light = JobRun {
        events: Vec::new(),
        output: None,
        text: None,
        ..r.clone()
    };
    let mut v = json!(light);
    if let Value::Object(map) = &mut v {
        map.insert("hasOutput".into(), json!(r.output.is_some()));
        map.insert("lastEvent".into(), json!(live.or_else(|| r.events.last())));
        map.insert("eventCount".into(), json!(r.events.len()));
        map.insert("resultLine".into(), json!(crate::task_state::result_line(r)));
        map.insert("denialRules".into(), json!(denial_rules(r)));
    }
    v
}

fn runs(s: &State) -> Value {
    let r = &s.r;
    let all: Vec<Value> = r
        .job_runs
        .iter()
        .map(|run| run_summary(run, s.live.get(&run.id).and_then(|l| l.events.last())))
        .collect();
    let owners: HashMap<&str, String> =
        r.job_runs.iter().filter_map(|run| s.owner_of(run).map(|a| (run.id.as_str(), a.id))).collect();
    json!({
        "runs": all,
        "owners": owners,
        "loaded": r.jobs_loaded,
        "runningCount": s.running_count(),
        "spentToday": s.spent_today(),
        "agentSpend": s.agent_spend,
        "queued": r.queued_jobs.keys().collect::<Vec<_>>(),
        "posting": r.job_posting,
        "worktreeInfo": r.worktree_info.iter().map(|(id, info)| (id, worktree(info))).collect::<BTreeMap<_, _>>(),
        "worktreeBusy": r.worktree_busy,
    })
}

fn factory(s: &State) -> Value {
    let r = &s.r;
    let tasks: Vec<Value> = r
        .tasks
        .iter()
        .map(|t| {
            let mut v = json!(t);
            if let Value::Object(map) = &mut v {
                map.insert("column".into(), json!(TaskBoard::column(t, &r.tasks)));
                map.insert("canStart".into(), json!(TaskBoard::can_start(t, &r.tasks)));
                map.insert("stuck".into(), json!(TaskBoard::is_stuck(t, &r.tasks)));
                let waiting: Vec<&str> = TaskBoard::waiting_on(t, &r.tasks).iter().map(|w| w.id.as_str()).collect();
                map.insert("waitingOn".into(), json!(waiting));
                map.insert("agent".into(), json!(s.agent_for(t).map(|a| a.id)));
            }
            v
        })
        .collect();
    let goals: Vec<Value> = r
        .goals
        .iter()
        .map(|g| {
            let mut v = json!(g);
            if let Value::Object(map) = &mut v {
                map.insert("progress".into(), json!(forkhand_core::goals::Goals::progress(g, &r.tasks)));
                map.insert("reviewRun".into(), json!(s.goal_review_run(&g.id)));
            }
            v
        })
        .collect();
    let listeners: Vec<Value> = r
        .listeners
        .iter()
        .map(|l| {
            let mut v = json!(l);
            v["spent"] = json!(s.listener_spent(l));
            v
        })
        .collect();
    json!({
        "config": r.factory,
        "files": r.factory_files,
        "hasBudgets": r.factory_has_budgets,
        "customJobs": r.custom_jobs,
        "history": r.factory_history,
        "readiness": r.readiness.as_ref().map(readiness),
        "readinessScanning": r.readiness_scanning,
        "readinessHistory": s.readiness_history(),
        "goals": goals,
        "tasks": tasks,
        "heldAtLaunch": s.launch_held().iter().map(|t| t.id.as_str()).collect::<Vec<_>>(),
        "launchBannerDismissed": r.launch_banner_dismissed,
        "listeners": listeners,
    })
}

fn team(s: &State) -> Value {
    let desks: Map<String, Value> = s.team.iter().map(|a| (a.id.clone(), json!(s.desk(&a.id)))).collect();
    let shipped = FactoryAgent::built_in();
    json!({
        // The app's own agents that were changed, so they can be put back.
        "changedBuiltins": s.team.iter().filter(|a| !a.custom.unwrap_or(false) && !shipped.contains(a)).map(|a| &a.id).collect::<Vec<_>>(),
        "agents": s.team,
        "desks": desks,
        "templates": forkhand_core::agent_templates::AgentTemplate::all(&s.templates),
        "skills": s.r.agent_skills,
        "skillPackBusy": s.skill_pack_busy,
    })
}

pub fn decisions(s: &State) -> Vec<Decision> {
    DecisionQueue::build(&s.r.tasks, &s.r.goals, &s.r.job_runs, |t| s.agent_for(t).map(|a| a.name))
}

fn inbox(s: &State) -> Value {
    let items = s.inbox_items();
    let risk = s.r.pr_risks.iter().map(|(n, r)| (*n, r.tier)).collect();
    json!({
        "githubUser": s.r.github_user,
        "items": items,
        "needsYou": NeedsYou::rank(&items, &risk),
        "decisions": decisions(s),
        "dismissed": s.inbox_dismissed().len(),
        "loading": s.r.inbox_loading,
        "mergedHeads": s.r.inbox_merged_heads,
    })
}

fn fleet(s: &State) -> Value {
    let r = &s.r;
    let entries: Vec<Value> = r
        .fleet
        .iter()
        .map(|e| {
            let mut v = json!(e);
            v["status"] = json!(s.fleet_status(e));
            v
        })
        .collect();
    let merged: BTreeMap<&str, i64> = r.fleet_merged_prs.iter().map(|(branch, p)| (branch.as_str(), p.number)).collect();
    json!({
        "entries": entries,
        "running": r.fleet_running,
        "mergedPrs": merged,
        "prDataOk": r.fleet_pr_data_ok,
        "base": r.fleet_base,
        "loading": r.fleet_loading,
        "done": r.fleet_done,
        "total": r.fleet_total,
        "scannedAt": r.fleet_scanned_at,
    })
}

fn activity(s: &State) -> Value {
    let r = &s.r;
    json!({
        "days": r.activity_days,
        "allBranches": r.activity_all_branches,
        "ignoreGenerated": r.activity_ignore_generated,
        "filter": r.activity_filter,
        "loading": r.activity_loading,
        "error": r.activity_error,
        "summary": r.activity_summary,
        "commits": r.activity_commits,
    })
}

fn models(s: &State) -> Value {
    json!({
        "models": s.models,
        "loading": s.models_loading,
        "error": s.models_error,
        "fetchedAt": s.models_fetched_at,
        "openCodeModels": s.open_code_models,
    })
}
