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

    private func refused(_ n: Int, _ commands: [String]) -> JobRun {
        var r = JobRun(kind: .custom, prNumber: n, title: "Fix #\(n)"); r.status = .done
        r.denials = commands.map { PermissionDenial(tool: "Bash", command: $0) }
        return r
    }

    func testReadOnlyCommandsAreOneDecisionAndTheRestStayApart() {
        let runs = [refused(1, ["git status", "git fetch origin main"]), refused(2, ["git rev-parse HEAD", "grep -r token rs"]), refused(3, ["git status --short"])]
        let q = DecisionQueue.build(tasks: [], goals: [], runs: runs, agentName: { _ in nil })
        let safe = q.filter { !$0.rules.isEmpty }
        XCTAssertEqual(safe.count, 1)
        XCTAssertEqual(safe[0].rules, ["Bash(git rev-parse:*)", "Bash(git status:*)", "Bash(grep:*)"])
        XCTAssertEqual(safe[0].title, "Allow 3 read-only commands for every agent")
        XCTAssertEqual(Set(safe[0].refusals.map(\.command)), ["git status", "git rev-parse HEAD", "grep -r token rs", "git status --short"])
        // git fetch changes the repository, so it is still its own question.
        XCTAssertEqual(q.filter { $0.rule == "Bash(git fetch:*)" }.count, 1)
        XCTAssertEqual(q.count, 2)
    }

    func testASingleReadOnlyCommandIsNotBatched() {
        let q = DecisionQueue.build(tasks: [], goals: [], runs: [refused(1, ["git status"]), refused(2, ["git status"])], agentName: { _ in nil })
        XCTAssertEqual(q.count, 1)
        XCTAssertTrue(q[0].rules.isEmpty)
        XCTAssertEqual(q[0].rule, "Bash(git status:*)")
    }

    func testOnlyCommandsThatCannotWriteAreReadOnly() {
        for ok in ["Bash(git status:*)", "Bash(git diff:*)", "Bash(git log:*)", "Bash(grep:*)", "Bash(cd:*)", "Bash(ls:*)"] { XCTAssertTrue(SafeCommands.isReadOnly(rule: ok), ok) }
        for no in ["Bash(git branch:*)", "Bash(git fetch:*)", "Bash(git merge:*)", "Bash(git switch:*)", "Bash(sed:*)", "Bash(find:*)", "Bash(cat:*)", "Bash(python3:*)", "Edit(a.rs)", "Bash"] { XCTAssertFalse(SafeCommands.isReadOnly(rule: no), no) }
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

final class RunPreviewTests: XCTestCase {
    private func run(_ kind: JobKind, cost: Double, daysAgo: Int = 0, status: JobRun.Status = .done) -> JobRun {
        var r = JobRun(kind: kind, prNumber: 1, title: "x"); r.status = status; r.costUSD = cost
        r.startedAt = Date().addingTimeInterval(Double(-daysAgo) * 86_400)
        return r
    }

    func testTheEstimateIsTheMeanOfRecentRunsOfThatKind() {
        let runs = [run(.fixCI, cost: 1.0), run(.fixCI, cost: 2.0), run(.resolveConflicts, cost: 9.0)]
        XCTAssertEqual(RunPreview.estimate(.fixCI, runs: runs, fallback: 1.5), 1.5, accuracy: 0.001)
    }

    func testWithoutHistoryTheEstimateIsThePerRunCap() {
        XCTAssertEqual(RunPreview.estimate(.fixCI, runs: [], fallback: 1.5), 1.5, accuracy: 0.001)
        XCTAssertEqual(RunPreview.estimate(.fixCI, runs: [run(.fixCI, cost: 0)], fallback: 1.5), 1.5, accuracy: 0.001)
        XCTAssertEqual(RunPreview.estimate(.fixCI, runs: [run(.fixCI, cost: 3, status: .running)], fallback: 1.5), 1.5, accuracy: 0.001)
    }

    func testOnlyTheLastTenRunsCount() {
        let old = (0..<5).map { run(.fixCI, cost: 100, daysAgo: 30 + $0) }
        let recent = (0..<10).map { run(.fixCI, cost: 1, daysAgo: $0) }
        XCTAssertEqual(RunPreview.estimate(.fixCI, runs: old + recent, fallback: 1.5), 1.0, accuracy: 0.001)
    }

    func testTheCapIsCrossedOnlyWhenTheTotalGoesPastIt() {
        XCTAssertFalse(RunPreview.overBudget(spent: 36, estimate: 1, count: 4, cap: 40))
        XCTAssertTrue(RunPreview.overBudget(spent: 36, estimate: 1.5, count: 4, cap: 40))
        XCTAssertFalse(RunPreview.overBudget(spent: 99, estimate: 5, count: 1, cap: 0))
    }

    func testAListIsCutForASheet() {
        let r = RunPreview.head([1, 2, 3, 4, 5, 6], limit: 4)
        XCTAssertEqual(r.shown, [1, 2, 3, 4]); XCTAssertEqual(r.more, 2)
        XCTAssertEqual(RunPreview.head([1], limit: 4).more, 0)
    }
}

final class RunTrendTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func run(_ kind: JobKind = .reviewPR, daysAgo: Double, status: JobRun.Status = .done) -> JobRun {
        var r = JobRun(kind: kind, prNumber: 1, title: "x"); r.status = status
        r.startedAt = now.addingTimeInterval(-daysAgo * 86_400); r.finishedAt = r.startedAt.addingTimeInterval(60)
        return r
    }

    func testRunsAreComparedWithTheSameStretchBefore() {
        let runs = (0..<6).map { run(daysAgo: Double($0) + 1) } + (0..<4).map { run(daysAgo: 31 + Double($0)) }
        let c = RunTrend.change(runs, days: 30, now: now)
        XCTAssertEqual(c.current, 6); XCTAssertEqual(c.previous, 4); XCTAssertEqual(c.percent, 50)
    }

    func testThereIsNoPercentWithNothingBefore() {
        XCTAssertNil(RunTrend.change([run(daysAgo: 2)], days: 30, now: now).percent)
    }

    func testQueuedRunsHaveNotStarted() {
        XCTAssertEqual(RunTrend.change([run(daysAgo: 1, status: .queued)], days: 30, now: now).current, 0)
    }

    func testWeeklyBucketsEndAtNow() {
        let w = RunTrend.weekly([run(daysAgo: 1), run(daysAgo: 2), run(daysAgo: 9)], weeks: 3, now: now)
        XCTAssertEqual(w, [0, 1, 2])
    }

    func testConflictsClearedThisWeekAreCountedPerDayAndAgainstLastWeek() {
        let runs = [run(.resolveConflicts, daysAgo: 0.5), run(.resolveConflicts, daysAgo: 0.6), run(.resolveConflicts, daysAgo: 3.5),
                    run(.resolveConflicts, daysAgo: 8), run(.resolveConflicts, daysAgo: 9), run(.resolveConflicts, daysAgo: 10), run(.resolveConflicts, daysAgo: 2, status: .failed), run(.fixCI, daysAgo: 1)]
        let w = RunTrend.cleared(runs, kind: .resolveConflicts, now: now)
        XCTAssertEqual(w.total, 3); XCTAssertEqual(w.previous, 3); XCTAssertEqual(w.perDay.count, 7)
        XCTAssertEqual(w.perDay.last, 2)
        XCTAssertEqual(w.cumulative.last, 3)
        XCTAssertEqual(w.change.percent, 0)
    }
}

