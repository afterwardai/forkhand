import Foundation

public struct PullRequest: Identifiable, Hashable, Sendable {
    public enum Review: String, Sendable { case approved, changesRequested, required, none }
    public enum Checks: String, Sendable { case passing, failing, pending, none }
    public enum Mergeable: String, Sendable { case mergeable, conflicting, unknown }

    public var id: Int { number }
    public let number: Int
    public let title: String
    public let head: String
    public let base: String
    public let author: String
    public let isDraft: Bool
    public let review: Review
    public let checks: Checks
    public let reviewers: [String]
    public let url: URL?
    public let additions: Int
    public let deletions: Int
    public let updatedAt: Date?
    /// Whether GitHub can merge it cleanly. Only known once the slower second fetch has run.
    public let mergeable: Mergeable

    public init(number: Int, title: String, head: String, base: String, author: String,
                isDraft: Bool = false, review: Review = .none, checks: Checks = .none,
                reviewers: [String] = [], url: URL? = nil, additions: Int = 0,
                deletions: Int = 0, updatedAt: Date? = nil, mergeable: Mergeable = .unknown) {
        self.mergeable = mergeable
        self.number = number; self.title = title; self.head = head; self.base = base
        self.author = author; self.isDraft = isDraft; self.review = review; self.checks = checks
        self.reviewers = reviewers; self.url = url; self.additions = additions
        self.deletions = deletions; self.updatedAt = updatedAt
    }
}

extension PullRequest {
    /// Where a PR stands, ordered most-urgent first so it sorts sensibly.
    public enum Health: Int, Sendable { case blocked, waiting, ready, draft, none }

    public var health: Health {
        if isDraft { return .draft }
        if checks == .failing || review == .changesRequested { return .blocked }
        if review == .approved { return .ready }
        if review == .required || checks == .pending { return .waiting }
        return .none
    }

    /// Copy with CI status filled in (checks are fetched separately because they are slow).
    public func withChecks(_ c: Checks, mergeable m: Mergeable? = nil) -> PullRequest {
        PullRequest(number: number, title: title, head: head, base: base, author: author, isDraft: isDraft,
                    review: review, checks: c, reviewers: reviewers, url: url, additions: additions,
                    deletions: deletions, updatedAt: updatedAt, mergeable: m ?? mergeable)
    }
}

/// A PR plus its position in a stack.
public struct StackEntry: Identifiable, Hashable, Sendable {
    public var id: Int { pr.number }
    public let pr: PullRequest
    /// 0 for the bottom of the stack (targets the trunk), +1 per level above.
    public let depth: Int
}

public struct PRStack: Identifiable, Hashable, Sendable {
    public var id: Int { entries[0].pr.number }
    /// Bottom-first, depth-first order.
    public let entries: [StackEntry]
    public var root: PullRequest { entries[0].pr }
    public var trunk: String { root.base }
    public var isStacked: Bool { entries.count > 1 }
    public var authors: [String] {
        var seen = Set<String>(); return entries.map(\.pr.author).filter { seen.insert($0).inserted }
    }
    public var additions: Int { entries.reduce(0) { $0 + $1.pr.additions } }
    public var deletions: Int { entries.reduce(0) { $0 + $1.pr.deletions } }
}
