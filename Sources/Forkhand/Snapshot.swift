import SwiftUI
import AppKit
import ForkhandCore

/// Developer aid: `forkhand --snapshot <repo> <out.png> <width> <height> [history|stacks|owners]`
/// renders a view offscreen so layouts can be checked at any width without a window or screen access.
@MainActor
enum Snapshot {
    nonisolated(unsafe) static var active = false
    /// For snapshots of a pull request page: the tab to open on, and whether its Agent runs tab shows the new-chat page.
    static var prTab: PRTab?
    static var composing = false
    static var runTab: JobResultView.Tab?
    nonisolated(unsafe) static var owner: String?
    nonisolated(unsafe) static var file: String?
    nonisolated(unsafe) static var view = ""
    nonisolated(unsafe) static var file2: String?
    static func run(repo: URL, out: String, width: CGFloat, height: CGFloat, view: String) async {
        if let t = ProcessInfo.processInfo.environment["BG_THEME"].flatMap(AppTheme.init(rawValue:)) { Theme.current = t }
        active = true
        Snapshot.view = view
        if let r = view.range(of: "="), !view.hasPrefix("inbox-fleet") { file = String(view[r.upperBound...]) }
        if view.hasPrefix("owners-") { owner = String(view.dropFirst(7)) }
        if view.hasPrefix("activity-") { owner = String(view.dropFirst(9)).replacingOccurrences(of: "_", with: " ") }
        let state = AppState()
        await state.open(repo)
        if view.hasPrefix("history-selected"), let first = state.rows.first { await state.select(commit: first.id) }
        if view == "history-selected-pr", let first = state.rows.first {
            state.injectSamplePRs()
            if let pr = state.pullRequests.first { state.prCommits[pr.number] = [PRCommit(oid: first.id, headline: "x", body: "", authors: [], date: nil)] }
        }
        if view.hasPrefix("shell") {
            switch view {
            case "shell-activity": state.section = .activity; await state.loadActivity()
            case "shell-mission": state.section = .mission; state.injectSamplePRs(); await state.loadInbox(); missionData(state)
            case "shell-owners": state.section = .owners; state.injectSamplePRs()
            case "shell-stacks": state.section = .owners; state.injectSamplePRs()
            case "shell-changes", "shell-changes-commits": state.section = .changes; state.ahead = view == "shell-changes" ? 0 : 2
            case "shell-team", "shell-team-profile", "shell-team-record", "shell-team-new", "shell-team-narrow", "shell-team-templates", "shell-team-jobs", "shell-team-runs":
                injectGoals(state); injectTeam(state); state.section = .agents
                state.agentsTab = view == "shell-team-templates" ? "templates" : view == "shell-team-jobs" ? "jobs" : "team"
                if view == "shell-team-runs" { state.section = .jobs }
                if view == "shell-team-new" { state.teamDraft = AgentDraft(from: AgentTemplate.builtIn[4].agent(knownSkills: state.agentSkills), new: true, copy: true, keepName: true) }
            case "shell-tasks", "shell-tasks-thread", "shell-tasks-team", "shell-goals", "shell-goalroom":
                state.section = .pipeline; state.injectSamplePRs(); state.githubUser = "ann"; injectTasks(state)
                UserDefaults.standard.set(view == "shell-tasks" ? "mine" : "team", forKey: "pipelineScope")
                if view == "shell-tasks-thread" { state.openTaskID = state.heldTasks.first?.id }
                if view == "shell-goals" || view == "shell-goalroom" { injectGoals(state) }
                if view == "shell-goalroom" { state.focusedGoalID = state.goals.first { $0.plan != nil && $0.state != .awaitingApproval }?.id ?? state.goals.first?.id }
            case "shell-decide":
                state.section = .decide; state.injectSamplePRs(); state.githubUser = "ann"; injectTasks(state); injectGoals(state)
                var rs: [JobRun] = []
                for (i, cmds) in [["git status", "git fetch origin main"], ["git rev-parse HEAD", "grep -r token rs"], ["git diff --stat"]].enumerated() {
                    var r = JobRun(kind: .fixCI, prNumber: 101 + i, title: "Fix CI · #\(101 + i)"); r.status = .done
                    r.denials = cmds.map { PermissionDenial(tool: "Bash", command: $0) }; rs.append(r)
                }
                state.jobRuns = rs
            case "shell-review", "shell-review-full", "shell-review-tree":
                UserDefaults.standard.set(view == "shell-review-tree", forKey: "reviewFilesAsTree")
                state.section = .pipeline; state.injectSamplePRs(); injectReview(state)
                if view == "shell-review-full" || view == "shell-review-tree" { state.fullReview = FullReview(pr: 101, path: nil) } else { state.openPR(101) }
            case "shell-drawer", "shell-run", "shell-runs", "shell-newchat", "shell-session", "shell-full", "shell-pr": state.section = .pipeline; state.injectSamplePRs(); injectFeedback(state); var rr = JobRun(kind: .visualizePR, prNumber: 101, title: "Visualize PR · #101"); rr.status = .done; rr.costUSD = 0.12; rr.model = "cc.anthropic/sonnet-5-5"; rr.finishedAt = .now; rr.output = "<html><body>x</body></html>"; rr.posts = [.init(kind: "preview", url: nil)]
            rr.pr = PRSummary(number: 101, title: "refactor(router): read tenant visibility through a trait of buyer facts", author: "tin-chung-architect", head: "tin/tenant-book-facts", base: "main", additions: 167, deletions: 30, url: nil)
            rr.events = [JobEvent(kind: .tool, lane: nil, title: "Read", text: "a.rs")]
            var wr = JobRun(kind: .resolveFeedback, prNumber: 101, title: "Resolve feedback · #101"); wr.status = .done; wr.costUSD = 0.34; wr.model = "cc.anthropic/sonnet-5-5"; wr.finishedAt = .now
            wr.branch = "factory/feedback-101-dee24c"; wr.worktree = "/tmp/wt"; wr.base = "abc"; wr.pushTo = "tin/tenant-book-facts"; wr.pr = rr.pr
            wr.output = "**Fixed** the cap clamp in `schema.rs`.\n\n**Needs a person:** whether `read` should move down.\n\n---\n\n**Branch** `factory/feedback-101-dee24c`\n\n- `e483b93` fix: address review feedback\n\n4 files changed, 29 insertions(+), 11 deletions(-)"
            wr.events = [JobEvent(kind: .tool, lane: nil, title: "Read", text: "a.rs")]
            var wi = JobWorktree.Info(); wi.commits = ["e483b93aaaa fix: address review feedback"]; wi.dirty = [" M rs/ledger/src/schema.rs"]; wi.stat = "4 files changed, 29 insertions(+), 11 deletions(-)"
            state.worktreeInfo[wr.id] = wi
            state.prCommits[101] = [PRCommit(oid: "a1b2c3d4e5f6", headline: "feat(ledger): add tenant_id to the schema", body: "", authors: ["ann"], date: .now.addingTimeInterval(-7200)),
                                    PRCommit(oid: "e483b9337aaa", headline: "fix: address review feedback", body: "", authors: ["tin-chung-architect"], date: .now.addingTimeInterval(-600))]
            state.jobRuns = [rr, wr]
            state.openRun(wr.id)
            state.chats["pr:101"] = ChatThread(key: "pr:101", messages: [
                ChatMessage(role: .user, text: "What could break because of this?"),
                ChatMessage(role: .assistant, text: "The ledger schema change adds a **non-null column** without a default, so any writer still on the old version will fail on insert.\n\n- `rs/ledger/src/schema.rs:41` adds `tenant_id` as required\n- The migration doesn't backfill existing rows\n\nI did not check the batch importer.", costUSD: 0.06),
                ChatMessage(role: .user, text: "Is the importer affected?")])
            state.chatBusy["pr:101"] = "Grep \"insert_into\" in rs/"
            state.chats["run:\(rr.id)"] = ChatThread(key: "run:\(rr.id)", messages: [ChatMessage(role: .user, text: "Make it shorter"), ChatMessage(role: .assistant, text: "Visibility rules now read through a `BuyerFacts` trait, so tests can use plain data.", costUSD: 0.03)])
            state.openPR(101); state.openRun(rr.id, from: state.drawers[0].id); state.openPR(102); state.customJobs = [JobTemplates.starters[0], JobTemplates.starters[4]]
            if view == "shell-runs" || view == "shell-newchat" || view == "shell-session" {
                state.harnesses = Harness.detect(hasCommand: { ["claude", "codex", "opencode"].contains($0) }, hasApp: { ["Cursor", "Conductor"].contains($0) })
                var cr = JobRun(kind: .custom, prNumber: 101, title: "Why does the cap clamp differ from main?"); cr.status = .running; cr.task = "Why does the cap clamp differ from main?"
                cr.custom = CustomJobInfo(AppState.chatTemplate(message: cr.task!, onPR: true, worktree: true)); cr.agent = AgentChoice(source: .claude, model: "opus"); cr.pr = rr.pr
                cr.events = [JobEvent(kind: .tool, lane: nil, title: "Read", text: "rs/ledger/src/schema.rs")]
                var xr = JobRun(kind: .custom, prNumber: 101, title: "Tighten the cap clamp and add a test"); xr.status = .running; xr.task = xr.title; xr.pr = rr.pr
                xr.custom = CustomJobInfo(JobTemplate(id: AppState.handOffTemplateID, name: "Cursor", icon: "arrow.up.forward.app", instructions: xr.title, canEdit: true))
                xr.external = ExternalRun(tool: "cursor", dir: "/Users/me/.factory/worktrees/cursor-1a2b3c", style: .app, doneFile: nil, seen: 1)
                xr.branch = "factory/cursor-1a2b3c"; xr.worktree = xr.external?.dir; xr.base = "abc12345"; xr.pushTo = "tin/tenant-book-facts"
                xr.events = [JobEvent(kind: .started, lane: nil, title: "Cursor", text: "Opened on the folder. The task is on your clipboard: paste it into Cursor. This page updates when it commits."),
                             JobEvent(kind: .tool, lane: nil, title: "Commit", text: "e483b93 fix: clamp the cap after the floor")]
                state.worktreeInfo[xr.id] = wi
                state.jobRuns = [cr, wr, rr]
                if view == "shell-session" { state.jobRuns.insert(xr, at: 0); Snapshot.runTab = .session }
                Snapshot.prTab = .runs; Snapshot.composing = view == "shell-newchat"
                state.activeView = state.drawers.first { $0.kind == .pr(101) }?.id
            }
            if view == "shell-full" { state.fullRun = wr.id; state.fullRunTab = .result; state.activeView = nil }
            if view == "shell-pr" { state.activeView = state.drawers.first { $0.kind == .pr(102) }?.id }
            if view == "shell-run" {
                let k = "run:\(wr.id)"
                state.chats[k] = ChatThread(key: k, messages: [
                    ChatMessage(role: .user, text: "Should the clamp move before the floor?", at: .now.addingTimeInterval(-240)),
                    ChatMessage(role: .assistant, text: "Yes. The floor is applied after the clamp, so a cap below the floor is raised past it.", costUSD: 0.04, model: "cc.anthropic/sonnet-5-5",
                                steps: [JobEvent(kind: .thought, lane: nil, title: "Thinking", text: "The question is about ordering. I should read where the cap and the floor are applied."),
                                        JobEvent(kind: .tool, lane: nil, title: "Read", text: "rs/ledger/src/schema.rs"), JobEvent(kind: .tool, lane: nil, title: "Grep", text: "\"price_floor\" in rs/")]),
                    ChatMessage(role: .user, text: "Was thinking if we should add the flag to the organization that is for agent")])
                state.chatBusy[k] = "Writing…"
                var live = LiveReply()
                live.take(JobEvent(kind: .thought, lane: nil, title: "Thinking", text: "They want a marker on workspaces made by an agent payment."))
                live.take(JobEvent(kind: .tool, lane: nil, title: "Grep", text: "\"create_organization\" in rs/"))
                live.take(JobEvent(kind: .partial, lane: nil, title: "text", text: "A flag is reasonable. The workspace is already told apart by having **no member**, but that is"))
                state.chatLive[k] = live
            }
            if view == "shell-run" { state.activeView = state.drawers.first { $0.kind == .run(wr.id) }?.id }
            default: state.section = .history
            }
        }
        if view.hasPrefix("pull") { state.injectPullPreview(variant: view) }
        if view.hasPrefix("push") {
            state.injectPullPreview(variant: "pull")
            let p = state.pullPreview!
            state.pushPreview = PushPreview(branch: view == "push-first" ? "tin/agents-page" : "main", upstream: view == "push-first" ? nil : "origin/main", commits: Array(p.commits.prefix(3)), totalCommits: 3, files: 14, additions: 276, deletions: 41, behind: view == "push-behind" ? 4 : 0)
            state.pushPreviewLoaded = true; state.branchRules = ["main": 5]
        }
        if view.hasPrefix("activity") { await state.loadActivity() }
        if view == "agents" || view == "wtreal" { await state.loadFleet() }
        if view.hasPrefix("inbox") {
            await state.loadInbox()
            if view.hasPrefix("inbox-fleet") {
                await state.loadFleet()
                file = state.inboxItems.first(where: { $0.kind == .unpushedWork })?.id
            }
            if let id = file, id.hasPrefix("pr:"), let n = Int(id.dropFirst(3)) { await state.loadPRDetail(n) }
        }
        if view.hasPrefix("stacks") || view.hasPrefix("owners") || view == "missionfx" || view == "pipelinefx" || view == "reviewfx" { state.injectSamplePRs() }
        if view == "missionfx" || view == "reviewfx" { await state.loadInbox() }

        let content: AnyView = switch view {
        case "patterns": AnyView(PatternsGallery())
        case "modelpicker", "modelpicker-search", "modelpicker-fast": AnyView(modelPickerFixture(query: view == "modelpicker-search" ? "sonnet" : view == "modelpicker-fast" ? "anthropic fast" : ""))
        case "toolbar": AnyView(HStack(spacing: 18) {
            ToolbarSegment(icon: "folder", label: "Current repository", value: state.repoDisplayName) { _ in EmptyView() }
            ToolbarSegment(icon: "rectangle.stack", label: "Current worktree", value: state.worktreeName) { _ in EmptyView() }
            ToolbarSegment(icon: "arrow.triangle.branch", label: "Current branch", value: state.currentBranch ?? "Detached HEAD",
                           badge: ("#3496", Theme.warn)) { _ in EmptyView() }
            FetchButton()
        }.padding(14).frame(maxHeight: .infinity, alignment: .top))
        case "branches": AnyView(BranchPicker(dismiss: {}).frame(maxHeight: .infinity, alignment: .top))
        case "worktrees": AnyView(WorktreePicker(dismiss: {}).frame(maxHeight: .infinity, alignment: .top))
        case let v where v.hasPrefix("activity"): AnyView(ActivityView())
        case "agents": AnyView(AgentsView())
        case "wtpane": wtPaneView(state)
        case "intentfx": intentFixture()
        case "riskfx": riskFixture()
        case "postfx": postFixture()
        case "jobsfx", "jobsfx-new", "jobsfx-live": jobsFixture(state, selected: view == "jobsfx", live: view == "jobsfx-live")
        case "missionfx": missionFixture(state)
        case "jobscatalogfx", "jobscatalogfx-repo": jobsCatalogFixture(state, pr: view == "jobscatalogfx" ? 102 : nil)
        case "reviewfx": reviewFixture(state)
        case "jobeditorfx": jobEditorFixture(state)
        case "insightsfx": insightsFixture(state)
        case "readinessfx": readinessFixture(state)
        case "factoryfx": factoryFixture(state)
        case "wikifx": wikiFixture(state)
        case "pipelinefx": AnyView(PipelineView().environment(state))
        case "settingsfx": settingsFixture(state)
        case "inboxfx": inboxFixture(state)
        case "wtreal": wtRealView(state)
        case let v where v.hasPrefix("inbox"): AnyView(InboxView())
        case let v where v.hasPrefix("shell"): AnyView(RootView())
        case let v where v.hasPrefix("pull"): AnyView(PullPreviewView(dismiss: {}).environment(state))
        case let v where v.hasPrefix("push"): AnyView(PushPreviewView(dismiss: {}).environment(state))
        case "failure": failureView(worktreeCase: false)
        case "failure-wt": failureView(worktreeCase: true)
        case "stacks", "stacks-canvas": stacksFixture(state)
        case "viewsfx": viewsFixture(state)
        case "topbarfx": AnyView(TopBar(sidebarVisible: .constant(true)).environment(state).frame(maxHeight: .infinity, alignment: .top))
        case "owners", "owners-ann", "owners-cy": AnyView(PullRequestsView())
        case "pr-runs": prRunsFixture(state)
        default: AnyView(HistoryView())
        }
        let root = content
            .environment(state)
            .environment(\.colorScheme, Theme.current.isDark ? .dark : .light)
            .frame(width: width, height: height)
            .background(Theme.bg)
        let renderer = ImageRenderer(content: root)
        renderer.scale = 2
        if let img = renderer.nsImage, let tiff = img.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: out))
            print("wrote \(out)")
        } else { print("render failed") }
        exit(0)
    }
}

