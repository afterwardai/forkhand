import Foundation

// One board for all open work. A card is a pull request, with the agent tasks on it shown on the card, or a task that has no pull request yet.
// Cards sit in the lane that says what the work waits for, grouped inside it, and whatever waits for you is also listed first.

public enum WorkLane: Int, CaseIterable, Sendable, Identifiable {
    case building, checks, review, ready
    public var id: Int { rawValue }
    public var title: String { switch self { case .building: "In progress"; case .checks: "Checks"; case .review: "In review"; case .ready: "Ready to merge" } }
    public var hint: String {
        switch self { case .building: "Being written"; case .checks: "Waiting on CI or a conflict"; case .review: "Waiting on a reviewer"; case .ready: "Approved and green" }
    }
    public static func lane(for pr: PullRequest) -> WorkLane {
        switch PipelineStage.stage(for: pr) { case .implement: .building; case .validate: .checks; case .review: .review; case .ready: .ready }
    }
}

public enum WorkScope: String, Sendable, CaseIterable { case mine, team }

/// Why a card waits for you, most pressing first.
public enum WorkAttention: Sendable, Hashable {
    case question(task: String, text: String)
    case approval(task: String)
    case changesRequested
    case checksFailing
    case conflicts
    case reviewRequested

    public var rank: Int {
        switch self { case .question: 0; case .approval: 1; case .changesRequested: 2; case .checksFailing: 3; case .conflicts: 4; case .reviewRequested: 5 }
    }
    public var label: String {
        switch self {
        case .question: "An agent asks"; case .approval: "Approve a plan"; case .changesRequested: "Changes requested"
        case .checksFailing: "Checks failing"; case .conflicts: "Conflicts"; case .reviewRequested: "Your review"
        }
    }
    public var detail: String {
        switch self {
        case .question(_, let text): text
        case .approval: "Nothing is written until you approve."
        case .changesRequested: "A reviewer asked for changes on your pull request."
        case .checksFailing: "CI is red on your pull request."
        case .conflicts: "Your pull request no longer merges cleanly."
        case .reviewRequested: "You were asked to review this."
        }
    }
}

public struct WorkItem: Identifiable, Sendable, Hashable {
    public let id: String                   // "pr:12" or "task:<id>"
    public let pr: PullRequest?
    /// The agent tasks on this pull request (open ones, and ones that finished recently), or the one task this card is.
    public let tasks: [FactoryTask]
    public let lane: WorkLane
    public let mine: Bool
    public let attention: WorkAttention?
    public var task: FactoryTask? { pr == nil ? tasks.first : nil }
    /// An agent is on it right now.
    public var working: Bool { tasks.contains { $0.state == .claimed } }
}

public struct LaneGroup: Identifiable, Sendable, Hashable {
    public let id: String
    public let title: String
    public let items: [WorkItem]
    /// Long lists of things nobody is acting on start folded.
    public let folded: Bool
    public init(id: String, title: String, items: [WorkItem], folded: Bool) { self.id = id; self.title = title; self.items = items; self.folded = folded }
}

public struct WorkBoardModel: Sendable {
    public var needsYou: [WorkItem] = []
    public var lanes: [WorkLane: [LaneGroup]] = [:]
    public var mineCount = 0
    public var teamCount = 0
    /// Only the cards that carry one of these tasks: the board as one goal sees it.
    public func only(taskIDs ids: Set<String>) -> WorkBoardModel {
        func keep(_ i: WorkItem) -> Bool { i.tasks.contains { ids.contains($0.id) } }
        var out = self
        out.needsYou = needsYou.filter(keep)
        out.lanes = lanes.mapValues { groups in
            groups.compactMap { g in
                let items = g.items.filter(keep)
                return items.isEmpty ? nil : LaneGroup(id: g.id, title: g.title, items: items, folded: false)
            }
        }
        return out
    }
    public func count(_ lane: WorkLane) -> Int { (lanes[lane] ?? []).reduce(0) { $0 + $1.items.count } }
}

public enum WorkBoard {
    static func same(_ a: String, _ b: String?) -> Bool { b.map { $0.caseInsensitiveCompare(a) == .orderedSame } ?? false }
    public static func isAuthor(_ pr: PullRequest, me: String?) -> Bool { same(pr.author, me) }
    public static func isReviewer(_ pr: PullRequest, me: String?) -> Bool { pr.reviewers.contains { same($0, me) } }
    public static func isMine(_ pr: PullRequest, me: String?) -> Bool { isAuthor(pr, me: me) || isReviewer(pr, me: me) }

