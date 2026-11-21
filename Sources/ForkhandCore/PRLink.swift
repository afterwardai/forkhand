import Foundation

/// A pull request named by text someone pasted: a GitHub link (any tab: /changes, /files, /commits), `owner/repo#123`, `#123` or just `123`.
public struct PRLink: Equatable, Sendable {
    public let slug: String?        // "owner/repo", when the text said which repository
    public let number: Int
    public let isURL: Bool
}

public enum PRLinkParser {
    public static func parse(_ text: String) -> PRLink? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count < 400, !t.contains(" ") else { return nil }
        // https://github.com/owner/repo/pull/3003/changes?w=1#diff-abc
        if let r = t.range(of: "github.com/", options: .caseInsensitive) {
            let parts = t[r.upperBound...].split(whereSeparator: { "/?#".contains($0) }).map(String.init)
            if parts.count >= 4, parts[2] == "pull", let n = Int(parts[3]), n > 0 { return PRLink(slug: parts[0] + "/" + parts[1], number: n, isURL: true) }
            return nil
        }
        // owner/repo#123
        if let h = t.firstIndex(of: "#"), h != t.startIndex {
            let repo = String(t[..<h]), num = t[t.index(after: h)...]
            if repo.split(separator: "/").count == 2, let n = Int(num), n > 0 { return PRLink(slug: repo, number: n, isURL: false) }
            return nil
        }
        // #123 or 123
        let digits = t.hasPrefix("#") ? String(t.dropFirst()) : t
        if let n = Int(digits), n > 0, digits.allSatisfy(\.isNumber) { return PRLink(slug: nil, number: n, isURL: false) }
        return nil
    }
}

public extension GitHubClient {
    /// One pull request in any state, for a link to something the open list doesn't hold (merged, closed, or just not loaded yet).
    func pullRequest(number: Int) async throws -> PullRequest {
        let fields = "number,title,headRefName,baseRefName,author,isDraft,reviewDecision,reviewRequests,url,additions,deletions,updatedAt,statusCheckRollup,mergeable"
        let json = try await Shell.run("gh", ["pr", "view", String(number), "--json", fields], cwd: repoURL)
        guard let pr = try Self.decode(Data(("[" + json + "]").utf8)).first else { throw CommandError(command: "gh pr view", status: 1, stderr: "Pull request #\(number) wasn't found.") }
        return pr
    }
}
