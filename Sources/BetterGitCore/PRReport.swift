import Foundation

// The "Visualize PR" page. The numbers come from the app (sizes, file areas, risk, conflicts); the explanations come from an agent as
// JSON; the layout is fixed. The page is one self-contained HTML file with inline CSS and SVG: nothing to load, nothing that can break.

public struct PRReportFacts: Sendable {
    public struct File: Sendable { public let path: String; public let additions: Int; public let deletions: Int; public let category: RiskCategory; public let score: Int
        public var churn: Int { additions + deletions }
        public init(path: String, additions: Int, deletions: Int, category: RiskCategory, score: Int) { self.path = path; self.additions = additions; self.deletions = deletions; self.category = category; self.score = score } }
    public struct Clash: Sendable { public let number: Int; public let title: String; public let files: [String]
        public init(number: Int, title: String, files: [String]) { self.number = number; self.title = title; self.files = files } }

    public var number: Int, title: String, author: String, base: String, head: String
    public var additions: Int, deletions: Int, commits: Int
    public var checks: String?, review: String?, isDraft = false
    public var files: [File] = []
    public var risk: PRRisk?
    public var clashes: [Clash] = []
    /// The PRs of the stack this one belongs to, bottom first. Empty when the PR stands alone.
    public var stack: [StackPeer] = []
    public struct StackPeer: Sendable, Hashable {
        public let number: Int; public let title: String; public let current: Bool
        public init(number: Int, title: String, current: Bool) { self.number = number; self.title = title; self.current = current }
        /// A short name for a tab: the title without its `type(scope):` prefix, first words.
        public var label: String {
            var t = title
            if let r = t.range(of: "^[A-Za-z]+(\\([^)]*\\))?!?:\\s*", options: .regularExpression) { t = String(t[r.upperBound...]) }
            var parts = Array(t.split(separator: " ").prefix(2))
            while parts.count > 1, ["for", "of", "the", "a", "an", "to", "and", "in", "on", "with"].contains(parts[parts.count - 1].lowercased()) { parts.removeLast() }
            let words = parts.joined(separator: " ")
            return words.isEmpty ? "#\(number)" : words.prefix(1).uppercased() + words.dropFirst()
        }
    }
    /// The scope most of the stack's titles share, as the stack's name.
    public var stackName: String {
        var count = [String: Int]()
        for p in stack {
            if let r = p.title.range(of: "\\(([^)]+)\\)", options: .regularExpression) { count[String(p.title[r]).dropFirst().dropLast().lowercased(), default: 0] += 1 }
        }
        return (count.max { $0.value < $1.value }?.key).map { "\($0) stack" } ?? "Stack"
    }
    public var stackPosition: Int? { stack.firstIndex { $0.current }.map { $0 + 1 } }
    /// The PR's diff by file. Code shown in the report is taken from here, never from the agent.
    public var diffs: [FileDiff] = []
    public var model: String?
    public var date = Date()
    public init(number: Int, title: String, author: String, base: String, head: String, additions: Int, deletions: Int, commits: Int) {
        self.number = number; self.title = title; self.author = author; self.base = base; self.head = head
        self.additions = additions; self.deletions = deletions; self.commits = commits
    }

    /// The folder a file belongs to for grouping: its first two path components, or the first if the second is the file name.
    static func area(_ path: String) -> String {
        let p = path.split(separator: "/").map(String.init)
        if p.count <= 1 { return "Repository root" }
        return p.count == 2 ? p[0] : p[0] + "/" + p[1]
    }

    /// What the facts say about where the weight of the change sits, in plain sentences.
    public var findings: [String] {
        let real = files.filter { $0.category != .generated }
        let total = max(1, real.reduce(0) { $0 + $1.churn })
        var out: [String] = []
        let byArea = Dictionary(grouping: real, by: { Self.area($0.path) }).mapValues { $0.reduce(0) { $0 + $1.churn } }
        if let top = byArea.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), byArea.count > 1 {
            out.append("\(Int((Double(top.value) / Double(total) * 100).rounded()))% of the change is in \(top.key).")
        } else if let top = byArea.first, byArea.count == 1 { out.append("All of the change is in \(top.key).") }
        let tests = real.filter { $0.category == .tests }.reduce(0) { $0 + $1.churn }
        if tests == 0 && total >= 30 { out.append("None of it is tests.") }
        else if tests > 0 { out.append("\(tests) of \(total) changed lines are tests.") }
        let gen = files.filter { $0.category == .generated }
        if !gen.isEmpty { out.append("\(gen.count) generated file\(gen.count == 1 ? " is" : "s are") shown muted and left out of the percentages.") }
        return out
    }

    func known(_ path: String) -> String? {
        files.first { $0.path == path }?.path ?? files.first { $0.path.hasSuffix("/" + path) || path.hasSuffix("/" + $0.path) }?.path
    }
}

