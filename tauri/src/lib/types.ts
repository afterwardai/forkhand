// The shapes the Rust side sends. Keys are exactly as serialised: most are camelCase, and values from the app's saved files
// keep their saved spelling (`costUSD`, `taskID`). Dates are ISO strings unless a field says otherwise.
// A field marked `?` is left out when empty; `| null` is sent as null.

export type Iso = string;

// ---- enums

export type JobKind =
  | "reviewPR" | "visualizePR" | "writeDescription" | "improveArchitecture" | "implement" | "fixCI"
  | "resolveFeedback" | "resolveConflicts" | "wiki" | "custom" | "riskScan";
export type JobStatus = "running" | "done" | "failed" | "queued" | "awaitingApproval";
export type Review = "approved" | "changesRequested" | "required" | "none";
export type Checks = "passing" | "failing" | "pending" | "none";
export type Mergeable = "mergeable" | "conflicting" | "unknown";
export type Health = "blocked" | "waiting" | "ready" | "draft" | "none";
export type RiskTier = "low" | "medium" | "high";
export type RiskCategory =
  | "Database" | "Auth and secrets" | "Public API" | "Infrastructure" | "Dependencies" | "Code" | "Tests" | "Docs" | "Generated";
export type ConflictSeverity = "low" | "medium" | "high";
/** 0 nit, 1 low, 2 medium, 3 high, 4 critical. */
export type ReviewSeverity = 0 | 1 | 2 | 3 | 4;
export type ReviewCategory = "risk" | "tests" | "hygiene";
export type InboxKind =
  | "reviewRequested" | "conflicts" | "changesRequested" | "ciFailing" | "needsRestack" | "readyToMerge" | "unpushedWork" | "idleChanges";
export type TaskState = "ready" | "claimed" | "blocked" | "done" | "failed" | "suspended";
export type Hold = "needs_input" | "awaiting_approval";
export type GoalState = "planning" | "awaitingApproval" | "running" | "done" | "failed" | "cancelled";
export type Column = "waiting" | "ready" | "running" | "needsYou" | "suspended" | "done";
export type PipelineStage = "implement" | "validate" | "review" | "ready";
export type WorkLane = "building" | "checks" | "review" | "ready";
export type WorkScope = "mine" | "team";
export type JobEventKind = "started" | "said" | "tool" | "toolResult" | "thought" | "partial";
export type JobTemplateScope = "pull_request" | "repository";
export type Source = "liquid" | "claude" | "opencode";
export type ScanProviderKind = "API endpoint" | "Claude account";
export type AgentKind = "Claude" | "Codex" | "Cursor" | "Copilot" | "Devin" | "Aider" | "Gemini" | "Agent";
export type AuthorRole = "human" | "assisted" | "agent" | "bot";
export type RefKind = "head" | "local" | "remote" | "tag";
export type FleetStatus = "running" | "active" | "dirty" | "inReview" | "merged" | "unpushed" | "stale" | "pushed" | "clean";
export type DeskStatus = "working" | "needsYou" | "free" | "paused";
export type StandingWork = "reviewRequested" | "ciFailing" | "conflicts" | "changesRequested";
export type Trigger = "ciFails" | "reviewRequested" | "conflicts" | "filesChange";
export type ActivityFilter = "all" | "humans" | "agents" | "bots";
export type DiffStatus = "modified" | "added" | "deleted" | "renamed";
export type DiffLineKind = "context" | "add" | "delete" | "noNewline";
export type SyntaxKind = "keyword" | "string" | "number" | "comment" | "key" | "type" | "function" | "heading";
export type ReviewEvent = "comment" | "requestChanges";
export type MergeMethod = "squash" | "merge" | "rebase";
export type ResetMode = "soft" | "mixed" | "hard";
export type ModelMaker =
  | "claude" | "anthropic" | "openai" | "gemini" | "meta" | "mistral" | "deepseek" | "qwen" | "grok" | "kimi" | "zai" | "zhipu"
  | "minimax" | "cohere" | "nvidia" | "microsoft" | "perplexity" | "nova" | "liquid" | "opencode";

export type ThemeId = string;

// ---- git

