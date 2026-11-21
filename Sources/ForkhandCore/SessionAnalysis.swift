import Foundation

// MARK: Redaction

/// Strips anything that looks like a credential before a transcript excerpt is shown, copied or stored.
public enum Redactor {
    private static let patterns: [(NSRegularExpression, String)] = {
        func re(_ p: String, _ o: NSRegularExpression.Options = []) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: o) }
        return [
            (re(#"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----"#), "[redacted private key]"),
            (re(#"sk-ant-[A-Za-z0-9_\-]{16,}"#), "[redacted]"),
            (re(#"\bsk-[A-Za-z0-9]{20,}"#), "[redacted]"),
            (re(#"\bgh[pousr]_[A-Za-z0-9]{30,}"#), "[redacted]"),
            (re(#"\bgithub_pat_[A-Za-z0-9_]{30,}"#), "[redacted]"),
            (re(#"\bAKIA[0-9A-Z]{16}\b"#), "[redacted]"),
            (re(#"\bxox[abprs]-[A-Za-z0-9\-]{10,}"#), "[redacted]"),
            (re(#"\bAIza[0-9A-Za-z_\-]{30,}"#), "[redacted]"),
            (re(#"Bearer\s+[A-Za-z0-9._\-]{20,}"#), "Bearer [redacted]"),
            (re(#"(postgres(?:ql)?|mysql|mongodb(?:\+srv)?|redis)://([^:/\s@]+):([^@\s]+)@"#), "$1://$2:[redacted]@"),
            (re(#"(?i)\b(password|passwd|secret|token|api[_\-]?key|access[_\-]?key)(\s*[:=]\s*)(['"]?)[^\s'",;]{6,}"#), "$1$2$3[redacted]"),
        ]
    }()

    public static func redact(_ text: String) -> String {
        var out = text
        for (re, template) in patterns {
            out = re.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: template)
        }
        return out
    }
}

// MARK: Prompt cleaning

public enum PromptCleaner {
    /// The user's actual words from a raw message: wrapper tags and harness noise removed. Nil if nothing is left.
    public static func clean(_ raw: String, limit: Int = 600) -> String? {
        var t = raw
        if let re = try? NSRegularExpression(pattern: #"<(system-reminder|ide_[a-z_]+|local-command-[a-z]+|command-[a-z]+)[^>]*>[\s\S]*?</\1>"#) {
            t = re.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "")
        }
        if let re = try? NSRegularExpression(pattern: #"</?[A-Za-z_][\w:\-]*(\s[^>]*)?>"#) {       // remaining wrapper tags keep their text
            t = re.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "")
        }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 4 else { return nil }
        for noise in ["Caveat:", "[Request interrupted", "<local-command", "API Error"] where t.hasPrefix(noise) { return nil }
        return truncate(Redactor.redact(t), limit)
    }

    public static func truncate(_ s: String, _ limit: Int) -> String {
        guard s.count > limit else { return s }
        let cut = s.prefix(limit)
        if let space = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: space) > limit / 2 { return String(cut[..<space]) + "…" }
        return String(cut) + "…"
    }
}

// MARK: Tests run by an agent

public enum TestResult: String, Codable, Sendable { case passed, failed, unknown }

public enum TestRunner {
    /// A test runner at the start of a shell segment, so `gh pr create --body "ran cargo test"` or `grep vitest` don't count.
    private static let command = try! NSRegularExpression(
        pattern: #"^((npx|bunx|pnpm\s+exec|pnpm\s+dlx|yarn|uv\s+run|python3?\s+-m|poetry\s+run)\s+)?(cargo\s+(test|nextest)\b|(npm|pnpm|yarn|bun)\s+(run\s+)?test\b|pytest\b|go\s+test\b|swift\s+test\b|vitest\b|jest\b|mvn\s+test\b|gradle\w*\s+test\b|\./gradlew\s+test\b|make\s+test\b)"#)

    private static func segments(_ cmd: String) -> [String] {
        var out: [String] = [], cur = ""
        var chars = Array(cmd), i = 0
        chars.append(" ")
        while i < chars.count - 1 {
            let c = chars[i], n = chars[i + 1]
            if (c == "&" && n == "&") || (c == "|" && n == "|") { out.append(cur); cur = ""; i += 2; continue }
            if c == ";" || c == "|" { out.append(cur); cur = ""; i += 1; continue }
            cur.append(c); i += 1
        }
        out.append(cur)
        return out
    }

    public static func isTestCommand(_ cmd: String) -> Bool {
        for seg in segments(cmd) {
            var t = seg.trimmingCharacters(in: .whitespacesAndNewlines)
            // Leading `FOO=bar`, `time`, `timeout 600`.
            while let m = t.range(of: #"^([A-Za-z_][A-Za-z0-9_]*=\S*|time|timeout\s+\d+\w*)\s+"#, options: .regularExpression) { t.removeSubrange(m) }
            if command.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil { return true }
        }
        return false
    }

    /// Pass or fail from what the runner printed. A tool result's own error flag is not used: it stays false for failing tests.
    public static func result(output o: String) -> TestResult {
        func count(_ pattern: String) -> [Int] {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
            return re.matches(in: o, range: NSRange(o.startIndex..., in: o)).compactMap { m in
                m.numberOfRanges > 1 ? Range(m.range(at: 1), in: o).flatMap { Int(o[$0]) } : nil
            }
        }
        func has(_ pattern: String) -> Bool { o.range(of: pattern, options: .regularExpression) != nil }

        // Failure signals first: any one of them wins.
        if has(#"test result: FAILED"#) || count(#"(\d+) failed;"#).contains(where: { $0 > 0 }) { return .failed }       // cargo
        if has(#"error\[E\d+\]"#) || has(#"error: could not compile"#) { return .failed }                                // rust compile error
        if count(#"(\d+) failed\b"#).contains(where: { $0 > 0 }) { return .failed }                                      // pytest, jest, vitest
        if has(#"(?m)^(FAIL|--- FAIL)\b"#) { return .failed }                                                            // go
        if count(#"with (\d+) failures?"#).contains(where: { $0 > 0 }) { return .failed }                                // swift
        // Success signals.
        if has(#"test result: ok\."#) { return .passed }
        if count(#"(\d+) passed"#).contains(where: { $0 > 0 }) { return .passed }
        if has(#"(?m)^ok\s"#) { return .passed }
        if count(#"Executed (\d+) tests?, with 0 failures"#).contains(where: { $0 > 0 }) { return .passed }
        return .unknown
    }
}

// MARK: Linking sessions to work

public enum SessionLinker {
    /// Sessions that opened, updated or pushed this pull request: matched by PR number the agent recorded, or by branch.
    public static func sessions(in all: [AgentSession], forPR number: Int, branch: String?) -> [AgentSession] {
        all.filter { s in
            s.prs.contains(number) || (branch.map { b in s.branches.contains(b) || s.pushed.contains(b) } ?? false)
        }.sorted { $0.end > $1.end }
    }

    /// Sessions that worked inside a worktree: by directory, or by the branch checked out there.
    public static func sessions(in all: [AgentSession], forWorktree path: String, branch: String?) -> [AgentSession] {
        all.filter { s in
            if let c = s.cwd, c == path || c.hasPrefix(path + "/") { return true }
            return branch.map { b in s.branches.contains(b) || s.pushed.contains(b) } ?? false
        }.sorted { $0.end > $1.end }
    }

    /// Sessions active around the time a commit was made. There is no structured commit event in a transcript, so this
    /// is a best guess: callers should say "probably". `branches` (where the commit lives) narrows it when known.
    public static func sessions(in all: [AgentSession], forCommitAt date: Date, branches: [String] = [], slack: TimeInterval = 600) -> [AgentSession] {
        let overlapping = all.filter { $0.start.addingTimeInterval(-slack) <= date && date <= $0.end.addingTimeInterval(slack) }
        guard !branches.isEmpty else { return overlapping.sorted { $0.end > $1.end } }
        let narrowed = overlapping.filter { s in branches.contains { b in s.branches.contains(b) || s.pushed.contains(b) } }
        return (narrowed.isEmpty ? overlapping : narrowed).sorted { $0.end > $1.end }
    }

    /// A file path from the PR matches a file path the agent edited (the agent's may be absolute).
    public static func samePath(_ prPath: String, _ sessionPath: String) -> Bool {
        sessionPath == prPath || sessionPath.hasSuffix("/" + prPath)
    }
}

// MARK: Evidence: does the work match the intent?

public struct EvidenceItem: Hashable, Sendable {
    public enum Level: Int, Sendable { case good, info, warn }
    public let level: Level
    public let title: String
    public let detail: String
}

public enum IntentEvidence {
    /// Facts worth knowing before approving agent work, drawn only from what the transcript recorded and the PR changed.
    public static func build(sessions: [AgentSession], prFiles: [String], now: Date = .now) -> [EvidenceItem] {
        guard !sessions.isEmpty else {
            return [EvidenceItem(level: .info, title: "No agent session found",
                                 detail: "No local transcript is linked to this branch, so this was written by hand, on another machine, or by a tool that isn't recorded.")]
        }
        var out: [EvidenceItem] = []

        // Tests.
        let runs = sessions.reduce(0) { $0 + $1.tests.runs }
        let latest = sessions.compactMap { s in s.tests.lastAt.map { ($0, s.tests) } }.max { $0.0 < $1.0 }?.1
        if runs == 0 {
            out.append(EvidenceItem(level: .warn, title: "No tests were run", detail: "The agent never ran a test command in the linked session\(sessions.count == 1 ? "" : "s")."))
        } else if latest?.lastResult == .failed {
            out.append(EvidenceItem(level: .warn, title: "The last test run failed",
                                    detail: "\(runs) test run\(runs == 1 ? "" : "s") in all, and the most recent one did not pass" + (latest?.lastCommand.map { " (`\($0)`)" } ?? "") + "."))
        } else if latest?.lastResult == .passed {
            out.append(EvidenceItem(level: .good, title: "Tests passed", detail: "\(runs) test run\(runs == 1 ? "" : "s"); the most recent passed."))
        } else {
            out.append(EvidenceItem(level: .info, title: "Tests ran, result unclear", detail: "\(runs) test run\(runs == 1 ? "" : "s"), but the output didn't show a clear pass or fail."))
        }

        // Scope: what the agent edited versus what the PR contains.
        if !prFiles.isEmpty {
            let edited = Set(sessions.flatMap(\.filesEdited))
            let outside = edited.filter { e in !prFiles.contains { SessionLinker.samePath($0, e) } && !isNoise(e) }
            let untouched = prFiles.filter { p in !edited.contains { SessionLinker.samePath(p, $0) } && !GeneratedFiles.isGenerated(p) }
            if !outside.isEmpty {
                out.append(EvidenceItem(level: .info, title: "Edited files that aren't in this PR",
                                        detail: "\(outside.count) file\(outside.count == 1 ? "" : "s"): " + list(outside.sorted())
                                            + ". They may have been reverted, or belong to another PR."))
            }
            if !untouched.isEmpty {
                out.append(EvidenceItem(level: .warn, title: "Changes the agent didn't make",
                                        detail: "\(untouched.count) of \(prFiles.count) files in this PR were never edited in the linked sessions: " + list(untouched)
                                            + ". They were changed by hand, by another session, or by a command."))
            }
        }

        // Still going?
        if let end = sessions.map(\.end).max(), now.timeIntervalSince(end) < 15 * 60 {
            out.append(EvidenceItem(level: .info, title: "The agent may still be working", detail: "The session was active in the last 15 minutes."))
        }
        return out
    }

    static func isNoise(_ path: String) -> Bool {
        path.contains("/.claude/") || path.hasPrefix(".claude/") || path.hasPrefix("/tmp/") || path.hasPrefix("/private/tmp/") || path.hasSuffix(".md") && path.contains("plan")
    }

    static func list(_ items: [String], max: Int = 3) -> String {
        let shown = items.prefix(max).map { "`\($0)`" }.joined(separator: ", ")
        return items.count > max ? shown + " and \(items.count - max) more" : shown
    }
}
