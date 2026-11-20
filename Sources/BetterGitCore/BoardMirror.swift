import Foundation

// Mirrors the local task board to a Vercel Board through the `vercel board` CLI, so teammates and agents on other machines see the same tasks.
// It is off unless the repository's `.factory/board.yml` turns it on, because it sends task text to Vercel. The local board stays the source of
// truth: a command that fails is reported and never stops local work.

public struct BoardConfig: Sendable, Equatable {
    public var enabled = false
    public var channel = "factory"
    public var name = ""                    // one of the team's boards; empty means its default board
    public var scope = ""                   // the Vercel team; empty means the project's or the login's default
    public var profile = "better-git"       // the name the app writes under ("better-git via you")
    /// Whether mirrored tasks may also go to the platforms the board syncs with (Slack, GitHub, Linear). Off by default.
    public var shareToPlatforms = false

    public init() {}

    public static let path = "board.yml"
    public static let starter = """
    # Mirror this repository's tasks to a Vercel Board, so teammates and agents elsewhere see them.
    # This sends each task's title, brief, questions and results to Vercel. Diffs and code are never sent.
    enabled: false
    channel: factory          # the board channel tasks are posted in
    profile: better-git       # the name the app writes under
    # name: General           # one of the team's boards; leave out for the default
    # scope: acme             # the Vercel team; leave out for the project's or your default
    share_to_platforms: false # true also sends tasks to the Slack, GitHub or Linear threads the board syncs with
    """

    /// Reads the file. Unknown keys are reported, and a bad value keeps the safe default.
    public static func parse(_ text: String) -> (config: BoardConfig, problems: [String]) {
        var c = BoardConfig(), problems = [String]()
        for raw in text.components(separatedBy: "\n") {
            let line = (raw.components(separatedBy: " #").first ?? raw).trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"), let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            switch key {
            case "enabled": c.enabled = value == "true"
            case "channel":
                if value.isEmpty || value.contains(" ") { problems.append("channel must be one word, such as factory or dev/tasks") } else { c.channel = value }
            case "name": c.name = value
            case "scope": c.scope = value
            case "profile":
                let ok = value.first?.isLetter == true && value.count <= 32 && value.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
                if ok { c.profile = value } else { problems.append("profile must start with a letter and use up to 32 letters, numbers and hyphens") }
            case "share_to_platforms": c.shareToPlatforms = value == "true"
            default: problems.append("Unknown setting: \(key)")
            }
        }
        return (c, problems)
    }
}

/// One thing to tell the board.
public enum BoardOp: Sendable, Equatable {
    case whoami
    case create(key: String, text: String, labels: [String: String], needs: [String], claim: Bool)
    case claim(String)
    case renew(String)
    case block(String, question: String, kind: String)
    case reply(String, text: String)
    case unblock(String)
    case complete(String, result: String)
    case fail(String, reason: String)
    case reopen(String)
    case cancel(String, reason: String)
}

public enum BoardCommand {
    /// How long a claim is held before the board takes the task back. The app renews it while the task runs here.
    public static let lease = "30m"
    public static let limit = 9000  // a board message holds 10,000 characters

    /// Secrets are removed and the text is kept inside what a message can hold.
    public static func clean(_ text: String, max: Int = limit) -> String {
        let t = Redactor.redact(text).trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count > max ? String(t.prefix(max - 1)) + "…" : t
    }

    /// What a task says on the board: its title, then its brief.
    public static func text(for t: FactoryTask) -> String {
        let brief = t.brief.text
        return clean(brief.isEmpty || brief == t.title ? t.title : t.title + "\n\n" + brief)
    }

    public static func labels(for t: FactoryTask, repo: String) -> [String: String] {
        var l = ["job": t.job.replacingOccurrences(of: "custom:", with: ""), "repo": repo, "source": "better-git"]
        if let n = t.prNumber { l["pr"] = String(n) }
        return l
    }

    /// The arguments after `vercel`, for one operation. Every write is made as the app's profile.
    public static func args(_ op: BoardOp, _ c: BoardConfig) -> [String] {
        var a = ["board"]
        switch op {
        case .whoami: a += ["whoami", "--json"]
        case .create(let key, let text, let labels, let needs, let claim):
            a += ["tasks", "create", c.channel, clean(text)]
            for (k, v) in labels.sorted(by: { $0.key < $1.key }) { a += ["--label", "\(k)=\(v)"] }
            for n in needs { a += ["--needs", n] }
            if claim { a += ["--claim", "--lease", lease] }
            a += ["--idempotency-key", key, "--json"]
            if !c.shareToPlatforms { a.append("--no-sync") }
        case .claim(let id): a += ["tasks", "claim", id, "--lease", lease]
        case .renew(let id): a += ["tasks", "renew", id]
        case .block(let id, let q, let kind): a += ["tasks", "block", id, clean(q, max: 400), "--kind", kind]
        case .reply(let id, let text):
            a += ["reply", id, clean(text)]
            if !c.shareToPlatforms { a.append("--no-sync") }
        case .unblock(let id): a += ["tasks", "unblock", id]
        case .complete(let id, let result): a += ["tasks", "complete", id, clean(result, max: 2000)]
        case .fail(let id, let reason): a += ["tasks", "fail", id, clean(reason, max: 600)]
        case .reopen(let id): a += ["tasks", "reopen", id]
        case .cancel(let id, let reason): a += ["tasks", "cancel", id, clean(reason, max: 300)]
        }
        if !c.name.isEmpty { a += ["--name", c.name] }
        if !c.scope.isEmpty { a += ["--scope", c.scope] }
        a += ["--as", c.profile]
        return a
    }

