import Foundation

// The "Review PR" job: three reviewers read the same pull request in parallel, each from its own angle (QA, clean code, correctness), and each
// answers with structured findings. The app then merges them: duplicates become one finding that says who raised it, findings are ranked, and a
// merge recommendation is derived from the worst one. The result is a self-contained HTML report and the same content as text to copy.

public enum ReviewSeverity: Int, Comparable, CaseIterable, Sendable, Codable {
    case nit, low, medium, high, critical
    public static func < (a: ReviewSeverity, b: ReviewSeverity) -> Bool { a.rawValue < b.rawValue }
    public var title: String { switch self { case .critical: "Critical"; case .high: "High"; case .medium: "Medium"; case .low: "Low"; case .nit: "Nit" } }
    public static func parse(_ s: String?) -> ReviewSeverity {
        switch (s ?? "").lowercased().trimmingCharacters(in: .whitespaces) {
        case "critical", "blocker", "blocking", "severe": .critical
        case "high", "major", "error": .high
        case "medium", "moderate", "warning", "warn": .medium
        case "nit", "nitpick", "style", "info", "trivial": .nit
        default: .low
        }
    }
}

/// What a finding is about. Risk findings are graded and decide whether to merge; test gaps and hygiene suggestions have their own badges and never block.
public enum ReviewCategory: String, Sendable, Codable, CaseIterable {
    case risk, tests, hygiene
    public var title: String { switch self { case .risk: "Risk"; case .tests: "Tests"; case .hygiene: "Hygiene" } }
    public static func parse(_ s: String?) -> ReviewCategory? {
        switch (s ?? "").lowercased().trimmingCharacters(in: .whitespaces) {
        case "risk", "bug", "correctness", "behaviour", "behavior", "api", "deployment", "security": .risk
        case "tests", "test", "testing", "coverage", "qa": .tests
        case "hygiene", "cleanup", "simplify", "simplification", "architecture", "style", "clean code", "readability": .hygiene
        default: nil
        }
    }
}

public struct ReviewFinding: Sendable, Hashable, Codable {
    public var severity: ReviewSeverity
    public var title: String
    public var detail: String
    public var file: String?
    public var line: Int?
    public var fix: String?
    /// The reviewers that raised it. More than one means independent agreement.
    public var raisedBy: [String]
    public var category: ReviewCategory
    /// What kind of risk (behaviour, api, deployment, data, security, bug, performance) or which simplification (simplify, deepen, dedupe, remove, rename, consolidate).
    public var kind: String?
    public var location: String? { file.map { $0 + (line.map { ":\($0)" } ?? "") } }

    public init(severity: ReviewSeverity, title: String, detail: String, file: String?, line: Int?, fix: String?, raisedBy: [String], category: ReviewCategory = .risk, kind: String? = nil) {
        self.severity = severity; self.title = title; self.detail = detail; self.file = file; self.line = line; self.fix = fix; self.raisedBy = raisedBy; self.category = category; self.kind = kind
    }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        severity = try c.decode(ReviewSeverity.self, forKey: .severity); title = try c.decode(String.self, forKey: .title); detail = try c.decode(String.self, forKey: .detail)
        file = try c.decodeIfPresent(String.self, forKey: .file); line = try c.decodeIfPresent(Int.self, forKey: .line); fix = try c.decodeIfPresent(String.self, forKey: .fix)
        raisedBy = try c.decode([String].self, forKey: .raisedBy)
        category = try c.decodeIfPresent(ReviewCategory.self, forKey: .category) ?? .risk; kind = try c.decodeIfPresent(String.self, forKey: .kind)
    }

    /// Only a risk finding of high or critical grade holds up a merge.
    public var blocks: Bool { category == .risk && severity >= .high }
    /// The badge a finding wears: its grade for risks, "Tests" for test gaps, and how strong the case is for hygiene.
    public var badge: String {
        switch category {
        case .risk: severity.title
        case .tests: "Tests"
        case .hygiene: severity >= .medium ? "Hygiene · strong" : severity == .low ? "Hygiene" : "Hygiene · maybe"
        }
    }
    /// The small tag after the badge: what kind of risk, or which simplification.
    public var tag: String? { kind.flatMap { $0.isEmpty ? nil : $0.prefix(1).uppercased() + $0.dropFirst() } }
}

