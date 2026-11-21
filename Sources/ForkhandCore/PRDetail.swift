import Foundation

public struct PRFileStat: Sendable, Hashable {
    public let path: String
    public let additions: Int
    public let deletions: Int
    public init(path: String, additions: Int, deletions: Int) { self.path = path; self.additions = additions; self.deletions = deletions }
}

public struct FailingCheck: Sendable, Hashable {
    public let name: String
    public let url: URL?
}

public struct ReviewNote: Sendable, Hashable {
    public let author: String
    public let state: String             // CHANGES_REQUESTED, COMMENTED, APPROVED…
    public let body: String
}

public struct InlineComment: Sendable, Hashable {
    public let author: String
    public let path: String
    public let line: Int?
    public let body: String
}

/// What a reviewer (or an agent fixing the PR) needs beyond the list view.
public struct PRDetail: Sendable {
    public let number: Int
    public let title: String
    public let body: String
    public let head: String
    public let base: String
    public let url: URL?
    public let files: [PRFileStat]
    public let failing: [FailingCheck]
    public let reviews: [ReviewNote]

    public init(number: Int, title: String, body: String, head: String, base: String, url: URL?, files: [PRFileStat], failing: [FailingCheck] = [], reviews: [ReviewNote] = []) {
        self.number = number; self.title = title; self.body = body; self.head = head; self.base = base; self.url = url; self.files = files; self.failing = failing; self.reviews = reviews
    }

    public var risk: [RiskFile] { RiskRanker.rank(files.map { ($0.path, $0.additions, $0.deletions) }) }
    public var changesRequested: [ReviewNote] { reviews.filter { $0.state == "CHANGES_REQUESTED" } }
}

