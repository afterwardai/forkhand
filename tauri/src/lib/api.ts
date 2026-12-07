// One typed function per Rust command. Views call these and nothing else: no `invoke` outside this file.
// A command that can fail rejects with `Failure`; `run()` in `ui.ts` shows it.

import { invoke } from "@tauri-apps/api/core";
import type * as T from "./types";

const call = <R = void>(command: string, args?: Record<string, unknown>) => invoke<R>(command, args);

// ---- window and system
export const snapshot = () => call<{ rev: number; slices: T.Slices }>("snapshot");
export const uiContext = (ui: { watchedPr: number | null; section: string; active: boolean }) => call("ui_context", { ui });
export const setSetting = (key: string, value: unknown) => call("set_setting", { key, value });
export const getKey = (account: "liquid" | "openCode") => call<string>("get_key", { account });
export const setKey = (account: "liquid" | "openCode", value: string) => call("set_key", { account, value });
export const copyText = (text: string) => call("copy_text", { text });
/** Web, mail and Obsidian links only. */
export const openUrl = (url: string) => call("open_url", { url });
export const openPath = (path: string) => call("open_path", { path });
export const revealPath = (path: string) => call("reveal_path", { path });
export const pickFolder = () => call<string | null>("pick_folder");
export const copyDiagnostics = () => call("copy_diagnostics");
export const showCrashReports = () => call("show_crash_reports");
export const updatesConfigured = () => call<boolean>("updates_configured");
export const checkForUpdate = () => call<{ version: string; notes: string } | null>("check_for_update");
export const installUpdate = () => call("install_update");
export const catalog = () => call<T.Catalog>("catalog");
export const putReport = (html: string) => call<string>("put_report", { html });

// ---- repository, history, changes
export const openRepository = (path: string) => call("open_repository", { path });
export const forgetRepository = (path: string) => call("forget_repository", { path });
export const reload = () => call("reload");
export const git = (action: T.GitAction) => call("git", { action });
export const fileDiff = (path: string, staged: boolean | null, untracked: boolean) =>
  call<T.FileDiff>("file_diff", { path, staged, untracked });
export const selectCommit = (hash: string) => call<T.FileDiff[]>("select_commit", { hash });
export const setHistoryScope = (scope: string) => call("set_history_scope", { scope });
export const commitFacts = (sha: string) => call<T.CommitFacts>("commit_facts", { sha });
export const isValidRefName = (name: string, tag: boolean) => call<boolean>("is_valid_ref_name", { name, tag });
export const loadPullPreview = () => call("load_pull_preview");
export const loadPushPreview = () => call("load_push_preview");
export const pushPreviewed = () => call("push_previewed");
export const commit = (request: T.CommitRequest) => call("commit", { request });
export const discard = (paths: string[]) => call("discard", { paths });
export const ignore = (pattern: string) => call("ignore", { pattern });
export const stashAll = () => call("stash_all");
export const loadStashes = () => call("load_stashes");
export const stashFiles = (reference: string) => call<string[]>("stash_files", { reference });
export const restoreStash = (reference: string) => call("restore_stash", { reference });
export const dropStash = (reference: string) => call("drop_stash", { reference });
export const loadAuthor = () => call("load_author");
export const loadBranchRules = () => call("load_branch_rules");
export const addNote = (path: string, side: "R" | "L", line: number, text: string) => call("add_note", { path, side, line, text });
export const deleteNote = (id: string) => call("delete_note", { id });
export const prForCommit = (hash: string) => call<number | null>("pr_for_commit", { hash });
export const commitSessions = (date: T.Iso, branches: string[]) => call<T.AgentSession[]>("commit_sessions", { date, branches });

export const headLog = () => call<T.Commit[]>("head_log");
/** A changed file with whatever program opens it, by its path in the repository. */
export const openFile = (path: string) => call("open_file", { path });

// ---- pull requests
export const getPr = (number: number) => call<T.PrPage>("get_pr", { number });
export const loadPullRequests = () => call("load_pull_requests");
export const refreshPullRequestsQuietly = () => call("refresh_pull_requests_quietly");
export const refreshPr = (number: number) => call("refresh_pr", { number });
export const openPrLink = (number: number, slug: string | null) => call<number | null>("open_pr_link", { number, slug });
export const loadPrDetail = (number: number) => call("load_pr_detail", { number });
export const loadFeedback = (number: number, force: boolean) => call("load_feedback", { number, force });
export const refreshFeedbackSummaries = () => call("refresh_feedback_summaries");
export const loadPrCommits = (number: number, force: boolean) => call("load_pr_commits", { number, force });
export const commitDiff = (sha: string) => call<T.FileDiff[]>("commit_diff", { sha });
/** Resolves to what went wrong, or null. */
export const postReview = (number: number, body: string, event: T.ReviewEvent) =>
  call<string | null>("post_review", { number, body, event });
