import Foundation

/// One finding turned into a comment on a line of the diff.
public struct InlineDraft: Identifiable, Hashable, Sendable {
    public let id: String
    public let path: String
    public let line: Int
    public var body: String
    public let severity: ReviewSeverity
    public let category: ReviewCategory
    public let badge: String
    public let title: String
    /// Hygiene suggestions start unticked: they are opinions, and a reviewer should choose to post them.
    public var include = true
}

public enum ReviewInline {
    /// The new-file lines GitHub accepts a comment on: the added and unchanged lines inside the diff's hunks.
    public static func eligible(_ diffs: [FileDiff]) -> [String: Set<Int>] {
        var out: [String: Set<Int>] = [:]
        for d in diffs { out[d.path] = Set(d.hunks.flatMap { $0.lines }.filter { $0.kind != .delete && $0.kind != .noNewline }.compactMap(\.newNumber)) }
        return out
    }

    /// The diff path a finding's file refers to: the same path, or one that ends the other (agents sometimes drop a leading folder).
    static func resolve(_ file: String, in paths: [String]) -> String? {
        paths.first { $0 == file } ?? paths.first { $0.hasSuffix("/" + file) || file.hasSuffix("/" + $0) }
    }

    /// The comment text: how serious, who raised it, what is wrong and the fix. Secrets are removed in case an agent quoted one.
    public static func commentBody(_ f: ReviewFinding) -> String {
        var out = ["**\(f.badge)\(f.tag.map { " · \($0)" } ?? "")** · \(f.raisedBy.joined(separator: ", ")) — **\(f.title)**"]
        if !f.detail.isEmpty { out += ["", f.detail] }
        if let fix = f.fix { out += ["", f.category == .hygiene ? "**Simpler:** \(fix)" : "**Suggested fix:** \(fix)"] }
        if f.raisedBy.count > 1 { out += ["", "<sub>Raised independently by \(f.raisedBy.count) reviewers.</sub>"] }
        return Redactor.redact(out.joined(separator: "\n"))
    }

    /// Splits the findings into comments that can sit on a line of the diff and those that can't (no file or line, or a line the PR didn't touch).
    public static func plan(_ findings: [ReviewFinding], diffs: [FileDiff]) -> (inline: [InlineDraft], general: [ReviewFinding]) {
        let lines = eligible(diffs), paths = Array(lines.keys)
        var inline: [InlineDraft] = [], general: [ReviewFinding] = []
        var used = Set<String>()
        for f in findings {
            guard let file = f.file, let line = f.line, let path = resolve(file, in: paths), lines[path]?.contains(line) == true else { general.append(f); continue }
            let id = "\(path):\(line):\(f.title)"
            guard used.insert(id).inserted else { continue }
            inline.append(InlineDraft(id: id, path: path, line: line, body: commentBody(f), severity: f.severity, category: f.category, badge: f.badge, title: f.title, include: f.category != .hygiene))
        }
        return (inline, general)
    }

    /// The review's own text: the recommendation, who looked at what, and the findings that couldn't be put on a line.
    public static func body(_ r: ReviewRecord, inlineCount: Int, general: [ReviewFinding]) -> String {
        var out = ["### \(r.recommendation)", r.reason, ""]
        out += ["| Reviewer | Verdict | Critical | High | Medium | Low | Tests | Hygiene |", "| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |"]
        for b in r.reviewers {
            let c = b.counts + Array(repeating: 0, count: max(0, 5 - b.counts.count))
            out.append("| \(b.name) | \(b.failed ? "failed" : b.verdict) | \(c[0]) | \(c[1]) | \(c[2]) | \(c[3] + c[4]) | \(b.tests ?? 0) | \(b.hygiene ?? 0) |")
        }
        if inlineCount > 0 { out += ["", "\(inlineCount) finding\(inlineCount == 1 ? " is" : "s are") commented on the lines they are about."] }
        if !general.isEmpty {
            out += ["", "**Not tied to a changed line**"]
            for f in general {
                out.append("- **\(f.badge)** · \(f.raisedBy.joined(separator: ", ")) — **\(f.title)**" + (f.location.map { " (`\($0)`)" } ?? ""))
                if !f.detail.isEmpty { out.append("  \(f.detail.replacingOccurrences(of: "\n", with: " "))") }
                if let fix = f.fix { out.append("  Fix: \(fix)") }
            }
        }
        out += ["", "<sub>Three agents (risk, tests, hygiene) read the diff and the repository. They can be wrong: check before acting on this.</sub>"]
        return Redactor.redact(out.joined(separator: "\n"))
    }
}

extension GitHubClient {
    /// Posts one review with its comments attached to lines. If GitHub refuses a line, the whole review is refused, so the caller checks the lines against the diff first.
    /// Returns the review's address on GitHub.
    @discardableResult
    public func postReview(number: Int, slug: String, body: String, event: ReviewComposer.Event, comments: [InlineDraft]) async throws -> String? {
        var payload: [String: Any] = ["body": body, "event": event == .comment ? "COMMENT" : "REQUEST_CHANGES"]
        if !comments.isEmpty {
            payload["comments"] = comments.map { ["path": $0.path, "line": $0.line, "side": "RIGHT", "body": Redactor.redact($0.body)] as [String: Any] }
        }
        let data = try JSONSerialization.data(withJSONObject: payload)
        let out = await Shell.capture("gh", ["api", "repos/\(slug)/pulls/\(number)/reviews", "--method", "POST", "--input", "-"], cwd: repoURL, stdin: String(decoding: data, as: UTF8.self), timeout: 90)
        if out.timedOut { throw CommandError(command: "gh api", status: -1, stderr: "GitHub took too long to answer.") }
        guard out.status == 0 else {
            let msg = (out.stderr.isEmpty ? out.stdout : out.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
            throw CommandError(command: "gh api reviews", status: out.status, stderr: msg)
        }
        return (try? JSONSerialization.jsonObject(with: Data(out.stdout.utf8)) as? [String: Any])?["html_url"] as? String
    }
}
