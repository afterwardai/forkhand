import Foundation

/// A standing instruction: when something happens to a pull request, start an agent job on it, until a date or a spending limit. Pure rules; the
/// app supplies the pull requests and starts the jobs.
public struct Listener: Identifiable, Codable, Sendable, Hashable {
    public enum Trigger: String, Codable, CaseIterable, Sendable {
        case ciFails, reviewRequested, conflicts, filesChange
        public var title: String {
            switch self {
            case .ciFails: "CI fails on a pull request of mine"
            case .reviewRequested: "A review is requested of me"
            case .conflicts: "A pull request of mine gets merge conflicts"
            case .filesChange: "Files change in this checkout"
            }
        }
        /// What starts when it happens.
        public var job: JobKind { switch self { case .ciFails: .fixCI; case .reviewRequested: .reviewPR; case .conflicts: .resolveConflicts; case .filesChange: .wiki } }
        public var actionTitle: String { switch self { case .ciFails: "Fix CI"; case .reviewRequested: "Review it"; case .conflicts: "Resolve the conflicts"; case .filesChange: "Rebuild the wiki" } }
    }

    public var id = UUID().uuidString
    public var trigger: Trigger
    public var enabled = true
    public var expiresAt: Date?
    /// Stops starting jobs once what they have cost reaches this.
    public var capUSD: Double?
    public var createdAt = Date()
    /// The occurrences already acted on ("ci:3640"), so one failure starts one job. Forgotten when the condition clears.
    public var handled: [String] = []
    public var runIDs: [String] = []
    public var firedCount = 0
    /// For `filesChange`: which files to watch, such as `docs/**`.
    public var pattern: String?
    /// For `filesChange`: the commit the checkout was at when last looked at.
    public var lastSeen: String?

    public init(trigger: Trigger, expiresAt: Date? = nil, capUSD: Double? = nil, pattern: String? = nil) {
        self.trigger = trigger; self.expiresAt = expiresAt; self.capUSD = capUSD; self.pattern = pattern
    }

    public var title: String {
        trigger == .filesChange ? "Files matching “\(pattern ?? "docs/**")” change → " + trigger.actionTitle : trigger.title + " → " + trigger.actionTitle
    }

    public func isExpired(at now: Date = .now) -> Bool { expiresAt.map { $0 <= now } ?? false }
    public func isOverCap(spent: Double) -> Bool { capUSD.map { spent >= $0 } ?? false }
}

public enum ListenerEngine {
    public struct Fire: Sendable, Equatable {
        public var listenerID: String
        public var key: String
        public var prNumber: Int
        public var job: JobKind
    }
    public struct Outcome: Sendable, Equatable {
        public var fires: [Fire] = []
        /// Handled occurrences whose condition is gone, to forget so the next one counts.
        public var forget: [String: [String]] = [:]
    }

    /// Which pull requests a trigger is about, each with its key.
    static func matches(_ t: Listener.Trigger, in prs: [PullRequest], me: String?) -> [(key: String, pr: PullRequest)] {
        func mine(_ p: PullRequest) -> Bool { me.map { p.author.caseInsensitiveCompare($0) == .orderedSame } ?? false }
        switch t {
        case .ciFails: return prs.filter { mine($0) && $0.checks == .failing }.map { ("ci:\($0.number)", $0) }
        case .conflicts: return prs.filter { mine($0) && !$0.isDraft && $0.mergeable == .conflicting }.map { ("conflict:\($0.number)", $0) }
        case .filesChange: return []        // about files, not pull requests: see `changedFiles`
        case .reviewRequested:
            return prs.filter { p in !p.isDraft && p.review != .approved && (me.map { m in p.reviewers.contains { $0.caseInsensitiveCompare(m) == .orderedSame } } ?? false) }
                .map { ("review:\($0.number)", $0) }
        }
    }

    /// What to do now. At most one job per listener each time, so a burst of failures is worked through in turn, and none for a listener that is off,
    /// past its date, over its limit, or whose job is already running on that pull request.
    public static func evaluate(_ listeners: [Listener], prs: [PullRequest], me: String?, spent: (Listener) -> Double,
                                busy: (JobKind, Int) -> Bool, now: Date = .now) -> Outcome {
        var out = Outcome()
        for l in listeners {
            let hits = matches(l.trigger, in: prs, me: me)
            let live = Set(hits.map(\.key))
            let stale = l.handled.filter { !live.contains($0) && $0.hasPrefix(prefix(l.trigger)) }
            if !stale.isEmpty { out.forget[l.id] = stale }
            guard l.enabled, !l.isExpired(at: now), !l.isOverCap(spent: spent(l)) else { continue }
            if let next = hits.sorted(by: { $0.pr.number < $1.pr.number }).first(where: { !l.handled.contains($0.key) && !busy(l.trigger.job, $0.pr.number) }) {
                out.fires.append(Fire(listenerID: l.id, key: next.key, prNumber: next.pr.number, job: l.trigger.job))
            }
        }
        return out
    }

    static func prefix(_ t: Listener.Trigger) -> String { switch t { case .ciFails: "ci:"; case .conflicts: "conflict:"; case .reviewRequested: "review:"; case .filesChange: "files:" } }

    /// The files, from a list of changed paths, that a pattern covers. `**` matches any folders, `*` anything inside one name, `?` one character.
    public static func changedFiles(matching pattern: String, in paths: [String]) -> [String] { paths.filter { glob(pattern, $0) } }

    public static func glob(_ pattern: String, _ path: String) -> Bool {
        var regex = "^"
        let p = Array(pattern.trimmingCharacters(in: .whitespaces))
        var i = 0
        while i < p.count {
            let c = p[i]
            if c == "*" {
                if i + 1 < p.count, p[i + 1] == "*" {
                    i += 1
                    if i + 1 < p.count, p[i + 1] == "/" { i += 1; regex += "(?:.*/)?" } else { regex += ".*" }
                } else { regex += "[^/]*" }
            } else if c == "?" { regex += "[^/]" }
            else { regex += NSRegularExpression.escapedPattern(for: String(c)) }
            i += 1
        }
        return path.range(of: regex + "$", options: .regularExpression) != nil
    }
}
