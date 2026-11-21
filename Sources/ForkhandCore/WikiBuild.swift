import Foundation

/// What is in the repository, worked out by the app from its tracked files before any agent runs. The wiki is planned from this, so every package is
/// covered whether or not an agent would have thought to look at it.
public struct RepoInventory: Sendable {
    public struct Area: Sendable, Hashable { public let path: String; public let files: Int; public let sample: [String] }
    public struct Module: Sendable, Hashable, Identifiable {
        public var id: String { path }
        public let name: String, path: String, kind: String
        public var files: [String]
        public var lines: Int
        public var deps: [String]
        public var entry: [String]
        public var tests: [String]
        public var areas: [Area]
    }
    public struct Language: Sendable, Hashable { public let name: String; public let files: Int; public let lines: Int }

    public var modules: [Module] = []
    public var allFiles: [String] = []
    public var unassigned: [String] = []
    public var docs: [String] = []
    public var manifests: [String] = []
    public var languages: [Language] = []
    public var totalLines = 0

    static let skipDirs: Set<String> = ["node_modules", "vendor", "target", "build", "dist", ".build", "Pods", "third_party", "__pycache__", ".git", ".github", ".idea", ".vscode"]
    static let binary: Set<String> = ["png", "jpg", "jpeg", "gif", "ico", "icns", "webp", "svg", "pdf", "zip", "gz", "woff", "woff2", "ttf", "otf", "mp3", "mp4", "mov", "wasm", "lock", "bin", "dmg", "sum"]
    static let code: [String: String] = ["rs": "Rust", "swift": "Swift", "ts": "TypeScript", "tsx": "TypeScript", "js": "JavaScript", "jsx": "JavaScript", "mjs": "JavaScript", "py": "Python",
        "go": "Go", "java": "Java", "kt": "Kotlin", "rb": "Ruby", "c": "C", "h": "C", "cc": "C++", "cpp": "C++", "hpp": "C++", "cs": "C#", "sql": "SQL", "sh": "Shell", "php": "PHP",
        "scala": "Scala", "ex": "Elixir", "exs": "Elixir", "zig": "Zig", "css": "CSS", "html": "HTML", "vue": "Vue", "svelte": "Svelte", "proto": "Protobuf", "tf": "Terraform"]
    static let entryNames: Set<String> = ["main.rs", "lib.rs", "main.swift", "index.ts", "index.js", "main.go", "main.py", "app.py", "__init__.py", "server.ts", "server.js", "mod.rs", "App.swift"]

    static func ext(_ p: String) -> String { (p as NSString).pathExtension.lowercased() }
    static func base(_ p: String) -> String { (p as NSString).lastPathComponent }
    static func dir(_ p: String) -> String { let d = (p as NSString).deletingLastPathComponent; return d == "." ? "" : d }
    static func skipped(_ p: String) -> Bool { p.split(separator: "/").contains { skipDirs.contains(String($0)) } }