@MainActor
private func failureView(worktreeCase: Bool) -> AnyView {
    if worktreeCase {
        let msg = "git fetch failed (128): fatal: refusing to fetch into branch 'refs/heads/main' checked out at '/Users/me/Developer/liquid'"
        return AnyView(FailureSheet(failure: AppFailure(title: "Pull failed", message: msg, advice: GitAdviser.advise(msg)),
                                    currentPath: "/Users/me/Developer/liquid/.claude/worktrees/redesign",
                                    openWorktree: { _ in }, dismiss: {}))
    }
    let msg = """
    git pull --ff-only failed (128): warning: fetch updated the current branch head.
    fast-forwarding your working tree from
    commit 0cd373a5b317cf253356bd1680e43056e085ab1f.
    fatal: Cannot fast-forward your working tree.
    After making sure that you saved anything precious from
    $ git diff 0cd373a5b317cf253356bd1680e43056e085ab1f
    output, run
    $ git reset --hard
    to recover.
    """
    return AnyView(FailureSheet(failure: AppFailure(title: "Pull failed", message: msg, advice: GitAdviser.advise(msg)),
                                openWorktree: { _ in }, dismiss: {}))
}

extension AppState {
    /// Fixture for snapshots only.
    func injectSamplePRs() {
        localWork = ["ledger-schema": LocalWork(branch: "ledger-schema", path: "/Users/me/w/ledger-schema", uncommitted: 3, unpushed: 2), "ledger-export": LocalWork(branch: "ledger-export", unpushed: 1)]
        let p = { (n: Int, h: String, b: String, a: String, d: Bool, r: PullRequest.Review, c: PullRequest.Checks, rv: [String]) in
            PullRequest(number: n, title: "Sample change \(n): \(h)", head: h, base: b, author: a, isDraft: d,
                        review: r, checks: c, reviewers: rv, additions: n * 7, deletions: n * 2,
                        updatedAt: Date.now.addingTimeInterval(-Double(n) * 5400))
        }
        pullRequests = [
            p(101, "ledger-schema", "main", "ann", false, .approved, .passing, ["bob"]),
            p(102, "ledger-writer", "ledger-schema", "ann", false, .required, .pending, ["bob", "cy"]),
            p(103, "ledger-ui", "ledger-writer", "bob", true, .none, .none, []),
            p(104, "ledger-export", "ledger-writer", "cy", false, .changesRequested, .failing, ["ann"]),
            p(110, "fix-typo", "main", "cy", false, .approved, .passing, []),
        ]
        stacks = StackDetector.stacks(from: pullRequests)
        prError = nil
    }
}