export interface Attribution { role: AuthorRole; agent: AgentKind | null; model: string | null }
export interface Ref { name: string; kind: RefKind; isCurrent: boolean }
export interface Commit {
  hash: string; parents: string[]; author: string; email: string; date: Iso; subject: string; refs: Ref[]; attribution: Attribution;
}
export interface GraphRow { commit: Commit; lane: number; incoming: number[]; passing: number[]; outgoing: number[]; laneCount: number }
export interface Branch { name: string; isRemote: boolean; isCurrent: boolean; upstream: string | null }
/** `index` and `worktree` are the two letters of `git status --porcelain`. */
export interface FileChange { path: string; index: string; worktree: string }
export interface Worktree { path: string; head: string; branch: string | null; isMain: boolean; isLocked: boolean; isPrunable: boolean }
export interface CommitStat {
  hash: string; name: string; email: string; date: Iso; additions: number; deletions: number; files: number;
  keptAdditions: number; keptDeletions: number; keptFiles: number; subject: string; attribution: Attribution;
}
export interface PullPreview {
  upstream: string; commits: CommitStat[]; totalCommits: number; files: number; additions: number; deletions: number;
  ahead: number; conflictingFiles: string[];
}
export interface PushPreview {
  branch: string; upstream: string | null; remote: string; commits: CommitStat[]; totalCommits: number;
  files: number; additions: number; deletions: number; behind: number;
}
export interface StashEntry { reference: string; message: string; when: string }
export interface GitAdvice { summary: string; commands: string[]; worktreePath: string | null }
/** What a rejected command carries. */
export interface Failure { title: string; message: string; advice: GitAdvice | null }
export interface CommitFacts { message: string; onRemote: boolean; commitsUndone: number; dirty: boolean }
export interface LineKey { hunk: number; line: number }
export type FileSelection = "all" | { lines: LineKey[] };
export interface CommitRequest { summary: string; description: string; coAuthors: string[]; selection: Record<string, FileSelection> }
export type GitAction =
  | { op: "stage" | "unstage"; path: string }
  | { op: "fetch" | "pull" | "push" }
  | { op: "createBranch"; name: string }
  | { op: "createBranchAt"; name: string; sha: string; checkout: boolean }
  | { op: "createTag"; name: string; sha: string; message: string | null }
  | { op: "checkout"; name: string; isRemote: boolean }
  | { op: "checkoutCommit" | "revert" | "cherryPick"; sha: string }
  | { op: "amend"; message: string }
  | { op: "reset"; sha: string; mode: ResetMode };
export interface LineNote { id: string; repo: string; path: string; side: "R" | "L"; line: number; text: string; /** seconds since 2001 */ date: number }

// ---- diffs and text

export interface FileDiff { path: string; additions: number; deletions: number; text: string; status: DiffStatus; isBinary: boolean }
export interface Range { start: number; end: number }
export interface SyntaxToken { range: Range; kind: SyntaxKind }
export interface RenderLine {
  kind: DiffLineKind; oldNumber: number | null; newNumber: number | null; text: string;
  /** Offsets count Unicode scalars: slice `Array.from(text)`. */
  changed: Range[]; tokens: SyntaxToken[];
}
export interface RenderHunk { header: string; context: string; lines: RenderLine[] }
export interface RenderedDiff { hunks: RenderHunk[]; changedKeys: LineKey[] }
export type MarkdownKind =
  | { type: "heading"; level: number } | { type: "bullet"; level: number } | { type: "numbered"; level: number; number: string }
  | { type: "task"; level: number; done: boolean } | { type: "quote" } | { type: "rule" } | { type: "code"; language: string }
  | { type: "mermaid" } | { type: "table"; header: string[]; rows: string[][] } | { type: "para" };
export interface MarkdownBlock { id: number; kind: MarkdownKind; text: string }

// ---- pull requests