    /// Builds the inventory from a file list. `read` returns a file's text (for manifests); `lineCount` its number of lines.
    public static func build(files all: [String], repoName: String, read: (String) -> String?, lineCount: (String) -> Int) -> RepoInventory {
        var inv = RepoInventory()
        let files = all.filter { !skipped($0) && !binary.contains(ext($0)) }
        inv.allFiles = files
        inv.docs = files.filter { ext($0) == "md" || ext($0) == "mdx" || ext($0) == "rst" }.sorted { ($0.split(separator: "/").count, $0) < ($1.split(separator: "/").count, $1) }
        var lines = [String: Int](), langFiles = [String: Int](), langLines = [String: Int]()
        for f in files { if let l = code[ext(f)] { let n = lineCount(f); lines[f] = n; langFiles[l, default: 0] += 1; langLines[l, default: 0] += n } }
        inv.totalLines = lines.values.reduce(0, +)
        inv.languages = langFiles.map { Language(name: $0.key, files: $0.value, lines: langLines[$0.key] ?? 0) }.sorted { $0.lines > $1.lines }

        struct Seed { var name: String; var path: String; var kind: String; var deps: [String]; var tests: [String] = [] }
        var seeds = [Seed]()
        let manifestNames: Set<String> = ["Cargo.toml", "package.json", "go.mod", "pyproject.toml", "setup.py", "pom.xml", "build.gradle", "build.gradle.kts", "Package.swift"]
        inv.manifests = files.filter { manifestNames.contains(base($0)) }.sorted()
        func quoted(_ s: String) -> [String] {
            var out = [String](), cur: String?
            for ch in s { if ch == "\"" { if let c = cur { out.append(c); cur = nil } else { cur = "" } } else if cur != nil { cur?.append(ch) } }
            return out
        }
        for m in inv.manifests {
            let d = dir(m), b = base(m), text = read(m) ?? ""
            switch b {
            case "Cargo.toml":
                if d.isEmpty && text.contains("[workspace]") && !text.contains("[package]") { continue }
                let name = text.range(of: "(?m)^name\\s*=\\s*\"([^\"]+)\"", options: .regularExpression).map { String(text[$0]).components(separatedBy: "\"")[1] } ?? (d.isEmpty ? repoName : base(d))
                var deps = [String]()
                for line in text.split(separator: "\n") where line.contains("path") && line.contains("=") && !line.hasPrefix("[") { deps.append(String(line.split(separator: "=")[0]).trimmingCharacters(in: .whitespaces)) }
                seeds.append(Seed(name: name, path: d, kind: "Rust crate", deps: deps))
            case "package.json":
                if d.isEmpty && text.contains("\"workspaces\"") { continue }
                let name = text.range(of: "\"name\"\\s*:\\s*\"([^\"]+)\"", options: .regularExpression).map { String(text[$0]).components(separatedBy: "\"")[3] } ?? (d.isEmpty ? repoName : base(d))
                seeds.append(Seed(name: name, path: d, kind: "npm package", deps: quoted(text)))
            case "go.mod":
                let name = text.split(separator: "\n").first.map { String($0).replacingOccurrences(of: "module ", with: "").trimmingCharacters(in: .whitespaces) } ?? base(d)
                seeds.append(Seed(name: name, path: d, kind: "Go module", deps: []))
            case "pyproject.toml", "setup.py":
                seeds.append(Seed(name: d.isEmpty ? repoName : base(d), path: d, kind: "Python package", deps: []))
            case "pom.xml", "build.gradle", "build.gradle.kts":
                seeds.append(Seed(name: d.isEmpty ? repoName : base(d), path: d, kind: "Java/Kotlin module", deps: []))
            case "Package.swift":
                let srcPrefix = d.isEmpty ? "Sources/" : d + "/Sources/"
                var names = Set<String>()
                for f in files where f.hasPrefix(srcPrefix) { if let n = f.dropFirst(srcPrefix.count).split(separator: "/").first, f.dropFirst(srcPrefix.count).contains("/") { names.insert(String(n)) } }
                let testsPrefix = d.isEmpty ? "Tests/" : d + "/Tests/"
                var testDirs = Set<String>()
                for f in files where f.hasPrefix(testsPrefix) { if let n = f.dropFirst(testsPrefix.count).split(separator: "/").first { testDirs.insert(String(n)) } }
                for n in names.sorted() {
                    var deps = [String]()
                    if let r = text.range(of: "name:\\s*\"\(n)\"[^\\]]*?dependencies:\\s*\\[([^\\]]*)\\]", options: .regularExpression) { deps = quoted(String(text[r]).components(separatedBy: "dependencies:").last ?? "") }
                    seeds.append(Seed(name: n, path: srcPrefix + n, kind: "Swift target", deps: deps, tests: testDirs.filter { $0.hasPrefix(n) }.map { testsPrefix + $0 }))
                }
            default: break
            }
        }
        // A package.json or pyproject at the very top of a repo that has real packages is tooling, not a package: its files stay with the overview.
        if seeds.count > 1 { seeds.removeAll { $0.path.isEmpty && ($0.kind == "npm package" || $0.kind == "Python package" || $0.kind == "Java/Kotlin module") } }
        if seeds.isEmpty {
            // No manifests: the top-level folders are the modules, and a very big one is split into its children.
            var top = [String: [String]]()
            for f in files { let parts = f.split(separator: "/"); if parts.count > 1 { top[String(parts[0]), default: []].append(f) } }
            for (name, fs) in top.sorted(by: { $0.key < $1.key }) where !name.hasPrefix(".") {
                if fs.count > 150 {
                    var kids = Set<String>()
                    for f in fs { let p = f.split(separator: "/"); if p.count > 2 { kids.insert(p[0] + "/" + p[1]) } }
                    if kids.count > 1 { for k in kids.sorted() { seeds.append(Seed(name: k, path: k, kind: "Directory", deps: [])) }; continue }
                }
                seeds.append(Seed(name: name, path: name, kind: "Directory", deps: []))
            }
        }
        // Each file belongs to the deepest module that contains it.
        let sorted = seeds.sorted { $0.path.count > $1.path.count }
        var owned = [String: [String]](), unassigned = [String]()
        var testOwned = Set<String>()
        for s in seeds { for t in s.tests { for f in files where f.hasPrefix(t + "/") { testOwned.insert(f) } } }
        for f in files {
            if testOwned.contains(f) { continue }
            if let m = sorted.first(where: { $0.path.isEmpty || f.hasPrefix($0.path + "/") }) { owned[m.path + "|" + m.name, default: []].append(f) } else { unassigned.append(f) }
        }
        let names = Set(seeds.map(\.name))
        for s in seeds {
            let fs = (owned[s.path + "|" + s.name] ?? []).sorted()
            if fs.isEmpty { continue }
            var groups = [String: [String]]()
            for f in fs {
                let rel = s.path.isEmpty ? f : String(f.dropFirst(s.path.count + 1))
                let first = rel.split(separator: "/").count > 1 ? String(rel.split(separator: "/")[0]) : ""
                groups[first, default: []].append(f)
            }
            let areas = groups.sorted { $0.value.count > $1.value.count }.prefix(12).map { Area(path: $0.key.isEmpty ? "(top level)" : $0.key, files: $0.value.count, sample: Array($0.value.prefix(5))) }
            let isTest: (String) -> Bool = { p in p.contains("/tests/") || p.contains("/test/") || p.contains("__tests__") || p.hasSuffix("_test.go") || p.contains(".test.") || p.contains(".spec.") || p.hasPrefix("tests/") }
            let tests = fs.filter(isTest) + testOwned.filter { f in s.tests.contains { f.hasPrefix($0 + "/") } }.sorted()
            inv.modules.append(Module(name: s.name, path: s.path, kind: s.kind, files: fs, lines: fs.reduce(0) { $0 + (lines[$1] ?? 0) },
                                      deps: Array(Set(s.deps.filter { names.contains($0) && $0 != s.name })).sorted(),
                                      entry: fs.filter { entryNames.contains(base($0)) && ($0.split(separator: "/").count - s.path.split(separator: "/").count) <= 3 }.prefix(4).map { $0 },
                                      tests: Array(tests.prefix(8)), areas: areas))
        }
        inv.unassigned = unassigned
        return inv
    }

