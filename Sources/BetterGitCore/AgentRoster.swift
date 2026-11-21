import Foundation

/// The team as you manage it: the agents the app comes with, your changes to them, and the agents you made. Kept in one file for this Mac,
/// since a role you wrote is yours in every repository.
public enum AgentRoster {
    private static let lock = NSLock()
    private static var saved: [FactoryAgent] = []

    /// What was saved: changed built-in agents and your own. Set when the app loads it and whenever you change the team.
    public static func set(_ agents: [FactoryAgent]) { lock.lock(); saved = agents; lock.unlock() }
    public static var all: [FactoryAgent] { lock.lock(); defer { lock.unlock() }; return merged(saved) }
    private static var known: [AgentSkill] = []
    /// The skills found on this Mac, for code that tells an agent about the ones it was given.
    public static var skills: [AgentSkill] { get { lock.lock(); defer { lock.unlock() }; return known } set { lock.lock(); known = newValue; lock.unlock() } }

    /// The built-in agents in their order, each replaced by its saved version when there is one, then your own in the order you made them.
    public static func merged(_ saved: [FactoryAgent]) -> [FactoryAgent] {
        let builtIn = FactoryAgent.builtIn
        let ids = Set(builtIn.map(\.id))
        return builtIn.map { b in saved.first { $0.id == b.id } ?? b } + saved.filter { !ids.contains($0.id) }
    }

    /// An id for a new agent from its name: lower case, words joined by hyphens, and never one that is taken.
    public static func id(for name: String, taken: Set<String>) -> String {
        let words = name.lowercased().split { !($0.isLetter || $0.isNumber) }.map(String.init)
        let base = words.isEmpty ? "agent" : String(words.joined(separator: "-").prefix(32))
        if !taken.contains(base) { return base }
        return (2...).lazy.map { "\(base)-\($0)" }.first { !taken.contains($0) } ?? base
    }

    public static func fileURL(base: URL? = nil) -> URL {
        (base ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("BetterGit", isDirectory: true)).appendingPathComponent("agents.json")
    }
    public static func load(from url: URL) -> [FactoryAgent] {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([FactoryAgent].self, from: $0) } ?? []
    }
    public static func save(_ agents: [FactoryAgent], to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(agents) { try? data.write(to: url, options: .atomic) }
    }
}

/// Work an agent picks up without being asked, when a pull request of yours (or one waiting on you) needs it.
public enum StandingWork: String, CaseIterable, Sendable, Identifiable {
    case reviewRequested, ciFailing, conflicts, changesRequested
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .reviewRequested: "Review pull requests where my review is requested"
        case .ciFailing: "Fix CI on my pull requests when checks go red"
        case .conflicts: "Resolve merge conflicts on my pull requests"
        case .changesRequested: "Address review feedback on my pull requests"
        }
    }
    /// Fixing needs an agent that may edit; reviewing does not.
    public var needsEdit: Bool { self != .reviewRequested }
    public var inbox: InboxKind {
        switch self { case .reviewRequested: .reviewRequested; case .ciFailing: .ciFailing; case .conflicts: .conflicts; case .changesRequested: .changesRequested }
    }
    public func taskTitle(pr: Int) -> String {
        switch self { case .reviewRequested: "Review #\(pr)"; case .ciFailing: "Fix CI on #\(pr)"; case .conflicts: "Resolve conflicts on #\(pr)"; case .changesRequested: "Address feedback on #\(pr)" }
    }
    public func brief(pr: Int, title: String) -> String {
        let what = switch self {
        case .reviewRequested: "Review this pull request. Read every changed line and report what is wrong by severity, with the file and line, and say whether it is safe to merge. Change no code."
        case .ciFailing: "The checks on this pull request are failing. Find the cause in the check output and the code, fix it with the smallest change, run what you can to confirm, and commit. Do not push."
        case .conflicts: "This pull request conflicts with its base branch. Merge the base in, resolve each conflict keeping the intent of both sides, make sure it builds, and commit. Do not push."
        case .changesRequested: "A reviewer asked for changes on this pull request. Read the review comments, make each change that was asked for, and commit. Say which comments you addressed and which you did not, and why. Do not push."
        }
        return "Pull request #\(pr): \(title)\n\(what)"
    }

    public struct Pick: Sendable, Equatable { public let agent: String; public let work: StandingWork; public let pr: Int; public var key: String { "\(agent)|\(work.rawValue)|\(pr)" } }

    /// What the team should pick up now. Each pull request is taken once per kind of work, by the first agent that does that work and isn't
    /// paused, and never again after that (`done`), so a fix that didn't hold is yours to look at rather than tried for ever.
    public static func due(agents: [FactoryAgent], items: [InboxItem], done: Set<String>, limit: Int = 2) -> [Pick] {
        var out = [Pick]()
        for work in allCases {
            guard let agent = agents.first(where: { !$0.isPaused && $0.does(work) }) else { continue }
            for item in items where item.kind == work.inbox {
                guard let n = item.pr?.number, out.count < limit else { continue }
                // Taken once whoever took it, so handing the rule to another agent doesn't start the same work again.
                if done.contains(where: { $0.hasSuffix("|\(work.rawValue)|\(n)") }) { continue }
                out.append(Pick(agent: agent.id, work: work, pr: n))
            }
        }
        return out
    }
}

