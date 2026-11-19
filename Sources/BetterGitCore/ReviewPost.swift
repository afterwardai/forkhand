import Foundation

/// What gets written to a pull request when the agent's scan is posted as a review.
public enum ReviewComposer {
    public enum Event: String, Sendable, CaseIterable {
        case comment, requestChanges
        public var title: String { self == .comment ? "Comment" : "Request changes" }
        var flag: String { self == .comment ? "--comment" : "--request-changes" }
    }

    /// A review body in Markdown: the verdict, what the agent found (file named, severity marked), what it says is affected,
    /// and where the review came from. Secrets are removed again in case the agent quoted one.
    public static func body(risk: PRRisk, verdict v: AgentVerdict, floors: Bool = true) -> String {
        var out = ["### Risk scan: \(risk.tier.title)", "", v.summary]
        if v.behaviourChange { out += ["", "**Changes behaviour** for existing callers or users."] }
        if floors, !risk.floors.isEmpty {
            out += ["", "**Needs a person:**"] + risk.floors.map { "- \($0)" }
        }
        if !v.findings.isEmpty {
            out += ["", "**Findings**"]
            for f in v.findings {
                let mark = f.level == .high ? "🔴" : f.level == .medium ? "🟠" : "🟢"
                var line = "- \(mark) **\(f.title)**"
                if let file = f.file, !file.isEmpty { line += " (`\(file)`)" }
                out.append(line)
                if !f.detail.isEmpty { out.append("  \(f.detail.replacingOccurrences(of: "\n", with: " "))") }
            }
        }
        if !v.affected.isEmpty {
            out += ["", "**Affected**"] + v.affected.map { "- `\($0)`" }
        }
        let model = v.model.map { " by \($0)" } ?? ""
        out += ["", "<sub>Generated\(model) from the diff and the repository. It can be wrong: check the findings before relying on them.</sub>"]
        return Redactor.redact(out.joined(separator: "\n"))
    }
}

extension GitHubClient {
    /// Posts a review. The body goes in on stdin, so it never appears in a process listing and has no length limit.
    public func postReview(number: Int, body: String, event: ReviewComposer.Event) async throws {
        let out = await Shell.capture("gh", ["pr", "review", String(number), event.flag, "--body-file", "-"], cwd: repoURL, stdin: body, timeout: 60)
        if out.timedOut { throw CommandError(command: "gh pr review", status: -1, stderr: "GitHub took too long to answer.") }
        guard out.status == 0 else {
            let msg = out.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw CommandError(command: "gh pr review", status: out.status, stderr: msg.isEmpty ? out.stdout : msg)
        }
    }
}
