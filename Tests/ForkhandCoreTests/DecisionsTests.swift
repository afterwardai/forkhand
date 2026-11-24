import XCTest
@testable import ForkhandCore

final class DecisionsTests: XCTestCase {
    func testAQuestionIsSplitFromItsRecommendation() {
        let s = DecisionQueue.split("Where is the survey? The file is not in this worktree. I recommend the researcher writes it here, then I run just docs.")
        XCTAssertEqual(s.ask, "Where is the survey? The file is not in this worktree.")
        XCTAssertEqual(s.recommendation, "the researcher writes it here, then I run just docs")
    }

    func testAQuestionWithoutARecommendationIsKeptWhole() {
        let s = DecisionQueue.split("Which branch should I use?")
        XCTAssertEqual(s.ask, "Which branch should I use?")
        XCTAssertNil(s.recommendation)
    }

    func testAnEmptyRecommendationIsNotOne() {
        XCTAssertNil(DecisionQueue.split("Ready? I recommend ").recommendation)
    }

    func testAHeadlineIsTheFirstSentenceCutAtAWord() {
        XCTAssertEqual(DecisionQueue.headline("Where is the survey? It is missing."), "Where is the survey?")
        let long = String(repeating: "word ", count: 40)
        let h = DecisionQueue.headline(long)
        XCTAssertTrue(h.hasSuffix("…"))
        XCTAssertLessThanOrEqual(h.count, 92)
    }

    func testBlockedTasksPlansAndRefusalsAreAllInTheQueueInOrder() {
        var held = FactoryTask(title: "Apply edits", job: "agent:engineer", brief: .init(what: "x"))
        held.state = .blocked; held.hold = .needsInput; held.question = "Can I merge? I recommend yes."
        var approval = FactoryTask(title: "Plan", job: "agent:engineer", brief: .init(what: "x"))
        approval.state = .blocked; approval.hold = .awaitingApproval      // approvals of a single run are not this queue's
        var goal = FactoryGoal(prompt: "Do a thing"); goal.state = .awaitingApproval
        var run = JobRun(kind: .custom, prNumber: nil, title: "Fix"); run.status = .done
        run.denials = [PermissionDenial(tool: "Bash", command: "git fetch origin main")]

        let q = DecisionQueue.build(tasks: [held, approval], goals: [goal], runs: [run], agentName: { _ in "Software Engineer" })
        XCTAssertEqual(q.map(\.kind), [.plan, .question, .permission])
        XCTAssertEqual(q[1].recommendation, "yes")
        XCTAssertEqual(q[1].agent, "Software Engineer")
        XCTAssertEqual(q[2].rule, "Bash(git fetch:*)")
    }

    func testTheSameRefusalFromSeveralRunsIsOneDecision() {
        func run(_ n: Int) -> JobRun {
            var r = JobRun(kind: .custom, prNumber: n, title: "Fix #\(n)"); r.status = .done
            r.denials = [PermissionDenial(tool: "Bash", command: "git fetch origin main")]
            return r
        }
        let q = DecisionQueue.build(tasks: [], goals: [], runs: [run(1), run(2), run(3)], agentName: { _ in nil })
        XCTAssertEqual(q.count, 1)
        XCTAssertEqual(q[0].refusals.count, 3)
        XCTAssertTrue(q[0].title.hasPrefix("3 agents"))
    }

    func testARunThatIsStillRunningHasNoDecision() {
        var r = JobRun(kind: .custom, prNumber: nil, title: "x"); r.status = .running
        r.denials = [PermissionDenial(tool: "Bash", command: "git fetch")]
        XCTAssertTrue(DecisionQueue.build(tasks: [], goals: [], runs: [r], agentName: { _ in nil }).isEmpty)
    }
}

