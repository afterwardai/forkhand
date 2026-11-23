import SwiftUI
import ForkhandCore

extension AppState {
    /// The templates of a team, such as "Marketing".
    func templates(inTeam team: String) -> [AgentTemplate] { agentTemplates.filter { $0.team == team } }

    /// The agents of a team already on yours, by name.
    func hired(inTeam team: String) -> [FactoryAgent] {
        let names = Set(templates(inTeam: team).map(\.name))
        return teamAgents.filter { names.contains($0.name) }
    }

    /// Adds every agent of the team that is not on yours yet. What you already have, even changed, is left alone.
    @discardableResult
    func hireTeam(_ team: String) -> Int {
        let have = Set(teamAgents.map(\.name))
        var made = 0
        for t in templates(inTeam: team) where !have.contains(t.name) {
            addAgent(t.agent(knownSkills: agentSkills)); made += 1
        }
        if made > 0 { toast(.success, "\(team) team hired", "\(made) agent\(made == 1 ? "" : "s") added. They are on the Team tab now.") }
        return made
    }

    /// The skills the team's agents name, and how many of them this Mac has.
    func skillCoverage(inTeam team: String) -> (have: Int, total: Int) {
        let names = Set(templates(inTeam: team).flatMap(\.skills))
        return (names.filter { n in agentSkills.contains { $0.name == n } }.count, names.count)
    }

    /// Downloads a pack from its repository and adds the skills you do not have to ~/.claude/skills. Instructions and notes only; nothing that runs.
    func installSkillPack(_ pack: SkillPack) async {
        guard skillPackBusy == nil else { return }
        skillPackBusy = pack.id
        defer { skillPackBusy = nil }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("forkhand-pack-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let clone = await Shell.capture("git", ["clone", "--depth", "1", "--quiet", pack.repo, tmp.path], cwd: FileManager.default.temporaryDirectory, timeout: 240)
        guard clone.status == 0 else {
            toast(.error, "Couldn't download \(pack.name)", String((clone.stderr.isEmpty ? "git clone failed" : clone.stderr).prefix(160))); return
        }
        let skills = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/skills")
        let have = Set(agentSkills.map(\.name))
        let plan = SkillPacks.plan(repoRoot: tmp, folder: pack.folder, installed: have)
        var added = 0, failed = 0
        for item in plan.install {
            do { try SkillPacks.install(item, into: skills); added += 1 } catch { failed += 1 }
        }
        let repoURL = repo?.url
        agentSkills = await Task.detached { AgentSkills.scan(repo: repoURL) }.value
        AgentRoster.skills = agentSkills
        toast(failed == 0 ? .success : .warning, "\(pack.name) added",
              "\(added) new skill\(added == 1 ? "" : "s") in ~/.claude/skills" + (plan.present.isEmpty ? "" : ", \(plan.present.count) you already had left alone") + (failed > 0 ? ", \(failed) failed" : "") + ".")
    }
}