extension AppState {
    /// Fixtures for snapshots only.
    func injectPullPreview(variant: String) {
        func c(_ n: String, _ s: String, _ mins: Double, _ f: Int, _ a: Int, _ d: Int) -> CommitStat {
            CommitStat(hash: UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(), name: n, email: "x@x",
                       date: Date.now.addingTimeInterval(-mins * 60), additions: a, deletions: d, files: f,
                       keptAdditions: a, keptDeletions: d, keptFiles: f, subject: s)
        }
        let commits = variant == "pull-uptodate" ? [] : [
            c("tin-chung-architect", "Show the CLI commands in two columns with tabbed code windows", 8, 6, 214, 31),
            c("Loc Nguyen", "Preserve provider evidence review notes", 22, 2, 40, 3),
            c("kevin-jasiecki-architect", "fix(db): name the Atlas environment arc in every caller (#3493)", 95, 11, 120, 96),
            c("app/dependabot", "chore(harnesses): bump the vercel-ai group across 1 directory with 2 updates", 240, 1, 8, 8),
        ]
        pullPreview = PullPreview(
            upstream: "origin/main", commits: commits, totalCommits: variant == "pull-many" ? 134 : commits.count,
            files: 20, additions: 382, deletions: 138,
            ahead: variant == "pull-diverged" ? 2 : 0,
            conflictingFiles: variant == "pull-blocked" ? ["rs/cli/src/commands/collections.rs", "docs/openapi.json"] : [])
        pullPreviewLoaded = true
        if variant == "pull-checking" { pullPreviewChecking = true }
    }
}


@MainActor
private func wtPaneView(_ state: AppState) -> AnyView {
    let e = FleetEntry(path: "/Users/me/inferx/.claude/worktrees/arc3482", name: "arc3482", branch: "claude/arc3482", head: "abc",
                       isMain: false, isLocked: false, isPrunable: false, dirtyFiles: ["rs/cli/src/main.rs", "docs/plan.md"], ahead: 44, behind: 120,
                       isMerged: false, prLanded: nil, lastCommit: .now, lastSubject: "Show the plan in two columns",
                       lastActivity: .now.addingTimeInterval(-3600), changedFiles: [], agent: .claude, assistedBy: nil, model: nil,
                       unpushed: 44, upstreamGone: false)
    state.fleet = [e]
    state.githubUser = "me"
    let item = InboxItem(id: "wt:" + e.path, kind: .unpushedWork, title: e.name, detail: "44 commits exist only on this machine",
                         pr: nil, worktreePath: e.path, worktreeName: e.name, date: e.lastActivity)
    return AnyView(WorktreeDetailPane(item: item, onDismiss: {}).environment(state).frame(width: 700, height: 420))
}


@MainActor
private func inboxFixture(_ state: AppState) -> AnyView {
    func e(_ n: String, unpushed: Int, dirty: [String] = []) -> FleetEntry {
        FleetEntry(path: "/Users/me/inferx/.claude/worktrees/\(n)", name: n, branch: "claude/\(n)", head: "abc", isMain: false, isLocked: false,
                   isPrunable: false, dirtyFiles: dirty, ahead: unpushed, behind: 10, isMerged: false, prLanded: nil, lastCommit: .now,
                   lastSubject: "Show the plan in two columns", lastActivity: .now.addingTimeInterval(-3600), changedFiles: [],
                   agent: .claude, assistedBy: nil, model: nil, unpushed: unpushed, upstreamGone: false)
    }
    state.fleet = [e("arc3482", unpushed: 44, dirty: ["a.rs"]), e("router-pool-size", unpushed: 3), e("resolve-pr-conflicts", unpushed: 70)]
    state.githubUser = "me"
    state.fleetBase = "origin/main"
    Snapshot.file = "wt:/Users/me/inferx/.claude/worktrees/arc3482"
    return AnyView(InboxView().environment(state).frame(width: 1100, height: 520))
}


@MainActor
private func wtRealView(_ state: AppState) -> AnyView {
    state.githubUser = state.githubUser ?? "me"
    guard let item = state.inboxItems.first(where: { $0.kind == .unpushedWork || $0.kind == .idleChanges }) else {
        return AnyView(Text("NO WORKTREE ITEMS (fleet=\(state.fleet.count))").foregroundStyle(.white))
    }
    return AnyView(WorktreeDetailPane(item: item, onDismiss: {}).environment(state).frame(width: 700, height: 420))
}


@MainActor
private func intentFixture() -> AnyView {
    var a = AgentSession(id: "s1", path: "/t/s1.jsonl", start: .now.addingTimeInterval(-5400), end: .now.addingTimeInterval(-600))
    a.title = "Send the cap in the dispatch body"
    a.goal = "Add the per-request cap to the dispatch body so the node enforces it, and update the order service tests."
    a.outcome = "Done. The cap is now sent as max_spend in the dispatch body and the node rejects requests above it. I added two tests in order/tests/dispatch.rs; all 14 pass. I did not touch the billing path."
    a.models = ["claude-opus-5-5"]; a.userTurns = 3; a.assistantTurns = 41
    a.toolCounts = ["Bash": 22, "Edit": 9, "Read": 15]
    a.filesEdited = ["rs/order/src/dispatch.rs", "rs/order/tests/dispatch.rs", "rs/node/src/limits.rs"]
    a.tests = TestSummary(runs: 3, failedRuns: 1, lastResult: .passed, lastCommand: "cargo test -p order", lastAt: .now.addingTimeInterval(-900))
    a.tokens = TokenUsage(input: 120_000, output: 38_000, cacheRead: 2_400_000, cacheWrite: 90_000)
    var b = a; b.id = "s2"; b.title = "Fix flaky dispatch test"; b.end = .now.addingTimeInterval(-86_400)
    let files = ["rs/order/src/dispatch.rs", "rs/order/tests/dispatch.rs", "rs/order/src/billing.rs", "Cargo.lock"]
    return AnyView(VStack(spacing: 16) {
        IntentCard(sessions: [a, b], loading: false, prFiles: files)
        IntentCard(sessions: [], loading: false, prFiles: files)
        IntentCard(sessions: [a], loading: false, approximate: true)
    }.padding(16).frame(width: 640))
}


