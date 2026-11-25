import Foundation

/// Everything that is waiting for one person's decision, as one list: a question an agent stopped to ask, a plan waiting for a yes, and commands
/// an agent was refused. Pure, so it is tested without an app.
public struct Decision: Identifiable, Sendable, Hashable {
    public enum Kind: String, Sendable { case question, plan, permission }

    /// One thing an agent was refused, in a permission decision: the run it belongs to and what it tried.
    public struct Refusal: Identifiable, Sendable, Hashable {
        public var runID: String
        public var label: String            // which run, in words
        public var command: String
        public var id: String { runID + "\u{1}" + command }
    }

    public let id: String
    public let kind: Kind
    public var title: String
    /// What was asked, without the agent's own recommendation.
    public var body: String
    /// What the agent suggests, when it said so.
    public var recommendation: String?
    public var goalID: String?
    public var goal: String?
    public var agent: String?
    public var step: Int?
    public var taskID: String?
    public var refusals: [Refusal] = []
    public var rule: String?
    /// When this one decision stands for several rules (the read-only set), all of them. Empty for an ordinary decision.
    public var rules: [String] = []
    public var at: Date
}

/// Commands that only read: they cannot change a file, a branch or the history, so they can be allowed once for every agent.
/// The list is exact on purpose. `git branch` can delete, `sed -i` and `find -exec` can write, `cat >` can redirect, so none of those are here.
public enum SafeCommands {
    static let git: Set<String> = ["status", "rev-parse", "diff", "log", "show", "ls-files", "merge-base", "rev-list", "cat-file", "blame"]
    static let shell: Set<String> = ["pwd", "ls", "cd", "grep", "rg", "wc", "head", "tail"]

    /// The command a Bash rule allows: `Bash(git status:*)` is `git status`. Nil for anything that is not a Bash rule.
    public static func command(of rule: String) -> String? {
        guard rule.hasPrefix("Bash("), rule.hasSuffix(":*)") else { return nil }
        return String(rule.dropFirst(5).dropLast(3)).trimmingCharacters(in: .whitespaces)
    }

    public static func isReadOnly(rule: String) -> Bool {
        guard let c = command(of: rule) else { return false }
        let words = c.split(separator: " ").map(String.init)
        if words.count == 1 { return shell.contains(words[0]) }
        if words.count == 2, words[0] == "git" { return git.contains(words[1]) }
        return false
    }
}