export const performPrAction = (number: number, action: T.PRAction) => call("perform_pr_action", { number, action });
export const actOnThreads = (number: number, actions: T.ThreadAction[]) => call<string | null>("act_on_threads", { number, actions });
export const scanRisk = () => call("scan_risk");
export const scanWithAgents = () => call("scan_with_agents");
export const scanPrs = (numbers: number[]) => call("scan_prs", { numbers });
/** `retry` forgets an earlier failure first. */
export const scanWithAgent = (number: number, retry = false) => call("scan_with_agent", { number, retry });
export const checkConflict = (a: number, b: number) => call("check_conflict", { a, b });
export const loadLocalWork = () => call("load_local_work");
export const commitLocal = (number: number, message: string, push: boolean) => call("commit_local", { number, message, push });
export const pushLocal = (number: number) => call("push_local", { number });
export const reviewBody = (number: number, floors: boolean) => call<string | null>("review_body", { number, floors });
export const liveNote = () => call<string>("live_note");
export const prSessions = (number: number) =>
  call<{ sessions: T.AgentSession[]; evidence: T.EvidenceItem[] | null }>("pr_sessions", { number });
export const agentPromptPr = (number: number, kind: T.InboxKind) => call<string | null>("agent_prompt_pr", { number, kind });

// ---- runs
export const getRun = (id: string) => call<T.RunPage | null>("get_run", { id });
export const runJob = (request: T.RunRequest) => call<string | null>("run_job", { request });
export const runAs = (job: string, pr: number | null, task: string, agentId: string | null) =>
  call<string | null>("run_as", { job, pr, task, agentId });
export const startChat = (message: string, prNumber: number | null, worktree: boolean, agent: T.AgentChoice | null) =>
  call<string | null>("start_chat", { message, prNumber, worktree, agent });
export const startPreview = (kind: T.JobKind, count: number) =>
  call<{
    each: number; total: number; spent: number; cap: number; overBudget: boolean; slots: number; running: number;
    grants: T.JobGrants; providerReady: boolean;
  }>("start_preview", { kind, count });
export const confirmStart = (kind: T.JobKind, prs: number[]) => call<string[]>("confirm_start", { kind, prs });
export const undoStart = (ids: string[]) => call("undo_start", { ids });
export const rerun = (id: string, note: string | null = null, grants: T.JobGrants | null = null, agent: T.AgentChoice | null = null) =>
  call<string | null>("rerun", { id, note, grants, agent });
export const resolveDenials = (id: string, yolo: boolean) => call<string | null>("resolve_denials", { id, yolo });
export const dismissDenials = (id: string) => call("dismiss_denials", { id });
export const alwaysAllow = (id: string, forAgent: boolean) => call<string | null>("always_allow", { id, forAgent });
export const allowRules = (rules: string[], runIds: string[]) => call("allow_rules", { rules, runIds });
export const approvePlan = (id: string, plan: string) => call("approve_plan", { id, plan });
export const rejectPlan = (id: string) => call("reject_plan", { id });
export const stopRun = (id: string) => call("stop_run", { id });
export const cancelQueued = (id: string) => call("cancel_queued", { id });
export const deleteRun = (id: string) => call("delete_run", { id });
export const useAsResult = (id: string, text: string) => call("use_as_result", { id, text });
export const postJobComment = (id: string, body: string) => call<string | null>("post_job_comment", { id, body });
export const applyJobDescription = (id: string, body: string) => call<string | null>("apply_job_description", { id, body });
/** The page drawn as a PNG, base64. */
export const captureHtml = (html: string) => call<string>("capture_html", { html });
export const postPreview = (id: string, png: string, text: string) => call<string | null>("post_preview", { id, png, text });
export const reviewPlan = (runId: string) =>
  call<{ plan: { inline: T.InlineDraft[]; general: T.ReviewFinding[] }; body: string } | null>("review_plan", { runId });
export const postReviewWithComments = (id: string, body: string, event: T.ReviewEvent, comments: T.InlineDraft[]) =>
  call<string | null>("post_review_with_comments", { id, body, event, comments });
