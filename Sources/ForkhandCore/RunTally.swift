import Foundation

/// How many runs started each day, split by who ran them: the data behind the activity chart. Pure, so it is tested without an app.
public enum RunTally {
    public struct Bucket: Identifiable, Sendable, Equatable {
        public var day: Date
        public var series: String
        public var count: Int
        public var id: String { "\(day.timeIntervalSince1970)|\(series)" }
    }
    public struct Result: Sendable, Equatable {
        public var buckets: [Bucket] = []
        /// The names in the chart, most runs first; the ones past the limit are folded into "Other", which comes last.
        public var series: [String] = []
        public var total = 0
        public var days: [Date] = []
    }
    public static let other = "Other"

    public static func byDay(_ runs: [JobRun], days: Int = 30, now: Date = .now, calendar: Calendar = .current, maxSeries: Int = 7, series name: (JobRun) -> String) -> Result {
        let today = calendar.startOfDay(for: now)
        guard days > 0, let first = calendar.date(byAdding: .day, value: -(days - 1), to: today) else { return Result() }
        let window = (0..<days).compactMap { calendar.date(byAdding: .day, value: $0, to: first) }
        let inWindow = runs.filter { $0.status != .queued && $0.startedAt >= first && $0.startedAt < (calendar.date(byAdding: .day, value: 1, to: today) ?? now) }
        var totals: [String: Int] = [:]
        for r in inWindow { totals[name(r), default: 0] += 1 }
        let ranked = totals.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
        let kept = Array(ranked.prefix(maxSeries))
        var counts: [Date: [String: Int]] = [:]
        for r in inWindow {
            let n = name(r), s = kept.contains(n) ? n : other
            counts[calendar.startOfDay(for: r.startedAt), default: [:]][s, default: 0] += 1
        }
        var out = Result(); out.days = window; out.total = inWindow.count
        out.series = kept + (ranked.count > maxSeries ? [other] : [])
        for d in window { for s in out.series { if let c = counts[d]?[s], c > 0 { out.buckets.append(Bucket(day: d, series: s, count: c)) } } }
        return out
    }
}