export interface PullRequest {
  number: number; title: string; head: string; base: string; author: string; isDraft: boolean; review: Review; checks: Checks;
  reviewers: string[]; url: string | null; additions: number; deletions: number; updatedAt: Iso | null; mergeable: Mergeable;
}
export interface PRStack { entries: { pr: PullRequest; depth: number }[] }
export interface AgentFinding { title: string; detail: string; file?: string; severity: string }
export interface AgentVerdict {
  tier: string; summary: string; behaviour_change: boolean; findings: AgentFinding[]; affected: string[]; model?: string;
  costUSD?: number; scannedAt: Iso; key: string; truncated: boolean; postedAt?: Iso;
}
export interface RiskSignal { title: string; detail: string; points: number }
export interface PRRisk {
  score: number; heuristicTier: RiskTier; tier: RiskTier; signals: RiskSignal[]; floors: string[]; unknown: string[]; agent: AgentVerdict | null;
}
export interface SharedFile { path: string; churnA: number; churnB: number; generated: boolean }
export interface PRConflict { a: number; b: number; files: SharedFile[]; severity: ConflictSeverity; verifiedClean: boolean }
export type ConflictOutcome = { outcome: "clean" } | { outcome: "conflicts"; value: string[] } | { outcome: "couldNotCheck"; value: string };
export interface ConflictCheck { outcome: ConflictOutcome; checkedAt: Iso }
export interface FeedbackSummary {
  decision: string | null; approved: string[]; changes: string[]; requested: string[]; unresolved: number; resolved: number; conversation: number;
}
export type ReviewState = "approved" | "changesRequested" | "commented" | "dismissed" | "requested";
export interface Reviewer { login: string; state: ReviewState; body: string; url: string | null; submittedAt: Iso | null }
export interface Comment { author: string; body: string; url: string | null; createdAt: Iso | null }
export interface Thread { id: string; path: string; line: number | null; isResolved: boolean; isOutdated: boolean; comments: Comment[]; diffHunk: string }
export interface PRFeedback { decision: string | null; reviewers: Reviewer[]; threads: Thread[]; conversation: Comment[] }
export interface PRDetail {
  number: number; title: string; body: string; head: string; base: string; url: string | null;
  files: { path: string; additions: number; deletions: number }[];
  failing: { name: string; url: string | null }[];
  reviews: { author: string; state: string; body: string }[];
}
export interface RiskFile { path: string; additions: number; deletions: number; category: RiskCategory; score: number; reasons: string[] }
export interface InlineComment { author: string; path: string; line: number | null; body: string }
export interface PRCommit { oid: string; headline: string; body: string; authors: string[]; date: Iso | null }
export interface LocalWork { branch: string; path: string | null; uncommitted: number; unpushed: number }
export type PostKind = "preview" | "comment" | "description" | "review" | "push";
export interface Posted { kind: PostKind; url: string | null }
export interface PrPage {
  detail: PRDetail | null; comments: InlineComment[]; patches: FileDiff[] | null; loading: boolean; error: string | null;
  feedback: PRFeedback | null; feedbackLoading: boolean; feedbackError: string | null; commits: PRCommit[] | null; commitsLoading: boolean;
  /** The files in reading order, what could hurt most first. */
  risk: RiskFile[];
}
export type PRAction =
  | { approve: string } | { requestChanges: string } | { comment: string } | "ready" | "draft" | "close" | "reopen"
  | { merge: { method: MergeMethod | null; auto: boolean } } | { updateBranch: { rebase: boolean } } | { requestReview: string[] };
export interface ThreadAction { id: string; resolve: boolean; reply: string }

// ---- runs

