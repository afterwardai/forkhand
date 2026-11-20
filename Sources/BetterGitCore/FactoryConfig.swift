import Foundation

/// The factory's rules, kept in the repository under `.factory/` so changing them is a reviewed change. Gates are read from the base branch, never from the PR they judge.
public struct FactoryConfig: Sendable, Equatable {
    public struct Gate: Sendable, Equatable, Hashable {
        public var name: String; public var paths: [String]; public var note: String = "needs a person"
        public init(name: String, paths: [String], note: String = "needs a person") { self.name = name; self.paths = paths; self.note = note }
    }

    public var slots = 4
    public var dailyUSD = 40.0
    public var perRunUSD = 1.50
    public var maxTries = 3
    public var gates: [Gate] = FactoryConfig.builtinGates
    public init() {}

    public static let dir = ".factory"
    public static let files = ["tasks/review-pr.yml", "tasks/visualize-pr.yml", "tasks/implement.yml", "tasks/fix-ci.yml", "tasks/architecture.yml", "gates.yml", "triggers.yml", "budgets.yml"]

    /// Paths an agent may never change without a person: the rules themselves, and the usual risky places.
    public static let builtinGates: [Gate] = [
        Gate(name: "Changes to .factory/ itself", paths: [".factory/"]),
        Gate(name: "Database migration", paths: ["migrations/", "db/migrate/", "/migrations/"]),
        Gate(name: "CI and release workflows", paths: [".github/workflows/"]),
    ]

    public static func parseBudgets(_ text: String) -> (FactoryConfig, [String]) {
        var c = FactoryConfig(); var problems: [String] = []
        for (i, line) in clean(text).enumerated() {
            guard let (k, v) = keyValue(line.text) else { continue }
            switch k {
            case "slots": if let n = Int(v), n > 0 { c.slots = n } else { problems.append("Line \(line.number): slots must be a whole number above 0") }
            case "daily_usd": if let n = Double(v), n > 0 { c.dailyUSD = n } else { problems.append("Line \(line.number): daily_usd must be a number above 0") }
            case "per_run_usd": if let n = Double(v), n > 0 { c.perRunUSD = n } else { problems.append("Line \(line.number): per_run_usd must be a number above 0") }
            case "max_tries": if let n = Int(v), n > 0 { c.maxTries = n } else { problems.append("Line \(line.number): max_tries must be a whole number above 0") }
            default: problems.append("Line \(line.number): unknown setting \"\(k)\"")
            }
            _ = i
        }
        return (c, problems)
    }

    /// `gates:` then `- name: X` with `paths: [a, b]` under it.
    public static func parseGates(_ text: String) -> (gates: [Gate], problems: [String]) {
        var gates: [Gate] = [], problems: [String] = []
        var cur: Gate?
        func flush(_ n: Int) { if let g = cur { if g.paths.isEmpty { problems.append("Gate \"\(g.name)\" has no paths") } else { gates.append(g) } }; cur = nil }
        for line in clean(text) {
            let t = line.text.trimmingCharacters(in: .whitespaces)
            if t == "gates:" { continue }
            if t.hasPrefix("- name:") { flush(line.number); cur = Gate(name: unquote(String(t.dropFirst(7)).trimmingCharacters(in: .whitespaces)), paths: []) }
            else if t.hasPrefix("paths:"), cur != nil { cur?.paths = list(String(t.dropFirst(6))) }
            else if t.hasPrefix("note:"), cur != nil { cur?.note = unquote(String(t.dropFirst(5)).trimmingCharacters(in: .whitespaces)) }
            else { problems.append("Line \(line.number): can't read \"\(t)\"") }
        }
        flush(0)
        return (gates, problems)
    }

    /// Problems with a task file: it needs a name and a scope, and tabs aren't allowed.
    public static func validateTask(_ text: String) -> [String] {
        var p: [String] = []
        var keys: Set<String> = []
        for line in clean(text) {
            if line.raw.contains("\t") { p.append("Line \(line.number): use spaces, not tabs") }
            if !line.raw.hasPrefix(" "), let (k, _) = keyValue(line.text) { keys.insert(k) }
        }
        for k in ["name", "scope"] where !keys.contains(k) { p.append("Missing \"\(k):\"") }
        if let s = keyValue(clean(text).first { $0.text.hasPrefix("scope:") }?.text ?? "")?.1, !["pull_request", "repository"].contains(s) { p.append("scope must be pull_request or repository") }
        return p
    }

    /// The gates a PR trips, judged from its changed files.
    public func hits(files: [String]) -> [Gate] {
        gates.filter { g in files.contains { f in g.paths.contains { f.hasPrefix($0) || f.contains($0.hasPrefix("/") ? $0 : "/" + $0) } } }
    }

    // MARK: helpers
    struct Line { let number: Int; let raw: String; let text: String }
    static func clean(_ text: String) -> [Line] {
        text.split(separator: "\n", omittingEmptySubsequences: false).enumerated().compactMap { i, l in
            var s = String(l)
            if let h = s.range(of: " #") { s = String(s[..<h.lowerBound]) } else if s.hasPrefix("#") { s = "" }
            let t = s.trimmingCharacters(in: .whitespaces)
            return t.isEmpty ? nil : Line(number: i + 1, raw: s, text: t)
        }
    }
    static func keyValue(_ s: String) -> (String, String)? {
        guard let i = s.firstIndex(of: ":") else { return nil }
        return (String(s[..<i]).trimmingCharacters(in: .whitespaces), unquote(String(s[s.index(after: i)...]).trimmingCharacters(in: .whitespaces)))
    }
    static func unquote(_ s: String) -> String { s.count >= 2 && s.first == "\"" && s.last == "\"" ? String(s.dropFirst().dropLast()) : s }
    static func list(_ s: String) -> [String] {
        s.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "[]")).split(separator: ",").map { unquote($0.trimmingCharacters(in: .whitespaces)) }.filter { !$0.isEmpty }
    }

    // MARK: starting files
    public static func starter(_ path: String) -> String {
        switch path {
        case "budgets.yml": "# How much the factory may run and spend.\nslots: 4              # agents at once\ndaily_usd: 40          # stop starting runs after this\nper_run_usd: 1.50      # one run's budget\nmax_tries: 3\n"
        case "gates.yml": "# Changes that always need a person. Read from the base branch, so a PR can't loosen its own rules.\ngates:\n  - name: Changes to .factory/ itself\n    paths: [.factory/]\n  - name: Database migration\n    paths: [migrations/, db/migrate/]\n  - name: CI and release workflows\n    paths: [.github/workflows/]\n"
        case "triggers.yml": "# When tasks start by themselves. Start slow.\non:\n  pr_opened: review-pr\n"
        case "tasks/review-pr.yml": "# Review every pull request that is not a draft.\nname: Review PR\nscope: pull_request\nagents: [standards, spec]\ntools: [Read, Grep, Glob]\nbudget: 1.50\n"
        case "tasks/visualize-pr.yml": "name: Visualize PR\nscope: pull_request\ntools: [Read, Grep, Glob]\nbudget: 1.00\n"
        case "tasks/implement.yml": "name: Implement\nscope: repository\ntools: [Read, Grep, Glob, Edit, Write, Bash]\nbudget: 3.00\nneeds_plan_approval: true\n"
        case "tasks/fix-ci.yml": "name: Fix CI\nscope: pull_request\ntools: [Read, Grep, Glob, Edit, Write, Bash]\nbudget: 2.00\n"
        case "tasks/architecture.yml": "name: Improve architecture\nscope: repository\ntools: [Read, Grep, Glob]\nbudget: 1.50\n"
        default: ""
        }
    }
}
