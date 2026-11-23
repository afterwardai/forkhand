import Foundation

/// A skill on this Mac: a folder with a SKILL.md that says what it is for. An agent you give one to is told to use it.
public struct AgentSkill: Identifiable, Sendable, Hashable {
    public enum Source: String, Sendable { case user = "Yours", project = "This repository" }
    public var id: String { name }
    public let name: String
    public let summary: String
    public let path: String             // the SKILL.md
    public let source: Source
    public init(name: String, summary: String, path: String, source: Source) { self.name = name; self.summary = summary; self.path = path; self.source = source }
}

public enum AgentSkills {
    /// The start of a SKILL.md, enough to read its front matter. Cutting a file at a byte count can split a character, so a broken one at the end is replaced
    /// instead of making the whole skill unreadable.
    public static func head(of data: Data, bytes: Int = 4000) -> String { String(decoding: data.prefix(bytes), as: UTF8.self) }

    /// The name and description from a SKILL.md's front matter. A file without them is named after its folder.
    public static func parse(_ text: String, folder: String) -> (name: String, summary: String) {
        var name = folder, summary = ""
        let lines = text.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return (name, summary) }
        for line in lines.dropFirst() {
            let l = line.trimmingCharacters(in: .whitespaces)
            if l == "---" { break }
            func value(_ key: String) -> String? {
                guard l.hasPrefix(key + ":") else { return nil }
                return l.dropFirst(key.count + 1).trimmingCharacters(in: CharacterSet(charactersIn: " \"'>|"))
            }
            if let v = value("name"), !v.isEmpty { name = v }
            if let v = value("description") { summary = v }
        }
        return (name, String(summary.prefix(300)))
    }

    /// Every skill in your own skills folder and in the repository's, yours first. A repository's skill of the same name wins, as it does for the agent.
    public static func scan(home: URL = FileManager.default.homeDirectoryForCurrentUser, repo: URL?) -> [AgentSkill] {
        func read(_ dir: URL, _ source: AgentSkill.Source) -> [AgentSkill] {
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
            return names.compactMap { n in
                let file = dir.appendingPathComponent(n).appendingPathComponent("SKILL.md")
                guard let data = try? Data(contentsOf: file) else { return nil }
                let p = parse(head(of: data), folder: n)
                return AgentSkill(name: p.name, summary: p.summary, path: file.path, source: source)
            }
        }
        let project = repo.map { read($0.appendingPathComponent(".claude/skills"), .project) } ?? []
        let taken = Set(project.map(\.name))
        return (project + read(home.appendingPathComponent(".claude/skills"), .user).filter { !taken.contains($0.name) }).sorted { $0.name < $1.name }
    }
}

/// Who an agent is, said to a job it runs: its brief, and the skills it was given.
public enum AgentPersona {
    static let open = "<<agent>>", close = "<</agent>>"

    /// What an agent is told about its skills. Skills it was given that aren't on this Mac any more are left out.
    public static func skillsText(_ names: [String], known: [AgentSkill]) -> String {
        let mine = names.compactMap { n in known.first { $0.name == n } }
        guard !mine.isEmpty else { return "" }
        return "You have these skills. Before work that one of them covers, load it with the Skill tool by its name; if you have no Skill tool, read its file. Follow it over your own habits.\n"
            + mine.map { "- \($0.name): \($0.summary.isEmpty ? "see its file" : $0.summary) (\($0.path))" }.joined(separator: "\n")
    }

    /// The note a job carries when you run it as an agent, ahead of anything you ask to change.
    public static func note(for agent: FactoryAgent, known: [AgentSkill], extra: String? = nil) -> String {
        var text = "You are doing this job as the team's \(agent.name). How you work:\n\(agent.instructions)"
        let skills = skillsText(agent.skills ?? [], known: known)
        if !skills.isEmpty { text += "\n\n" + skills }
        if !agent.canEdit { text += "\n\nYou are read-only in this role: report what should change rather than changing it, unless the job itself is to write." }
        return open + text + close + (extra ?? "")
    }