/** The review's summary with `included` findings commented on their lines. */
export const reviewSummary = (runId: string, included: number) => call<string | null>("review_summary", { runId, included });
export const openReport = (id: string) => call("open_report", { id });
export const saveReportImage = (id: string) => call("save_report_image", { id });
export const refreshWorktree = (id: string) => call<T.WorktreeInfo>("refresh_worktree", { id });
export const worktreeDiff = (id: string) => call<T.FileDiff[]>("worktree_diff", { id });
export const worktreeCommitDiff = (id: string, sha: string) => call<T.FileDiff[]>("worktree_commit_diff", { id, sha });
export const commitWorktree = (id: string, message: string) => call<string | null>("commit_worktree", { id, message });
export const pushWorktree = (id: string) => call<string | null>("push_worktree", { id });
export const saveJob = (template: T.JobTemplate, wasGlobal: boolean | null) => call("save_job", { template, wasGlobal });
export const deleteJob = (id: string) => call("delete_job", { id });
export const jobProblems = (template: T.JobTemplate) =>
  call<{ problems: string[]; slug: string; yaml: string }>("job_problems", { template });

// ---- run figures
export const runTally = (days: number, by: "agent" | "job") =>
  call<{ buckets: { day: T.Iso; series: string; count: number }[]; series: string[]; total: number; days: T.Iso[] }>("run_tally", { days, by });
export const runTrends = () =>
  call<{
    change: { current: number; previous: number }; percent: number | null; weekly: number[];
    cleared: Partial<Record<T.JobKind, { week: { perDay: number[]; previous: number }; total: number; change: { current: number; previous: number }; percent: number | null; cumulative: number[] }>>;
    today: { runs: number; cost: number; posted: number; failed: number }; spendByKind: [T.JobKind, number][];
  }>("run_trends");
export const recentActivity = (limit: number) => call<T.ActivityEvent[]>("recent_activity", { limit });
export const shiftLog = (hours: number) =>
  call<{ span: { id: string; title: string; kind: T.JobKind; custom: string | null; start: T.Iso; end: T.Iso; live: boolean; failed: boolean; posted: boolean }; x: number; width: number }[][]>("shift_log", { hours });
export const nextJobs = (limit: number, recentHours: number) =>
  call<{ kind: T.JobKind; pr: number; title: string; why: string }[]>("next_jobs", { limit, recentHours });
export const insights = (days: number) =>
  call<{
    days: number; runs: number; failed: number; posted: number; finished: number; cost: number;
    byKind: { kind: T.JobKind; cost: number; runs: number }[]; weeks: { start: T.Iso; runs: number; failed: number; cost: number }[];
    suggestions: { tone: "save" | "fix" | "learn"; title: string; detail: string }[];
  }>("insights", { days });

// ---- chat
export const getChat = (key: string) => call<T.ChatView>("get_chat", { key });
export const sendChat = (key: string, subject: T.ChatSubject, prNumber: number | null, question: string, agent: T.AgentChoice | null) =>
  call("send_chat", { key, subject, prNumber, question, agent });
export const stopChat = (key: string) => call("stop_chat", { key });
export const clearChat = (key: string) => call("clear_chat", { key });
export const setChatAgent = (key: string, agent: T.AgentChoice | null) => call("set_chat_agent", { key, agent });

export const editChat = (key: string, id: string) => call("edit_chat", { key, id });
export const removeChatMessage = (key: string, id: string) => call("remove_chat_message", { key, id });
export const retryChat = (key: string, id: string, subject: T.ChatSubject, prNumber: number | null, question: string, agent: T.AgentChoice | null) =>
  call("retry_chat", { key, id, subject, prNumber, question, agent });
export const noteChat = (key: string, text: string) => call("note_chat", { key, text });

// ---- factory and board
export const loadWork = () => call("load_work");
export const loadFactory = () => call("load_factory");
/** `path` is inside `.factory/`. */
export const saveFactoryFile = (path: string, text: string) => call("save_factory_file", { path, text });
export const createFactoryDefaults = () => call("create_factory_defaults");
export const loadFactoryHistory = () => call("load_factory_history");
export const factoryValidate = (path: string, text: string) => call<string[]>("factory_validate", { path, text });
export const scanReadiness = () => call("scan_readiness");
export const saveBoardConfig = (text: string) => call("save_board_config", { text });
/** With `text`, asks with that unsaved board.yml. */
export const checkBoard = (text: string | null = null) => call("check_board", { text });
export const boardParse = (text: string) => call<{ config: T.BoardConfig; problems: string[] }>("board_parse", { text });