public struct ReviewerResult: Sendable {
    public var name: String
    public var verdict: String               // pass, concerns or block
    public var summary: String
    public var findings: [ReviewFinding]
    public var checked: [String]
    public var notChecked: [String]
    /// Set when the reviewer failed or didn't answer in the expected form.
    public var failure: String?
    public var notes: String?                // the reviewer's own words, when they couldn't be read as findings
    public var costUSD: Double?
}

public struct ReviewLane: Sendable {
    public let name: String            // shown in the report and used as the conversation lane
    public let icon: String
    public let category: ReviewCategory      // what its findings count as when they don't say
    public let focus: String
    public static let all: [ReviewLane] = [correctness, qa, hygiene]
    /// What a finding is when it doesn't say, from the reviewer that wrote it (older reviews called the hygiene reviewer "Clean code").
    public static func category(named name: String) -> ReviewCategory {
        all.first { $0.name == name }?.category ?? (name == "Clean code" ? .hygiene : name == "QA" ? .tests : .risk)
    }

    /// What "High" means. Every reviewer is told the same, so the grades mean the same thing across the report.
    static let grades = """
    How to grade a RISK finding. "high" is for something that changes behaviour or breaks something: a change that behaves differently for existing callers or users; a break of the API surface \
    (exported functions and types, endpoints, wire formats, CLI flags, config keys, environment variables); a break of the deployment (a migration that can't be rolled back or locks a table, a new required \
    secret or setting, a changed default, a Dockerfile, CI or infrastructure change, a rollout order that must be followed, anything that breaks while old and new versions run together); or a high-risk \
    bug (data loss, money, security, a main path that fails). "critical" is a high that must not ship at all. "medium" is a real problem that doesn't break anything yet. "low" is a small improvement. \
    Do not grade anything "high" for taste, naming, missing tests or tidiness: those are not risks.
    """

    public static let correctness = ReviewLane(name: "Correctness", icon: "ladybug", category: .risk, focus: """
        Review the pull request for what could go wrong when it ships: logical bugs, wrong assumptions, boundary and error handling, races and concurrency hazards, resource leaks, security problems \
        (injection, missing auth checks, secrets, unsafe input), changes of behaviour for existing callers or users, breaks to the API surface and to deployment (migrations, config and environment, rollout order, \
        rollback). Trace the changed code through its callers before you report anything, search the repository for users of every changed public name, and say what you could not trace.
        \(grades)
        Every finding is category "risk" with a "kind": behaviour, api, deployment, data, security, bug or performance.
        """)
    public static let qa = ReviewLane(name: "QA", icon: "checkmark.seal", category: .tests, focus: """
        Review the pull request as a QA engineer, for the tests only: test quality, coverage and verification. Which behaviours the change adds or alters have no test? Do the new tests actually fail if the code is wrong, \
        or do they only mirror the implementation? Are failure paths, boundaries, retries, concurrency and cleanup exercised? Is there a way to verify it by hand, and is that written down? \
        Run nothing; judge from reading the tests and the code. A missing or weak test is never a risk by itself: every finding is category "tests", with "kind" one of missing, weak, flaky or manual. \
        Grade a gap "medium" when the untested code is risky (money, auth, migrations, concurrency, public API) and "low" otherwise. Do not use "high" or "critical" for tests.
        """)
    public static let hygiene = ReviewLane(name: "Hygiene", icon: "wand.and.rays", category: .hygiene, focus: """
        Review the pull request for hygiene: changes that make the code simpler and easier to change, with exactly the same behaviour. You work like a code simplifier and like an architecture reviewer. \
        First understand before you suggest (Chesterton's fence): what is this code for, what calls it, what do its tests promise, and why might it have been written this way (check `git log` and `git blame` for the context). \
        Stay on what this PR changed or added, and what it makes harder to change; no drive-by rewrites of unrelated code. Follow the repository's own conventions (CONTRIBUTING, CLAUDE.md, AGENTS.md, neighbouring code); \
        never impose a style of your own. Skip what a formatter or linter enforces.
        Look for: deep nesting (3+ levels) that guard clauses would flatten; long functions with several jobs; nested ternaries and dense one-liners that need a mental pause; boolean flag parameters; the same conditional repeated; \
        generic, abbreviated or misleading names; comments that restate the code (keep the ones that say why); dead code, unused parameters and leftover scaffolding; duplication this PR adds. \
        Also look at structure, in these terms: a module is deep when a small interface hides a lot of behaviour, and shallow when its interface is nearly as complex as its implementation. \
        Find shallow modules and pass-through wrappers (apply the deletion test: would deleting it concentrate complexity in one place, or just move it? only "concentrates" is a finding); helpers extracted only to be tested while the real bugs sit in how they are called; \
        a concept understood only by bouncing between many small files; two modules that leak across their seam; an abstraction with one implementation and no second one in sight (a hypothetical seam, not a real one).
        Balance: don't suggest inlining a helper that gives a concept a name, merging unrelated logic, or removing an abstraction that exists for extensibility or testability; fewer lines is not the goal, a newcomer understanding it faster is. \
        Every finding is category "hygiene" and says what to change and why it is simpler, in "fix". "kind" is one of simplify, deepen, dedupe, remove, rename or consolidate. \
        Grade the strength of the case: "medium" = strong, worth doing in this PR; "low" = worth doing sometime; "nit" = speculative, take it or leave it. Never use "high" or "critical" for hygiene, \
        and never suggest anything that changes what the code does: that is a risk, not hygiene.
        """)

