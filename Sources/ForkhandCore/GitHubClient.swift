import Foundation

/// Fetches PRs through the `gh` CLI, which reuses the user's existing GitHub auth.
public struct GitHubClient: Sendable {
    public let repoURL: URL
    public init(repoURL: URL) { self.repoURL = repoURL }

    /// `includeChecks: false` skips `statusCheckRollup`, the costliest GraphQL field, which times out
    /// (HTTP 504) on repos with many PRs. Transient 5xx errors are retried once.
    public func openPullRequests(limit: Int = 100, includeChecks: Bool = true) async throws -> [PullRequest] {
        var fields = "number,title,headRefName,baseRefName,author,isDraft,reviewDecision,"
            + "reviewRequests,url,additions,deletions,updatedAt"
        if includeChecks { fields += ",statusCheckRollup,mergeable" }
        let args = ["pr", "list", "--state", "open", "--limit", String(limit), "--json", fields]
        let json: String
        do {
            json = try await Shell.run("gh", args, cwd: repoURL)
        } catch let e as CommandError where e.stderr.contains("HTTP 5") {
            try? await Task.sleep(for: .seconds(1))
            json = try await Shell.run("gh", args, cwd: repoURL)
        }
        return try Self.decode(Data(json.utf8))
    }

    public struct MergedPR: Sendable, Hashable {
        public let number: Int
        public let headOid: String      // the branch tip when the PR merged
    }

    /// Recently merged PRs by head branch. Squash merges leave the branch's commits unreachable from the base, so this
    /// is how a worktree whose work landed is recognised. The head commit lets a reused branch name be told apart
    /// from the work that was actually merged.
    public func mergedBranches(limit: Int = 400) async throws -> [String: MergedPR] {
        let json = try await Shell.run("gh", ["pr", "list", "--state", "merged", "--limit", String(limit),
                                              "--json", "number,headRefName,headRefOid"], cwd: repoURL)
        struct Row: Decodable { let number: Int; let headRefName: String; let headRefOid: String }
        let rows = try JSONDecoder().decode([Row].self, from: Data(json.utf8))
        return Dictionary(rows.map { ($0.headRefName, MergedPR(number: $0.number, headOid: $0.headRefOid)) },
                          uniquingKeysWith: { a, b in a.number > b.number ? a : b })
    }

    public struct HeadPR: Sendable, Hashable {
        public let number: Int
        public let state: String        // OPEN, CLOSED or MERGED
        public let headOid: String
    }

    /// Every PR (any state) opened from one branch. Used to settle worktrees whose remote branch was deleted.
    public func pullRequests(forHead branch: String) async throws -> [HeadPR] {
        let json = try await Shell.run("gh", ["pr", "list", "--head", branch, "--state", "all", "--limit", "8",
                                              "--json", "number,state,headRefOid"], cwd: repoURL)
        struct Row: Decodable { let number: Int; let state: String; let headRefOid: String }
        return try JSONDecoder().decode([Row].self, from: Data(json.utf8))
            .map { HeadPR(number: $0.number, state: $0.state, headOid: $0.headRefOid) }
    }

    /// "owner/repo" from an origin URL (https or ssh), or nil if it isn't a GitHub remote.
    public static func slug(fromRemote url: String) -> String? {
        var u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://github.com/", "http://github.com/", "git@github.com:", "ssh://git@github.com/", "git://github.com/"] {
            if u.hasPrefix(prefix) { u = String(u.dropFirst(prefix.count)); break }
            if prefix == "git://github.com/" { return nil }
        }
        if u.hasSuffix(".git") { u.removeLast(4) }
        let parts = u.split(separator: "/")
        return parts.count == 2 ? parts.joined(separator: "/") : nil
    }

    // MARK: Decoding (lenient: gh's shapes vary by field and version)

    struct Raw: Decodable {
        struct Author: Decodable { let login: String? }
        struct Request: Decodable { let login: String?; let slug: String?; let name: String? }
        struct Check: Decodable { let status: String?; let conclusion: String?; let state: String? }
        let number: Int
        let title: String
        let headRefName: String
        let baseRefName: String
        let author: Author?
        let isDraft: Bool?
        let reviewDecision: String?
        let reviewRequests: [Request]?
        let url: String?
        let additions: Int?
        let deletions: Int?
        let updatedAt: String?
        let statusCheckRollup: [Check]?
        let mergeable: String?
    }

    static func decode(_ data: Data) throws -> [PullRequest] {
        let raws = try JSONDecoder().decode([Raw].self, from: data)
        let iso = ISO8601DateFormatter()
        return raws.map { r in
            PullRequest(
                number: r.number, title: r.title, head: r.headRefName, base: r.baseRefName,
                author: r.author?.login ?? "unknown",
                isDraft: r.isDraft ?? false,
                review: review(r.reviewDecision),
                checks: checks(r.statusCheckRollup ?? []),
                reviewers: (r.reviewRequests ?? []).compactMap { $0.login ?? $0.slug ?? $0.name },
                url: r.url.flatMap(URL.init(string:)),
                additions: r.additions ?? 0, deletions: r.deletions ?? 0,
                updatedAt: r.updatedAt.flatMap(iso.date(from:)),
                mergeable: PullRequest.Mergeable(rawValue: (r.mergeable ?? "").lowercased()) ?? .unknown)
        }
    }

    static func review(_ s: String?) -> PullRequest.Review {
        switch s {
        case "APPROVED": return .approved
        case "CHANGES_REQUESTED": return .changesRequested
        case "REVIEW_REQUIRED": return .required
        default: return .none
        }
    }

    static func checks(_ cs: [Raw.Check]) -> PullRequest.Checks {
        if cs.isEmpty { return .none }
        let bad: Set<String> = ["FAILURE", "ERROR", "TIMED_OUT", "CANCELLED", "STARTUP_FAILURE", "ACTION_REQUIRED"]
        var pending = false
        for c in cs {
            let verdict = (c.conclusion ?? c.state ?? "").uppercased()
            if bad.contains(verdict) { return .failing }
            if verdict.isEmpty || verdict == "PENDING" || verdict == "EXPECTED" { pending = true }
            if let s = c.status?.uppercased(), s != "COMPLETED", c.conclusion == nil || c.conclusion == "" { pending = true }
        }
        return pending ? .pending : .passing
    }
}
