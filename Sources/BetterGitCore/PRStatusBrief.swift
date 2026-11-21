import Foundation

/// Where a pull request stands, in plain lines, for an agent. Built from what the app already read, so an agent starts from the facts
/// (a red check, a conflict with the base, a reviewer waiting) and doesn't have to rediscover them or guess.
public enum PRStatusBrief {
    public static func text(pr: PullRequest, failing: [FailingCheck], feedback: FeedbackSummary?, clashes: String, now: Date = .now) -> String {
        var l = [String]()
        l.append("- State: " + (pr.isDraft ? "draft (CI may skip jobs for a draft)" : "open, ready for review"))
        switch pr.checks {
        case .passing: l.append("- Checks: all reported checks pass.")
        case .pending: l.append("- Checks: still running.")
        case .none: l.append("- Checks: none reported for the latest commit.")
        case .failing:
            l.append("- Checks: FAILING" + (failing.isEmpty ? "." : ": " + failing.prefix(12).map { $0.name + ($0.url.map { " (\($0.absoluteString))" } ?? "") }.joined(separator: "; ")))
        }
        switch pr.mergeable {
        case .conflicting: l.append("- Merge: CONFLICTS with \(pr.base). It cannot merge until they are resolved, and checks that run on the merge result will fail or not run.")
        case .mergeable: l.append("- Merge: merges cleanly into \(pr.base).")
        case .unknown: l.append("- Merge: GitHub hasn't said yet whether it merges cleanly.")
        }
        var review: String = switch pr.review { case .approved: "approved"; case .changesRequested: "changes requested"; case .required: "review required"; case .none: "no review yet" }
        if let f = feedback {
            if !f.changes.isEmpty { review = "changes requested by " + f.changes.joined(separator: ", ") }
            else if !f.approved.isEmpty { review = "approved by " + f.approved.joined(separator: ", ") }
            if !f.requested.isEmpty { review += "; waiting on " + f.requested.joined(separator: ", ") }
            l.append("- Review: \(review). \(f.unresolved) open comment thread\(f.unresolved == 1 ? "" : "s"), \(f.resolved) resolved.")
        } else { l.append("- Review: \(review).") }
        if !clashes.isEmpty { l.append("- Other open pull requests that change the same files: \(clashes)") }
        if let u = pr.updatedAt { l.append("- Last updated \(Int(now.timeIntervalSince(u) / 60)) minutes before this run.") }
        return l.joined(separator: "\n")
    }
}
