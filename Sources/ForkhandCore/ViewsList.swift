import Foundation

/// The list behind the Views menu: pull requests and runs you have opened, searched, sorted, and gathered into their stacks. Pure, so it is tested.
public enum ViewsList {
    public enum Sort: String, CaseIterable, Sendable { case newest, number }

    /// One thing you have open: a pull request, or an agent run (which may belong to a pull request).
    public struct Item: Identifiable, Hashable, Sendable {
        public let id: String
        public let pr: Int?
        public let isRun: Bool
        /// What the row says, and the words a search also looks in (a run's job and status, for one).
        public let title: String
        public let extra: String
        public let date: Date?
        public init(id: String, pr: Int?, isRun: Bool, title: String, extra: String = "", date: Date?) {
            self.id = id; self.pr = pr; self.isRun = isRun; self.title = title; self.extra = extra; self.date = date
        }
    }

    /// One pull request as it appears in the list: its own view (if it is one), the runs on it, and where it sits in its stack.
    public struct Group: Identifiable, Hashable, Sendable {
        public let pr: Int?
        public var prItem: Item?
        public var runs: [Item]
        public var depth: Int
        public var id: String { pr.map { "pr:\($0)" } ?? "repo" }
        public var items: [Item] { (prItem.map { [$0] } ?? []) + runs }
        public var latest: Date { items.compactMap(\.date).max() ?? .distantPast }
    }

    public struct Section: Identifiable, Hashable, Sendable {
        public enum Kind: Sendable { case stack, single, repo }
        public let id: String
        public let kind: Kind
        /// Bottom of the stack first, as a stack reads.
        public var groups: [Group]
        /// How many pull requests the whole stack has, which may be more than are open as views.
        public var stackSize: Int
        public var trunk: String?
        public var latest: Date { groups.map(\.latest).max() ?? .distantPast }
        public var topNumber: Int { groups.compactMap(\.pr).max() ?? 0 }
    }

    /// Whether `item` matches every word of `query`, in its title, its pull request's number, title, author and branch, or its extra words.
    public static func matches(_ item: Item, query: String, prs: [Int: PullRequest]) -> Bool {
        let words = query.lowercased().split(separator: " ").map(String.init).filter { !$0.isEmpty }
        guard !words.isEmpty else { return true }
        var hay = item.title.lowercased() + " " + item.extra.lowercased()
        if let n = item.pr {
            hay += " #\(n) \(n)"
            if let p = prs[n] { hay += " " + p.title.lowercased() + " " + p.author.lowercased() + " " + p.head.lowercased() }
        }
        return words.allSatisfy { w in hay.contains(w.hasPrefix("#") ? String(w) : w) }
    }

    public static func sections(items: [Item], prs: [PullRequest], query: String = "", sort: Sort = .newest) -> [Section] {
        let byNumber = Dictionary(prs.map { ($0.number, $0) }, uniquingKeysWith: { a, _ in a })
        let kept = items.filter { matches($0, query: query, prs: byNumber) }
        // Group by pull request: its own view first, then the runs on it, newest first.
        var groups: [Int: Group] = [:]
        var repoRuns: [Item] = []
        for it in kept {
            guard let n = it.pr else { repoRuns.append(it); continue }
            var g = groups[n] ?? Group(pr: n, prItem: nil, runs: [], depth: 0)
            if it.isRun { g.runs.append(it) } else { g.prItem = it }
            groups[n] = g
        }
        for n in groups.keys { groups[n]?.runs.sort { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) } }

        // Stacks come from every open pull request, not only the ones you have opened, so two views of one stack stay together.
        var out: [Section] = []
        var placed = Set<Int>()
        for stack in StackDetector.stacks(from: prs) where stack.isStacked {
            var gs: [Group] = []
            for e in stack.entries { if var g = groups[e.pr.number] { g.depth = e.depth; gs.append(g); placed.insert(e.pr.number) } }
            // One view of a stack is just a pull request; the stack is shown when two or more of its pull requests are open.
            if gs.count >= 2 { out.append(Section(id: "stack:\(stack.id)", kind: .stack, groups: gs, stackSize: stack.entries.count, trunk: stack.trunk)) }
            else { for g in gs { placed.remove(g.pr ?? -1) } }
        }
        for n in groups.keys.sorted() where !placed.contains(n) {
            out.append(Section(id: "pr:\(n)", kind: .single, groups: [groups[n]!], stackSize: 1, trunk: nil))
        }
        let sorted = out.sorted { a, b in
            switch sort {
            case .newest: a.latest != b.latest ? a.latest > b.latest : a.topNumber > b.topNumber
            case .number: a.topNumber > b.topNumber
            }
        }
        if repoRuns.isEmpty { return sorted }
        let rg = Group(pr: nil, prItem: nil, runs: repoRuns.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }, depth: 0)
        return sorted + [Section(id: "repo", kind: .repo, groups: [rg], stackSize: 0, trunk: nil)]
    }
}
