import XCTest
@testable import ForkhandCore

final class TeamTemplatesTests: XCTestCase {
    private func temp() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("forkhand-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    private func skill(_ root: URL, _ name: String, frontName: String? = nil, extras: [String: String] = [:]) throws {
        let d = root.appendingPathComponent("skills/" + name)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try "---\nname: \(frontName ?? name)\ndescription: does \(name)\n---\n# \(name)\n".write(to: d.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        for (path, body) in extras {
            let f = d.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
            try body.write(to: f, atomically: true, encoding: .utf8)
        }
    }

    func testBothTeamsAreComplete() {
        XCTAssertEqual(TeamTemplates.marketing.map(\.id), ["product-marketer", "conversion-copywriter", "seo-ai-search", "lifecycle-growth"])
        XCTAssertEqual(TeamTemplates.security.map(\.id), ["security-scanner", "security-investigator", "security-revalidator", "security-fixer"])
        XCTAssertTrue(TeamTemplates.marketing.allSatisfy { $0.team == "Marketing" })
        XCTAssertTrue(TeamTemplates.security.allSatisfy { $0.team == "Security" })
        XCTAssertEqual(Set(AgentTemplate.builtIn.map(\.id)).count, AgentTemplate.builtIn.count, "no two templates share an id")
    }

    func testTheSecurityStagesOnlyReadExceptTheFix() {
        XCTAssertEqual(TeamTemplates.security.filter(\.canEdit).map(\.id), ["security-fixer"])
        XCTAssertTrue(TeamTemplates.security.allSatisfy { $0.instructions.contains("data") })
    }

    func testMarketingAgentsShareTheContextFileRuleAndNameRealSkills() {
        for t in TeamTemplates.marketing {
            XCTAssertTrue(t.instructions.contains(".agents/product-marketing.md"), t.id)
            XCTAssertTrue(t.instructions.contains("[NEED:"), t.id)
            XCTAssertFalse(t.skills.isEmpty, t.id)
            XCTAssertTrue(t.skills.allSatisfy(SkillPacks.validName), t.id)
        }
    }

    func testATemplateCarriesItsPlacesToWriteToTheAgent() {
        let a = TeamTemplates.marketing[0].agent(knownSkills: [])
        XCTAssertEqual(a.permissions?.editPaths, [".agents/**", "docs/**"])
        XCTAssertNil(TeamTemplates.marketing[1].agent(knownSkills: []).permissions)
    }

    func testOnlyTheSkillsOnThisMacAreGiven() {
        let known = [AgentSkill(name: "cro", summary: "", path: "/x/cro/SKILL.md", source: .user)]
        XCTAssertEqual(TeamTemplates.marketing[1].agent(knownSkills: known).skills, ["cro"])
    }

    func testAPackPlanSeparatesNewPresentAndIgnored() throws {
        let root = try temp(); defer { try? FileManager.default.removeItem(at: root) }
        try skill(root, "cro"); try skill(root, "emails"); try skill(root, "Bad_Name"); try skill(root, "wrong-name", frontName: "other")
        let plan = SkillPacks.plan(repoRoot: root, folder: "skills", installed: ["emails"])
        XCTAssertEqual(plan.install.map(\.name), ["cro"])
        XCTAssertEqual(plan.present, ["emails"])
        XCTAssertEqual(plan.ignored.sorted(), ["Bad_Name", "wrong-name"])
    }

    func testInstallingCopiesInstructionsAndNotesButNothingRunnable() throws {
        let root = try temp(), home = try temp(); defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: home) }
        try skill(root, "tracking", extras: ["references/google.md": "notes", "references/img.png": "x", "scripts/run.py": "print()", "assets/a.js": "1", "evals/e.json": "{}"])
        let item = try XCTUnwrap(SkillPacks.plan(repoRoot: root, folder: "skills", installed: []).install.first)
        try SkillPacks.install(item, into: home)
        let fm = FileManager.default, base = home.appendingPathComponent("tracking")
        XCTAssertTrue(fm.fileExists(atPath: base.appendingPathComponent("SKILL.md").path))
        XCTAssertTrue(fm.fileExists(atPath: base.appendingPathComponent("references/google.md").path))
        XCTAssertFalse(fm.fileExists(atPath: base.appendingPathComponent("references/img.png").path))
        XCTAssertFalse(fm.fileExists(atPath: base.appendingPathComponent("scripts").path))
        XCTAssertFalse(fm.fileExists(atPath: base.appendingPathComponent("assets").path))
        XCTAssertFalse(fm.fileExists(atPath: base.appendingPathComponent("evals").path))
    }

    func testInstallingNeverReplacesASkillYouHave() throws {
        let root = try temp(), home = try temp(); defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: home) }
        try skill(root, "cro")
        let mine = home.appendingPathComponent("cro")
        try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: true)
        try "mine".write(to: mine.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        try SkillPacks.install(SkillPacks.Item(name: "cro", source: root.appendingPathComponent("skills/cro")), into: home)
        XCTAssertEqual(try String(contentsOf: mine.appendingPathComponent("SKILL.md"), encoding: .utf8), "mine")
    }

    func testAPackCannotNameAFolderOutsideTheSkillsFolder() {
        XCTAssertFalse(SkillPacks.validName("../evil"))
        XCTAssertFalse(SkillPacks.validName("a/b"))
        XCTAssertFalse(SkillPacks.validName(""))
        XCTAssertTrue(SkillPacks.validName("ai-seo"))
    }

    func testEachGoalPresetNamesTheAgentsOfItsTeam() throws {
        let sec = try XCTUnwrap(GoalPresets.all.first { $0.id == "security-sweep" })
        for t in TeamTemplates.security { XCTAssertTrue(sec.prompt.contains(t.name), t.name) }
        let mkt = try XCTUnwrap(GoalPresets.all.first { $0.id == "marketing-audit" })
        for t in TeamTemplates.marketing { XCTAssertTrue(mkt.prompt.contains(t.name), t.name) }
    }

    func testASkillWhoseFirstBytesEndMidCharacterIsStillRead() throws {
        let root = try temp(); defer { try? FileManager.default.removeItem(at: root) }
        let d = root.appendingPathComponent("skills/long-one"); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        // Front matter, then text that puts a three-byte character across the 4000th byte.
        let pad = String(repeating: "a", count: 4000 - 80)
        try ("---\nname: long-one\ndescription: x\n---\n" + pad + "\u{2014}\u{2014}\u{2014}\n").write(to: d.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        XCTAssertEqual(SkillPacks.plan(repoRoot: root, folder: "skills", installed: []).install.map(\.name), ["long-one"])
        XCTAssertEqual(AgentSkills.scan(home: root.appendingPathComponent("none"), repo: nil).count, 0)
    }
}