export interface AgentChoice { source: Source; model: string }
export interface JobGrants { allow: string[]; yolo: boolean; editPaths?: string[] }
export type AgentPermissions = JobGrants;
export interface JobEvent { id: string; kind: JobEventKind; at: Iso; lane?: string; title: string; text: string; isError: boolean; characters: number }
export interface ReviewFinding {
  severity: ReviewSeverity; title: string; detail: string; file?: string; line?: number; fix?: string; raisedBy: string[];
  category: ReviewCategory; kind?: string;
}
export interface ReviewRecord {
  recommendation: string; reason: string; findings: ReviewFinding[];
  reviewers: { name: string; verdict: string; failed: boolean; summary: string; counts: number[]; tests?: number; hygiene?: number }[];
}
export interface InlineDraft {
  id: string; path: string; line: number; body: string; severity: ReviewSeverity; category: ReviewCategory; badge: string; title: string; include: boolean;
}
export interface PRSummary { number: number; title: string; author: string; head: string; base: string; additions: number; deletions: number; url?: string }
export interface CustomJobInfo { templateID: string; name: string; icon: string; scope: string; canEdit: boolean }
export interface PermissionDenial { tool: string; command: string }
export interface ExternalRun { tool: string; dir: string; style: "terminal" | "app"; doneFile?: string; seen: number }
export interface JobRun {
  id: string; kind: JobKind; prNumber?: number; title: string; startedAt: Iso; finishedAt?: Iso; status: JobStatus; error?: string;
  output?: string; model?: string; costUSD?: number; posts: { kind: string; url?: string; at: Iso }[]; events: JobEvent[];
  pr?: PRSummary; task?: string; branch?: string; worktree?: string; base?: string; pushTo?: string; custom?: CustomJobInfo;
  note?: string; taskID?: string; text?: string; review?: ReviewRecord; denials: PermissionDenial[]; grants: JobGrants;
  agent?: AgentChoice; external?: ExternalRun; by?: string;
  /** Sent with a run: the permission rule that would allow each of `denials`. */
  denialRules?: string[];
}
/** A run as the list has it: `events` is empty and `output`/`text` are left out. `useRun(id)` has them. */
export interface RunSummary extends JobRun { hasOutput: boolean; lastEvent: JobEvent | null; eventCount: number; resultLine: string }
export interface LiveReply { steps: JobEvent[]; text: string; thinking: string }
export interface RunPage { run: JobRun; reply: LiveReply | null; /** The output without the question it ended with. */ answer: string | null }
export interface RunRequest {
  kind: JobKind; prNumber?: number | null; task?: string; templateId?: string; note?: string; grants?: JobGrants;
  agent?: AgentChoice | null; by?: string | null;
}
export interface WorktreeInfo { commits: string[]; dirty: string[]; stat: string; head: string; remoteHead: string | null; pushed: boolean }
export interface JobTemplate {
  id: string; name: string; icon: string; summary: string; scope: JobTemplateScope; instructions: string; canEdit: boolean;
  budget: number | null; isGlobal: boolean;
}

export interface ActivityEvent {
  id: string; at: Iso; kind: "finished" | "failed" | "posted" | "asked" | "answered"; title: string; detail: string;
  agent?: string; runID?: string; pr?: number; taskID?: string;
}

// ---- chat

export interface ChatMessage {
  id: string; role: "user" | "assistant"; text: string; at: Iso; costUSD?: number; model?: string; isError: boolean; steps?: JobEvent[];
}
export interface ChatView { thread: { key: string; messages: ChatMessage[] }; busy: string | null; live: LiveReply | null; agent: AgentChoice | null }
export type ChatSubject = "pullRequest" | { result: { title: string; output: string } };

// ---- factory

export interface Gate { name: string; paths: string[]; note: string }
export interface FactoryConfig { slots: number; dailyUSD: number; perRunUSD: number; maxTries: number; gates: Gate[] }
export interface Brief { what: string; owns: string[]; outOfScope: string; doneWhen: string }
export interface TaskNote { id: string; kind: string; author: string; text: string; at: Iso }
export interface FactoryTask {
  id: string; title: string; job: string; prNumber?: number; brief: Brief; state: TaskState; needs: string[]; hold?: Hold;
  question?: string; runIDs: string[]; thread: TaskNote[]; followUp?: { action: string; due: Iso; tries: number }; boardID?: string;
  goalID?: string; step?: number; assignee?: string; createdAt: Iso; settledAt?: Iso;
}
export interface TaskView extends FactoryTask { column: Column; canStart: boolean; stuck: boolean; waitingOn: string[]; agent: string | null }
export interface GoalStep {
  n: number; title: string; agent: string; description: string; acceptance: string[]; verification: string; dependsOn: number[];
  files: string[]; size: string; addedBy?: string; round?: number;
}
export interface GoalPlan { summary: string; approach: string; risks: string[]; questions: string[]; steps: GoalStep[] }
export interface TeamMessage { id: string; from: string; to: string; kind: "note" | "request" | "review" | "system"; text: string; step?: number; at: Iso }
export interface FactoryGoal {
  id: string; prompt: string; title: string; state: GoalState; plan?: GoalPlan; planRun?: string; tasks: Record<string, string>;
  error?: string; createdAt: Iso; settledAt?: Iso; channel?: TeamMessage[];
}
export interface GoalView extends FactoryGoal { progress: { done: number; total: number; failed: number; state: GoalState }; reviewRun: string | null }
export interface Listener {
  id: string; trigger: Trigger; enabled: boolean; expiresAt?: Iso; capUSD?: number; createdAt: Iso; handled: string[]; runIDs: string[];
  firedCount: number; pattern?: string; lastSeen?: string;
}
export interface ListenerView extends Listener { spent: number }
export interface ReadinessReport {
  categories: { title: string; checks: { title: string; passed: boolean }[]; level: number; passed: number }[];
  level: number; progress: number; nextSteps: { category: string; check: string }[];
}
export interface BoardConfig { enabled: boolean; channel: string; name: string; scope: string; profile: string; shareToPlatforms: boolean }

