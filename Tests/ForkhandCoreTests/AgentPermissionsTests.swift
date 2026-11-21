import XCTest
@testable import ForkhandCore

final class AgentPermissionsTests: XCTestCase {
    func testACommandBecomesABashRuleThatAllowsItsArguments() {
        XCTAssertEqual(AgentPermissions.rule(from: "git fetch"), "Bash(git fetch:*)")
        XCTAssertEqual(AgentPermissions.rule(from: "  swift build  "), "Bash(swift build:*)")
        XCTAssertEqual(AgentPermissions.rule(from: "Bash(git merge:*)"), "Bash(git merge:*)", "a rule already in tool form is kept")
        XCTAssertEqual(AgentPermissions.rule(from: "Edit"), "Edit")
        XCTAssertEqual(AgentPermissions.rule(from: "WebFetch(domain:docs.swift.org)"), "WebFetch(domain:docs.swift.org)")
        XCTAssertEqual(AgentPermissions.rule(from: "mcp__docs__search"), "mcp__docs__search")
    }

    func testThingsThatAreNotOneCommandAreNotRules() {
        XCTAssertNil(AgentPermissions.rule(from: ""))
        XCTAssertNil(AgentPermissions.rule(from: "   "))
        XCTAssertNil(AgentPermissions.rule(from: "git fetch && git merge"), "a chain is two commands")
        XCTAssertNil(AgentPermissions.rule(from: "cat a | sh"))
        XCTAssertNil(AgentPermissions.rule(from: "echo $(whoami)"))
        XCTAssertNil(AgentPermissions.rule(from: "a\nb"))
    }

    func testRulesAreReadFromAPastedBlock() {
        let text = "git fetch\nBash(git merge:*), Edit\n\n git fetch \nBash(npm run test:unit, lint)"
        XCTAssertEqual(AgentPermissions.rules(from: text), ["Bash(git fetch:*)", "Bash(git merge:*)", "Edit", "Bash(npm run test:unit, lint)"],
                       "commas inside parentheses stay, repeats go")
    }

    func testBroadAndOutwardRulesAreFlagged() {
        XCTAssertNotNil(AgentPermissions.caution(for: "Bash"))
        XCTAssertNotNil(AgentPermissions.caution(for: "Bash(sudo:*)"))
        XCTAssertNotNil(AgentPermissions.caution(for: "Bash(rm:*)"))
        XCTAssertNotNil(AgentPermissions.caution(for: "Bash(git push:*)"))
        XCTAssertNotNil(AgentPermissions.caution(for: "Bash(git reset:*)"))
        XCTAssertNil(AgentPermissions.caution(for: "Bash(git fetch:*)"))
        XCTAssertNil(AgentPermissions.caution(for: "Edit"))
        XCTAssertFalse(AgentPermissions.suggestions.contains { AgentPermissions.caution(for: $0.rule) != nil }, "nothing offered by default needs a warning")
    }

    func testARunGetsTheAppsRulesThenTheAgentsThenItsOwnWithoutRepeats() {
        let g = AgentPermissions(allow: ["Bash(git fetch:*)", "Edit"])
        let a = AgentPermissions(allow: ["Bash(git merge:*)", "Edit"])
        let r = AgentPermissions.effective(global: g, agent: a, run: JobGrants(allow: ["Bash(git merge:*)", "Bash(swift build:*)"]))
        XCTAssertEqual(r.allow, ["Bash(git fetch:*)", "Edit", "Bash(git merge:*)", "Bash(swift build:*)"])
        XCTAssertFalse(r.yolo)
        XCTAssertTrue(AgentPermissions.effective(global: AgentPermissions(yolo: true), agent: nil, run: .none).yolo, "the app's YOLO reaches every run")
        XCTAssertTrue(AgentPermissions.effective(global: g, agent: AgentPermissions(yolo: true), run: .none).yolo, "an agent's own YOLO reaches its runs")
        XCTAssertFalse(AgentPermissions.effective(global: g, agent: AgentPermissions(yolo: false), run: .none).yolo)
        XCTAssertTrue(AgentPermissions.effective(global: .none, agent: nil, run: JobGrants(yolo: true)).yolo, "an approval for one run still holds")
    }

    func testAnAgentSavedBeforePermissionsExistedStillLoads() throws {
        let old = #"{"id":"x","name":"X","icon":"hammer","summary":"s","instructions":"i","canEdit":true}"#
        let a = try JSONDecoder().decode(FactoryAgent.self, from: Data(old.utf8))
        XCTAssertNil(a.permissions)
        var b = a; b.permissions = AgentPermissions(allow: ["Edit"], yolo: true)
        let back = try JSONDecoder().decode(FactoryAgent.self, from: JSONEncoder().encode(b))
        XCTAssertEqual(back.permissions, b.permissions)
    }
}