// ---- tasks, goals, team, listeners
export const createTask = (job: string, pr: number | null, brief: T.Brief, needs: string[], title: string | null) =>
  call<string | null>("create_task", { job, pr, brief, needs, title });
export const answerTask = (id: string, text: string) => call("answer_task", { id, text });
export const retryTask = (id: string) => call("retry_task", { id });
export const deleteTask = (id: string) => call("delete_task", { id });
export const suspendTask = (id: string, reason: string) => call("suspend_task", { id, reason });
export const resumeTask = (id: string) => call("resume_task", { id });
export const resumeHeld = () => call("resume_held");
export const dismissLaunchBanner = () => call("dismiss_launch_banner");
export const startGoal = (prompt: string) => call<string | null>("start_goal", { prompt });
export const approveGoal = (id: string) => call("approve_goal", { id });
export const replanGoal = (id: string, note: string) => call("replan_goal", { id, note });
export const cancelGoal = (id: string) => call("cancel_goal", { id });
export const deleteGoal = (id: string) => call("delete_goal", { id });
export const postToTeam = (goalId: string, text: string, to: string) => call("post_to_team", { goalId, text, to });
export const saveAgent = (agent: T.FactoryAgent) => call("save_agent", { agent });
export const addAgent = (draft: T.FactoryAgent) => call<string>("add_agent", { draft });
export const removeAgent = (id: string) => call("remove_agent", { id });
export const setPaused = (id: string, paused: boolean) => call("set_paused", { id, paused });
export const setStanding = (id: string, work: T.StandingWork, on: boolean) => call("set_standing", { id, work, on });
export const giveTask = (text: string, agentId: string) => call<string | null>("give_task", { text, agentId });
export const saveTemplate = (agentId: string) => call("save_template", { agentId });
export const deleteTemplate = (id: string) => call("delete_template", { id });
export const hireTeam = (team: string) => call<number>("hire_team", { team });
export const rescanSkills = () => call("rescan_skills");
export const installSkillPack = (id: string) => call("install_skill_pack", { id });
export const permissionRules = (text: string) =>
  call<{ rules: { rule: string; caution: string | null }[]; path: string | null }>("permission_rules", { text });
export const permissionCautions = (rules: string[]) => call<(string | null)[]>("permission_cautions", { rules });
export const addListener = (trigger: T.Trigger, expiresAt: T.Iso | null, capUsd: number | null, pattern: string | null) =>
  call("add_listener", { trigger, expiresAt, capUsd, pattern });
export const deleteListener = (id: string) => call("delete_listener", { id });
export const setListenerEnabled = (id: string, enabled: boolean) => call("set_listener_enabled", { id, enabled });
export const checkFileListeners = () => call("check_file_listeners");

// ---- inbox, boards, worktrees, activity
export const loadInbox = () => call("load_inbox");
export const dismissInbox = (id: string) => call("dismiss_inbox", { id });
export const restoreDismissed = () => call("restore_dismissed");
export const inboxGroups = () =>
  call<{ members: { kind: T.InboxKind; items: T.InboxItem[] }[]; blockers: Record<number, string> }>("inbox_groups");
export const workBoard = (scope: T.WorkScope, goal: string | null = null) =>
  call<{
    needsYou: WorkItem[]; lanes: Partial<Record<T.WorkLane, { id: string; title: string; items: WorkItem[]; folded: boolean }[]>>;
    mineCount: number; teamCount: number;
  }>("work_board", { scope, goal });
export interface WorkItem {
  id: string; pr: T.PullRequest | null; tasks: T.FactoryTask[]; lane: T.WorkLane; mine: boolean;
  attention:
    | ((
        | { kind: "question"; task: string; text: string } | { kind: "approval"; task: string }
        | { kind: "changesRequested" | "checksFailing" | "conflicts" | "reviewRequested" }
      ) & { label: string; detail: string })
    | null;
}
export const pipelineBoard = () => call<Partial<Record<T.PipelineStage, T.PullRequest[]>>>("pipeline_board");
export const ownerGroups = (by: "author" | "reviewer") =>
  call<{ owner: string; role: "author" | "reviewer"; stacks: T.PRStack[] }[]>("owner_groups", { by });
export const conflictLayout = (nodes: number[], edges: { a: number; b: number; kind: "stack" | "conflict"; strength: number }[]) =>
  call<Record<number, { x: number; y: number }>>("conflict_layout", { nodes, edges });
