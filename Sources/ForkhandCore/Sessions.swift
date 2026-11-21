import Foundation

public struct TokenUsage: Codable, Sendable, Hashable {
    public var input = 0, output = 0, cacheRead = 0, cacheWrite = 0
    public var total: Int { input + output + cacheRead + cacheWrite }
    public init(input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0) {
        self.input = input; self.output = output; self.cacheRead = cacheRead; self.cacheWrite = cacheWrite
    }
}

public struct TestSummary: Codable, Sendable, Hashable {
    public var runs = 0
    public var failedRuns = 0
    public var lastResult: TestResult?
    public var lastCommand: String?
    public var lastAt: Date?
    public init(runs: Int = 0, failedRuns: Int = 0, lastResult: TestResult? = nil, lastCommand: String? = nil, lastAt: Date? = nil) {
        self.runs = runs; self.failedRuns = failedRuns; self.lastResult = lastResult; self.lastCommand = lastCommand; self.lastAt = lastAt
    }
}

/// One agent conversation, reduced to what a reviewer wants to know: what it was asked, what it said it did,
/// where it ran, which files it touched, which tests it ran, and which pull requests and branches it produced.
public struct AgentSession: Identifiable, Codable, Sendable, Hashable {
    public var id: String
    public var path: String                  // the transcript file
    public var title: String?                // the session's own title, if it has one
    public var goal = ""                     // the first real prompt, cleaned and redacted
    public var outcome = ""                  // the agent's last message, cleaned and redacted
    public var cwd: String?
    public var branches: [String] = []
    public var start: Date
    public var end: Date
    public var models: [String] = []
    public var entrypoint: String?
    public var userTurns = 0
    public var assistantTurns = 0
    public var toolCounts: [String: Int] = [:]
    public var filesEdited: [String] = []
    public var tests = TestSummary()
    public var prs: [Int] = []
    public var pushed: [String] = []
    public var tokens = TokenUsage()
    /// Bytes of the transcript already read, so a growing file is only read from here on.
    public var scannedBytes: Int64 = 0

    public init(id: String, path: String, start: Date, end: Date) {
        self.id = id; self.path = path; self.start = start; self.end = end
    }

    public var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }
    public var displayTitle: String { title ?? (goal.isEmpty ? "Untitled session" : PromptCleaner.truncate(goal, 80)) }
    public var toolCallTotal: Int { toolCounts.values.reduce(0, +) }
}

/// Reads a Claude Code transcript (JSON Lines). Only `user`, `assistant` and `custom-title` events are decoded; the rest
/// (API request blobs, attachments, snapshots) are skipped without parsing, which is most of the bytes.
public enum SessionScanner {
    static let editTools: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit"]