extension GitHubClient {
    /// The signed-in GitHub user.
    public func currentUser() async throws -> String {
        try await Shell.run("gh", ["api", "user", "--jq", ".login"], cwd: repoURL).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func detail(number: Int) async throws -> PRDetail {
        let json = try await Shell.run("gh", ["pr", "view", String(number), "--json",
                                              "number,title,body,headRefName,baseRefName,url,files,statusCheckRollup,reviews"], cwd: repoURL)
        return try Self.decodeDetail(Data(json.utf8))
    }

    /// Inline review comments (top-level ones, newest last), via the REST API since `gh pr view` doesn't include them.
    public func inlineComments(number: Int, slug: String) async throws -> [InlineComment] {
        let json = try await Shell.run("gh", ["api", "repos/\(slug)/pulls/\(number)/comments?per_page=100"], cwd: repoURL)
        return try Self.decodeInlineComments(Data(json.utf8))
    }

    /// The whole unified patch, to read any file's diff without checking the branch out.
    public func patch(number: Int) async throws -> String {
        try await Shell.run("gh", ["pr", "diff", String(number)], cwd: repoURL)
    }

    // MARK: decoding

    struct RawDetail: Decodable {
        struct File: Decodable { let path: String; let additions: Int?; let deletions: Int? }
        struct Check: Decodable {
            let name: String?; let context: String?; let conclusion: String?; let state: String?
            let detailsUrl: String?; let targetUrl: String?
        }
        struct Review: Decodable { struct A: Decodable { let login: String? }; let author: A?; let state: String?; let body: String? }
        let number: Int; let title: String; let body: String?
        let headRefName: String; let baseRefName: String; let url: String?
        let files: [File]?; let statusCheckRollup: [Check]?; let reviews: [Review]?
    }

    static func decodeDetail(_ data: Data) throws -> PRDetail {
        let r = try JSONDecoder().decode(RawDetail.self, from: data)
        let bad: Set<String> = ["FAILURE", "ERROR", "TIMED_OUT", "CANCELLED", "STARTUP_FAILURE", "ACTION_REQUIRED"]
        let failing: [FailingCheck] = (r.statusCheckRollup ?? []).compactMap { c in
            let verdict = (c.conclusion ?? c.state ?? "").uppercased()
            guard bad.contains(verdict), let name = c.name ?? c.context else { return nil }
            return FailingCheck(name: name, url: (c.detailsUrl ?? c.targetUrl).flatMap(URL.init(string:)))
        }
        // Keep each reviewer's latest word, and only reviews that say something.
        var latest: [String: ReviewNote] = [:]
        for rv in r.reviews ?? [] {
            guard let who = rv.author?.login, let st = rv.state else { continue }
            latest[who] = ReviewNote(author: who, state: st, body: (rv.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return PRDetail(
            number: r.number, title: r.title, body: r.body ?? "", head: r.headRefName, base: r.baseRefName,
            url: r.url.flatMap(URL.init(string:)),
            files: (r.files ?? []).map { PRFileStat(path: $0.path, additions: $0.additions ?? 0, deletions: $0.deletions ?? 0) },
            failing: failing,
            reviews: latest.values.filter { !$0.body.isEmpty || $0.state == "CHANGES_REQUESTED" }.sorted { $0.author < $1.author })
    }

    struct RawComment: Decodable {
        struct U: Decodable { let login: String? }
        let user: U?; let path: String?; let line: Int?; let original_line: Int?; let body: String?; let in_reply_to_id: Int?
    }

    static func decodeInlineComments(_ data: Data) throws -> [InlineComment] {
        try JSONDecoder().decode([RawComment].self, from: data).compactMap { c in
            guard c.in_reply_to_id == nil, let path = c.path, let body = c.body, !body.isEmpty else { return nil }
            return InlineComment(author: c.user?.login ?? "someone", path: path, line: c.line ?? c.original_line, body: body)
        }
    }
}

/// Packs everything an agent needs to act on an inbox item into one prompt: what's wrong, the evidence, where to start.
public enum AgentPrompt {
    public static func forPullRequest(_ pr: PullRequest, kind: InboxKind, detail: PRDetail?, comments: [InlineComment],
                                      base: String) -> String {
        var out: [String] = []
        out.append("You're working on pull request \(Theme.number(pr.number)) \"\(pr.title)\" (branch `\(pr.head)` into `\(pr.base)`).")
        out.append("")
        out.append(goal(kind, pr: pr, base: base))

        if let d = detail, !d.failing.isEmpty {
            out += ["", "Failing checks:"] + d.failing.map { "- \($0.name)" + ($0.url.map { " (\($0.absoluteString))" } ?? "") }
        }
        if let d = detail {
            let feedback = d.changesRequested.isEmpty ? d.reviews : d.changesRequested
            if !feedback.isEmpty {
                out += ["", "Review feedback:"]
                for r in feedback {
                    let body = r.body.isEmpty ? "(no summary)" : r.body.replacingOccurrences(of: "\n", with: "\n  ")
                    out.append("- @\(r.author) (\(r.state.lowercased().replacingOccurrences(of: "_", with: " "))): \(body)")
                }
            }
        }
        if !comments.isEmpty {
            out += ["", "Inline comments:"]
            for c in comments.prefix(15) {
                let place = c.line.map { "\(c.path):\($0)" } ?? c.path
                out.append("- \(place) @\(c.author): \(c.body.replacingOccurrences(of: "\n", with: " "))")
            }
            if comments.count > 15 { out.append("- …and \(comments.count - 15) more on the PR.") }
        }
        if let d = detail, !d.files.isEmpty {
            out += ["", "Files, riskiest first:"]
            for f in d.risk.prefix(8) where f.category != .generated {
                out.append("- \(f.path) (\(f.category.rawValue), +\(f.additions) −\(f.deletions))" + (f.reasons.isEmpty ? "" : ": " + f.reasons.joined(separator: ", ")))
            }
        }
        out += ["", rules(kind)]
        return out.joined(separator: "\n")
    }

    public static func forWorktree(name: String, branch: String?, unpushed: Int, dirty: [String], base: String) -> String {
        var out = ["Pick up the work in the git worktree `\(name)`" + (branch.map { " (branch `\($0)`)" } ?? "") + "."]
        if unpushed > 0 { out.append("It has \(unpushed) commit\(unpushed == 1 ? "" : "s") that exist only on this machine. Review them, then push the branch.") }
        if !dirty.isEmpty {
            out += ["", "Uncommitted changes:"] + dirty.prefix(15).map { "- \($0)" }
            if dirty.count > 15 { out.append("- …and \(dirty.count - 15) more.") }
            out.append("Decide whether they belong in a commit; finish them or say why not.")
        }
        out += ["", "When it's in good shape, push and open a pull request into `\(base)`.", "", rules(.unpushedWork)]
        return out.joined(separator: "\n")
    }

    static func goal(_ kind: InboxKind, pr: PullRequest, base: String) -> String {
        switch kind {
        case .changesRequested: "Goal: address the review feedback below. Push the fixes to the same branch and reply on the PR."
        case .ciFailing: "Goal: make the failing checks pass. Reproduce each failure locally before changing anything."
        case .conflicts: "Goal: rebase onto `\(pr.base)` and resolve the merge conflicts, keeping the intent of both sides."
        case .needsRestack: "Goal: its parent PR has merged. Rebase onto `\(base)` and retarget this PR so it merges cleanly."
        case .reviewRequested: "Goal: review this PR. Read the riskiest files first, run the tests, and write up concrete findings. Do not push changes."
        case .readyToMerge: "Goal: confirm nothing blocks merging (checks, conflicts, stale base), and summarize what the PR changes."
        default: "Goal: bring this work to a mergeable state."
        }
    }

    static func rules(_ kind: InboxKind) -> String {
        if kind == .reviewRequested { return "Rules: read-only. Don't modify the branch." }
        return "Rules: work on this branch only, in small commits. Don't force-push. Run the tests before pushing."
    }
}

enum Theme { static func number(_ n: Int) -> String { "#" + String(n) } }
