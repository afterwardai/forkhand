import Foundation

/// The block structure of GitHub-flavoured Markdown, as far as a pull request description or an agent's reply needs it: headings to six
/// levels, nested bullets, numbered and task lists, quotes, rules, tables, code, and Mermaid diagrams. Inline formatting is left in the text.
public struct MarkdownBlock: Identifiable, Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        case heading(Int)
        case bullet(level: Int)
        case numbered(level: Int, number: String)
        case task(level: Int, done: Bool)
        case quote
        case rule
        case code(language: String)
        case mermaid
        case table(header: [String], rows: [[String]])
        case para
    }
    public let id: Int
    public let kind: Kind
    public let text: String
}

public enum MarkdownBlocks {
    public static func parse(_ text: String) -> [MarkdownBlock] {
        var out = [MarkdownBlock]()
        func add(_ kind: MarkdownBlock.Kind, _ text: String = "") { out.append(MarkdownBlock(id: out.count, kind: kind, text: text)) }
        var para = [String]()
        func flush() { if !para.isEmpty { add(.para, para.joined(separator: " ")); para = [] } }

        // Comments are instructions to whoever fills in a template, not content.
        let lines = strip(text).replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var i = 0
        while i < lines.count {
            let raw = lines[i], t = raw.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") || t.hasPrefix("~~~") {
                flush()
                let fence = String(t.prefix(3)), lang = t.dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased()
                var body = [String](); i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) { body.append(lines[i]); i += 1 }
                i += 1
                add(lang == "mermaid" ? .mermaid : .code(language: lang), body.joined(separator: "\n"))
                continue
            }
            if t.isEmpty { flush(); i += 1; continue }
            if let h = heading(t) { flush(); add(.heading(h.level), h.text); i += 1; continue }
            if isRule(t) { flush(); add(.rule); i += 1; continue }
            if t.hasPrefix(">") {
                flush()
                var body = [String]()
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    body.append(String(lines[i].trimmingCharacters(in: .whitespaces).dropFirst()).trimmingCharacters(in: .whitespaces)); i += 1
                }
                add(.quote, body.joined(separator: " "))
                continue
            }
            if t.hasPrefix("|"), i + 1 < lines.count, isDivider(lines[i + 1]) {
                flush()
                let header = cells(t); i += 2
                var rows = [[String]]()
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") { rows.append(cells(lines[i])); i += 1 }
                add(.table(header: header, rows: rows))
                continue
            }
            if let item = listItem(raw) { flush(); add(item.kind, item.text); i += 1; continue }
            // A line indented under a list item carries that item on.
            if para.isEmpty, raw.hasPrefix("  "), let last = out.last, isList(last.kind) {
                out[out.count - 1] = MarkdownBlock(id: last.id, kind: last.kind, text: last.text + " " + t); i += 1; continue
            }
            para.append(t); i += 1
        }
        flush()
        return out
    }

    static func strip(_ s: String) -> String {
        var out = s
        while let a = out.range(of: "<!--"), let b = out.range(of: "-->", range: a.upperBound..<out.endIndex) { out.removeSubrange(a.lowerBound..<b.upperBound) }
        return out
    }

    static func heading(_ t: String) -> (level: Int, text: String)? {
        let hashes = t.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), t.dropFirst(hashes).first == " " else { return nil }
        var text = t.dropFirst(hashes).trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("#") { text.removeLast() }            // "## Title ##"
        return (hashes, text.trimmingCharacters(in: .whitespaces))
    }

    static func isRule(_ t: String) -> Bool {
        let c = t.filter { $0 != " " }
        return c.count >= 3 && (c.allSatisfy { $0 == "-" } || c.allSatisfy { $0 == "*" } || c.allSatisfy { $0 == "_" })
    }

    static func isDivider(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("|") && t.contains("-") && t.allSatisfy { "|-: ".contains($0) }
    }

    static func cells(_ line: String) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") { t.removeLast() }
        return t.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    static func isList(_ k: MarkdownBlock.Kind) -> Bool {
        switch k { case .bullet, .numbered, .task: true; default: false }
    }

    /// "- x", "* x", "+ x", "1. x", "- [ ] x". Two spaces of indent is one level.
    static func listItem(_ raw: String) -> (kind: MarkdownBlock.Kind, text: String)? {
        let indent = raw.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) }
        let level = indent / 2
        let t = raw.trimmingCharacters(in: .whitespaces)
        for mark in ["- ", "* ", "+ "] where t.hasPrefix(mark) {
            let rest = String(t.dropFirst(2))
            for (box, done) in [("[ ] ", false), ("[x] ", true), ("[X] ", true)] where rest.hasPrefix(box) { return (.task(level: level, done: done), String(rest.dropFirst(4))) }
            return (.bullet(level: level), rest)
        }
        let digits = t.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count <= 3 {
            let after = t.dropFirst(digits.count)
            if after.hasPrefix(". ") || after.hasPrefix(") ") { return (.numbered(level: level, number: String(digits)), String(after.dropFirst(2))) }
        }
        return nil
    }
}
