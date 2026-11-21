import Foundation

/// What the factory cost and what it got, read from the run ledger. Only counts runs the app itself recorded.
public struct InsightsSummary: Sendable {
    public struct Suggestion: Sendable, Hashable {
        public enum Tone: String, Sendable { case save, fix, learn }
        public var tone: Tone
        public var title: String
        public var detail: String
    }
    public struct Week: Sendable, Hashable { public var start: Date; public var runs: Int; public var failed: Int; public var cost: Double }

    public var days: Int
    public var runs = 0, failed = 0, posted = 0, finished = 0
    public var cost = 0.0
    public var byKind: [(kind: JobKind, cost: Double, runs: Int)] = []
    public var weeks: [Week] = []
    public var suggestions: [Suggestion] = []

    public var avgCost: Double { runs == 0 ? 0 : cost / Double(runs) }
    /// Share of finished runs whose result was posted to GitHub.
    public var postedRate: Double { finished == 0 ? 0 : Double(posted) / Double(finished) }
    public var failureRate: Double { runs == 0 ? 0 : Double(failed) / Double(runs) }
}

public enum Insights {
    public static func summarize(_ all: [JobRun], days: Int, now: Date = .now, calendar: Calendar = .current) -> InsightsSummary {
        let since = calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: now)) ?? now
        let runs = all.filter { $0.startedAt >= since }
        var s = InsightsSummary(days: days)
        var kinds: [JobKind: (Double, Int, Int, Int, Int)] = [:]   // cost, runs, failed, finished, posted
        for r in runs {
            s.runs += 1; s.cost += r.costUSD ?? 0
            let posted = r.posts.isEmpty ? 0 : 1
            if r.status == .failed { s.failed += 1 }
            if r.status != .running { s.finished += 1 }
            s.posted += posted
            var k = kinds[r.kind] ?? (0, 0, 0, 0, 0)
            k.0 += r.costUSD ?? 0; k.1 += 1; k.2 += r.status == .failed ? 1 : 0; k.3 += r.status == .running ? 0 : 1; k.4 += posted
            kinds[r.kind] = k
        }
        s.byKind = kinds.map { ($0.key, $0.value.0, $0.value.1) }.sorted { ($0.1, $1.0.rawValue) > ($1.1, $0.0.rawValue) }
        // Weekly buckets, oldest first, ending with the week of `now`.
        var weeks: [Date: InsightsSummary.Week] = [:]
        for r in runs {
            let w = calendar.dateInterval(of: .weekOfYear, for: r.startedAt)?.start ?? r.startedAt
            var x = weeks[w] ?? .init(start: w, runs: 0, failed: 0, cost: 0)
            x.runs += 1; x.cost += r.costUSD ?? 0; if r.status == .failed { x.failed += 1 }
            weeks[w] = x
        }
        s.weeks = weeks.values.sorted { $0.start < $1.start }
        // Suggestions: only what the numbers actually say.
        for (kind, k) in kinds.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            if k.1 >= 3, Double(k.2) / Double(k.1) >= 0.4 {
                s.suggestions.append(.init(tone: .fix, title: "\(kind.title) fails \(k.2) times in \(k.1)",
                                           detail: "Open its failed runs to see where the agent stops. A missing key, a budget that is too low or a timeout are the usual causes."))
            }
            if kind.output == .markdown || kind == .reviewPR, kind.scope == .pullRequest, k.3 >= 5, k.4 == 0 {
                s.suggestions.append(.init(tone: .learn, title: "\(k.3) \(kind.title.lowercased()) runs finished and none were posted",
                                           detail: "Either the results are not useful yet, or posting takes too many steps. Check one result and tighten the task's instructions."))
            }
        }
        if s.cost > 0, let top = s.byKind.first, top.cost / s.cost >= 0.6, s.byKind.count > 1 {
            s.suggestions.append(.init(tone: .save, title: "\(top.kind.title) is \(Int((top.cost / s.cost * 100).rounded()))% of the spend",
                                       detail: "Try a cheaper model for it, or lower its budget in .factory/budgets.yml."))
        }
        return s
    }
}