// ---- team

export interface FactoryAgent {
  id: string; name: string; icon: string; summary: string; instructions: string; canEdit: boolean; model?: AgentChoice;
  perStepUSD?: number; perDayUSD?: number; paused?: boolean; custom?: boolean; standing?: string[]; skills?: string[];
  jobs?: string[]; permissions?: AgentPermissions;
}
export interface DeskItem {
  id: string; title: string; label: string; context: string; state: TaskState; question: string | null; canStart: boolean;
  createdAt: Iso; settledAt: Iso | null; cost: number; costToday: number; sentBack: boolean; result: string; runID: string | null; goalID: string | null;
}
export interface DeskSummary {
  now: DeskItem[]; next: DeskItem[]; finished: DeskItem[]; status: DeskStatus; doneToday: number; backToday: number;
  costToday: number; costWeek: number; week: { done: number; back: number }[];
}
export interface AgentTemplate {
  id: string; name: string; icon: string; summary: string; instructions: string; canEdit: boolean; jobs: string[]; skills: string[];
  standing: string[]; mine?: boolean; team?: string; permissions?: AgentPermissions;
}
export interface AgentSkill { name: string; summary: string; path: string; source: "Yours" | "This repository" }

// ---- inbox, fleet, activity, models, sessions, wiki

export interface InboxItem {
  id: string; kind: InboxKind; title: string; detail: string; pr: PullRequest | null; worktreePath: string | null;
  worktreeName: string | null; date: Iso | null;
}
export interface Decision {
  id: string; kind: "plan" | "question" | "permission"; title: string; body: string; recommendation: string | null;
  goalID: string | null; goal: string | null; agent: string | null; step: number | null; taskID: string | null;
  refusals: { runID: string; label: string; command: string }[]; rule: string | null; rules: string[]; at: Iso;
}
export interface FleetEntry {
  path: string; name: string; branch: string | null; head: string; isMain: boolean; isLocked: boolean; isPrunable: boolean;
  dirtyFiles: string[]; ahead: number; behind: number; isMerged: boolean; prLanded: number | null; lastCommit: Iso | null;
  lastSubject: string; lastActivity: Iso | null; changedFiles: string[]; agent: AgentKind | null; assistedBy: AgentKind | null;
  model: string | null; unpushed: number; upstreamGone: boolean;
}
export interface FleetRow extends FleetEntry { status: FleetStatus }
export interface RunningProcess { kind: AgentKind; cwd: string; pid: number }
export interface DayStat { commits: number; additions: number; deletions: number }
export interface Contributor {
  id: string; name: string; email: string; commits: number; additions: number; deletions: number; files: number; activeDays: number;
  first: Iso; last: Iso; daily: Record<Iso, DayStat>; agentCommits: number; score: number;
}
export interface ActivityBucket { start: Iso; commits: number; additions: number; deletions: number }
export interface ActivitySummary {
  start: Iso; end: Iso; contributors: Contributor[]; totalCommits: number; totalAdditions: number; totalDeletions: number;
  totalFiles: number; buckets: ActivityBucket[]; unit: "day" | "weekOfYear"; roleCounts: Partial<Record<AuthorRole, number>>;
  models: { model: string; commits: number }[];
}
export interface ModelInfo {
  id: string; name?: string; owner?: string; modality?: string; contextLength?: number; isRouter: boolean; creator?: string;
  providers?: number; regions?: string[]; outputPrice?: number; supportsTools?: boolean;
}
export interface ModelPrice {
  input: number | null; output: number | null; cacheRead: number | null; cacheWrite: number | null;
  basis: "published" | "estimated" | "outputOnly" | "included"; tiered: boolean;
}
export interface ModelOption {
  source: Source; model: string; name: string; maker: string | null; contextLength: number | null; price: ModelPrice | null;
  supportsTools: boolean | null; advice: "recommended" | "mostCapable" | "fast" | "router" | null;
}
/** `start`, `end` and `tests.lastAt` are seconds since 2001: use `fromReference()`. */
export interface AgentSession {
  id: string; path: string; title?: string; goal: string; outcome: string; cwd?: string; branches: string[]; start: number; end: number;
  models: string[]; entrypoint?: string; userTurns: number; assistantTurns: number; toolCounts: Record<string, number>;
  filesEdited: string[]; tests: { runs: number; failedRuns: number; lastResult?: "passed" | "failed" | "unknown"; lastCommand?: string; lastAt?: number };
  prs: number[]; pushed: string[]; tokens: { input: number; output: number; cacheRead: number; cacheWrite: number }; scannedBytes: number;
}
export interface EvidenceItem { level: "good" | "info" | "warn"; title: string; detail: string }
export interface WikiPage {
  group: string; title: string; summary: string; facts: { label: string; value: string }[];
  nodes: { id: string; label: string; kind: string; note: string }[]; links: { from: string; to: string; label: string }[];
  sections: { title: string; body: string }[]; files: { path: string; role: string }[];
  commands: { label: string; command: string; note: string }[]; terms: { term: string; meaning: string }[]; related: string[];
  markdown?: string; about?: string; importance?: string; kind?: string; sources?: { path: string; start?: number; end?: number }[]; sourceBase?: string;
}
/** A page as it is sent to the window: `body` is the page as markdown. */
export interface WikiSlicePage extends WikiPage { body: string }
export interface Harness { id: string; name: string; style: "terminal" | "app"; command: string | null; app: string | null; launcher: string | null; promptFlag: string[] }