public enum DecisionQueue {
    /// Splits a question from the recommendation an agent ends it with ("… I recommend X."), so the two can be shown and acted on apart.
    public static func split(_ text: String) -> (ask: String, recommendation: String?) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let markers = ["I recommend ", "I suggest ", "My recommendation is ", "I would recommend ", "I'd recommend "]
        var best: Range<String.Index>?
        for m in markers {
            if let r = t.range(of: m, options: [.caseInsensitive]), best == nil || r.lowerBound < best!.lowerBound { best = r }
        }
        guard let r = best else { return (t, nil) }
        let ask = String(t[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        var rec = String(t[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        // "I recommend yes, because …" keeps its reason; a trailing full stop is dropped so it reads as a phrase.
        if rec.hasSuffix(".") { rec.removeLast() }
        guard !rec.isEmpty else { return (t, nil) }
        return (ask.isEmpty ? t : ask, rec)
    }

    /// The list, in the order to take it: plans first, then questions, then permissions; inside each, by goal and then oldest first.
    public static func build(tasks: [FactoryTask], goals: [FactoryGoal], runs: [JobRun], agentName: (FactoryTask) -> String?) -> [Decision] {
        var out: [Decision] = []
        let goalByID = Dictionary(goals.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        for g in goals where g.state == .awaitingApproval {
            let n = g.plan?.steps.count ?? 0
            out.append(Decision(id: "plan:" + g.id, kind: .plan, title: "Approve the plan for “\(g.title)”",
                                body: g.plan?.summary.isEmpty == false ? g.plan!.summary : "The planner proposes \(n) step\(n == 1 ? "" : "s"). Nothing is built until you approve.",
                                recommendation: nil, goalID: g.id, goal: g.title, agent: "Planner", step: nil, taskID: nil, at: g.createdAt))
        }

        for t in tasks where t.state == .blocked && t.hold == .needsInput {
            let q = DecisionQueue.split(t.question ?? "An agent stopped to ask you.")
            let g = t.goalID.flatMap { goalByID[$0] }
            out.append(Decision(id: "task:" + t.id, kind: .question, title: Self.headline(q.ask), body: q.ask, recommendation: q.recommendation,
                                goalID: g?.id, goal: g?.title ?? t.title, agent: agentName(t), step: t.step, taskID: t.id,
                                at: t.thread.last(where: { $0.kind == .question })?.at ?? t.createdAt))
        }

        // Refused commands, one decision for each rule, however many runs hit it, so five agents stopped on `git fetch` are one question.
        var byRule: [String: [(JobRun, PermissionDenial)]] = [:]
        for r in runs where r.status == .done && !r.denials.isEmpty {
            for d in r.denials { byRule[d.rule, default: []].append((r, d)) }
        }
        for (rule, hits) in byRule {
            var seen = Set<String>(), refusals: [Decision.Refusal] = []
            for (r, d) in hits.sorted(by: { $0.0.startedAt < $1.0.startedAt }) {
                let key = r.id + "\u{1}" + d.command
                if seen.insert(key).inserted { refusals.append(.init(runID: r.id, label: r.label, command: d.command)) }
            }
            let runCount = Set(refusals.map(\.runID)).count
            let name = rule.hasPrefix("Bash(") ? String(rule.dropFirst(5).dropLast(3)) : rule
            out.append(Decision(id: "perm:" + rule, kind: .permission,
                                title: runCount == 1 ? "An agent wants to run \(name)" : "\(runCount) agents want to run \(name)",
                                body: "These were refused because a background run has nobody to ask, so each stopped short. Allowing the rule lets them carry on.",
                                recommendation: nil, goalID: nil, goal: "Permissions", agent: nil, step: nil, taskID: nil, refusals: refusals, rule: rule,
                                at: hits.map { $0.0.finishedAt ?? $0.0.startedAt }.min() ?? .now))
        }

        // Read-only commands are one decision, not one each: allowing them is safe and the queue stays about real choices.
        let safe = out.filter { $0.kind == .permission && $0.rule.map(SafeCommands.isReadOnly(rule:)) == true }
        if safe.count >= 2 {
            let rules = safe.compactMap(\.rule).sorted()
            let names = rules.compactMap(SafeCommands.command(of:))
            let agents = Set(safe.flatMap(\.refusals).map(\.runID)).count
            out.removeAll { d in safe.contains(where: { $0.id == d.id }) }
            out.append(Decision(id: "perm:read-only", kind: .permission, title: "Allow \(rules.count) read-only commands for every agent",
                                body: "\(agents) agent\(agents == 1 ? "" : "s") stopped on \(names.joined(separator: ", ")). None of them change files, branches or history, so they can be allowed once for everyone.",
                                recommendation: nil, goalID: nil, goal: "Permissions", agent: nil, step: nil, taskID: nil,
                                refusals: safe.flatMap(\.refusals), rule: nil, rules: rules, at: safe.map(\.at).min() ?? .now))
        }

        func rank(_ k: Decision.Kind) -> Int { switch k { case .plan: 0; case .question: 1; case .permission: 2 } }
        return out.sorted { a, b in
            if rank(a.kind) != rank(b.kind) { return rank(a.kind) < rank(b.kind) }
            if (a.goal ?? "") != (b.goal ?? "") { return (a.goal ?? "") < (b.goal ?? "") }
            return a.at < b.at
        }
    }

    /// The first sentence of a question, as a heading, shortened at a word.
    static func headline(_ ask: String) -> String {
        let first = ask.split(whereSeparator: { "?.!".contains($0) }).first.map(String.init) ?? ask
        let end = ask.index(ask.startIndex, offsetBy: min(first.count, ask.count))
        let withMark = end < ask.endIndex && "?.!".contains(ask[end]) ? first + String(ask[end]) : first
        if withMark.count <= 90 { return withMark }
        let cut = withMark.prefix(90)
        return (cut.lastIndex(of: " ").map { String(cut[..<$0]) } ?? String(cut)) + "…"
    }
}