    /// A task is shown while it is open, and for a day after it settles, so a result isn't lost the moment it arrives.
    static func visible(_ t: FactoryTask, now: Date) -> Bool { t.isOpen || now.timeIntervalSince(t.settledAt ?? t.createdAt) < 86_400 }

    static func attention(pr: PullRequest, tasks: [FactoryTask], me: String?) -> WorkAttention? {
        if let held = tasks.first(where: { $0.state == .blocked }) {
            return held.hold == .awaitingApproval ? .approval(task: held.id) : .question(task: held.id, text: held.question ?? "An agent stopped to ask you.")
        }
        if isAuthor(pr, me: me) && !pr.isDraft {
            if pr.review == .changesRequested { return .changesRequested }
            if pr.checks == .failing { return .checksFailing }
            if pr.mergeable == .conflicting { return .conflicts }
        }
        if isReviewer(pr, me: me) && !pr.isDraft && pr.review != .approved { return .reviewRequested }
        return nil
    }

    public static func build(prs: [PullRequest], tasks: [FactoryTask], me: String?, scope: WorkScope, risk: [Int: RiskTier], now: Date = .now) -> WorkBoardModel {
        var model = WorkBoardModel()
        let shown = tasks.filter { visible($0, now: now) && $0.job != "follow-up" }
        let open = Set(prs.map(\.number))
        var all = [WorkItem]()
        for pr in prs {
            let mine = isMine(pr, me: me)
            let ts = shown.filter { $0.prNumber == pr.number }.sorted { $0.createdAt > $1.createdAt }
            all.append(WorkItem(id: "pr:\(pr.number)", pr: pr, tasks: ts, lane: .lane(for: pr), mine: mine || !ts.isEmpty, attention: attention(pr: pr, tasks: ts, me: me)))
        }
        // Tasks with no open pull request are cards of their own. They are always yours: you asked for them here.
        for t in shown where t.prNumber.map({ !open.contains($0) }) ?? true {
            let att: WorkAttention? = t.state == .blocked ? (t.hold == .awaitingApproval ? .approval(task: t.id) : .question(task: t.id, text: t.question ?? "An agent stopped to ask you.")) : nil
            all.append(WorkItem(id: "task:\(t.id)", pr: nil, tasks: [t], lane: .building, mine: true, attention: att))
        }
        model.mineCount = all.filter(\.mine).count; model.teamCount = all.count
        let inScope = scope == .mine ? all.filter(\.mine) : all

        func order(_ a: WorkItem, _ b: WorkItem) -> Bool {
            if a.mine != b.mine { return a.mine }
            let ra = a.pr.flatMap { risk[$0.number] }?.rawValue ?? -1, rb = b.pr.flatMap { risk[$0.number] }?.rawValue ?? -1
            if ra != rb { return ra > rb }
            let da = a.pr?.updatedAt ?? a.tasks.first?.createdAt ?? .distantPast, db = b.pr?.updatedAt ?? b.tasks.first?.createdAt ?? .distantPast
            return da > db
        }
        model.needsYou = all.filter { $0.attention != nil }.sorted { a, b in
            let x = a.attention!.rank, y = b.attention!.rank
            return x != y ? x < y : order(a, b)
        }

        func group(_ id: String, _ title: String, _ items: [WorkItem], foldOver: Int? = nil) -> LaneGroup? {
            items.isEmpty ? nil : LaneGroup(id: id, title: title, items: items.sorted(by: order), folded: foldOver.map { items.count > $0 } ?? false)
        }
        for lane in WorkLane.allCases {
            let items = inScope.filter { $0.lane == lane }
            let groups: [LaneGroup?]
            switch lane {
            case .building:
                let agents = items.filter { $0.pr == nil ? $0.tasks.first?.isOpen == true : $0.tasks.contains(where: \.isOpen) }
                let finished = items.filter { $0.pr == nil && $0.tasks.first?.isOpen == false }
                let drafts = items.filter { i in !agents.contains(i) && !finished.contains(i) }
                groups = [group("agents", "Agents on it", agents), group("drafts", "Drafts", drafts, foldOver: 8), group("finished", "Finished today", finished, foldOver: 4)]
            case .checks:
                let red = items.filter { $0.pr?.checks == .failing || $0.pr?.mergeable == .conflicting }
                groups = [group("red", "Failing or conflicting", red), group("running", "Checks running", items.filter { !red.contains($0) })]
            case .review:
                let changes = items.filter { $0.pr?.review == .changesRequested }
                groups = [group("changes", "Changes requested", changes), group("waiting", "Waiting for a review", items.filter { !changes.contains($0) }, foldOver: 12)]
            case .ready:
                groups = [group("ready", "", items)]
            }
            model.lanes[lane] = groups.compactMap { $0 }
        }
        return model
    }
}