final class EditScopeTests: XCTestCase {
    func testAnEditRefusedOnOneFileIsAllowedForThatFileOnly() {
        let d = PermissionDenial(tool: "Edit", command: "/Users/me/inferx/.claude/worktrees/agent-1/docs/research/survey.md")
        XCTAssertEqual(d.rule, "Edit(docs/research/survey.md)")
        XCTAssertEqual(PermissionDenial(tool: "MultiEdit", command: "docs/a.md").rule, "Edit(docs/a.md)")
        XCTAssertEqual(PermissionDenial(tool: "Write", command: "").rule, "Write")
    }

    func testARunLimitedToPathsGetsScopedEditRules() {
        XCTAssertEqual(AgentPermissions.editRules(JobGrants()), ["Edit", "Write"])
        XCTAssertEqual(AgentPermissions.editRules(JobGrants(editPaths: ["docs/**"])), ["Edit(docs/**)", "Write(docs/**)"])
        XCTAssertEqual(AgentPermissions.editRules(JobGrants(yolo: true, editPaths: ["docs/**"])), ["Edit", "Write"], "YOLO skips every check")
    }

    func testOnlyAnAgentsOwnPathsNarrowARun() {
        let agent = AgentPermissions(editPaths: ["docs/**"])
        XCTAssertEqual(AgentPermissions.effective(global: .none, agent: agent, run: JobGrants()).editPaths, ["docs/**"])
        XCTAssertNil(AgentPermissions.effective(global: .none, agent: AgentPermissions(editPaths: []), run: JobGrants()).editPaths)
        XCTAssertNil(AgentPermissions.effective(global: .none, agent: nil, run: JobGrants()).editPaths)
    }

    func testPathsAreCleanedBeforeTheyBecomeRules() {
        XCTAssertEqual(AgentPermissions.cleanPath(" ./docs/** "), "docs/**")
        XCTAssertNil(AgentPermissions.cleanPath("/etc/passwd"))
        XCTAssertNil(AgentPermissions.cleanPath("../secrets"))
        XCTAssertNil(AgentPermissions.cleanPath("docs/(x)"))
        XCTAssertNil(AgentPermissions.cleanPath(""))
    }
}

final class RunTallyTests: XCTestCase {
    private func run(_ daysAgo: Int, status: JobRun.Status = .done, title: String = "x", now: Date) -> JobRun {
        var r = JobRun(kind: .custom, prNumber: nil, title: title)
        r.startedAt = Calendar.current.date(byAdding: .day, value: -daysAgo, to: now)!.addingTimeInterval(3600)
        r.status = status
        return r
    }

    func testRunsAreCountedPerDayAndPerSeries() {
        let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(12 * 3600)
        let runs = [run(0, title: "a", now: now), run(0, title: "a", now: now), run(0, title: "b", now: now), run(2, title: "a", now: now)]
        let t = RunTally.byDay(runs, days: 7, now: now) { $0.title }
        XCTAssertEqual(t.total, 4)
        XCTAssertEqual(t.series, ["a", "b"])
        XCTAssertEqual(t.days.count, 7)
        XCTAssertEqual(t.buckets.filter { $0.series == "a" }.map(\.count).sorted(), [1, 2])
    }

    func testQueuedRunsAndRunsOutsideTheWindowAreLeftOut() {
        let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(12 * 3600)
        let t = RunTally.byDay([run(0, status: .queued, now: now), run(40, now: now), run(1, now: now)], days: 30, now: now) { $0.title }
        XCTAssertEqual(t.total, 1)
    }

    func testTheSmallestSeriesAreFoldedIntoOther() {
        let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(12 * 3600)
        let runs = ["a", "a", "a", "b", "b", "c", "d"].map { run(0, title: $0, now: now) }
        let t = RunTally.byDay(runs, days: 3, now: now, maxSeries: 2) { $0.title }
        XCTAssertEqual(t.series, ["a", "b", "Other"])
        XCTAssertEqual(t.buckets.first { $0.series == "Other" }?.count, 2)
    }
}
