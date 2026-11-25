import Foundation

/// What to tell someone before an agent starts: roughly what it will cost, and whether that goes past the day's budget. Pure, so it is tested.
public enum RunPreview {
    /// What one run of this kind usually costs: the mean of the last ten finished runs that cost something, else the per-run cap.
    public static func estimate(_ kind: JobKind, runs: [JobRun], fallback: Double) -> Double {
        let costs = runs.filter { $0.kind == kind && ($0.status == .done || $0.status == .failed) && ($0.costUSD ?? 0) > 0 }
            .sorted { $0.startedAt > $1.startedAt }.prefix(10).map { $0.costUSD ?? 0 }
        guard !costs.isEmpty else { return fallback }
        return costs.reduce(0, +) / Double(costs.count)
    }

    /// Starting `count` runs would take the day's spend past the cap.
    public static func overBudget(spent: Double, estimate: Double, count: Int, cap: Double) -> Bool {
        cap > 0 && spent + estimate * Double(max(count, 0)) > cap
    }

    /// The first `limit` of a list for a sheet, and how many were left out.
    public static func head<T>(_ items: [T], limit: Int) -> (shown: [T], more: Int) {
        (Array(items.prefix(limit)), max(items.count - limit, 0))
    }
}