@MainActor
private func riskFixture() -> AnyView {
    func f(_ p: String, _ a: Int, _ d: Int = 0) -> PRFileStat { PRFileStat(path: p, additions: a, deletions: d) }
    var h = FileHistory(); h.fixes["rs/order/src/dispatch.rs"] = 3
    let big = PRRiskScorer.score(.init(files: [f("rs/order/src/dispatch.rs", 220, 40), f("db/migrations/0042_caps.sql", 12), f("rs/node/src/limits.rs", 90, 10), f("web/app/page.tsx", 60, 20)],
                                       history: h, checks: .failing, isAgentAuthored: true))
    let small = PRRiskScorer.score(.init(files: [f("rs/order/src/a.rs", 20, 5), f("rs/order/tests/a.rs", 15)], history: FileHistory(), checks: .passing))
    let docs = PRRiskScorer.score(.init(files: [f("docs/plan.md", 30)], history: FileHistory(), checks: .passing))
    let st = AppState()
    var v = AgentVerdict(tier: "high", summary: "Adds a per-request spend cap to the dispatch body and enforces it in the node. Behaviour changes for any caller that omits the cap.", behaviourChange: true,
                         findings: [.init(title: "Cap skipped on the retry path", detail: "retry_dispatch builds the body without max_spend, so retried requests are uncapped.", file: "rs/order/src/dispatch.rs", severity: "high"),
                                    .init(title: "Migration adds a NOT NULL column", detail: "Existing rows have no value; the backfill is in a later PR.", file: "db/migrations/0042_caps.sql", severity: "medium")],
                         affected: ["rs/node/src/limits.rs", "rs/router/src/quote.rs (calls dispatch)", "web/app/billing/page.tsx"])
    v.model = "claude-sonnet-5-5"; v.costUSD = 0.31; v.truncated = false
    st.prRisks[1] = big?.withAgent(v); st.prRisks[2] = small; st.agentSpend = 0.31
    return AnyView(VStack(alignment: .leading, spacing: 16) {
        HStack(spacing: 30) { RiskLabel(risk: st.prRisks[1]); RiskLabel(risk: big); RiskLabel(risk: small); RiskLabel(risk: docs); RiskLabel(risk: nil, scanning: false) }
        RiskCard(number: 1)
        RiskCard(number: 2)
    }.padding(16).frame(width: 640).environment(st))
}


@MainActor
private func settingsFixture(_ state: AppState) -> AnyView {
    state.scanKind = .endpoint
    state.availableModels = [ModelInfo(id: "liquid.auto", modality: "text", contextLength: 2_000_000, isRouter: true),
                             ModelInfo(id: "liquid.free", modality: "text", contextLength: 2_000_000, isRouter: true),
                             ModelInfo(id: "claude-sonnet-4-5", modality: "text", contextLength: 200000, creator: "Anthropic", providers: 1, regions: ["us"], outputPrice: 15.01, supportsTools: true),
                             ModelInfo(id: "deepseek-v4.1-flash", modality: "text", contextLength: 1_048_576, creator: "DeepSeek", providers: 7, regions: ["global", "us"], outputPrice: 0.011, supportsTools: true),
                             ModelInfo(id: "tiny-chat", modality: "text", contextLength: 32000, creator: "Acme", providers: 2, regions: ["eu"], outputPrice: 0.4, supportsTools: false),
                             ModelInfo(id: "qwen3-coder", modality: "text", contextLength: 262144, creator: "Alibaba", providers: 4, regions: ["us", "eu"], outputPrice: 1.2, supportsTools: true)]
    state.modelsFetchedAt = .now.addingTimeInterval(-90)
    state.scanModel = "claude-sonnet-4-5"
    return AnyView(SettingsView().environment(state).frame(width: 900, height: 1250))
}


/// Twenty-odd PRs with believable file lists: two stacks, a few loners, and overlaps of every severity.
@MainActor
private func stacksFixture(_ state: AppState) -> AnyView {
    func pr(_ n: Int, _ head: String, base: String = "main", draft: Bool = false, review: PullRequest.Review = .required, checks: PullRequest.Checks = .passing, add: Int, del: Int, author: String) -> PullRequest {
        PullRequest(number: n, title: "feat: \(head.replacingOccurrences(of: "-", with: " "))", head: head, base: base, author: author, isDraft: draft, review: review, checks: checks,
                    url: URL(string: "https://github.com/o/r/pull/\(n)"), additions: add, deletions: del, updatedAt: .now.addingTimeInterval(-Double(n) * 3000))
    }
    func f(_ p: String, _ a: Int, _ d: Int = 0) -> PRFileStat { PRFileStat(path: p, additions: a, deletions: d) }
    let prs = [
        pr(3295, "auto-v9-class-facts", draft: true, add: 6378, del: 882, author: "ababkin"),
        pr(3296, "auto-v9-direct-profiles", base: "auto-v9-class-facts", draft: true, add: 7248, del: 140, author: "ababkin"),
        pr(3305, "auto-v9-contender-target", base: "auto-v9-direct-profiles", draft: true, add: 2997, del: 100, author: "ababkin"),
        pr(3306, "auto-v9-constants", base: "auto-v9-contender-target", draft: true, add: 1760, del: 24, author: "ababkin"),
        pr(3307, "auto-v9-band", base: "auto-v9-constants", draft: true, add: 2839, del: 72, author: "ababkin"),
        pr(2570, "org-key-budget-gui", review: .approved, add: 202, del: 51, author: "tin"),
        pr(2571, "org-rate-limit", base: "org-key-budget-gui", add: 292, del: 8, author: "tin"),
        pr(2573, "org-rate-limit-gui", base: "org-rate-limit", add: 92, del: 15, author: "tin"),
        pr(3243, "mcp-request-log", add: 640, del: 12, author: "alex"),
        pr(3244, "buyer-reports", add: 707, del: 0, author: "alex"),
        pr(3396, "move-mcp-server", checks: .failing, add: 287, del: 113, author: "tin"),
        pr(3401, "model-market-gaps", add: 120, del: 30, author: "chung"),
        pr(3425, "probe-discounts", add: 88, del: 4, author: "chung"),
        pr(3454, "refused-buyer-range", add: 1351, del: 114, author: "alex"),
        pr(3471, "provider-cap", review: .approved, add: 97, del: 19, author: "tin"),
        pr(3473, "book-protocol", add: 446, del: 5, author: "tin"),
        pr(3499, "router-feed", add: 506, del: 163, author: "ababkin"),
        pr(3380, "bump-openai", add: 5, del: 5, author: "bot"),
    ]
    let files: [Int: [PRFileStat]] = [
        3295: [f("rs/auto/src/facts.rs", 400, 40), f("rs/auto/src/lib.rs", 30), f("db/migrations/0188_class_facts.sql", 60)],
        3296: [f("rs/auto/src/profiles.rs", 500), f("rs/auto/src/lib.rs", 20, 4)],
        3305: [f("rs/auto/src/contender.rs", 300), f("rs/auto/src/lib.rs", 9)],
        3306: [f("rs/auto/src/constants.rs", 90)], 3307: [f("rs/auto/src/band.rs", 240), f("rs/router/src/quote.rs", 60, 8)],
        2570: [f("web/app/orgs/budget.tsx", 120, 30)], 2571: [f("rs/router/src/limits.rs", 160, 4), f("web/app/orgs/budget.tsx", 20)],
        2573: [f("web/app/orgs/rate.tsx", 70)],
        3243: [f("rs/mcp/src/log.rs", 400), f("rs/router/src/quote.rs", 30, 2), f("rs/router/src/limits.rs", 12)],
        3244: [f("rs/analytics/src/buyers.rs", 600), f("rs/router/src/quote.rs", 15)],
        3396: [f("rs/mcp/src/server.rs", 200, 100), f("rs/mcp/src/log.rs", 20, 6), f("Cargo.lock", 80, 70)],
        3401: [f("web/app/models/gaps.tsx", 100, 20)], 3425: [f("rs/probe/src/discount.rs", 70)],
        3454: [f("rs/router/src/quote.rs", 900, 90), f("rs/router/src/limits.rs", 200, 10), f("rs/router/src/refuse.rs", 140), f("Cargo.lock", 20, 10)],
        3471: [f("rs/router/src/quote.rs", 60, 10), f("rs/node/src/limits.rs", 30)],
        3473: [f("rs/book/src/lib.rs", 300), f("Cargo.lock", 40, 2)], 3499: [f("rs/router/src/feed.rs", 400, 100), f("rs/router/src/quote.rs", 300, 100)],
        3380: [f("Cargo.lock", 5, 5)],
    ]
    state.pullRequests = prs
    state.stacks = StackDetector.stacks(from: prs)
    state.conflicts = ConflictRadar.compute(prs: prs, files: files)
    for p in prs {
        state.prRisks[p.number] = PRRiskScorer.score(.init(files: files[p.number] ?? [], history: FileHistory(), checks: p.checks, mergeable: .mergeable, isDraft: p.isDraft))
    }
    let verified = state.conflicts.first { $0.involves(3471) && $0.involves(3454) }
    if let v = verified { state.conflictChecks[v.id] = ConflictCheck(outcome: .conflicts(["rs/router/src/quote.rs"])) }
    return AnyView(PullRequestsView().environment(state))
}


