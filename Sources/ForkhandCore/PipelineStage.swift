import Foundation

/// The board's columns, left to right. A pull request sits in the one that says who or what it waits for.
public enum PipelineStage: Int, CaseIterable, Sendable, Comparable, Identifiable {
    case implement, validate, review, ready

    public var id: Int { rawValue }
    public static func < (a: PipelineStage, b: PipelineStage) -> Bool { a.rawValue < b.rawValue }

    public var title: String {
        switch self { case .implement: "Implement"; case .validate: "Validate"; case .review: "Review"; case .ready: "Ready to ship" }
    }
    public var waitsFor: String {
        switch self { case .implement: "Author or agent"; case .validate: "Checks"; case .review: "You"; case .ready: "Merge order" }
    }

    /// Draft: still being written. Red or running checks, or a conflict: validating. Approved, green and clean: ready. Otherwise it waits for a review.
    public static func stage(for pr: PullRequest) -> PipelineStage {
        if pr.isDraft { return .implement }
        if pr.checks == .failing || pr.checks == .pending || pr.mergeable == .conflicting { return .validate }
        if pr.review == .approved && pr.checks == .passing && pr.mergeable != .conflicting { return .ready }
        return .review
    }

    /// Open PRs grouped by stage, each column riskiest first (then most recently updated).
    public static func board(_ prs: [PullRequest], risk: [Int: RiskTier]) -> [PipelineStage: [PullRequest]] {
        var out: [PipelineStage: [PullRequest]] = [:]
        for pr in prs { out[stage(for: pr), default: []].append(pr) }
        for (k, v) in out {
            out[k] = v.sorted { a, b in
                let ra = risk[a.number]?.rawValue ?? -1, rb = risk[b.number]?.rawValue ?? -1
                if ra != rb { return ra > rb }
                return (a.updatedAt ?? .distantPast) > (b.updatedAt ?? .distantPast)
            }
        }
        return out
    }
}