    /// The ID `tasks create` printed. IDs are opaque, so this only finds the value; it never builds or changes one.
    public static func taskID(fromOutput out: String) -> String? {
        if let o = try? JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any] {
            func id(_ d: [String: Any]) -> String? { (d["id"] as? String) ?? (d["id"] as? Int).map(String.init) }
            for d in [o, o["data"] as? [String: Any], o["message"] as? [String: Any], o["task"] as? [String: Any],
                      (o["data"] as? [String: Any])?["message"] as? [String: Any], (o["data"] as? [String: Any])?["task"] as? [String: Any]].compactMap({ $0 }) {
                if let v = id(d), !v.isEmpty { return v }
            }
            if (o["status"] as? String) == "error" { return nil }
        }
        let tokens = out.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "\"" || $0 == "," }).map(String.init)
        if let t = tokens.first(where: { $0.hasPrefix("msg_") }) { return t.trimmingCharacters(in: CharacterSet(charactersIn: ".:;)")) }
        let last = out.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty }
        return last.flatMap { $0.contains(" ") || $0.hasPrefix("{") || $0.hasPrefix("}") ? nil : $0 }
    }

    /// What `whoami --json` says, in a line: the board and who the app writes as. Tolerant of shape, since the CLI is experimental.
    public static func identity(fromWhoami json: String) -> String? {
        guard let o = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return nil }
        func str(_ keys: [String], in d: [String: Any]) -> String? { keys.compactMap { d[$0] as? String }.first { !$0.isEmpty } }
        let board = (o["board"] as? [String: Any]).flatMap { str(["name", "url", "id"], in: $0) } ?? str(["board", "boardName", "url"], in: o)
        let who = (o["actor"] as? [String: Any]).flatMap { str(["handle", "name", "id"], in: $0) } ?? str(["handle", "profile", "user", "name"], in: o)
        let parts = [board.map { "Board \($0)" }, who.map { "writing as \($0)" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// A failure in words: the CLI's own reason when it gave one. With --json the CLI prints the failure as JSON, on either stream.
    public static func failure(_ stderr: String, _ stdout: String) -> String {
        for text in [stdout, stderr] {
            guard let o = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], let reason = o["reason"] as? String else { continue }
            switch reason {
            case "login_required": return "Not signed in to Vercel. Run `vercel login` in a terminal."
            case "board_not_found": return "The board wasn't found. Check `name` and `scope` in .factory/board.yml."
            case "task_claimed": return "Another agent on the board took this task."
            case "claim_lost": return "The board gave this task back to its queue (its lease ran out)."
            default: return (o["message"] as? String).map { String($0.prefix(200)) } ?? "The board refused it: \(reason.replacingOccurrences(of: "_", with: " "))."
            }
        }
        let text = stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? stdout : stderr
        let line = text.split(separator: "\n").map(String.init).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? "The board command failed."
        if line.lowercased().contains("not logged in") || line.lowercased().contains("login") { return "Not signed in to Vercel. Run `vercel login` in a terminal." }
        return String(line.prefix(200))
    }
}

public struct BoardClient: Sendable {
    public let repo: URL
    public let config: BoardConfig
    public init(repo: URL, config: BoardConfig) { self.repo = repo; self.config = config }

    /// Is the Vercel CLI there, and does it know `board`?
    public static func cliStatus(cwd: URL) async -> String? {
        let v = await Shell.capture("vercel", ["--version"], cwd: cwd, timeout: 20)
        if v.status != 0 { return "The Vercel CLI isn't installed. Run `npm install --global vercel@latest`, then `vercel login`." }
        return nil
    }

    public func run(_ op: BoardOp) async -> Result<String, BoardFailure> {
        let out = await Shell.capture("vercel", BoardCommand.args(op, config), cwd: repo, timeout: 60)
        if out.timedOut { return .failure(.init(message: "The board took too long to answer.")) }
        let failedInJSON = ((try? JSONSerialization.jsonObject(with: Data(out.stdout.utf8)) as? [String: Any])?["status"] as? String) == "error"
        guard out.status == 0, !failedInJSON else { return .failure(.init(message: BoardCommand.failure(out.stderr, out.stdout))) }
        return .success(out.stdout)
    }
}

public struct BoardFailure: Error, Sendable, Equatable { public let message: String }