@MainActor
private func postFixture() -> AnyView {
    func f(_ p: String, _ a: Int, _ d: Int = 0) -> PRFileStat { PRFileStat(path: p, additions: a, deletions: d) }
    var v = AgentVerdict(tier: "high", summary: "Adds a ClickHouse table and records one row per MCP request through a batched queue in the router.", behaviourChange: true,
                         findings: [.init(title: "Boot now needs the analytics table", detail: "McpUsage::spawn runs when the persistence state is built; the table is added in db/clickhouse/1.sql.", file: "db/clickhouse/1.sql", severity: "medium"),
                                    .init(title: "User agent stored for 180 days", detail: "Client-controlled free text; retention is a privacy decision for a person.", file: "rs/router-gateway/src/mcp/usage.rs", severity: "low")],
                         affected: ["rs/router-gateway/src/mcp/mod.rs", "db/clickhouse/1.sql"])
    v.model = "cc.anthropic/sonnet-5-5"
    let risk = PRRiskScorer.score(.init(files: [f("rs/router-gateway/src/mcp/mod.rs", 300, 10), f("db/clickhouse/1.sql", 20)], history: FileHistory(), checks: .passing))!.withAgent(v)
    return AnyView(PostReviewSheet(number: 3243, risk: risk, verdict: v).environment(AppState()).background(Theme.panel))
}


@MainActor
private func jobsFixture(_ state: AppState, selected: Bool, live: Bool = false) -> AnyView {
    var review = JobRun(kind: .reviewPR, prNumber: 3243, title: "Review PR · #3243")
    review.status = .done; review.costUSD = 0.62; review.model = "sonnet-5-5"; review.finishedAt = .now
    review.posts = [.init(kind: "comment", url: nil, at: .now.addingTimeInterval(-300))]
    review.output = """
    ## Standards

    **Hard breaches**
    - `rs/router-gateway/src/mcp/mod.rs`: handler reads `Extension<TenantContext>` but CONTRIBUTING.md requires an explicit `authorize` layer (rule: "every MCP route is layered").

    **Judgement calls**
    - Possible *Shotgun Surgery*: the new table touches `db/clickhouse/1.sql`, `usage.rs` and `batch_queue.rs` for one concept.
    - Possible *Primitive Obsession*: the user agent is a bare `String` with a length rule applied at the call site.

    ## Spec

    - **Missing:** the issue asks for a 30-day retention default; the diff sets 180 days.
    - **Scope creep:** a new `BatchQueue` failure counter nobody asked for.
    - **Looks wrong:** job id capture uses a task-local set; a call that spawns work outside the scope records no job id.
    """
    review.pr = PRSummary(number: 3243, title: "feat(mcp): record each MCP request in analytics.mcp_requests", author: "alex-babkin-architect", head: "ababkin/mcp-requests", base: "main", additions: 420, deletions: 13, url: "https://github.com/o/r/pull/3243")
    var viz = JobRun(kind: .visualizePR, prNumber: 3243, title: "Visualize PR · #3243")
    viz.pr = review.pr; viz.status = .done; viz.costUSD = 0.88; viz.startedAt = .now.addingTimeInterval(-3600)
    var arch = JobRun(kind: .improveArchitecture, prNumber: nil, title: "Improve codebase architecture · inferx"); arch.status = .running; arch.startedAt = .now.addingTimeInterval(-90)
    var bad = JobRun(kind: .writeDescription, prNumber: 3244, title: "Write PR description · #3244")
    bad.pr = PRSummary(number: 3244, title: "feat(analytics): report the buyers that left after a refusal and that came back", author: "alex-babkin-architect", head: "ababkin/buyer-reports", base: "main", additions: 707, deletions: 0, url: nil); bad.status = .failed; bad.error = "The scanner couldn't authenticate."; bad.startedAt = .now.addingTimeInterval(-7200)
    if live {
        func e(_ k: JobEvent.Kind, _ lane: String?, _ title: String, _ text: String, err: Bool = false, chars: Int = 0, ago: Double) -> JobEvent {
            JobEvent(kind: k, lane: lane, title: title, text: text, isError: err, characters: chars, at: .now.addingTimeInterval(-ago))
        }
        var running = JobRun(kind: .reviewPR, prNumber: 3473, title: "Review PR · #3473"); running.startedAt = .now.addingTimeInterval(-84)
        running.events = [
            e(.started, "Standards", "Agent", "Started · cc.anthropic/sonnet-5-5", ago: 83), e(.started, "Spec", "Agent", "Started · cc.anthropic/sonnet-5-5", ago: 83),
            e(.said, "Standards", "Agent", "I'll look for the repository's documented standards first, then check the diff against them.", ago: 80),
            e(.tool, "Standards", "Glob", "**/{CONTRIBUTING,CLAUDE,AGENTS,CODING_STANDARDS}.md", ago: 79),
            e(.toolResult, "Standards", "Result", "CLAUDE.md\nAGENTS.md\ndocs/CONTRIBUTING.md", chars: 0, ago: 78),
            e(.tool, "Spec", "Read", "docs/plans/book-protocol/README.md", ago: 70),
            e(.toolResult, "Spec", "Result", "# Book protocol\n\nThe book defines a version byte and a mirror of every order…", ago: 69),
            e(.tool, "Standards", "Read", "CLAUDE.md", ago: 60),
            e(.toolResult, "Standards", "Result", "Every route is layered with `authorize`.\nNever edit generated files.", ago: 59),
            e(.tool, "Standards", "Grep", "\"Extension<TenantContext>\" in rs/", ago: 40),
            e(.toolResult, "Standards", "Result", "rs/router-gateway/src/mcp/mod.rs:114:    Extension(who): Extension<TenantContext>,", ago: 39),
            e(.said, "Spec", "Agent", "The issue asks for a 30-day default. The diff sets `retention_days: 180`, so that requirement looks **wrong**. Checking the migration next.", ago: 30),
            e(.tool, "Spec", "Bash", "git diff main...HEAD -- db/clickhouse/1.sql", ago: 20),
            e(.toolResult, "Spec", "Result", "grep: unrecognised option\npermission denied: Bash(git diff:*) is allowed, this command is not", err: true, ago: 19),
            e(.tool, "Standards", "Grep", "\"hot path\" in docs/", ago: 8),
        ]
        state.jobRuns = [running, arch, review, viz, bad]
        state.selectedJobID = running.id
        state.scanKind = .claude
        return AnyView(JobsView().environment(state).frame(width: 1250, height: 760))
    }
    state.jobRuns = [arch, review, viz, bad]
    state.selectedJobID = selected ? review.id : nil
    state.scanKind = .claude
    return AnyView(JobsView().environment(state).frame(width: 1250, height: 760))
}


@MainActor private func missionFixture(_ state: AppState) -> AnyView {
    missionData(state)
    return AnyView(MissionControlView().environment(state).frame(maxHeight: .infinity, alignment: .top))
}

@MainActor func missionData(_ state: AppState) {
    func run(_ k: JobKind, _ n: Int, _ cost: Double?, _ st: JobRun.Status, ago: Double) -> JobRun {
        var r = JobRun(kind: k, prNumber: n, title: "\(k.title) · #\(n)")
        r.status = st; r.costUSD = cost; r.startedAt = .now.addingTimeInterval(-ago); if st != .running { r.finishedAt = .now }
        if st == .running { r.events = [JobEvent(kind: .tool, lane: nil, title: "Read", text: "rs/router-gateway/src/mcp/mod.rs")] }
        return r
    }
    func past(_ k: JobKind, _ n: Int, _ cost: Double, hours: Double, minutes: Double, failed: Bool = false, posted: Bool = false) -> JobRun {
        var r = JobRun(kind: k, prNumber: n, title: "\(k.title) · #\(n)")
        r.status = failed ? .failed : .done; r.costUSD = cost; r.startedAt = .now.addingTimeInterval(-hours * 3600); r.finishedAt = r.startedAt.addingTimeInterval(minutes * 60)
        r.model = "cc.anthropic/sonnet-5-5"; if failed { r.error = "The checks still fail after the fix." }
        if posted { r.posts = [.init(kind: "preview", url: nil)] }
        return r
    }
    var live = run(.reviewPR, 3243, nil, .running, ago: 140); live.model = "cc.anthropic/sonnet-5-5"
    state.jobRuns = [live, past(.riskScan, 3251, 0.11, hours: 0.3, minutes: 3), past(.visualizePR, 3243, 0.48, hours: 0.7, minutes: 5, posted: true),
                     past(.reviewPR, 3240, 0.62, hours: 0.72, minutes: 8, posted: true), past(.riskScan, 3236, 0.09, hours: 2, minutes: 3),
                     past(.fixCI, 3236, 0.31, hours: 6, minutes: 14, failed: true), past(.riskScan, 3230, 0.1, hours: 14.1, minutes: 3), past(.riskScan, 3229, 0.1, hours: 14.1, minutes: 4),
                     past(.reviewPR, 3229, 0.4, hours: 14.0, minutes: 9), past(.visualizePR, 3230, 0.3, hours: 21, minutes: 6, posted: true)]
    // Three months of history by several agents, so the activity chart has something to stack.
    let hands = ["researcher", "engineer", "qa", "staff", "ci-fixer", "security-scanner", "product-marketer"]
    for d in 1..<88 where d % 11 != 0 {
        for k in 0..<((d * 7) % 5 + (d % 9 == 0 ? 6 : 1)) {
            var r = past(.reviewPR, 3000 + d, 0.2, hours: Double(d) * 24 - Double(k), minutes: 4)
            r.by = hands[(d + k * 3) % hands.count]
            state.jobRuns.append(r)
        }
    }
}


