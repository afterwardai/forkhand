// A made-up repository for `preview.html`. Typed, so it breaks when the real shapes change.

import type { Catalog, Slices } from "../lib/types";

const agent = { source: "claude", model: "sonnet" } as const;

export const slices: Slices = {
  settings: {
    values: {}, recents: ["/sample/quietbill", "/sample/forkhand", "/sample/marketing-site"], hasScanKey: false, hasOpenCodeKey: false, platform: "macos", sandbox: false, harnesses: [], harnessesChecked: true,
    defaultAgent: agent, scanKind: "claude" as Slices["settings"]["scanKind"], scanModel: "", globalPermissions: { allow: [], yolo: false },
  },
  repo: {
    repo: { path: "/sample/quietbill", name: "quietbill", displayName: "quietbill", root: "/sample/quietbill" },
    currentBranch: "main", headSha: "a1b2c3d", branches: [{ name: "main", isRemote: false, isCurrent: true, upstream: "origin/main" }],
    changes: [{ path: "src/invoice.ts", index: " ", worktree: "M" }, { path: "src/export.ts", index: "?", worktree: "?" }], ahead: 1, behind: 0,
    worktrees: [], lastFetch: null, fetching: false, pulling: false, pushing: false, loading: false, dataVersion: 1,
    pullPreview: null, pullPreviewChecking: false, pullPreviewLoaded: true, pullPreviewError: null, pushPreview: null, pushPreviewChecking: false,
    pushPreviewLoaded: true, stashes: [], branchRules: {}, authorName: "Sample", authorEmail: "sample@example.com", githubSlug: null, localWork: {},
  },
  history: { rows: [], headSha: null, headAncestors: [], scope: "all" },
  prs: {
    pullRequests: [], linked: {}, closed: {}, stacks: [], currentPr: null, error: null, loading: false, health: {}, agents: {}, gates: {}, posted: {},
    risks: {}, riskScanning: false, riskDone: 0, riskTotal: 0, conflicts: [], conflictChecks: {}, conflictChecking: [], feedbackSummaries: {},
    reviewPosting: [], agentVerdicts: {}, agentScanning: [], agentScanError: null, agentFailures: {}, actionBusy: {}, liveChecked: {},
    liveRemaining: null, liveReset: null, livePaused: false, freshVerdicts: [],
  },
  runs: { runs: [], owners: {}, loaded: true, runningCount: 0, spentToday: 0, agentSpend: 0, queued: [], posting: [], worktreeInfo: {}, worktreeBusy: [] },
  factory: {
    config: { slots: 2, dailyUSD: 10, perRunUSD: 2, maxTries: 3, gates: [] }, files: {}, hasBudgets: false, customJobs: [], history: [], readiness: null,
    readinessScanning: false, readinessHistory: [], goals: [], tasks: [], heldAtLaunch: [], launchBannerDismissed: true, listeners: [],
  },
  board: { config: { enabled: false, channel: "", name: "", scope: "", profile: "", shareToPlatforms: false }, problems: [], fileExists: false, identity: null, lastError: null, checking: false, sent: 0 },
  team: { changedBuiltins: [], agents: [
    { id: "engineer", name: "Engineer", icon: "hammer", summary: "Builds changes and writes their tests", instructions: "", canEdit: true },
    { id: "reviewer", name: "Reviewer", icon: "eye", summary: "Reads pull requests before you do", instructions: "", canEdit: true },
    { id: "researcher", name: "Researcher", icon: "magnifyingglass", summary: "Reproduces reports and finds the cause", instructions: "", canEdit: true },
  ], desks: { engineer: { now: [], next: [], finished: [], status: "working", doneToday: 0, backToday: 0, costToday: 0, costWeek: 0, week: [] } }, templates: [], skills: [], skillPackBusy: null },
  inbox: {
    githubUser: null, items: [], decisions: [], dismissed: 0, loading: false, mergedHeads: [],
    needsYou: [{ id: "unpushed", kind: "unpushedWork", title: "1 commit not pushed", detail: "main is ahead of origin/main.", pr: null, worktreePath: null, worktreeName: null, date: null }],
  },
  fleet: { entries: [], running: [], mergedPrs: {}, prDataOk: true, base: "main", loading: false, done: 0, total: 0, scannedAt: null },
  activity: { days: 30, allBranches: false, ignoreGenerated: true, filter: "all" as Slices["activity"]["filter"], loading: false, error: null, summary: null, commits: [] },
  models: { models: [], loading: false, error: null, fetchedAt: null, openCodeModels: [] },
  sessions: { sessions: [], loading: false, loaded: true },
  wiki: { pages: [], vaultDir: null, inRepo: false },
  notes: [],
};

export const names: Catalog = {
  jobKinds: [], builtinJobs: [], starterJobs: [], inboxKinds: [{ id: "unpushedWork", title: "Unpushed work", isPr: false }],
  columns: [], stages: [], triggers: [], standingWork: [], mergeMethods: [], resetModes: [], agentSources: [], claudeModels: [],
  openCodeFallback: [], openCodeOrigin: "", permissionSuggestions: [], chatSuggestions: { pr: [], result: [] }, goalPresets: [],
  skillPacks: [], harnesses: [], factory: { dir: ".forkhand", files: [], starters: {}, builtinGates: [] }, boardStarter: "",
  themes: [{ id: "forkhandDark", title: "Dark", dark: true }, { id: "forkhandLight", title: "Light", dark: false }], standardTheme: "forkhandLight",
};