public struct PRInsights: Sendable {
    public struct Row: Sendable { public let aspect: String; public let before: String; public let after: String }
    public struct Watch: Sendable { public let title: String; public let detail: String; public let file: String?; public let severity: String }
    public struct Step: Sendable { public let file: String; public let why: String }
    /// One step of a scenario: what happens, and optionally the concrete value it shows (a price, an error code) with how it went.
    public struct Beat: Sendable { public let text: String; public let value: String; public let tone: String }
    /// One side of a scenario. `rule` is the formula or rule in force on this side; `note` is the result, in a sentence.
    public struct Side: Sendable { public let rule: String; public let steps: [Beat]; public let outcome: String; public let note: String; public let tone: String }
    /// Why the PR sits where it does: in its stack, or in the order the work was done.
    public struct Placement: Sendable { public let title: String; public let body: String }
    /// One concrete situation, told before the PR and after it.
    public struct Scenario: Sendable { public let title: String; public let trigger: String; public let before: Side; public let after: Side }
    public struct Breaking: Sendable { public let title: String; public let detail: String; public let who: String; public let severity: String }
    public struct ApiChange: Sendable { public let symbol: String; public let kind: String; public let before: String; public let after: String; public let note: String; public let file: String? }
    public struct Note: Sendable { public let line: Int; public let text: String }
    /// A few core lines of the change: where they are, why they matter, and the agent's notes on particular lines.
    public struct Snippet: Sendable { public let file: String; public let start: Int; public let end: Int; public let title: String; public let why: String; public let notes: [Note] }

    public var headline = "", purpose = "", problem = ""
    public var placement: Placement?
    public var scenarios: [Scenario] = []
    public var breaking: [Breaking] = []
    public var breakingNote = ""
    public var api: [ApiChange] = []
    public var snippets: [Snippet] = []
    public var flow: ReportKit.Graph?
    public var rows: [Row] = []
    public var door = "", doorWhy = "", blastRadius = "", ramifications = ""
    public var watch: [Watch] = []
    public var order: [Step] = []

    public enum ParseError: Error, LocalizedError { case noJSON, empty
        public var errorDescription: String? { self == .noJSON ? "The agent's answer wasn't the expected data." : "The agent's answer had nothing usable in it." } }

