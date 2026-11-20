import Foundation

/// How well a repository lets an agent work without a person: eight categories, each a handful of yes/no checks read from the files.
public struct ReadinessReport: Sendable {
    public struct Check: Sendable, Hashable { public var title: String; public var passed: Bool }
    public struct Category: Sendable, Identifiable {
        public var title: String
        public var checks: [Check]
        public var id: String { title }
        public var passed: Int { checks.filter(\.passed).count }
        /// 1 to 5: one level for being present at all, one more for each of four checks passed.
        public var level: Int { min(5, 1 + passed) }
        public var missing: [Check] { checks.filter { !$0.passed } }
    }
    public var categories: [Category]
    public var level: Int { categories.isEmpty ? 1 : max(1, categories.map(\.level).reduce(0, +) / categories.count) }
    /// Progress to the next level: the share of the checks still needed that are already passed.
    public var progress: Double {
        let total = categories.map { $0.checks.count }.reduce(0, +), done = categories.map(\.passed).reduce(0, +)
        return total == 0 ? 0 : Double(done) / Double(total)
    }
    /// What to do first: unmet checks from the weakest categories.
    public func nextSteps(_ n: Int = 3) -> [(category: String, check: String)] {
        categories.sorted { $0.level < $1.level }.flatMap { c in c.missing.map { (c.title, $0.title) } }.prefix(n).map { $0 }
    }
}

public enum Readiness {
    static let skip: Set<String> = [".git", "node_modules", ".build", "target", "dist", "build", "vendor", ".venv", "Pods", "DerivedData"]

