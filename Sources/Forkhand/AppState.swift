import SwiftUI
import AppKit
import ForkhandCore

/// The commit-menu actions that need a form before they run.
enum CommitSheet: Identifiable {
    case amend(String), reset(String), branch(String), tag(String)
    var id: String {
        switch self { case .amend(let s): "amend-\(s)"; case .reset(let s): "reset-\(s)"; case .branch(let s): "branch-\(s)"; case .tag(let s): "tag-\(s)" }
    }
    var sha: String { switch self { case .amend(let s), .reset(let s), .branch(let s), .tag(let s): s } }
}

enum Section: String, CaseIterable, Identifiable {
    case mission = "Overview", decide = "Decide", pipeline = "Pipeline", jobs = "Runs", inbox = "Review", history = "History", changes = "Changes", owners = "Pull Requests", agents = "Agents", worktrees = "Worktrees", activity = "Activity", wiki = "Wiki", readiness = "Readiness", insights = "Insights", factory = "Factory", settings = "Settings"
    var id: String { rawValue }
    /// Runs are a tab of Agents now. `.jobs` is kept so everything that opens a run still has somewhere to go: it shows that tab.
    static let top: [Section] = [.mission, .decide, .pipeline, .inbox]
    static let repository: [Section] = [.history, .changes, .owners, .worktrees, .activity]
    static let knowledge: [Section] = [.wiki, .readiness, .insights]
    var icon: String {
        switch self {
        case .mission: "scope"
        case .decide: "questionmark.bubble"
        case .pipeline: "rectangle.split.3x1"
        case .inbox: "tray.full"
        case .history: "point.3.connected.trianglepath.dotted"
        case .changes: "square.and.pencil"
        case .owners: "arrow.triangle.pull"
        case .agents: "person.2"
        case .worktrees: "cpu"
        case .activity: "chart.bar.xaxis"
        case .jobs: "wand.and.stars"
        case .wiki: "books.vertical"
        case .readiness: "gauge.with.needle"
        case .insights: "chart.bar"
        case .factory: "curlybraces"
        case .settings: "gearshape"
        }
    }
}

struct FullReview: Equatable { let pr: Int; var path: String? }

/// Asks the panel strip to scroll a panel into view. `tick` makes asking again for the same panel count.
struct DrawerFocus: Equatable { let id: UUID; let tick: Int }

struct DrawerItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case pr(Int), run(String)
        var isRun: Bool { if case .run = self { return true }; return false }
    }
    let id = UUID()
    var kind: Kind
}

struct AppToast: Identifiable {
    enum Kind { case success, info, warning, error, loading }
    let id = UUID()
    let kind: Kind
    let title: String
    let detail: String?
    /// Where clicking the toast goes, when it is about something that has a page.
    var open: (() -> Void)? = nil
    /// Takes back what the toast reports, for a few seconds after it. Nil when there is nothing to take back.
    var undo: (() -> Void)? = nil
}

/// A toast kept after it goes away, so the bell in the top bar can list what you missed.
struct AppNotification: Identifiable {
    let id = UUID()
    let kind: AppToast.Kind
    let title: String
    let detail: String?
    let date = Date()
    var open: (() -> Void)?
    var read = false
}

struct AppFailure: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    var advice: GitAdvice? = nil
}

@MainActor @Observable
final class AppState {
    var repo: GitRepository?
    /// The page chosen in the sidebar. Choosing one leaves whatever view was open.
    var section: Section = .mission { didSet { activeView = nil } }

    var rows: [GraphRow] = []
    /// What History lists: every branch, the current one, or a chosen one.
    var historyScope: HistoryScope = HistoryScope(storage: UserDefaults.standard.string(forKey: "historyScope") ?? "") {
        didSet { UserDefaults.standard.set(historyScope.storage, forKey: "historyScope") }
    }
    var headSHA: String?
    var headAncestors: Set<String> = []
    var commitSheet: CommitSheet?
    var branches: [Branch] = []
    var changes: [FileChange] = []
    var selectedCommit: String?
    var files: [FileDiff] = []
    var ahead = 0
    var behind = 0
    var scrollTarget: String?
    var scrollCentered = true

    var pullRequests: [PullRequest] = [] { didSet { prByNumber = nil; inboxVersion &+= 1; refreshRunRows(); scheduleListenerCheck() } }
    var stacks: [PRStack] = []
    var prError: String?
    var prLoading = false

    var failure: AppFailure?
    var worktrees: [Worktree] = []
    var lastFetch: Date?
    var fetching = false
    var pulling = false                   // set the instant Pull is clicked, so the button shows progress during the network wait
    var pushing = false
    var pullPreview: PullPreview?
    var pushPreview: PushPreview?
    var pushPreviewChecking = false
    var pushPreviewLoaded = false
    /// Live sync with GitHub: on or off, what is left of the hour's requests, and when each pull request was last checked.
    var liveSync: Bool = UserDefaults.standard.object(forKey: "liveSync") as? Bool ?? true { didSet { UserDefaults.standard.set(liveSync, forKey: "liveSync") } }
    var liveRemaining: Int?
    var liveReset: Date?
    var liveChecked: [Int: Date] = [:]
    @ObservationIgnored let live = LiveSyncBox()
    var pullPreviewChecking = false       // a background fetch is refreshing the preview
    var pullPreviewLoaded = false
    var pullPreviewError: String?
    private var pullPreviewToken = 0
    var showNewBranch = false

    // Activity (contribution stats from git history)
    var activityDays = 30                 // 0 = all history (capped)
    var activityAllBranches = true
    var activityIgnoreGenerated = true
    var activityFilter: ActivityFilter = .all
    var activityLoading = false
    var activityError: String?
    var activitySummary: ActivitySummary?
    private var activityCommits: [CommitStat] = []
    private var activityToken = 0
    // Agents (the worktree fleet)
    var fleet: [FleetEntry] = [] { didSet { inboxVersion &+= 1 } }
    var fleetRunning: [AgentProcesses.Running] = [] { didSet { inboxVersion &+= 1 } }
    var fleetMergedPRs: [String: GitHubClient.MergedPR] = [:]
    var fleetPRDataOK = true { didSet { inboxVersion &+= 1 } }
    var fleetBase = "" { didSet { inboxVersion &+= 1 } }
    var fleetLoading = false
    var fleetDone = 0
    var fleetTotal = 0
    var fleetScannedAt: Date?

    // Risk labels: computed in the background for every open PR, from its file list, the repo's fix history and agent sessions.
    var prRisks: [Int: PRRisk] = [:]
    var riskScanning = false
    var riskDone = 0
    var riskTotal = 0
    private var fileHistory: FileHistory?

    // Which open PRs may conflict with which, predicted from their file lists, and the real merge checks you ask for.
    var conflicts: [PRConflict] = []
    var conflictChecks: [String: ConflictCheck] = [:]
    var conflictChecking: Set<String> = []

    // Jobs: kinds of work an agent does for you (review a PR, visualize it, improve the architecture). Each run is kept.
    var jobRuns: [JobRun] = [] { didSet { refreshRunRows() } }
    var toasts: [AppToast] = []
    var notifications: [AppNotification] = []
    /// The goal the Pipeline board is showing on its own, or nil for the whole board.
    var focusedGoalID: String?
    /// The skill pack being downloaded, if any.
    var skillPackBusy: String?
    var listeners: [Listener] = []
    @ObservationIgnored var listenerCheck: Task<Void, Never>?
    /// A decision for the Decide page to show first, set by whatever sent you there.
    var decideFocus: String?
    /// The branch search (⌘B), opened from the crumb in the top bar or the Branches row in the sidebar.
    var showBranches = false
    var showShortcuts = false
    /// Tasks that were waiting to start when the app was opened. They stay put until you choose Resume, so opening the app never spends money by itself.
    var heldAtLaunch: Set<String> = []
    /// Whether the banner about those held tasks has been dealt with.
    var launchBannerDismissed = false
    /// The sheet that says what an agent will do and cost before it starts. Nil when none is open.
    var startPreview: StartPreviewRequest?
    var lineNotes: [LineNote] = LineNote.load() { didSet { LineNote.save(lineNotes) } }
    var unreadNotifications: Int { notifications.filter { !$0.read }.count }
    var showCommand = false
    /// The pull request open in the drawer, from any page.
    /// The panels open on the right, left to right. Each can be opened from the one before it, so a PR leads to a related PR, or to the result of a job.
    var drawers: [DrawerItem] = []
    var drawerFocus: DrawerFocus?
    /// A pull request's code opened over the whole window: the PR and the file shown first.
    var fullReview: FullReview?
    /// The width of the whole drawer, set by dragging its left edge. nil: it grows with the panels (520 each) up to what the window allows.
    var drawerTotal: Double?
    /// Docked: the drawer takes its own strip and the page shrinks to the rest, so both can be read. Floating: it covers the page.
    var drawerDocked: Bool = UserDefaults.standard.object(forKey: "drawerDocked") as? Bool ?? false { didSet { UserDefaults.standard.set(drawerDocked, forKey: "drawerDocked") } }
    /// Slid out of the way with its panels kept, so it can come straight back.
    var drawerHidden = false
    /// Text size, as a multiple of the design size. Changing it redraws the whole window.
    var textScale: Double = Theme.textScale {
        didSet { Theme.textScale = textScale; UserDefaults.standard.set(textScale, forKey: "textScale") }
    }
    /// The colours of the whole app: one of GitHub's themes. Changing it redraws the window.
    var theme: AppTheme = Theme.current {
        didSet { Theme.current = theme; UserDefaults.standard.set(theme.rawValue, forKey: "appTheme") }
    }
    /// Follow the Mac's light or dark setting. The theme keeps its family: a dark theme becomes forkhand Light in light mode, and a light theme becomes forkhand Dark in dark mode.
    var followSystem: Bool = UserDefaults.standard.bool(forKey: "followSystem") {
        didSet { UserDefaults.standard.set(followSystem, forKey: "followSystem"); syncSystemAppearance() }
    }
    func syncSystemAppearance() {
        guard followSystem else { return }
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if dark != theme.isDark { theme = dark ? .forkhandDark : .forkhandLight }
    }
    /// ⌘+ and ⌘−: one step bigger or smaller. 0 goes back to the default size.
    func zoom(_ step: Int) {
        let next = step == 0 ? Theme.defaultTextScale : textScale + Double(step) * 0.06
        textScale = min(max((next * 100).rounded() / 100, Theme.minTextScale), Theme.maxTextScale)
    }
    /// The pull request most recently opened in the drawer, which the shortcut reopens when the drawer is empty.
    var lastOpenedPR: Int?

    /// ⌘\: goes from a view back to the page underneath, or from the page to the view you were last on. With no views, opens the
    /// last pull request (or this branch's, or the first in the list).
    var lastView: UUID?
    func toggleDrawer() {
        if let v = activeView { lastView = v; activeView = nil; return }
        if let v = drawers.first(where: { $0.id == lastView }) ?? drawers.last { activeView = v.id; return }
        if let n = lastOpenedPR.flatMap({ pullRequest($0) })?.number ?? currentPR?.number ?? pullRequests.first?.number { openPR(n) }
    }
    /// Pull requests opened from a link that the open-PR list doesn't hold (merged, closed, or not loaded yet).
    var linkedPRs: [Int: PullRequest] = [:]
    func pullRequest(_ n: Int) -> PullRequest? { pullRequests.first { $0.number == n } ?? linkedPRs[n] }

    /// The view on screen: one of `drawers` (the list of views), or nil when a sidebar page is showing.
    var activeView: UUID? { didSet { trailMoved() } }
    /// The path of pages you came through to get here, shown as breadcrumbs.
    var trail = Trail<TrailStep>(.section(Section.mission.rawValue))