    /// Cuts to at most `n` characters at a word boundary and says so, so a long answer never ends mid-word.
    static func clip(_ text: String, _ n: Int) -> String {
        guard text.count > n, n > 1 else { return text }
        let cut = String(text.prefix(n - 1))
        let base = cut.lastIndex(of: " ").map { String(cut[..<$0]) } ?? cut
        return (base.count >= n / 2 ? base : cut).trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)) + "…"
    }

    /// Reads the agent's JSON, drops what can't be shown honestly (a flow edge to a node that doesn't exist, a file the PR doesn't change), and caps lengths.
    public static func parse(_ text: String, facts: PRReportFacts) throws -> PRInsights {
        guard let o = JSONText.object(in: text) else { throw ParseError.noJSON }
        func s(_ v: Any?, _ n: Int) -> String { clip(((v as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines), n) }
        var out = PRInsights()
        out.headline = s(o["headline"], 260); out.purpose = s(o["purpose"], 400); out.problem = s(o["problem"], 600)
        func side(_ v: Any?) -> Side? {
            guard let d = v as? [String: Any] else { return nil }
            func tone(_ x: Any?) -> String { let t = s(x, 10).lowercased(); return ["bad", "good"].contains(t) ? t : "neutral" }
            let steps: [Beat] = ((d["steps"] as? [Any]) ?? []).compactMap { raw in
                if let str = raw as? String { let t = str.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? nil : Beat(text: clip(t, 80), value: "", tone: "neutral") }
                guard let b = raw as? [String: Any] else { return nil }
                let t = s(b["text"], 80); return t.isEmpty ? nil : Beat(text: t, value: s(b["value"], 40), tone: tone(b["tone"]))
            }.prefix(5).map { $0 }
            let outcome = s(d["outcome"], 140), note = s(d["note"], 260), rule = s(d["rule"], 70)
            guard !steps.isEmpty || !outcome.isEmpty else { return nil }
            return Side(rule: rule, steps: steps, outcome: outcome, note: note, tone: tone(d["tone"]))
        }
        if let pl = o["placement"] as? [String: Any], !s(pl["body"], 600).isEmpty { out.placement = Placement(title: s(pl["title"], 90), body: s(pl["body"], 600)) }
        out.scenarios = ((o["scenarios"] as? [[String: Any]]) ?? []).prefix(4).compactMap { d in
            guard let b = side(d["before"]), let a = side(d["after"]) else { return nil }
            let t = s(d["title"], 70); guard !t.isEmpty else { return nil }
            return Scenario(title: t, trigger: s(d["trigger"], 140), before: b, after: a)
        }
        out.breaking = ((o["breaking"] as? [[String: Any]]) ?? []).prefix(6).compactMap { d in
            let t = s(d["title"], 100); guard !t.isEmpty else { return nil }
            return Breaking(title: t, detail: s(d["detail"], 320), who: s(d["who"], 120), severity: s(d["severity"], 10).lowercased() == "risky" ? "risky" : "breaking")
        }
        out.breakingNote = s(o["breakingNote"], 240)
        out.api = ((o["api"] as? [[String: Any]]) ?? []).prefix(10).compactMap { d in
            let sym = s(d["symbol"], 120); guard !sym.isEmpty else { return nil }
            let k = s(d["kind"], 12).lowercased()
            return ApiChange(symbol: sym, kind: ["added", "changed", "removed", "deprecated"].contains(k) ? k : "changed", before: s(d["before"], 200), after: s(d["after"], 200), note: s(d["note"], 200), file: facts.known(s(d["file"], 200)))
        }
        // Code excerpts: the agent picks where to look and what to say; the lines themselves come from the diff. A span that isn't in the diff is dropped.
        out.snippets = ((o["snippets"] as? [[String: Any]]) ?? []).prefix(5).compactMap { d in
            guard let file = facts.known(s(d["file"], 200)) else { return nil }
            let start = (d["start"] as? Int) ?? (d["start"] as? Double).map(Int.init) ?? 0
            let end = (d["end"] as? Int) ?? (d["end"] as? Double).map(Int.init) ?? start
            guard start > 0, end >= start else { return nil }
            if !facts.diffs.isEmpty, CodeExcerpt.lines(in: facts.diffs.first { $0.path == file }, start: start, end: min(end, start + 40)) == nil { return nil }
            let notes: [Note] = ((d["notes"] as? [[String: Any]]) ?? []).prefix(3).compactMap { n in
                let line = (n["line"] as? Int) ?? (n["line"] as? Double).map(Int.init) ?? 0
                let text = s(n["text"], 220); return line > 0 && !text.isEmpty ? Note(line: line, text: text) : nil
            }
            return Snippet(file: file, start: start, end: min(end, start + 40), title: s(d["title"], 90), why: s(d["why"], 260), notes: notes)
        }
        if let f = o["flow"] as? [String: Any] { out.flow = JSONText.graph(f) }
        out.rows = ((o["beforeAfter"] as? [[String: Any]]) ?? []).prefix(6).compactMap { r in
            let a = s(r["aspect"], 60), b = s(r["before"], 220), c = s(r["after"], 220)
            return a.isEmpty || (b.isEmpty && c.isEmpty) ? nil : Row(aspect: a, before: b, after: c)
        }
        if let m = o["mergeDanger"] as? [String: Any] {
            let d = s(m["door"], 20).lowercased()
            out.door = d.contains("one") ? "One-way" : d.contains("two") ? "Two-way" : ""
            out.doorWhy = s(m["why"], 300); out.blastRadius = s(m["blastRadius"], 40); out.ramifications = s(m["ramifications"], 300)
        }
        out.watch = ((o["watchFor"] as? [[String: Any]]) ?? []).prefix(6).compactMap { w in
            let t = s(w["title"], 90); guard !t.isEmpty else { return nil }
            let sev = s(w["severity"], 10).lowercased()
            return Watch(title: t, detail: s(w["detail"], 340), file: facts.known(s(w["file"], 200)), severity: ["high", "medium"].contains(sev) ? sev : "low")
        }
        out.order = ((o["readingOrder"] as? [[String: Any]]) ?? []).compactMap { r in
            guard let f = facts.known(s(r["file"], 200)) else { return nil }
            return Step(file: f, why: s(r["why"], 240))
        }.prefix(6).map { $0 }
        if out.headline.isEmpty && out.rows.isEmpty && out.watch.isEmpty && out.scenarios.isEmpty && out.problem.isEmpty { throw ParseError.empty }
        return out
    }
}

