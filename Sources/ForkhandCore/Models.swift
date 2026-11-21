import Foundation

public struct Ref: Hashable, Sendable {
    public enum Kind: Sendable { case head, local, remote, tag }
    public let name: String
    public let kind: Kind
    public let isCurrent: Bool
}

public struct Commit: Identifiable, Hashable, Sendable {
    public var id: String { hash }
    public let hash: String
    public let parents: [String]
    public let author: String
    public let email: String
    public let date: Date
    public let subject: String
    public let refs: [Ref]
    /// Who or what wrote it, read from the commit message and identity.
    public var attribution: Attribution = .human
    public var shortHash: String { String(hash.prefix(7)) }
}

public struct Branch: Identifiable, Hashable, Sendable {
    public var id: String { name }
    public let name: String
    public let isRemote: Bool
    public let isCurrent: Bool
    public let upstream: String?
}

public struct FileChange: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let index: Character     // staged status column
    public let worktree: Character  // unstaged status column
    public var isStaged: Bool { index != " " && index != "?" }
    public var isUnstaged: Bool { worktree != " " }
}

public struct Worktree: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let head: String
    public let branch: String?     // short name; nil when detached
    public let isMain: Bool        // the first entry is the main working tree
    public let isLocked: Bool
    public let isPrunable: Bool
    public var name: String { URL(fileURLWithPath: path).lastPathComponent }
}