@MainActor private func sampleRuns() -> [JobRun] {
    func run(_ k: JobKind, _ st: JobRun.Status, _ cost: Double, days: Double, posted: Bool = false) -> JobRun {
        var r = JobRun(kind: k, prNumber: 3243, title: "\(k.title) · #3243"); r.status = st; r.costUSD = cost
        r.startedAt = .now.addingTimeInterval(-days * 86_400); r.finishedAt = r.startedAt.addingTimeInterval(80)
        if posted { r.posts = [.init(kind: "comment", url: nil)] }
        return r
    }
    var out: [JobRun] = []
    for d in stride(from: 1.0, through: 27.0, by: 2.0) {
        out.append(run(.reviewPR, d.truncatingRemainder(dividingBy: 5) == 0 ? .failed : .done, 0.6, days: d, posted: d.truncatingRemainder(dividingBy: 3) == 0))
        out.append(run(.visualizePR, .done, 0.4, days: d + 0.3))
        if d < 9 { out.append(run(.riskScan, .done, 0.1, days: d + 0.1)) }
    }
    out.append(run(.fixCI, .failed, 0.9, days: 2)); out.append(run(.fixCI, .failed, 0.8, days: 3)); out.append(run(.fixCI, .done, 1.1, days: 4))
    return out
}

@MainActor private func insightsFixture(_ state: AppState) -> AnyView {
    state.jobRuns = sampleRuns()
    return AnyView(InsightsView().environment(state).frame(maxHeight: .infinity, alignment: .top))
}

@MainActor private func readinessFixture(_ state: AppState) -> AnyView {
    if let u = state.repo?.url { state.readiness = Readiness.scan(u) }
    state.readinessHistory = (0..<6).map { .init(date: .now.addingTimeInterval(Double($0 - 6) * 86_400 * 20), level: min(3, 1 + $0 / 2)) }
    return AnyView(ReadinessView().environment(state).frame(maxHeight: .infinity, alignment: .top))
}

@MainActor private func factoryFixture(_ state: AppState) -> AnyView {
    for f in FactoryConfig.files { state.factoryFiles[f] = FactoryConfig.starter(f) }
    state.factoryHasBudgets = true
    state.factoryHistory = ["e41a7c0|Lower the review budget to $1.50|Tin|2 days ago", "92bd310|Add the spec agent|Tin|1 week ago"]
    return AnyView(FactoryView().environment(state).frame(maxHeight: .infinity, alignment: .top))
}

@MainActor private func wikiFixture(_ state: AppState) -> AnyView {
    var r = JobRun(kind: .wiki, prNumber: nil, title: "Wiki"); r.status = .done; r.finishedAt = .now.addingTimeInterval(-720)
    r.output = WikiPages.encode([
        WikiPage(group: "", title: "Architecture", body: "inferx is a layered system. The **router** accepts a buyer's request, the **matching registry** picks an offer, and a provider node runs it.\n\n- `rs/router-gateway/src/mcp` accepts requests\n- `rs/matching/registry.rs` picks the offer\n- `rs/provider-protocol` talks to nodes"),
        WikiPage(group: "", title: "Getting started", body: "Run `cargo build` then `cargo test -p router-gateway`."),
        WikiPage(group: "", title: "Glossary", body: "**Award**: the offer chosen for a request."),
        WikiPage(group: "Packages", title: "router-gateway", body: "Accepts requests and checks admission."),
        WikiPage(group: "Packages", title: "matching", body: "Holds the book and picks offers."),
        WikiPage(group: "How to contribute", title: "Testing", body: "Tests live next to the code."),
    ])
    state.jobRuns = [r]
    return AnyView(WikiView().environment(state).frame(maxHeight: .infinity, alignment: .top))
}


@MainActor private func jobEditorFixture(_ state: AppState) -> AnyView {
    state.customJobs = [JobTemplates.starters[0], JobTemplates.starters[1], JobTemplates.starters[4]]
    return AnyView(JobEditorSheet().environment(state))
}


/// A pull request with several files and real diffs, for the file list and diff views.
@MainActor private func injectReview(_ state: AppState) {
    let names = ["rs/book-service/src/session/sessions.rs", "rs/book-service/Cargo.toml", "rs/book-service/src/session/connection.rs", "rs/book-service/src/main.rs", "rs/book-service/tests/it/support.rs", "docs/plans/book.md", "rs/router-gateway/src/state/offers.rs", "rs/router-gateway/src/state/takeover.rs", "README.md"]
    let files = names.enumerated().map { PRFileStat(path: $1, additions: [523, 14, 406, 75, 354, 12, 99, 3, 28][$0], deletions: [0, 1, 0, 18, 0, 3, 9, 8, 0][$0]) }
    state.prDetails[101] = PRDetail(number: 101, title: "x", body: "", head: "ledger-schema", base: "main", url: nil, files: files)
    func patch(_ path: String) -> String {
        "diff --git a/\(path) b/\(path)\n--- a/\(path)\n+++ b/\(path)\n@@ -10,7 +10,8 @@ impl Sessions {\n     fn open(&self, id: Id) -> Result<Session> {\n-        let conn = self.pool.get(id)?;\n+        let conn = self.pool.get_or_connect(id)?;\n+        conn.set_timeout(self.timeout);\n         Ok(Session::new(conn))\n     }\n \n     fn close(&self, id: Id) {\n"
    }
    state.prPatches[101] = names.map { DiffParser.parse(patch($0)).first.map { FileDiff(path: $0.path.isEmpty ? "" : $0.path, additions: $0.additions, deletions: $0.deletions, text: $0.text) } }.compactMap { $0 }.enumerated().map { FileDiff(path: names[$0.offset], additions: $0.element.additions, deletions: $0.element.deletions, text: $0.element.text) }
}


