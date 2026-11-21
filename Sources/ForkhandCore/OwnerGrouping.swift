import Foundation

public struct OwnerGroup: Identifiable, Hashable, Sendable {
    public enum Role: String, Sendable { case author, reviewer }
    public var id: String { "\(role.rawValue):\(owner)" }
    public let owner: String
    public let role: Role
    public let stacks: [PRStack]
    public var prCount: Int { stacks.reduce(0) { $0 + $1.entries.count } }
    public var prs: [PullRequest] { stacks.flatMap { $0.entries.map(\.pr) } }
    public var draftCount: Int { prs.filter(\.isDraft).count }
    public var blockedCount: Int { prs.filter { $0.checks == .failing || $0.review == .changesRequested }.count }
    public var readyCount: Int { prs.filter { !$0.isDraft && $0.review == .approved && $0.checks != .failing }.count }
}

public enum OwnerGrouping {
    /// Groups by PR author. A stack authored by several people appears once per author,
    /// filtered to that author's PRs but keeping the stack shape (depths preserved).
    public static func byAuthor(_ prs: [PullRequest]) -> [OwnerGroup] {
        group(prs, role: .author) { [$0.author] }
    }

    /// Groups by requested reviewer: the queue of PRs waiting on each person.
    public static func byReviewer(_ prs: [PullRequest]) -> [OwnerGroup] {
        group(prs, role: .reviewer) { $0.reviewers }
    }

    private static func group(_ prs: [PullRequest], role: OwnerGroup.Role,
                              owners: (PullRequest) -> [String]) -> [OwnerGroup] {
        let all = StackDetector.stacks(from: prs)
        var perOwner: [String: [PRStack]] = [:]
        for stack in all {
            var names: [String] = []
            for e in stack.entries { for o in owners(e.pr) where !names.contains(o) { names.append(o) } }
            for name in names {
                let mine = stack.entries.filter { owners($0.pr).contains(name) }
                perOwner[name, default: []].append(PRStack(entries: mine))
            }
        }
        return perOwner
            .map { OwnerGroup(owner: $0.key, role: role, stacks: $0.value) }
            .sorted { ($0.prCount, $1.owner) > ($1.prCount, $0.owner) }
    }
}
