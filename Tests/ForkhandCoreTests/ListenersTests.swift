import XCTest
@testable import ForkhandCore

final class ListenersTests: XCTestCase {
    private func pr(_ n: Int, author: String = "tin", checks: PullRequest.Checks = .passing, mergeable: PullRequest.Mergeable = .mergeable,
                    reviewers: [String] = [], draft: Bool = false, review: PullRequest.Review = .none) -> PullRequest {
        PullRequest(number: n, title: "t\(n)", head: "h\(n)", base: "main", author: author, isDraft: draft, review: review, checks: checks, reviewers: reviewers, mergeable: mergeable)
    }
    private func run(_ l: [Listener], _ prs: [PullRequest], busy: @escaping (JobKind, Int) -> Bool = { _, _ in false }, spent: Double = 0, now: Date = .now) -> ListenerEngine.Outcome {
        ListenerEngine.evaluate(l, prs: prs, me: "Tin", spent: { _ in spent }, busy: busy, now: now)
    }

    func testAFailingPullRequestOfMineStartsTheFixer() {
        let o = run([Listener(trigger: .ciFails)], [pr(1, checks: .failing), pr(2, author: "sam", checks: .failing), pr(3)])
        XCTAssertEqual(o.fires, [.init(listenerID: o.fires[0].listenerID, key: "ci:1", prNumber: 1, job: .fixCI)])
    }

    func testOneFailureStartsOneJobUntilItClears() {
        var l = Listener(trigger: .ciFails); l.handled = ["ci:1"]
        XCTAssertTrue(run([l], [pr(1, checks: .failing)]).fires.isEmpty, "already acted on")
        let cleared = run([l], [pr(1, checks: .passing)])
        XCTAssertEqual(cleared.forget[l.id], ["ci:1"], "forgotten once it passes, so the next failure counts")
    }

    func testOneJobAtATimePerListener() {
        let o = run([Listener(trigger: .ciFails)], [pr(5, checks: .failing), pr(2, checks: .failing)])
        XCTAssertEqual(o.fires.map(\.prNumber), [2])
    }

    func testAJobAlreadyRunningOnThePullRequestIsNotStartedTwice() {
        let o = run([Listener(trigger: .ciFails)], [pr(1, checks: .failing), pr(2, checks: .failing)], busy: { _, n in n == 1 })
        XCTAssertEqual(o.fires.map(\.prNumber), [2])
    }

    func testAnOffExpiredOrOverBudgetListenerDoesNothing() {
        var off = Listener(trigger: .ciFails); off.enabled = false
        let expired = Listener(trigger: .ciFails, expiresAt: Date(timeIntervalSinceNow: -60))
        let capped = Listener(trigger: .ciFails, capUSD: 5)
        let prs = [pr(1, checks: .failing)]
        XCTAssertTrue(run([off], prs).fires.isEmpty)
        XCTAssertTrue(run([expired], prs).fires.isEmpty)
        XCTAssertTrue(run([capped], prs, spent: 5.0).fires.isEmpty)
        XCTAssertFalse(run([capped], prs, spent: 4.99).fires.isEmpty)
    }

    func testAReviewRequestedOfMeStartsAReviewButNotOnADraftOrAnApprovedOne() {
        let l = Listener(trigger: .reviewRequested)
        let o = run([l], [pr(1, author: "sam", reviewers: ["tin"]), pr(2, author: "sam", reviewers: ["tin"], draft: true), pr(3, author: "sam", reviewers: ["tin"], review: .approved), pr(4, author: "sam", reviewers: ["lee"])])
        XCTAssertEqual(o.fires.map(\.prNumber), [1])
        XCTAssertEqual(o.fires.first?.job, .reviewPR)
    }

    func testConflictsOnMyReadyPullRequestStartTheResolver() {
        let o = run([Listener(trigger: .conflicts)], [pr(1, mergeable: .conflicting, draft: true), pr(2, mergeable: .conflicting)])
        XCTAssertEqual(o.fires.map(\.prNumber), [2])
        XCTAssertEqual(o.fires.first?.job, .resolveConflicts)
    }

    func testAPatternCoversTheFilesItNames() {
        XCTAssertTrue(ListenerEngine.glob("docs/**", "docs/research/a.md"))
        XCTAssertTrue(ListenerEngine.glob("docs/**", "docs/a.md"))
        XCTAssertFalse(ListenerEngine.glob("docs/**", "src/docs/a.md"))
        XCTAssertTrue(ListenerEngine.glob("**/*.rs", "rs/api-gateway/src/lib.rs"))
        XCTAssertTrue(ListenerEngine.glob("**/*.rs", "lib.rs"))
        XCTAssertFalse(ListenerEngine.glob("*.md", "docs/a.md"), "a single star stays inside one folder")
        XCTAssertTrue(ListenerEngine.glob("rs/?/x.rs", "rs/a/x.rs"))
        XCTAssertEqual(ListenerEngine.changedFiles(matching: "docs/**", in: ["docs/a.md", "src/b.rs"]), ["docs/a.md"])
    }

    func testAFileListenerIsNotAboutPullRequests() {
        let l = Listener(trigger: .filesChange, pattern: "docs/**")
        XCTAssertTrue(run([l], [pr(1, checks: .failing)]).fires.isEmpty)
        XCTAssertEqual(l.title, "Files matching “docs/**” change → Rebuild the wiki")
    }
}