    /// Scans `url`, continuing from `existing` if the file only grew. A shrunken or replaced file is read again from the top.
    public static func scan(url: URL, continuing existing: AgentSession? = nil) throws -> AgentSession? {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        var session = existing
        var from = Int(existing?.scannedBytes ?? 0)
        if from > data.count || existing?.path != url.path { session = nil; from = 0 }
        var ctx = Context()
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        var consumed = from

        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var pos = from
            while pos < raw.count {
                guard let nl = memchr(base + pos, 10, raw.count - pos) else { break }          // a partial last line waits for next time
                let end = base.distance(to: UnsafeRawPointer(nl))
                if end - pos > 0, end - pos < 4_000_000 {                                      // multi-MB lines are base64 screenshots and API blobs
                    let line = Data(bytes: base + pos, count: end - pos)
                    if wantsDecoding(line) { ingest(line, &session, &ctx, url, iso, isoPlain) }
                }
                pos = end + 1
                consumed = pos
            }
        }
        session?.scannedBytes = Int64(consumed)
        if var f = session, f.start > f.end {                       // never saw a timestamp: fall back to the file's date
            let m = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date) ?? Date()
            f.start = m; f.end = m; session = f
        }
        return session
    }

    // MARK: pieces

    struct Context { var pending: [String: (name: String, command: String)] = [:] }

    static func wantsDecoding(_ line: Data) -> Bool {
        line.range(of: Data(#""type":"user""#.utf8)) != nil || line.range(of: Data(#""type":"assistant""#.utf8)) != nil
            || line.range(of: Data(#""type":"custom-title""#.utf8)) != nil
    }

    static func ingest(_ line: Data, _ session: inout AgentSession?, _ ctx: inout Context, _ url: URL,
                       _ iso: ISO8601DateFormatter, _ isoPlain: ISO8601DateFormatter) {
        guard let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], let type = o["type"] as? String else { return }
        let sid = (o["sessionId"] as? String) ?? url.deletingPathExtension().lastPathComponent
        let stamp = (o["timestamp"] as? String).flatMap { iso.date(from: $0) ?? isoPlain.date(from: $0) }

        if session == nil {
            // Some events (titles) carry no timestamp; start from an empty range so the first real one sets it.
            session = AgentSession(id: sid, path: url.path, start: stamp ?? .distantFuture, end: stamp ?? .distantPast)
        }
        if let t = stamp {
            if t < session!.start { session!.start = t }
            if t > session!.end { session!.end = t }
        }
        if type == "custom-title" {
            if let title = o["customTitle"] as? String, !title.isEmpty { session!.title = Redactor.redact(title) }
            return
        }
        if session!.cwd == nil, let cwd = o["cwd"] as? String { session!.cwd = cwd }
        if let b = o["gitBranch"] as? String, !b.isEmpty, b != "HEAD", !session!.branches.contains(b) { session!.branches.append(b) }
        if session!.entrypoint == nil { session!.entrypoint = o["entrypoint"] as? String }
        let sidechain = (o["isSidechain"] as? Bool) ?? false
        let message = o["message"] as? [String: Any]
        let content = message?["content"]

        if type == "assistant" {
            if !sidechain { session!.assistantTurns += 1 }
            if let m = message?["model"] as? String, m != "<synthetic>", !session!.models.contains(m) { session!.models.append(m) }
            if let u = message?["usage"] as? [String: Any] {
                session!.tokens.input += (u["input_tokens"] as? Int) ?? 0
                session!.tokens.output += (u["output_tokens"] as? Int) ?? 0
                session!.tokens.cacheRead += (u["cache_read_input_tokens"] as? Int) ?? 0
                session!.tokens.cacheWrite += (u["cache_creation_input_tokens"] as? Int) ?? 0
            }
            for block in (content as? [[String: Any]]) ?? [] {
                switch block["type"] as? String {
                case "text":
                    if !sidechain, let t = block["text"] as? String, let cleaned = PromptCleaner.clean(t, limit: 900) { session!.outcome = cleaned }
                case "tool_use":
                    let name = (block["name"] as? String) ?? "?"
                    session!.toolCounts[name, default: 0] += 1
                    let input = block["input"] as? [String: Any]
                    if editTools.contains(name), let p = (input?["file_path"] as? String) ?? (input?["notebook_path"] as? String) {
                        let rel = relative(p, to: session!.cwd)
                        if !session!.filesEdited.contains(rel) { session!.filesEdited.append(rel) }
                    }
                    if name == "Bash", let id = block["id"] as? String, let cmd = input?["command"] as? String { ctx.pending[id] = (name, cmd) }
                default: break
                }
            }
            return
        }

        // type == "user"
        if let text = content as? String {
            if !sidechain, let g = PromptCleaner.clean(text) { noteUserPrompt(g, &session) }
            return
        }
        var sawResult = false
        for block in (content as? [[String: Any]]) ?? [] {
            switch block["type"] as? String {
            case "text":
                if !sidechain, let t = block["text"] as? String, let g = PromptCleaner.clean(t) { noteUserPrompt(g, &session) }
            case "tool_result":
                sawResult = true
                guard let id = block["tool_use_id"] as? String, let cmd = ctx.pending.removeValue(forKey: id)?.command else { continue }
                if TestRunner.isTestCommand(cmd) {
                    let result = TestRunner.result(output: resultText(block["content"]) + " " + (((o["toolUseResult"] as? [String: Any])?["stdout"] as? String) ?? ""))
                    session!.tests.runs += 1
                    if result == .failed { session!.tests.failedRuns += 1 }
                    session!.tests.lastResult = result
                    session!.tests.lastCommand = PromptCleaner.truncate(Redactor.redact(cmd.split(separator: "\n").first.map(String.init) ?? cmd), 80)
                    session!.tests.lastAt = stamp
                }
            default: break
            }
        }
        if sawResult, let op = (o["toolUseResult"] as? [String: Any])?["gitOperation"] as? [String: Any] {
            if let pr = op["pr"] as? [String: Any], let n = pr["number"] as? Int, !session!.prs.contains(n) { session!.prs.append(n) }
            if let push = op["push"] as? [String: Any], let b = push["branch"] as? String, !session!.pushed.contains(b) { session!.pushed.append(b) }
        }
    }

    static func noteUserPrompt(_ cleaned: String, _ session: inout AgentSession?) {
        session!.userTurns += 1
        if session!.goal.isEmpty { session!.goal = cleaned }
    }

    static func resultText(_ content: Any?) -> String {
        if let s = content as? String { return s }
        if let parts = content as? [[String: Any]] { return parts.compactMap { $0["text"] as? String }.joined(separator: "\n") }
        return ""
    }

    static func relative(_ path: String, to cwd: String?) -> String {
        guard let cwd, path.hasPrefix(cwd + "/") else { return path }
        return String(path.dropFirst(cwd.count + 1))
    }
}