/// Pulls a JSON object out of an agent's answer, whether or not it is fenced or surrounded by talk.
enum JSONText {
    static func object(in text: String) -> [String: Any]? {
        guard let a = text.firstIndex(of: "{"), let b = text.lastIndex(of: "}"), a < b else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(text[a...b].utf8))) as? [String: Any]
    }

    static func graph(_ f: [String: Any]) -> ReportKit.Graph? {
        var seen = Set<String>()
        let nodes: [ReportKit.GraphNode] = ((f["nodes"] as? [[String: Any]]) ?? []).prefix(12).compactMap { n in
            guard let id = n["id"] as? String, let label = n["label"] as? String, !label.isEmpty, seen.insert(id).inserted else { return nil }
            let kind = ReportKit.GraphNode.Kind(rawValue: ((n["kind"] as? String) ?? "").lowercased()) ?? .existing
            let note = (n["note"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(40)) }
            return ReportKit.GraphNode(id: id, label: String(label.prefix(48)), kind: kind, note: note)
        }
        let links: [ReportKit.GraphLink] = ((f["edges"] as? [[String: Any]]) ?? []).prefix(24).compactMap { e in
            guard let a = e["from"] as? String, let b = e["to"] as? String, seen.contains(a), seen.contains(b), a != b else { return nil }
            return ReportKit.GraphLink(from: a, to: b, label: (e["label"] as? String).map { String($0.prefix(30)) })
        }
        return nodes.count >= 2 ? ReportKit.Graph(nodes: nodes, links: links) : nil
    }
}

public enum PRReportRenderer {
    typealias K = ReportKit
    static func e(_ s: String) -> String { K.esc(s) }

    public static func html(facts f: PRReportFacts, insights ins: PRInsights?) -> String {
        var h = "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">"
        h += "<title>#\(f.number) \(e(f.title))</title><style>\(K.css)</style></head><body>\(stackStrip(f))<div class=\"page\">"
        h += header(f, ins)
        if let ins { h += why(ins); h += behaviour(ins.scenarios); h += placement(ins); h += breakingAndApi(ins); h += code(ins.snippets, f) }
        h += changeMap(f)
        h += decision(f, ins)
        if let g = ins?.flow { h += "<section><h2>How the change fits together</h2><div class=\"sheet diagram\" style=\"padding:18px 18px 8px\">\(K.graphSVG(g))</div>\(K.legend)</section>" }
        if let rows = ins?.rows, !rows.isEmpty { h += beforeAfter(rows) }
        if let w = ins?.watch, !w.isEmpty { h += watchFor(w) }
        if let o = ins?.order, !o.isEmpty { h += readingOrder(o) }
        if !f.clashes.isEmpty { h += clashes(f) }
        let when = f.date.formatted(.dateTime.day().month(.abbreviated).year())
        h += "<footer>Made on \(e(when))\(f.model.map { " by \(e($0.replacingOccurrences(of: "cc.anthropic/", with: "")))" } ?? ""). The numbers come from GitHub and git; the explanations come from an agent that read the diff and the repository, and can be wrong.</footer>"
        return h + "</div></body></html>"
    }

    static func header(_ f: PRReportFacts, _ ins: PRInsights?) -> String {
        var h = "<header><h1 class=\"display\"><span class=\"num\">#\(f.number)</span> \(e(f.title))</h1><div class=\"meta\">"
        h += "<span class=\"branch\"><code>\(e(f.head))</code> into <code>\(e(f.base))</code></span>"
        h += "<span>\(e(f.author))</span>"
        h += "<span><span class=\"plus\">+\(f.additions)</span> <span class=\"minus\">−\(f.deletions)</span> \(K.squares(add: f.additions, del: f.deletions))</span>"
        h += "<span>\(f.files.count) file\(f.files.count == 1 ? "" : "s"), \(f.commits) commit\(f.commits == 1 ? "" : "s")</span>"
        if f.isDraft { h += "<span>Draft</span>" }
        h += "</div>"
        if let v = ins?.headline, !v.isEmpty { h += "<p class=\"verdict\">\(e(v))</p>" }
        if let p = ins?.purpose, !p.isEmpty, ins?.problem.isEmpty != false { h += "<p class=\"purpose\">\(e(p))</p>" }        // with a problem statement, the purpose is shown under it
        return h + "</header>"
    }

