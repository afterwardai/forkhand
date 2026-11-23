import Foundation

/// A set of skills published in a git repository, which can be added to this Mac's skills folder so agents can use them.
public struct SkillPack: Identifiable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let summary: String
    public let repo: String             // the https address to clone
    public let license: String
    public let folder: String           // where the skills are inside the repository
    public init(id: String, name: String, summary: String, repo: String, license: String, folder: String = "skills") {
        self.id = id; self.name = name; self.summary = summary; self.repo = repo; self.license = license; self.folder = folder
    }

    public static let marketing = SkillPack(id: "marketingskills", name: "Marketing skills",
        summary: "53 skills for conversion, copy, SEO, email, pricing, launches and growth, by Corey Haines.",
        repo: "https://github.com/coreyhaines31/marketingskills.git", license: "MIT")
}

public enum SkillPacks {
    public struct Item: Sendable, Equatable { public let name: String; public let source: URL }
    public struct Plan: Sendable, Equatable {
        public var install: [Item] = []
        /// Already in your skills folder: left exactly as they are.
        public var present: [String] = []
        /// Folders that are not a skill of the shape agents expect (no SKILL.md, or a name that is not the folder's).
        public var ignored: [String] = []
    }

    /// Lower-case words joined by single hyphens, as skill folder names are. Anything else is refused, so a pack cannot write outside the skills folder.
    public static func validName(_ n: String) -> Bool {
        !n.isEmpty && n.count <= 64 && n.range(of: #"^[a-z0-9]+(-[a-z0-9]+)*$"#, options: .regularExpression) != nil
    }

    /// What adding a pack would do, from a copy of its repository.
    public static func plan(repoRoot: URL, folder: String, installed: Set<String>) -> Plan {
        var plan = Plan()
        let dir = repoRoot.appendingPathComponent(folder)
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
        for n in names {
            let skill = dir.appendingPathComponent(n)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: skill.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let file = skill.appendingPathComponent("SKILL.md")
            guard validName(n), let data = try? Data(contentsOf: file),
                  AgentSkills.parse(AgentSkills.head(of: data), folder: n).name == n else { plan.ignored.append(n); continue }
            if installed.contains(n) { plan.present.append(n) } else { plan.install.append(Item(name: n, source: skill)) }
        }
        return plan
    }

    /// Copies one skill: its SKILL.md and its `references` folder of notes. Scripts, assets and test files are left behind, because a skill is instructions
    /// and this does not bring anything an agent could run. Never replaces a skill that is already there.
    public static func install(_ item: Item, into skillsFolder: URL) throws {
        let fm = FileManager.default
        guard validName(item.name) else { return }
        let target = skillsFolder.appendingPathComponent(item.name)
        guard !fm.fileExists(atPath: target.path) else { return }
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        try fm.copyItem(at: item.source.appendingPathComponent("SKILL.md"), to: target.appendingPathComponent("SKILL.md"))
        let refs = item.source.appendingPathComponent("references")
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: refs.path, isDirectory: &isDir), isDir.boolValue { try copyNotes(from: refs, to: target.appendingPathComponent("references")) }
    }

    /// Markdown and plain text only, no links followed.
    private static func copyNotes(from src: URL, to dst: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dst, withIntermediateDirectories: true)
        for name in try fm.contentsOfDirectory(atPath: src.path) {
            let from = src.appendingPathComponent(name), to = dst.appendingPathComponent(name)
            let attrs = try fm.attributesOfItem(atPath: from.path)
            if attrs[.type] as? FileAttributeType == .typeSymbolicLink { continue }
            if attrs[.type] as? FileAttributeType == .typeDirectory { try copyNotes(from: from, to: to); continue }
            if ["md", "txt"].contains(from.pathExtension.lowercased()) { try fm.copyItem(at: from, to: to) }
        }
    }
}
