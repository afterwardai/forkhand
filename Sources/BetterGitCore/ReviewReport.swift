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

public struct ReviewFinding: Sendable, Hashable, Codable {
    public var severity: ReviewSeverity
    public var title: String
    public var detail: String
    public var file: String?
    public var line: Int?
    public var fix: String?
    /// The reviewers that raised it. More than one means independent agreement.
    public var raisedBy: [String]
    public var location: String? { file.map { $0 + (line.map { ":\($0)" } ?? "") } }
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
    public let focus: String
    public static let all: [ReviewLane] = [qa, cleanCode, correctness]

    public static let qa = ReviewLane(name: "QA", icon: "checkmark.seal", focus: """
        Review the pull request as a QA engineer: test quality, coverage and verification. Which behaviours the change adds or alters have no test? Do the new tests actually fail if the code is wrong, \
        or do they only mirror the implementation? Are failure paths, boundaries, retries, concurrency and cleanup exercised? Is there a way to verify it by hand, and is that written down? \
        Run nothing; judge from reading the tests and the code.
        """)
    public static let cleanCode = ReviewLane(name: "Clean code", icon: "wand.and.rays", focus: """
        Review the pull request for readability, design and maintainability: naming, where abstraction boundaries sit, duplication, API ergonomics, needless complexity, comments that restate the code, \
        and whether it follows the style documented in the repository (CONTRIBUTING, CLAUDE.md, AGENTS.md, docs). Skip anything a formatter or linter already enforces.
        """)
    public static let correctness = ReviewLane(name: "Correctness", icon: "ladybug", focus: """
        Review the pull request for logical correctness: bugs, wrong assumptions, off-by-one and boundary errors, error handling, races and concurrency hazards, resource leaks, and security problems \
        (injection, missing auth checks, secrets, unsafe input). Trace the changed code through its callers before you report anything, and say what you could not trace.
        """)