    /// Opens a pull request or a run as a full page and adds it to Views. With ⌘ held it is only added, so you can collect several and stay
    /// where you are. Something already in Views isn't added twice.
    @discardableResult
    func openPR(_ number: Int, from parent: UUID? = nil, force: Bool = false) -> UUID { pushDrawer(.pr(number), from: parent, force: force) }
    @discardableResult
    func openRun(_ id: String, from parent: UUID? = nil) -> UUID { pushDrawer(.run(id), from: parent) }

    /// `force` opens the page whatever keys are down: a pull request chosen from search is meant to be seen, even if ⌘ is still held from ⌘K.
    private func pushDrawer(_ kind: DrawerItem.Kind, from parent: UUID?, force: Bool = false) -> UUID {
        let keepHere = !force && !Snapshot.active && NSEvent.modifierFlags.contains(.command)
        if case .pr(let n) = kind { lastOpenedPR = n }
        if let existing = drawers.first(where: { $0.kind == kind }) {
            if !keepHere { activeView = existing.id }
            return existing.id
        }
        let item = DrawerItem(kind: kind)
        if let parent, let i = drawers.firstIndex(where: { $0.id == parent }) { drawers.insert(item, at: i + 1) } else { drawers.append(item) }
        if keepHere { toast(.info, "Added to Views", viewTitle(item)) } else { activeView = item.id }
        return item.id
    }

    /// Removes a view. If it was on screen, the one beside it takes its place, or the page underneath when it was the last.
    func closeDrawer(_ id: UUID) {
        guard let i = drawers.firstIndex(where: { $0.id == id }) else { return }
        let wasActive = activeView == id
        let back = trail.remove(TrailStep(drawers[i].kind))
        drawers.remove(at: i)
        // Closing the page you are on takes you back the way you came, not to whatever sits next to it in the list.
        if wasActive { go(to: back ?? .section(section.rawValue)) }
    }
    func closeAllDrawers() { drawers = []; trail = Trail(.section(section.rawValue)); activeView = nil }

    func viewTitle(_ item: DrawerItem) -> String {
        switch item.kind {
        case .pr(let n): return Theme.prNumber(n) + " " + (pullRequest(n)?.title ?? "Pull request")
        case .run(let id): return jobRun(id)?.title ?? "Run"
        }
    }

    /// Moves to the next or the previous view, wrapping round.
    func cycleView(_ step: Int) {
        guard !drawers.isEmpty else { return }
        let i = drawers.firstIndex { $0.id == activeView } ?? (step > 0 ? -1 : 0)
        activeView = drawers[(i + step + drawers.count) % drawers.count].id
    }

    /// Opens a pasted link in the drawer. A link to another repository says so instead of opening the wrong PR.
    func openPullRequest(_ link: PRLink) async {
        guard let repo else { toast(.warning, "Open a repository first", "Then paste the link again."); return }
        if githubSlug == nil { githubSlug = await repo.remoteSlug().flatMap(GitHubClient.slug(fromRemote:)) }
        if let want = link.slug, let have = githubSlug, want.lowercased() != have.lowercased() {
            toast(.warning, "That pull request is in \(want)", "This window is \(have). Open that repository first.")
            return
        }
        if pullRequests.contains(where: { $0.number == link.number }) { openPR(link.number, force: true); return }
        toast(.loading, "Looking up \(Theme.prNumber(link.number))")
        do {
            let pr = try await GitHubClient(repoURL: repo.url).pullRequest(number: link.number)
            toasts.removeAll { $0.kind == .loading }
            linkedPRs[pr.number] = pr
            openPR(pr.number, force: true)
        } catch {
            toasts.removeAll { $0.kind == .loading }
            toast(.error, "Couldn't find \(Theme.prNumber(link.number))", String(error.localizedDescription.split(separator: "\n").first ?? "GitHub didn't answer."))
        }
    }
    /// The factory's rules from `.factory/`, and the text of each file for the editor.
    var factory = FactoryConfig()
    var factoryFiles: [String: String] = [:]
    var factoryHasBudgets = false
    /// Jobs people wrote, from `.factory/tasks/*.yml`.
    var customJobs: [JobTemplate] = []
    /// Conversations with an agent, about a PR ("pr:12") or about a job's result ("run:<id>"), and what each one is doing right now.
    var chats: [String: ChatThread] = [:]
    var chatBusy: [String: String] = [:]
    /// A chat reply while it is being written: its steps so far and the words arriving now. By chat key.
    var chatLive: [String: LiveReply] = [:]
    /// The words a run's agent is writing right now, before the whole message lands as a step. By run id.
    /// A message put back in the box to be edited and sent again. By chat key.
    var chatEdit: [String: String] = [:]
    @ObservationIgnored var chatContexts: [Int: JobContext] = [:]
    @ObservationIgnored var chatsLoaded = false
    var showJobEditor = false
    var readiness: ReadinessReport?
    var readinessScanning = false
    var readinessHistory: [ReadinessPoint] = []
    var factoryHistory: [String] = []
    @ObservationIgnored var queuedJobs: [String: (JobKind, PullRequest?)] = [:]
    /// The work behind each running run and each chat reply, kept so it can be stopped.
    @ObservationIgnored var runTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var chatTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var stopped: Set<String> = []
    var selectedJobID: String?
    var jobPosting: Set<String> = []
    @ObservationIgnored private var jobsLoaded = false
    var reviewPosting: Set<Int> = []

