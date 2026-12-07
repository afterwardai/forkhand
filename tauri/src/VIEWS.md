# Porting the views

Four people (or agents) port the views at the same time. Each owns one folder under `src/` and edits only that folder.
The shell, `lib/`, `components/`, `theme/` and `src-tauri/` are shared: if one of them is missing something or is wrong,
make the smallest change, only adding, and say so in your report. Do not rename or restyle what others may be using.

Read `../PORTING.md` first. Swift sources are in `../../Sources/Forkhand` (read only), design rules in `../../design-system`.

## Rules

- Same layout, same copy, same behaviour as the Swift view. Same empty, loading and error states.
- State comes from Rust: `useSlice(name)`. Never keep a second copy of it. Window-only state is in `lib/ui.ts`.
- Call Rust only through `lib/api.ts`. Wrap calls that can fail in `run()`; calls that answer with a problem string in `posted()`.
- Colours are CSS variables (`var(--success)`). No hex, no named colours. Sizes and type come from the classes in
  `theme/base.css` (`row col page card title headline body strong caption micro mono nums dim faint good warn bad info`).
  Put your own CSS in a file in your folder, with class names prefixed by your folder (`work-`, `runs-`, ...).
  Do not name a class `xs sm md lg icon default secondary outline ghost agent`: those are the button's.
- Pure logic (sorting, grouping, deciding) belongs in Rust already: check `api.ts` and `types.ts` before writing it again.
  If you add logic in TypeScript, put it in a `.ts` file beside the view with a vitest test.
- Model-written or remote HTML goes only into `<ReportFrame>`. Never `dangerouslySetInnerHTML`.
- Diff ranges count Unicode scalars (`Array.from(text)`). Dates marked "seconds since 2001" go through `fromReference()`.
- Open a pull request or run with `openPr(n, { event })` / `openRun(id, { event })` so ⌘-click and Ctrl-click add to Views.
- Anything that starts an agent costs money. Keep every confirmation the Swift view has. Never start one to try your view out.

## Before you finish

`pnpm build` and `pnpm test` pass. Add to PORTING.md Status what you ported and what you left out, with the reason.

## The groups

Sizes are Swift lines. `index.ts` in each folder is the contract: the names and props others import. Placeholders are in
place for every one of them. Replace the placeholder; keep the name and the props (adding an optional prop is fine).

### 1. `work/` (about 3500): planning and the overview

| File here | Swift |
| --- | --- |
| `Overview.tsx` | MissionControlView 557, OverviewParts 329, AgentActivityChart 82 (put `<LaunchHoldBanner/>` where Swift has it) |
| `Decide.tsx` | DecideView 384 (J, K, Return, S keys; honour `ui.decideFocus`) |
| `Pipeline.tsx` | PipelineView 270, TaskBoardView 278 (`TaskSheet`, `QuestionBar`, `TaskThreadList`) |
| goals, inside Overview or Pipeline as Swift does | GoalsPanel 348, GoalRoom 405 (`ui.focusedGoalId`) |
| `Factory.tsx` | FactoryView 130, BoardSetup 115 |
| `Readiness.tsx`, `Insights.tsx`, `Wiki.tsx` | ReadinessView 99, InsightsView 97, WikiView 99 |
| `PermissionsEditor.tsx`, `Access.tsx` | PermissionsView 202, AccessView 86 |

Slices: `factory board team inbox runs prs wiki`. Commands: `startGoal approveGoal replanGoal cancelGoal deleteGoal postToTeam
createTask answerTask retryTask deleteTask suspendTask resumeTask workBoard pipelineBoard runTally runTrends shiftLog nextJobs
insights allowRules alwaysAllow resolveDenials approvePlan rejectPlan loadFactory saveFactoryFile createFactoryDefaults
loadFactoryHistory factoryValidate saveBoardConfig checkBoard boardParse scanReadiness permissionRules permissionCautions
loadWikiVault writeWikiVault setWikiVaultInRepo revealWikiVault openWikiInObsidian wikiHtml`.

Uses from others: `PostChip`, `PostedIcons`, `PromptField` (shared); `FeedbackBadges` (`../review`).

### 2. `runs/` (about 3750 + view code inside two state files): agents, runs, jobs, chat