    public static func split(_ note: String) -> (persona: String, rest: String) {
        guard note.hasPrefix(open), let end = note.range(of: close) else { return ("", note) }
        return (String(note[note.index(note.startIndex, offsetBy: open.count)..<end.lowerBound]), String(note[end.upperBound...]))
    }

    /// Whose run this is: the agent you ran it as, the one its task was given to, or the agent whose step it is.
    public static func owner(of run: JobRun, tasks: [FactoryTask]) -> String? {
        if let by = run.by { return by }
        if let tid = run.custom?.templateID, tid.hasPrefix("agent-") { return String(tid.dropFirst(6)) }
        guard let t = run.taskID.flatMap({ id in tasks.first { $0.id == id } }) ?? tasks.first(where: { $0.runIDs.contains(run.id) }) else { return nil }
        return t.assignee ?? (t.job.hasPrefix("agent:") ? String(t.job.dropFirst(6)) : nil)
    }
}

/// A starting point for an agent: a role with its brief, what it may touch, and the jobs, skills and standing work that go with it.
public struct AgentTemplate: Identifiable, Codable, Sendable, Hashable {
    public var id: String
    public var name: String
    public var icon: String
    public var summary: String
    public var instructions: String
    public var canEdit: Bool
    public var jobs: [String] = []
    public var skills: [String] = []
    public var standing: [String] = []
    public var mine: Bool? = nil            // one you saved, as opposed to the ones the app comes with
    public var isMine: Bool { mine ?? false }
    /// The team it belongs to ("Marketing", "Security"), so a whole team can be hired in one step.
    public var team: String? = nil
    /// What the agent may do without asking, such as the only places it may write.
    public var permissions: AgentPermissions? = nil

    public init(id: String, name: String, icon: String, summary: String, instructions: String, canEdit: Bool, jobs: [String] = [], skills: [String] = [], standing: [String] = [],
                team: String? = nil, permissions: AgentPermissions? = nil) {
        self.team = team; self.permissions = permissions
        self.id = id; self.name = name; self.icon = icon; self.summary = summary; self.instructions = instructions; self.canEdit = canEdit
        self.jobs = jobs; self.skills = skills; self.standing = standing
    }

    /// The template as a new agent of yours. Skills the template names that this Mac doesn't have are dropped.
    public func agent(knownSkills: [AgentSkill]) -> FactoryAgent {
        var a = FactoryAgent(id: "", name: name, icon: icon, summary: summary, instructions: instructions, canEdit: canEdit)
        a.custom = true
        a.permissions = permissions
        a.jobs = jobs.isEmpty ? nil : jobs
        let have = skills.filter { n in knownSkills.contains { $0.name == n } }
        a.skills = have.isEmpty ? nil : have
        let work = standing.filter { StandingWork(rawValue: $0).map { canEdit || !$0.needsEdit } ?? false }
        a.standing = work.isEmpty ? nil : work
        return a
    }

    /// An agent saved as a template, to make more like it. Its model, budget and pause are its own and are not part of the template.
    public init(from a: FactoryAgent, id: String) {
        self.init(id: id, name: a.name, icon: a.icon, summary: a.summary, instructions: a.instructions, canEdit: a.canEdit, jobs: a.jobs ?? [], skills: a.skills ?? [], standing: a.standing ?? [])
        mine = true
    }

    private static func of(_ a: FactoryAgent, jobs: [String] = [], skills: [String] = [], standing: [StandingWork] = []) -> AgentTemplate {
        AgentTemplate(id: a.id, name: a.name, icon: a.icon, summary: a.summary, instructions: a.instructions, canEdit: a.canEdit, jobs: jobs, skills: skills, standing: standing.map(\.rawValue))
    }

