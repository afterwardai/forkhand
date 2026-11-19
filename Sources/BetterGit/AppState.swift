import SwiftUI
import AppKit
import BetterGitCore

/// The commit-menu actions that need a form before they run.
enum CommitSheet: Identifiable {
    case amend(String), reset(String), branch(String), tag(String)
    var id: String {
        switch self { case .amend(let s): "amend-\(s)"; case .reset(let s): "reset-\(s)"; case .branch(let s): "branch-\(s)"; case .tag(let s): "tag-\(s)" }
    }
    var sha: String { switch self { case .amend(let s), .reset(let s), .branch(let s), .tag(let s): s } }
}

enum Section: String, CaseIterable, Identifiable {
    case inbox = "Inbox", history = "History", changes = "Changes", stacks = "PR Stacks", owners = "Owners", agents = "Agents", activity = "Activity", jobs = "Jobs", settings = "Settings"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .inbox: "tray.full"
        case .history: "point.3.connected.trianglepath.dotted"
        case .changes: "square.and.pencil"
        case .stacks: "square.stack.3d.up"
        case .owners: "person.2"
        case .agents: "cpu"
        case .activity: "chart.bar.xaxis"
        case .jobs: "wand.and.stars"
        case .settings: "gearshape"
        }
    }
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
    var section: Section = .history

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

    var pullRequests: [PullRequest] = []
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
    var fleet: [FleetEntry] = []
    var fleetRunning: [AgentProcesses.Running] = []
    var fleetMergedPRs: [String: GitHubClient.MergedPR] = [:]
    var fleetPRDataOK = true
    var fleetBase = ""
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
    var jobRuns: [JobRun] = []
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
    var githubUser: String?
    var inboxMergedHeads: Set<String> = []
    var inboxLoading = false
    var inboxDismissed: [String: Date] = {
        let raw = UserDefaults.standard.dictionary(forKey: "inboxDismissed") as? [String: Double] ?? [:]
        return raw.mapValues { Date(timeIntervalSince1970: $0) }
    }()
    var prDetails: [Int: PRDetail] = [:]
    var prComments: [Int: [InlineComment]] = [:]
    var prPatches: [Int: [FileDiff]] = [:]
    var prDetailLoading: Set<Int> = []
    var prDetailError: [Int: String] = [:]

    var dataVersion = 0                   // bumped on every reload so dependent pages refetch
    var newBranchName = ""
    var loading = false
    var commitMessage = ""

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
            remember(r.url.path)
            await reload()
        } catch {
            failure = AppFailure(title: "Couldn't open repository", message: "\(url.path) is not a git repository.")
            forget(url.path)
        }
    }

    private func remember(_ path: String) {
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
        guard let ctx = inboxContext else { return [] }
        let all = InboxBuilder.build(prs: pullRequests, worktrees: fleet.map { ($0, fleetStatus($0)) }, context: ctx)
        return InboxBuilder.visible(all, dismissed: inboxDismissed)
    }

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

    // MARK: Jobs

    private var jobsURL: URL? { (worktrees.first?.path ?? repo?.url.path).map { JobStore.fileURL(forRepoRoot: $0) } }

    func loadJobs() {
        guard !jobsLoaded, !Snapshot.active, let url = jobsURL else { return }
        jobsLoaded = true
        jobRuns = JobStore.load(from: url)
    }

    private func saveJobs() { if let url = jobsURL { JobStore.save(jobRuns, to: url) } }

    private func updateRun(_ id: String, _ change: (inout JobRun) -> Void) {
        guard let i = jobRuns.firstIndex(where: { $0.id == id }) else { return }
        change(&jobRuns[i]); saveJobs()
    }

    /// The PR a run is about: the one saved with it, or, for runs saved before that, the open PR with that number.
    func prSummary(for run: JobRun) -> PRSummary? {
        run.pr ?? run.prNumber.flatMap { n in pullRequests.first { $0.number == n }.map(PRSummary.init) }
    }

    func jobRun(_ id: String?) -> JobRun? { id.flatMap { id in jobRuns.first { $0.id == id } } }

    /// What the app already worked out about a PR, so a job doesn't have to rediscover it.
    private func riskSummary(_ n: Int) -> String {
        guard let r = state_prRisk(n) else { return "" }
        var lines = ["Risk: \(r.tier.title) (file signals \(r.score))."]
        lines += r.signals.prefix(5).map { "- \($0.points > 0 ? "+" : "")\($0.points) \($0.title): \($0.detail)" }
        lines += r.floors.prefix(3).map { "- Needs a person: \($0)" }
        if let a = r.agent { lines.append("A previous scan said: \(a.summary)") }
        return lines.joined(separator: "\n")
    }
    private func state_prRisk(_ n: Int) -> PRRisk? { prRisks[n] }

    private func conflictSummary(_ n: Int) -> String {
        conflicts.filter { $0.involves(n) && !$0.realFiles.isEmpty && !isVerifiedClean($0) }.prefix(6).map { c in
            "#\(c.other(than: n)) (\(c.realFiles.prefix(3).map(\.path).joined(separator: ", ")))"
        }.joined(separator: "; ")
    }

    /// Starts a job and returns its run id at once; the run fills in when the agent finishes. The result opens in the Jobs tab.
    @discardableResult
    func runJob(_ kind: JobKind, pr: PullRequest?) -> String? {
        guard let repo else { return nil }
        loadJobs()
        let title = kind.scope == .pullRequest ? "\(kind.title) · \(Theme.prNumber(pr?.number ?? 0))" : "\(kind.title) · \(repoDisplayName)"
        var run = JobRun(kind: kind, prNumber: pr?.number, title: title)
        if kind.scope == .pullRequest { run.pr = pr.map(PRSummary.init) }
        jobRuns.insert(run, at: 0); selectedJobID = run.id; saveJobs()
        let provider = scanProvider, budget = max(agentScanBudget * 2, 1.0), name = repoDisplayName
        Task {
            do {
                var ctx = JobContext()
                if let pr, kind.scope == .pullRequest {
                    ctx = try await GitHubClient(repoURL: repo.url).jobContext(number: pr.number)
                    ctx.riskSummary = riskSummary(pr.number); ctx.conflictSummary = conflictSummary(pr.number)
                    if kind == .visualizePR { ctx.report = await reportFacts(for: pr, context: ctx, repoURL: repo.url) }
                }
                ctx.repoName = name
                let id = run.id
                let result = try await JobRunner.execute(kind, context: ctx, repoName: name, repo: repo.url, provider: provider, budgetUSD: budget) { event in
                    Task { @MainActor in self.appendJobEvent(id, event) }
                }
                updateRun(run.id) { $0.status = .done; $0.output = result.output; $0.model = result.model; $0.costUSD = result.cost; $0.finishedAt = .now }
                agentSpend += result.cost
            } catch {
                let msg = (error as? AgentScanError)?.errorDescription ?? error.localizedDescription
                updateRun(run.id) { $0.status = .failed; $0.error = String(msg.split(separator: "\n").first ?? "The job failed."); $0.finishedAt = .now }
            }
        }
        return run.id
    }

    /// Adds a step to a run's conversation as it happens. Not saved until the run ends, so a long run doesn't rewrite the file on every step.
    func appendJobEvent(_ id: String, _ event: JobEvent) {
        guard let i = jobRuns.firstIndex(where: { $0.id == id }), jobRuns[i].events.count < JobStream.maxEvents else { return }
        jobRuns[i].events.append(event)
    }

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

    private func record(_ id: String, _ post: JobRun.Post) { updateRun(id) { $0.posts.append(post) } }

    /// Posts markdown to the PR as a comment.
    func postJobComment(_ run: JobRun, body: String) async -> String? {
        guard let repo, let n = run.prNumber, !jobPosting.contains(run.id) else { return nil }
        jobPosting.insert(run.id); defer { jobPosting.remove(run.id) }
        do {
            try await GitHubClient(repoURL: repo.url).comment(number: n, body: Redactor.redact(body))
            record(run.id, .init(kind: "comment", url: prURL(n)?.absoluteString)); return nil
        } catch { return String(error.localizedDescription.split(separator: "\n").first ?? "GitHub refused the comment.") }
    }

    /// Replaces the PR's description.
    func applyJobDescription(_ run: JobRun, body: String) async -> String? {
        guard let repo, let n = run.prNumber, !jobPosting.contains(run.id) else { return nil }
        jobPosting.insert(run.id); defer { jobPosting.remove(run.id) }
        do {
            try await GitHubClient(repoURL: repo.url).setBody(number: n, body: Redactor.redact(body))
            record(run.id, .init(kind: "description", url: prURL(n)?.absoluteString)); return nil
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
            try await gh.comment(number: n, body: PreviewPublisher.commentBody(title: "PR preview", text: text, image: url))
            record(run.id, .init(kind: "preview", url: url.absoluteString)); return nil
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
            .appendingPathComponent("BetterGit/agent-scans-\(SessionIndexer.encode(root)).json")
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
            .appendingPathComponent("BetterGit/sessions-\(SessionIndexer.encode(root)).json")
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
        let msg = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !msg.isEmpty else { return }
        await mutate("Commit failed") { try await $0.commit(message: msg) }
        if failure == nil { commitMessage = "" }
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

    private func mutate(_ title: String, _ op: (GitRepository) async throws -> Void) async {
        guard let repo else { return }
        do { try await op(repo) } catch { fail(title, error); return }
        await reload()
    }

    /// The diff for one working-tree file. `git diff` prints nothing for files git doesn't track yet,
    /// so those are shown as all-additions from their contents instead of looking like an empty change.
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