| File here | Swift |
| --- | --- |
| `AgentsPage.tsx` | TeamView 730 (tabs Team, Runs, Jobs, Templates, Listeners, Access; `TaskSheet` and `<Access/>` from `../work`), JobsView 679, JobsCatalog 324 (+ JobsCatalogFixture, a preview fixture: skip) |
| listeners tab | `ListenersView` in ListenerState.swift |
| agent and model choice | `AgentPicker` in AgentChoiceState.swift, with the OpenCode key popover; the panel is `ModelPickerPanel` from `../repo` |
| `JobResult.tsx`, `RunPanel.tsx` | JobsView (JobResultView), AgentTranscript 257, RunSession 134, RunWorkspace 114, DrawerStack (RunDrawer only) |
| `RunsWorkspace.tsx` | RunsPane 202, RunListRow 126, RunsOverview 250 |
| `PrChat.tsx` | ChatView 406, ChatSteps 56, ApprovalBar 60 |
| `JobBar.tsx`, `RunJobMenu.tsx`, `JobEditorSheet.tsx` | JobEditor 316 (FlowLayout is just `.row.wrap`) |
| `StartPreviewSheet.tsx` | StartPreview 92 |

The `jobs` section is the Runs tab; otherwise the tab is the `agentsTab` setting (`showAgentsTab()`).
`ui.selectedJobId`, `ui.runAs`, `ui.teamDraft`, `ui.openTaskId` are yours. `useRun(id)` gives events and output,
`useChat(key)` a chat. `lib/jobs.ts` has `jobChoices()` and `startJob()`. JobsView's replay clock formats as `m:ss`.

Commands: `runJob runAs startChat rerun stopRun cancelQueued deleteRun useAsResult postJobComment applyJobDescription captureHtml
postPreview worktreeDiff worktreeCommitDiff refreshWorktree commitWorktree pushWorktree saveJob deleteJob jobProblems startPreview
confirmStart undoStart getChat sendChat stopChat clearChat setChatAgent saveAgent addAgent removeAgent setPaused setStanding
giveTask saveTemplate deleteTemplate hireTeam rescanSkills installSkillPack addListener deleteListener setListenerEnabled
checkFileListeners detectHarnesses handOff openRunIn endExternal getKey setKey fetchOpenCodeModels`.

Uses from others: `PermissionsEditor`, `Access`, `QuestionBar`, `TaskThreadList`, `TaskSheet` (`../work`); `ReviewSplit`,
`ReviewPostSheet` (`../review`); `DiffBrowser`, `WorktreeBar`, `CommitsCard`, `ModelPickerPanel` (`../repo`).

### 3. `review/` (about 3800 + view code inside three state files): pull requests

| File here | Swift |
| --- | --- |
| `PrPage.tsx` | PRPage 503 (not ViewsButton or ViewPage: done in the shell), PRViews 293, PRActions 160, PRRunsAccordion 156, FeedbackCard 187, RiskViews 227, DrawerStack (`RelatedBar`; closing is `closeView(viewId)`), `LiveBadge` in LiveSyncState.swift, `PRShip` and `CommitLocalSheet` in LocalWorkState.swift |
| `Review.tsx` | InboxView 423, ReviewTable 318 |
| `PullRequests.tsx` | PullRequestsView 50, Owners 550 (SnapScroll is a plain scroll), ConflictCanvas 327 |
| `CodeReviewOverlay.tsx`, `ReviewSplit.tsx` | CodeReview 197 |
| `ReviewPostSheet.tsx` | PostReview 120 |
| `IntentCard.tsx` | IntentView 140 |
| pasted links | PRLink 35 (the palette already handles them: `openPrLink()`) |

`usePr(number)` gives detail, patch, feedback and commits; fill it with `loadPrDetail`, `loadFeedback`, `loadPrCommits`.
`prs.linked` holds pull requests opened by link (`pullRequest(n)` in `lib/ui.ts` looks in both).
`PrPage embedded` is the one inside History.

Commands: `loadPullRequests refreshPr performPrAction actOnThreads postReview scanRisk scanWithAgents scanPrs scanWithAgent
checkConflict loadLocalWork commitLocal pushLocal reviewBody reviewPlan postReviewWithComments prSessions agentPromptPr
loadInbox dismissInbox restoreDismissed inboxGroups ownerGroups conflictLayout fileTree parsePrLink parseReviewers`.

