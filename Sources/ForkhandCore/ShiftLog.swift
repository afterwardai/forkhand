import Foundation

// Mission Control: the last day's runs laid out on lanes, one lane per agent slot, and what a free slot could usefully do next.

public struct RunSpan: Identifiable, Sendable, Hashable {
    public let id: String
    public let title: String
    public let kind: JobKind
    public let custom: String?          // a custom job's own id, so each gets its own colour
    public let start: Date
    public let end: Date
    public let live: Bool
    public let failed: Bool
    public let posted: Bool
    public init(id: String, title: String, kind: JobKind, custom: String? = nil, start: Date, end: Date, live: Bool = false, failed: Bool = false, posted: Bool = false) {
        self.id = id; self.title = title; self.kind = kind; self.custom = custom; self.start = start; self.end = end; self.live = live; self.failed = failed; self.posted = posted
    }
}

public enum ShiftLog {
    /// The runs that touch the window, as spans. A run still going ends at `now`; one that never started (queued) is left out.
    public static func spans(_ runs: [JobRun], now: Date = .now, window: TimeInterval = 86_400) -> [RunSpan] {
        let from = now.addingTimeInterval(-window)
        return runs.compactMap { r in
            guard r.status != .queued else { return nil }
            let live = r.status == .running
            let end = r.status == .running ? now : (r.finishedAt ?? r.startedAt)
            guard end >= from, r.startedAt <= now else { return nil }
            return RunSpan(id: r.id, title: r.title, kind: r.kind, custom: r.custom?.templateID, start: max(r.startedAt, from), end: max(end, r.startedAt),
                           live: live, failed: r.status == .failed, posted: !r.posts.isEmpty)
        }.sorted { $0.start < $1.start }
    }

    /// Puts each span on the first lane that is free when it starts. Runs don't record which slot they used, so this is the tidiest layout
    /// that never overlaps two runs; if more ran at once than there are lanes, the extra one shares the lane that frees up soonest.
    public static func lanes(_ spans: [RunSpan], count: Int) -> [[RunSpan]] {
        let n = max(count, 1)
        var lanes = [[RunSpan]](repeating: [], count: n)
        var busyUntil = [Date](repeating: .distantPast, count: n)
        for s in spans.sorted(by: { $0.start < $1.start }) {
            let i = busyUntil.firstIndex { $0 <= s.start } ?? busyUntil.indices.min { busyUntil[$0] < busyUntil[$1] } ?? 0
            lanes[i].append(s); busyUntil[i] = max(busyUntil[i], s.end)
        }
        return lanes
    }

    /// Where a span sits on a lane: how far along it starts and how wide it is, both as fractions of the window.
    public static func place(_ s: RunSpan, now: Date, window: TimeInterval = 86_400) -> (x: Double, width: Double) {
        let from = now.addingTimeInterval(-window)
        let x = min(max(s.start.timeIntervalSince(from) / window, 0), 1)
        let w = min(max(s.end.timeIntervalSince(s.start) / window, 0), 1 - x)
        return (x, w)
    }
}

/// A job worth starting in a free slot, and why.
public struct NextJob: Identifiable, Sendable, Hashable {
    public let kind: JobKind
    public let pr: Int
    public let title: String
    public let why: String
    public var id: String { NextJobs.key(kind, pr) }
}

public enum NextJobs {
    public static func key(_ kind: JobKind, _ pr: Int) -> String { "\(kind.rawValue):\(pr)" }

    /// The most useful jobs to start now, best first: your red checks, then feedback left on your pull requests, then reviews asked of you,
    /// then your own pull requests no agent has reviewed. `skip` holds the kind-and-PR pairs that already ran recently or are running.
    public static func suggest(prs: [PullRequest], unresolved: [Int: Int], me: String?, skip: Set<String>, limit: Int = 4) -> [NextJob] {
        var out = [NextJob]()
        func add(_ kind: JobKind, _ pr: PullRequest, _ title: String, _ why: String) {
            guard !skip.contains(key(kind, pr.number)), !out.contains(where: { $0.pr == pr.number }) else { return }
            out.append(NextJob(kind: kind, pr: pr.number, title: title, why: why))
        }
        let newest = prs.sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
        let mine = newest.filter { WorkBoard.isAuthor($0, me: me) }
        for p in mine where p.mergeable == .conflicting { add(.resolveConflicts, p, "Resolve merge conflicts on #\(p.number)", "It no longer merges into \(p.base)") }
        for p in mine where p.checks == .failing { add(.fixCI, p, "Fix CI on #\(p.number)", "Its checks are failing") }
        for p in mine {
            let n = unresolved[p.number] ?? 0
            if n > 0 { add(.resolveFeedback, p, "Resolve feedback on #\(p.number)", n == 1 ? "1 comment thread is open" : "\(n) comment threads are open") }
        }
        for p in newest where WorkBoard.isReviewer(p, me: me) && !p.isDraft && p.review != .approved { add(.reviewPR, p, "Review PR on #\(p.number)", "You were asked to review it") }
        for p in mine where !p.isDraft { add(.reviewPR, p, "Review PR on #\(p.number)", "No agent has reviewed it yet") }
        return Array(out.prefix(limit))
    }
}