final class ViewsListTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func pr(_ n: Int, head: String, base: String = "main", author: String = "ann") -> PullRequest {
        PullRequest(number: n, title: "Change \(n)", head: head, base: base, author: author)
    }
    private func view(_ n: Int, hoursAgo: Double) -> ViewsList.Item {
        ViewsList.Item(id: "pr\(n)", pr: n, isRun: false, title: "Change \(n)", date: now.addingTimeInterval(-hoursAgo * 3600))
    }
    private func run(_ id: String, on n: Int?, hoursAgo: Double) -> ViewsList.Item {
        ViewsList.Item(id: id, pr: n, isRun: true, title: "Review PR", extra: "running", date: now.addingTimeInterval(-hoursAgo * 3600))
    }

    func testPullRequestsOfOneStackAreGatheredBottomFirst() {
        let prs = [pr(11, head: "a"), pr(12, head: "b", base: "a"), pr(13, head: "c", base: "b"), pr(20, head: "z")]
        let s = ViewsList.sections(items: [view(13, hoursAgo: 1), view(20, hoursAgo: 2), view(11, hoursAgo: 3)], prs: prs)
        XCTAssertEqual(s.count, 2)
        XCTAssertEqual(s[0].kind, .stack)
        XCTAssertEqual(s[0].groups.compactMap(\.pr), [11, 13])
        XCTAssertEqual(s[0].groups.map(\.depth), [0, 2])
        XCTAssertEqual(s[0].stackSize, 3)
        XCTAssertEqual(s[1].kind, .single)
    }

    func testOneOpenViewOfAStackIsJustAPullRequest() {
        let prs = [pr(11, head: "a"), pr(12, head: "b", base: "a")]
        let s = ViewsList.sections(items: [view(12, hoursAgo: 1)], prs: prs)
        XCTAssertEqual(s.count, 1); XCTAssertEqual(s[0].kind, .single)
    }

    func testRunsSitUnderTheirPullRequestAndRepositoryRunsComeLast() {
        let prs = [pr(5, head: "x")]
        let s = ViewsList.sections(items: [run("r1", on: nil, hoursAgo: 0.1), run("r2", on: 5, hoursAgo: 2), view(5, hoursAgo: 5), run("r3", on: 5, hoursAgo: 1)], prs: prs)
        XCTAssertEqual(s.count, 2)
        XCTAssertEqual(s[0].groups[0].prItem?.id, "pr5")
        XCTAssertEqual(s[0].groups[0].runs.map(\.id), ["r3", "r2"])
        XCTAssertEqual(s[1].kind, .repo)
    }

    func testSortByDateOrByNumber() {
        let prs = [pr(1, head: "a"), pr(2, head: "b"), pr(3, head: "c")]
        let items = [view(1, hoursAgo: 1), view(2, hoursAgo: 9), view(3, hoursAgo: 5)]
        XCTAssertEqual(ViewsList.sections(items: items, prs: prs, sort: .newest).map(\.topNumber), [1, 3, 2])
        XCTAssertEqual(ViewsList.sections(items: items, prs: prs, sort: .number).map(\.topNumber), [3, 2, 1])
    }

    func testSearchLooksInNumberTitleAuthorAndBranch() {
        let prs = [pr(3916, head: "tin/pull-token", author: "tin"), pr(3887, head: "tin/pp9", author: "tin"), pr(3946, head: "claude/gui", author: "bot")]
        let items = [view(3916, hoursAgo: 1), view(3887, hoursAgo: 2), view(3946, hoursAgo: 3)]
        func nums(_ q: String) -> [Int] { ViewsList.sections(items: items, prs: prs, query: q).map(\.topNumber).sorted() }
        XCTAssertEqual(nums("3887"), [3887])
        XCTAssertEqual(nums("#39"), [3916, 3946])
        XCTAssertEqual(nums("bot"), [3946])
        XCTAssertEqual(nums("pull-token"), [3916])
        XCTAssertEqual(nums("tin change"), [3887, 3916])
        XCTAssertEqual(nums("nothing here"), [])
    }
}

