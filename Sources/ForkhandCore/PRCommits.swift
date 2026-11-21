import Foundation

/// One commit of a pull request.
public struct PRCommit: Sendable, Hashable, Identifiable {
    public var id: String { oid }
    public let oid: String
    public let headline: String
    public let body: String
    public let authors: [String]
    public let date: Date?
    public var short: String { String(oid.prefix(7)) }
    public init(oid: String, headline: String, body: String, authors: [String], date: Date?) {
        self.oid = oid; self.headline = headline; self.body = body; self.authors = authors; self.date = date
    }
}

extension GitHubClient {
    public static func decodeCommits(_ data: Data) -> [PRCommit] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let arr = root["commits"] as? [[String: Any]] else { return [] }
        let iso = ISO8601DateFormatter()
        return arr.compactMap { c in
            guard let oid = c["oid"] as? String else { return nil }
            let authors = ((c["authors"] as? [[String: Any]]) ?? []).compactMap { ($0["login"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? ($0["name"] as? String) }
            return PRCommit(oid: oid, headline: (c["messageHeadline"] as? String) ?? "", body: ((c["messageBody"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                            authors: authors, date: (c["authoredDate"] as? String).flatMap(iso.date(from:)))
        }
    }

    public func commits(number: Int) async throws -> [PRCommit] {
        let json = try await Shell.run("gh", ["pr", "view", String(number), "--json", "commits"], cwd: repoURL)
        return Self.decodeCommits(Data(json.utf8))
    }

    /// One commit's diff, read from GitHub so the commit needn't be fetched.
    public func commitDiff(sha: String, slug: String) async throws -> String {
        try await Shell.run("gh", ["api", "repos/\(slug)/commits/\(sha)", "-H", "Accept: application/vnd.github.diff"], cwd: repoURL)
    }

    /// Marks a review thread resolved on GitHub.
    public func resolveThread(id: String) async throws {
        _ = try await gql("mutation($id:ID!){resolveReviewThread(input:{threadId:$id}){thread{isResolved}}}", ["id": id])
    }

    /// Replies in a review thread.
    public func replyToThread(id: String, body: String) async throws {
        _ = try await gql("mutation($id:ID!,$body:String!){addPullRequestReviewThreadReply(input:{pullRequestReviewThreadId:$id,body:$body}){comment{url}}}", ["id": id, "body": Redactor.redact(body)])
    }

    func gql(_ query: String, _ vars: [String: String]) async throws -> String {
        var args = ["api", "graphql", "-f", "query=\(query)"]
        for (k, v) in vars { args += ["-f", "\(k)=\(v)"] }
        let out = await Shell.capture("gh", args, cwd: repoURL, timeout: 60)
        guard out.status == 0, !out.stdout.contains("\"errors\"") else {
            throw CommandError(command: "gh api graphql", status: out.status, stderr: (out.stderr.isEmpty ? out.stdout : out.stderr).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return out.stdout
    }
}

/// Which open pull request a commit belongs to, so History can show the pull request beside it.
public enum PRForCommit {
    /// By the pull request's own commit list when it has been read, by a branch on the commit that is the pull request's head,
    /// or by the "(#12)" a squash merge leaves at the end of the subject.
    public static func number(hash: String, subject: String, refs: [String], prs: [(number: Int, head: String)], commits: [Int: [String]]) -> Int? {
        if let hit = prs.first(where: { commits[$0.number]?.contains(hash) == true }) { return hit.number }
        let names = Set(refs.map { r in r.split(separator: "/", maxSplits: 1).count == 2 && r.hasPrefix("origin/") ? String(r.dropFirst(7)) : r })
        if let hit = prs.first(where: { names.contains($0.head) }) { return hit.number }
        guard subject.hasSuffix(")"), let open = subject.range(of: "(#", options: .backwards) else { return nil }
        guard let n = Int(subject[open.upperBound...].dropLast()) else { return nil }
        return prs.contains { $0.number == n } ? n : nil
    }
}