@MainActor private func injectFeedback(_ state: AppState) {
    let json = #"""
    {"data":{"repository":{"pullRequest":{"reviewDecision":"CHANGES_REQUESTED",
     "reviewRequests":{"nodes":[{"requestedReviewer":{"login":"zed"}}]},
     "latestOpinionatedReviews":{"nodes":[{"author":{"login":"amy"},"state":"APPROVED","body":"","submittedAt":"2026-11-20T10:00:00Z","url":"https://github.com/o/r/pull/1"},
        {"author":{"login":"bob"},"state":"CHANGES_REQUESTED","body":"The cap is computed before the floor, so it can exceed what the agent paid.","submittedAt":"2026-11-20T11:00:00Z","url":"https://github.com/o/r/pull/1"}]},
     "reviewThreads":{"nodes":[
      {"id":"T1","isResolved":false,"isOutdated":false,"path":"rs/ledger/src/schema.rs","line":41,"comments":{"nodes":[{"author":{"login":"bob"},"body":"This adds tenant_id as required, but the migration doesn't backfill existing rows. Old writers will fail on insert.","createdAt":"2026-11-20T11:00:00Z","url":"https://github.com/o/r/pull/1#d1","diffHunk":"@@ -1 +1 @@\n-a\n+b"},{"author":{"login":"ann"},"body":"Good catch, I'll add a default.","createdAt":"2026-11-20T11:05:00Z","url":null,"diffHunk":""}]}},
      {"id":"T2","isResolved":false,"isOutdated":true,"path":"rs/ledger/src/writer.rs","line":8,"comments":{"nodes":[{"author":{"login":"zed"},"body":"Rename this to match the trait.","createdAt":"2026-11-20T11:30:00Z","url":"https://github.com/o/r/pull/1#d2","diffHunk":""}]}},
      {"id":"T3","isResolved":true,"isOutdated":false,"path":"rs/ledger/src/lib.rs","line":3,"comments":{"nodes":[{"author":{"login":"bob"},"body":"Nit.","createdAt":"2026-11-19T11:00:00Z","url":"https://github.com/o/r/pull/1#d3","diffHunk":""}]}}]},
     "comments":{"nodes":[]}}}}}
    """#
    if let f = PRFeedback.parse(Data(json.utf8)) {
        for n in [101, 102] { state.feedback[n] = f; state.feedbackSummaries[n] = f.summary }
    }
}


@MainActor private func injectTasks(_ state: AppState) {
    var fix = FactoryTask(title: "Resolve feedback · #101", job: "resolveFeedback", prNumber: 101, brief: .init(what: "Address bob's two open threads."))
    var review = FactoryTask(title: "Review PR · #101", job: "reviewPR", prNumber: 101, brief: .init(what: "Review again once the feedback is addressed."), needs: [fix.id])
    var ask = FactoryTask(title: "Implement · rate limiter for checkout", job: "implement",
                          brief: .init(what: "Add a rate limiter to the checkout API.", owns: ["apps/api/checkout/"], outOfScope: "the store client", doneWhen: "pnpm test apps/api/checkout passes"))
    let ready = FactoryTask(title: "Write PR description · #103", job: "writeDescription", prNumber: 103, brief: .init(what: ""))
    var ci = FactoryTask(title: "Check CI on #102 after the push", job: "follow-up", prNumber: 102, brief: .init(what: "Look at the checks a few minutes after the push."))
    var done = FactoryTask(title: "Visualize PR · #104", job: "visualizePR", prNumber: 104, brief: .init(what: ""))
    var failed = FactoryTask(title: "Fix CI · #104", job: "fixCI", prNumber: 104, brief: .init(what: "The lint check fails."))
    var all = [fix, review, ask, ready, ci, done, failed]
    TaskBoard.claim(fix.id, run: "r1", in: &all)
    TaskBoard.claim(ask.id, run: "r2", in: &all)
    TaskBoard.block(ask.id, .needsInput, question: "Ship the limiter at 100 or 500 requests a minute? I recommend 100, because the store is untested above it.", in: &all)
    TaskBoard.change(ci.id, in: &all) { $0.followUp = .init(action: "check-ci", due: .now.addingTimeInterval(240)) }
    TaskBoard.claim(done.id, run: "r3", in: &all); TaskBoard.complete(done.id, result: "Finished: the report is in the run.", in: &all)
    TaskBoard.claim(failed.id, run: "r4", in: &all); TaskBoard.fail(failed.id, reason: "Today's budget of $20.00 is spent.", in: &all)
    _ = (fix, review, ask, ci, done, failed); fix = all[0]; review = all[1]; ask = all[2]; ci = all[4]; done = all[5]; failed = all[6]
    state.tasks = all
}


/// The traces-style reference rebuilt from the design system's pattern components. Rendered by `--snapshot . out.png W H patterns`.
struct PatternsGallery: View {
    @State private var tab = 0
    @State private var filter = 0
    private let rows: [(String, String, Int, String, String, String, VisibilityPill.Kind, String)] = [
        ("5:00 PM", "Ship onboarding checklist for agent sessions", 184, "Maya Chen", "Claude Opus 4.1", "", .public, "40m ago"),
        ("2:53 PM", "Refactor billing webhooks for idempotency", 342, "Jordan Lee", "GPT 5", "", .direct, "2h ago"),
        ("12:46 PM", "Design review: namespace analytics cards", 58, "Sam Ortiz", "Claude Sonnet 4.5", "", .private, "4h ago"),
        ("9:39 AM", "Investigate flaky CI on Windows runners", 611, "Alex Kim", "Claude Sonnet 4.5", "", .public, "7h ago")]
    private var bars: [[Double]] {
        var out = [[Double]]()
        for i in 0..<90 {
            var row = [Double]()
            for k in 0..<8 { let base = Double((i * 7 + k * 13) % 9 + 1); row.append(base * (i % 11 == 0 ? 0.2 : 1.0) / Double(k + 2)) }
            out.append(row)
        }
        return out
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 24) {
                IdentityHeader(name: "Orchard Atlas", handle: "@orchardatlas", kind: "Org", blurb: "Agent sessions from product, platform, and design, shared in one org namespace.") {
                    Image(systemName: "leaf.fill").font(.system(size: 44)).foregroundStyle(Theme.success).accessibilityHidden(true)
                }
            }.padding(28).frame(width: 340, alignment: .topLeading)
            Rectangle().fill(Theme.border).frame(width: 1)
            VStack(spacing: 0) {
                IconTabs(items: [(0, "Traces", "list.bullet"), (1, "Surfaces", "square.stack.3d.up"), (2, "Settings", "gearshape")], selection: $tab)
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack { StatLine("**362,269** messages across **9,148** traces in last 90 days"); Spacer(); SegmentedTabs(items: [(0, "By Agent"), (1, "By Person")], selection: $filter) }
                        StackedBars(values: bars, markers: [(6, "Aug 16"), (28, "Sep 1"), (50, "Sep 16"), (73, "Oct 1")])
                        ChartLegend(items: ["Pi", "Claude Code", "Codex", "Cline", "Amp", "GitHub Copilot", "OpenClaw", "Droid"].enumerated().map { ($0.element, Theme.series($0.offset)) })
                    }.padding(18).panel()
                    HStack(spacing: 10) {
                        FilterMenu(options: [(0, "Everyone")], selection: .constant(0)); FilterMenu(options: [(0, "All agents")], selection: .constant(0))
                        FilterMenu(options: [(0, "All visibility")], selection: .constant(0)); FilterMenu(options: [(0, "All time")], selection: .constant(0))
                        Spacer(); Text("9,148 traces").font(.scaled(size: 13.5)).foregroundStyle(Theme.mutedForeground)
                    }
                    HStack(spacing: 0) {
                        SortHeader(title: "Started at", sorted: true).frame(width: 110, alignment: .leading)
                        SortHeader(title: "Title").frame(maxWidth: .infinity, alignment: .leading)
                        SortHeader(title: "Messages").frame(width: 100, alignment: .trailing)
                        SortHeader(title: "User").frame(width: 170, alignment: .leading).padding(.leading, 30)
                        SortHeader(title: "Model").frame(width: 150, alignment: .leading)
                        SortHeader(title: "Visibility").frame(width: 110, alignment: .leading)
                        SortHeader(title: "Updated at").frame(width: 90, alignment: .trailing)
                    }.padding(.horizontal, 4)
                }.padding(20)
                Rectangle().fill(Theme.border).frame(height: 1)
                GroupRow(title: "Today")
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                        HStack(spacing: 0) {
                            Text(verbatim: r.0).foregroundStyle(Theme.mutedForeground).frame(width: 110, alignment: .leading)
                            Text(verbatim: r.1).foregroundStyle(Theme.foreground).frame(maxWidth: .infinity, alignment: .leading)
                            Label(String(r.2), systemImage: "bubble.left").foregroundStyle(Theme.mutedForeground).frame(width: 100, alignment: .trailing)
                            HStack(spacing: 10) { Avatar(login: r.3, size: 20); Text(verbatim: r.3).foregroundStyle(Theme.foreground) }.frame(width: 170, alignment: .leading).padding(.leading, 30)
                            Text(verbatim: r.4).foregroundStyle(Theme.mutedForeground).frame(width: 150, alignment: .leading)
                            VisibilityPill(kind: r.6).frame(width: 110, alignment: .leading)
                            Text(verbatim: r.7).foregroundStyle(Theme.mutedForeground).frame(width: 90, alignment: .trailing)
                        }.font(.scaled(size: 14.5)).padding(.horizontal, 24).frame(height: Theme.Space.rowRoomy)
                        .overlay(alignment: .top) { Rectangle().fill(Theme.borderMuted).frame(height: 1) }
                    }
                }.fadeBottom(90)
                Spacer(minLength: 0)
            }.frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.background).dotGrid()
    }
}


@MainActor private func reviewFixture(_ state: AppState) -> AnyView {
    // The sample pull requests are read as "ann" would see them: hers that are red or sent back, and the ones she was asked to review.
    state.githubUser = "ann"
    if let first = state.inboxItems.first(where: { $0.pr != nil })?.pr {
        var r = JobRun(kind: .fixCI, prNumber: first.number, title: "Fix CI"); r.status = .running; r.startedAt = .now.addingTimeInterval(-75)
        var d = JobRun(kind: .resolveConflicts, prNumber: first.number, title: "Resolve merge conflicts"); d.status = .running; d.startedAt = .now.addingTimeInterval(-75)
        state.jobRuns = [r, d]
    }
    return AnyView(InboxView().environment(state))
}


@MainActor private func injectGoals(_ state: AppState) {
    let json = """
    {"summary":"Each API key gets its own request limit, set in config, with a 429 when it is passed.","approach":"A token bucket per key in the gateway, read from the key's settings, with the count kept in memory per replica.",
     "risks":["Limits are per replica, so the real ceiling is the limit times the replica count."],"questions":["Shared store or memory? Memory, to ship without a new dependency."],
     "steps":[{"n":1,"title":"Find how keys and limits are read today","agent":"researcher","description":"x","acceptance":["The files that own key settings are named"],"verification":"read the findings","size":"S"},
              {"n":2,"title":"Add the limiter with its unit tests","agent":"engineer","description":"x","acceptance":["A key over its limit is refused","Other keys are unaffected"],"verification":"cargo test -p gateway limiter","depends_on":[1],"size":"M"},
              {"n":3,"title":"Return 429 with Retry-After from the route","agent":"engineer","description":"x","acceptance":["The response carries Retry-After"],"verification":"cargo test -p gateway routes","depends_on":[2],"size":"S"},
              {"n":4,"title":"Check the limits end to end","agent":"qa","description":"x","acceptance":["Every criterion is shown met"],"verification":"cargo test","depends_on":[3],"size":"S"},
              {"n":5,"title":"Review the whole change","agent":"staff","description":"x","acceptance":["No blocking finding"],"verification":"read the diff","depends_on":[4],"size":"S"}]}
    """
    guard let plan = try? GoalPlan.parse(json) else { return }
    var waiting = FactoryGoal(prompt: "Add a per-key rate limit to the gateway"); waiting.plan = plan; waiting.state = .awaitingApproval
    var running = FactoryGoal(prompt: "Show the reason on a refused quote"); running.plan = plan; running.state = .running
    for s in plan.steps {
        var t = FactoryTask(title: s.title, job: Goals.job(for: s.agent), brief: Goals.brief(for: s))
        t.goalID = running.id; t.step = s.n; t.state = s.n == 1 ? .done : s.n == 2 ? .claimed : .ready
        t.needs = s.dependsOn.compactMap { running.taskID(step: $0) }
        running.tasks[String(s.n)] = t.id; state.tasks.append(t)
    }
    var review = TeamSignal(); review.approved = false; review.changes = [.init(to: "engineer", title: "Refuse when the bucket is empty, not one after", description: "limiter.rs:41 uses > where it needs >=")]
    review.notes = [.init(to: "staff", text: "The limit is per replica; say so in the review if that is not what we want.")]
    running.channel = [TeamMessage(from: "researcher", to: "engineer", text: "Key settings are read in rs/gateway/src/keys.rs; there is no limit field yet.", step: 1, at: .now.addingTimeInterval(-900)),
                       TeamMessage(from: "you", to: "team", text: "Keep it in memory for now. No new dependency.", at: .now.addingTimeInterval(-600))]
    _ = Team.apply(review, fromStep: 2, to: &running)
    for s in running.plan?.steps ?? [] where running.taskID(step: s.n) == nil {
        var t = FactoryTask(title: s.title, job: Goals.job(for: s.agent), brief: Goals.brief(for: s)); t.goalID = running.id; t.step = s.n
        running.tasks[String(s.n)] = t.id; state.tasks.append(t)
    }
    state.goals = [running, waiting]
}

/// A team with two agents of your own, a held step, some finished work and a spend, for the staffing page.
@MainActor private func injectTeam(_ state: AppState) {
    var sec = FactoryAgent(id: "security-reviewer", name: "Security Reviewer", icon: "shield", summary: "Reads every change to auth and payments.", instructions: "You look for what an attacker would look for: missing authentication or authorization checks, injection, secrets in code, unsafe input reaching files or shells. For each finding give the file and line, how it could be exploited in one sentence, and the smallest fix.", canEdit: false)
    sec.custom = true; sec.model = AgentChoice(source: .claude, model: "opus"); sec.perStepUSD = 1.25; sec.perDayUSD = 10; sec.standing = [StandingWork.reviewRequested.rawValue]
    var notes = FactoryAgent(id: "release-notes-writer", name: "Release Notes Writer", icon: "doc.text", summary: "Turns merged work into notes people read.", instructions: "Write release notes from what merged this week.", canEdit: false)
    notes.custom = true; notes.paused = true; notes.model = AgentChoice(source: .opencode, model: "gpt-5-mini")
    var eng = FactoryAgent.engineer; eng.model = AgentChoice(source: .claude, model: "sonnet"); eng.perStepUSD = 1; eng.perDayUSD = 12; eng.standing = [StandingWork.ciFailing.rawValue]
    state.agentSkills = ["code-review-and-quality", "debugging-and-error-recovery", "test-driven-development", "incremental-implementation", "research", "git-vault", "documentation-and-adrs"].map { AgentSkill(name: $0, summary: "What the \($0) skill is for, in a line.", path: "/Users/me/.claude/skills/\($0)/SKILL.md", source: .user) }
    AgentRoster.skills = state.agentSkills
    eng.jobs = ["implement", "fixCI", "resolveFeedback"]; eng.skills = ["incremental-implementation", "test-driven-development"]
    sec.jobs = ["reviewPR"]; sec.skills = ["code-review-and-quality"]
    AgentRoster.set([eng, sec, notes]); state.teamAgents = AgentRoster.all
    func add(_ title: String, _ agent: String, _ st: FactoryTask.State, ago: TimeInterval = 0, pr: Int? = nil, cost: Double = 0, result: String = "") {
        var t = FactoryTask(title: title, job: Goals.job(for: agent), prNumber: pr, brief: .init(what: title)); t.state = st
        if st == .done { t.settledAt = .now.addingTimeInterval(-ago); t.thread.append(.init(.result, by: "Agent", result)) }
        if cost > 0 { var r = JobRun(kind: .custom, prNumber: pr, title: title); r.status = .done; r.costUSD = cost; r.startedAt = .now.addingTimeInterval(-ago - 60); state.jobRuns.append(r); t.runIDs = [r.id] }
        state.tasks.append(t)
    }
    add("Review \(Theme.prNumber(3605))", "security-reviewer", .claimed, pr: 3605)
    add("Review \(Theme.prNumber(3611))", "security-reviewer", .ready, pr: 3611)
    add("Review \(Theme.prNumber(3598))", "security-reviewer", .done, ago: 3600, pr: 3598, cost: 0.42, result: "No findings.")
    add("Review \(Theme.prNumber(3593))", "security-reviewer", .done, ago: 90000, pr: 3593, cost: 0.76, result: "1 high: token logged at debug level.")
    add("Fix CI on \(Theme.prNumber(3611))", "engineer", .done, ago: 5400, pr: 3611, cost: 0.61, result: "1 commit, checks pass.")
    add("Add the config flag", "engineer", .done, ago: 86400 * 2, cost: 0.81, result: "Added limits.enabled, default off.")
    add("Check the quote refusal reason", "qa", .done, ago: 7200, cost: 0.38, result: "All 3 criteria met.")
    add("Write this week's release notes", "release-notes-writer", .ready)
    if let i = state.tasks.firstIndex(where: { $0.job == "agent:staff" && $0.state == .ready }) { TaskBoard.block(state.tasks[i].id, .needsInput, question: "One shared store, or memory per replica?", in: &state.tasks) }
}

/// The model picker over a catalog. `FH_EXCHANGE_JSON` can point at a saved `/v1/exchange/models` response; without it a small sample is used.
@MainActor private func modelPickerFixture(query: String) -> some View {
    var liquid: [ModelInfo] = [ModelInfo(id: "liquid.auto", isRouter: true)]
    if let path = ProcessInfo.processInfo.environment["FH_EXCHANGE_JSON"], let d = try? Data(contentsOf: URL(fileURLWithPath: path)), let rows = try? ModelCatalog.parseExchange(d) {
        liquid += rows
    } else {
        liquid += [ModelInfo(id: "claude-sonnet-4-5", creator: "Anthropic", outputPrice: 16.4, supportsTools: true), ModelInfo(id: "aion-3.0", creator: "Aion", outputPrice: 2.5, supportsTools: false)]
    }
    let zen = ["claude-sonnet-5-5", "claude-opus-5-5", "claude-haiku-5-5", "claude-fable-5-2", "claude-sonnet-4-6"].map { ModelInfo(id: $0) }
    return ModelPickerPanel(options: ModelOptions.make(liquid: liquid.filter { $0.isText }, liquidFallback: "claude-sonnet-5-5", zen: zen),
                            selection: .constant(AgentChoice(source: .opencode, model: "claude-sonnet-5-5")),
                            state: .init(liquidTitle: "Liquid Inference", liquidHasKey: true, openCodeHasKey: true), query: query, addKey: {}, dismiss: {})
}


@MainActor private func viewsFixture(_ state: AppState) -> AnyView {
    _ = stacksFixture(state)
    for n in [3296, 3307, 3305, 3499, 2571, 2573, 3243] { _ = state.openPR(n) }
    var r = JobRun(kind: .fixCI, prNumber: 3499, title: "Fix CI · #3499"); r.status = .running; r.startedAt = .now.addingTimeInterval(-240)
    state.jobRuns = [r]
    _ = state.openRun(r.id)
    return AnyView(ViewsPopover(open: .constant(true)).environment(state).frame(width: 440).background(Theme.popover).overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line)).padding(24))
}