    // MARK: Motivation, behaviour, breaking changes, code

    static func why(_ ins: PRInsights) -> String {
        guard !ins.problem.isEmpty else { return "" }
        return "<section class=\"why\"><h2>Why this PR exists</h2><p class=\"problem\">\(e(ins.problem))</p>" + (ins.purpose.isEmpty ? "" : "<p class=\"why-now\">\(e(ins.purpose))</p>") + "</section>"
    }

    /// Up to four situations as small before-and-after panels: the steps a situation goes through, and how it ends.
    static func side(_ s: PRInsights.Side, _ label: String, _ cls: String, big: Bool) -> String {
        var h = "<div class=\"side \(cls)\(big ? " big" : "")\"><div class=\"lab\"><span class=\"badge\">\(label)</span>" + (s.rule.isEmpty ? "" : "<b>\(e(s.rule))</b>") + "</div><ol>"
        for x in s.steps {
            h += "<li class=\"\(x.tone)\"><span class=\"t\">\(e(x.text))</span>" + (x.value.isEmpty ? "" : "<code class=\"v\">\(e(x.value))</code>") + "</li>"
        }
        h += "</ol>"
        if !s.outcome.isEmpty { h += "<div class=\"out \(s.tone)\">\(e(s.outcome))</div>" }
        if !s.note.isEmpty { h += "<p class=\"note\">\(e(s.note))</p>" }
        return h + "</div>"
    }

    /// The first scenario is the headline of the PR and gets two large panels; the rest are smaller cards in a grid.
    static func behaviour(_ sc: [PRInsights.Scenario]) -> String {
        guard let hero = sc.first else { return "" }
        var h = "<section><h2>Behaviour, before and after</h2><p class=\"lede\">The situations this PR changes, each as it went before and as it goes now.</p>"
        h += "<article class=\"hero-scn\"><h3>\(e(hero.title))</h3>" + (hero.trigger.isEmpty ? "" : "<p class=\"trig\">\(e(hero.trigger))</p>")
        h += "<div class=\"panels\">\(side(hero.before, "Before", "was", big: true))\(side(hero.after, "After", "is", big: true))</div></article>"
        if sc.count > 1 {
            h += "<div class=\"scns\">" + sc.dropFirst().map { x in
                "<article class=\"scn\"><h3>\(e(x.title))</h3>" + (x.trigger.isEmpty ? "" : "<p class=\"trig\">\(e(x.trigger))</p>")
                + "<div class=\"pair\">\(side(x.before, "Before", "was", big: false))<div class=\"arrow\" aria-hidden=\"true\">→</div>\(side(x.after, "After", "is", big: false))</div></article>"
            }.joined() + "</div>"
        }
        return h + "</section>"
    }

    static func placement(_ ins: PRInsights) -> String {
        guard let p = ins.placement else { return "" }
        return "<section><div class=\"place\"><h3>\(e(p.title.isEmpty ? "Why it sits here" : p.title))</h3><p>\(e(p.body))</p></div></section>"
    }

