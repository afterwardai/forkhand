import Foundation

public enum InboxKind: Int, Sendable, CaseIterable, Comparable {
    case reviewRequested     // someone is waiting on you
    case conflicts           // your PR can't merge
    case changesRequested    // your PR was sent back
    case ciFailing           // your PR is red
    case needsRestack        // the PR it was stacked on has merged
    case readyToMerge        // approved and green
    case unpushedWork        // an agent's commits that exist only on this machine
    case idleChanges         // uncommitted work, no agent running

    public static func < (a: InboxKind, b: InboxKind) -> Bool { a.rawValue < b.rawValue }

    public var title: String {
        switch self {
        case .reviewRequested: "Review requested"
        case .conflicts: "Merge conflicts"
        case .changesRequested: "Changes requested"
        case .ciFailing: "Checks failing"
        case .needsRestack: "Needs restack"
        case .readyToMerge: "Ready to merge"
        case .unpushedWork: "Unpushed agent work"
        case .idleChanges: "Uncommitted, agent idle"
        }
    }

    public var isPullRequest: Bool { self.rawValue <= InboxKind.readyToMerge.rawValue }
}

public struct InboxItem: Identifiable, Sendable, Hashable {
    public let id: String                // "pr:123" or "wt:/path"
    public let kind: InboxKind
    public let title: String
    public let detail: String            // why it's here, in a sentence
    public let pr: PullRequest?
    public let worktreePath: String?
    public let worktreeName: String?
    /// When it last changed. Dismissing hides an item until this moves.
    public let date: Date?

    public init(id: String, kind: InboxKind, title: String, detail: String, pr: PullRequest?,
                worktreePath: String?, worktreeName: String?, date: Date?) {
        self.id = id; self.kind = kind; self.title = title; self.detail = detail; self.pr = pr
        self.worktreePath = worktreePath; self.worktreeName = worktreeName; self.date = date
    }
}

public enum InboxBuilder {
    public struct Context: Sendable {
        public let me: String
        /// Head branches of recently merged PRs, to spot stacks whose parent has landed.
        public let mergedHeads: Set<String>
        public let defaultBase: String       // "origin/main" or "main"
        public init(me: String, mergedHeads: Set<String>, defaultBase: String) {
            self.me = me; self.mergedHeads = mergedHeads; self.defaultBase = defaultBase
        }
    }

    /// One item per pull request (its most urgent reason, with the others in the detail) plus agent worktrees that need you.
    public static func build(prs: [PullRequest], worktrees: [(entry: FleetEntry, status: FleetStatus)], context c: Context) -> [InboxItem] {
        var items: [InboxItem] = []
        let trunk = c.defaultBase.split(separator: "/").last.map(String.init) ?? c.defaultBase

        for p in prs {
            var reasons: [(InboxKind, String)] = []
            let mine = p.author.lowercased() == c.me.lowercased()

            if !mine, !p.isDraft, p.reviewers.contains(where: { $0.lowercased() == c.me.lowercased() }) {
                reasons.append((.reviewRequested, "\(p.author) asked for your review"))
            }
            if mine {
                if p.mergeable == .conflicting { reasons.append((.conflicts, "It has merge conflicts with \(p.base)")) }
                if p.review == .changesRequested { reasons.append((.changesRequested, "A reviewer requested changes")) }
                if !p.isDraft, p.checks == .failing { reasons.append((.ciFailing, "Checks are failing")) }
                if p.base != trunk, c.mergedHeads.contains(p.base) { reasons.append((.needsRestack, "\(p.base) was merged; retarget onto \(trunk)")) }
                if !p.isDraft, p.review == .approved, p.checks != .failing, p.mergeable != .conflicting, reasons.isEmpty {
                    reasons.append((.readyToMerge, "Approved" + (p.checks == .passing ? " and checks pass" : "")))
                }
            }
            guard let top = reasons.min(by: { $0.0 < $1.0 }) else { continue }
            let extra = reasons.filter { $0.0 != top.0 }.map(\.1)
            items.append(InboxItem(id: "pr:\(p.number)", kind: top.0, title: p.title,
                                   detail: ([top.1] + extra).joined(separator: ". "), pr: p,
                                   worktreePath: nil, worktreeName: nil, date: p.updatedAt))
        }

        for (e, status) in worktrees where e.agent != nil && !e.isMain {
            guard status == .unpushed || status == .dirty else { continue }
            let dirty = e.dirtyFiles.count
            // Commits that exist nowhere else are the bigger risk, even when the worktree also has uncommitted edits
            // (status ranks "uncommitted" higher, so check the facts, not the status). Work that already landed isn't at risk.
            let unlanded = e.prLanded == nil && !e.isMerged
            if e.unpushed > 0 && unlanded {
                var detail = "\(e.unpushed) commit\(e.unpushed == 1 ? "" : "s") exist only on this machine"
                if dirty > 0 { detail += ", plus \(dirty) uncommitted file\(dirty == 1 ? "" : "s")" }
                items.append(InboxItem(id: "wt:\(e.path)", kind: .unpushedWork, title: e.name, detail: detail,
                                       pr: nil, worktreePath: e.path, worktreeName: e.name, date: e.lastActivity))
            } else if dirty > 0 {
                items.append(InboxItem(id: "wt:\(e.path)", kind: .idleChanges, title: e.name,
                                       detail: "\(dirty) uncommitted file\(dirty == 1 ? "" : "s"), no agent running",
                                       pr: nil, worktreePath: e.path, worktreeName: e.name, date: e.lastActivity))
            }
        }

        return items.sorted {
            if $0.kind != $1.kind { return $0.kind < $1.kind }
            return ($0.date ?? .distantPast) > ($1.date ?? .distantPast)
        }
    }

    /// Dismissed items stay hidden until they change.
    public static func visible(_ items: [InboxItem], dismissed: [String: Date]) -> [InboxItem] {
        items.filter { item in
            guard let at = dismissed[item.id] else { return true }
            guard let changed = item.date else { return false }
            return changed > at
        }
    }
}


extension InboxBuilder {
    /// The items to list under one reason. An item has one main reason, but a pull request that was sent back, or that is approved and
    /// still not merged, is also listed under that heading whatever else is wrong with it, so neither is hidden behind a conflict or a red check.
    public static func members(of kind: InboxKind, in items: [InboxItem], me: String?) -> [InboxItem] {
        items.filter { item in
            if item.kind == kind { return true }
            guard let pr = item.pr, let me, pr.author.lowercased() == me.lowercased() else { return false }
            switch kind {
            case .changesRequested: return pr.review == .changesRequested
            case .readyToMerge: return !pr.isDraft && pr.review == .approved
            default: return false
            }
        }
    }

    /// Why an approved pull request has not merged yet, for the row that lists it.
    public static func blocker(_ pr: PullRequest) -> String? {
        if pr.mergeable == .conflicting { return "It conflicts with \(pr.base)" }
        if pr.checks == .failing { return "Its checks are failing" }
        if pr.checks == .pending { return "Its checks are still running" }
        return nil
    }
}
