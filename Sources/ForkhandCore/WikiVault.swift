import Foundation

// The wiki is kept as an Obsidian vault: a folder of Markdown notes that Obsidian opens as it is, and that an agent can read with nothing but
// a file tool. It follows the conventions of a hand-kept vault: a numbered folder per section (`10 - Core Architecture`), numbered notes
// inside it so the order is the reading order, YAML properties at the top of each note, `[[wikilinks]]` between notes, and a README that
// indexes the lot. The vault is the source of truth: the app writes it after a build and draws its Wiki page from what is in it, so a note
// edited or added in Obsidian shows up here.

public enum WikiVault {
    public struct File: Sendable, Equatable {
        public var path: String            // relative to the vault, with forward slashes
        public var text: String
        public init(path: String, text: String) { self.path = path; self.text = text }
    }

    public static let indexName = "README.md"
    static let relatedHeading = "## Related pages"

    // MARK: Names

    /// A title made safe as a file or folder name: no characters a file system or a wikilink trips on.
    public static func safe(_ title: String) -> String {
        var s = title
        for bad in ["/", "\\", ":", "|", "#", "^", "[", "]", "*", "?", "\"", "<", ">"] { s = s.replacingOccurrences(of: bad, with: bad == "/" || bad == ":" ? " - " : "") }
        s = s.replacingOccurrences(of: "\n", with: " ")
        while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return s.isEmpty ? "Untitled" : String(s.prefix(90))
    }

    public static func numbered(_ n: Int, _ title: String) -> String { String(format: "%02d", min(max(n, 0), 99)) + " - " + safe(title) }

    /// "10 - Core Architecture" → "Core Architecture". A name with no number is returned as it is.
    public static func unnumbered(_ name: String) -> String {
        let digits = name.prefix { $0.isNumber }
        guard !digits.isEmpty, digits.count <= 3 else { return name }
        let rest = name.dropFirst(digits.count)
        for sep in [" - ", " – ", ". ", "-", "_", " "] where rest.hasPrefix(sep) { return String(rest.dropFirst(sep.count)) }
        return name
    }

    /// Where each page lives, in order: sections become numbered folders in the order they first appear, pages numbered notes inside them.
    public static func paths(for pages: [WikiPage]) -> [String] {
        var sections = [String]()
        for p in pages where !p.group.isEmpty && !sections.contains(p.group) { sections.append(p.group) }
        // Folders are numbered in tens, as a hand-kept vault does, so one can be slotted in between later.
        let step = sections.count > 9 ? max(1, 99 / max(sections.count, 1)) : 10
        var counters = [String: Int]()
        return pages.map { p in
            let n = counters[p.group, default: 0]; counters[p.group] = n + 1
            let note = numbered(n, p.title) + ".md"
            guard let i = sections.firstIndex(of: p.group) else { return note }
            return numbered(i * step, p.group) + "/" + note
        }
    }

    // MARK: Properties