    /// The inventory of a checkout: tracked files, with manifests and line counts read from disk.
    public static func scan(repo: URL, repoName: String) async -> RepoInventory {
        let ls = await Shell.capture("git", ["ls-files"], cwd: repo, timeout: 60)
        let files = ls.stdout.split(separator: "\n").map(String.init)
        return await Task.detached(priority: .utility) {
            build(files: Array(files.prefix(80_000)), repoName: repoName,
                  read: { try? String(contentsOf: repo.appendingPathComponent($0), encoding: .utf8) },
                  lineCount: { p in
                      guard let h = try? FileHandle(forReadingFrom: repo.appendingPathComponent(p)) else { return 0 }
                      defer { try? h.close() }
                      guard let d = try? h.read(upToCount: 600_000) else { return 0 }
                      return d.reduce(0) { $0 + ($1 == 10 ? 1 : 0) } + (d.isEmpty ? 0 : 1)
                  })
        }.value
    }
}

/// The pages to write for a repository: one per package that has enough in it, with the small ones grouped, so nothing is left out.
public struct WikiPlanItem: Sendable, Hashable { public let group: String; public let title: String; public let modules: [String] }

public enum WikiPlan {
    public static func items(_ inv: RepoInventory, maxPages: Int = 22) -> [WikiPlanItem] {
        let ranked = inv.modules.sorted { ($0.lines, $0.files.count) > ($1.lines, $1.files.count) }
        let big = ranked.filter { $0.files.count >= 3 && $0.lines >= 150 }
        let own = Array(big.prefix(maxPages))
        let rest = ranked.filter { m in !own.contains(where: { $0.path == m.path && $0.name == m.name }) }.sorted { $0.path < $1.path }
        var items = [WikiPlanItem](), used = Set<String>()
        for m in own {
            var t = m.name
            if !used.insert(t.lowercased()).inserted { t = m.name + " (" + m.path + ")"; used.insert(t.lowercased()) }
            items.append(WikiPlanItem(group: "Packages", title: t, modules: [m.path + "|" + m.name]))
        }
        var chunk = [RepoInventory.Module](), n = 1
        func flush() {
            guard !chunk.isEmpty else { return }
            items.append(WikiPlanItem(group: "Packages", title: rest.count > 8 ? "Smaller packages \(n)" : "Smaller packages", modules: chunk.map { $0.path + "|" + $0.name })); n += 1; chunk = []
        }
        for m in rest { chunk.append(m); if chunk.count == 8 { flush() } }
        flush()
        return items
    }
}