// ---- the slices of state

export interface SettingsSlice {
  values: Record<string, unknown>; recents: string[]; hasScanKey: boolean | null; hasOpenCodeKey: boolean | null;
  platform: "macos" | "linux" | "windows"; sandbox: boolean; harnesses: Harness[]; harnessesChecked: boolean;
  defaultAgent: AgentChoice; scanKind: ScanProviderKind; scanModel: string; globalPermissions: AgentPermissions;
}
export interface RepoSlice {
  repo: { path: string; name: string; displayName: string; root: string | null } | null;
  currentBranch: string | null; headSha: string | null; branches: Branch[]; changes: FileChange[]; ahead: number; behind: number;
  worktrees: Worktree[]; lastFetch: Iso | null; fetching: boolean; pulling: boolean; pushing: boolean; loading: boolean;
  dataVersion: number; pullPreview: PullPreview | null; pullPreviewChecking: boolean; pullPreviewLoaded: boolean;
  pullPreviewError: string | null; pushPreview: PushPreview | null; pushPreviewChecking: boolean; pushPreviewLoaded: boolean;
  stashes: StashEntry[]; branchRules: Record<string, number>; authorName: string; authorEmail: string; githubSlug: string | null;
  localWork: Record<string, LocalWork>;
}
export interface HistorySlice { rows: GraphRow[]; headSha: string | null; headAncestors: string[]; scope: string }
export interface PrsSlice {
  pullRequests: PullRequest[]; linked: Record<number, PullRequest>; closed: Record<number, string>; stacks: PRStack[];
  currentPr: number | null; error: string | null; loading: boolean; health: Record<number, Health>; agents: Record<number, AgentKind>;
  gates: Record<number, Gate[]>; posted: Record<number, Posted[]>; risks: Record<number, PRRisk>; riskScanning: boolean;
  riskDone: number; riskTotal: number; conflicts: PRConflict[]; conflictChecks: Record<string, ConflictCheck>;
  conflictChecking: string[]; feedbackSummaries: Record<number, FeedbackSummary>; reviewPosting: number[];
  agentVerdicts: Record<number, AgentVerdict>; agentScanning: number[]; agentScanError: string | null;
  agentFailures: Record<number, string>; actionBusy: Record<number, string>; liveChecked: Record<number, Iso>;
  liveRemaining: number | null; liveReset: Iso | null; livePaused: boolean; freshVerdicts: number[];
}
export interface RunsSlice {
  runs: RunSummary[]; owners: Record<string, string>; loaded: boolean; runningCount: number; spentToday: number; agentSpend: number;
  queued: string[]; posting: string[]; worktreeInfo: Record<string, WorktreeInfo>; worktreeBusy: string[];
}
export interface FactorySlice {
  config: FactoryConfig; files: Record<string, string>; hasBudgets: boolean; customJobs: JobTemplate[]; history: string[];
  readiness: ReadinessReport | null; readinessScanning: boolean;
  /** `date` is seconds since 2001. */
  readinessHistory: { date: number; level: number }[];
  goals: GoalView[]; tasks: TaskView[]; heldAtLaunch: string[]; launchBannerDismissed: boolean; listeners: ListenerView[];
}
export interface BoardSlice {
  config: BoardConfig; problems: string[]; fileExists: boolean; identity: string | null; lastError: string | null; checking: boolean; sent: number;
}
export interface TeamSlice {
  changedBuiltins: string[]; agents: FactoryAgent[]; desks: Record<string, DeskSummary>; templates: AgentTemplate[]; skills: AgentSkill[]; skillPackBusy: string | null;
}
export interface InboxSlice {
  githubUser: string | null; items: InboxItem[]; needsYou: InboxItem[]; decisions: Decision[]; dismissed: number; loading: boolean; mergedHeads: string[];
}
export interface FleetSlice {
  entries: FleetRow[]; running: RunningProcess[]; mergedPrs: Record<string, number>; prDataOk: boolean; base: string; loading: boolean;
  done: number; total: number; scannedAt: Iso | null;
}
export interface ActivitySlice {
  days: number; allBranches: boolean; ignoreGenerated: boolean; filter: ActivityFilter; loading: boolean; error: string | null;
  summary: ActivitySummary | null; commits: CommitStat[];
}
export interface ModelsSlice { models: ModelInfo[]; loading: boolean; error: string | null; fetchedAt: Iso | null; openCodeModels: ModelInfo[] }
export interface SessionsSlice { sessions: AgentSession[]; loading: boolean; loaded: boolean }
export interface WikiSlice { pages: WikiSlicePage[]; vaultDir: string | null; inRepo: boolean }

