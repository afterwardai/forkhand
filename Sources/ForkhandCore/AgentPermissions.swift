import Foundation

/// What an agent may do without asking, set ahead of time: extra commands and tools it is allowed (Claude Code's `--allowedTools` rules),
/// and "YOLO", which switches every permission check off. Set for the whole app, or for one agent; a run gets both, and anything a
/// person approved for that run on top.
public struct AgentPermissions: Codable, Sendable, Hashable {
    /// `Bash(git fetch:*)`, `Edit`, `WebFetch(domain:example.com)`: one rule each, in the order they were added.
    public var allow: [String] = []
    /// Skips every permission check: the agent runs any command and edits any file without asking.
    public var yolo = false
    /// The only files this agent may edit or write, as patterns relative to its worktree (`docs/**`, `rs/api-gateway/src/*.rs`). Empty or nil: any file.
    public var editPaths: [String]?
    public init(allow: [String] = [], yolo: Bool = false, editPaths: [String]? = nil) { self.allow = allow; self.yolo = yolo; self.editPaths = editPaths }
    public static let none = AgentPermissions()
    public var isEmpty: Bool { allow.isEmpty && !yolo && (editPaths ?? []).isEmpty }

    /// What a run gets: the app's rules, then the agent's, then what was approved for the run, each rule once. YOLO if any of the three says so.
    public static func effective(global: AgentPermissions, agent: AgentPermissions?, run: JobGrants) -> JobGrants {
        var seen = Set<String>(), rules: [String] = []
        for r in global.allow + (agent?.allow ?? []) + run.allow where seen.insert(r).inserted { rules.append(r) }
        // Only an agent's own paths narrow what a run may edit; the app's list and an approval only ever add commands.
        let paths = (agent?.editPaths ?? run.editPaths).flatMap { $0.isEmpty ? nil : $0 }
        return JobGrants(allow: rules, yolo: global.yolo || (agent?.yolo ?? false) || run.yolo, editPaths: paths)
    }

    /// The Edit and Write rules for a run: both tools anywhere, or only on the files it is limited to.
    public static func editRules(_ grants: JobGrants) -> [String] {
        guard let paths = grants.editPaths, !paths.isEmpty, !grants.yolo else { return ["Edit", "Write"] }
        return paths.flatMap { ["Edit(\($0))", "Write(\($0))"] }
    }

    /// A path pattern as typed, made safe to use in a rule: no parentheses or newlines, no leading slash (patterns are relative to the worktree).
    public static func cleanPath(_ text: String) -> String? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while t.hasPrefix("./") { t.removeFirst(2) }
        guard !t.isEmpty, t.count <= 200, !t.contains(where: { "()\n,".contains($0) }), !t.hasPrefix("/"), !t.hasPrefix("~"), !t.contains("..") else { return nil }
        return t
    }

    // MARK: rules

    /// A rule as Claude Code reads it, from what a person typed. A command is the easy way in: `git fetch` becomes `Bash(git fetch:*)`,
    /// which allows `git fetch` with any arguments. A rule already in tool form (`Edit`, `Bash(npm run test)`, `mcp__docs__search`) is kept.
    /// Returns nil for nothing, or for something that cannot be a rule.
    public static func rule(from text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.contains("\n"), t.count <= 300 else { return nil }
        if isToolRule(t) { return t }
        // A bare command. Anything that chains or redirects is not one command, so it is not turned into a rule.
        guard !t.contains(where: { ";&|<>`$".contains($0) }) else { return nil }
        return "Bash(\(t):*)"
    }

    /// `Edit`, `Bash(git fetch:*)`, `WebFetch(domain:x.com)`, `mcp__server__tool`: a tool name, then optionally a specifier in parentheses.
    static func isToolRule(_ t: String) -> Bool {
        if t.hasPrefix("mcp__") { return t.range(of: #"^mcp__[A-Za-z0-9_\-]+(__[A-Za-z0-9_\-\*]+)?$"#, options: .regularExpression) != nil }
        return t.range(of: #"^[A-Z][A-Za-z]*(\(.+\))?$"#, options: .regularExpression) != nil
    }

    /// Rules from a block of text, one per line or separated by commas that are outside parentheses. Order kept, repeats and non-rules dropped.
    public static func rules(from text: String) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for piece in split(text) {
            if let r = rule(from: piece), seen.insert(r).inserted { out.append(r) }
        }
        return out
    }

    private static func split(_ text: String) -> [String] {
        var parts: [String] = [], current = "", depth = 0
        for c in text {
            if c == "(" { depth += 1 } else if c == ")" { depth = max(0, depth - 1) }
            if (c == "\n" || (c == "," && depth == 0)) { parts.append(current); current = "" } else { current.append(c) }
        }
        parts.append(current)
        return parts
    }

    /// A rule that allows more than a person probably means: every command, or a shell. Shown with a warning, not refused.
    public static func isBroad(_ rule: String) -> Bool {
        if rule == "Bash" || rule == "Bash(*)" || rule == "Bash(:*)" { return true }
        guard rule.hasPrefix("Bash("), rule.hasSuffix(":*)") else { return false }
        let cmd = rule.dropFirst(5).dropLast(3).trimmingCharacters(in: .whitespaces)
        return ["sh", "bash", "zsh", "sudo", "env", "xargs", "eval", "exec", "rm", "curl", "wget", "ssh", "python", "python3", "node", "perl", "ruby"].contains(cmd)
    }

    /// A rule that can change something outside this Mac, or lose work: pushing, deleting a branch, force-anything. Warned about like a broad one.
    public static func reachesOut(_ rule: String) -> Bool {
        let r = rule.lowercased()
        return r.hasPrefix("bash(git push") || r.contains("--force") || r.hasPrefix("bash(gh pr merge") || r.hasPrefix("bash(gh api") || r.hasPrefix("bash(git reset")
    }

    /// Why a rule deserves a second look, in a few words, or nil.
    public static func caution(for rule: String) -> String? {
        if isBroad(rule) { return "allows any command" }
        if reachesOut(rule) { return "can change things outside this checkout" }
        return nil
    }

    /// Commands agents most often ask for, offered as one-click additions. Pushing is left out: that stays your call.
    public static let suggestions: [(title: String, rule: String)] = [
        ("git fetch", "Bash(git fetch:*)"), ("git merge", "Bash(git merge:*)"), ("git rebase", "Bash(git rebase:*)"),
        ("git pull", "Bash(git pull:*)"), ("git checkout", "Bash(git checkout:*)"), ("git stash", "Bash(git stash:*)"),
        ("swift build", "Bash(swift build:*)"), ("swift test", "Bash(swift test:*)"), ("npm install", "Bash(npm install:*)"),
        ("cargo build", "Bash(cargo build:*)"), ("cargo test", "Bash(cargo test:*)"),
    ]
}