// MARK: Prompts

public extension JobPrompts {
    static func brief(_ inv: RepoInventory, repoName: String) -> String {
        var l = ["Repository \"\(repoName)\": \(inv.allFiles.count) files, about \(inv.totalLines) lines of code."]
        l.append("Languages: " + inv.languages.prefix(6).map { "\($0.name) (\($0.files) files, \($0.lines) lines)" }.joined(separator: "; "))
        if !inv.docs.isEmpty { l.append("Docs: " + inv.docs.prefix(12).joined(separator: ", ")) }
        l.append("Build and manifest files: " + inv.manifests.prefix(14).joined(separator: ", "))
        l.append("Packages (name, path, kind, files, lines, depends on):")
        l += inv.modules.sorted { $0.lines > $1.lines }.prefix(60).map { "- \($0.name) at \($0.path.isEmpty ? "." : $0.path): \($0.kind), \($0.files.count) files, \($0.lines) lines" + ($0.deps.isEmpty ? "" : ", uses " + $0.deps.joined(separator: ", ")) }
        if inv.modules.count > 60 { l.append("- and \(inv.modules.count - 60) smaller ones") }
        return l.joined(separator: "\n")
    }

    static let wikiSchema = """
    {"pages":[{"group":"Packages","title":"...","summary":"one or two sentences: what it is for",
      "facts":[{"label":"Lines","value":"4,200"}],
      "diagram":{"nodes":[{"id":"short-slug","label":"2-4 words","kind":"existing","note":"what it does, one sentence"}],"edges":[{"from":"a","to":"b","label":"calls"}]},
      "sections":[{"title":"What it does","body":"markdown, under 140 words"}],
      "files":[{"path":"path/from/the/repo/root.rs","role":"what is in it"}],
      "commands":[{"label":"Run its tests","command":"cargo test -p name","note":""}],
      "terms":[{"term":"word the code uses","meaning":"one line"}],
      "related":["title of another page"]}]}
    """

    static func wikiModule(repoName: String, item: WikiPlanItem, modules: [RepoInventory.Module], inv: RepoInventory) -> Prompt {
        var l = [String]()
        for m in modules {
            l.append("Package \(m.name) at \(m.path.isEmpty ? "." : m.path) (\(m.kind)): \(m.files.count) files, \(m.lines) lines.")
            if !m.deps.isEmpty { l.append("  Depends on: " + m.deps.joined(separator: ", ")) }
            if !m.entry.isEmpty { l.append("  Entry points: " + m.entry.joined(separator: ", ")) }
            if !m.tests.isEmpty { l.append("  Tests: " + m.tests.prefix(5).joined(separator: ", ")) }
            l.append("  Areas, every one of which the page must account for:")
            l += m.areas.map { "   - \($0.path): \($0.files) files, e.g. " + $0.sample.prefix(3).map { ($0 as NSString).lastPathComponent }.joined(separator: ", ") }
        }
        let others = inv.modules.filter { m in !modules.contains { $0.path == m.path && $0.name == m.name } }.prefix(40).map { "\($0.name) (\($0.path))" }.joined(separator: ", ")
        return Prompt(instructions: """
        You are writing one page of the wiki for the repository "\(repoName)", for engineers who have never seen this code and for coding agents that will read it as context. The page is "\(item.title)".

        \(l.joined(separator: "\n"))
        Other packages in the repository: \(others.isEmpty ? "none" : others).

        Work like an engineer who must be able to answer questions about this package tomorrow:
        1. Read the entry points first, then the files in every area listed. Read the code itself, not only names. Read its tests to learn what it promises.
        2. Find who uses it: search the other packages for its main types and functions, and name the callers you found with a file for each.
        3. Verify every path, type, function and command you write by reading or searching for it. Leave out anything you did not verify. Never invent.
        Then write the page. Sections, in this order, each only if you have something true to say: "What it does" (its job and the problem it solves), "Public interface" (the types and functions others call, with where they live), \
        "How it works" (the main flow step by step, naming the functions in order), "State and data" (what it stores, owns or caches, and its invariants), "Who uses it" (callers and what they rely on), \
        "Gotchas" (surprising behaviour, hidden coupling, things a newcomer would get wrong; each backed by a file), "Tests" (where they are, what they cover, how to run them). Each body under 140 words; use lists and short sentences.
        The page also needs: a diagram of its inside (4 to 10 nodes: the main types or stages, with the flow between them) and, where it has neighbours, its callers and dependencies as nodes of kind "existing"; \
        8 to 20 key files with a role each, covering every area above; the commands to build and test it that you verified; the terms the code uses for its concepts; and "related" naming other pages.

        Answer with ONE JSON object and nothing else (no code fence), with exactly one page, shaped like this:
        \(wikiSchema)
        Use group "Packages" and the title "\(item.title)".
        """, stdin: "")
    }

