import Foundation

/// The "Improve codebase architecture" report: candidates for deepening shallow modules, each with a before and after diagram.
public struct ArchitectureInsights: Sendable {
    public struct Candidate: Sendable {
        public let title: String, strength: String, category: String
        public let files: [String]
        public let problem: String, solution: String, adr: String
        public let wins: [String]
        public let before: ReportKit.Graph?, after: ReportKit.Graph?
    }
    public var summary = ""
    public var candidates: [Candidate] = []
    public var topTitle = "", topWhy = ""

    public static func parse(_ text: String) throws -> ArchitectureInsights {
        guard let o = JSONText.object(in: text) else { throw PRInsights.ParseError.noJSON }
        func s(_ v: Any?, _ n: Int) -> String { String(((v as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(n)) }
        var out = ArchitectureInsights()
        out.summary = s(o["summary"], 320)
        out.candidates = ((o["candidates"] as? [[String: Any]]) ?? []).prefix(6).compactMap { c in
            let title = s(c["title"], 90); guard !title.isEmpty else { return nil }
            let st = s(c["strength"], 20).lowercased()
            return Candidate(title: title, strength: st.contains("strong") ? "strong" : st.contains("worth") ? "worth" : "speculative",
                             category: s(c["category"], 30),
                             files: ((c["files"] as? [String]) ?? []).prefix(8).map { String($0.prefix(160)) },
                             problem: s(c["problem"], 360), solution: s(c["solution"], 360), adr: s(c["adr"], 240),
                             wins: ((c["wins"] as? [String]) ?? []).prefix(5).map { String($0.prefix(48)) },
                             before: (c["before"] as? [String: Any]).flatMap(JSONText.graph), after: (c["after"] as? [String: Any]).flatMap(JSONText.graph))
        }
        if let t = o["top"] as? [String: Any] { out.topTitle = s(t["title"], 90); out.topWhy = s(t["why"], 400) }
        if out.candidates.isEmpty { throw PRInsights.ParseError.empty }
        return out
    }
}

public enum ArchitectureReportRenderer {
    typealias K = ReportKit
    static func e(_ s: String) -> String { K.esc(s) }

    public static func html(repo: String, insights i: ArchitectureInsights, model: String?, date: Date = .now) -> String {
        var h = "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><title>Architecture review of \(e(repo))</title><style>\(K.css)</style></head><body><div class=\"page\">"
        h += "<header><h1 class=\"display\">Where \(e(repo)) can get deeper</h1>"
        if !i.summary.isEmpty { h += "<p class=\"verdict\">\(e(i.summary))</p>" }
        h += "<div class=\"meta\"><span>\(i.candidates.count) candidate\(i.candidates.count == 1 ? "" : "s")</span><span>\(e(date.formatted(.dateTime.day().month(.abbreviated).year())))</span></div></header>"
        h += "<section style=\"margin-top:40px\">"
        for (n, c) in i.candidates.enumerated() {
            let label = c.strength == "strong" ? "Strong" : c.strength == "worth" ? "Worth exploring" : "Speculative"
            h += "<article class=\"cand\"><h3 class=\"display\">\(e(c.title))</h3><div><span class=\"tag \(c.strength == "speculative" ? "spec" : c.strength)\">\(label)</span>"
            if !c.category.isEmpty { h += "<span class=\"tag\">\(e(c.category))</span>" }
            h += "</div>"
            if !c.files.isEmpty { h += "<p class=\"small muted\" style=\"margin-top:14px\">" + c.files.map { "<code>\(e($0))</code>" }.joined(separator: "<br>") + "</p>" }
            h += "<div class=\"cards2\" style=\"margin-top:18px\"><p><strong>The problem.</strong> \(e(c.problem))</p><p><strong>The change.</strong> \(e(c.solution))</p></div>"
            if c.before != nil || c.after != nil {
                h += "<div class=\"diagram\">"
                if let b = c.before { h += "<h4>Today</h4><div class=\"sheet\" style=\"padding:14px 14px 6px\">\(K.graphSVG(b))</div>" }
                if let a = c.after { h += "<h4>After</h4><div class=\"sheet\" style=\"padding:14px 14px 6px\">\(K.graphSVG(a))</div>" }
                h += K.legend + "</div>"
            }
            if !c.wins.isEmpty { h += "<ul class=\"wins\">" + c.wins.map { "<li>\(e($0))</li>" }.joined() + "</ul>" }
            if !c.adr.isEmpty { h += "<p class=\"small muted\" style=\"margin-top:14px;padding-left:14px;border-left:3px solid var(--mod)\">\(e(c.adr))</p>" }
            h += "</article>"
            _ = n
        }
        h += "</section>"
        if !i.topTitle.isEmpty { h += "<section><h2>Where to start</h2><h3 style=\"font-size:19px\">\(e(i.topTitle))</h3><p style=\"margin-top:6px\">\(e(i.topWhy))</p></section>" }
        h += "<footer>Made by \(e((model ?? "an agent").replacingOccurrences(of: "cc.anthropic/", with: ""))) from recent history and the code. It can be wrong: check each candidate against the code before acting.</footer></div></body></html>"
        return h
    }
}
