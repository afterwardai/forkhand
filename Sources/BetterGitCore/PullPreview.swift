import Foundation

/// What a pull would bring in, worked out before anything is changed.
public struct PullPreview: Sendable {
    public let upstream: String                // "origin/main"
    public let commits: [CommitStat]           // newest first, capped
    public let totalCommits: Int               // how many are incoming in all
    public let files: Int, additions: Int, deletions: Int     // totals across the whole incoming range
    public let ahead: Int                      // local commits the upstream doesn't have
    public let conflictingFiles: [String]      // uncommitted local changes that overlap incoming files

    /// This app only fast-forwards, so any local-only commit blocks a pull.
    public var canFastForward: Bool { ahead == 0 }
    /// Pulling would be refused (or fail) for one of the reasons above.
    public var isBlocked: Bool { !canFastForward || !conflictingFiles.isEmpty }
    public var hiddenCommits: Int { max(0, totalCommits - commits.count) }

    public init(upstream: String, commits: [CommitStat], totalCommits: Int, files: Int, additions: Int,
                deletions: Int, ahead: Int, conflictingFiles: [String]) {
        self.upstream = upstream; self.commits = commits; self.totalCommits = totalCommits
        self.files = files; self.additions = additions; self.deletions = deletions
        self.ahead = ahead; self.conflictingFiles = conflictingFiles
    }
}

public enum PullPreviewBuilder {
    /// Sums `git diff --numstat` lines. Binary files ("-") count as a changed file with no lines.
    public static func totals(numstat: String) -> (files: Int, additions: Int, deletions: Int) {
        var f = 0, a = 0, d = 0
        for line in numstat.split(separator: "\n") {
            let p = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard p.count == 3 else { continue }
            f += 1
            a += Int(p[0]) ?? 0
            d += Int(p[1]) ?? 0
        }
        return (f, a, d)
    }

    /// Paths that appear both in the incoming change and in the working tree's uncommitted changes.
    public static func overlap(incoming: [String], local: [String]) -> [String] {
        let l = Set(local)
        return incoming.filter { l.contains($0) }.sorted()
    }
}

extension GitRepository {
    /// Updates remote-tracking refs for the current branch's remote only (cheaper than `fetch --all`).
    public func fetchUpstream() async throws { try await git(["fetch"]) }

    /// Nil when the current branch has no upstream.
    public func pullPreview(limit: Int = 100) async throws -> PullPreview? {
        guard let up = try? await git(["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"]) else { return nil }
        let upstream = up.trimmingCharacters(in: .whitespacesAndNewlines)
        let counts = try await git(["rev-list", "--left-right", "--count", "HEAD...@{u}"])
            .split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        guard counts.count == 2 else { return nil }
        let (ahead, behind) = (counts[0], counts[1])
        guard behind > 0 else {
            return PullPreview(upstream: upstream, commits: [], totalCommits: 0, files: 0, additions: 0,
                               deletions: 0, ahead: ahead, conflictingFiles: [])
        }

        async let log = git(["log", "HEAD..@{u}", "--use-mailmap", "--numstat", "-n", String(limit),
                             "--format=" + ActivityParser.logFormat])
        async let numstat = git(["diff", "--numstat", "HEAD...@{u}"])      // three dots: only what upstream added since the merge base
        async let names = git(["diff", "--name-only", "HEAD...@{u}"])
        async let local = status()
        let (logOut, numOut, nameOut, localChanges) = try await (log, numstat, names, local)

        let t = PullPreviewBuilder.totals(numstat: numOut)
        let incoming = nameOut.split(separator: "\n").map(String.init)
        return PullPreview(
            upstream: upstream, commits: ActivityParser.parse(logOut), totalCommits: behind,
            files: t.files, additions: t.additions, deletions: t.deletions, ahead: ahead,
            conflictingFiles: PullPreviewBuilder.overlap(incoming: incoming, local: localChanges.map(\.path)))
    }
}