    static func wikiOverview(repoName: String, inv: RepoInventory, summaries: [String]) -> Prompt {
        Prompt(instructions: """
        You are writing the top-level pages of the wiki for the repository "\(repoName)". The package pages are already written by other engineers; their summaries are below. Your pages tie them together.

        \(brief(inv, repoName: repoName))

        What each package page says:
        \(summaries.joined(separator: "\n"))

        Read the README and docs, the build files, CI configuration, scripts and the entry points of the main programs. Verify every command, path and name before you write it; leave out what you could not verify. Never invent.
        Write these pages, in this order, and no others:
        1. "Overview" (group ""): what the project is, who uses it and what for, the mental model in one paragraph, facts (languages, size, entry points, how to test), a diagram of the main parts (at most 12 nodes; group related packages into one node and name them in its note; edges say what flows), and a "Read next" list in related.
        2. "Architecture" (group ""): the diagram of how the parts fit at runtime; sections for the 3 to 5 most important flows end to end (a request, a job, a payment, whatever this system does), each step naming the package and function; where state lives; the boundaries between packages and which way dependencies point; key files.
        3. "Getting started" (group ""): the commands to install, build, run and test that you verified, each with a note; prerequisites; the first things to read.
        4. "Glossary" (group ""): the terms of the domain and of the code (up to 40), one line each, accurate.
        5. "Development workflow" (group "How to contribute"): branching, CI checks, code style rules and tooling the repository actually uses, how to add a package or feature in the way the existing ones were added.
        6. "Testing" (group "How to contribute"): the kinds of tests, where they live, how to run all of them and one package, fixtures, what is not covered.

        Answer with ONE JSON object and nothing else (no code fence), shaped like this:
        \(wikiSchema)
        """, stdin: "")
    }
}

// MARK: Build

public enum WikiBuilder {
    public struct Built: Sendable { public var pages: [WikiPage]; public var model: String?; public var cost: Double; public var failures: [String] }

    /// A page made only from the inventory, for a package whose agent didn't answer. It says so.
    static func stub(_ item: WikiPlanItem, modules: [RepoInventory.Module]) -> WikiPage {
        var p = WikiPage(group: item.group, title: item.title)
        p.summary = "An agent did not write this page, so it lists only what the app found. Refresh the wiki to try again."
        p.sections = []
        p.facts = [.init(label: "Files", value: String(modules.reduce(0) { $0 + $1.files.count })), .init(label: "Lines", value: String(modules.reduce(0) { $0 + $1.lines }))]
        p.files = modules.flatMap { m in m.areas.flatMap { a in a.sample.prefix(2).map { WikiPage.File(path: $0, role: a.path == "(top level)" ? "" : a.path) } } }.prefix(14).map { $0 }
        return p
    }