/// What one agent is doing, has queued and has done, read from the board. Pure, so the staffing page is tested without an app.
public enum AgentDesk {
    public struct Item: Identifiable, Sendable, Hashable {
        public var id: String               // the task's id
        public var title: String
        public var label: String            // the step's number, or the pull request's
        public var context: String          // "Step 2 of 7, Per-key rate limit"
        public var state: FactoryTask.State
        public var question: String?
        public var canStart: Bool
        public var createdAt: Date
        public var settledAt: Date?
        public var cost: Double
        public var costToday: Double
        public var sentBack: Bool           // a reviewer sent this work back to the agent
        public var result: String
        public var runID: String?
        public var goalID: String?
    }
    public enum Status: String, Sendable { case working, needsYou, free, paused }
    public struct Day: Sendable, Equatable { public var done = 0, back = 0 }
    public struct Summary: Sendable {
        public var now: [Item] = [], next: [Item] = [], finished: [Item] = []
        public var status: Status = .free
        public var doneToday = 0, backToday = 0
        public var costToday = 0.0, costWeek = 0.0
        public var week: [Day] = []         // seven days, oldest first, today last
        public init() {}
        public var doneWeek: Int { week.reduce(0) { $0 + $1.done } }
        public var backWeek: Int { week.reduce(0) { $0 + $1.back } }
        /// Of what it finished this week, the share that was work sent back to it.
        public var backRate: Double { doneWeek == 0 ? 0 : Double(backWeek) / Double(doneWeek) }
    }

    public static func job(_ agent: String) -> String { Goals.job(for: agent) }

    /// The agent's tasks, with what the page says about each.
    public static func items(agent: String, tasks: [FactoryTask], goals: [FactoryGoal], runs: [JobRun], now: Date = .now, calendar: Calendar = .current) -> [Item] {
        let today = calendar.startOfDay(for: now)
        return tasks.filter { $0.job == job(agent) || $0.assignee == agent }.map { t in
            let goal = t.goalID.flatMap { id in goals.first { $0.id == id } }
            let step = goal?.plan?.steps.first { $0.n == t.step }
            let mine = runs.filter { t.runIDs.contains($0.id) }
            let context: String = {
                if let goal, let n = t.step { return "Step \(n) of \(goal.plan?.steps.count ?? n), \(goal.title)" }
                if let n = t.prNumber { return "Pull request #\(n)" }
                return "A task you gave it"
            }()
            return Item(id: t.id, title: t.title, label: t.step.map(String.init) ?? t.prNumber.map { "#\($0)" } ?? "", context: context, state: t.state, question: t.question,
                        canStart: TaskBoard.canStart(t, in: tasks), createdAt: t.createdAt, settledAt: t.settledAt,
                        cost: mine.reduce(0) { $0 + ($1.costUSD ?? 0) }, costToday: mine.filter { $0.startedAt >= today }.reduce(0) { $0 + ($1.costUSD ?? 0) },
                        sentBack: step.map { $0.round != nil && $0.addedBy != nil && $0.addedBy != agent } ?? false,
                        result: t.thread.last { $0.kind == .result || $0.kind == .failed }?.text ?? "", runID: t.lastRun, goalID: t.goalID)
        }
    }

    public static func summary(_ items: [Item], paused: Bool, now: Date = .now, calendar: Calendar = .current) -> Summary {
        var s = Summary()
        s.now = items.filter { $0.state == .claimed || $0.state == .blocked }.sorted { $0.createdAt < $1.createdAt }
        s.next = items.filter { $0.state == .ready }.sorted { $0.canStart != $1.canStart ? $0.canStart : $0.createdAt < $1.createdAt }
        s.finished = items.filter { $0.state == .done || $0.state == .failed }.sorted { ($0.settledAt ?? $0.createdAt) > ($1.settledAt ?? $1.createdAt) }
        s.status = paused ? .paused : s.now.contains { $0.state == .blocked } ? .needsYou : s.now.isEmpty ? .free : .working
        let today = calendar.startOfDay(for: now)
        s.week = (0..<7).map { _ in Day() }
        for item in s.finished where item.state == .done {
            guard let at = item.settledAt, let ago = calendar.dateComponents([.day], from: calendar.startOfDay(for: at), to: today).day, (0..<7).contains(ago) else { continue }
            s.week[6 - ago].done += 1
            if item.sentBack { s.week[6 - ago].back += 1 }
            s.costWeek += item.cost
        }
        s.doneToday = s.week[6].done; s.backToday = s.week[6].back
        s.costToday = items.reduce(0) { $0 + $1.costToday }
        return s
    }

    /// May the agent take new work now: it isn't paused, and it hasn't spent its day's budget.
    public static func mayTake(_ agent: FactoryAgent, costToday: Double) -> Bool {
        !agent.isPaused && (agent.perDayUSD.map { costToday < $0 } ?? true)
    }
}