export const loadFleet = () => call("load_fleet");
export const removeWorktrees = (paths: string[]) => call("remove_worktrees", { paths });
export const pruneWorktrees = () => call("prune_worktrees");
export const fleetOverlaps = () =>
  call<{ overlaps: { file: string; worktrees: string[]; isHot: boolean }[]; removable: string[] }>("fleet_overlaps");
export const worktreeSessions = (path: string, branch: string | null) =>
  call<T.AgentSession[]>("worktree_sessions", { path, branch });
export const agentPromptWorktree = (path: string) => call<string | null>("agent_prompt_worktree", { path });
export const loadActivity = (days: number, allBranches: boolean, ignoreGenerated: boolean, filter: T.ActivityFilter) =>
  call("load_activity", { days, allBranches, ignoreGenerated, filter });

// ---- models, sessions, wiki, other tools
export const fetchModels = (origin: string | null = null, key: string | null = null) => call("fetch_models", { origin, key });
export const fetchOpenCodeModels = () => call("fetch_open_code_models");
export const clearModels = () => call("clear_models");
export const modelOptions = (textOnly = false, liquidFallback: string | null = null) =>
  call<{ all: T.ModelOption[]; suggested: T.ModelOption[] }>("model_options", { textOnly, liquidFallback });
export const modelSearch = (query: string, textOnly = false) => call<T.ModelOption[]>("model_search", { query, textOnly });
export const modelMaker = (models: string[]) => call<(T.ModelMaker | null)[]>("model_maker", { models });
export const loadSessions = () => call("load_sessions");
export const loadWikiVault = () => call("load_wiki_vault");
export const writeWikiVault = (pages: T.WikiPage[], model: string | null) => call("write_wiki_vault", { pages, model });
export const setWikiVaultInRepo = (inRepo: boolean) => call("set_wiki_vault_in_repo", { inRepo });
export const revealWikiVault = () => call("reveal_wiki_vault");
export const openWikiInObsidian = () => call("open_wiki_in_obsidian");
export const openWiki = () => call("open_wiki");
export const saveWiki = () => call("save_wiki");
export const wikiHtml = (theme: T.ThemeId | null) => call<string>("wiki_html", { theme });
export const detectHarnesses = () => call("detect_harnesses");
export const handOff = (message: string, prNumber: number | null, worktree: boolean, tool: string) =>
  call<string | null>("hand_off", { message, prNumber, worktree, tool });
export const openRunIn = (id: string, tool: string) => call("open_run_in", { id, tool });
export const endExternal = (id: string) => call("end_external", { id });

// ---- text and trees
export const diffRender = (file: T.FileDiff) => call<T.RenderedDiff>("diff_render", { file });
export const parsePatch = (patch: string) => call<T.FileDiff[]>("parse_patch", { patch });
export const markdownParse = (text: string) => call<T.MarkdownBlock[]>("markdown_parse", { text });
export const highlight = (path: string, lines: string[]) => call<T.SyntaxToken[][]>("highlight", { path, lines });
export const readableText = (text: string) => call<string>("readable_text", { text });
export const plainText = (html: string, limit: number) => call<string>("plain_text", { html, limit });
export const avatarCandidates = (name: string, email: string | null, gravatar: boolean, pixels: number) =>
  call<string[]>("avatar_candidates", { name, email, gravatar, pixels });
export const parsePrLink = (text: string) =>
  call<{ slug: string | null; number: number; isUrl: boolean } | null>("parse_pr_link", { text });
export const parseReviewers = (text: string) => call<string[]>("parse_reviewers", { text });
export type { RiskFile } from "./types";
export const fileTree = (files: T.RiskFile[], collapsed: string[]) =>
  call<{
    rows: { path: string; name: string; depth: number; isFolder: boolean; additions: number; deletions: number; fileCount: number; score: number }[];
    folders: string[];
  }>("file_tree", { files, collapsed });
export interface ViewItem { id: string; pr: number | null; isRun: boolean; title: string; extra: string; date: T.Iso | null }
export const viewsSections = (items: ViewItem[], query: string, sort: "newest" | "number") =>
  call<{
    id: string; kind: "stack" | "single" | "repo"; stackSize: number; trunk: string | null;
    groups: { pr: number | null; prItem: ViewItem | null; runs: ViewItem[]; depth: number }[];
  }[]>("views_sections", { items, query, sort });