    /// Keeps only the file paths that exist, and says how many were dropped. Folders count when any tracked file is inside them.
    static func verify(_ pages: [WikiPage], files: Set<String>) -> (pages: [WikiPage], dropped: Int) {
        var dropped = 0
        let folders: Set<String> = Set(files.flatMap { f -> [String] in
            var out = [String](), parts = f.split(separator: "/").map(String.init); parts.removeLast()
            while !parts.isEmpty { out.append(parts.joined(separator: "/")); parts.removeLast() }
            return out
        })
        let out = pages.map { p -> WikiPage in
            var q = p
            q.files = p.files.filter { f in
                let path = f.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).replacingOccurrences(of: "./", with: "")
                let ok = files.contains(path) || folders.contains(path)
                if !ok { dropped += 1 }
                return ok
            }
            return q
        }
        return (out, dropped)
    }

    /// The page that says what the wiki covers and what it doesn't. Made by the app, not an agent.
    static func coverage(inv: RepoInventory, pages: [WikiPage], titles: [String: String], dropped: Int, failures: [String]) -> WikiPage {
        var p = WikiPage(group: "Reference", title: "Coverage")
        let covered = inv.modules.filter { titles[$0.path + "|" + $0.name] != nil }
        let coveredFiles = covered.reduce(0) { $0 + $1.files.count }
        let all = max(inv.modules.reduce(0) { $0 + $1.files.count }, 1)
        p.summary = "What this wiki covers, worked out from the repository's files rather than from what an agent said."
        p.facts = [.init(label: "Packages", value: "\(covered.count) of \(inv.modules.count)"), .init(label: "Files covered", value: "\(coveredFiles * 100 / all)%"),
                   .init(label: "Pages", value: String(pages.count)), .init(label: "Code", value: "\(inv.totalLines.formatted()) lines")]
        p.files = inv.modules.sorted { $0.lines > $1.lines }.map { m in
            WikiPage.File(path: m.path.isEmpty ? "." : m.path, role: "\(m.name): \(m.files.count) files, \(m.lines.formatted()) lines. " + (titles[m.path + "|" + m.name].map { "Page: \($0)" } ?? "No page"))
        }
        var notes = [String]()
        if !failures.isEmpty { notes.append("These pages could not be written by an agent and show only a file list: " + failures.joined(separator: ", ") + ".") }
        if dropped > 0 { notes.append("\(dropped) file reference\(dropped == 1 ? "" : "s") written by agents pointed at files that do not exist and \(dropped == 1 ? "was" : "were") removed.") }
        if !inv.unassigned.isEmpty { notes.append("\(inv.unassigned.count) files sit outside every package (scripts, configuration, docs at the top level). The Overview and Getting started pages cover them.") }
        if notes.isEmpty { notes.append("Every package has a page and every file reference was checked against the repository.") }
        p.sections = [.init(title: "Checks", body: notes.map { "- " + $0 }.joined(separator: "\n"))]
        return p
    }

    /// Plans from the inventory, writes a page per package side by side (a few at a time), then the overview pages from their summaries.
    public static func build(repo: URL, repoName: String, provider: ScanProvider, budgetUSD: Double, onEvent: @escaping @Sendable (JobEvent) -> Void) async throws -> Built {
        func say(_ t: String) { onEvent(JobEvent(kind: .said, lane: nil, title: "Wiki", text: t)) }
        let inv = await RepoInventory.scan(repo: repo, repoName: repoName)
        guard !inv.allFiles.isEmpty else { throw AgentScanError.failed("No tracked files were found in this repository.") }
        let plan = WikiPlan.items(inv)
        say("Found \(inv.modules.count) packages in \(inv.allFiles.count) files. Writing \(plan.count) package pages, then the overview.")
        let byKey = Dictionary(inv.modules.map { ($0.path + "|" + $0.name, $0) }, uniquingKeysWith: { a, _ in a })

        struct Out: Sendable { let item: WikiPlanItem; let page: WikiPage?; let model: String?; let cost: Double }
        var outs = [Out]()
        var next = 0
        let width = 4
        try await withThrowingTaskGroup(of: Out.self) { group in
            func launch() {
                guard next < plan.count else { return }
                let item = plan[next]; next += 1
                group.addTask {
                    let mods = item.modules.compactMap { byKey[$0] }
                    var cost = 0.0, model: String?
                    for attempt in 0..<2 {
                        do {
                            let r = try await JobRunner.run(JobPrompts.wikiModule(repoName: repoName, item: item, modules: mods, inv: inv), kind: .wiki, repo: repo, provider: provider,
                                                            budgetUSD: budgetUSD, lane: item.title, onEvent: onEvent)
                            cost += r.cost ?? 0; model = r.model
                            if var page = try WikiPages.parse(r.text).first {
                                page = WikiPage(group: item.group, title: item.title, summary: page.summary, facts: page.facts, nodes: page.nodes, links: page.links, sections: page.sections,
                                                files: page.files, commands: page.commands, terms: page.terms, related: page.related)
                                return Out(item: item, page: page, model: model, cost: cost)
                            }
                        } catch { if case .noKey? = (error as? AgentScanError) { break }; if attempt == 1 { break } }
                    }
                    return Out(item: item, page: nil, model: model, cost: cost)
                }
            }
            for _ in 0..<min(width, plan.count) { launch() }
            while let o = try await group.next() { outs.append(o); say("\(o.page == nil ? "Could not write" : "Wrote") \(o.item.title) (\(outs.count) of \(plan.count))."); launch() }
        }
        guard outs.contains(where: { $0.page != nil }) else { throw AgentScanError.failed("No agent could write a package page. Check the model and key in Settings.") }

        var pages = [WikiPage](), failures = [String](), titles = [String: String]()
        var model = outs.compactMap(\.model).first, cost = outs.reduce(0) { $0 + $1.cost }
        for o in outs.sorted(by: { (byKey[$0.item.modules[0]]?.lines ?? 0) > (byKey[$1.item.modules[0]]?.lines ?? 0) }) {
            let mods = o.item.modules.compactMap { byKey[$0] }
            if let p = o.page { pages.append(p) } else { pages.append(stub(o.item, modules: mods)); failures.append(o.item.title) }
            for k in o.item.modules { titles[k] = o.item.title }
        }
        // Modules that depend on each other link to each other's pages.
        let titleOfName = Dictionary(inv.modules.compactMap { m in titles[m.path + "|" + m.name].map { (m.name, $0) } }, uniquingKeysWith: { a, _ in a })
        for i in pages.indices {
            let mods = plan.first { $0.title == pages[i].title }?.modules.compactMap { byKey[$0] } ?? []
            let linked = mods.flatMap(\.deps).compactMap { titleOfName[$0] }.filter { $0 != pages[i].title }
            pages[i].related = Array(NSOrderedSet(array: pages[i].related + linked)).compactMap { $0 as? String }.prefix(6).map { $0 }
        }

        say("Writing the overview, architecture and guides from the package pages.")
        let summaries = pages.map { "- \($0.title): \($0.summary)" + ($0.files.isEmpty ? "" : " Key files: " + $0.files.prefix(3).map(\.path).joined(separator: ", ")) }
        var top = [WikiPage]()
        do {
            let r = try await JobRunner.run(JobPrompts.wikiOverview(repoName: repoName, inv: inv, summaries: summaries), kind: .wiki, repo: repo, provider: provider, budgetUSD: budgetUSD, lane: "Overview", onEvent: onEvent)
            cost += r.cost ?? 0; model = model ?? r.model
            top = try WikiPages.parse(r.text)
        } catch { failures.append("Overview and guides") }
        // The glossary also gets every term the package pages defined.
        var seen = Set<String>(), terms = [WikiPage.Term]()
        for t in (top.first { $0.title == "Glossary" }?.terms ?? []) + pages.flatMap(\.terms) where seen.insert(t.term.lowercased()).inserted { terms.append(t) }
        if let gi = top.firstIndex(where: { $0.title == "Glossary" }) { top[gi].terms = Array(terms.prefix(80)) }
        let order = ["Overview": 0, "Architecture": 1, "Getting started": 2, "Glossary": 3]
        top.sort { (order[$0.title] ?? 9, $0.title) < (order[$1.title] ?? 9, $1.title) }
        let front = top.filter { order[$0.title] != nil }, back = top.filter { order[$0.title] == nil }

        var all = front + pages + back
        let checked = verify(all, files: Set(inv.allFiles))
        all = checked.pages
        all.append(coverage(inv: inv, pages: all, titles: titles, dropped: checked.dropped, failures: failures))
        return Built(pages: all, model: model, cost: cost, failures: failures)
    }
}