    static func quote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: " ") + "\"" }

    /// Reads the simple YAML this vault writes: `key: value`, quoted strings, and lists as `  - item` lines or `[a, b]`.
    public static func split(_ text: String) -> (props: [String: String], lists: [String: [String]], body: String) {
        let t = text.replacingOccurrences(of: "\r\n", with: "\n")
        guard t.hasPrefix("---\n"), let end = t.range(of: "\n---", range: t.index(t.startIndex, offsetBy: 4)..<t.endIndex) else { return ([:], [:], text) }
        var props = [String: String](), lists = [String: [String]](), current: String?
        func unquote(_ v: String) -> String {
            var s = v.trimmingCharacters(in: .whitespaces)
            if s.count >= 2, s.hasPrefix("\""), s.hasSuffix("\"") { s = String(s.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\") }
            else if s.count >= 2, s.hasPrefix("'"), s.hasSuffix("'") { s = String(s.dropFirst().dropLast()) }
            return s
        }
        for line in t[t.index(t.startIndex, offsetBy: 4)..<end.lowerBound].split(separator: "\n", omittingEmptySubsequences: true).map(String.init) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("- "), let key = current { lists[key, default: []].append(unquote(String(trimmed.dropFirst(2)))); continue }
            guard let colon = line.firstIndex(of: ":"), !line.hasPrefix(" ") else { continue }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces), value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            current = key
            if value.isEmpty { continue }
            if value.hasPrefix("["), value.hasSuffix("]") { lists[key] = value.dropFirst().dropLast().split(separator: ",").map { unquote(String($0)) }.filter { !$0.isEmpty } }
            else { props[key] = unquote(value) }
        }
        var body = String(t[end.upperBound...])
        if body.hasPrefix("\n") { body.removeFirst() }
        return (props, lists, body)
    }

    // MARK: Citations

    static let cite = try! NSRegularExpression(pattern: #"\[([^\[\]\s()]+(?::\d+(?:-\d+)?)?)\]\(\)"#)
    static let linked = try! NSRegularExpression(pattern: #"\[([^\[\]\s()]+(?::\d+(?:-\d+)?)?)\]\((https?://[^)\s]+)\)"#)

    /// In the vault a citation is a real link to the lines on the web, so it can be followed from Obsidian. `[a/b.rs:3-9]()` becomes
    /// `[a/b.rs:3-9](https://…/a/b.rs#L3-L9)`. Without a web address for the repository it is left as it is.
    public static func linkCitations(_ markdown: String, base: String?) -> String {
        guard let base, !base.isEmpty else { return markdown }
        let ns = markdown as NSString
        var out = markdown
        for m in cite.matches(in: markdown, range: NSRange(location: 0, length: ns.length)).reversed() {
            let label = ns.substring(with: m.range(at: 1))
            let parts = label.split(separator: ":", maxSplits: 1).map(String.init)
            guard let path = parts.first, path.contains(".") || path.contains("/") else { continue }
            var url = base + path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!
            if parts.count == 2 { let r = parts[1].split(separator: "-"); url += "#L" + r[0] + (r.count == 2 ? "-L" + r[1] : "") }
            out = (out as NSString).replacingCharacters(in: m.range, with: "[\(label)](\(url))")
        }
        return out
    }

    /// The reverse: links that point into the repository's own files on the web go back to the empty form the app checks and draws as chips.
    public static func unlinkCitations(_ markdown: String, base: String?) -> String {
        guard let base, !base.isEmpty else { return markdown }
        let ns = markdown as NSString
        var out = markdown
        for m in linked.matches(in: markdown, range: NSRange(location: 0, length: ns.length)).reversed() where ns.substring(with: m.range(at: 2)).hasPrefix(base) {
            out = (out as NSString).replacingCharacters(in: m.range, with: "[\(ns.substring(with: m.range(at: 1)))]()")
        }
        return out
    }

    // MARK: Writing

    /// The vault's files for these pages: one note each, and the index.
    public static func files(pages: [WikiPage], repo: String, model: String?, date: Date = .now) -> [File] {
        let paths = paths(for: pages)
        let link = Dictionary(zip(pages.map(\.title), paths.map { String($0.dropLast(3)) }), uniquingKeysWith: { a, _ in a })
        let day = ISO8601DateFormatter.string(from: date, timeZone: .current, formatOptions: [.withFullDate])
        var out = [File]()
        for (i, p) in pages.enumerated() {
            var head = ["---", "title: " + quote(p.title)]
            if let k = p.kind { head.append("kind: " + k) }
            if let v = p.importance { head.append("importance: " + v) }
            let about = p.about ?? p.summary
            if !about.isEmpty { head.append("about: " + quote(about)) }
            head.append("order: \(i)")
            head.append("tags: [" + (["wiki"] + [p.kind].compactMap { $0 }).joined(separator: ", ") + "]")
            if let b = p.sourceBase { head.append("source_base: " + quote(b)) }
            if !p.files.isEmpty { head.append("files:"); head += p.files.prefix(40).map { "  - " + quote($0.path) } }
            head += ["generated: true", "updated: " + day, "---", ""]
            var body = linkCitations(p.body, base: p.sourceBase)
            if !body.hasPrefix("# ") { body = "# \(p.title)\n\n" + body }
            let related = p.related.compactMap { t in link[t].map { "- [[\($0)|\(t)]]" } }
            if !related.isEmpty { body += "\n\n\(relatedHeading)\n\n" + related.joined(separator: "\n") }
            out.append(File(path: paths[i], text: head.joined(separator: "\n") + body.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"))
        }
        // The index: every section and its notes, as links, the way a vault's front page lists its topics.
        var index = ["---", "title: " + quote("\(repo) wiki"), "tags: [wiki, index]", "generated: true", "index: true", "updated: " + day, "---", "", "# \(repo) wiki", "",
                     "Written from the code\(model.map { " by \($0.replacingOccurrences(of: "cc.anthropic/", with: ""))" } ?? "") on \(day). Open this folder in Obsidian as a vault, or read the notes as plain Markdown.", ""]
        var last: String? = "\u{0}"
        for (i, p) in pages.enumerated() {
            if p.group != last { index += ["", p.group.isEmpty ? "## Start here" : "## \(p.group)", ""]; last = p.group }
            let about = p.about ?? p.summary
            index.append("- [[\(paths[i].dropLast(3))|\(p.title)]]" + (about.isEmpty ? "" : ": \(about)"))
        }
        out.append(File(path: indexName, text: index.joined(separator: "\n") + "\n"))
        return out
    }

    // MARK: Reading

    /// The pages in a vault, in path order, which is the order the numbers give. Notes someone added by hand are pages too.
    public static func pages(from files: [File]) -> [WikiPage] {
        func key(_ path: String) -> [String] { path.lowercased().split(separator: "/").map(String.init) }
        let notes = files.filter { $0.path.hasSuffix(".md") && !$0.path.split(separator: "/").contains { $0.hasPrefix(".") } }
            .sorted { key($0.path).lexicographicallyPrecedes(key($1.path)) }
        var out = [WikiPage]()
        for f in notes {
            let (props, lists, raw) = split(f.text)
            if props["index"] == "true" || (f.path == indexName && props["generated"] == "true") { continue }
            let parts = f.path.split(separator: "/").map(String.init)
            let name = String(parts.last!.dropLast(3))
            let folder = parts.dropLast().map(unnumbered).joined(separator: " / ")
            var body = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            var title = props["title"] ?? unnumbered(name)
            // The note's own first heading is its title when the properties don't give one, and isn't shown twice.
            if body.hasPrefix("# ") {
                let first = String(body.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)[0].dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if props["title"] == nil { title = first }
            }
            var related = [String]()
            if let r = body.range(of: "\n" + relatedHeading, options: .backwards) {
                let tail = body[r.upperBound...]
                if !tail.contains("\n## ") {
                    for line in tail.split(separator: "\n") {
                        guard let a = line.range(of: "[["), let b = line.range(of: "]]", range: a.upperBound..<line.endIndex) else { continue }
                        let inner = String(line[a.upperBound..<b.lowerBound])
                        related.append(inner.split(separator: "|", maxSplits: 1).last.map(String.init).map { unnumbered(($0.split(separator: "/").last.map(String.init)) ?? $0) } ?? inner)
                    }
                    body = String(body[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            var page = WikiPage(group: folder, title: title)
            let base = props["source_base"]
            page.markdown = wikilinksToText(unlinkCitations(body, base: base))
            page.about = props["about"]; page.summary = props["about"] ?? ""
            page.kind = props["kind"]; page.importance = props["importance"]; page.sourceBase = base
            page.files = (lists["files"] ?? []).map { WikiPage.File(path: $0, role: "") }
            page.related = related
            page.sources = sources(in: page.markdown ?? "")
            out.append(page)
        }
        return out
    }

    /// The citations a note carries. They were checked against the repository when the note was written, so here they are only read.
    static func sources(in markdown: String) -> [WikiPage.Source] {
        let ns = markdown as NSString
        var out = [WikiPage.Source](), seen = Set<String>()
        for m in cite.matches(in: markdown, range: NSRange(location: 0, length: ns.length)) {
            let parts = ns.substring(with: m.range(at: 1)).split(separator: ":", maxSplits: 1).map(String.init)
            guard let path = parts.first, path.contains(".") || path.contains("/") else { continue }
            let lines = parts.count == 2 ? parts[1].split(separator: "-").compactMap { Int($0) } : []
            let src = WikiPage.Source(path: path, start: lines.first, end: lines.count == 2 ? lines[1] : nil)
            if seen.insert("\(src.path):\(src.start ?? 0)-\(src.end ?? 0)").inserted { out.append(src) }
        }
        return out
    }

    /// `[[folder/01 - Note|Shown]]` reads as "Shown" outside Obsidian, and `[[Note]]` as "Note".
    static func wikilinksToText(_ s: String) -> String {
        guard s.contains("[[") else { return s }
        var out = "", rest = Substring(s)
        while let a = rest.range(of: "[["), let b = rest.range(of: "]]", range: a.upperBound..<rest.endIndex) {
            out += rest[..<a.lowerBound]
            let inner = String(rest[a.upperBound..<b.lowerBound])
            let shown = inner.split(separator: "|", maxSplits: 1).map(String.init)
            out += shown.count == 2 ? shown[1] : unnumbered(inner.split(separator: "/").last.map(String.init) ?? inner)
            rest = rest[b.upperBound...]
        }
        return out + rest
    }

    // MARK: Disk

    public static func read(_ dir: URL) -> [File] {
        guard let walk = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        let root = dir.standardizedFileURL.path
        var out = [File]()
        for case let url as URL in walk where url.pathExtension == "md" {
            let full = url.standardizedFileURL.path
            guard full.hasPrefix(root + "/"), let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            out.append(File(path: String(full.dropFirst(root.count + 1)), text: text))
        }
        return out
    }

    /// Writes the vault. Notes this app generated before and no longer has are removed, so a renamed page doesn't linger; notes without the
    /// `generated: true` property are someone's own and are never touched.
    public static func write(_ files: [File], to dir: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let keep = Set(files.map(\.path))
        for old in read(dir) where !keep.contains(old.path) && split(old.text).props["generated"] == "true" {
            try? fm.removeItem(at: dir.appendingPathComponent(old.path))
        }
        for f in files {
            let url = dir.appendingPathComponent(f.path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try f.text.write(to: url, atomically: true, encoding: .utf8)
        }
        // Folders left with nothing in them go too.
        if let walk = fm.enumerator(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            let dirs = walk.compactMap { $0 as? URL }.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            for d in dirs.sorted(by: { $0.path.count > $1.path.count }) where ((try? fm.contentsOfDirectory(atPath: d.path)) ?? ["x"]).isEmpty { try? fm.removeItem(at: d) }
        }
    }
}