    /// The stack this PR belongs to, as a strip of tabs at the top of the page.
    static func stackStrip(_ f: PRReportFacts) -> String {
        guard f.stack.count > 1, let pos = f.stackPosition else { return "" }
        let tabs = f.stack.map { p in
            "<span class=\"tab\(p.current ? " on" : "")\"\(p.current ? " aria-current=\"true\"" : "")><small>#\(p.number)</small>\(e(p.label))</span>"
        }.joined()
        return "<div class=\"stackbar\"><div class=\"who\"><small>\(e(f.stackName))</small><b>PR \(pos) of \(f.stack.count)</b></div><div class=\"tabs\">\(tabs)</div></div>"
    }

    static func breakingAndApi(_ ins: PRInsights) -> String {
        var h = "<section><h2>Breaking changes and API surface</h2><div class=\"two\">"
        h += "<div><h3 class=\"sub\">Breaking changes</h3>"
        if ins.breaking.isEmpty { h += "<div class=\"none\">None found.\(ins.breakingNote.isEmpty ? "" : " " + e(ins.breakingNote))</div>" }
        else {
            h += ins.breaking.map { b in
                "<div class=\"brk \(b.severity)\"><span class=\"tag\">\(b.severity == "risky" ? "Risky" : "Breaking")</span><h3>\(e(b.title))</h3>" + (b.detail.isEmpty ? "" : "<p>\(e(b.detail))</p>") + (b.who.isEmpty ? "" : "<p class=\"who\">Affects: \(e(b.who))</p>") + "</div>"
            }.joined()
        }
        h += "</div><div><h3 class=\"sub\">API surface</h3>"
        if ins.api.isEmpty { h += "<div class=\"none\">No change to the API surface.</div>" }
        else {
            h += "<table class=\"api\"><tbody>" + ins.api.map { a in
                "<tr><td><span class=\"kind \(a.kind)\">\(a.kind)</span></td><td><code>\(e(a.symbol))</code>"
                + (a.before.isEmpty ? "" : "<div class=\"sig old\"><span>was</span> <code>\(e(a.before))</code></div>") + (a.after.isEmpty ? "" : "<div class=\"sig new\"><span>now</span> <code>\(e(a.after))</code></div>")
                + (a.note.isEmpty ? "" : "<p>\(e(a.note))</p>") + "</td></tr>"
            }.joined() + "</tbody></table>"
        }
        return h + "</div></div></section>"
    }

    /// The core lines, as real diff lines with the agent's notes under the lines they are about.
    static func code(_ snippets: [PRInsights.Snippet], _ f: PRReportFacts) -> String {
        let blocks: [String] = snippets.compactMap { sn in
            guard let lines = CodeExcerpt.lines(in: f.diffs.first { $0.path == sn.file }, start: sn.start, end: sn.end) else { return nil }
            var notesAt: [Int: [String]] = [:]
            for n in sn.notes { if let at = CodeExcerpt.anchor(n.line, in: lines) { notesAt[at, default: []].append(n.text) } }
            var rows = ""
            for l in lines {
                let sign = l.kind == .add ? "+" : l.kind == .delete ? "−" : " "
                rows += "<div class=\"ln \(l.kind == .add ? "add" : l.kind == .delete ? "del" : "ctx")\"><span class=\"no\">\(l.kind == .delete ? "" : (l.number.map(String.init) ?? ""))</span><span class=\"sg\">\(sign)</span><code>\(e(l.text.isEmpty ? " " : l.text))</code></div>"
                if l.kind != .delete, let n = l.number, let ts = notesAt[n] {
                    rows += ts.map { "<div class=\"cm\"><span class=\"bub\">Note</span><p>\(e($0))</p></div>" }.joined()
                }
            }
            return "<figure class=\"snip\"><figcaption><div class=\"ttl\">\(e(sn.title.isEmpty ? (sn.file as NSString).lastPathComponent : sn.title))</div><div class=\"path\">\(e(sn.file)):\(sn.start)\(sn.end > sn.start ? "–\(sn.end)" : "")</div>"
                + (sn.why.isEmpty ? "" : "<p>\(e(sn.why))</p>") + "</figcaption><div class=\"codebox\">\(rows)</div></figure>"
        }
        guard !blocks.isEmpty else { return "" }
        return "<section><h2>The core of the change</h2><p class=\"lede\">The lines that carry it, taken from the diff, with notes on what to understand about them. Not the whole diff.</p><div class=\"snips\">\(blocks.joined())</div></section>"
    }

    // MARK: The change map

    static func tileColor(_ file: PRReportFacts.File) -> (fill: String, text: String) {
        if file.category == .generated { return ("#E4E8EF", "#7C879B") }
        if file.category == .tests { return ("#BFDDD3", "#0B4A3D") }
        if file.score >= 75 { return ("#D9715A", "#3A0F08") }
        if file.score >= 45 { return ("#E8C77F", "#4A3207") }
        return ("#C9D4E6", "#1D2B45")
    }

    static func changeMap(_ f: PRReportFacts) -> String {
        guard !f.files.isEmpty else { return "" }
        let W = 960.0, H = 380.0
        let floor = Double(max(1, f.files.reduce(0) { $0 + $1.churn })) * 0.004
        let groups = Dictionary(grouping: f.files, by: { PRReportFacts.area($0.path) })
        let groupBoxes = K.squarify(groups.map { K.Item(id: $0.key, value: $0.value.reduce(0) { $0 + max(Double($1.churn), floor) }) }, in: K.Box(x: 0, y: 0, w: W, h: H))
        var svg = "<svg viewBox=\"0 0 \(Int(W)) \(Int(H))\" width=\"100%\" role=\"img\" aria-label=\"Changed files sized by lines changed\">"
        svg += "<defs><pattern id=\"hatch\" width=\"6\" height=\"6\" patternUnits=\"userSpaceOnUse\" patternTransform=\"rotate(45)\"><rect width=\"6\" height=\"6\" fill=\"#E4E8EF\"/><line x1=\"0\" y1=\"0\" x2=\"0\" y2=\"6\" stroke=\"#D2D8E2\" stroke-width=\"2\"/></pattern></defs>"
        for (area, box) in groupBoxes.sorted(by: { $0.key < $1.key }) {
            svg += "<rect x=\"\(K.r(box.x + 1))\" y=\"\(K.r(box.y + 1))\" width=\"\(K.r(max(box.w - 2, 0)))\" height=\"\(K.r(max(box.h - 2, 0)))\" rx=\"4\" fill=\"#fff\" stroke=\"#D5DBE5\"/>"
            let labelH = box.h > 60 && box.w > 90 ? 20.0 : 0
            if labelH > 0 {
                svg += "<text x=\"\(K.r(box.x + 9))\" y=\"\(K.r(box.y + 15))\" font-size=\"11.5\" font-weight=\"600\" fill=\"#566074\">\(e(K.shorten(area, Int(box.w / 6.6))))</text>"
            }
            let inner = K.Box(x: box.x + 4, y: box.y + 4 + labelH, w: box.w - 8, h: box.h - 8 - labelH)
            let items = (groups[area] ?? []).map { K.Item(id: $0.path, value: max(Double($0.churn), floor)) }
            let tiles = K.squarify(items, in: inner)
            for file in groups[area] ?? [] {
                guard let t = tiles[file.path] else { continue }
                let c = tileColor(file)
                let fill = file.category == .generated ? "url(#hatch)" : c.fill
                svg += "<rect x=\"\(K.r(t.x + 1))\" y=\"\(K.r(t.y + 1))\" width=\"\(K.r(max(t.w - 2, 0)))\" height=\"\(K.r(max(t.h - 2, 0)))\" rx=\"3\" fill=\"\(fill)\"><title>\(e(file.path)): +\(file.additions) −\(file.deletions)</title></rect>"
                if t.w > 64 && t.h > 26 {
                    let name = (file.path as NSString).lastPathComponent
                    svg += "<text x=\"\(K.r(t.x + 8))\" y=\"\(K.r(t.y + 18))\" font-size=\"12\" font-weight=\"600\" fill=\"\(c.text)\">\(e(K.shorten(name, Int((t.w - 14) / 6.8))))</text>"
                    if t.h > 42 { svg += "<text x=\"\(K.r(t.x + 8))\" y=\"\(K.r(t.y + 33))\" font-size=\"11\" fill=\"\(c.text)\" opacity=\".75\">+\(file.additions) −\(file.deletions)</text>" }
                }
            }
        }
        svg += "</svg>"
        let legend = "<div class=\"legend\"><span><i style=\"background:#D9715A\"></i>Higher risk files</span><span><i style=\"background:#E8C77F\"></i>Medium</span><span><i style=\"background:#C9D4E6\"></i>Lower</span><span><i style=\"background:#BFDDD3\"></i>Tests</span><span><i style=\"background:#E4E8EF\"></i>Generated</span></div>"
        let notes = f.findings.map { e($0) }.joined(separator: " ")
        return "<section><h2>Where the change lives</h2><p class=\"lede\">Each tile is a file, sized by lines changed and grouped by folder. \(notes)</p><div class=\"sheet map\">\(svg)</div>\(legend)</section>"
    }

    // MARK: Risk, merge danger, status

    static func decision(_ f: PRReportFacts, _ ins: PRInsights?) -> String {
        var h = "<section><div class=\"decision\">"
        // Risk
        h += "<div>"
        if let r = f.risk {
            h += "<div class=\"tier \(r.tier.title.lowercased())\">\(e(r.tier.title)) risk</div><div class=\"muted small\">Score \(r.score) from file signals"
            // A rule can hold the tier above what the score alone says; say so, or the two look contradictory.
            let byScore: RiskTier = r.score >= 55 ? .high : r.score >= 25 ? .medium : .low
            if r.tier > byScore, let why = r.floors.first { h += ". A rule raises it: \(e(K.shorten(why, 64)))" }
            h += "</div><div class=\"bars\">"
            let top = r.signals.filter { $0.points != 0 }.prefix(4)
            let mx = Double(max(top.map { abs($0.points) }.max() ?? 1, 10))
            for s in top {
                let color = s.points > 0 ? (s.points >= 20 ? "var(--del)" : "var(--mod)") : "var(--add)"
                h += "<div class=\"bar\"><div><span class=\"t\">\(e(s.title))</span><span class=\"d\">\(e(K.shorten(s.detail, 64)))</span><span class=\"track\"><b style=\"width:\(Int(Double(abs(s.points)) / mx * 100))%;background:\(color)\"></b></span></div><span class=\"v\">\(s.points > 0 ? "+" : "−")\(abs(s.points))</span></div>"
            }
            h += "</div>"
        } else { h += "<div class=\"tier\">Not scored</div><div class=\"muted small\">The files haven't been read yet.</div>" }
        h += "</div>"
        // Merge danger
        h += "<div><div class=\"door\">\(e(ins?.door.isEmpty == false ? "\(ins!.door) door" : "Merge danger"))</div>"
        if let w = ins?.doorWhy, !w.isEmpty { h += "<p class=\"small muted\">\(e(w))</p>" }
        h += "<dl class=\"kv\">"
        if let b = ins?.blastRadius, !b.isEmpty { h += "<dt>Blast radius</dt><dd>\(e(b))</dd>" }
        if let m = ins?.ramifications, !m.isEmpty { h += "<dt>After merging</dt><dd>\(e(m))</dd>" }
        h += "</dl></div>"
        // Status
        h += "<div><div class=\"door\">Status</div><dl class=\"kv\">"
        h += "<dt>Checks</dt><dd>\(e(f.checks ?? "Unknown"))</dd><dt>Review</dt><dd>\(e(f.isDraft ? "Draft" : f.review ?? "Unknown"))</dd>"
        if let r = f.risk, !r.floors.isEmpty { h += "<dt>Needs a person</dt><dd>\(r.floors.prefix(3).map { e(K.shorten($0, 70)) }.joined(separator: "<br>"))</dd>" }
        else { h += "<dt>Needs a person</dt><dd>No rule requires one.</dd>" }
        return h + "</dl></div></div></section>"
    }

    // MARK: Prose sections

    static func beforeAfter(_ rows: [PRInsights.Row]) -> String {
        "<section><h2>Before and after</h2><table><thead><tr><th></th><th>Before</th><th>After</th></tr></thead><tbody>"
        + rows.map { "<tr><td>\(e($0.aspect))</td><td>\(e($0.before))</td><td class=\"after\">\(e($0.after))</td></tr>" }.joined() + "</tbody></table></section>"
    }

    static func watchFor(_ w: [PRInsights.Watch]) -> String {
        "<section><h2>What to check</h2><ul class=\"check\">" + w.map { x in
            "<li><span class=\"sev \(x.severity)\"></span><div><h3>\(e(x.title))</h3>\(x.detail.isEmpty ? "" : "<p>\(e(x.detail))</p>")\(x.file.map { "<span class=\"path\">\(e($0))</span>" } ?? "")</div></li>"
        }.joined() + "</ul></section>"
    }

    static func readingOrder(_ o: [PRInsights.Step]) -> String {
        "<section><h2>Read in this order</h2><ol class=\"steps\">" + o.map { "<li><span class=\"path\">\(e($0.file))</span>\($0.why.isEmpty ? "" : "<p>\(e($0.why))</p>")</li>" }.joined() + "</ol></section>"
    }

    static func clashes(_ f: PRReportFacts) -> String {
        "<section><h2>Other open PRs that change the same files</h2><ul class=\"clash\">" + f.clashes.prefix(6).map { c in
            "<li><h3>#\(c.number) \(e(c.title))</h3><span class=\"path\">\(c.files.prefix(3).map { e($0) }.joined(separator: ", "))\(c.files.count > 3 ? " and \(c.files.count - 3) more" : "")</span></li>"
        }.joined() + "</ul></section>"
    }
}
