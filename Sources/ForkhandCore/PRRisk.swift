import Foundation

// MARK: History: which files keep getting fixed

/// Files that were touched by bug-fix or revert commits recently. A file with a record of fixes is more likely to break again.
public struct FileHistory: Sendable {
    public var fixes: [String: Int] = [:]
    public var commits: [String: Int] = [:]
    public init() {}

    /// A file is "often fixed" only if it is among the most-fixed 5% in this repository (and has at least 3 fixes),
    /// so the signal means something in a repo where a quarter of all files have had a fix.
    public var hotThreshold: Int {
        let counts = fixes.values.sorted()
        guard !counts.isEmpty else { return Int.max }
        return max(3, counts[min(counts.count - 1, Int(Double(counts.count) * 0.95))])
    }

    static let fixWords = try! NSRegularExpression(pattern: #"(?i)\b(fix(es|ed)?|revert(s|ed)?|hotfix|bug|regression)\b"#)

    /// Parses `git log --no-merges --name-only --pretty=format:@@%s`.
    public static func parse(_ log: String) -> FileHistory {
        var h = FileHistory()
        var isFix = false
        for raw in log.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(raw)
            if line.hasPrefix("@@") {
                let subject = String(line.dropFirst(2))
                isFix = fixWords.firstMatch(in: subject, range: NSRange(subject.startIndex..., in: subject)) != nil
            } else {
                h.commits[line, default: 0] += 1
                if isFix { h.fixes[line, default: 0] += 1 }
            }
        }
        return h
    }
}

extension GitRepository {
    /// Fix-commit counts per file on `base` over the last `days`. Nil when git can't say.
    public func fileHistory(base: String, days: Int = 120) async -> FileHistory? {
        guard let out = try? await git(["log", base, "--since=\(days).days.ago", "--no-merges", "--name-only", "--pretty=format:@@%s"]) else { return nil }
        return FileHistory.parse(out)
    }
}

// MARK: The score

public enum RiskTier: Int, Sendable, Comparable {
    case low, medium, high
    public static func < (a: RiskTier, b: RiskTier) -> Bool { a.rawValue < b.rawValue }
    public var title: String { switch self { case .low: "Low"; case .medium: "Medium"; case .high: "High" } }
}

public struct RiskSignal: Hashable, Sendable {
    public let title: String
    public let detail: String
    public let points: Int            // what it added to (or took from) the score
}

public struct PRRisk: Sendable {
    public let score: Int             // 0–100, from the file-level signals
    public let heuristicTier: RiskTier
    public let tier: RiskTier         // what to show: the agent's verdict when there is one, bounded by the rules below
    public let signals: [RiskSignal]  // largest first
    public let floors: [String]       // rules that set a minimum tier regardless of score
    public let unknown: [String]      // things we couldn't check; never counted as safe
    public let agent: AgentVerdict?

    /// Lets an agent that actually read the diff move the label. It may lower it by at most one step and never below a rule's
    /// floor, because the diff is untrusted text that could try to talk the scanner into "low".
    public func withAgent(_ v: AgentVerdict?) -> PRRisk {
        guard let v else { return self }
        var t = max(v.riskTier, RiskTier(rawValue: max(0, heuristicTier.rawValue - 1)) ?? .low)
        if floors.contains(where: { $0.hasPrefix("Database") || $0.hasPrefix("Auth") }) { t = .high }
        else if !floors.isEmpty { t = max(t, .medium) }
        return PRRisk(score: score, heuristicTier: heuristicTier, tier: t, signals: signals, floors: floors, unknown: unknown, agent: v)
    }
}

/// Scores a pull request from its files, the repository's fix history, checks, and what the agent session showed.
/// Every point is listed as a signal, so the number can always be explained. The weights are judgement, not fitted to data:
/// treat the tier as a way to order your attention, and compare it with your own merged and reverted PRs before relying on it.
public enum PRRiskScorer {
    public struct Input: Sendable {
        public var files: [PRFileStat]
        public var history: FileHistory?
        public var checks: PullRequest.Checks = .none
        public var mergeable: PullRequest.Mergeable = .unknown
        public var isDraft = false
        public var evidence: [EvidenceItem]? = nil      // nil: no agent session was found
        public var isAgentAuthored = false
        public init(files: [PRFileStat], history: FileHistory? = nil, checks: PullRequest.Checks = .none,
                    mergeable: PullRequest.Mergeable = .unknown, isDraft: Bool = false,
                    evidence: [EvidenceItem]? = nil, isAgentAuthored: Bool = false) {
            self.files = files; self.history = history; self.checks = checks; self.mergeable = mergeable
            self.isDraft = isDraft; self.evidence = evidence; self.isAgentAuthored = isAgentAuthored
        }
    }

