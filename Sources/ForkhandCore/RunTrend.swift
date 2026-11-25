import Foundation

/// Numbers for the Overview tiles and its conflicts card: how many runs, against the stretch before, and what was cleared this week. Pure, so tested.
public enum RunTrend {
    public struct Change: Sendable, Equatable {
        public var current: Int
        public var previous: Int
        /// Percent against the stretch before; nil when there was nothing before to compare with.
        public var percent: Int? { previous > 0 ? Int((Double(current - previous) / Double(previous) * 100).rounded()) : nil }
    }

    private static func started(_ r: JobRun) -> Bool { r.status != .queued }

    /// Runs started in the last `days` days, against the same number of days before that.
    public static func change(_ runs: [JobRun], days: Int, now: Date = .now) -> Change {
        let end = now, mid = now.addingTimeInterval(-Double(days) * 86_400), start = now.addingTimeInterval(-Double(days) * 2 * 86_400)
        let c = runs.filter { started($0) && $0.startedAt > mid && $0.startedAt <= end }.count
        let p = runs.filter { started($0) && $0.startedAt > start && $0.startedAt <= mid }.count
        return Change(current: c, previous: p)
    }

    /// Runs started in each of the last `weeks` weeks, oldest first, the last one ending now.
    public static func weekly(_ runs: [JobRun], weeks: Int, now: Date = .now) -> [Int] {
        (0..<max(weeks, 0)).map { i in
            let end = now.addingTimeInterval(-Double(weeks - 1 - i) * 7 * 86_400), start = end.addingTimeInterval(-7 * 86_400)
            return runs.filter { started($0) && $0.startedAt > start && $0.startedAt <= end }.count
        }
    }

    public struct Week: Sendable, Equatable {
        /// Cleared on each of the last seven days, oldest first.
        public var perDay: [Int]
        public var total: Int { perDay.reduce(0, +) }
        public var previous: Int
        public var change: Change { Change(current: total, previous: previous) }
        /// Running total by day, for the area under the headline.
        public var cumulative: [Int] { perDay.reduce(into: [Int]()) { $0.append(($0.last ?? 0) + $1) } }
    }

    /// Runs of one kind that finished well in the last seven days, by day, and the seven days before.
    public static func cleared(_ runs: [JobRun], kind: JobKind, now: Date = .now) -> Week {
        let done = runs.filter { $0.kind == kind && $0.status == .done }
        func at(_ r: JobRun) -> Date { r.finishedAt ?? r.startedAt }
        let perDay = (0..<7).map { i -> Int in
            let end = now.addingTimeInterval(-Double(6 - i) * 86_400), start = end.addingTimeInterval(-86_400)
            return done.filter { at($0) > start && at($0) <= end }.count
        }
        let before = done.filter { at($0) > now.addingTimeInterval(-14 * 86_400) && at($0) <= now.addingTimeInterval(-7 * 86_400) }.count
        return Week(perDay: perDay, previous: before)
    }
}
