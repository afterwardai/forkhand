import Foundation

// Keeping what the app shows of GitHub current without spending the hourly request allowance. The trick is the conditional request: ask
// "has this changed since the version I hold?" with the ETag of that version. GitHub answers 304 when it hasn't, and a 304 is not counted
// against the allowance, so something open on screen can be asked about every few seconds and only costs when it really changed.

/// One answer from `gh api -i`: the status line and headers that matter, and the body.
public struct GitHubReply: Sendable, Equatable {
    public var status = 0
    public var etag: String?
    public var remaining: Int?          // requests left this hour
    public var reset: Date?             // when the allowance is full again
    public var pollInterval: Int?       // seconds GitHub asks you to wait between polls of this endpoint
    public var body = ""
    public var notModified: Bool { status == 304 }
    public var ok: Bool { (200..<300).contains(status) }

    /// Reads what `gh api -i` prints: a status line, headers, a blank line, then the body.
    public static func parse(_ raw: String) -> GitHubReply {
        var r = GitHubReply()
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        let split = text.range(of: "\n\n")
        let head = split.map { String(text[..<$0.lowerBound]) } ?? text
        r.body = split.map { String(text[$0.upperBound...]) } ?? ""
        for (i, line) in head.split(separator: "\n").enumerated() {
            if i == 0 { r.status = line.split(separator: " ").dropFirst().first.flatMap { Int($0) } ?? 0; continue }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].lowercased(), value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "etag": r.etag = value
            case "x-ratelimit-remaining": r.remaining = Int(value)
            case "x-ratelimit-reset": r.reset = Double(value).map { Date(timeIntervalSince1970: $0) }
            case "x-poll-interval": r.pollInterval = Int(value)
            default: break
            }
        }
        return r
    }
}

/// How often each thing is asked about, and how that slows as the allowance runs down or the app goes to the background.
public enum SyncPolicy {
    public enum Kind: Sendable { case pullRequest, checks, list, events }

    /// When the allowance is this low, nothing more is asked until it resets: what is left is for what you do by hand.
    public static let reserve = 200

    /// Seconds between two asks, or nil to stop asking for now.
    /// - The pull request you are looking at: every 5 seconds, and its checks every 10. Nearly all of those answers are free 304s.
    /// - The list of pull requests: once a minute. It is a full query each time, so it is the one that costs.
    /// - Repository events: as often as GitHub allows (it says, usually every 60 seconds).
    public static func interval(_ kind: Kind, appActive: Bool, remaining: Int?, eventsPoll: Int? = nil) -> TimeInterval? {
        if let remaining, remaining < reserve { return nil }
        var base: TimeInterval = switch kind {
        case .pullRequest: 5
        case .checks: 10
        case .list: 60
        case .events: TimeInterval(max(eventsPoll ?? 60, 60))
        }
        if !appActive { base *= 6 }                                 // nobody is looking: a pull request every 30 seconds, the list every 6 minutes
        if let remaining {
            if remaining < 1000 { base *= 4 } else if remaining < 2500 { base *= 2 }
        }
        return base
    }

    /// How the pace reads to a person.
    public static func note(remaining: Int?, reset: Date?, now: Date = .now) -> String {
        guard let remaining else { return "Live. Not yet checked." }
        let left = "\(remaining.formatted()) GitHub requests left this hour"
        if remaining < reserve {
            let mins = reset.map { max(1, Int(($0.timeIntervalSince(now) / 60).rounded(.up))) }
            return "Paused: only \(left). It starts again" + (mins.map { " in \($0) min." } ?? " when the hour resets.")
        }
        if remaining < 1000 { return "Live, four times slower: \(left)." }
        if remaining < 2500 { return "Live, at half pace: \(left)." }
        return "Live. \(left)."
    }
}

/// What the repository's event feed says changed, so only that is fetched again.
public enum RepoEvents {
    public struct Change: Sendable, Equatable {
        public var pullRequests: Set<Int> = []      // opened, pushed to, reviewed, commented on, merged or closed
        public var branches: Set<String> = []       // pushed to
        public var newest: String?                  // the id of the newest event, to tell new ones from ones already seen
        public var isEmpty: Bool { pullRequests.isEmpty && branches.isEmpty }
    }

    /// Reads the feed, newest first, up to (not including) the event with id `since`.
    public static func changes(in json: String, since: String?) -> Change {
        var out = Change()
        guard let list = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [[String: Any]] else { return out }
        out.newest = list.first?["id"] as? String
        for e in list {
            if let since, (e["id"] as? String) == since { break }
            let payload = e["payload"] as? [String: Any] ?? [:]
            switch e["type"] as? String {
            case "PushEvent":
                if let ref = payload["ref"] as? String, ref.hasPrefix("refs/heads/") { out.branches.insert(String(ref.dropFirst(11))) }
            case "PullRequestEvent", "PullRequestReviewEvent", "PullRequestReviewCommentEvent", "PullRequestReviewThreadEvent":
                if let n = (payload["number"] as? Int) ?? ((payload["pull_request"] as? [String: Any])?["number"] as? Int) { out.pullRequests.insert(n) }
            case "IssueCommentEvent":
                // A comment on a pull request arrives as a comment on an issue that has a pull_request key.
                if let issue = payload["issue"] as? [String: Any], issue["pull_request"] != nil, let n = issue["number"] as? Int { out.pullRequests.insert(n) }
            default: break
            }
        }
        return out
    }
}

extension GitHubClient {
    /// Asks for `path` only if it changed since the version with this ETag. Never throws: a failure is a reply with status 0.
    public func conditional(_ path: String, etag: String?) async -> GitHubReply {
        var args = ["api", "-i", path]
        if let etag { args += ["-H", "If-None-Match: " + etag] }
        return GitHubReply.parse(await Shell.capture("gh", args, cwd: repoURL, timeout: 20).stdout)
    }
}
