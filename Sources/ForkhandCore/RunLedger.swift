import Foundation

/// What the factory has been doing, read from the runs it recorded: how much it spent, what is running, what finished. Every agent run, a job or a
/// background risk scan, is one entry, so these numbers are exact for what the app ran.
public enum RunLedger {
    public static func startOfDay(_ date: Date = .now, calendar: Calendar = .current) -> Date { calendar.startOfDay(for: date) }

    /// Runs an agent of ours is working on. Work handed to another tool doesn't take one of our slots.
    public static func running(_ runs: [JobRun]) -> [JobRun] { runs.filter { $0.status == .running && $0.external == nil }.sorted { $0.startedAt > $1.startedAt } }

    public struct Totals: Sendable, Equatable { public var runs = 0, failed = 0, posted = 0; public var cost = 0.0 }

    /// Runs that started at or after `since`.
    public static func totals(_ runs: [JobRun], since: Date) -> Totals {
        var t = Totals()
        for r in runs where r.startedAt >= since {
            t.runs += 1; t.cost += r.costUSD ?? 0
            if r.status == .failed { t.failed += 1 }
            t.posted += r.posts.count
        }
        return t
    }

    /// Spend by kind since `since`, biggest first.
    public static func spendByKind(_ runs: [JobRun], since: Date) -> [(kind: JobKind, cost: Double)] {
        var by: [JobKind: Double] = [:]
        for r in runs where r.startedAt >= since { by[r.kind, default: 0] += r.costUSD ?? 0 }
        return by.filter { $0.value > 0 }.map { ($0.key, $0.value) }.sorted { ($0.cost, $1.kind.rawValue) > ($1.cost, $0.kind.rawValue) }
    }

    public static func recent(_ runs: [JobRun], limit: Int = 8) -> [JobRun] { Array(runs.sorted { $0.startedAt > $1.startedAt }.prefix(limit)) }
}

/// What needs a person, in the order to look at it: sent-back and red PRs first, then reviews asked of you, then conflicts; within a kind the riskiest first.
public enum NeedsYou {
    static let kinds: [InboxKind] = [.changesRequested, .ciFailing, .reviewRequested, .conflicts]

    public static func rank(_ items: [InboxItem], risk: [Int: RiskTier]) -> [InboxItem] {
        items.filter { kinds.contains($0.kind) }.sorted { a, b in
            let ka = kinds.firstIndex(of: a.kind) ?? 9, kb = kinds.firstIndex(of: b.kind) ?? 9
            if ka != kb { return ka < kb }
            let ra = a.pr.flatMap { risk[$0.number] }?.rawValue ?? -1, rb = b.pr.flatMap { risk[$0.number] }?.rawValue ?? -1
            if ra != rb { return ra > rb }
            return (a.date ?? .distantPast) > (b.date ?? .distantPast)
        }
    }
}