Uses from others: `JobBar`, `RunJobMenu`, `RunsWorkspace`, `PrChat` (`../runs`); `CommitsCard` (`../repo`). `DiffView` takes
`remote={comments}` and handles line notes itself.

### 4. `repo/` (about 3550): the repository and settings

| File here | Swift |
| --- | --- |
| `History.tsx` | HistoryView 392, DiffViews 152 (CommitDetail; FileList and the attribution file list are shared), HistoryPRPane 39 (`<PrPage embedded>`), CommitSheets 127 |
| `Changes.tsx` | ChangesView 358, ChangesCommits 94 (`ui.commit` holds the message, unticked files and line selection; `<DiffView selector>`) |
| `PullPreviewButton.tsx`, `PushPreviewButton.tsx` | PullPreviewView 189, PushPreviewView 164 (button class `chrome-button`) |
| `Worktrees.tsx` | AgentsView 428 (`AgentTag` and `StatusPill` are shared) |
| `WorktreeBar.tsx`, `DiffBrowser.tsx`, `CommitsCard.tsx` | WorktreeBar 274 |
| `Activity.tsx` | ActivityView 678 (`Box` is shared; PageScroll is `.page`) |
| `Settings.tsx` | SettingsView 282, ThemeSwatch 44 (a swatch can set `data-theme` on its own element to show that theme's variables) |
| `ModelPickerPanel.tsx` | ModelPicker 319 |

Setting keys you own: `historyShowsPR detailWidth changesWidth diffWrap activityBy activityRange historyScope` and everything the
settings page shows. History: set `ui.selectedCommit` (⌘↓ and ⌘↑ move it), load files with `selectCommit(hash)`; reload when
`repo.dataVersion` changes. The commit box's placeholder is computed here: one file "Create x" (untracked or added), "Delete x",
"Rename x" or "Update x"; otherwise "Update files" or "Update N files". A partial `ui.commit.selection` must go back to the whole
file when that file's diff text changes.

Commands: `fileDiff selectCommit setHistoryScope commitFacts isValidRefName git commit discard ignore stashAll loadStashes
stashFiles restoreStash dropStash loadAuthor loadBranchRules loadPullPreview loadPushPreview pushPreviewed prForCommit
commitSessions commitDiff loadFleet removeWorktrees pruneWorktrees fleetOverlaps worktreeSessions agentPromptWorktree
loadActivity modelOptions modelSearch fetchModels setKey getKey copyDiagnostics showCrashReports updatesConfigured
checkForUpdate installUpdate revealPath openPath forgetRepository`.

Uses from others: `PrPage`, `IntentCard` (`../review`); `PermissionsEditor` (`../work`).

## What is shared (import from `../components`)

- Controls: `Button IconButton ConfirmButton TextField TextArea PromptField Select Checkbox Toggle SegmentedTabs UnderlineTabs FilterMenu SortHeader HoverLink`
- Marks: `Icon` (SF Symbol names) `Chip Pill Counter NavBadge TagChip Kbd Spinner PrIcon PrNumber BranchRef DiffStat Lines ThinBar DotMatrix Swatch Ago`
- Status: `JobStatusChip jobStatus prColor StatusPill AgentTag PostChip PostedIcons PostedChips PostedLink`
- Blocks: `Box LaneCard KpiTile StatLine ChartLegend StackedBars GroupRow IdentityHeader VisibilityPill HatchStrip DotField Banner EmptyState LaunchHoldBanner`
- Layout and overlays: `ResizeHandle useResizable Adaptive useElementWidth Popover Menu useContextMenu Sheet Floating FilterList PickerRow`
- People and models: `Avatar AgentAvatar useIdentity ModelIcon ModelLabel shortModel`
- Content: `Markdown InlineMarkdown DiffView FileList FilePath StatusBadge ReportFrame`

From `../lib`: `store` (`useSlice getSlice catalog`), `settings` (`useSetting`), `ui` (navigation, toasts, `run`, `copy`),
`hooks` (`useAsync useRun usePr useChat useRenderedDiff useNow useEscape`), `format` (`ago money dollars plural baseName dirName
initials personColor lane series tint fromReference`), `jobs`, `sections`, `events`.
