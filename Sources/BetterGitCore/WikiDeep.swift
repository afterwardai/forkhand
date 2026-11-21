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
        /// What sort of page it is, which decides how it is written: "project" for a page about the project as a whole (what it is for, its
        /// ideas and principles), "guide" for the briefing a coding agent or a new engineer works from, "technical" for how a part works.
        public var kind = "technical"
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
        for (i, p) in raw.prefix(64).enumerated() {
            let title = s(p["title"], 90); guard !title.isEmpty else { continue }
            var id = s(p["id"], 40); if id.isEmpty { id = "page-\(i + 1)" }
            guard seen.insert(id).inserted else { continue }
            let imp = s(p["importance"], 10).lowercased()
            let section = sectionOf[id] ?? s(p["section"], 60)
            if !section.isEmpty && !out.sections.contains(section) { out.sections.append(section) }
            let kind = s(p["kind"], 12).lowercased()
            out.pages.append(Page(id: id, title: title, about: s(p["description"], 400), importance: ["high", "medium", "low"].contains(imp) ? imp : "medium",
                                  files: ((p["relevant_files"] as? [String]) ?? (p["files"] as? [String]) ?? []).prefix(24).map { String($0.prefix(240)) },
                                  related: ((p["related_pages"] as? [String]) ?? (p["related"] as? [String]) ?? []).prefix(8).map { $0 }, section: section,
                                  kind: ["project", "guide", "technical"].contains(kind) ? kind : "technical"))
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

    /// The files that say what a project is and how to work in it: its README and docs, the rules written for agents, how it is built and checked.
    public static func projectFiles(_ files: [String], limit: Int = 16) -> [String] {
        func rank(_ f: String) -> Int? {
            let name = (f.split(separator: "/").last.map(String.init) ?? f).lowercased(), depth = f.split(separator: "/").count, low = f.lowercased()
            if depth == 1, name.hasPrefix("readme") { return 0 }
            if ["claude.md", "agents.md", "agent.md", ".cursorrules", "gemini.md"].contains(name) { return depth == 1 ? 1 : 3 }
            if depth == 1, ["contributing.md", "architecture.md", "design.md", "roadmap.md", "vision.md", "security.md", "changelog.md"].contains(name) { return 2 }
            if low.hasPrefix("docs/adr") || low.hasPrefix("docs/decisions") || low.hasPrefix("adr/") || low.hasPrefix("docs/plans") || low.hasPrefix("docs/spec") { return name.hasPrefix("readme") ? 3 : 5 }
            if depth == 1, ["makefile", "justfile", "package.json", "cargo.toml", "package.swift", "pyproject.toml", "go.mod", "taskfile.yml", "docker-compose.yml"].contains(name) { return 4 }
            if low.hasPrefix(".github/workflows/") { return 6 }
            if low.hasPrefix("docs/"), depth <= 2, name.hasSuffix(".md") { return 4 }
            return nil
        }
        var ranked = [(path: String, rank: Int)]()
        for f in files { if let r = rank(f) { ranked.append((f, r)) } }
        ranked.sort { a, b in a.rank != b.rank ? a.rank < b.rank : a.path < b.path }
        return ranked.prefix(limit).map { $0.path }
    }

    /// A wiki is also the project's own account of itself, for people and for the agents that will work in it. If the planner left out the
    /// pages that give that account, they are added: what the project is for and how it thinks, its terms, and the working guide.
    /// Returns the titles added.
    @discardableResult
    public mutating func ensureProject(_ files: [String]) -> [String] {
        let sources = Self.projectFiles(files)
        guard !sources.isEmpty else { return [] }
        let section = sections.first ?? "Project"
        if sections.isEmpty { sections.append(section) }
        var added = [String]()
        func has(_ kind: String, _ words: [String]) -> Bool {
            pages.contains { p in p.kind == kind && words.contains { p.title.lowercased().contains($0) } } || pages.contains { p in words.contains { p.title.lowercased().contains($0) } }
        }
        func add(_ id: String, _ title: String, _ about: String, kind: String, at index: Int?) {
            let page = Page(id: id, title: title, about: about, importance: "high", files: sources, related: [], section: section, kind: kind)
            if let index, index <= pages.count { pages.insert(page, at: index) } else { pages.append(page) }
            added.append(title)
        }
        if !pages.isEmpty, pages[0].kind == "technical" { pages[0].kind = "project" }             // the overview is about the project
        let after = (pages.lastIndex { $0.section == section } ?? 0) + 1
        if !has("project", ["purpose", "principle", "philosophy", "goal", "vision", "product", "why "]) {
            add("project-purpose", "Purpose and Principles", "Why this project exists, who it is for, the ideas it is built on, what it deliberately does not do, and where it is heading, as its own documents and history say.", kind: "project", at: min(1, pages.count))
        }
        if !has("project", ["concept", "terminology", "mental model"]) {
            add("project-concepts", "Core Concepts and Terminology", "The handful of ideas the rest of the code assumes you know, each tied to the type or module that implements it.", kind: "project", at: min(after + added.count, pages.count))
        }
        if !has("guide", ["working in", "contribut", "development", "agent guide", "developer guide", "how to work"]) {
            add("project-guide", "Working in This Repository", "The briefing for an engineer or a coding agent about to change this code: how to build, test and run it, where things go, the rules and conventions, what must not be touched, and how to check a change.", kind: "guide", at: min(after + added.count, pages.count))
        }
        return added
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
        // A wiki of this depth is many small pages under a few parents, not a few long ones.
        let range = comprehensive ? "\(min(28, max(12, 12 + n / 3))) to \(min(40, max(18, 18 + n / 2)))" : "5 to 8"
        return Prompt(instructions: """
        Analyze the repository "\(repoName)" and design the structure of a wiki for it. You are in its checkout: read the README, the docs, any CLAUDE.md or AGENTS.md, the build files and the entry points, and list folders, before you decide. \
        The wiki has two readers. Engineers who have never seen this code. And coding agents, which will be given its pages as their briefing before they change the code, so the wiki must say what the project is for and how to work in it, not only how the parts are built.

        What the app measured:
        \(brief(inv, repoName: repoName))

        The folder tree:
        \(tree(inv))

        Design the most logical structure for THIS repository, not a template.\(comprehensive ? """

        Shape it as a hierarchy, the way a good reference wiki is: a few sections, each one opening with a parent page that introduces its subject and points to its child pages, then one child page per distinct subsystem, mechanism or flow. \
        Small, specific pages beat long general ones: a page per engine, per protocol, per store, per lifecycle, per integration.

        The FIRST section is about the project as a whole, with pages of kind "project" and one of kind "guide":
        - the overview (first page): purpose and scope, the principles the project is built on, a map from its ideas to the code that implements them, and its subsystems with a pointer to each section;
        - what the project is for: the problem, who uses it, what it deliberately does not do, where it is heading. Use the README, the docs, plans, decision records and the commit history;
        - core concepts and terminology: the few ideas everything else assumes, each tied to a real type or module;
        - a guide of kind "guide" for working in the repository: how to build, test and run, where things go, conventions and rules (from CLAUDE.md, AGENTS.md, CONTRIBUTING, CI), what must not be touched, how to verify a change. An agent will be handed this page before it edits anything.
        Then the technical sections, named for this project. Typical ones: the core architecture and its main loop or request path; each major subsystem; data and state; interfaces (API, UI, CLI); integrations and extension points; infrastructure, deployment and CI; testing and development; security and secrets. End with a glossary.
        """ : " No sections: a short list of pages, starting with an overview of kind \"project\" and including one guide of kind \"guide\" for working in the repository.") \
        Prefer pages that follow a concept or a flow across packages (a request end to end, how money moves, how a job is scheduled) over one page per folder, and include the pages that need a diagram: \
        architecture overviews, data flows, component relationships, process workflows, state machines, type hierarchies.

        Answer with ONE JSON object and nothing else (no code fence), shaped like this:
        {"title":"the wiki's title","description":"one or two sentences about the repository",
         "sections":[{"title":"Core Architecture","pages":["page-5","page-6"]}],
         "pages":[{"id":"page-1","title":"Overview","kind":"project|guide|technical","description":"what this page will cover, one or two sentences","importance":"high|medium|low",
                   "relevant_files":["path/from/the/repo/root.ext"],"related_pages":["page-2"]}]}
        Rules: \(range) pages. Each page covers one specific aspect, and no two pages cover the same thing. In each section the first page listed is its parent page. \
        relevant_files are real files you saw (5 to 15 per page), the ones the page must be written from: verify each path exists. \
        Between them the pages should draw on every package listed above. related_pages are ids of other pages; a parent page lists its children there. The first page is the overview.
        """, stdin: "")
    }

    static func wikiPage(repoName: String, page: WikiStructure.Page, structure: WikiStructure) -> Prompt {
        let others = structure.pages.filter { $0.id != page.id }.map { "- \($0.title): \($0.about)" }.joined(separator: "\n")
        // The first page of a section introduces it; the pages after it in that section are its children.
        let siblings = structure.pages.filter { !page.section.isEmpty && $0.section == page.section }
        let children = siblings.first?.id == page.id ? Array(siblings.dropFirst()) : []
        let isOverview = structure.pages.first?.id == page.id
        let shape: String
        switch page.kind {
        case "guide":
            shape = """
            This page is a BRIEFING. A coding agent, or an engineer on their first day, will be handed it before changing this code and will act on it literally. Write it in the imperative, as short rules and tables, not as an essay. Cover, in this order, whatever the repository gives you evidence for:
            - `## Purpose and Scope`: what the page is for, in two sentences.
            - `## Layout`: a table of the top-level folders and the important ones below them: path, what lives there, when you would touch it.
            - `## Build, Test and Run`: the exact commands, copied from the Makefile, package scripts, CI workflows or docs, in a table: what it does, the command, when to run it. Say which ones CI runs.
            - `## Conventions`: naming, structure, error handling, how tests are written, commit and pull request rules. Quote the rule and cite where it is written (CLAUDE.md, AGENTS.md, CONTRIBUTING, lint config) or the code that shows it.
            - `## Do Not`: what must not be changed or done, and why: generated files, vendored code, migrations already applied, secrets, public interfaces others depend on.
            - `## Changing Things Safely`: for the common kinds of change in this repository, the files that have to change together and how to verify the change before calling it done.
            - `## Where to Read More`: the pages of this wiki to open for each area, by exact title.
            Leave out any heading the repository gives no evidence for. Never invent a command: if you did not see it in a file, it does not go in.
            """
        case "project":
            shape = """
            This page is about the PROJECT, not one module. Its reader wants to understand what this is and how to think about it before reading any code. Draw on the README, the docs, plans, decision records and CLAUDE.md or AGENTS.md, and on `git log` for where the work has been going; then tie every idea to the code that implements it.
            - Open with `## Purpose and Scope`: what the page covers, then one line per related page in the form "For <topic>, see <exact page title>."
            - State the project's purpose, who uses it, and the principles it is built on, as a short list where each item names the principle in bold and says what it means here, with a citation.
            - Say what it deliberately does not do, and where it is heading, when the documents or the history say so. When they don't, write "Not stated in the repository" and move on. Do not guess at intent.
            - Include a diagram that maps the project's ideas to code: every node names a real type, function or file (for example `Scheduler jobs/scheduler.rs`), so a reader can go from the concept to the place it lives.
            \(isOverview ? "- This is the wiki's front page. End with `## Key Subsystems`: one short paragraph for each section of the wiki, naming its parent page by exact title and saying what a reader will find there." : "")
            """
        default:
            shape = """
            This page explains how one part of the system works, for a developer about to read or change it.
            - Open with `## Purpose and Scope`: two or three sentences on what this covers and where it sits in the system, then one line per related page in the form "For <topic>, see <exact page title>."
            - Then sections with `##` and `###` headings: the architecture, the components, the data flow or logic, and the key functions, types, endpoints or configuration, as the source files show them.
            - Name things by their real names. In diagrams and tables use the actual type, function and file names from the code, so the page maps what the system does onto where it is written.
            """
        }
        let portal = children.isEmpty ? "" : """

        This page is the PARENT of a section. Keep its own explanation to the subject as a whole: how the children fit together, what is shared between them, the flow that crosses them. \
        Then add `## In This Section` with a short paragraph for each child page, by exact title, saying what it covers. The children are:
        \(children.map { "- \($0.title): \($0.about)" }.joined(separator: "\n"))
        """
        return Prompt(instructions: """
        You are an expert technical writer and software architect. Write one page of the wiki for the repository "\(repoName)", in Markdown. You are in its checkout.

        The page: "\(page.title)". It covers: \(page.about.isEmpty ? "what its title says" : page.about)
        The source files it must be written from:
        \(page.files.isEmpty ? "(none were listed: find the files that implement this yourself)" : page.files.map { "- \($0)" }.joined(separator: "\n"))
        Read every one of them in full, and follow what they call into other files when you need to. Use at least 5 source files; if fewer are listed, find the related ones.

        The other pages of this wiki (do not repeat them; mention one by its exact title when the reader should go there):
        \(others.isEmpty ? "(none)" : others)

        \(shape)\(portal)

        Rules for every page:
        1. Start with the title as a heading: `# \(page.title)`. No preface before it and no list of files: the app adds that.
        2. Directly under each `##` heading, before its text, put the sources that section was written from, in exactly this form: \
        `Sources: [path/from/the/repo/root.ext:start-end](), [other/file.ext:line]()`. Use the full repository path, the real line numbers you read, and leave the parentheses empty. \
        Cite again inline, in the same form, after a specific claim, a diagram, a table or a snippet. Cite at least 5 different files across the page.
        3. Mermaid diagrams, used generously, in ```mermaid code blocks: `flowchart TD` for architecture and flows, `sequenceDiagram` for interactions, `classDiagram` for types, `erDiagram` for data, `stateDiagram-v2` for states. \
        Always top-down (never `LR`), node labels of three or four words at most, quoted when they contain punctuation. In a sequence diagram declare every participant first and write labels after a colon (`A->>B: Request`, `B-->>A: Response`), using the real function or endpoint names as the labels. \
        Draw only what the code shows, and say in a sentence what each diagram shows.
        4. Markdown tables to summarize: components and what they do, endpoints with parameters, configuration options with types and defaults, the fields of a data model.
        5. Short code snippets from the source files where they make a point clearer, in code blocks with the language named. Optional.
        6. No closing summary that repeats the page.

        Accuracy: everything must come from the repository: its code, its documents, its history. Do not infer, invent, or bring in how similar systems usually work. If something the page should cover isn't there, say that it isn't. \
        Clear, concise language. Answer with the Markdown page and nothing else.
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
        plan.ensureProject(inv.allFiles)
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
            page.sections = []; page.about = p.about; page.importance = p.importance; page.sourceBase = sourceBase; page.kind = p.kind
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
