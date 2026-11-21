import Foundation

/// What you can do to a pull request from its page, as on GitHub. Each is one `gh` command; text goes in on stdin.
public enum PRAction: Sendable, Hashable {
    public enum Merge: String, Sendable, CaseIterable {
        case squash, merge, rebase
        public var title: String { switch self { case .squash: "Squash and merge"; case .merge: "Create a merge commit"; case .rebase: "Rebase and merge" } }
    }
    case approve(String)
    case requestChanges(String)
    case comment(String)
    case ready
    case draft
    case close
    case reopen
    /// `method` nil leaves the choice to the repository, which is what a merge queue needs. `auto` merges once the requirements are met.
    case merge(Merge?, auto: Bool)
    case updateBranch(rebase: Bool)
    case requestReview([String])

    public func arguments(number n: Int) -> [String] {
        let n = String(n)
        switch self {
        case .approve(let b): return ["pr", "review", n, "--approve"] + (Self.blank(b) ? [] : ["--body-file", "-"])
        case .requestChanges: return ["pr", "review", n, "--request-changes", "--body-file", "-"]
        case .comment: return ["pr", "comment", n, "--body-file", "-"]
        case .ready: return ["pr", "ready", n]
        case .draft: return ["pr", "ready", n, "--undo"]
        case .close: return ["pr", "close", n]
        case .reopen: return ["pr", "reopen", n]
        case .merge(let m, let auto): return ["pr", "merge", n] + (m.map { ["--" + $0.rawValue] } ?? []) + (auto ? ["--auto"] : [])
        case .updateBranch(let rebase): return ["pr", "update-branch", n] + (rebase ? ["--rebase"] : [])
        case .requestReview(let who): return ["pr", "edit", n, "--add-reviewer", who.joined(separator: ",")]
        }
    }

    public var stdin: String? {
        switch self {
        case .approve(let b): Self.blank(b) ? nil : b
        case .requestChanges(let b), .comment(let b): b
        default: nil
        }
    }

    /// Request changes and a comment say nothing without text; a reviewer needs a name.
    public var valid: Bool {
        switch self {
        case .requestChanges(let b), .comment(let b): !Self.blank(b)
        case .requestReview(let who): !who.isEmpty
        default: true
        }
    }

    /// Said while it runs, and when it is done.
    public var doing: String {
        switch self {
        case .approve: "Approving…"; case .requestChanges: "Requesting changes…"; case .comment: "Commenting…"
        case .ready: "Marking ready…"; case .draft: "Converting to draft…"; case .close: "Closing…"; case .reopen: "Reopening…"
        case .merge(_, let auto): auto ? "Setting it to merge when ready…" : "Merging…"
        case .updateBranch: "Updating the branch…"; case .requestReview: "Requesting a review…"
        }
    }
    public var done: String {
        switch self {
        case .approve: "Approved"; case .requestChanges: "Changes requested"; case .comment: "Comment posted"
        case .ready: "Ready for review"; case .draft: "Converted to draft"; case .close: "Closed"; case .reopen: "Reopened"
        case .merge(_, let auto): auto ? "Will merge when ready" : "Merged"
        case .updateBranch: "Branch updated"; case .requestReview: "Review requested"
        }
    }

    static func blank(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Names typed as "ann, @bob  cy" become ["ann", "bob", "cy"].
    public static func reviewers(from text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" }).map { $0.hasPrefix("@") ? String($0.dropFirst()) : String($0) }.filter { !$0.isEmpty }
    }
}

extension GitHubClient {
    public func perform(_ action: PRAction, number: Int) async throws {
        let args = action.arguments(number: number)
        let out = await Shell.capture("gh", args, cwd: repoURL, stdin: action.stdin, timeout: 90)
        let name = "gh " + args.prefix(2).joined(separator: " ")
        if out.timedOut { throw CommandError(command: name, status: -1, stderr: "GitHub took too long to answer.") }
        guard out.status == 0 else {
            let msg = out.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw CommandError(command: name, status: out.status, stderr: msg.isEmpty ? out.stdout : msg)
        }
    }
}
