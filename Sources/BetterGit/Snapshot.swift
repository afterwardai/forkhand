import SwiftUI
import AppKit
import BetterGitCore

/// Developer aid: `BetterGit --snapshot <repo> <out.png> <width> <height> [history|stacks|owners]`
/// renders a view offscreen so layouts can be checked at any width without a window or screen access.
@MainActor
enum Snapshot {
    nonisolated(unsafe) static var active = false
    nonisolated(unsafe) static var owner: String?
    nonisolated(unsafe) static var file: String?
    nonisolated(unsafe) static var file2: String?
    static func run(repo: URL, out: String, width: CGFloat, height: CGFloat, view: String) async {
        active = true
        if let r = view.range(of: "="), !view.hasPrefix("inbox-fleet") { file = String(view[r.upperBound...]) }
        if view.hasPrefix("owners-") { owner = String(view.dropFirst(7)) }
        if view.hasPrefix("activity-") { owner = String(view.dropFirst(9)).replacingOccurrences(of: "_", with: " ") }
        let state = AppState()
        await state.open(repo)
        if view.hasPrefix("history-selected"), let first = state.rows.first { await state.select(commit: first.id) }
        if view.hasPrefix("shell") {
            switch view {
            case "shell-activity": state.section = .activity; await state.loadActivity()
            case "shell-owners": state.section = .owners; state.injectSamplePRs()
            case "shell-stacks": state.section = .stacks; state.injectSamplePRs()
            case "shell-changes": state.section = .changes
            default: state.section = .history
            }
        }
        if view.hasPrefix("pull") { state.injectPullPreview(variant: view) }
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
        if view.hasPrefix("stacks") || view.hasPrefix("owners") { state.injectSamplePRs() }

        let content: AnyView = switch view {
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
        case "inboxfx": inboxFixture(state)
        case "wtreal": wtRealView(state)
        case let v where v.hasPrefix("inbox"): AnyView(InboxView())
        case let v where v.hasPrefix("shell"): AnyView(RootView())
        case let v where v.hasPrefix("pull"): AnyView(PullPreviewView(dismiss: {}).environment(state))
        case "failure": failureView(worktreeCase: false)
        case "failure-wt": failureView(worktreeCase: true)
        case "stacks": AnyView(StacksView())
        case "owners", "owners-ann", "owners-cy": AnyView(OwnersView())
        default: AnyView(HistoryView())
        }
        let root = content
            .environment(state)
            .environment(\.colorScheme, .dark)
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
