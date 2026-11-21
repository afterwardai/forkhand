import Foundation

public enum RiskCategory: String, Sendable, CaseIterable {
    case migration = "Database", security = "Auth and secrets", api = "Public API", infra = "Infrastructure",
         dependency = "Dependencies", core = "Code", tests = "Tests", docs = "Docs", generated = "Generated"
}

/// One changed file, scored by how much a reviewer should care.
public struct RiskFile: Identifiable, Sendable, Hashable {
    public var id: String { path }
    public let path: String
    public let additions: Int
    public let deletions: Int
    public let category: RiskCategory
    public let score: Int                // 0–100
    public let reasons: [String]         // short chips: "Migration", "Tests removed", "Large change"
    public var churn: Int { additions + deletions }
}

/// Orders a pull request's files into a reading order: what could hurt most comes first, generated noise last.
/// Judged from paths and line counts alone, so it needs no diff and works the same for agent and human PRs.
public enum RiskRanker {
    public static func rank(_ files: [(path: String, additions: Int, deletions: Int)]) -> [RiskFile] {
        files.map(score).sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.churn != b.churn { return a.churn > b.churn }
            return a.path < b.path
        }
    }

    static func score(_ f: (path: String, additions: Int, deletions: Int)) -> RiskFile {
        let lower = f.path.lowercased()
        let comps = lower.split(separator: "/").map(String.init)
        let name = comps.last ?? lower
        let ext = (name as NSString).pathExtension
        let churn = f.additions + f.deletions
        // Whole words only: "sdk-internal" is not "sdk", "authors.md" is not "auth", a `db` crate is not a migration.
        let words = Set(lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        func hasWord(_ w: [String]) -> Bool { w.contains { words.contains($0) } }

        var category = RiskCategory.core
        var base = 50
        var reasons: [String] = []

        let isTest = comps.contains(where: { ["test", "tests", "__tests__", "spec", "specs", "e2e"].contains($0) })
            || name.contains("_test.") || name.contains(".test.") || name.contains(".spec.")
        let manifests: Set<String> = ["package.json", "cargo.toml", "go.mod", "pyproject.toml", "requirements.txt", "gemfile",
                                      "pom.xml", "build.gradle", "package.swift"]

        if GeneratedFiles.isGenerated(f.path) {
            category = .generated; base = 4; reasons = ["Generated"]
        } else if hasWord(["migration", "migrations", "migrate"]) || ext == "sql" || name.hasPrefix("schema.") {
            category = .migration; base = 92; reasons = ["Database schema or migration"]
        } else if isTest {
            category = .tests; base = 30
            if f.deletions >= 10 && f.deletions > f.additions * 2 { base = 82; reasons = ["Tests removed or weakened"] }
        } else if manifests.contains(name) {
            category = .dependency; base = 62; reasons = ["Dependency change"]
        } else if hasWord(["auth", "oauth", "secret", "secrets", "token", "tokens", "credential", "credentials", "crypto",
                           "password", "passwords", "permission", "permissions", "rbac", "jwt", "acl"]) {
            category = .security; base = 88; reasons = ["Touches auth or secrets"]
        } else if lower.contains(".github/workflows") || name.hasPrefix("dockerfile") || name.hasPrefix("docker-compose")
                    || name.hasPrefix("compose.y") || name == ".env" || name.hasPrefix(".env.") || ext == "tf"
                    || hasWord(["terraform", "helm", "kubernetes", "k8s", "nginx"]) {
            category = .infra; base = 80; reasons = ["Infrastructure or CI config"]
        } else if comps.contains(where: { ["api", "sdk", "protocol", "proto", "openapi", "swagger", "public"].contains($0) })
                    || ["api", "sdk", "openapi", "swagger"].contains((name as NSString).deletingPathExtension) || ext == "proto" {
            category = .api; base = 74; reasons = ["Public API or protocol"]
        } else if ["md", "mdx", "txt", "rst"].contains(ext) || comps.contains("docs") {
            category = .docs; base = 10
        }

        // Size matters, up to a point.
        var score = base
        if category != .generated {
            score += min(14, Int((log2(Double(churn) + 1) * 1.6).rounded()))
            if churn >= 400 { reasons.append("Large change") }
        }
        return RiskFile(path: f.path, additions: f.additions, deletions: f.deletions, category: category,
                        score: min(score, 100), reasons: reasons)
    }
}