    // The agent scan: a read-only Claude Code run per PR that reads the diff and searches the repo.
    var agentVerdicts: [Int: AgentVerdict] = [:]
    var agentScanning: Set<Int> = []
    var agentScanError: String?
    var agentSpend: Double = 0
    var agentScanEnabled: Bool = UserDefaults.standard.object(forKey: "agentScanEnabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(agentScanEnabled, forKey: "agentScanEnabled")
            if agentScanEnabled { agentScanError = nil; Task { await scanWithAgents() } }
        }
    }
    // MARK: Global agent settings (Settings tab)

    var scanKind: ScanProvider.Kind = ScanProvider.Kind(rawValue: UserDefaults.standard.string(forKey: "scanKind") ?? "") ?? .endpoint {
        didSet { UserDefaults.standard.set(scanKind.rawValue, forKey: "scanKind") }
    }
    var scanOrigin: String = UserDefaults.standard.string(forKey: "scanOrigin") ?? ScanProvider.defaultOrigin {
        didSet { UserDefaults.standard.set(scanOrigin, forKey: "scanOrigin") }
    }
    var scanModel: String = {
        let saved = UserDefaults.standard.string(forKey: "scanModel")
        return (saved == nil || saved == "architect.auto") ? ScanProvider.defaultModel : saved!      // architect.auto isn't a model the router lists
    }() {
        didSet { UserDefaults.standard.set(scanModel, forKey: "scanModel") }
    }
    var scanModelPrefix: String = UserDefaults.standard.string(forKey: "scanModelPrefix") ?? ScanProvider.defaultPrefix {
        didSet { UserDefaults.standard.set(scanModelPrefix, forKey: "scanModelPrefix") }
    }
    var scanRetention: ScanProvider.Retention = ScanProvider.Retention(rawValue: UserDefaults.standard.string(forKey: "scanRetention") ?? "") ?? .allowed {
        didSet { UserDefaults.standard.set(scanRetention.rawValue, forKey: "scanRetention") }
    }
    var agentScanLimit: Int = UserDefaults.standard.object(forKey: "agentScanLimit") as? Int ?? 12 {      // newest open PRs scanned automatically
        didSet { UserDefaults.standard.set(agentScanLimit, forKey: "agentScanLimit") }
    }
    // What agents may do without asking (Settings → Permissions): commands allowed for every agent, and the YOLO switch. See PermissionsState.swift.
    var agentAllow: [String] = UserDefaults.standard.stringArray(forKey: "agentAllow") ?? [] {
        didSet { UserDefaults.standard.set(agentAllow, forKey: "agentAllow") }
    }
    var agentYolo: Bool = UserDefaults.standard.bool(forKey: "agentYolo") {
        didSet { UserDefaults.standard.set(agentYolo, forKey: "agentYolo") }
    }
    var agentScanBudget: Double = UserDefaults.standard.object(forKey: "agentScanBudget") as? Double ?? 0.75 {
        didSet { UserDefaults.standard.set(agentScanBudget, forKey: "agentScanBudget") }
    }
    var agentScanTimeoutMinutes: Int = UserDefaults.standard.object(forKey: "agentScanTimeoutMinutes") as? Int ?? 7 {
        didSet { UserDefaults.standard.set(agentScanTimeoutMinutes, forKey: "agentScanTimeoutMinutes") }
    }

    /// The key lives in the Keychain; a key in the launching environment is used when none is stored.
    /// It is read once per launch and kept in memory, because every Keychain read of an unsigned build can raise a password prompt.
    @ObservationIgnored private var cachedScanKey: String?
    var scanKey: String {
        get {
            if let k = cachedScanKey { return k }
            let env = ProcessInfo.processInfo.environment
            let k = KeychainStore.get("liquid-api-key") ?? env["LIQUID_API_KEY"] ?? env["ARCHITECT_API_KEY"] ?? ""
            cachedScanKey = k
            return k
        }
        set { cachedScanKey = newValue; KeychainStore.set(newValue, for: "liquid-api-key") }
    }
    var scanProvider: ScanProvider {
        ScanProvider(kind: scanKind, origin: scanOrigin, model: scanModel, apiKey: scanKind == .endpoint ? scanKey : "", modelPrefix: scanModelPrefix, capUSD: agentScanBudget, retention: scanRetention)
    }

    // Models the endpoint says it serves (GET /v1/models). The last list is kept so the picker isn't empty offline.
    var availableModels: [ModelInfo] = {
        guard let d = UserDefaults.standard.data(forKey: "scanModelsCache") else { return [] }
        return (try? JSONDecoder().decode([ModelInfo].self, from: d)) ?? []
    }()
    var modelsLoading = false
    /// What OpenCode Zen lists, kept so the picker isn't empty offline.
    var openCodeModels: [ModelInfo] = {
        guard let d = UserDefaults.standard.data(forKey: "openCodeModelsCache") else { return [] }
        return (try? JSONDecoder().decode([ModelInfo].self, from: d)) ?? []
    }()
    @ObservationIgnored var cachedOpenCodeKey: String?
    /// The model picked for one conversation, by chat key. Not kept between launches.
    var chatAgents: [String: AgentChoice] = [:]
    /// What you asked the factory for: each a prompt, its plan, and the tasks the plan became.
    var goals: [FactoryGoal] = []
    /// Everyone on the team, kept here so pages redraw when you change it. `AgentRoster` holds the same list for code that isn't a view.
    var teamAgents: [FactoryAgent] = FactoryAgent.builtIn
    /// The skills found on this Mac and in the repository, to give to agents.
    var agentSkills: [AgentSkill] = []
    /// Agent templates you saved. The app's own are in `AgentTemplate.builtIn`.
    var myAgentTemplates: [AgentTemplate] = []
    /// Which tab of the Agents page is open, other than Runs (which is the `.jobs` section).
    var agentsTab: String = UserDefaults.standard.string(forKey: "agentsTab") ?? "team" { didSet { UserDefaults.standard.set(agentsTab, forKey: "agentsTab") } }
    /// The agent that jobs started from the Jobs tab are run as. nil: no one in particular.
    var runAs: String?
    /// The agent being written on the Team tab: a new one, or an edit. Kept here so a template can open the form.
    var teamDraft: AgentDraft?
    /// The agent tools found on this Mac, to hand work to.
    var harnesses: [Harness] = []
    @ObservationIgnored var harnessesChecked = false
    @ObservationIgnored var externalWatch: [String: Task<Void, Never>] = [:]
    /// What is being done to a pull request on GitHub right now, by number.
    var prActionBusy: [Int: String] = [:]
    /// By head branch: what this Mac has for a pull request that GitHub doesn't.
    var localWork: [String: LocalWork] = [:]
    /// Pull requests closed or merged from here in this session, so their page can say so and offer to reopen.
    var closedPRs: [Int: String] = [:]
    /// The run whose result fills the window.
    var fullRun: String?
    /// The tab that run was showing, so the full view opens on the same one.
    @ObservationIgnored var fullRunTab: JobResultView.Tab?
    var modelsError: String?
    var modelsFetchedAt: Date?

    func fetchModels(origin: String? = nil, key: String? = nil) async {
        guard !modelsLoading else { return }
        modelsLoading = true; modelsError = nil
        defer { modelsLoading = false }
        do {
            let list = try await ModelCatalog.fetch(origin: origin ?? scanOrigin, apiKey: key ?? scanKey)
            availableModels = list
            modelsFetchedAt = .now
            if let d = try? JSONEncoder().encode(list) { UserDefaults.standard.set(d, forKey: "scanModelsCache") }
            if list.isEmpty { modelsError = "The endpoint listed no models." }
        } catch { modelsError = error.localizedDescription }
    }

    private var agentCacheLoaded = false
    private var riskToken = 0

    // Agent sessions read from local Claude Code transcripts. Never leaves the machine.
    var sessions: [AgentSession] = []
    var sessionsLoading = false
    var sessionsLoaded = false
    private var sessionCache: [String: SessionIndexer.CacheEntry] = [:]
    var githubSlug: String?
    private var fleetToken = 0

    // Inbox
    var githubUser: String? { didSet { inboxVersion &+= 1 } }
    var inboxMergedHeads: Set<String> = [] { didSet { inboxVersion &+= 1 } }
    var inboxLoading = false
    var inboxDismissed: [String: Date] = {
        let raw = UserDefaults.standard.dictionary(forKey: "inboxDismissed") as? [String: Double] ?? [:]
        return raw.mapValues { Date(timeIntervalSince1970: $0) }
    }() { didSet { inboxVersion &+= 1 } }
    var prDetails: [Int: PRDetail] = [:]
    var prComments: [Int: [InlineComment]] = [:]
    /// Who approved, who was asked and which comment threads are still open, per PR. The summaries are for the list; the full feedback loads when a PR is opened.
    var feedback: [Int: PRFeedback] = [:]
    var feedbackSummaries: [Int: FeedbackSummary] = [:]
    var feedbackLoading: Set<Int> = []
    var feedbackError: [Int: String] = [:]
    var prCommits: [Int: [PRCommit]] = [:]
    var prCommitsLoading: Set<Int> = []
    var commitDiffs: [String: [FileDiff]] = [:]
    /// Where each write job's worktree stands: commits, files not yet committed, whether the branch was pushed.
    var worktreeInfo: [String: JobWorktree.Info] = [:]
    var worktreeBusy: Set<String> = []
    /// The board: what was asked for, what waits on what, and what is held for a person.
    var tasks: [FactoryTask] = []
    var followUpLoop: Task<Void, Never>?
    var openTaskID: String?
    var prPatches: [Int: [FileDiff]] = [:]
    var prDetailLoading: Set<Int> = []
    var prDetailError: [Int: String] = [:]

    var dataVersion = 0                   // bumped on every reload so dependent pages refetch
    var newBranchName = ""
    var loading = false
    var commitMessage = ""
    // What is included in the next commit, per changed file, and the pieces of the commit message.
    var selection: [String: FileSelection] = [:]
    var diffKeys: [String: [LineKey]] = [:]
    @ObservationIgnored var selectionBasis: [String: Int] = [:]
    var commitSummary = ""
    var commitDescription = ""
    var coAuthors: [String] = []
    var stashList: [StashEntry] = []
    var showStashes = false
    var branchRules: [String: Int] = [:]
    var excluded: Set<String> = []          // files the person unticked; kept so a refresh doesn't tick them again
    var authorName = ""
    var authorEmail = ""

    private(set) var recents: [String] = UserDefaults.standard.stringArray(forKey: "recentRepos") ?? []

    var repoName: String { repo?.url.lastPathComponent ?? "No repository" }

    var currentBranch: String? { branches.first { !$0.isRemote && $0.isCurrent }?.name }
    var currentPR: PullRequest? { currentBranch.flatMap { b in pullRequests.first { $0.head == b } } }
    /// The repository's name is its main working tree's folder; worktrees are named by their own folder.
    var repoDisplayName: String { worktrees.first?.name ?? repoName }
    var worktreeName: String { repoName }
    var currentWorktree: Worktree? {
        guard let p = repo?.url.resolvingSymlinksInPath().path else { return nil }
        return worktrees.first { URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path == p }
    }

    func pickRepository() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.message = "Choose a git repository"
        if p.runModal() == .OK, let u = p.url { Task { await open(u) } }
    }

    func open(_ url: URL) async {
        do {
            let r = try await GitRepository.root(of: url)
            repo = r
            selectedCommit = nil; files = []
            resetLiveSync(); startLiveSync()
            remember(r.url.path)
            await reload()
        } catch {
            failure = AppFailure(title: "Couldn't open repository", message: "\(url.path) is not a git repository.")
            forget(url.path)
        }
    }

    private func remember(_ path: String) {
        // A snapshot opens a repository only to draw it; it must not become the one the app reopens.
        guard !Snapshot.active else { return }
        recents.removeAll { $0 == path }
        recents.insert(path, at: 0)
        recents = Array(recents.prefix(10))
        UserDefaults.standard.set(recents, forKey: "recentRepos")
    }

    func forget(_ path: String) {
        recents.removeAll { $0 == path }
        UserDefaults.standard.set(recents, forKey: "recentRepos")
    }

    /// Reopens the most recent repo that still exists, pruning dead entries.
    func restoreLast() async {
        for path in recents {
            if FileManager.default.fileExists(atPath: path) {
                await open(URL(fileURLWithPath: path))
                if repo != nil { return }
            }
            forget(path)
        }
    }

    func reload() async {
        guard let repo else { return }
        loading = true
        defer { loading = false }
        do {
            async let log = repo.log(ref: historyScope.ref)
            async let br = repo.branches()
            async let st = repo.status()
            async let ab = repo.aheadBehind()
            let (commits, branches, changes) = try await (log, br, st)
            let track = await ab
            self.ahead = track?.ahead ?? 0
            self.behind = track?.behind ?? 0
            self.rows = GraphLayout.layout(commits)
            self.headSHA = await repo.headSHA()
            // Everything reachable from HEAD within the commits shown: the ones a reset can go back to.
            let parents = Dictionary(commits.map { ($0.hash, $0.parents) }, uniquingKeysWith: { a, _ in a })
            var seen = Set<String>(); var stack = [self.headSHA].compactMap { $0 }
            while let h = stack.popLast() { if seen.insert(h).inserted { stack += parents[h] ?? [] } }
            self.headAncestors = seen
            self.branches = branches
            self.changes = changes
            syncSelection()
            async let wt = repo.worktrees()
            async let lf = repo.lastFetch()
            self.worktrees = await wt
            self.lastFetch = await lf
            if githubSlug == nil { githubSlug = await repo.remoteSlug().flatMap(GitHubClient.slug(fromRemote:)) }
        } catch { fail("Couldn't read the repository", error) }
        dataVersion += 1
        await loadPullRequests()
    }

    /// Two-phase load: the list appears fast without CI data, then check status is merged in
    /// if GitHub answers in time. A failure in phase two never hides the PRs.
    func loadActivity() async {
        guard let repo else { return }
        activityToken += 1
        let token = activityToken
        activityLoading = true; activityError = nil
        let cal = Calendar.current
        let since = activityDays > 0 ? cal.date(byAdding: .day, value: -(activityDays - 1), to: cal.startOfDay(for: .now)) : nil
        do {
            let commits = try await repo.activity(since: since, allBranches: activityAllBranches)
            guard token == activityToken else { return }        // a newer request superseded this one
            activityCommits = commits
            recomputeActivity(since: since)
        } catch {
            guard token == activityToken else { return }
            activityError = error.localizedDescription
        }
        activityLoading = false
    }

    /// Re-aggregates without hitting git (used when only "ignore generated files" changes).
    func recomputeActivity(since: Date? = nil) {
        let cal = Calendar.current
        let start = since ?? (activityDays > 0 ? cal.date(byAdding: .day, value: -(activityDays - 1), to: cal.startOfDay(for: .now)) : nil)
        activitySummary = ActivityAnalyzer.summarize(activityCommits, since: start, ignoreGenerated: activityIgnoreGenerated, filter: activityFilter)
    }

    // MARK: Inbox

    var inboxContext: InboxBuilder.Context? {
        githubUser.map { InboxBuilder.Context(me: $0, mergedHeads: inboxMergedHeads, defaultBase: fleetBase.isEmpty ? "origin/main" : fleetBase) }
    }

    /// Everything that needs you, minus what you've dismissed since it last changed.
    var inboxItems: [InboxItem] {
        // Worked out once per change to what it is made from: the sidebar, Mission Control and Review all ask for it on every redraw.
        if let c = inboxCache, c.version == inboxVersion { return c.items }
        guard let ctx = inboxContext else { return [] }
        let all = InboxBuilder.build(prs: pullRequests, worktrees: fleet.map { ($0, fleetStatus($0)) }, context: ctx)
        let items = InboxBuilder.visible(all, dismissed: inboxDismissed)
        inboxCache = (inboxVersion, items)
        return items
    }
    private var inboxVersion = 0           // observed on purpose: reading it is what makes a view redraw when anything the inbox is made from changes
    @ObservationIgnored private var inboxCache: (version: Int, items: [InboxItem])?

    func dismiss(_ item: InboxItem) {
        inboxDismissed[item.id] = .now
        UserDefaults.standard.set(inboxDismissed.mapValues(\.timeIntervalSince1970), forKey: "inboxDismissed")
    }

    func restoreDismissed() {
        inboxDismissed = [:]
        UserDefaults.standard.removeObject(forKey: "inboxDismissed")
    }

    /// Who you are on GitHub, which PRs have merged (for stack restacks), and the worktree fleet for agent items.
    func loadInbox() async {
        guard let repo else { return }
        inboxLoading = true
        defer { inboxLoading = false }
        let gh = GitHubClient(repoURL: repo.url)
        if githubUser == nil { githubUser = try? await gh.currentUser() }
        if githubSlug == nil { githubSlug = await repo.remoteSlug().flatMap(GitHubClient.slug(fromRemote:)) }
        if inboxMergedHeads.isEmpty, let merged = try? await gh.mergedBranches() { inboxMergedHeads = Set(merged.keys) }
        if !sessionsLoaded { Task { await loadSessions() } }
        if fleet.isEmpty && !fleetLoading && !Snapshot.active { Task { await loadFleet() } }      // agent worktrees join the inbox when the scan finishes
        loadJobs(); runStandingWork()
    }

    /// The detail, inline comments and full patch for one PR, fetched together and cached.
    func loadPRDetail(_ number: Int) async {
        guard let repo, !prDetailLoading.contains(number) else { return }
        if prDetails[number] != nil && prPatches[number] != nil { return }
        prDetailLoading.insert(number); prDetailError[number] = nil
        defer { prDetailLoading.remove(number) }
        let gh = GitHubClient(repoURL: repo.url)
        let slug = githubSlug
        async let detail = gh.detail(number: number)
        async let patch = gh.patch(number: number)
        async let comments: [InlineComment] = {
            guard let s = slug else { return [] }
            return (try? await gh.inlineComments(number: number, slug: s)) ?? []
        }()
        do {
            prDetails[number] = try await detail
            prPatches[number] = DiffParser.parse(try await patch)
            prComments[number] = await comments
        } catch { prDetailError[number] = String(error.localizedDescription.split(separator: "\n").first ?? "Couldn't load this pull request") }
    }

    func loadFeedback(_ number: Int, force: Bool = false) async {
        guard let repo, !feedbackLoading.contains(number), force || feedback[number] == nil else { return }
        feedbackLoading.insert(number); feedbackError[number] = nil
        defer { feedbackLoading.remove(number) }
        if githubSlug == nil { githubSlug = await repo.remoteSlug().flatMap(GitHubClient.slug(fromRemote:)) }
        guard let slug = githubSlug else { feedbackError[number] = "This repository has no GitHub remote."; return }
        do {
            let f = try await GitHubClient(repoURL: repo.url).feedback(number: number, slug: slug)
            feedback[number] = f; feedbackSummaries[number] = f.summary
        } catch { feedbackError[number] = String(error.localizedDescription.split(separator: "\n").first ?? "Couldn't read the feedback.") }
    }

    func refreshFeedbackSummaries() async {
        guard let repo else { return }
        if githubSlug == nil { githubSlug = await repo.remoteSlug().flatMap(GitHubClient.slug(fromRemote:)) }
        guard let slug = githubSlug else { return }
        let found = await GitHubClient(repoURL: repo.url).feedbackSummaries(slug: slug)
        if !found.isEmpty { feedbackSummaries = found.merging(feedbackSummaries.filter { found[$0.key] == nil }) { a, _ in a } }
    }

    // MARK: Toasts

    /// Confirms something that finished. Success and info go away after a few seconds; warnings and errors stay until dismissed.
    func toast(_ kind: AppToast.Kind, _ title: String, _ detail: String? = nil, open: (() -> Void)? = nil, undo: (() -> Void)? = nil) {
        let t = AppToast(kind: kind, title: title, detail: detail, open: open, undo: undo)
        if kind != .loading { notifications = Array(([AppNotification(kind: kind, title: title, detail: detail, open: open)] + notifications).prefix(50)) }
        toasts = Array((toasts + [t]).suffix(3))
        if kind == .success || kind == .info {
            Task { try? await Task.sleep(for: .seconds(undo == nil ? 4 : 6)); dismissToast(t.id) }
        }
    }
    func dismissToast(_ id: UUID) { withAnimation(.snappy(duration: 0.2)) { toasts.removeAll { $0.id == id } } }

    // MARK: Jobs

    var jobsURL: URL? { (worktrees.first?.path ?? repo?.url.path).map { JobStore.fileURL(forRepoRoot: $0) } }

    func loadJobs() {
        guard !jobsLoaded, !Snapshot.active, let url = jobsURL else { return }
        jobsLoaded = true
        jobRuns = JobStore.load(from: url)
        loadTeam()
        loadGoals()
        loadListeners()
        resumeExternalWatches()
        Task { await loadWikiVault() }
        loadTasks()
        loadFactory()
    }

    // MARK: Factory as code

    var factoryRoot: URL? { (worktrees.first?.path ?? repo?.url.path).map { URL(fileURLWithPath: $0).appendingPathComponent(FactoryConfig.dir) } }

    /// Reads `.factory/` from the repository. Budgets come from the working copy; gates come from the base branch when it has them, so a PR can't loosen its own rules.
    func loadFactory() {
        guard let root = factoryRoot, !Snapshot.active else { return }
        var files: [String: String] = [:]
        for f in FactoryConfig.files { if let t = try? String(contentsOf: root.appendingPathComponent(f), encoding: .utf8) { files[f] = t } }
        // Any other task file is a job someone wrote. Global jobs, kept on this Mac, are offered alongside the repository's own.
        var jobs: [JobTemplate] = []
        let taskDir = root.appendingPathComponent("tasks")
        for name in ((try? FileManager.default.contentsOfDirectory(atPath: taskDir.path)) ?? []).sorted() where name.hasSuffix(".yml") {
            let rel = "tasks/" + name
            guard let text = try? String(contentsOf: taskDir.appendingPathComponent(name), encoding: .utf8) else { continue }
            files[rel] = text
            if let t = JobTemplates.parse(id: String(name.dropLast(4)), text: text) { jobs.append(t) }
        }
        customJobs = JobTemplates.merge(repository: jobs, global: JobTemplates.load(from: JobTemplates.globalDirectory(), global: true))
        factoryFiles = files
        factoryHasBudgets = files["budgets.yml"] != nil
        var cfg = files["budgets.yml"].map { FactoryConfig.parseBudgets($0).0 } ?? FactoryConfig()
        if let g = files["gates.yml"] { cfg.gates = FactoryConfig.parseGates(g).gates }
        factory = cfg
        guard let repo else { return }
        let base = currentBranch.flatMap { _ in defaultBase } ?? "main"
        Task {
            let out = await Shell.capture("git", ["show", "origin/\(base):.factory/gates.yml"], cwd: repo.url, timeout: 15)
            if out.status == 0, case let parsed = FactoryConfig.parseGates(out.stdout), !parsed.gates.isEmpty { self.factory.gates = parsed.gates }
        }
    }

    struct ReadinessPoint: Codable, Hashable { var date: Date; var level: Int }
    private var readinessKey: String { "readinessHistory:" + (repo?.url.path ?? "") }

    /// Scores the repository from its files, off the main thread, and remembers the level so the chart can show it over time.
    func scanReadiness() {
        guard let repo, !readinessScanning else { return }
        readinessScanning = true
        let url = repo.url, key = readinessKey
        Task {
            let report = await Task.detached(priority: .utility) { Readiness.scan(url) }.value
            readiness = report
            var hist: [ReadinessPoint] = (UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([ReadinessPoint].self, from: $0) }) ?? []
            if hist.last.map({ Calendar.current.isDateInToday($0.date) }) == true { hist.removeLast() }
            hist.append(.init(date: .now, level: report.level))
            hist = Array(hist.suffix(60))
            if let d = try? JSONEncoder().encode(hist) { UserDefaults.standard.set(d, forKey: key) }
            readinessHistory = hist
            readinessScanning = false
        }
    }

    /// The last few changes to `.factory/`, for the Factory page.
    func loadFactoryHistory() {
        guard let repo else { return }
        Task {
            let out = await Shell.capture("git", ["log", "-6", "--format=%h|%s|%an|%ar", "--", FactoryConfig.dir], cwd: repo.url, timeout: 15)
            factoryHistory = out.stdout.split(separator: "\n").map(String.init)
        }
    }

    private var defaultBase: String { pullRequests.first?.base ?? "main" }

    func saveFactoryFile(_ path: String, _ text: String) {
        guard let root = factoryRoot else { return }
        let url = root.appendingPathComponent(path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? text.write(to: url, atomically: true, encoding: .utf8)
        loadFactory()
    }

    func createFactoryDefaults() {
        for f in FactoryConfig.files where factoryFiles[f] == nil { saveFactoryFile(f, FactoryConfig.starter(f)) }
    }

    /// The gates a PR trips, from its changed files (known once its details are loaded).
    func gateHits(_ n: Int) -> [FactoryConfig.Gate] { factory.hits(files: (prDetails[n]?.files ?? []).map(\.path)) }

    var spentToday: Double { RunLedger.totals(jobRuns, since: RunLedger.startOfDay()).cost + chatCostToday }
    var runningCount: Int { RunLedger.running(jobRuns).count }
    var queuedRuns: [JobRun] { jobRuns.filter { $0.status == .queued }.sorted { $0.startedAt < $1.startedAt } }

    /// Runs are written off the main thread, one save after another in order, so a long history never stalls the window.
    private static let jobSaves = DispatchQueue(label: "co.architect.forkhand.jobs", qos: .utility)
    /// Changes ask for a save; the saver turns a burst of them (a streaming agent, a run of status changes) into one write a second.
    @ObservationIgnored private lazy var jobSaver = SaveCoalescer(interval: 1) { [weak self] in MainActor.assumeIsolated { self?.writeJobs() } }
    @ObservationIgnored private var flushObservers: [NSObjectProtocol] = []
    private func saveJobs() {
        if flushObservers.isEmpty {
            // A save that is still waiting is written when the app goes to the background or quits, so nothing is lost.
            flushObservers = [NSApplication.didResignActiveNotification, NSApplication.willTerminateNotification].map { name in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.flushJobs(wait: name == NSApplication.willTerminateNotification) }
                }
            }
        }
        jobSaver.request()
    }
    /// Writes any save that is waiting now; with `wait`, returns only once the file is on disk.
    func flushJobs(wait: Bool = false) {
        jobSaver.flush()
        if wait { Self.jobSaves.sync {} }
    }
    private func writeJobs() {
        guard let url = jobsURL else { return }
        let runs = jobRuns
        Self.jobSaves.async { JobStore.save(runs, to: url) }
    }
    /// Adds a run that this app does not drive itself (work handed to another tool).
    func insertRun(_ r: JobRun) { loadJobs(); jobRuns.insert(r, at: 0); saveJobs() }

    func updateRun(_ id: String, _ change: (inout JobRun) -> Void) {
        flushJobEvents()
        guard let i = jobRuns.firstIndex(where: { $0.id == id }) else { return }
        let before = jobRuns[i].status
        change(&jobRuns[i])
        // A run that has stopped keeps what it did.
        if jobRuns[i].status != .running, let live = liveEvents.removeValue(forKey: id) { jobRuns[i].events += live.events }
        saveJobs()
        if jobRuns[i].status != before { runStatusChanged(jobRuns[i]) }
    }

    /// One small value per run for the Runs list, in the order of `jobRuns`. It is replaced only when a row's own fields change, so a run that
    /// is streaming steps (which changes `jobRuns` on every step) does not redraw the list.
    private(set) var runRows: [RunListRow.Model] = []
    @ObservationIgnored private var prByNumber: [Int: PRSummary]?
    private func refreshRunRows() {
        let rows = jobRuns.map { RunListRow.Model($0, pr: prSummary(for: $0), selected: false) }
        if rows != runRows { runRows = rows }
    }

    /// The PR a run is about: the one saved with it, or, for runs saved before that, the open PR with that number.
    func prSummary(for run: JobRun) -> PRSummary? {
        if let p = run.pr { return p }
        guard let n = run.prNumber else { return nil }
        if prByNumber == nil { prByNumber = Dictionary(pullRequests.map { ($0.number, PRSummary($0)) }, uniquingKeysWith: { a, _ in a }) }
        return prByNumber?[n]
    }

    func jobRun(_ id: String?) -> JobRun? { id.flatMap { id in jobRuns.first { $0.id == id } } }

    /// What the app already worked out about a PR, so a job doesn't have to rediscover it.
    func riskSummary(_ n: Int) -> String {
        guard let r = state_prRisk(n) else { return "" }
        var lines = ["Risk: \(r.tier.title) (file signals \(r.score))."]
        lines += r.signals.prefix(5).map { "- \($0.points > 0 ? "+" : "")\($0.points) \($0.title): \($0.detail)" }
        lines += r.floors.prefix(3).map { "- Needs a person: \($0)" }
        if let a = r.agent { lines.append("A previous scan said: \(a.summary)") }
        return lines.joined(separator: "\n")
    }
    private func state_prRisk(_ n: Int) -> PRRisk? { prRisks[n] }

    func conflictSummary(_ n: Int) -> String {
        conflicts.filter { $0.involves(n) && !$0.realFiles.isEmpty && !isVerifiedClean($0) }.prefix(6).map { c in
            "#\(c.other(than: n)) (\(c.realFiles.prefix(3).map(\.path).joined(separator: ", ")))"
        }.joined(separator: "; ")
    }

    /// Starts a job and returns its run id at once; the run fills in when the agent finishes. If every slot is busy it waits in the queue,
    /// and if today's budget is spent it is refused. The result opens in the Runs tab.
    @discardableResult
    func runJob(_ kind: JobKind, pr: PullRequest?, task: String = "", template: JobTemplate? = nil, note: String? = nil, taskID: String? = nil, grants: JobGrants = .none, agent: AgentChoice? = nil, by: String? = nil) -> String? {
        guard repo != nil else { return nil }
        loadJobs()
        let isPR = template.map { $0.scope == .pullRequest } ?? (kind.scope == .pullRequest)
        let label = template?.name ?? kind.title
        let title = isPR ? "\(label) · \(Theme.prNumber(pr?.number ?? 0))" : "\(label) · \(repoDisplayName)"
        var run = JobRun(kind: kind, prNumber: pr?.number, title: title)
        if let template { run.custom = CustomJobInfo(template) }
        // What the run may do: the app's rules and YOLO switch, its agent's, and what was approved for it. Kept on the run, so its page shows what it had.
        run.note = note; run.grants = effectiveGrants(grants, by: by); run.agent = agent; run.by = by
        if isPR { run.pr = pr.map(PRSummary.init) }
        if kind == .implement { run.task = task; run.title = "Implement · " + String(task.prefix(48)) }
        if template?.id == Self.chatTemplateID { run.task = task; run.title = String(task.split(separator: "\n").first?.prefix(60) ?? "Chat") }
        // A step of a goal, or the planning of one: the run keeps what it was asked, so it can be started again from the run alone.
        if let tid = template?.id, tid == Goals.planTemplateID || tid.hasPrefix("agent-") {
            run.task = task
            run.title = tid == Goals.planTemplateID ? "Plan · " + String(task.split(separator: "\n").first?.prefix(52) ?? "goal") : (template?.name ?? "Agent") + " · " + (taskID.flatMap { self.task($0)?.title } ?? "step")
        }
        if taskID == nil { selectedJobID = run.id }             // a task started by the board doesn't steal the selection
        run.taskID = taskID ?? adoptTask(for: run, choice: template.map { "custom:" + $0.id } ?? kind.rawValue, text: task)
        if spentToday >= factory.dailyUSD {
            run.status = .failed; run.finishedAt = .now
            run.error = "Today's budget of \(MissionControlView.money(factory.dailyUSD)) is spent. Raise daily_usd in .factory/budgets.yml to run more."
            jobRuns.insert(run, at: 0); saveJobs(); runStatusChanged(run); return run.id
        }
        if runningCount >= factory.slots {
            run.status = .queued; queuedJobs[run.id] = (kind, pr)
            jobRuns.insert(run, at: 0); saveJobs(); return run.id
        }
        jobRuns.insert(run, at: 0); saveJobs()
        start(run.id, kind, pr)
        return run.id
    }

    /// Starts the oldest queued runs while there are free slots.
    private func drainQueue() {
        while runningCount < factory.slots, spentToday < factory.dailyUSD, let next = queuedRuns.first, let (kind, pr) = queuedJobs.removeValue(forKey: next.id) {
            updateRun(next.id) { $0.status = .running; $0.startedAt = .now }
            start(next.id, kind, pr)
        }
    }

    func cancelQueued(_ id: String) {
        queuedJobs[id] = nil
        updateRun(id) { $0.status = .failed; $0.error = "Cancelled before it started."; $0.finishedAt = .now }
    }

    private func start(_ id: String, _ kind: JobKind, _ pr: PullRequest?) {
        guard let repo else { return }
        let provider = provider(for: jobRun(id)?.agent), name = repoDisplayName
        let budget = agentBudget(forRun: id) ?? (factoryHasBudgets ? factory.perRunUSD : max(agentScanBudget * 2, 1.0))
        let task = jobRun(id)?.task ?? ""
        let note = jobRun(id)?.note
        let grants = jobRun(id)?.grants ?? .none
        let qa = self.task(forRun: id)?.answers ?? ""
        let wiki = WikiPages.context(wikiPages)
        let emit: @Sendable (JobEvent) -> Void = { event in Task { @MainActor in self.appendJobEvent(id, event) } }
        let isPR = jobRun(id)?.isPRScope ?? (kind.scope == .pullRequest)
        let template = customJobs.first { $0.id == jobRun(id)?.custom?.templateID } ?? jobRun(id).flatMap(Self.chatTemplate) ?? jobRun(id).flatMap { goalTemplate(for: $0) }
        runTasks[id] = Task {
            defer { runTasks[id] = nil }
            do {
                var ctx = JobContext()
                if let pr, isPR {
                    ctx = try await GitHubClient(repoURL: repo.url).jobContext(number: pr.number)
                    ctx.riskSummary = riskSummary(pr.number); ctx.conflictSummary = conflictSummary(pr.number)
                    ctx.status = await statusBrief(pr)
                    if kind == .visualizePR || kind == .reviewPR { ctx.report = await reportFacts(for: pr, context: ctx, repoURL: repo.url) }
                }
                ctx.repoName = name
                switch kind {
                case .custom:
                    guard let t = template else { throw AgentScanError.failed("This job's file in .factory/tasks/ was deleted or can't be read.") }
                    let runID = "r-" + String(id.prefix(6))
                    var prompt = JobPrompts.custom(t, context: ctx, runID: runID).with(note).answered(qa).asking()
                    if !wiki.isEmpty { prompt = JobPrompts.Prompt(instructions: prompt.instructions + "\n\nWiki context:\n" + wiki, stdin: prompt.stdin) }
                    let jobBudget = t.budget ?? budget
                    if !t.canEdit {
                        // A read-only step of a goal reads the goal's worktree, so it sees what the steps before it built.
                        let r = try await JobRunner.run(prompt, kind: .custom, repo: repo.url, provider: provider, budgetUSD: jobBudget, cwd: goalWorktree(forRun: id), grants: grants, onEvent: emit)
                        updateRun(id) { $0.status = .done; $0.output = JobOutput.markdown(from: r.text); $0.model = r.model; $0.costUSD = r.cost; $0.denials = r.denials; $0.finishedAt = .now }
                        agentSpend += r.cost ?? 0
                    } else {
                        // A job that edits works in its own worktree, from the PR's head or from where the repository is now. Nothing is pushed.
                        let head: String? = isPR ? pr?.head : nil
                        let (wt, sha, resumed) = try await worktreeForRun(id, name: "\(t.id)-\(id.prefix(6))", pr: isPR ? pr?.number : nil)
                        if resumed { prompt = prompt.answered("", resumed: true) }
                        updateRun(id) { $0.branch = wt.branch; $0.worktree = wt.path.path; $0.base = sha; $0.pushTo = head }
                        let r = try await JobRunner.run(prompt, kind: .custom, repo: repo.url, provider: provider, budgetUSD: jobBudget, cwd: wt.path, write: true, grants: grants, onEvent: emit)
                        let made = await JobWorktree.result(at: wt.path, base: sha)
                        updateRun(id) { $0.status = .done; $0.output = Self.writeSummary(r.text, wt.branch, made.commits, made.stat, head); $0.model = r.model; $0.costUSD = r.cost; $0.denials = r.denials; $0.finishedAt = .now }
                        agentSpend += r.cost ?? 0
                    }
                case .implement:
                    // Step one is read-only: a plan. Nothing is written until the person approves it.
                    let r = try await JobRunner.run(JobPrompts.plan(task: task, wiki: wiki).with(note).answered(qa).asking(), kind: kind, repo: repo.url, provider: provider, budgetUSD: budget, grants: grants, onEvent: emit)
                    updateRun(id) { $0.status = .awaitingApproval; $0.output = JobOutput.markdown(from: r.text); $0.model = r.model; $0.costUSD = r.cost; $0.denials = r.denials }
                    agentSpend += r.cost ?? 0
                case .resolveFeedback:
                    guard let pr else { throw AgentScanError.failed("Choose a pull request to resolve feedback on.") }
                    await loadFeedback(pr.number, force: true)
                    guard let fb = feedback[pr.number], fb.hasOpenFeedback else { throw AgentScanError.failed("There is no unresolved feedback on this pull request.") }
                    ctx.feedback = fb.briefing()
                    let (wt, base, resumed) = try await worktreeForRun(id, name: "feedback-\(pr.number)-\(id.prefix(6))", pr: pr.number)
                    updateRun(id) { $0.branch = wt.branch; $0.worktree = wt.path.path; $0.base = base; $0.pushTo = pr.head }
                    let r = try await JobRunner.run(JobPrompts.resolveFeedback(ctx, runID: "r-" + String(id.prefix(6))).with(note).answered(qa, resumed: resumed).asking(), kind: kind, repo: repo.url, provider: provider, budgetUSD: budget, cwd: wt.path, write: true, grants: grants, onEvent: emit)
                    let made = await JobWorktree.result(at: wt.path, base: base)
                    updateRun(id) { $0.status = .done; $0.output = Self.writeSummary(r.text, wt.branch, made.commits, made.stat, pr.head); $0.model = r.model; $0.costUSD = r.cost; $0.denials = r.denials; $0.finishedAt = .now }
                    agentSpend += r.cost ?? 0
                case .resolveConflicts:
                    guard let pr else { throw AgentScanError.failed("Choose a pull request to resolve.") }
                    let (wt, base, _) = try await worktreeForRun(id, name: "conflicts-\(pr.number)-\(id.prefix(6))", pr: pr.number)
                    updateRun(id) { $0.branch = wt.branch; $0.worktree = wt.path.path; $0.base = base; $0.pushTo = pr.head }
                    // The merge itself is done here, so the agent is never given permission to merge: it only edits the files that stopped it.
                    emit(JobEvent(kind: .tool, lane: nil, title: "Merge", text: "\(pr.base) into \(pr.head)"))
                    switch try await JobWorktree.startMerge(at: wt.path, base: pr.base) {
                    case .upToDate:
                        updateRun(id) { $0.status = .done; $0.output = "The branch already has everything on `\(pr.base)`, so there is nothing to merge. If GitHub still shows a conflict, fetch and look again: it may be out of date."; $0.finishedAt = .now }
                    case .clean:
                        let made = await JobWorktree.result(at: wt.path, base: base)
                        updateRun(id) { $0.status = .done; $0.output = Self.writeSummary("`\(pr.base)` merged into the branch with no conflicts, so no agent was needed.", wt.branch, made.commits, made.stat, pr.head); $0.costUSD = 0; $0.finishedAt = .now }
                    case .conflicts(let files):
                        emit(JobEvent(kind: .toolResult, lane: nil, title: "Result", text: "Conflicts in \(files.count) file\(files.count == 1 ? "" : "s"):\n" + files.joined(separator: "\n")))
                        let r = try await JobRunner.run(JobPrompts.resolveConflicts(ctx, files: files, runID: "r-" + String(id.prefix(6))).with(note).answered(qa).asking(), kind: kind, repo: repo.url, provider: provider, budgetUSD: budget, cwd: wt.path, write: true, grants: grants, onEvent: emit)
                        let left = await JobWorktree.unmerged(at: wt.path)
                        let made = await JobWorktree.result(at: wt.path, base: base)
                        let note = left.isEmpty ? "" : "\n\n**Still conflicted:** " + left.map { "`\($0)`" }.joined(separator: ", ") + ". The merge is not committed."
                        updateRun(id) { $0.status = .done; $0.output = Self.writeSummary(r.text + note, wt.branch, made.commits, made.stat, pr.head); $0.model = r.model; $0.costUSD = r.cost; $0.denials = r.denials; $0.finishedAt = .now }
                        agentSpend += r.cost ?? 0
                    }
                case .fixCI:
                    guard let pr else { throw AgentScanError.failed("Choose a pull request to fix.") }
                    var det = prDetails[pr.number]
                    if det == nil { det = try? await GitHubClient(repoURL: repo.url).detail(number: pr.number) }
                    ctx.failing = det?.failing.map(\.name) ?? []
                    let (wt, base, resumed) = try await worktreeForRun(id, name: "fix-ci-\(pr.number)-\(id.prefix(6))", pr: pr.number)
                    updateRun(id) { $0.branch = wt.branch; $0.worktree = wt.path.path; $0.base = base; $0.pushTo = pr.head }
                    let r = try await JobRunner.run(JobPrompts.fixCI(ctx, runID: "r-" + String(id.prefix(6))).with(note).answered(qa, resumed: resumed).asking(), kind: kind, repo: repo.url, provider: provider, budgetUSD: budget, cwd: wt.path, write: true, grants: grants, onEvent: emit)
                    let made = await JobWorktree.result(at: wt.path, base: base)
                    updateRun(id) { $0.status = .done; $0.output = Self.writeSummary(r.text, wt.branch, made.commits, made.stat, pr.head); $0.model = r.model; $0.costUSD = r.cost; $0.denials = r.denials; $0.finishedAt = .now }
                    agentSpend += r.cost ?? 0
                default:
                    let result = try await JobRunner.execute(kind, context: ctx, repoName: name, repo: repo.url, provider: provider, budgetUSD: budget, note: note, onEvent: emit)
                    updateRun(id) { $0.status = .done; $0.output = result.output; $0.text = result.text; $0.review = result.review; $0.model = result.model; $0.costUSD = result.cost; $0.finishedAt = .now }
                    agentSpend += result.cost
                    // A finished wiki is written to its vault, which is what the Wiki page reads from then on.
                    if kind == .wiki { await writeWikiVault(WikiPages.decode(result.output), model: result.model) }
                }
            } catch {
                let msg = stopped.remove(id) != nil ? "You stopped it." : (error as? AgentScanError)?.errorDescription ?? error.localizedDescription
                updateRun(id) { $0.status = .failed; $0.error = String(msg.split(separator: "\n").first ?? "The job failed."); $0.finishedAt = .now }
            }
            drainQueue()
        }
    }

    /// The person approved (or edited) the plan: now the agent may write, in its own worktree.
    func approvePlan(_ id: String, plan: String) {
        guard let repo, let run = jobRun(id), run.status == .awaitingApproval else { return }
        let provider = provider(for: run.agent)
        let budget = factoryHasBudgets ? factory.perRunUSD * 2 : max(agentScanBudget * 3, 2.0)
        let wiki = WikiPages.context(wikiPages)
        let prior = run.costUSD ?? 0
        updateRun(id) { $0.status = .running; $0.output = plan }
        Task {
            do {
                let base = try await Shell.run("git", ["rev-parse", "HEAD"], cwd: repo.url).trimmingCharacters(in: .whitespacesAndNewlines)
                let wt = try await JobWorktree.make(repo: repo.url, name: "implement-\(id.prefix(8))", from: base)
                updateRun(id) { $0.branch = wt.branch; $0.worktree = wt.path.path; $0.base = base; $0.pushTo = nil }
                let r = try await JobRunner.run(JobPrompts.implement(task: run.task ?? "", plan: plan, runID: "r-" + String(id.prefix(6)), wiki: wiki).asking(), kind: .implement, repo: repo.url,
                                                provider: provider, budgetUSD: budget, cwd: wt.path, write: true, grants: run.grants) { e in Task { @MainActor in self.appendJobEvent(id, e) } }
                let made = await JobWorktree.result(at: wt.path, base: base)
                updateRun(id) { $0.status = .done; $0.output = Self.writeSummary(r.text, wt.branch, made.commits, made.stat, nil); $0.model = r.model; $0.costUSD = prior + (r.cost ?? 0); $0.denials = r.denials; $0.finishedAt = .now }
                agentSpend += r.cost ?? 0
            } catch {
                let msg = (error as? AgentScanError)?.errorDescription ?? error.localizedDescription
                updateRun(id) { $0.status = .failed; $0.error = String(msg.split(separator: "\n").first ?? "The job failed."); $0.finishedAt = .now }
            }
            drainQueue()
        }
    }

    /// Stops a running run. Its agent is ended at once; what it had already written stays in its worktree.
    func stopRun(_ id: String) {
        if jobRun(id)?.external != nil { finishExternal(id); return }       // work in another tool: stop watching it, the tool is yours to close
        guard let t = runTasks[id] else { return }
        stopped.insert(id); t.cancel()
    }

    func rejectPlan(_ id: String) { updateRun(id) { $0.status = .failed; $0.error = "You declined the plan."; $0.finishedAt = .now } }

    /// What a write job leaves behind, as markdown: the agent's own summary, then the branch, the commits and how to take them.
    static func writeSummary(_ text: String, _ branch: String, _ commits: [String], _ stat: String, _ prHead: String?) -> String {
        var s = JobOutput.markdown(from: text) + "\n\n---\n\n**Branch** `\(branch)`\n\n"
        if commits.isEmpty { return s + "The agent made no commits, so there is nothing to push." }
        s += commits.map { "- `\($0.prefix(7))` \($0.dropFirst(8))" }.joined(separator: "\n") + (stat.isEmpty ? "" : "\n\n\(stat)")
        if let h = prHead { s += "\n\nTo update the pull request, run `git push origin \(branch):\(h)` from the worktree." }
        else { s += "\n\nNothing was pushed. Review the branch, then push it and open a pull request." }
        return s
    }

    /// The pages of the most recent finished wiki run.
    /// The wiki's pages. They are read from its vault, a folder of Markdown notes that Obsidian opens; until a vault has been written,
    /// they come from the last finished wiki run.
    var wikiPages: [WikiPage] { vaultPages.isEmpty ? lastWikiRunPages : vaultPages }
    var lastWikiRunPages: [WikiPage] { jobRuns.first { $0.kind == .wiki && $0.status == .done }.flatMap(\.output).map(WikiPages.decode) ?? [] }
    /// What is in the vault now. Read when the repository's runs load, after a build, and when the Wiki page appears.
    var vaultPages: [WikiPage] = []
    /// Keep the vault in the repository (`docs/wiki`), where the team and agents get it and it shows up as changes to commit; or on this Mac.
    var wikiVaultInRepo: Bool = UserDefaults.standard.bool(forKey: "wikiVaultInRepo") {
        didSet { UserDefaults.standard.set(wikiVaultInRepo, forKey: "wikiVaultInRepo") }
    }

    /// Adds a step to a run's conversation as it happens. Steps and the words being written arrive many times a second; they are gathered and applied
    /// together five times a second, because every change to `jobRuns` redraws whatever shows runs. Not saved until the run ends, so a long run
    /// doesn't rewrite the file on every step.
    func appendJobEvent(_ id: String, _ event: JobEvent) {
        pendingEvents[id, default: []].append(event)
        guard !eventFlushScheduled else { return }
        eventFlushScheduled = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            self.flushJobEvents()
        }
    }
    @ObservationIgnored private var pendingEvents: [String: [JobEvent]] = [:]
    @ObservationIgnored private var eventFlushScheduled = false

    /// Applies what has arrived, in order. A running run's steps and live words go to that run's own `LiveEvents`, not into `jobRuns`: a page that shows
    /// some other run, or the list, reads `jobRuns` and must not be redrawn five times a second because an agent somewhere is working. They are merged
    /// into the run when it stops. Called on a timer, and before a run's own fields change so the two never get out of order.
    func flushJobEvents() {
        eventFlushScheduled = false
        guard !pendingEvents.isEmpty else { return }
        let batch = pendingEvents; pendingEvents = [:]
        for (id, events) in batch {
            let store: LiveEvents
            if let s = liveEvents[id] { store = s } else { store = LiveEvents(); liveEvents[id] = store }
            let saved = jobRuns.first { $0.id == id }?.events.count ?? 0
            var reply = store.reply
            var kept: [JobEvent] = []
            for e in events {
                // Words still being written are shown, not kept: the whole message follows as a step of its own.
                reply.take(e, keepSteps: false)
                if e.kind != .partial, saved + store.events.count + kept.count < JobStream.maxEvents { kept.append(e) }
            }
            store.reply = reply
            if !kept.isEmpty { store.events.append(contentsOf: kept) }
        }
    }

    /// Every step of a run: what was saved, and what it has done since it started running. Reading this in a view makes the view follow that run only.
    func events(of run: JobRun) -> [JobEvent] {
        guard let live = liveEvents[run.id] else { return run.events }
        return run.events + live.events
    }
    /// The words being written right now by a running run.
    func liveReply(_ id: String) -> LiveReply? { liveEvents[id]?.reply }

    @ObservationIgnored var liveEvents: [String: LiveEvents] = [:]

    /// The numbers behind a PR visual: what the app already knows, plus the file list if it hasn't been read yet.
    private func reportFacts(for pr: PullRequest, context ctx: JobContext, repoURL: URL) async -> PRReportFacts {
        let detail: PRDetail? = prDetails[pr.number] != nil ? prDetails[pr.number] : try? await GitHubClient(repoURL: repoURL).detail(number: pr.number)
        var f = PRReportFacts(number: pr.number, title: pr.title, author: pr.author, base: pr.base, head: pr.head,
                              additions: pr.additions, deletions: pr.deletions, commits: ctx.commits.count)
        f.files = (detail?.risk ?? []).map { PRReportFacts.File(path: $0.path, additions: $0.additions, deletions: $0.deletions, category: $0.category, score: $0.score) }
        f.checks = switch pr.checks { case .passing: "Passing"; case .failing: "Failing"; case .pending: "Running"; case .none: "None reported" }
        f.review = switch pr.review { case .approved: "Approved"; case .changesRequested: "Changes requested"; case .required: "Review required"; case .none: "No review yet" }
        f.isDraft = pr.isDraft
        f.risk = prRisks[pr.number]
        if let st = stacks.first(where: { $0.isStacked && $0.entries.contains { $0.pr.number == pr.number } }) {
            f.stack = st.entries.map { .init(number: $0.pr.number, title: $0.pr.title, current: $0.pr.number == pr.number) }
        }
        // The code shown in the report comes from the diff, so make sure it is here.
        if let patches = prPatches[pr.number], !patches.isEmpty { f.diffs = patches }
        else if let text = try? await GitHubClient(repoURL: repoURL).patch(number: pr.number) { f.diffs = DiffParser.parse(text); prPatches[pr.number] = f.diffs }
        f.clashes = conflicts.filter { $0.involves(pr.number) && !$0.realFiles.isEmpty && !isVerifiedClean($0) }.prefix(6).map { c in
            PRReportFacts.Clash(number: c.other(than: pr.number), title: pullRequests.first { $0.number == c.other(than: pr.number) }?.title ?? "", files: c.realFiles.map(\.path))
        }
        return f
    }

    func deleteRun(_ id: String) {
        jobRuns.removeAll { $0.id == id }
        if selectedJobID == id { selectedJobID = nil }
        saveJobs()
    }

    func record(_ id: String, _ post: JobRun.Post) { updateRun(id) { $0.posts.append(post) } }

    /// Posts markdown to the PR as a comment.
    func postJobComment(_ run: JobRun, body: String) async -> String? {
        guard let repo, let n = run.prNumber, !jobPosting.contains(run.id) else { return nil }
        jobPosting.insert(run.id); defer { jobPosting.remove(run.id) }
        do {
            let link = try await GitHubClient(repoURL: repo.url).comment(number: n, body: Redactor.redact(body))
            record(run.id, .init(kind: "comment", url: link ?? prURL(n)?.absoluteString)); toast(.success, "Comment posted", "On \(Theme.prNumber(n))."); return nil
        } catch { return String(error.localizedDescription.split(separator: "\n").first ?? "GitHub refused the comment.") }
    }

    /// Replaces the PR's description.
    func applyJobDescription(_ run: JobRun, body: String) async -> String? {
        guard let repo, let n = run.prNumber, !jobPosting.contains(run.id) else { return nil }
        jobPosting.insert(run.id); defer { jobPosting.remove(run.id) }
        do {
            try await GitHubClient(repoURL: repo.url).setBody(number: n, body: Redactor.redact(body))
            record(run.id, .init(kind: "description", url: prURL(n)?.absoluteString)); toast(.success, "Description updated", "On \(Theme.prNumber(n))."); return nil
        } catch { return String(error.localizedDescription.split(separator: "\n").first ?? "GitHub refused the change.") }
    }

    /// Publishes the captured image to the repo's preview branch and comments on the PR with it.
    func postPreview(_ run: JobRun, png: Data, text: String) async -> String? {
        guard let repo, let n = run.prNumber, !jobPosting.contains(run.id) else { return nil }
        jobPosting.insert(run.id); defer { jobPosting.remove(run.id) }
        // The owner/name is normally read when the repository opens; if it wasn't, read it now rather than fail.
        if githubSlug == nil { githubSlug = await repo.remoteSlug().flatMap(GitHubClient.slug(fromRemote:)) }
        guard let slug = githubSlug else { return "This repository has no GitHub remote, so there is nowhere to post the preview." }
        let gh = GitHubClient(repoURL: repo.url)
        do {
            let url = try await PreviewPublisher.publish(png: png, path: PreviewPublisher.path(prNumber: n), slug: slug,
                                                         message: "Preview of #\(n)", gh: gh.gh)
            let link = try await gh.comment(number: n, body: PreviewPublisher.commentBody(title: "PR preview", text: text, image: url))
            record(run.id, .init(kind: "preview", url: link ?? prURL(n)?.absoluteString)); toast(.success, "Preview posted", "On \(Theme.prNumber(n))."); return nil
        } catch { return String(error.localizedDescription.split(separator: "\n").first ?? "GitHub refused the preview.") }
    }

    // MARK: Risk

    /// Reads each open PR's file list (four at a time) and labels it. Labels appear one by one; nothing here is sent to a model.
    func scanRisk() async {
        guard let repo, !Snapshot.active else { return }
        riskToken += 1
        let token = riskToken
        riskScanning = true
        defer { if token == riskToken { riskScanning = false } }
        if fileHistory == nil {
            let base = fleetBase.isEmpty ? await FleetScanner.defaultBase(of: repo) : fleetBase
            fileHistory = await repo.fileHistory(base: base)
        }
        let todo = pullRequests.sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }.prefix(100).map(\.number)
        riskTotal = todo.count; riskDone = 0
        let gh = GitHubClient(repoURL: repo.url)
        var queue = todo.filter { prDetails[$0] == nil }[...]
        recomputeRisks()
        recomputeConflicts()
        riskDone = todo.count - queue.count
        await withTaskGroup(of: (Int, PRDetail?).self) { group in
            func next() { if let n = queue.popFirst() { group.addTask { (n, try? await gh.detail(number: n)) } } }
            for _ in 0..<4 { next() }
            while let (n, d) = await group.next() {
                guard token == riskToken else { group.cancelAll(); return }
                if let d { prDetails[n] = d; recomputeRisk(n) }
                riskDone += 1
                if riskDone % 10 == 0 { recomputeConflicts() }
                next()
            }
        }
        recomputeConflicts()
    }

    private var agentCacheURL: URL? {
        guard let root = worktrees.first?.path ?? repo?.url.path else { return nil }
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("forkhand/agent-scans-\(SessionIndexer.encode(root)).json")
    }

    private func loadAgentCache() {
        guard !agentCacheLoaded else { return }
        agentCacheLoaded = true
        guard let url = agentCacheURL, let data = try? Data(contentsOf: url) else { return }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        if let m = try? dec.decode([Int: AgentVerdict].self, from: data) { agentVerdicts = m }
    }

    private func saveAgentCache() {
        guard let url = agentCacheURL else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(agentVerdicts) { try? data.write(to: url, options: .atomic) }
    }

    /// A pull request's identity for caching: its number and when it last changed (a push changes it).
    private func scanKey(_ pr: PullRequest) -> String { "\(pr.number)@\(Int(pr.updatedAt?.timeIntervalSince1970 ?? 0))" }

    func hasFreshVerdict(_ pr: PullRequest) -> Bool { agentVerdicts[pr.number]?.key == scanKey(pr) }

    /// Scans the newest open PRs that have no up-to-date verdict, two at a time. Stops at the first sign-in problem.
    func scanWithAgents() async {
        guard agentScanEnabled, !Snapshot.active else { return }
        loadAgentCache()
        let todo = pullRequests.filter { !$0.isDraft && !hasFreshVerdict($0) }
            .sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
            .prefix(agentScanLimit).map(\.number)
        recomputeRisks()
        var active: [Task<Void, Never>] = []
        for n in todo {
            if agentScanError != nil { break }
            if active.count >= 2 { await active.removeFirst().value }
            active.append(Task { await self.scanWithAgent(n) })
        }
        for t in active { await t.value }
    }

    /// Scans the given PRs, two at a time, whether or not automatic scanning is on. Used by "Scan visible" in the PR tables.
    func scanPRs(_ numbers: [Int]) async {
        loadAgentCache()
        agentScanError = nil
        var active: [Task<Void, Never>] = []
        for n in numbers {
            if agentScanError != nil { break }
            if active.count >= 2 { await active.removeFirst().value }
            active.append(Task { await self.scanWithAgent(n) })
        }
        for t in active { await t.value }
    }

    /// Scans one pull request now (also used by the Rescan button).
    func scanWithAgent(_ number: Int) async {
        guard let repo, let pr = pullRequests.first(where: { $0.number == number }), !agentScanning.contains(number) else { return }
        loadAgentCache()
        agentScanning.insert(number)
        defer { agentScanning.remove(number) }
        let gh = GitHubClient(repoURL: repo.url)
        do {
            let diff = try await gh.patch(number: number)
            let verdict = try await AgentScanner.scan(title: pr.title, base: pr.base, diff: diff, key: scanKey(pr), repo: repo.url, provider: scanProvider,
                                                    budgetUSD: agentScanBudget, timeout: TimeInterval(agentScanTimeoutMinutes * 60))
            agentVerdicts[number] = verdict
            agentSpend += verdict.costUSD ?? 0
            agentScanError = nil
            recordScan(pr, verdict)
            saveAgentCache()
            recomputeRisk(number)
        } catch let e as AgentScanError {
            switch e { case .notSignedIn, .notInstalled, .noKey: agentScanError = e.localizedDescription; default: break }
            if case .failed = e { lastAgentFailure[number] = e.localizedDescription }
            if case .badOutput = e { lastAgentFailure[number] = e.localizedDescription }
            if case .timedOut = e { lastAgentFailure[number] = e.localizedDescription }
        } catch { lastAgentFailure[number] = error.localizedDescription }
    }
    var lastAgentFailure: [Int: String] = [:]

    /// A background risk scan is a run like any other, so the ledger counts what it cost.
    private func recordScan(_ pr: PullRequest, _ v: AgentVerdict) {
        loadJobs()
        var run = JobRun(kind: .riskScan, prNumber: pr.number, title: "\(JobKind.riskScan.title) · \(Theme.prNumber(pr.number))")
        run.pr = PRSummary(pr); run.status = .done; run.finishedAt = .now; run.model = v.model; run.costUSD = v.costUSD
        run.output = ([v.summary] + v.findings.map { "- **\($0.title)** (\($0.severity)): \($0.detail)" }).joined(separator: "\n\n")
        jobRuns.insert(run, at: 0); saveJobs()
    }

    /// Posts the agent's scan to the PR as a review, as the signed-in `gh` user. Remembers that it was posted.
    func postReview(number: Int, body: String, event: ReviewComposer.Event) async -> String? {
        guard let repo, !reviewPosting.contains(number) else { return nil }
        reviewPosting.insert(number)
        defer { reviewPosting.remove(number) }
        do {
            try await GitHubClient(repoURL: repo.url).postReview(number: number, body: body, event: event)
            agentVerdicts[number]?.postedAt = .now
            saveAgentCache()
            recomputeRisk(number)
            return nil
        } catch { return String(error.localizedDescription.split(separator: "\n").first ?? "GitHub refused the review.") }
    }

    func recomputeConflicts() {
        conflicts = ConflictRadar.compute(prs: pullRequests, files: prDetails.mapValues(\.files))
    }

    /// How many other open PRs this one is likely to conflict with. A pair that a real merge showed to be clean doesn't count.
    func conflictCount(for number: Int) -> Int {
        conflicts.filter { $0.involves(number) && !$0.realFiles.isEmpty && !isVerifiedClean($0) }.count
    }

    func isVerifiedClean(_ c: PRConflict) -> Bool { conflictChecks[c.id]?.outcome == .clean }

    /// Merges the two heads in memory (`git merge-tree`) and records whether they really conflict. Nothing is checked out.
    func checkConflict(_ c: PRConflict) async {
        guard let repo, !conflictChecking.contains(c.id),
              let pa = pullRequests.first(where: { $0.number == c.a }), let pb = pullRequests.first(where: { $0.number == c.b }) else { return }
        conflictChecking.insert(c.id)
        defer { conflictChecking.remove(c.id) }
        async let ra = repo.ensurePRRef(number: pa.number, head: pa.head)
        async let rb = repo.ensurePRRef(number: pb.number, head: pb.head)
        let (a, b) = await (ra, rb)
        guard let a, let b else {
            conflictChecks[c.id] = ConflictCheck(outcome: .couldNotCheck("A branch isn't available locally and couldn't be fetched."), checkedAt: .now)
            return
        }
        conflictChecks[c.id] = ConflictCheck(outcome: await repo.mergeConflicts(a, b), checkedAt: .now)
    }

    func recomputeRisks() { for p in pullRequests { recomputeRisk(p.number) } }

    func recomputeRisk(_ number: Int) {
        guard let pr = pullRequests.first(where: { $0.number == number }), let d = prDetails[number] else { return }
        let linked = SessionLinker.sessions(in: sessions, forPR: number, branch: pr.head)
        let evidence = linked.isEmpty ? nil : IntentEvidence.build(sessions: linked, prFiles: d.files.map(\.path))
        let verdict = agentVerdicts[number].flatMap { $0.key == scanKey(pr) ? $0 : nil }
        prRisks[number] = PRRiskScorer.score(.init(files: d.files, history: fileHistory, checks: pr.checks, mergeable: pr.mergeable,
                                                  isDraft: pr.isDraft, evidence: evidence, isAgentAuthored: pr.agent != nil))?.withAgent(verdict)
    }

    // MARK: Sessions

    private var sessionCacheURL: URL? {
        guard let root = worktrees.first?.path ?? repo?.url.path else { return nil }
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("forkhand/sessions-\(SessionIndexer.encode(root)).json")
    }

    /// Indexes this repository's transcripts (and its worktrees'). Quick after the first run: unchanged files come from the cache.
    func loadSessions() async {
        guard let repo, !sessionsLoading, !Snapshot.active else { return }
        sessionsLoading = true
        defer { sessionsLoading = false; sessionsLoaded = true }
        let root = worktrees.first?.path ?? repo.url.path
        let extra = worktrees.map(\.path)
        let url = sessionCacheURL
        if sessionCache.isEmpty, let url { sessionCache = await Task.detached { SessionIndexer.loadCache(from: url) }.value }
        let dirs = SessionIndexer.transcriptDirs(forRepoRoot: root, extraPaths: extra)
        let result = await SessionIndexer.refresh(dirs: dirs, cache: sessionCache)
        sessionCache = result.cache
        sessions = result.sessions
        recomputeRisks()
        if let url, result.scanned + result.resumed > 0 { let c = result.cache; Task.detached { SessionIndexer.saveCache(c, to: url) } }
    }

    // MARK: Fleet

    func fleetStatus(_ e: FleetEntry) -> FleetStatus {
        Fleet.status(e, running: AgentProcesses.match(fleetRunning, worktree: e.path) != nil,
                     hasOpenPR: e.branch.map { b in pullRequests.contains { $0.head == b } } ?? false,
                     trustRemoteGone: !fleetPRDataOK)
    }

    func runningAgent(in e: FleetEntry) -> AgentProcesses.Running? { AgentProcesses.match(fleetRunning, worktree: e.path) }

    func openPR(for e: FleetEntry) -> PullRequest? { e.branch.flatMap { b in pullRequests.first { $0.head == b } } }

    func prURL(_ number: Int) -> URL? { githubSlug.flatMap { URL(string: "https://github.com/\($0)/pull/\(number)") } }

    /// Inspects every worktree. Rows appear as each one finishes, then the merge status of deleted branches is settled.
    func loadFleet() async {
        guard let repo else { return }
        fleetToken += 1
        let token = fleetToken
        fleetLoading = true; fleetDone = 0; fleetTotal = 0
        fleet = []
        defer { if token == fleetToken { fleetLoading = false } }

        githubSlug = await repo.remoteSlug().flatMap(GitHubClient.slug(fromRemote:))
        fleetBase = await FleetScanner.defaultBase(of: repo)
        async let procs = AgentProcesses.scan()
        let gh = GitHubClient(repoURL: repo.url)
        let merged = try? await gh.mergedBranches()
        fleetPRDataOK = merged != nil
        fleetMergedPRs = merged ?? [:]
        guard token == fleetToken else { return }

        fleetRunning = await procs
        var scanned = await FleetScanner.scan(repo: repo, base: fleetBase, mergedPRs: fleetMergedPRs) { [weak self] entry, done, total in
            Task { @MainActor in
                guard let self, token == self.fleetToken else { return }
                self.fleet.append(entry); self.fleetDone = done; self.fleetTotal = total
            }
        }
        guard token == fleetToken else { return }
        if fleetPRDataOK { scanned = await FleetScanner.settleDeletedBranches(scanned, gh: gh) }
        guard token == fleetToken else { return }
        fleet = scanned
        fleetScannedAt = .now
    }

    /// Removes worktree folders (never branches or commits). Git refuses anything with uncommitted changes.
    func removeWorktrees(_ paths: [String]) async {
        guard let repo else { return }
        var failed: [String] = []
        for p in paths {
            do { try await repo.removeWorktree(path: p) }
            catch { failed.append("\(URL(fileURLWithPath: p).lastPathComponent): \(String(error.localizedDescription.split(separator: "\n").first ?? ""))") }
        }
        if !failed.isEmpty {
            failure = AppFailure(title: "Couldn't remove \(failed.count) worktree\(failed.count == 1 ? "" : "s")", message: failed.joined(separator: "\n"))
        }
        await reload()
        await loadFleet()
    }

    func pruneMissingWorktrees() async {
        guard let repo else { return }
        do { try await repo.pruneWorktrees() } catch { fail("Couldn't clear stale worktree records", error) }
        await reload()
        await loadFleet()
    }

    func loadPullRequests() async {
        guard let repo else { return }
        prLoading = true; prError = nil
        defer { prLoading = false }
        let gh = GitHubClient(repoURL: repo.url)
        do {
            let prs = try await gh.openPullRequests(includeChecks: false)
            pullRequests = prs
            stacks = StackDetector.stacks(from: prs)
        } catch {
            pullRequests = []; stacks = []
            prError = error.localizedDescription
            return
        }
        if let withChecks = try? await gh.openPullRequests(limit: 60, includeChecks: true) {
            let byNumber = Dictionary(uniqueKeysWithValues: withChecks.map { ($0.number, $0) })
            pullRequests = pullRequests.map { p in byNumber[p.number].map { p.withChecks($0.checks, mergeable: $0.mergeable) } ?? p }
            stacks = StackDetector.stacks(from: pullRequests)
        }
        Task { await loadLocalWork() }
        Task { await refreshFeedbackSummaries() }
        Task { await scanRisk(); await scanWithAgents() }
    }

    func select(commit hash: String?) async {
        selectedCommit = hash
        guard let repo, let hash else { files = []; return }
        // Debounce so holding an arrow key doesn't spawn a `git show` per row.
        try? await Task.sleep(for: .milliseconds(90))
        guard selectedCommit == hash else { return }
        let patch = (try? await repo.show(hash)) ?? ""
        guard selectedCommit == hash else { return }
        files = DiffParser.parse(patch)
    }

    func fail(_ title: String, _ error: Error) {
        let text = error.localizedDescription
        failure = AppFailure(title: title, message: text, advice: GitAdviser.advise(text))
    }

    func stage(_ f: FileChange) async { await mutate("Couldn't stage the file") { try await $0.stage(f.path) } }
    func unstage(_ f: FileChange) async { await mutate("Couldn't unstage the file") { try await $0.unstage(f.path) } }
    func commit() async {
        guard let repo else { return }
        let included = changes.filter { selection[$0.path] != nil }
        guard !included.isEmpty else { return }
        var msg = commitSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        if msg.isEmpty { msg = commitSummaryPlaceholder }
        let body = commitDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if !body.isEmpty { msg += "\n\n" + body }
        if !coAuthors.isEmpty { msg += "\n\n" + coAuthors.map { "Co-authored-by: " + $0 }.joined(separator: "\n") }
        let sel = selection, files = changes
        do { try await repo.commit(message: msg, files: files, selection: sel) } catch { fail("Commit failed", error); await reload(); return }
        commitSummary = ""; commitDescription = ""; coAuthors = []
        toast(.success, "Committed to \(currentBranch ?? "HEAD")", included.count == 1 ? included[0].path : "\(included.count) files")
        await reload()
    }
    /// Moves the commit selection by `delta` rows (keyboard navigation).
    func moveSelection(_ delta: Int) async {
        guard !rows.isEmpty else { return }
        let cur = rows.firstIndex { $0.id == selectedCommit }
        let next = cur.map { min(max($0 + delta, 0), rows.count - 1) } ?? (delta > 0 ? 0 : rows.count - 1)
        await selectRow(at: next)
    }

    func selectRow(at index: Int) async {
        guard rows.indices.contains(index) else { return }
        let id = rows[index].id
        scrollCentered = false
        scrollTarget = id
        selectedCommit = id           // immediate highlight; patch loads after the debounce
        await select(commit: id)
    }

    // Flags stay set through the refresh that follows, so the spinner lasts until the UI shows the new state.
    func pull() async {
        pulling = true
        defer { pulling = false }
        await mutate("Pull failed") { try await $0.pull() }
    }

    func push() async {
        pushing = true
        defer { pushing = false }
        await mutate("Push failed") { try await $0.push() }
    }

    /// Shows what a pull would bring in. The list appears at once from the refs we already have, then a fetch
    /// refreshes it, so the preview reflects the remote as it is now and not as of the last fetch.
    func loadPullPreview() async {
        guard let repo else { return }
        pullPreviewToken += 1
        let token = pullPreviewToken
        pullPreviewError = nil
        defer { if token == pullPreviewToken { pullPreviewChecking = false; pullPreviewLoaded = true } }

        pullPreview = try? await repo.pullPreview()
        guard token == pullPreviewToken else { return }
        pullPreviewLoaded = true
        pullPreviewChecking = true
        do { try await repo.fetchUpstream() }
        catch {
            pullPreviewError = String(error.localizedDescription.split(separator: "\n").first ?? "Fetch failed")
        }
        guard token == pullPreviewToken else { return }
        pullPreview = try? await repo.pullPreview()
        if let p = pullPreview { behind = p.totalCommits; ahead = p.ahead }
        lastFetch = await repo.lastFetch()
    }
    func createBranch(_ name: String) async {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        await mutate("Couldn't create the branch") { try await $0.createBranch(n) }
    }

    /// Selects and scrolls to the commit a branch points at (if it is in the loaded history).
    func jump(to branch: Branch) async {
        guard let row = rows.first(where: { $0.commit.refs.contains { $0.name == branch.name } }) else { return }
        section = .history
        scrollCentered = true
        scrollTarget = row.id
        await select(commit: row.id)
    }

    /// Opens a worktree by path (used by the "Open worktree" button in error hints).
    func openWorktree(path: String) async {
        failure = nil
        await open(URL(fileURLWithPath: path))
    }

    func fetch() async {
        fetching = true
        defer { fetching = false }
        await mutate("Fetch failed") { try await $0.fetch() }
    }

    // MARK: Commit actions (History context menu)

    func setHistoryScope(_ scope: HistoryScope) async {
        historyScope = scope
        selectedCommit = nil; files = []
        await reload()
    }

    func revertCommit(_ sha: String) async { await mutate("Couldn't revert that commit") { try await $0.revert(sha) } }
    func cherryPickCommit(_ sha: String) async { await mutate("Couldn't cherry-pick that commit") { try await $0.cherryPick(sha) } }
    func checkoutCommit(_ sha: String) async { await mutate("Couldn't check out that commit") { try await $0.checkoutDetached(sha) } }
    func amendCommit(message: String) async { await mutate("Couldn't amend the commit") { try await $0.amend(message: message) } }
    func resetBranch(to sha: String, mode: ResetMode) async { await mutate("Couldn't reset the branch") { try await $0.reset(to: sha, mode: mode) } }
    func createBranch(_ name: String, at sha: String, checkout: Bool) async { await mutate("Couldn't create the branch") { try await $0.createBranch(name, at: sha, checkout: checkout) } }
    func createTag(_ name: String, at sha: String, message: String?) async { await mutate("Couldn't create the tag") { try await $0.createTag(name, at: sha, message: message) } }

    func copyToPasteboard(_ text: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }
    func commitURL(_ sha: String) -> URL? { githubSlug.flatMap { URL(string: "https://github.com/\($0)/commit/\(sha)") } }

    /// What a sheet needs to warn about before it rewrites or discards anything.
    struct CommitFacts { var message = ""; var onRemote = false; var commitsUndone = 0; var dirty = false }
    func commitFacts(_ sha: String) async -> CommitFacts {
        guard let repo else { return CommitFacts() }
        async let m = repo.fullMessage(of: sha), r = repo.isOnRemote(sha), n = repo.commitsAheadOfTarget(sha), d = repo.isDirty()
        return await CommitFacts(message: m, onRemote: r, commitsUndone: n, dirty: d)
    }
    func isValidBranchName(_ n: String) async -> Bool { await repo?.isValidBranchName(n) ?? false }
    func isValidTagName(_ n: String) async -> Bool { await repo?.isValidTagName(n) ?? false }

    func checkout(_ b: Branch) async {
        // A remote branch `origin/x` is checked out as `x`, which git sets up to track it.
        let name = b.isRemote ? String(b.name.drop(while: { $0 != "/" }).dropFirst()) : b.name
        await mutate("Couldn't check out \(name)") { try await $0.checkout(name) }
    }

    func mutate(_ title: String, _ op: (GitRepository) async throws -> Void) async {
        guard let repo else { return }
        do { try await op(repo) } catch { fail(title, error); return }
        await reload()
    }

    /// The diff for one working-tree file. `git diff` prints nothing for files git doesn't track yet,
    /// so those are shown as all-additions from their contents instead of looking like an empty change.
    /// What a commit of this file would contain: its change against the last commit.
    func workingDiff(path: String, untracked: Bool) async -> FileDiff {
        guard let repo else { return FileDiff(path: path, additions: 0, deletions: 0, text: "") }
        if untracked { return await fileDiff(path: path, staged: false, untracked: true) }
        let text = await repo.headDiff(path: path)
        return DiffParser.parse(text).first ?? FileDiff(path: path, additions: 0, deletions: 0, text: "")
    }

    func fileDiff(path: String, staged: Bool, untracked: Bool) async -> FileDiff {
        let empty = FileDiff(path: path, additions: 0, deletions: 0, text: "")
        guard let repo else { return empty }
        if untracked {
            let url = repo.url.appendingPathComponent(path)
            let data = await Task.detached { try? Data(contentsOf: url) }.value
            if let data, data.count <= 2_000_000, !data.contains(0), let text = String(data: data, encoding: .utf8) {
                return DiffParser.addition(path: path, contents: text)
            }
            return FileDiff(path: path, additions: 0, deletions: 0, text: "", status: .added, isBinary: true)
        }
        let text = (try? await repo.diff(path: path, staged: staged)) ?? ""
        return DiffParser.parse(text).first ?? empty
    }
}