    public static func scan(_ url: URL, maxFiles: Int = 20_000) -> ReadinessReport {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: url.path.withCString { p in realpath(p, nil).map { String(cString: $0) } } ?? url.path)
        var files: [String] = []
        var sizes: [String: Int] = [:]
        if let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsPackageDescendants]) {
            for case let u as URL in e {
                if skip.contains(u.lastPathComponent) { e.skipDescendants(); continue }
                guard files.count < maxFiles, (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                let rel = String(u.path.dropFirst(root.path.count + 1)); files.append(rel)
                sizes[rel] = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            }
        }
        return evaluate(files: files, sizes: sizes) { rel in try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8) }
    }

    /// Pure: the file list and a way to read a file. Split out so it can be tested without a disk.
    public static func evaluate(files: [String], sizes: [String: Int] = [:], read: (String) -> String?) -> ReadinessReport {
        let lower = files.map { $0.lowercased() }
        func has(_ names: String...) -> Bool { names.contains { n in lower.contains { $0 == n.lowercased() || $0.hasSuffix("/" + n.lowercased()) } } }
        func under(_ prefixes: String...) -> Bool { prefixes.contains { p in lower.contains { $0.hasPrefix(p.lowercased()) || $0.contains("/" + p.lowercased()) } } }
        func any(_ f: (String) -> Bool) -> Bool { lower.contains(where: f) }
        let workflows = files.filter { $0.hasPrefix(".github/workflows/") || $0 == ".gitlab-ci.yml" || $0.hasPrefix(".circleci/") }
        let ci = workflows.compactMap(read).joined(separator: "\n").lowercased()
        let manifests = ["package.json", "Cargo.toml", "Package.swift", "pyproject.toml", "go.mod", "requirements.txt", "Gemfile", "build.gradle", "pom.xml"]
            .filter { m in files.contains { $0 == m || $0.hasSuffix("/" + m) } }.compactMap(read).joined(separator: "\n").lowercased()
        let testFiles = files.filter { f in let l = f.lowercased(); return l.contains("test") || l.contains("spec") }.count
        let big = sizes.filter { $0.value > 60_000 && !$0.key.hasSuffix(".lock") && !$0.key.contains("lock") && !$0.key.hasSuffix(".json") && !$0.key.hasSuffix(".svg") }.count
        let agentDoc = ["AGENTS.md", "CLAUDE.md"].compactMap { n in files.first { $0 == n || $0.hasSuffix("/" + n) } }.compactMap(read).joined(separator: "\n")
        func cat(_ t: String, _ c: [(String, Bool)]) -> ReadinessReport.Category { .init(title: t, checks: c.map { .init(title: $0.0, passed: $0.1) }) }
        return ReadinessReport(categories: [
            cat("Tests an agent can run", [("A test folder or test files", testFiles > 0), ("A test command in the build file", manifests.contains("\"test\"") || manifests.contains("[dev-dependencies]") || has("Makefile", "justfile") || has("Package.swift") || manifests.contains("pytest")),
                                          ("Tests run in CI", ci.contains("test")), ("At least ten test files", testFiles >= 10)]),
            cat("Checks that run fast", [("A CI workflow", !workflows.isEmpty), ("A task runner (Makefile, justfile or scripts)", has("Makefile", "justfile", "Taskfile.yml") || under("scripts/")),
                                         ("Checks that run before a commit", has(".pre-commit-config.yaml", "lefthook.yml") || under(".husky/")), ("CI caches dependencies", ci.contains("cache"))]),
            cat("Lint and types", [("A linter configuration", any { $0.contains("eslint") || $0.contains("ruff") || $0.contains("clippy") || $0.contains("swiftlint") || $0.contains("golangci") || $0.contains("biome") }),
                                   ("A formatter configuration", has(".prettierrc", "rustfmt.toml", ".editorconfig", ".swift-format") || any { $0.contains("prettier") }),
                                   ("Type checking set up", has("tsconfig.json", "mypy.ini", "pyrightconfig.json") || has("Cargo.toml", "Package.swift", "go.mod")),
                                   ("Lint runs in CI", ci.contains("lint") || ci.contains("clippy") || ci.contains("eslint") || ci.contains("ruff"))]),
            cat("Agent instructions", [("AGENTS.md or CLAUDE.md", !agentDoc.isEmpty), ("Instructions longer than 20 lines", agentDoc.split(separator: "\n").count > 20),
                                      ("A README", has("README.md", "README")), ("Agent settings or skills in the repo", under(".claude/", ".cursor/", ".agents/"))]),
            cat("Setup that reproduces", [("A lockfile", any { $0.hasSuffix("package-lock.json") || $0.hasSuffix("pnpm-lock.yaml") || $0.hasSuffix("yarn.lock") || $0.hasSuffix("cargo.lock") || $0.hasSuffix("package.resolved") || $0.hasSuffix("poetry.lock") || $0.hasSuffix("go.sum") || $0.hasSuffix("uv.lock") }),
                                      ("A dev container, Dockerfile or toolchain file", has("Dockerfile", ".tool-versions", "flake.nix", "rust-toolchain.toml", ".nvmrc", ".python-version", ".swift-version") || under(".devcontainer/")),
                                      ("A setup or bootstrap script", any { $0.contains("setup") || $0.contains("bootstrap") }), ("An example environment file", has(".env.example", ".env.sample"))]),
            cat("Modules with small interfaces", [("Source split across folders", Set(files.compactMap { $0.split(separator: "/").dropLast().first.map(String.init) }).count >= 3), ("No source file over 60 KB", big == 0),
                                                  ("Architecture notes", has("ARCHITECTURE.md") || under("docs/")), ("Decision records", under("docs/adr", "adr/", "docs/decisions"))]),
            cat("Security checks", [("Dependency updates automated", has("dependabot.yml", "renovate.json", ".renovaterc")), ("Owners or a security policy", has("CODEOWNERS", "SECURITY.md")),
                                    ("Code or secret scanning", ci.contains("codeql") || ci.contains("gitleaks") || ci.contains("audit") || ci.contains("trivy") || has(".gitleaks.toml")),
                                    ("Secrets kept out of git", (read(".gitignore") ?? "").contains(".env"))]),
            cat("Logs an agent can read", [("A logging or tracing library", ["tracing", "winston", "pino", "logging", "structlog", "zap", "logrus", "oslog", "serilog"].contains { manifests.contains($0) }),
                                           ("A runbook or debugging doc", any { $0.contains("runbook") || $0.contains("debug") || $0.contains("troubleshoot") }),
                                           ("A place where logs are written or documented", under("logs/") || agentDoc.lowercased().contains("log")), ("Metrics or tracing configured", manifests.contains("opentelemetry") || manifests.contains("prometheus"))])
        ])
    }
}