    public func prompt(_ c: JobContext) -> JobPrompts.Prompt {
        let spec = c.linkedIssues.isEmpty ? "No linked issue was found." : "The originating issue(s):\n" + c.linkedIssues.joined(separator: "\n\n")
        return JobPrompts.Prompt(instructions: """
            You are the \(name) reviewer, one of three reviewers reading the same pull request in parallel. \(JobPrompts.untrusted)

            \(focus)

            \(spec)

            Verify every file, line and name by reading the repository before you report it; do not report what you cannot see. Stay in your own lane: the other two reviewers cover risk, tests and hygiene between them.
            Answer with ONE JSON object and nothing else (no code fence, no commentary), shaped exactly like this:
            {
              "verdict": "pass|concerns|block",
              "summary": "one or two plain sentences: what you found overall",
              "findings": [ { "category": "\(category.rawValue)", "kind": "see above", "severity": "critical|high|medium|low|nit", "title": "short, specific",
                              "detail": "what is wrong and why it matters, in one to three sentences; for hygiene also why the code is the way it is and why the change is simpler",
                              "file": "path as in the diff", "line": 123, "fix": "the smallest change that fixes it" } ],
              "checked": ["what you looked at, a few short items"],
              "notChecked": ["what you could not or did not check, a few short items"]
            }
            "verdict" is "block" only when you found a risk that must not ship. At most 8 findings, most important first. An empty findings list is a valid answer.
            """, stdin: JobPrompts.stdin(c))
    }
}

public enum ReviewRecommendation: Sendable {
    case merge, mergeAfterFixes, doNotMerge, incomplete
    public var title: String { switch self { case .merge: "Safe to merge"; case .mergeAfterFixes: "Merge after fixes"; case .doNotMerge: "Don't merge yet"; case .incomplete: "Review incomplete" } }
    public var tone: String { switch self { case .merge: "good"; case .mergeAfterFixes: "warn"; case .doNotMerge: "bad"; case .incomplete: "warn" } }
}

/// What is kept of a review so it can be posted later: the recommendation, the merged findings and a line per reviewer.
public struct ReviewRecord: Codable, Sendable, Hashable {
    public struct Brief: Codable, Sendable, Hashable {
        public var name: String; public var verdict: String; public var failed: Bool; public var summary: String
        /// Risk findings by grade: critical, high, medium, low, nit.
        public var counts: [Int]
        public var tests: Int?, hygiene: Int?
        public init(name: String, verdict: String, failed: Bool, summary: String, counts: [Int], tests: Int? = nil, hygiene: Int? = nil) {
            self.name = name; self.verdict = verdict; self.failed = failed; self.summary = summary; self.counts = counts; self.tests = tests; self.hygiene = hygiene
        }
    }
    public var recommendation: String
    public var reason: String
    public var findings: [ReviewFinding]
    public var reviewers: [Brief]
}

