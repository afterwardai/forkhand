import Foundation

// The wiki is built the way deepwiki-open builds one: first decide the structure (sections and pages, each with the files it must be written from),
// then write every page as Markdown that cites its sources by file and line, with diagrams and tables, then check each citation against the
// repository. Where deepwiki retrieves code through an embedding index, our agents read and search the checkout directly, which needs no index.

public struct WikiStructure: Sendable, Equatable {
    public struct Page: Sendable, Equatable, Identifiable {
        public var id: String
        public var title: String
        public var about: String
        public var importance: String          // high, medium or low
        public var files: [String]
        public var related: [String]           // page ids
        public var section: String             // section title, "" for none
    }
    public var title = ""
    public var description = ""
    public var sections: [String] = []         // section titles, in order
    public var pages: [Page] = []

    /// Reads the planner's answer. Pages with no title are dropped, ids are made unique, and nothing else is trusted yet: files are checked later.
    public static func parse(_ text: String) throws -> WikiStructure {
        guard let o = JSONText.object(in: text), let raw = o["pages"] as? [[String: Any]] else { throw AgentScanError.badOutput("the wiki structure wasn't valid JSON") }
        func s(_ v: Any?, _ n: Int) -> String { String(((v as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(n)) }
        var out = WikiStructure()
        out.title = s(o["title"], 120); out.description = s(o["description"], 400)
        var sectionOf = [String: String]()
        for sec in (o["sections"] as? [[String: Any]]) ?? [] {
            let t = s(sec["title"], 60); guard !t.isEmpty else { continue }
            if !out.sections.contains(t) { out.sections.append(t) }
            for id in (sec["pages"] as? [String]) ?? [] { sectionOf[id] = t }
        }
        var seen = Set<String>()
        for (i, p) in raw.prefix(40).enumerated() {
            let title = s(p["title"], 90); guard !title.isEmpty else { continue }
            var id = s(p["id"], 40); if id.isEmpty { id = "page-\(i + 1)" }
            guard seen.insert(id).inserted else { continue }
            let imp = s(p["importance"], 10).lowercased()
            let section = sectionOf[id] ?? s(p["section"], 60)
            if !section.isEmpty && !out.sections.contains(section) { out.sections.append(section) }
            out.pages.append(Page(id: id, title: title, about: s(p["description"], 400), importance: ["high", "medium", "low"].contains(imp) ? imp : "medium",
                                  files: ((p["relevant_files"] as? [String]) ?? (p["files"] as? [String]) ?? []).prefix(24).map { String($0.prefix(240)) },
                                  related: ((p["related_pages"] as? [String]) ?? (p["related"] as? [String]) ?? []).prefix(8).map { $0 }, section: section))
        }
        guard !out.pages.isEmpty else { throw AgentScanError.badOutput("the wiki structure had no pages") }
        return out
    }

    /// Keeps only files that exist (an agent may drop a leading folder, so a unique suffix match counts), and returns how many were dropped.
    public mutating func ground(in files: [String]) -> Int {
        let set = Set(files); var dropped = 0
        for i in pages.indices {
            var kept = [String]()
            for f in pages[i].files {
                let path = f.trimmingCharacters(in: CharacterSet(charactersIn: "./ "))
                if set.contains(path) { kept.append(path) }
                else {
                    let hits = files.filter { $0.hasSuffix("/" + path) }
                    if hits.count == 1 { kept.append(hits[0]) } else { dropped += 1 }
                }
            }
            pages[i].files = Array(NSOrderedSet(array: kept)).compactMap { $0 as? String }
        }
        return dropped
    }

    /// Packages no page was given any file from get pages of their own, so the plan covers the whole repository whatever the planner overlooked.
    /// Big ones get a page each; the rest share pages, eight to a page.
    public mutating func fillGaps(_ inv: RepoInventory, maxOwn: Int = 10) -> [String] {
        let planned = Set(pages.flatMap(\.files))
        let missing = inv.modules.filter { m in m.files.count >= 2 && !m.files.contains { planned.contains($0) } }.sorted { $0.lines > $1.lines }
        guard !missing.isEmpty else { return [] }
        func keyFiles(_ m: RepoInventory.Module, _ n: Int) -> [String] {
            let code = m.files.filter { RepoInventory.code[RepoInventory.ext($0)] != nil }
            return Array(NSOrderedSet(array: m.entry + m.areas.flatMap { $0.sample } + code)).compactMap { $0 as? String }.prefix(n).map { $0 }
        }
        let section = "More packages"
        if !sections.contains(section) { sections.append(section) }
        var added = [String]()
        for m in missing.prefix(maxOwn) where m.lines >= 400 {
            pages.append(Page(id: "pkg-" + WikiSite.slug(m.name), title: m.name, about: "The \(m.name) package at \(m.path.isEmpty ? "the root" : m.path): what it does, its interface and how it works.",
                              importance: "medium", files: keyFiles(m, 12), related: [], section: section)); added.append(m.name)
        }
        let rest = missing.filter { !added.contains($0.name) }
        for (i, chunk) in stride(from: 0, to: rest.count, by: 8).map({ Array(rest[$0..<min($0 + 8, rest.count)]) }).enumerated() {
            pages.append(Page(id: "pkg-more-\(i + 1)", title: rest.count > 8 ? "Smaller packages \(i + 1)" : "Smaller packages",
                              about: "Short entries for: " + chunk.map(\.name).joined(separator: ", ") + ". For each: its job, its entry point and who uses it.",
                              importance: "low", files: chunk.flatMap { keyFiles($0, 3) }, related: [], section: section))
            added += chunk.map(\.name)
        }
        return added
    }
}

public extension JobPrompts {
    /// A folder tree small enough to send: every folder to three levels with how many files it holds, and each package's entry points.
    static func tree(_ inv: RepoInventory, limit: Int = 9000) -> String {
        var count = [String: Int]()
        for f in inv.allFiles {
            let parts = f.split(separator: "/").map(String.init)
            for d in 1...min(3, max(1, parts.count - 1)) where parts.count > d { count[parts.prefix(d).joined(separator: "/"), default: 0] += 1 }
        }
        var lines = count.sorted { $0.key < $1.key }.map { String(repeating: "  ", count: $0.key.split(separator: "/").count - 1) + ($0.key.split(separator: "/").last.map(String.init) ?? $0.key) + "/  (\($0.value) files)" }
        let top = inv.allFiles.filter { !$0.contains("/") }
        if !top.isEmpty { lines.append("(top level) " + top.prefix(30).joined(separator: ", ")) }
        var text = lines.joined(separator: "\n")
        if text.count > limit { text = String(text.prefix(limit)) + "\n[tree cut; list folders yourself for more]" }
        return text
    }

    static func wikiStructure(repoName: String, inv: RepoInventory, comprehensive: Bool) -> Prompt {
        let n = inv.modules.count
        let range = comprehensive ? "\(min(18, max(8, 8 + n / 6))) to \(min(24, max(12, 12 + n / 4)))" : "4 to 6"
        return Prompt(instructions: """
        Analyze the repository "\(repoName)" and design the structure of a wiki for it. You are in its checkout: read the README, the docs, the build files and the entry points, and list folders, before you decide. \
        The wiki is for engineers who have never seen this code and for coding agents that read it as context.

        What the app measured:
        \(brief(inv, repoName: repoName))

        The folder tree:
        \(tree(inv))

        Design the most logical structure for THIS repository, not a template. \(comprehensive ? """
        Organize the pages into sections such as: Overview; System Architecture (how the parts fit at runtime); Core Features (the main things the system does, one page per flow); \
        Data Management and Flow (schemas, pipelines, state); Frontend; Backend Systems; Integrations; Deployment and Infrastructure; Extensibility. Use only the sections that apply, and name them for this project.
        """ : "No sections: a short list of pages.") \
        Prefer pages that follow a concept or a flow across packages (a request end to end, how money moves, how a job is scheduled) over one page per folder, and include the pages that need a diagram: \
        architecture overviews, data flows, component relationships, process workflows, state machines, type hierarchies.

        Answer with ONE JSON object and nothing else (no code fence), shaped like this:
        {"title":"the wiki's title","description":"one or two sentences about the repository",
         "sections":[{"title":"System Architecture","pages":["page-2","page-3"]}],
         "pages":[{"id":"page-1","title":"Overview","description":"what this page will cover, one or two sentences","importance":"high|medium|low",
                   "relevant_files":["path/from/the/repo/root.ext"],"related_pages":["page-2"]}]}
        Rules: \(range) pages. Each page covers one specific aspect. relevant_files are real files you saw (5 to 15 per page), the ones the page must be written from: verify each path exists. \
        Between them the pages should draw on every package listed above. related_pages are ids of other pages. The first page is the overview.
        """, stdin: "")
    }

    static func wikiPage(repoName: String, page: WikiStructure.Page, structure: WikiStructure) -> Prompt {
        let others = structure.pages.filter { $0.id != page.id }.map { "- \($0.title): \($0.about)" }.joined(separator: "\n")
        return Prompt(instructions: """
        You are an expert technical writer and software architect. Write one page of the wiki for the repository "\(repoName)", in Markdown. You are in its checkout.

        The page: "\(page.title)". It covers: \(page.about.isEmpty ? "what its title says" : page.about)
        The source files it must be written from:
        \(page.files.isEmpty ? "(none were listed: find the files that implement this yourself)" : page.files.map { "- \($0)" }.joined(separator: "\n"))
        Read every one of them in full, and follow what they call into other files when you need to. Use at least 5 source files; if fewer are listed, find the related ones.

        The other pages of this wiki (do not repeat them; mention one by its exact title when the reader should go there):
        \(others.isEmpty ? "(none)" : others)

        Write the page like this:
        1. Start with the title as a heading: `# \(page.title)`. No preface before it and no list of files: the app adds that.
        2. An introduction of one or two paragraphs: the purpose and scope of "\(page.title)" in this project.
        3. Sections with `##` and `###` headings. For each: the architecture, components, data flow or logic, and the key functions, types, endpoints or configuration, as the source files show them.
        4. Mermaid diagrams, used generously, in ```mermaid code blocks: `flowchart TD` for architecture and flows, `sequenceDiagram` for interactions, `classDiagram` for types, `erDiagram` for data, `stateDiagram-v2` for states. \
        Always top-down (never `LR`), node labels of three or four words at most, quoted when they contain punctuation. In a sequence diagram declare every participant first and write labels after a colon (`A->>B: Request`, `B-->>A: Response`). \
        Draw only what the code shows, and say in a sentence what each diagram shows.
        5. Markdown tables to summarize: components and what they do, endpoints with parameters, configuration options with types and defaults, the fields of a data model.
        6. Short code snippets from the source files where they make a point clearer, in code blocks with the language named. Optional.
        7. Cite your sources. After every paragraph, diagram, table and snippet that states something about the code, add a line in exactly this form: \
        `Sources: [path/from/the/repo/root.ext:start-end](), [other/file.ext:line]()`. Use the full repository path, the real line numbers you read, and leave the parentheses empty. \
        Cite at least 5 different files across the page.
        8. End with a short summary if it helps.

        Accuracy: everything must come from the code you read. Do not infer, invent, or bring in how similar systems usually work. If something the page should cover isn't in the code, say that it isn't there. \
        Clear, concise technical language for other developers. Answer with the Markdown page and nothing else.
        """, stdin: "")
    }
}

/// Checks what a page says about its sources. A citation is kept only when its file exists and its lines are inside the file.
public enum WikiMarkdown {
    static let citation = try! NSRegularExpression(pattern: #"\[(?:Sources?:\s*)?([^\[\]\s()]+?\.[A-Za-z0-9_+-]+|[^\[\]\s()]*(?:Dockerfile|Makefile|Justfile)[^\[\]\s()]*)(?::(\d+)(?:-(\d+))?)?\]\(\)"#)

    public struct Result: Sendable, Equatable { public var markdown: String; public var sources: [WikiPage.Source]; public var dropped: Int }

    /// Strips what the model wraps a page in, drops its own list of files (the app shows the checked one), and keeps only citations that are real.
    /// `lineCount` returns how many lines a file has, or nil when it doesn't exist.
    public static func process(_ raw: String, files: [String], lineCount: (String) -> Int?) -> Result {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            text = text.replacingOccurrences(of: #"^```(?:markdown|md)?\s*\n"#, with: "", options: .regularExpression)
            if text.hasSuffix("```") { text = String(text.dropLast(3)) }
        }
        text = text.replacingOccurrences(of: #"<details>\s*<summary>\s*Relevant source files\s*</summary>[\s\S]*?</details>"#, with: "", options: [.regularExpression, .caseInsensitive])
        let known = Set(files)
        let byBase = Dictionary(files.map { (($0 as NSString).lastPathComponent, $0) }, uniquingKeysWith: { a, _ in a })
        var sources = [WikiPage.Source](), seen = Set<String>(), dropped = 0
        let ns = text as NSString
        var out = "", last = 0
        for m in citation.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last)); last = m.range.location + m.range.length
            let token = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: CharacterSet(charactersIn: "./"))
            let a = m.range(at: 2).location == NSNotFound ? nil : Int(ns.substring(with: m.range(at: 2)))
            var b = m.range(at: 3).location == NSNotFound ? nil : Int(ns.substring(with: m.range(at: 3)))
            // The full path, or a bare file name that names exactly one file we know.
            guard let path = known.contains(token) ? token : (token.contains("/") ? (lineCount(token) != nil ? token : nil) : byBase[token]), let lines = lineCount(path) else { dropped += 1; continue }
            var start = a
            if let s = start, s < 1 || s > lines { start = nil; b = nil; dropped += 1 }             // a line that isn't there: keep the file, lose the lines
            if let e = b, let s = start { b = min(max(e, s), lines) }
            let src = WikiPage.Source(path: path, start: start, end: start == nil ? nil : (b == start ? nil : b))
            if seen.insert("\(src.path):\(src.start ?? 0)-\(src.end ?? 0)").inserted { sources.append(src) }
            out += "[\(path)" + (src.start.map { ":\($0)" + (src.end.map { "-\($0)" } ?? "") } ?? "") + "]()"
        }
        out += ns.substring(from: last)
        // Tidy what a dropped citation leaves behind on its line: doubled or trailing commas.
        out = out.replacingOccurrences(of: #"(\]\(\))[ \t]*,(?:[ \t]*,)+"#, with: "$1,", options: .regularExpression)
        out = out.replacingOccurrences(of: #"(?m)^([ \t]*Sources?:)[ \t]*,[ \t]*"#, with: "$1 ", options: .regularExpression)
        out = out.replacingOccurrences(of: #"(?m)(\]\(\))[ \t]*,[ \t]*$"#, with: "$1", options: .regularExpression)
        // A "Sources:" line whose citations were all dropped says nothing: remove it.
        out = out.replacingOccurrences(of: #"(?m)^[ \t]*Sources?:[ \t,]*$\n?"#, with: "", options: .regularExpression)
        return Result(markdown: out.trimmingCharacters(in: .whitespacesAndNewlines), sources: sources, dropped: dropped)
    }
}

public extension WikiBuilder {
    /// Plans the structure, grounds it in the files that exist, fills what it missed, writes each page side by side, and checks every citation.
    static func buildDeep(repo: URL, repoName: String, provider: ScanProvider, budgetUSD: Double, sourceBase: String?, comprehensive: Bool = true,
                          onEvent: @escaping @Sendable (JobEvent) -> Void) async throws -> Built {
        func say(_ t: String) { onEvent(JobEvent(kind: .said, lane: nil, title: "Wiki", text: t)) }
        let inv = await RepoInventory.scan(repo: repo, repoName: repoName)
        guard !inv.allFiles.isEmpty else { throw AgentScanError.failed("No tracked files were found in this repository.") }
        say("Read \(inv.allFiles.count) files in \(inv.modules.count) packages. Deciding the wiki's structure.")
        var cost = 0.0, model: String?
        var structure: WikiStructure?
        for attempt in 0..<2 where structure == nil {
            do {
                let r = try await JobRunner.run(JobPrompts.wikiStructure(repoName: repoName, inv: inv, comprehensive: comprehensive), kind: .wiki, repo: repo, provider: provider, budgetUSD: budgetUSD, lane: "Structure", onEvent: onEvent)
                cost += r.cost ?? 0; model = r.model
                structure = try WikiStructure.parse(r.text)
            } catch { if case .noKey? = (error as? AgentScanError) { throw error }; if attempt == 1 { throw error } }
        }
        guard var plan = structure else { throw AgentScanError.failed("The wiki's structure couldn't be decided.") }
        let droppedFiles = plan.ground(in: inv.allFiles)
        let filled = plan.fillGaps(inv)
        say("\(plan.pages.count) pages in \(max(plan.sections.count, 1)) section\(plan.sections.count == 1 ? "" : "s")." + (filled.isEmpty ? "" : " Added pages for \(filled.count) package\(filled.count == 1 ? "" : "s") the plan had left out."))

        let planned = plan
        struct Out: Sendable { let page: WikiStructure.Page; let text: String?; let model: String?; let cost: Double }
        var outs = [Out](), next = 0
        try await withThrowingTaskGroup(of: Out.self) { group in
            func launch() {
                guard next < planned.pages.count else { return }
                let page = planned.pages[next]; next += 1
                group.addTask {
                    var cost = 0.0, model: String?
                    for attempt in 0..<2 {
                        do {
                            let r = try await JobRunner.run(JobPrompts.wikiPage(repoName: repoName, page: page, structure: planned), kind: .wiki, repo: repo, provider: provider, budgetUSD: budgetUSD, lane: page.title, onEvent: onEvent)
                            cost += r.cost ?? 0; model = r.model
                            if r.text.contains("#") && r.text.count > 300 { return Out(page: page, text: r.text, model: model, cost: cost) }
                        } catch { if case .noKey? = (error as? AgentScanError) { break }; if attempt == 1 { break } }
                    }
                    return Out(page: page, text: nil, model: model, cost: cost)
                }
            }
            for _ in 0..<min(4, planned.pages.count) { launch() }
            while let o = try await group.next() { outs.append(o); say("\(o.text == nil ? "Could not write" : "Wrote") \(o.page.title) (\(outs.count) of \(planned.pages.count))."); launch() }
        }
        guard outs.contains(where: { $0.text != nil }) else { throw AgentScanError.failed("No agent could write a page. Check the model and key in Settings.") }
        cost += outs.reduce(0) { $0 + $1.cost }; model = model ?? outs.compactMap(\.model).first

        // Check every citation against the files on disk.
        var lineCache = [String: Int?]()
        func lines(_ path: String) -> Int? {
            if let c = lineCache[path] { return c }
            let n = (try? String(contentsOf: repo.appendingPathComponent(path), encoding: .utf8)).map { $0.isEmpty ? 0 : $0.components(separatedBy: "\n").count }
            lineCache[path] = n; return n
        }
        let titleOf = Dictionary(planned.pages.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        var pages = [WikiPage](), failures = [String](), droppedCites = 0
        for p in planned.pages {                                                     // the planner's order, not the order they finished in
            guard let o = outs.first(where: { $0.page.id == p.id }) else { continue }
            var page = WikiPage(group: p.section, title: p.title)
            page.sections = []; page.about = p.about; page.importance = p.importance; page.sourceBase = sourceBase
            page.related = p.related.compactMap { titleOf[$0] }
            if let text = o.text {
                let checked = WikiMarkdown.process(text, files: inv.allFiles, lineCount: lines)
                droppedCites += checked.dropped
                page.markdown = checked.markdown; page.sources = checked.sources
                page.files = Array(NSOrderedSet(array: checked.sources.map(\.path) + p.files)).compactMap { $0 as? String }.map { WikiPage.File(path: $0, role: "") }
                page.summary = p.about
            } else {
                failures.append(p.title)
                page.summary = "An agent did not write this page, so it lists only the files it was planned from. Refresh the wiki to try again."
                page.files = p.files.map { WikiPage.File(path: $0, role: "") }
            }
            pages.append(page)
        }
        // Coverage: a package is covered when some page was written from, or cites, a file inside it.
        let used = Set(pages.flatMap { $0.files.map(\.path) })
        var titles = [String: String]()
        for m in inv.modules { if let hit = pages.first(where: { pg in pg.files.contains { f in m.files.contains(f.path) } }) { titles[m.path + "|" + m.name] = hit.title } }
        _ = used
        var cov = coverage(inv: inv, pages: pages, titles: titles, dropped: droppedCites + droppedFiles, failures: failures)
        cov.sourceBase = sourceBase
        pages.append(cov)
        return Built(pages: pages, model: model, cost: cost, failures: failures)
    }
}