    public func prompt(_ c: JobContext) -> JobPrompts.Prompt {
        let spec = c.linkedIssues.isEmpty ? "No linked issue was found." : "The originating issue(s):\n" + c.linkedIssues.joined(separator: "\n\n")
        return JobPrompts.Prompt(instructions: """
            You are the \(name) reviewer, one of three reviewers reading the same pull request in parallel. \(JobPrompts.untrusted)

            \(focus)

            \(spec)

            Verify every file, line and name by reading the repository before you report it; do not report what you cannot see. Do not repeat what another kind of reviewer would cover unless it is serious.
            Answer with ONE JSON object and nothing else (no code fence, no commentary), shaped exactly like this:
            {
              "verdict": "pass|concerns|block",
              "summary": "one or two plain sentences: what you found overall",
              "findings": [ { "severity": "critical|high|medium|low|nit", "title": "short, specific", "detail": "what is wrong and why it matters, in one to three sentences",
                              "file": "path as in the diff", "line": 123, "fix": "the smallest change that fixes it" } ],
              "checked": ["what you looked at, a few short items"],
              "notChecked": ["what you could not or did not check, a few short items"]
            }
            Use "critical" only for something that must not ship (data loss, security hole, a broken main path), "high" for a likely bug or a missing test on risky logic, "medium" for something worth fixing before merge, \
            "low" for a small improvement, "nit" for taste. At most 8 findings, most important first. An empty findings list is a valid answer.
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
    public struct Brief: Codable, Sendable, Hashable { public var name: String; public var verdict: String; public var failed: Bool; public var summary: String; public var counts: [Int] }
    public var recommendation: String
    public var reason: String
    public var findings: [ReviewFinding]
    public var reviewers: [Brief]
}

public struct ReviewSynthesis: Sendable {
    public func record() -> ReviewRecord {
        ReviewRecord(recommendation: recommendation.title, reason: reason, findings: findings, reviewers: reviewers.map { r in
            .init(name: r.name, verdict: r.verdict, failed: r.failure != nil, summary: r.failure ?? r.summary, counts: ReviewSeverity.allCases.reversed().map { sev in r.findings.filter { $0.severity == sev }.count })
        })
    }
    public var recommendation: ReviewRecommendation
    public var reason: String
    public var findings: [ReviewFinding]
    public var reviewers: [ReviewerResult]
    public func count(_ s: ReviewSeverity) -> Int { findings.filter { $0.severity == s }.count }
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
            return ReviewFinding(severity: .parse(d["severity"] as? String), title: title, detail: opt("detail") ?? "", file: opt("file"), line: line.flatMap { $0 > 0 ? $0 : nil }, fix: opt("fix"), raisedBy: [lane])
        }
        let verdict = ["pass", "concerns", "block"].contains((obj["verdict"] as? String)?.lowercased() ?? "") ? (obj["verdict"] as! String).lowercased() : (findings.contains { $0.severity >= .high } ? "concerns" : "pass")
        return ReviewerResult(name: lane, verdict: verdict, summary: (obj["summary"] as? String) ?? "", findings: findings, checked: strings("checked"), notChecked: strings("notChecked"), failure: nil, notes: nil, costUSD: cost)
    }

    // MARK: synthesize

    static func key(_ f: ReviewFinding) -> String { (f.file ?? "") + "|" + (f.line.map(String.init) ?? "") }
    static func words(_ s: String) -> Set<String> { Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 3 }) }
    /// The same problem, said twice: the titles share their key words, and either they point at the same place or they share most of them.
    /// The same line alone isn't enough: two reviewers can cite one line for different problems.
    static func similar(_ a: ReviewFinding, _ b: ReviewFinding) -> Bool {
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
        merged.sort { a, b in
            if a.severity != b.severity { return a.severity > b.severity }
            if a.raisedBy.count != b.raisedBy.count { return a.raisedBy.count > b.raisedBy.count }
            return (a.file ?? "~") < (b.file ?? "~")
        }
        let failed = reviewers.filter { $0.failure != nil }
        let blockers = merged.filter { $0.severity >= .high }
        let blocking = reviewers.filter { $0.verdict == "block" }
        let rec: ReviewRecommendation, reason: String
        if !blockers.isEmpty || !blocking.isEmpty {
            rec = .doNotMerge
            let c = merged.filter { $0.severity == .critical }.count
            reason = blockers.isEmpty ? "\(blocking.map(\.name).joined(separator: " and ")) asked for it to be blocked."
                : "\(blockers.count) finding\(blockers.count == 1 ? "" : "s") should be fixed first" + (c > 0 ? ", \(c) of them critical." : ".")
        } else if !failed.isEmpty && failed.count == reviewers.count {
            rec = .incomplete; reason = "No reviewer finished, so nothing here says whether it is safe."
        } else if merged.contains(where: { $0.severity == .medium }) {
            rec = .mergeAfterFixes; reason = "\(merged.filter { $0.severity == .medium }.count) medium finding\(merged.filter { $0.severity == .medium }.count == 1 ? "" : "s") worth fixing before merge; none is blocking."
        } else if !failed.isEmpty {
            rec = .incomplete; reason = "\(failed.map(\.name).joined(separator: " and ")) didn't finish. What the others found is below, but the review is partial."
        } else {
            rec = .merge; reason = merged.isEmpty ? "All three reviewers found nothing to fix." : "Only small improvements and nits were found."
        }
        return ReviewSynthesis(recommendation: rec, reason: reason, findings: merged, reviewers: reviewers)
    }

    // MARK: text

    public static func markdown(_ s: ReviewSynthesis, facts f: PRReportFacts, cost: Double?) -> String {
        var out = ["# Review of #\(f.number): \(f.title)", "", "**\(s.recommendation.title).** \(s.reason)", ""]
        out += ["| Reviewer | Verdict | Critical | High | Medium | Low | Nits |", "| --- | --- | ---: | ---: | ---: | ---: | ---: |"]
        for r in s.reviewers {
            func n(_ sev: ReviewSeverity) -> Int { r.findings.filter { $0.severity == sev }.count }
            out.append("| \(r.name) | \(r.failure != nil ? "failed" : r.verdict) | \(n(.critical)) | \(n(.high)) | \(n(.medium)) | \(n(.low)) | \(n(.nit)) |")
        }
        out += ["", "## Fix first", ""]
        if s.findings.isEmpty { out.append("Nothing to fix.") }
        for (i, x) in s.findings.enumerated() {
            out.append("\(i + 1). **\(x.severity.title): \(x.title)**" + (x.location.map { " (`\($0)`)" } ?? "") + " — raised by \(x.raisedBy.joined(separator: ", "))")
            if !x.detail.isEmpty { out.append("   \(x.detail)") }
            if let fix = x.fix { out.append("   Fix: \(fix)") }
        }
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
        func sev(_ x: ReviewSeverity) -> String { "<span class=\"sev \(x.title.lowercased())\">\(x.title)</span>" }
        var rows = ""
        for r in s.reviewers {
            func n(_ x: ReviewSeverity) -> String { let c = r.findings.filter { $0.severity == x }.count; return c == 0 ? "<span class=\"zero\">–</span>" : "\(c)" }
            let verdict = r.failure != nil ? "failed" : r.verdict
            rows += "<tr><td><b>\(e(r.name))</b></td><td><span class=\"verdict-chip \(verdict)\">\(e(verdict))</span></td><td class=\"n\">\(n(.critical))</td><td class=\"n\">\(n(.high))</td><td class=\"n\">\(n(.medium))</td><td class=\"n\">\(n(.low))</td><td class=\"n\">\(n(.nit))</td><td class=\"sum\">\(e(r.failure ?? r.summary))</td></tr>"
        }
        var cards = ""
        for x in s.findings {
            cards += """
            <article class="finding \(x.severity.title.lowercased())"><div class="top">\(sev(x.severity))<h3>\(e(x.title))</h3></div>
            \(x.location.map { "<div class=\"path\">\(e($0))</div>" } ?? "")
            \(x.detail.isEmpty ? "" : "<p>\(e(x.detail))</p>")
            \(x.fix.map { "<p class=\"fix\"><b>Fix</b> \(e($0))</p>" } ?? "")
            <div class="by">Raised by \(x.raisedBy.map { "<span>\(e($0))</span>" }.joined())\(x.raisedBy.count > 1 ? " <em>independent agreement</em>" : "")</div></article>
            """
        }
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
        <section><h2>Three reviewers</h2><p class="lede">Each read the same diff and the repository on its own. Where two raised the same problem it is one finding below.</p>
        <div class="sheet"><table><thead><tr><th>Reviewer</th><th>Verdict</th><th class="n">Critical</th><th class="n">High</th><th class="n">Medium</th><th class="n">Low</th><th class="n">Nits</th><th>In short</th></tr></thead><tbody>\(rows)</tbody></table></div></section>
        <section><h2>Fix first</h2>\(s.findings.isEmpty ? "<p class=\"lede\">Nothing to fix.</p>" : "<div class=\"findings\">\(cards)</div>")</section>
        <section><h2>What each reviewer said</h2><div class="rvs">\(detail)</div></section>
        <footer>Made on \(DateFormatter.localizedString(from: f.date, dateStyle: .medium, timeStyle: .none)) by \(e(model ?? "an agent"))\(cost.map { String(format: " for $%.2f", $0) } ?? ""). The numbers come from the reviewers' structured answers; the merge and the recommendation are worked out by the app. Agents can be wrong: check before relying on it.</footer>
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
    @media (max-width:760px){.rvs{grid-template-columns:1fr}td.sum{display:none}th:last-child{display:none}}
    """
}