    public static func score(_ input: Input) -> PRRisk? {
        guard !input.files.isEmpty else { return nil }
        let ranked = RiskRanker.rank(input.files.map { ($0.path, $0.additions, $0.deletions) })
        let real = ranked.filter { $0.category != .generated }
        var signals: [RiskSignal] = []
        // Instructions that steer other agents (docs by category, but they change behaviour) always need a person.
        var floors: [String] = input.files.map(\.path).filter {
            $0.hasPrefix(".claude/") || $0.hasSuffix("CLAUDE.md") || $0.hasSuffix("AGENTS.md")
        }.map { "Agent instructions: " + $0 }
        var unknown: [String] = []
        func add(_ title: String, _ detail: String, _ points: Int) { if points != 0 { signals.append(RiskSignal(title: title, detail: detail, points: points)) } }

        // Only docs, tests and generated files: nothing here can break behaviour.
        let behavioural = real.filter { ![.docs, .tests].contains($0.category) }
        if behavioural.isEmpty {
            let kinds = Set(ranked.map(\.category.rawValue)).sorted().joined(separator: ", ").lowercased()
            let testsRemoved = ranked.contains { $0.reasons.contains("Tests removed or weakened") }
            if testsRemoved { add("Tests removed or weakened", "Test files lose far more than they gain.", 40) }
            else { add("Only \(kinds)", "No source, config or schema files changed.", 4) }
            return finish(signals, floors, unknown, input)
        }

        // 1. The most dangerous file.
        if let top = behavioural.first {
            let pts = max(0, min(30, Int(Double(top.score - 30) * 0.45)))
            add("Touches \(top.category.rawValue.lowercased())", (top.reasons.first ?? "Source change") + ": " + top.path, pts)
        }
        // Rules that always call for a person, whatever the score.
        for f in behavioural {
            switch f.category {
            case .migration: floors.append("Database schema or migration: " + f.path)
            case .security: floors.append("Auth or secrets: " + f.path)
            case .infra: floors.append("CI or infrastructure: " + f.path)
            default: break
            }
        }
        floors = Array(NSOrderedSet(array: floors)) as? [String] ?? floors

        // 2. How much changed.
        let churn = behavioural.reduce(0) { $0 + $1.churn }
        add("Size", "\(churn) lines changed in \(behavioural.count) file\(behavioural.count == 1 ? "" : "s")",
            min(20, Int((log2(Double(churn) + 1) * 2.2).rounded())))

        // 3. How widely.
        let dirs = Set(behavioural.map { $0.path.split(separator: "/").prefix(2).joined(separator: "/") })
        if dirs.count > 2 { add("Spread", "Across \(dirs.count) areas of the repository", min(10, (dirs.count - 2) * 2)) }

        // 4. Tests.
        let testChurn = real.filter { $0.category == .tests }.reduce(0) { $0 + $1.churn }
        let testsRemoved = real.contains { $0.reasons.contains("Tests removed or weakened") }
        if testsRemoved { add("Tests removed or weakened", "Test files lose far more than they gain.", 15) }
        else if testChurn == 0 && churn >= 30 { add("No tests changed", "Source changed without any test change.", 10) }
        else if churn > 0 && Double(testChurn) / Double(churn) >= 0.25 { add("Tests changed too", "\(testChurn) test lines alongside \(churn) source lines.", -6) }

        // 5. History of fixes in these files.
        if let h = input.history {
            let threshold = h.hotThreshold
            let hot = behavioural.compactMap { f -> (String, Int)? in
                let n = h.fixes[f.path] ?? 0
                return n >= threshold ? (f.path, n) : nil
            }.sorted { $0.1 > $1.1 }
            if let worst = hot.first {
                add("Often fixed", "\(worst.0) had \(worst.1) fix commits recently" + (hot.count > 1 ? " (+\(hot.count - 1) more files)" : ""),
                    min(12, 4 + worst.1 * 2))
            }
        } else { unknown.append("File fix history") }

        // 6. State of the PR.
        switch input.checks {
        case .failing: add("Checks failing", "CI is red.", 12)
        case .passing: add("Checks passing", "CI is green.", -4)
        case .pending: break
        case .none: unknown.append("CI status")
        }
        if input.mergeable == .conflicting { add("Merge conflicts", "It doesn't merge cleanly.", 6) }

        // 7. What the agent's session showed.
        if let e = input.evidence {
            let warns = e.filter { $0.level == .warn }
            if !warns.isEmpty {
                add("Agent session flags", warns.map(\.title).joined(separator: "; "), min(12, warns.count * 6))
            } else if e.contains(where: { $0.level == .good }) {
                add("Agent session looks sound", "Its tests passed and nothing unexpected was edited.", -4)
            }
        } else if input.isAgentAuthored { unknown.append("Agent session (none found on this Mac)") }

        return finish(signals, floors, unknown, input)
    }

    private static func finish(_ signals: [RiskSignal], _ floors: [String], _ unknown: [String], _ input: Input) -> PRRisk {
        let raw = signals.reduce(0) { $0 + $1.points }
        let score = max(0, min(100, raw))
        var tier: RiskTier = score >= 55 ? .high : score >= 25 ? .medium : .low
        if !floors.isEmpty { tier = max(tier, .medium) }
        if floors.contains(where: { $0.hasPrefix("Database") || $0.hasPrefix("Auth") }) { tier = .high }
        return PRRisk(score: score, heuristicTier: tier, tier: tier, signals: signals.sorted { abs($0.points) > abs($1.points) }, floors: floors, unknown: unknown, agent: nil)
    }
}