final class ActivityFeedTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func run(_ id: String, _ status: JobRun.Status, hoursAgo: Double, pr: Int? = 5, posts: [JobRun.Post] = []) -> JobRun {
        var r = JobRun(kind: .reviewPR, prNumber: pr, title: "Review PR"); r.id = id; r.status = status
        r.startedAt = now.addingTimeInterval(-hoursAgo * 3600 - 60); r.finishedAt = now.addingTimeInterval(-hoursAgo * 3600); r.posts = posts
        if status == .failed { r.error = "The checks still fail.\nmore" }
        return r
    }

    func testFinishedAndFailedRunsAreEventsNewestFirst() {
        let ev = ActivityFeed.build(runs: [run("a", .done, hoursAgo: 5), run("b", .failed, hoursAgo: 1), run("c", .running, hoursAgo: 0.5)], tasks: [], now: now)
        XCTAssertEqual(ev.map(\.id), ["run:b", "run:a"])
        XCTAssertEqual(ev[0].kind, .failed); XCTAssertEqual(ev[0].detail, "The checks still fail.")
        XCTAssertTrue(ev[1].title.hasSuffix("finished"))
    }

    func testWhatARunPostedIsItsOwnEvent() {
        let ev = ActivityFeed.build(runs: [run("a", .done, hoursAgo: 2, posts: [.init(kind: "preview", url: nil, at: now.addingTimeInterval(-3600))])], tasks: [], now: now)
        XCTAssertTrue(ev.contains { $0.kind == .posted && $0.title == "Posted a preview on #5" })
    }

    func testOldRunsAreLeftOutAndTheListIsCut() {
        let runs = (0..<20).map { run("r\($0)", .done, hoursAgo: Double($0)) } + [run("old", .done, hoursAgo: 24 * 9)]
        let ev = ActivityFeed.build(runs: runs, tasks: [], now: now, limit: 6)
        XCTAssertEqual(ev.count, 6)
        XCTAssertFalse(ev.contains { $0.id == "run:old" })
    }

    func testQuestionsAndAnswersOnATaskAreEvents() {
        var t = FactoryTask(title: "Implement limiter", job: "implement", prNumber: nil, brief: .init(what: ""))
        t.thread = [FactoryTask.Note(.question, by: "Agent", "Per replica or global?", at: now.addingTimeInterval(-7200)),
                    FactoryTask.Note(.answer, by: "You", "Per replica.", at: now.addingTimeInterval(-3600))]
        let ev = ActivityFeed.build(runs: [], tasks: [t], now: now)
        XCTAssertEqual(ev.map(\.kind), [.answered, .asked])
        XCTAssertEqual(ev[1].detail, "Per replica or global?")
    }
}