    /// The ones the app comes with: the four of the team, and roles for the work around pull requests.
    public static let builtIn: [AgentTemplate] = TeamTemplates.marketing + TeamTemplates.security + [
        of(.engineer, jobs: ["implement", "fixCI", "resolveFeedback", "resolveConflicts"], skills: ["incremental-implementation", "test-driven-development"]),
        of(.qa, jobs: ["reviewPR"], skills: ["test-driven-development"]),
        of(.staff, jobs: ["reviewPR", "improveArchitecture"], skills: ["code-review-and-quality", "api-and-interface-design"]),
        of(.researcher, skills: ["research", "spec-driven-development"]),
        AgentTemplate(id: "pr-reviewer", name: "PR Reviewer", icon: "eye", summary: "Reviews pull requests that are waiting on you.", instructions: """
            You review pull requests for the person you work for, before they do. Read every changed line and the code around it. Report what is wrong by severity, with the file and line and the smallest fix, \
            then say plainly whether it is safe to merge. Do not praise, do not restate the diff, and do not report style a formatter would fix. You change no code.
            """, canEdit: false, jobs: ["reviewPR", "visualizePR"], skills: ["code-review-and-quality"], standing: [StandingWork.reviewRequested.rawValue]),
        AgentTemplate(id: "ci-fixer", name: "CI Fixer", icon: "wrench.and.screwdriver", summary: "Gets a red pull request green again.", instructions: """
            You get failing pull requests passing. Read the failing check's output first, find the cause in the code, and fix it with the smallest change that is correct: never by weakening, skipping or deleting a test. \
            Run what you can locally to confirm. Commit with a message that says what was wrong. Do not push.
            """, canEdit: true, jobs: ["fixCI", "resolveConflicts"], skills: ["debugging-and-error-recovery"], standing: [StandingWork.ciFailing.rawValue, StandingWork.conflicts.rawValue]),
        AgentTemplate(id: "security-reviewer", name: "Security Reviewer", icon: "shield", summary: "Reads changes the way an attacker would.", instructions: """
            You look for what an attacker would look for: missing authentication or authorization checks, injection, secrets in code or logs, unsafe input reaching files, shells or queries, and trust placed in data the caller controls. \
            For each finding give the file and line, how it could be exploited in one sentence, and the smallest fix. Report only what you can point to in the code. You change no code.
            """, canEdit: false, jobs: ["reviewPR"]),
        AgentTemplate(id: "docs-writer", name: "Docs Writer", icon: "book", summary: "Keeps the docs in step with the code.", instructions: """
            You keep the documentation true. Read what changed in the code, find every page, README and comment that now says something false or leaves the change out, and correct it in plain words for someone who was not there. \
            Document what the code does, not what it was meant to do. Commit. Do not push.
            """, canEdit: true, jobs: ["writeDescription"], skills: ["documentation-and-adrs"]),
        AgentTemplate(id: "test-writer", name: "Test Writer", icon: "ladybug", summary: "Adds the tests a change is missing.", instructions: """
            You write the tests that are missing. For the code you are pointed at, list the behaviours it promises and the ways it could fail, find which have no test, and add those tests in the style of the ones already there. \
            A test must fail when the behaviour is broken: check that by breaking it. Never change the code under test to make a test pass. Commit. Do not push.
            """, canEdit: true, skills: ["test-driven-development"]),
    ]

    /// The app's templates, then yours. One of yours with the id of a built-in one replaces it.
    public static func all(mine: [AgentTemplate]) -> [AgentTemplate] {
        let ids = Set(mine.map(\.id))
        return builtIn.filter { !ids.contains($0.id) } + mine
    }

    public static func fileURL(base: URL? = nil) -> URL {
        (base ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("forkhand", isDirectory: true)).appendingPathComponent("agent-templates.json")
    }
    public static func load(from url: URL) -> [AgentTemplate] { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([AgentTemplate].self, from: $0) } ?? [] }
    public static func save(_ t: [AgentTemplate], to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(t) { try? data.write(to: url, options: .atomic) }
    }
}
