import Foundation

public enum AgentKind: String, Sendable, CaseIterable, Hashable {
    case claude = "Claude", codex = "Codex", cursor = "Cursor", copilot = "Copilot"
    case devin = "Devin", aider = "Aider", gemini = "Gemini", other = "Agent"
}

/// Who or what is behind a commit.
public struct Attribution: Sendable, Hashable {
    public enum Role: String, Sendable, Hashable, CaseIterable {
        case human       // no agent involvement we can see
        case assisted    // a person's commit with an agent as co-author ("Generated with Claude Code")
        case agent       // the commit's author identity is itself an agent
        case bot         // dependabot, github-actions, renovate… automation, not an agent
    }
    public let role: Role
    public let agent: AgentKind?
    /// The model as the co-author trailer names it, e.g. "Claude Opus 5.5".
    public let model: String?

    public init(role: Role, agent: AgentKind?, model: String?) { self.role = role; self.agent = agent; self.model = model }
    public static let human = Attribution(role: .human, agent: nil, model: nil)
    public var isAgentInvolved: Bool { role == .assisted || role == .agent }
}

/// Reads agent involvement from what git already records: co-author trailers, "Generated with…" lines,
/// agent identities, branch names and worktree paths. No configuration or cooperation from the agent needed.
public enum AgentDetector {
    public static func attribution(name: String, email: String, body: String) -> Attribution {
        let identity = classify(name: name, email: email)
        let isBotName = name.lowercased().contains("[bot]") || email.lowercased().contains("[bot]")

        var found: AgentKind?
        var model: String?
        for raw in body.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let (n, e) = coAuthor(line) {
                if let k = classify(name: n, email: e) {
                    found = found ?? k
                    if model == nil { model = normalizedModel(n, agent: k) }
                }
            } else if let k = marker(line) {
                found = found ?? k
            }
        }

        if let k = identity { return Attribution(role: .agent, agent: k, model: model) }
        if let k = found { return Attribution(role: .assisted, agent: k, model: model) }
        if isBotName { return Attribution(role: .bot, agent: nil, model: nil) }
        return .human
    }

    /// `claude/fix-login` → Claude. Only the part before the first slash counts.
    public static func agent(forBranch branch: String) -> AgentKind? {
        guard let prefix = branch.split(separator: "/", maxSplits: 1).first, branch.contains("/") else { return nil }
        switch prefix.lowercased() {
        case "claude": return .claude
        case "codex": return .codex
        case "cursor": return .cursor
        case "copilot": return .copilot
        case "devin": return .devin
        case "aider": return .aider
        case "gemini": return .gemini
        case "jules": return .other
        default: return nil
        }
    }

    /// `…/.claude/worktrees/<name>` → Claude.
    public static func agent(forPath path: String) -> AgentKind? {
        if path.contains("/.claude/worktrees/") { return .claude }
        if path.contains("/.codex/worktrees/") || path.contains("/.codex/") { return .codex }
        if path.contains("/.cursor/worktrees/") { return .cursor }
        return nil
    }

    // MARK: pieces

    /// An agent identity from a name and email, or nil if it looks like a person.
    static func classify(name: String, email: String) -> AgentKind? {
        let n = name.lowercased(), e = email.lowercased()
        if e.contains("anthropic.com") || n == "claude" || n.hasPrefix("claude ") { return .claude }
        if n.contains("copilot") || e.contains("copilot") { return .copilot }
        if e.contains("cursoragent") || (n.contains("cursor") && n.contains("agent")) { return .cursor }
        if n.contains("codex") || e.contains("codex") || e.contains("openai.com") { return .codex }
        if n.contains("devin") || e.contains("devin") { return .devin }
        if n.contains("aider") { return .aider }
        if n.contains("gemini") { return .gemini }
        return nil
    }

    /// "Claude Opus 5.5 (1M context)" → "Claude Opus 5.5". A bare product name ("Claude", "Claude Code")
    /// says an agent was involved but not which model, so it gives nil.
    static func normalizedModel(_ name: String, agent: AgentKind) -> String? {
        var n = name.trimmingCharacters(in: .whitespaces)
        if let paren = n.firstIndex(of: "(") { n = String(n[..<paren]).trimmingCharacters(in: .whitespaces) }
        let bare: Set<String> = [agent.rawValue.lowercased(), "claude code", "codex cli", "cursor agent", "agent"]
        return bare.contains(n.lowercased()) || n.isEmpty ? nil : n
    }

    static func coAuthor(_ line: String) -> (String, String)? {
        let lower = line.lowercased()
        guard lower.hasPrefix("co-authored-by:") else { return nil }
        let rest = String(line.dropFirst("co-authored-by:".count)).trimmingCharacters(in: .whitespaces)
        guard let open = rest.lastIndex(of: "<"), let close = rest.lastIndex(of: ">"), open < close else { return (rest, "") }
        return (String(rest[..<open]).trimmingCharacters(in: .whitespaces), String(rest[rest.index(after: open)..<close]))
    }

    /// Footer lines agents add to commit messages.
    static func marker(_ line: String) -> AgentKind? {
        let l = line.lowercased()
        if l.contains("generated with [claude code]") || l.contains("generated with claude code") { return .claude }
        if l.contains("generated by codex") || l.contains("generated with codex") { return .codex }
        if l.contains("generated with cursor") || l.contains("generated by cursor") { return .cursor }
        if l.contains("generated with aider") { return .aider }
        return nil
    }
}

extension PullRequest {
    /// An agent PR is recognisable from its branch (`claude/…`) or from an App author (`app/copilot-swe-agent`).
    public var agent: AgentKind? {
        if let k = AgentDetector.agent(forBranch: head) { return k }
        if author.hasPrefix("app/") { return AgentDetector.classify(name: String(author.dropFirst(4)), email: "") }
        return nil
    }
}