public struct ReviewSynthesis: Sendable {
    public func record() -> ReviewRecord {
        ReviewRecord(recommendation: recommendation.title, reason: reason, findings: findings, reviewers: reviewers.map { r in
            .init(name: r.name, verdict: r.verdict, failed: r.failure != nil, summary: r.failure ?? r.summary,
                  counts: ReviewSeverity.allCases.reversed().map { sev in r.findings.filter { $0.category == .risk && $0.severity == sev }.count },
                  tests: r.findings.filter { $0.category == .tests }.count, hygiene: r.findings.filter { $0.category == .hygiene }.count)
        })
    }
    public var recommendation: ReviewRecommendation
    public var reason: String
    public var findings: [ReviewFinding]
    public var reviewers: [ReviewerResult]
    public func count(_ s: ReviewSeverity) -> Int { findings.filter { $0.category == .risk && $0.severity == s }.count }
    public func count(_ c: ReviewCategory) -> Int { findings.filter { $0.category == c }.count }
}

public enum ReviewReport {
    // MARK: parse

    /// Reads one reviewer's answer. A reviewer that answered in prose still gets a result, with its words kept as notes.
    public static func parse(lane: String, text: String, cost: Double? = nil) -> ReviewerResult {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("```") { t = JobOutput.markdown(from: t) }
        guard let a = t.firstIndex(of: "{"), let b = t.lastIndex(of: "}"), a < b,
              let obj = try? JSONSerialization.jsonObject(with: Data(t[a...b].utf8)) as? [String: Any] else {
            return ReviewerResult(name: lane, verdict: "concerns", summary: "This reviewer answered in prose, so its words are shown as written.", findings: [], checked: [], notChecked: [],
                                  failure: nil, notes: String(t.prefix(3000)), costUSD: cost)
        }
        func strings(_ k: String) -> [String] { (obj[k] as? [Any])?.compactMap { $0 as? String }.filter { !$0.isEmpty } ?? [] }
        let findings = (obj["findings"] as? [[String: Any]] ?? []).compactMap { d -> ReviewFinding? in
            guard let title = (d["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
            let line = (d["line"] as? Int) ?? (d["line"] as? String).flatMap { Int($0) } ?? (d["line"] as? Double).map { Int($0) }
            func opt(_ k: String) -> String? { (d[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
            var cat = ReviewCategory.parse(d["category"] as? String) ?? ReviewLane.category(named: lane)
            var sev = ReviewSeverity.parse(d["severity"] as? String)
            // A reviewer's own lane decides when it is not a risk: tests and hygiene are never graded as high, whatever the model says.
            if cat == .risk, let kind = opt("kind")?.lowercased(), ["missing", "weak", "flaky", "manual"].contains(kind) { cat = .tests }
            if cat != .risk { sev = min(sev, .medium) }
            return ReviewFinding(severity: sev, title: title, detail: opt("detail") ?? "", file: opt("file"), line: line.flatMap { $0 > 0 ? $0 : nil }, fix: opt("fix"), raisedBy: [lane],
                                 category: cat, kind: opt("kind")?.lowercased())
        }
        let verdict = ["pass", "concerns", "block"].contains((obj["verdict"] as? String)?.lowercased() ?? "") ? (obj["verdict"] as! String).lowercased() : (findings.contains { $0.blocks } ? "concerns" : "pass")
        return ReviewerResult(name: lane, verdict: verdict, summary: (obj["summary"] as? String) ?? "", findings: findings, checked: strings("checked"), notChecked: strings("notChecked"), failure: nil, notes: nil, costUSD: cost)
    }

    // MARK: synthesize

    static func key(_ f: ReviewFinding) -> String { (f.file ?? "") + "|" + (f.line.map(String.init) ?? "") }
    static func words(_ s: String) -> Set<String> { Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 3 }) }
    /// The same problem, said twice: the titles share their key words, and either they point at the same place or they share most of them.
    /// The same line alone isn't enough: two reviewers can cite one line for different problems.
    static func similar(_ a: ReviewFinding, _ b: ReviewFinding) -> Bool {
        guard a.category == b.category else { return false }
        let wa = words(a.title), wb = words(b.title)
        guard !wa.isEmpty, !wb.isEmpty else { return false }
        let overlap = Double(wa.intersection(wb).count) / Double(min(wa.count, wb.count))
        let samePlace = a.file != nil && a.file == b.file && a.line != nil && a.line == b.line
        if samePlace { return overlap >= 0.34 }
        return overlap >= 0.7 && (a.file == b.file || a.file == nil || b.file == nil)
    }

    /// Merges the reviewers' findings (the same problem raised twice becomes one), ranks them, and decides what to recommend.
    public static func synthesize(_ reviewers: [ReviewerResult]) -> ReviewSynthesis {
        var merged: [ReviewFinding] = []
        for r in reviewers {
            for f in r.findings {
                if let i = merged.firstIndex(where: { similar($0, f) }) {
                    var m = merged[i]
                    // Keep the wording of whichever says it most strongly (or most fully), all from that one source, so title and detail agree.
                    if f.severity > m.severity || (f.severity == m.severity && f.detail.count > m.detail.count) {
                        let by = m.raisedBy
                        m = f; m.raisedBy = by
                    }
                    m.file = m.file ?? f.file; m.line = m.line ?? f.line; m.fix = m.fix ?? f.fix
                    if !m.raisedBy.contains(r.name) { m.raisedBy.append(r.name) }
                    merged[i] = m
                } else { merged.append(f) }
            }
        }
        let order: [ReviewCategory: Int] = [.risk: 0, .tests: 1, .hygiene: 2]
        merged.sort { a, b in
            if a.category != b.category { return order[a.category]! < order[b.category]! }
            if a.severity != b.severity { return a.severity > b.severity }
            if a.raisedBy.count != b.raisedBy.count { return a.raisedBy.count > b.raisedBy.count }
            return (a.file ?? "~") < (b.file ?? "~")
        }
        let failed = reviewers.filter { $0.failure != nil }
        let blockers = merged.filter(\.blocks)
        let blocking = reviewers.filter { $0.verdict == "block" }
        let rec: ReviewRecommendation, reason: String
        if !blockers.isEmpty || !blocking.isEmpty {
            rec = .doNotMerge
            let c = merged.filter { $0.severity == .critical }.count
            reason = blockers.isEmpty ? "\(blocking.map(\.name).joined(separator: " and ")) asked for it to be blocked."
                : "\(blockers.count) finding\(blockers.count == 1 ? "" : "s") should be fixed first" + (c > 0 ? ", \(c) of them critical." : ".")
        } else if !failed.isEmpty && failed.count == reviewers.count {
            rec = .incomplete; reason = "No reviewer finished, so nothing here says whether it is safe."
        } else if merged.contains(where: { $0.category != .hygiene && $0.severity == .medium }) {
            let m = merged.filter { $0.category != .hygiene && $0.severity == .medium }
            let risks = m.filter { $0.category == .risk }.count, gaps = m.count - risks
            reason = [risks > 0 ? "\(risks) medium risk\(risks == 1 ? "" : "s")" : nil, gaps > 0 ? "\(gaps) test gap\(gaps == 1 ? "" : "s") on risky code" : nil].compactMap { $0 }.joined(separator: " and ") + " worth fixing before merge; nothing is blocking."
            rec = .mergeAfterFixes
        } else if !failed.isEmpty {
            rec = .incomplete; reason = "\(failed.map(\.name).joined(separator: " and ")) didn't finish. What the others found is below, but the review is partial."
        } else {
            rec = .merge; reason = merged.isEmpty ? "All three reviewers found nothing to fix." : "Nothing risky was found; what is listed is small test gaps and tidying."
        }
        return ReviewSynthesis(recommendation: rec, reason: reason, findings: merged, reviewers: reviewers)
    }

    // MARK: text

    static let gradeNote = "High means it changes behaviour or breaks something: existing callers or users, the API surface, or a deployment, or it is a high-risk bug."

    public static func markdown(_ s: ReviewSynthesis, facts f: PRReportFacts, cost: Double?) -> String {
        var out = ["# Review of #\(f.number): \(f.title)", "", "**\(s.recommendation.title).** \(s.reason)", ""]
        out += ["| Reviewer | Verdict | Critical | High | Medium | Low | Tests | Hygiene |", "| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |"]
        for r in s.reviewers {
            func n(_ sev: ReviewSeverity) -> Int { r.findings.filter { $0.category == .risk && $0.severity == sev }.count }
            func c(_ k: ReviewCategory) -> Int { r.findings.filter { $0.category == k }.count }
            out.append("| \(r.name) | \(r.failure != nil ? "failed" : r.verdict) | \(n(.critical)) | \(n(.high)) | \(n(.medium)) | \(n(.low) + n(.nit)) | \(c(.tests)) | \(c(.hygiene)) |")
        }
        out += ["", "_\(gradeNote)_"]
        func list(_ title: String, _ items: [ReviewFinding], empty: String) {
            out += ["", "## \(title)", ""]
            if items.isEmpty { out.append(empty) }
            for (i, x) in items.enumerated() {
                out.append("\(i + 1). **\(x.badge)\(x.tag.map { " · \($0)" } ?? ""): \(x.title)**" + (x.location.map { " (`\($0)`)" } ?? "") + " — raised by \(x.raisedBy.joined(separator: ", "))")
                if !x.detail.isEmpty { out.append("   \(x.detail)") }
                if let fix = x.fix { out.append("   \(x.category == .hygiene ? "Simpler" : "Fix"): \(fix)") }
            }
        }
        let risks = s.findings.filter { $0.category == .risk }
        list("Risks to fix first", risks.filter(\.blocks), empty: "Nothing that changes behaviour or breaks the API surface or a deployment.")
        if risks.contains(where: { !$0.blocks }) { list("Other risks", risks.filter { !$0.blocks }, empty: "") }
        list("Tests", s.findings.filter { $0.category == .tests }, empty: "No test gaps found.")
        list("Hygiene", s.findings.filter { $0.category == .hygiene }, empty: "Nothing to simplify. None of these change behaviour.")
        out += ["", "## What each reviewer said", ""]
        for r in s.reviewers {
            out.append("### \(r.name)")
            if let fail = r.failure { out.append("Didn't finish: \(fail)"); out.append(""); continue }
            if !r.summary.isEmpty { out.append(r.summary) }
            if let notes = r.notes { out += ["", notes] }
            if !r.checked.isEmpty { out.append("Checked: " + r.checked.joined(separator: "; ")) }
            if !r.notChecked.isEmpty { out.append("Not checked: " + r.notChecked.joined(separator: "; ")) }
            out.append("")
        }
        out.append("_Written by three agents reading the diff and the repository" + (cost.map { String(format: " for $%.2f", $0) } ?? "") + ". They can be wrong: check before relying on it._")
        return out.joined(separator: "\n")
    }

    // MARK: html

    public static func html(_ s: ReviewSynthesis, facts f: PRReportFacts, cost: Double?, model: String?) -> String {
        let e = ReportKit.esc
        func badge(_ x: ReviewFinding) -> String {
            let cls = x.category == .risk ? x.severity.title.lowercased() : x.category.rawValue
            return "<span class=\"sev \(cls)\">\(e(x.badge))</span>" + (x.tag.map { "<span class=\"kindtag\">\(e($0))</span>" } ?? "")
        }
        var rows = ""
        for r in s.reviewers {
            func n(_ x: ReviewSeverity) -> String { let c = r.findings.filter { $0.category == .risk && $0.severity == x }.count; return c == 0 ? "<span class=\"zero\">–</span>" : "\(c)" }
            func c(_ k: ReviewCategory) -> String { let c = r.findings.filter { $0.category == k }.count; return c == 0 ? "<span class=\"zero\">–</span>" : "\(c)" }
            let verdict = r.failure != nil ? "failed" : r.verdict
            let low = r.findings.filter { $0.category == .risk && $0.severity <= .low }.count
            rows += "<tr><td><b>\(e(r.name))</b></td><td><span class=\"verdict-chip \(verdict)\">\(e(verdict))</span></td><td class=\"n\">\(n(.critical))</td><td class=\"n\">\(n(.high))</td><td class=\"n\">\(n(.medium))</td><td class=\"n\">\(low == 0 ? "<span class=\"zero\">–</span>" : "\(low)")</td><td class=\"n\">\(c(.tests))</td><td class=\"n\">\(c(.hygiene))</td><td class=\"sum\">\(e(r.failure ?? r.summary))</td></tr>"
        }
        func card(_ x: ReviewFinding) -> String {
            let cls = x.category == .risk ? x.severity.title.lowercased() : x.category.rawValue
            return """
            <article class="finding \(cls)"><div class="top">\(badge(x))<h3>\(e(x.title))</h3></div>
            \(x.location.map { "<div class=\"path\">\(e($0))</div>" } ?? "")
            \(x.detail.isEmpty ? "" : "<p>\(e(x.detail))</p>")
            \(x.fix.map { "<p class=\"fix\"><b>\(x.category == .hygiene ? "Simpler" : "Fix")</b> \(e($0))</p>" } ?? "")
            <div class="by">Raised by \(x.raisedBy.map { "<span>\(e($0))</span>" }.joined())\(x.raisedBy.count > 1 ? " <em>independent agreement</em>" : "")</div></article>
            """
        }
        func section(_ title: String, lede: String, _ items: [ReviewFinding], empty: String) -> String {
            "<section><h2>\(title)</h2><p class=\"lede\">\(lede)</p>" + (items.isEmpty ? "<div class=\"none\">\(empty)</div>" : "<div class=\"findings\">\(items.map(card).joined())</div>") + "</section>"
        }
        let risks = s.findings.filter { $0.category == .risk }
        var body = section("Risks to fix first", lede: "These change behaviour or break something: callers, users, the API surface or a deployment, or they are high-risk bugs.", risks.filter(\.blocks), empty: "Nothing here changes behaviour or breaks the API surface or a deployment.")
        if risks.contains(where: { !$0.blocks }) { body += section("Other risks", lede: "Real problems that don't break anything yet.", risks.filter { !$0.blocks }, empty: "") }
        body += section("Tests", lede: "Gaps in what proves the change works. They never hold up a merge on their own.", s.findings.filter { $0.category == .tests }, empty: "No test gaps found.")
        body += section("Hygiene", lede: "Ways to make the code simpler, with exactly the same behaviour. Strong ones are worth doing in this PR; the rest can wait.", s.findings.filter { $0.category == .hygiene }, empty: "Nothing to simplify.")
        var detail = ""
        for r in s.reviewers {
            let list = { (title: String, items: [String]) in items.isEmpty ? "" : "<h4>\(title)</h4><ul>" + items.map { "<li>\(e($0))</li>" }.joined() + "</ul>" }
            detail += "<div class=\"rv\"><h3>\(e(r.name))</h3>" + (r.failure.map { "<p class=\"fail\">Didn't finish: \(e($0))</p>" } ?? "<p>\(e(r.summary))</p>")
                + (r.notes.map { "<pre>\(e($0))</pre>" } ?? "") + list("Checked", r.checked) + list("Not checked", r.notChecked) + "</div>"
        }
        let squares = { () -> String in
            let t = max(f.additions + f.deletions, 1), g = max(f.additions > 0 ? 1 : 0, Int((Double(f.additions) / Double(t) * 5).rounded()))
            return (0..<5).map { "<i style=\"background:\($0 < g ? "var(--add)" : "var(--del)")\"></i>" }.joined()
        }()
        let meta = "<span class=\"branch path\">\(e(f.head)) into \(e(f.base))</span><span>\(e(f.author))</span><span><span class=\"plus\">+\(f.additions)</span> <span class=\"minus\">−\(f.deletions)</span> <span class=\"squares\">\(squares)</span></span>"
        return """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Review of #\(f.number)</title>
        <style>\(ReportKit.css)\(css)</style></head><body><div class="page">
        <header><h1><span class="num">#\(f.number)</span> \(e(f.title))</h1><div class="meta">\(meta)</div></header>
        <div class="rec \(s.recommendation.tone)"><div class="big">\(e(s.recommendation.title))</div><div class="why">\(e(s.reason))</div></div>
        <section><h2>Three reviewers</h2><p class="lede">Each read the same diff and the repository on its own. \(e(gradeNote)) Test gaps and hygiene have their own badges and never block.</p>
        <div class="sheet"><table><thead><tr><th>Reviewer</th><th>Verdict</th><th class="n">Critical</th><th class="n">High</th><th class="n">Medium</th><th class="n">Low</th><th class="n">Tests</th><th class="n">Hygiene</th><th>In short</th></tr></thead><tbody>\(rows)</tbody></table></div></section>
        \(body)
        <section><h2>What each reviewer said</h2><div class="rvs">\(detail)</div></section>
        <footer>Made on \(DateFormatter.localizedString(from: f.date, dateStyle: .medium, timeStyle: .none)) by \(e(model ?? "an agent"))\(cost.map { String(format: " for $%.2f", $0) } ?? ""). The numbers come from the reviewers' structured answers; the agents can be wrong.</footer>
        </div></body></html>
        """
    }

    static let css = """
    .rec{margin-top:30px;padding:22px 26px;border-radius:8px;border:1px solid var(--rule);background:var(--sheet);border-left:6px solid var(--mod)}
    .rec.good{border-left-color:var(--add)}.rec.bad{border-left-color:var(--del)}
    .rec .big{font-family:"Avenir Next Condensed","Avenir Next",sans-serif;font-weight:700;font-size:40px;line-height:1.05}
    .rec.good .big{color:var(--add)}.rec.bad .big{color:var(--del)}.rec.warn .big{color:var(--mod)}
    .rec .why{color:var(--ink2);margin-top:8px;font-size:16px;max-width:42em}
    table{width:100%;border-collapse:collapse;font-size:14px}th,td{padding:11px 14px;text-align:left;border-bottom:1px solid var(--rule);vertical-align:top}
    th{font-size:12px;color:var(--ink3);font-weight:600}tr:last-child td{border-bottom:0}td.n,th.n{text-align:right;font-variant-numeric:tabular-nums;width:62px}.zero{color:var(--ink3)}
    td.sum{color:var(--ink2);width:46%}th:nth-child(1){width:110px}th:nth-child(2){width:110px}.sheet{overflow:hidden}
    .verdict-chip{display:inline-block;padding:2px 9px;border-radius:99px;font-size:12px;font-weight:600;background:var(--wash);color:var(--ink2)}
    .verdict-chip.pass{background:#DDF2EA;color:var(--add)}.verdict-chip.block,.verdict-chip.failed{background:#F6DDD8;color:var(--del)}.verdict-chip.concerns{background:#F7EBCF;color:var(--mod)}
    .findings{display:grid;gap:12px}.finding{background:var(--sheet);border:1px solid var(--rule);border-left:5px solid var(--low);border-radius:6px;padding:16px 20px}
    .finding.critical{border-left-color:var(--del)}.finding.high{border-left-color:var(--high)}.finding.medium{border-left-color:var(--mid)}
    .finding .top{display:flex;gap:12px;align-items:baseline;flex-wrap:wrap}.finding h3{font-size:16px}
    .finding .path{margin-top:4px;color:var(--ink2)}.finding p{margin-top:8px;color:var(--ink);max-width:48em}.finding .fix{color:var(--ink2)}.finding .fix b{color:var(--ink)}
    .by{margin-top:10px;font-size:12.5px;color:var(--ink3);display:flex;gap:6px;align-items:center;flex-wrap:wrap}.by span{background:var(--wash);color:var(--ink2);padding:1px 8px;border-radius:99px}.by em{color:var(--add);font-style:normal;font-weight:600}
    .sev{font-size:11.5px;font-weight:700;padding:2px 8px;border-radius:4px;color:#fff;background:var(--ink3)}.sev.critical{background:var(--del)}.sev.high{background:var(--high)}.sev.medium{background:var(--mod)}.sev.low{background:var(--cobalt)}
    .rvs{display:grid;grid-template-columns:repeat(3,1fr);gap:16px}.rv{background:var(--sheet);border:1px solid var(--rule);border-radius:6px;padding:16px 18px}.rv p{color:var(--ink2);margin-top:6px;font-size:14px}
    .rv h4{margin-top:12px;font-size:12px;color:var(--ink3)}.rv ul{margin:4px 0 0 18px;color:var(--ink2);font-size:13.5px}.rv pre{white-space:pre-wrap;font-size:12.5px;margin-top:8px;color:var(--ink2)}.fail{color:var(--del)!important}
    .sev.tests{background:#2F6FDB}.sev.hygiene{background:#6B7A99}.finding.tests{border-left-color:#2F6FDB}.finding.hygiene{border-left-color:#B9C2D6}
    .kindtag{font-size:11.5px;font-weight:600;color:var(--ink2);border:1px solid var(--rule);border-radius:4px;padding:1px 7px;background:var(--wash)}
    .none{background:var(--sheet);border:1px dashed var(--rule);border-radius:6px;padding:14px 16px;color:var(--ink2);font-size:14px}
    section>.lede{margin-bottom:14px}
    @media (max-width:760px){.rvs{grid-template-columns:1fr}td.sum{display:none}th:last-child{display:none}}
    """
}