export interface Slices {
  settings: SettingsSlice; repo: RepoSlice; history: HistorySlice; prs: PrsSlice; runs: RunsSlice; factory: FactorySlice;
  board: BoardSlice; team: TeamSlice; inbox: InboxSlice; fleet: FleetSlice; activity: ActivitySlice; models: ModelsSlice;
  sessions: SessionsSlice; wiki: WikiSlice; notes: LineNote[];
}
export type SliceName = keyof Slices;

// ---- events

export type Open = { kind: "decide"; focus: string | null } | { kind: "run"; id: string } | { kind: "pr"; number: number };
export type ToastKind = "success" | "info" | "warning" | "error" | "loading";
export interface Toast { kind: ToastKind; title: string; detail: string | null; open: Open | null; undo: string[] }

// ---- the catalogue of fixed names

export interface Catalog {
  jobKinds: { id: JobKind; title: string; summary: string; icon: string; scope: string; writes: boolean; output: string; isPr: boolean; listed: boolean }[];
  builtinJobs: JobTemplate[]; starterJobs: JobTemplate[];
  inboxKinds: { id: InboxKind; title: string; isPr: boolean }[];
  columns: { id: Column; title: string; hint: string }[];
  stages: { id: PipelineStage; title: string; waitsFor: string }[];
  triggers: { id: Trigger; title: string; job: JobKind; actionTitle: string }[];
  standingWork: { id: StandingWork; title: string; needsEdit: boolean }[];
  mergeMethods: { id: MergeMethod; title: string }[];
  resetModes: { id: ResetMode; title: string; explanation: string }[];
  agentSources: { id: Source; title: string }[];
  claudeModels: { id: string; name: string }[];
  openCodeFallback: string[]; openCodeOrigin: string;
  permissionSuggestions: [string, string][];
  chatSuggestions: { pr: string[]; result: string[] };
  goalPresets: { id: string; title: string; help: string; prompt: string }[];
  skillPacks: { id: string; name: string; summary: string; repo: string; license: string; folder: string }[];
  harnesses: Harness[];
  factory: { dir: string; files: string[]; starters: Record<string, string>; builtinGates: Gate[] };
  boardStarter: string;
  themes: { id: ThemeId; title: string; dark: boolean }[];
  standardTheme: ThemeId;
}
