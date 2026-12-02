import XCTest
import Foundation
@testable import ForkhandCore

private func pr(_ n: Int, head: String, base: String, author: String = "a",
                reviewers: [String] = []) -> PullRequest {
    PullRequest(number: n, title: "PR \(n)", head: head, base: base, author: author, reviewers: reviewers)
}

final class StackTests: XCTestCase {
    func test_chainsStackedPRs() {
        let s = StackDetector.stacks(from: [
            pr(3, head: "c", base: "b"), pr(1, head: "a", base: "main"), pr(2, head: "b", base: "a"),
            pr(9, head: "solo", base: "main"),
        ])
        XCTAssertEqual(s.count, 2)
        XCTAssertEqual(s[0].entries.map(\.pr.number), [1, 2, 3])
        XCTAssertEqual(s[0].entries.map(\.depth), [0, 1, 2])
        XCTAssertEqual(s[0].trunk, "main")
        XCTAssertEqual(s[1].isStacked, false)
    }

    func test_branchingStackStaysTogether() {
        let s = StackDetector.stacks(from: [
            pr(1, head: "a", base: "main"), pr(2, head: "b", base: "a"), pr(3, head: "c", base: "a"),
        ])
        XCTAssertEqual(s.count, 1)
        XCTAssertEqual(s[0].entries.map(\.pr.number), [1, 2, 3])
    }

    func test_cycleDoesNotHang() {
        let s = StackDetector.stacks(from: [pr(1, head: "a", base: "b"), pr(2, head: "b", base: "a")])
        XCTAssertTrue(s.flatMap { $0.entries }.count == 2)
    }

    func test_selfBaseIsStandalone() {
        let s = StackDetector.stacks(from: [pr(1, head: "a", base: "a")])
        XCTAssertEqual(s.count, 1)
    }

    func test_groupsByAuthorKeepingDepth() {
        let g = OwnerGrouping.byAuthor([
            pr(1, head: "a", base: "main", author: "ann"),
            pr(2, head: "b", base: "a", author: "bob"),
            pr(3, head: "c", base: "main", author: "ann"),
        ])
        let ann = g.first { $0.owner == "ann" }!
        XCTAssertEqual(ann.prCount, 2)
        let bob = g.first { $0.owner == "bob" }!
        XCTAssertEqual(bob.stacks[0].entries[0].depth, 1)
    }

    func test_groupsByReviewer() {
        let g = OwnerGrouping.byReviewer([
            pr(1, head: "a", base: "main", reviewers: ["zed"]),
            pr(2, head: "b", base: "main", reviewers: ["zed", "amy"]),
        ])
        XCTAssertTrue(g.first { $0.owner == "zed" }!.prCount == 2)
        XCTAssertTrue(g.first { $0.owner == "amy" }!.prCount == 1)
    }
}

final class GraphTests: XCTestCase {
    private func c(_ h: String, _ parents: [String]) -> Commit {
        Commit(hash: h, parents: parents, author: "x", email: "x", date: .now, subject: h, refs: [])
    }

    func test_linearHistoryUsesOneLane() {
        let rows = GraphLayout.layout([c("c", ["b"]), c("b", ["a"]), c("a", [])])
        XCTAssertTrue(rows.allSatisfy { $0.lane == 0 && $0.laneCount == 1 })
    }

    func test_mergeOpensSecondLaneAndJoins() {
        // m merges b (feature) into a-line: m -> [a2, b1], a2 -> a1, b1 -> a1
        let rows = GraphLayout.layout([c("m", ["a2", "b1"]), c("b1", ["a1"]), c("a2", ["a1"]), c("a1", [])])
        XCTAssertEqual(rows[0].outgoing, [0, 1])
        XCTAssertEqual(rows[1].lane, 1)
        XCTAssertEqual(rows[1].passing, [0])
        XCTAssertEqual(rows[2].outgoing, [1])  // a2 joins the existing lane holding a1
        XCTAssertEqual(rows[3].incoming, [1])
    }

    func test_parsesDecoratedLog() {
        let raw = "abc\u{1f}def\u{1f}Ann\u{1f}a@x\u{1f}1700000000\u{1f}HEAD -> refs/heads/main, refs/remotes/origin/main, tag: refs/tags/v1\u{1f}Hello, world\u{1e}\n"
        let cs = GitRepository.parseLog(raw)
        XCTAssertEqual(cs.count, 1)
        XCTAssertEqual(cs[0].subject, "Hello, world")
        XCTAssertEqual(cs[0].parents, ["def"])
        XCTAssertEqual(cs[0].refs.map(\.kind), [.local, .remote, .tag])
        XCTAssertTrue(cs[0].refs[0].isCurrent)
    }
}

final class GitHubDecodeTests: XCTestCase {
    func test_decodesGhJSON() throws {
        let json = """
        [{"number":5,"title":"T","headRefName":"h","baseRefName":"main","author":{"login":"ann"},
          "isDraft":false,"reviewDecision":"APPROVED","reviewRequests":[{"login":"bob"},{"slug":"core"}],
          "url":"https://github.com/o/r/pull/5","additions":3,"deletions":1,"updatedAt":"2026-01-01T00:00:00Z",
          "statusCheckRollup":[{"status":"COMPLETED","conclusion":"SUCCESS"},{"state":"FAILURE"}]}]
        """
        let prs = try GitHubClient.decode(Data(json.utf8))
        XCTAssertEqual(prs[0].author, "ann")
        XCTAssertEqual(prs[0].review, .approved)
        XCTAssertEqual(prs[0].reviewers, ["bob", "core"])
        XCTAssertEqual(prs[0].checks, .failing)
    }
}

final class DiffParserTests: XCTestCase {
    func test_splitsFilesAndCounts() {
        let patch = """
        diff --git a/src/a.swift b/src/a.swift
        index 1..2 100644
        --- a/src/a.swift
        +++ b/src/a.swift
        @@ -1,2 +1,3 @@
         keep
        -old
        +new
        +extra
        diff --git a/b.txt b/b.txt
        new file mode 100644
        --- /dev/null
        +++ b/b.txt
        @@ -0,0 +1 @@
        +hello
        """
        let f = DiffParser.parse(patch)
        XCTAssertEqual(f.map(\.path), ["src/a.swift", "b.txt"])
        XCTAssertEqual(f[0].additions, 2)
        XCTAssertEqual(f[0].deletions, 1)
        XCTAssertEqual(f[1].additions, 1)
        XCTAssertEqual(f[0].name, "a.swift")
    }
}

final class PRChecksTests: XCTestCase {
    func test_withChecksKeepsEverythingElse() {
        let a = PullRequest(number: 7, title: "T", head: "h", base: "main", author: "ann", reviewers: ["bob"])
        let b = a.withChecks(.failing)
        XCTAssertEqual(b.checks, .failing)
        XCTAssertEqual(b.number, 7)
        XCTAssertEqual(b.reviewers, ["bob"])
    }
}

final class AvatarSourceTests: XCTestCase {
    func test_noreplyEmailWinsThenName() {
        let u = AvatarSource.candidates(name: "Tin", email: "123+tinc@users.noreply.github.com", gravatar: false, pixels: 64)
        XCTAssertEqual(u.map(\.absoluteString), ["https://github.com/tinc.png?size=64", "https://github.com/Tin.png?size=64"])
    }
    func test_usernameLikeNameIsUsed_spacesAreNot() {
        XCTAssertEqual(AvatarSource.candidates(name: "tin-chung-architect", email: "a@b.co", gravatar: false, pixels: 64).count, 1)
        XCTAssertEqual(AvatarSource.candidates(name: "Ann Lee", email: "a@b.co", gravatar: false, pixels: 64).count, 0)
    }
    func test_botSuffixStripped() {
        XCTAssertEqual(AvatarSource.candidates(name: "dependabot[bot]", email: nil, gravatar: false, pixels: 64).first?.absoluteString,
                       "https://github.com/dependabot.png?size=64")
    }
    func test_gravatarOnlyWhenEnabled() {
        XCTAssertEqual(AvatarSource.candidates(name: "Ann Lee", email: "a@b.co", gravatar: false, pixels: 64).count, 0)
        let g = AvatarSource.candidates(name: "Ann Lee", email: " A@B.co ", gravatar: true, pixels: 64)
        XCTAssertEqual(g.count, 1)
        XCTAssertTrue(g[0].absoluteString.hasPrefix("https://www.gravatar.com/avatar/"))
        XCTAssertTrue(g[0].absoluteString.contains("d=404"))
    }
}

final class WorktreeTests: XCTestCase {
    func test_parsesPorcelainList() {
        let out = """
        worktree /repo/liquid
        HEAD aaa111
        branch refs/heads/main

        worktree /repo/liquid/.claude/worktrees/redesign
        HEAD bbb222
        branch refs/heads/claude/redesign

        worktree /tmp/detached
        HEAD ccc333
        detached
        locked
        """
        let w = GitRepository.parseWorktrees(out)
        XCTAssertEqual(w.map(\.name), ["liquid", "redesign", "detached"])
        XCTAssertEqual(w[0].isMain, true)
        XCTAssertEqual(w[1].branch, "claude/redesign")
        XCTAssertEqual(w[2].branch, nil)
        XCTAssertEqual(w[2].isLocked, true)
        XCTAssertEqual(w[1].isMain, false)
    }
}

final class GitAdviserTests: XCTestCase {
    func test_refusingToFetchIntoCheckedOutBranch() {
        let a = GitAdviser.advise("fatal: refusing to fetch into branch 'refs/heads/main' checked out at '/work/liquid'")
        XCTAssertEqual(a?.worktreePath, "/work/liquid")
        XCTAssertTrue(a?.summary.contains("main") == true)
        XCTAssertTrue(a?.summary.contains("“liquid”") == true)
        XCTAssertEqual(a?.commands.count, 2)
    }
    func test_cannotFastForwardWorkingTree_extractsOldCommit() {
        let msg = """
        git pull --ff-only failed (128): warning: fetch updated the current branch head.
        fast-forwarding your working tree from
        commit 0cd373a5b317cf253356bd1680e43056e085ab1f.
        fatal: Cannot fast-forward your working tree.
        After making sure that you saved anything precious from
        $ git diff 0cd373a5b317cf253356bd1680e43056e085ab1f
        output, run
        $ git reset --hard
        to recover.
        """
        let a = GitAdviser.advise(msg)
        XCTAssertEqual(a?.commands.first, "git diff 0cd373a5b317cf253356bd1680e43056e085ab1f > ~/recover.patch")
        XCTAssertEqual(a?.commands.count, 3)
        XCTAssertEqual(a?.worktreePath, nil)
    }
    func test_branchAlreadyUsedByWorktree() {
        let a = GitAdviser.advise("fatal: 'other' is already used by worktree at '/work/liquid-wt'")
        XCTAssertEqual(a?.worktreePath, "/work/liquid-wt")
        let b = GitAdviser.advise("fatal: 'main' is already checked out at '/work/liquid'")
        XCTAssertEqual(b?.worktreePath, "/work/liquid")
    }
    func test_divergedAndNoUpstreamAndDirty() {
        XCTAssertTrue(GitAdviser.advise("fatal: Not possible to fast-forward, aborting.")?.summary.contains("diverged") == true)
        XCTAssertTrue(GitAdviser.advise("fatal: no upstream configured for branch 'lone'")?.summary.contains("isn't linked") == true)
        XCTAssertTrue(GitAdviser.advise("error: Your local changes to the following files would be overwritten by merge:")?.summary.contains("stash") == true)
    }
    func test_unknownErrorGivesNoAdvice() {
        XCTAssertEqual(GitAdviser.advise("fatal: unable to access 'https://x': Could not resolve host"), nil)
    }
}

final class HealthTests: XCTestCase {
    private func make(draft: Bool = false, review: PullRequest.Review = .none, checks: PullRequest.Checks = .none) -> PullRequest {
        PullRequest(number: 1, title: "t", head: "h", base: "main", author: "a", isDraft: draft, review: review, checks: checks)
    }
    func test_healthClassification() {
        XCTAssertEqual(make(draft: true, checks: .failing).health, .draft)
        XCTAssertEqual(make(checks: .failing).health, .blocked)
        XCTAssertEqual(make(review: .changesRequested).health, .blocked)
        XCTAssertEqual(make(review: .approved, checks: .passing).health, .ready)
        XCTAssertEqual(make(review: .approved, checks: .failing).health, .blocked)
        XCTAssertEqual(make(review: .required).health, .waiting)
        XCTAssertEqual(make().health, .none)
    }
    func test_healthSortsMostUrgentFirst() {
        XCTAssertTrue(PullRequest.Health.blocked.rawValue < PullRequest.Health.waiting.rawValue)
        XCTAssertTrue(PullRequest.Health.ready.rawValue < PullRequest.Health.draft.rawValue)
    }
}

final class BotAvatarTests: XCTestCase {
    func test_appPrefixResolvesKnownAppAndUserBots() {
        XCTAssertEqual(AvatarSource.candidates(name: "app/github-actions", email: nil, gravatar: false, pixels: 64).first?.absoluteString,
                       "https://avatars.githubusercontent.com/in/15368?s=64")
        XCTAssertEqual(AvatarSource.candidates(name: "app/dependabot", email: nil, gravatar: false, pixels: 64).first?.absoluteString,
                       "https://github.com/dependabot.png?size=64")
    }
}

final class ActivityTests: XCTestCase {
    private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    private func day(_ d: Int) -> Date { utc.date(from: DateComponents(year: 2026, month: 3, day: d, hour: 12))! }
    private func stat(_ name: String, _ email: String = "x@x", day d: Int, add: Int, del: Int, kept: (Int, Int)? = nil) -> CommitStat {
        CommitStat(hash: UUID().uuidString, name: name, email: email, date: day(d), additions: add, deletions: del, files: 1,
                   keptAdditions: kept?.0 ?? add, keptDeletions: kept?.1 ?? del, keptFiles: 1)
    }

    func test_parsesNumstatWithRenamesAndBinaries() {
        let out = "\u{1e}h1\u{1f}Ann Lee\u{1f}ann@x.co\u{1f}1700000000\n\n"
            + "10\t2\tsrc/a.swift\n"
            + "-\t-\tlogo.png\n"
            + "100\t50\tpackage-lock.json\n"
            + "3\t3\tsrc/{old => new}/b.swift\n"
            + "\u{1e}h2\u{1f}Bob\u{1f}bob@x.co\u{1f}1700086400\n\n1\t0\tREADME.md\n"
        let c = ActivityParser.parse(out)
        XCTAssertEqual(c.count, 2)
        XCTAssertEqual(c[0].additions, 113)               // binary skipped, lockfile counted in the "all" total
        XCTAssertEqual(c[0].deletions, 55)
        XCTAssertEqual(c[0].keptAdditions, 13)            // lockfile excluded from the "kept" total
        XCTAssertEqual(c[0].keptDeletions, 5)
        XCTAssertEqual(c[0].files, 3)
        XCTAssertEqual(c[1].name, "Bob")
    }

    func test_renamePathNormalization() {
        XCTAssertEqual(ActivityParser.normalizedPath("src/{old => new}/b.swift"), "src/new/b.swift")
        XCTAssertEqual(ActivityParser.normalizedPath("a.ts => b.ts"), "b.ts")
        XCTAssertEqual(ActivityParser.normalizedPath("{ => sub}/f"), "sub/f")
        XCTAssertEqual(ActivityParser.normalizedPath("plain/path.txt"), "plain/path.txt")
    }

    func test_generatedFileDetection() {
        for p in ["package-lock.json", "web/yarn.lock", "Cargo.lock", "app.min.js", "x/node_modules/y/z.js",
                  "vendor/lib/a.go", "api/foo.pb.go", "dist/main.js", "__snapshots__/a.snap"] {
            XCTAssertTrue(GeneratedFiles.isGenerated(p))
        }
        for p in ["src/main.swift", "README.md", "docs/locks.md", "lib/vendorish.rs"] { XCTAssertFalse(GeneratedFiles.isGenerated(p)) }
    }

    func test_mergesIdentitiesByNameAndCounts() {
        let s = ActivityAnalyzer.summarize([
            stat("Ann Lee", "ann@home", day: 3, add: 10, del: 2),
            stat("ann lee", "ann@work", day: 4, add: 5, del: 1),
            stat("Bob", day: 4, add: 1, del: 1),
        ], since: day(1), until: day(10), calendar: utc)
        XCTAssertEqual(s.contributors.count, 2)
        let ann = s.contributors.first { $0.id == "ann lee" }!
        XCTAssertEqual(ann.commits, 2)
        XCTAssertEqual(ann.additions, 15)
        XCTAssertEqual(ann.activeDays, 2)
        XCTAssertEqual(s.totalCommits, 3)
        XCTAssertEqual(s.totalAdditions, 16)
    }

    func test_ignoreGeneratedUsesKeptNumbers() {
        let commits = [stat("Ann", day: 3, add: 5000, del: 100, kept: (50, 10))]
        XCTAssertEqual(ActivityAnalyzer.summarize(commits, since: day(1), until: day(10), ignoreGenerated: true, calendar: utc).totalAdditions, 50)
        XCTAssertEqual(ActivityAnalyzer.summarize(commits, since: day(1), until: day(10), ignoreGenerated: false, calendar: utc).totalAdditions, 5000)
    }

    func test_bucketsAreZeroFilledAndDailyForShortRanges() {
        let s = ActivityAnalyzer.summarize([stat("Ann", day: 5, add: 1, del: 0)], since: day(1), until: day(10), calendar: utc)
        XCTAssertEqual(s.unit, .day)
        XCTAssertEqual(s.buckets.count, 10)
        XCTAssertEqual(s.buckets.map(\.commits).reduce(0, +), 1)
        XCTAssertEqual(s.buckets[4].commits, 1)
        XCTAssertEqual(s.buckets[0].commits, 0)
    }

    func test_longRangesUseWeeklyBuckets() {
        let s = ActivityAnalyzer.summarize([stat("Ann", day: 5, add: 1, del: 0)],
                                           since: day(1).addingTimeInterval(-86_400 * 120), until: day(10), calendar: utc)
        XCTAssertEqual(s.unit, .weekOfYear)
        XCTAssertTrue(s.buckets.count >= 17 && s.buckets.count <= 20)
        XCTAssertEqual(s.buckets.map(\.commits).reduce(0, +), 1)
    }

    func test_scoreRanksBusierConsistentContributorFirstAndTopScoresNear100() {
        var commits: [CommitStat] = []
        for d in 1...9 { commits.append(stat("Busy", day: d, add: 200, del: 50)) }
        commits.append(stat("Quiet", day: 2, add: 3, del: 0))
        let s = ActivityAnalyzer.summarize(commits, since: day(1), until: day(10), calendar: utc)
        XCTAssertEqual(s.contributors.first?.name, "Busy")
        XCTAssertEqual(s.contributors.first!.score, 100, accuracy: 0.001)
        XCTAssertTrue(s.contributors.last!.score < 30)
    }

    func test_seriesAndWeekdays() {
        let s = ActivityAnalyzer.summarize([stat("Ann", day: 2, add: 4, del: 1), stat("Ann", day: 2, add: 1, del: 1)],
                                           since: day(1), until: day(7), calendar: utc)
        let ann = s.contributors[0]
        XCTAssertEqual(s.series(for: ann).map(\.commits).reduce(0, +), 2)
        XCTAssertEqual(s.series(for: ann).count, s.buckets.count)
        XCTAssertEqual(s.weekdayCommits(for: ann).reduce(0, +), 2)
        XCTAssertEqual(s.weekdayCommits(for: ann).count, 7)
    }
}


final class DiffModelTests: XCTestCase {
    private let patch = """
    diff --git a/src/a.rs b/src/a.rs
    index a3ddcf4..982bc6a 100644
    --- a/src/a.rs
    +++ b/src/a.rs
    @@ -189,7 +189,6 @@ mod tests {
         max_input_tokens: window,
         max_tokens: 0,
    -    legacy: vec![],
    +    modern: vec![1],
         }
     }
    @@ -300,2 +299,3 @@
     keep
    +added
     tail
    \\ No newline at end of file
    diff --git a/new.txt b/new.txt
    new file mode 100644
    --- /dev/null
    +++ b/new.txt
    @@ -0,0 +1 @@
    +hello
    diff --git a/old.txt b/old.txt
    deleted file mode 100644
    --- a/old.txt
    +++ /dev/null
    @@ -1 +0,0 @@
    -bye
    diff --git a/img.png b/img.png
    Binary files a/img.png and b/img.png differ
    """

    func test_statusDetection() {
        let f = DiffParser.parse(patch)
        XCTAssertEqual(f.map(\.path), ["src/a.rs", "new.txt", "old.txt", "img.png"])
        XCTAssertEqual(f.map(\.status), [.modified, .added, .deleted, .modified])
        XCTAssertEqual(f[3].isBinary, true)
        XCTAssertEqual(f[0].isBinary, false)
    }

    func test_hunksHaveLineNumbers() {
        let h = DiffParser.parse(patch)[0].hunks
        XCTAssertEqual(h.count, 2)
        XCTAssertEqual(h[0].context, "mod tests {")
        XCTAssertEqual(h[0].lines.count, 6)
        XCTAssertEqual(h[0].lines[0].oldNumber, 189)
        XCTAssertEqual(h[0].lines[0].newNumber, 189)
        XCTAssertEqual(h[0].lines[2].kind, .delete)
        XCTAssertEqual(h[0].lines[2].oldNumber, 191)
        XCTAssertEqual(h[0].lines[2].newNumber, nil)
        XCTAssertEqual(h[0].lines[3].kind, .add)
        XCTAssertEqual(h[0].lines[3].newNumber, 191)
        XCTAssertEqual(h[0].lines[4].oldNumber, 192)         // context after a 1:1 replacement stays aligned
        XCTAssertEqual(h[0].lines[4].newNumber, 192)
        XCTAssertEqual(h[1].lines[0].oldNumber, 300)
        XCTAssertEqual(h[1].lines[0].newNumber, 299)
        XCTAssertEqual(h[1].lines.last?.kind, .noNewline)
        XCTAssertEqual(h[0].lines[0].text, "    max_input_tokens: window,")     // marker column removed, indentation kept
    }

    func test_noPhantomLineFromTrailingNewline() {
        let f = DiffParser.parse("diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1 +1 @@\n-a\n+b\n")
        XCTAssertEqual(f[0].hunks[0].lines.count, 2)
    }

    private func pieces(_ text: String, _ ranges: [Range<Int>]) -> [String] {
        let c = Array(text)
        return ranges.map { String(c[$0]) }
    }

    func test_intralineMarksTheChangedWordsOnly() {
        let lines = DiffParser.parse(patch)[0].hunks[0].lines
        let r = IntralineDiff.annotate(lines)
        XCTAssertEqual(r[0], [])                                          // context line: nothing
        XCTAssertEqual(pieces(lines[2].text, r[2]), ["legacy"])
        XCTAssertEqual(pieces(lines[3].text, r[3]), ["modern", "1"])      // two separate changes in one line
    }

    func test_intralineSkipsCompletelyDifferentLines() {
        let lines = [DiffLine(kind: .delete, oldNumber: 1, newNumber: nil, text: "aaaaaaaaaaaa"),
                     DiffLine(kind: .add, oldNumber: nil, newNumber: 1, text: "zzzzzzzzzzzz")]
        XCTAssertEqual(IntralineDiff.annotate(lines)[0], [])
    }

    func test_intralinePairsRunsByIndex() {
        let lines = [DiffLine(kind: .delete, oldNumber: 1, newNumber: nil, text: "let a = 1"),
                     DiffLine(kind: .delete, oldNumber: 2, newNumber: nil, text: "let b = 2"),
                     DiffLine(kind: .add, oldNumber: nil, newNumber: 1, text: "let a = 10"),
                     DiffLine(kind: .add, oldNumber: nil, newNumber: 2, text: "let bb = 2")]
        let r = IntralineDiff.annotate(lines)
        XCTAssertEqual(pieces(lines[0].text, r[0]), ["1"])
        XCTAssertEqual(pieces(lines[2].text, r[2]), ["10"])
        XCTAssertEqual(pieces(lines[1].text, r[1]), ["b"])
        XCTAssertEqual(pieces(lines[3].text, r[3]), ["bb"])
    }

    func test_untrackedFileBecomesAllAdditions() {
        let f = DiffParser.addition(path: "notes/todo.md", contents: "one\ntwo\n")
        XCTAssertEqual(f.additions, 2)
        XCTAssertEqual(f.status, .added)
        let h = f.hunks
        XCTAssertEqual(h.count, 1)
        XCTAssertEqual(h[0].lines.map(\.text), ["one", "two"])
        XCTAssertEqual(h[0].lines[1].newNumber, 2)
        XCTAssertEqual(DiffParser.addition(path: "empty", contents: "").hunks.count, 0)
    }
}

final class SyntaxTests: XCTestCase {
    private func kinds(_ line: String, _ path: String) -> [String] {
        let chars = Array(line)
        return SyntaxHighlighter.tokenize(line, SyntaxHighlighter.language(forPath: path))
            .map { "\($0.kind):\(String(chars[$0.range]))" }
    }

    func test_rust() {
        XCTAssertEqual(kinds("let x: u32 = 42; // note", "a.rs"),
                       ["keyword:let", "number:42", "comment:// note"])
    }
    func test_rustLifetimeIsNotAString() {
        XCTAssertEqual(kinds("fn f<'a>(x: &'a str)", "a.rs").filter { $0.hasPrefix("string") }, [])
    }
    func test_functionsAndTypes() {
        XCTAssertEqual(kinds("let v = Vec::new(1)", "a.rs"), ["keyword:let", "type:Vec", "function:new", "number:1"])
    }
    func test_jsonKeysAndValues() {
        XCTAssertEqual(kinds("  \"name\": \"x\", \"n\": 3, \"ok\": true", "a.json"),
                       ["key:\"name\"", "string:\"x\"", "key:\"n\"", "number:3", "key:\"ok\"", "keyword:true"])
    }
    func test_pythonHashComment() {
        XCTAssertEqual(kinds("def f(): # hi", "a.py"), ["keyword:def", "function:f", "comment:# hi"])
    }
    func test_tomlKeyAndTable() {
        XCTAssertEqual(kinds("name = \"pi\"", "pi.toml"), ["key:name", "string:\"pi\""])
        XCTAssertEqual(kinds("[tool.x]", "pi.toml"), ["type:[tool.x]"])
    }
    func test_markdownHeading() {
        XCTAssertEqual(kinds("## Title", "a.md"), ["heading:## Title"])
    }
    func test_blockCommentContinuation() {
        XCTAssertEqual(kinds(" * docs here", "a.ts"), ["comment:* docs here"])
    }
    func test_unknownExtensionStillColoursStringsAndNumbers() {
        XCTAssertEqual(kinds("x = \"a\" 12", "file.xyz"), ["string:\"a\"", "number:12"])
    }
}


final class PullPreviewTests: XCTestCase {
    func test_parserReadsOptionalSubject() {
        let out = "\u{1e}abc\u{1f}Ann\u{1f}a@x\u{1f}1700000000\u{1f}Fix the thing, again\n\n3\t1\tsrc/a.rs\n"
        let c = ActivityParser.parse(out)
        XCTAssertEqual(c.count, 1)
        XCTAssertEqual(c[0].subject, "Fix the thing, again")
        XCTAssertEqual(c[0].additions, 3)
        XCTAssertEqual(c[0].files, 1)
        // the 4-field activity format still parses, with no subject
        XCTAssertEqual(ActivityParser.parse("\u{1e}abc\u{1f}Ann\u{1f}a@x\u{1f}1700000000\n")[0].subject, "")
    }

    func test_totalsCountBinariesAsFilesWithoutLines() {
        let t = PullPreviewBuilder.totals(numstat: "10\t2\ta.rs\n-\t-\timg.png\n5\t0\tb.md\n")
        XCTAssertEqual(t.files, 3)
        XCTAssertEqual(t.additions, 15)
        XCTAssertEqual(t.deletions, 2)
    }

    func test_overlapFindsLocalChangesThatIncomingTouches() {
        XCTAssertEqual(PullPreviewBuilder.overlap(incoming: ["b.rs", "a.rs", "c.rs"], local: ["a.rs", "z.rs", "c.rs"]), ["a.rs", "c.rs"])
        XCTAssertEqual(PullPreviewBuilder.overlap(incoming: ["a.rs"], local: []), [])
    }

    func test_blockedWhenDivergedOrOverlapping() {
        func make(ahead: Int, conflicts: [String]) -> PullPreview {
            PullPreview(upstream: "origin/main", commits: [], totalCommits: 3, files: 1, additions: 1, deletions: 0,
                        ahead: ahead, conflictingFiles: conflicts)
        }
        XCTAssertFalse(make(ahead: 0, conflicts: []).isBlocked)
        XCTAssertTrue(make(ahead: 1, conflicts: []).isBlocked)
        XCTAssertTrue(make(ahead: 0, conflicts: ["a"]).isBlocked)
        XCTAssertFalse(make(ahead: 1, conflicts: []).canFastForward)
    }
}


final class AttributionTests: XCTestCase {
    // Real shapes from the inferx history.
    private let claudeBody = """
    Show the CLI commands in two columns with tabbed code windows

    🤖 Generated with [Claude Code](https://claude.com/claude-code)

    Co-authored-by: Claude Opus 5.5 <noreply@anthropic.com>
    """

    func test_claudeCodeCommitIsAssistedWithModel() {
        let a = AgentDetector.attribution(name: "tin-chung-architect", email: "tin@architect.co", body: claudeBody)
        XCTAssertEqual(a.role, .assisted)
        XCTAssertEqual(a.agent, .claude)
        XCTAssertEqual(a.model, "Claude Opus 5.5")
        XCTAssertTrue(a.isAgentInvolved)
    }

    func test_trailerAloneAndMarkerAlone() {
        let t = AgentDetector.attribution(name: "A", email: "a@x", body: "Fix\n\nCo-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>")
        XCTAssertEqual(t.role, .assisted)
        XCTAssertEqual(t.model, "Claude Sonnet 5.5")
        let m = AgentDetector.attribution(name: "A", email: "a@x", body: "Fix\n\n🤖 Generated with [Claude Code](https://claude.com/claude-code)")
        XCTAssertEqual(m.role, .assisted)
        XCTAssertEqual(m.model, nil)
    }

    func test_humanCoAuthorAndMereMentionsAreNotAgents() {
        XCTAssertEqual(AgentDetector.attribution(name: "A", email: "a@x", body: "Pair\n\nCo-authored-by: Loc Nguyen <loc@architect.co>").role, .human)
        XCTAssertEqual(AgentDetector.attribution(name: "A", email: "a@x", body: "Claude Code relies on this. A reasoning model can").role, .human)
        XCTAssertEqual(AgentDetector.attribution(name: "A", email: "a@x", body: "").role, .human)
    }

    func test_agentAndBotIdentities() {
        XCTAssertEqual(AgentDetector.attribution(name: "Claude", email: "noreply@anthropic.com", body: "x").role, .agent)
        let cop = AgentDetector.attribution(name: "copilot-swe-agent[bot]", email: "198982749+Copilot@users.noreply.github.com", body: "")
        XCTAssertEqual(cop.role, .agent)
        XCTAssertEqual(cop.agent, .copilot)
        XCTAssertEqual(AgentDetector.attribution(name: "dependabot[bot]", email: "49699333+dependabot[bot]@users.noreply.github.com", body: "").role, .bot)
        XCTAssertEqual(AgentDetector.attribution(name: "github-actions[bot]", email: "x@users.noreply.github.com", body: "").role, .bot)
        XCTAssertEqual(AgentDetector.attribution(name: "dependabot[bot]", email: "d@x", body: "").agent, nil)
    }

    func test_otherAgentMarkers() {
        XCTAssertEqual(AgentDetector.attribution(name: "A", email: "a@x", body: "x\n\nCo-authored-by: Cursor Agent <cursoragent@cursor.com>").agent, .cursor)
        XCTAssertEqual(AgentDetector.attribution(name: "A", email: "a@x", body: "x\n\nGenerated by Codex").agent, .codex)
    }

    func test_branchAndPathDetection() {
        XCTAssertEqual(AgentDetector.agent(forBranch: "claude/architect-mcp-cli-redesign-c97d62"), .claude)
        XCTAssertEqual(AgentDetector.agent(forBranch: "codex/fix"), .codex)
        XCTAssertEqual(AgentDetector.agent(forBranch: "tin/book-events"), nil)
        XCTAssertEqual(AgentDetector.agent(forBranch: "claude"), nil)
        XCTAssertEqual(AgentDetector.agent(forPath: "/Users/t/Developer/inferx/.claude/worktrees/brave-williams-b8bc2e"), .claude)
        XCTAssertEqual(AgentDetector.agent(forPath: "/Users/t/Developer/inferx"), nil)
    }

    func test_pullRequestAgent() {
        func pr(_ head: String, _ author: String) -> PullRequest { PullRequest(number: 1, title: "t", head: head, base: "main", author: author) }
        XCTAssertEqual(pr("claude/x", "tin").agent, .claude)
        XCTAssertEqual(pr("fix", "app/copilot-swe-agent").agent, .copilot)
        XCTAssertEqual(pr("tin/x", "tin").agent, nil)
    }

    func test_logParserCarriesAttributionFromMultilineBody() {
        let rec = "abc\u{1f}def\u{1f}Tin\u{1f}t@x\u{1f}1700000000\u{1f}HEAD -> refs/heads/main\u{1f}Subject\u{1f}Body\n\nCo-authored-by: Claude Fable 5.2 <noreply@anthropic.com>\n\u{1e}"
        let c = GitRepository.parseLog(rec)
        XCTAssertEqual(c.count, 1)
        XCTAssertEqual(c[0].attribution.model, "Claude Fable 5.2")
        XCTAssertEqual(c[0].subject, "Subject")
    }

    func test_activityParserHandlesBodyAndEndMarker() {
        let out = "\u{1e}h1\u{1f}Ann\u{1f}a@x\u{1f}1700000000\u{1f}Subj\u{1f}Line one\n\nCo-authored-by: Claude Opus 5.5 <noreply@anthropic.com>\n\u{1d}\n\n10\t2\tsrc/a.rs\n"
        let c = ActivityParser.parse(out)
        XCTAssertEqual(c.count, 1)
        XCTAssertEqual(c[0].additions, 10)
        XCTAssertEqual(c[0].files, 1)
        XCTAssertEqual(c[0].attribution.role, .assisted)
        XCTAssertEqual(c[0].subject, "Subj")
    }

    func test_filterAndSharesIgnoreTheFilterForCounts() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let d = cal.date(from: DateComponents(year: 2026, month: 3, day: 5, hour: 12))!
        func stat(_ name: String, _ attr: Attribution) -> CommitStat {
            CommitStat(hash: UUID().uuidString, name: name, email: "x", date: d, additions: 5, deletions: 1, files: 1,
                       keptAdditions: 5, keptDeletions: 1, keptFiles: 1, attribution: attr)
        }
        let opus = Attribution(role: .assisted, agent: .claude, model: "Claude Opus 5.5")
        let sonnet = Attribution(role: .assisted, agent: .claude, model: "Claude Sonnet 5.5")
        let commits = [stat("Ann", opus), stat("Ann", opus), stat("Ann", sonnet), stat("Bob", .human),
                       stat("dependabot[bot]", Attribution(role: .bot, agent: nil, model: nil))]
        let since = cal.date(from: DateComponents(year: 2026, month: 3, day: 1))!
        let until = cal.date(from: DateComponents(year: 2026, month: 3, day: 10))!

        let all = ActivityAnalyzer.summarize(commits, since: since, until: until, calendar: cal)
        XCTAssertEqual(all.totalCommits, 5)
        XCTAssertEqual(all.agentInvolvedCommits, 3)
        XCTAssertEqual(all.agentShare, 0.6, accuracy: 0.0001)
        XCTAssertEqual(all.models.map(\.model), ["Claude Opus 5.5", "Claude Sonnet 5.5"])
        XCTAssertEqual(all.models.first?.commits, 2)
        XCTAssertEqual(all.contributors.first { $0.name == "Ann" }?.agentCommits, 3)

        let humans = ActivityAnalyzer.summarize(commits, since: since, until: until, filter: .humans, calendar: cal)
        XCTAssertEqual(humans.totalCommits, 1)
        XCTAssertEqual(humans.contributors.map(\.name), ["Bob"])
        XCTAssertEqual(humans.allCommits, 5)                    // share still computed over everything
        XCTAssertEqual(humans.agentShare, 0.6, accuracy: 0.0001)
        XCTAssertEqual(ActivityAnalyzer.summarize(commits, since: since, until: until, filter: .agents, calendar: cal).totalCommits, 3)
        XCTAssertEqual(ActivityAnalyzer.summarize(commits, since: since, until: until, filter: .bots, calendar: cal).totalCommits, 1)
    }
}


final class IdentityAndModelTests: XCTestCase {
    func test_modelNamesAreNormalized() {
        let a = { (body: String) in AgentDetector.attribution(name: "A", email: "a@x", body: body).model }
        XCTAssertEqual(a("x\n\nCo-authored-by: Claude Opus 5.5 (1M context) <noreply@anthropic.com>"), "Claude Opus 5.5")
        XCTAssertEqual(a("x\n\nCo-authored-by: Claude Code <noreply@anthropic.com>"), nil)
        XCTAssertEqual(a("x\n\nCo-authored-by: Claude <noreply@anthropic.com>"), nil)
        XCTAssertEqual(a("x\n\nCo-authored-by: Claude Fable 5.2 <noreply@anthropic.com>"), "Claude Fable 5.2")
    }

    func test_sameEmailMergesDifferentNames() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let d = cal.date(from: DateComponents(year: 2026, month: 3, day: 5, hour: 12))!
        func stat(_ n: String, _ e: String) -> CommitStat {
            CommitStat(hash: UUID().uuidString, name: n, email: e, date: d, additions: 1, deletions: 0, files: 1,
                       keptAdditions: 1, keptDeletions: 0, keptFiles: 1)
        }
        let s = ActivityAnalyzer.summarize([stat("Kevin Jasieniecki", "kevin@a.co"), stat("kevin-jasieniecki-architect", "kevin@a.co"),
                                            stat("Alex", "alex@a.co")],
                                           since: cal.date(from: DateComponents(year: 2026, month: 3, day: 1)),
                                           until: cal.date(from: DateComponents(year: 2026, month: 3, day: 10))!, calendar: cal)
        XCTAssertEqual(s.contributors.count, 2)
        XCTAssertEqual(s.contributors.first { $0.commits == 2 } != nil, true)
    }

    func test_sharedOrPlaceholderEmailsDoNotMergeStrangers() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let d = cal.date(from: DateComponents(year: 2026, month: 3, day: 5, hour: 12))!
        func stat(_ n: String, _ e: String) -> CommitStat {
            CommitStat(hash: UUID().uuidString, name: n, email: e, date: d, additions: 1, deletions: 0, files: 1,
                       keptAdditions: 1, keptDeletions: 0, keptFiles: 1)
        }
        for shared in ["git@company.com", "dev@company.com", "x@x", "unknown@localhost"] {
            let s = ActivityAnalyzer.summarize([stat("Ann", shared), stat("Bob", shared)],
                                               since: cal.date(from: DateComponents(year: 2026, month: 3, day: 1)),
                                               until: cal.date(from: DateComponents(year: 2026, month: 3, day: 10))!, calendar: cal)
            XCTAssertEqual(s.contributors.count, 2)
        }
    }

    func test_noreplyEmailsDoNotMergeStrangers() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let d = cal.date(from: DateComponents(year: 2026, month: 3, day: 5, hour: 12))!
        func stat(_ n: String) -> CommitStat {
            CommitStat(hash: UUID().uuidString, name: n, email: "noreply@github.com", date: d, additions: 1, deletions: 0, files: 1,
                       keptAdditions: 1, keptDeletions: 0, keptFiles: 1)
        }
        let s = ActivityAnalyzer.summarize([stat("Ann"), stat("Bob")], since: cal.date(from: DateComponents(year: 2026, month: 3, day: 1)),
                                           until: cal.date(from: DateComponents(year: 2026, month: 3, day: 10))!, calendar: cal)
        XCTAssertEqual(s.contributors.count, 2)
    }
}

final class FleetTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func entry(name: String = "wt", dirty: [String] = [], ahead: Int = 0, behind: Int = 0,
                       unpushed: Int? = nil, gone: Bool = false, landed: Int? = nil, merged: Bool = false,
                       activityAgo: TimeInterval? = 3600, main: Bool = false, locked: Bool = false,
                       changed: [String] = []) -> FleetEntry {
        FleetEntry(path: "/r/\(name)", name: name, branch: "claude/\(name)", head: "abc", isMain: main, isLocked: locked, isPrunable: false,
                   dirtyFiles: dirty, ahead: ahead, behind: behind, isMerged: merged, prLanded: landed, lastCommit: nil, lastSubject: "",
                   lastActivity: activityAgo.map { now.addingTimeInterval(-$0) }, changedFiles: changed, agent: .claude,
                   assistedBy: nil, model: nil, unpushed: unpushed ?? ahead, upstreamGone: gone)
    }
    private func status(_ e: FleetEntry, running: Bool = false, pr: Bool = false, trustGone: Bool = false) -> FleetStatus {
        Fleet.status(e, running: running, hasOpenPR: pr, trustRemoteGone: trustGone, now: now)
    }

    func test_statusPriority() {
        XCTAssertEqual(status(entry(merged: true), running: true), .running)
        XCTAssertEqual(status(entry(activityAgo: 60)), .active)
        XCTAssertEqual(status(entry(dirty: ["a.rs"], activityAgo: 3 * 3600)), .dirty)
        XCTAssertEqual(status(entry(ahead: 2), pr: true), .inReview)
        XCTAssertEqual(status(entry(merged: true)), .merged)
        XCTAssertEqual(status(entry(ahead: 2, unpushed: 2)), .unpushed)
        XCTAssertEqual(status(entry(ahead: 2, unpushed: 0)), .pushed)                       // on the remote, no PR yet
        XCTAssertEqual(status(entry(ahead: 2, unpushed: 0, activityAgo: 20 * 86_400)), .stale)
        XCTAssertEqual(status(entry(ahead: 2, unpushed: 2, activityAgo: 20 * 86_400)), .unpushed)   // old but at risk: still flagged
        XCTAssertEqual(status(entry(activityAgo: 3600)), .clean)
    }

    func test_squashMergedWorkIsRecognisedFromTheMergedPR() {
        XCTAssertEqual(status(entry(ahead: 3, unpushed: 0, landed: 412)), .merged)           // not a git ancestor, but its PR merged
        XCTAssertEqual(status(entry(ahead: 3, unpushed: 3, landed: 412)), .merged)           // remote branch deleted after the merge
    }

    func test_landedByCopiesEverythingElse() {
        let e = entry(name: "x", dirty: ["a"], ahead: 3, unpushed: 3, gone: true)
        XCTAssertTrue(e.needsPRLookup == false || e.dirtyFiles.count == 1)                 // dirty entries still copy through intact
        let l = e.landed(by: 99)
        XCTAssertEqual(l.prLanded, 99)
        XCTAssertEqual(l.dirtyFiles, ["a"])
        XCTAssertEqual(l.unpushed, 3)
        XCTAssertEqual(l.name, "x")
        XCTAssertFalse(l.needsPRLookup)
    }

    func test_onlyDeletedUnconfirmedBranchesNeedALookup() {
        XCTAssertTrue(entry(ahead: 2, unpushed: 2, gone: true).needsPRLookup)
        XCTAssertFalse(entry(ahead: 2, unpushed: 2, gone: true, landed: 5).needsPRLookup)       // already confirmed
        XCTAssertFalse(entry(ahead: 2, unpushed: 2).needsPRLookup)                               // remote still exists
        XCTAssertFalse(entry(ahead: 0, gone: true).needsPRLookup)                                // nothing unique to protect
        XCTAssertFalse(entry(ahead: 2, unpushed: 2, gone: true, main: true).needsPRLookup)
    }

    func test_deletedRemoteAloneIsNotProofUnlessPRDataIsMissing() {
        let gone = entry(ahead: 3, unpushed: 3, gone: true)          // could be new commits made after the branch was deleted
        XCTAssertEqual(status(gone), .unpushed)
        XCTAssertEqual(status(gone, trustGone: true), .merged)       // gh unavailable: best available evidence
    }

    func test_dirtyMergedWorktreeIsNeverMergedOrRemovable() {
        let e = entry(dirty: ["a.rs"], merged: true, activityAgo: 3 * 3600)
        XCTAssertEqual(status(e), .dirty)
        XCTAssertFalse(Fleet.isRemovable(e, status: status(e)))
    }

    func test_removableOnlyWhenNothingCanBeLost() {
        let merged = entry(merged: true)
        XCTAssertTrue(Fleet.isRemovable(merged, status: status(merged)))
        XCTAssertFalse(Fleet.isRemovable(entry(merged: true, main: true), status: .merged))
        XCTAssertFalse(Fleet.isRemovable(entry(merged: true, locked: true), status: .merged))
        XCTAssertFalse(Fleet.isRemovable(entry(ahead: 3), status: .unpushed))
    }

    func test_overlapIsScopedToLiveWorktreesAndHotFirst() {
        let list = [
            entry(name: "run", dirty: ["src/lib.rs"], changed: ["src/lib.rs", "docs/x.md", "package-lock.json"]),
            entry(name: "rev", ahead: 1, unpushed: 0, changed: ["src/lib.rs", "docs/x.md"]),
            entry(name: "old", ahead: 1, unpushed: 0, activityAgo: 30 * 86_400, changed: ["src/lib.rs", "docs/x.md"]),     // stale: ignored
            entry(name: "landed", merged: true, changed: ["src/lib.rs"]),                                                     // merged: ignored
            entry(name: "main", main: true, changed: ["src/lib.rs"]),
            entry(name: "p1", ahead: 1, unpushed: 1, activityAgo: 5 * 86_400, changed: ["api.rs"]),
            entry(name: "p2", ahead: 1, unpushed: 1, activityAgo: 5 * 86_400, changed: ["api.rs"]),
        ]
        let o = FleetOverlap.find(list) { Fleet.status($0, running: false, hasOpenPR: $0.name == "rev", now: now) }
        XCTAssertEqual(o.map(\.file), ["docs/x.md", "src/lib.rs", "api.rs"])               // hot first, then widest, then by name; lockfile and stale ignored
        XCTAssertEqual(o[0].worktrees, ["rev", "run"])
        XCTAssertTrue(o[0].isHot)
        XCTAssertFalse(o[2].isHot)                                                           // p1/p2 are unpushed but idle
    }

    func test_parsesLsofAndFindsAgentsByProcess() {
        let lsof = "p100\nclaude\nn/Users/t/inferx/.claude/worktrees/brave\n"
            .replacingOccurrences(of: "claude\n", with: "cclaude\n")
            + "p200\ncnode\nn/Users/t/inferx/.claude/worktrees/quick/gui\n"
            + "p300\ncSafari\nn/Users/t\n"
            + "p400\ncClaude\nn/Applications/Claude.app\n"
        let ps = "  100 /Users/t/Library/claude-code/claude --output\n  200 /usr/local/bin/node /usr/lib/node_modules/@anthropic-ai/claude-code/cli.js\n  300 /Applications/Safari\n"
        let r = AgentProcesses.parse(lsof: lsof, ps: ps)
        XCTAssertEqual(r.map(\.kind), [.claude, .claude])
        XCTAssertEqual(r.map(\.pid), [100, 200])
        XCTAssertEqual(AgentProcesses.match(r, worktree: "/Users/t/inferx/.claude/worktrees/quick")?.pid, 200)   // cwd is a subfolder
        XCTAssertEqual(AgentProcesses.match(r, worktree: "/Users/t/inferx/.claude/worktrees/brave")?.pid, 100)
        XCTAssertEqual(AgentProcesses.match(r, worktree: "/Users/t/inferx/.claude/worktrees/brav"), nil)         // prefix of a name is not a match
    }
}


final class SlugTests: XCTestCase {
    func test_slugFromRemoteURLs() {
        XCTAssertEqual(GitHubClient.slug(fromRemote: "https://github.com/architect-xyz/liquid.git\n"), "architect-xyz/liquid")
        XCTAssertEqual(GitHubClient.slug(fromRemote: "git@github.com:architect-xyz/liquid.git"), "architect-xyz/liquid")
        XCTAssertEqual(GitHubClient.slug(fromRemote: "ssh://git@github.com/o/r"), "o/r")
        XCTAssertEqual(GitHubClient.slug(fromRemote: "https://gitlab.com/o/r.git"), nil)
        XCTAssertEqual(GitHubClient.slug(fromRemote: "https://github.com/onlyowner"), nil)
    }
}


final class InboxTests: XCTestCase {
    private let ctx = InboxBuilder.Context(me: "tin", mergedHeads: ["parent-branch"], defaultBase: "origin/main")
    private func pr(_ n: Int, author: String = "tin", base: String = "main", draft: Bool = false, review: PullRequest.Review = .none,
                    checks: PullRequest.Checks = .none, reviewers: [String] = [], merge: PullRequest.Mergeable = .unknown,
                    updated: TimeInterval = 100) -> PullRequest {
        PullRequest(number: n, title: "PR \(n)", head: "h\(n)", base: base, author: author, isDraft: draft, review: review, checks: checks,
                    reviewers: reviewers, updatedAt: Date(timeIntervalSince1970: updated), mergeable: merge)
    }
    private func build(_ prs: [PullRequest]) -> [InboxItem] { InboxBuilder.build(prs: prs, worktrees: [], context: ctx) }

    func test_reviewRequestedOnlyForOthersNonDraftPRs() {
        XCTAssertEqual(build([pr(1, author: "ann", reviewers: ["tin"])]).map(\.kind), [.reviewRequested])
        XCTAssertEqual(build([pr(2, author: "ann", draft: true, reviewers: ["tin"])]).count, 0)
        XCTAssertEqual(build([pr(3, author: "ann", reviewers: ["bob"])]).count, 0)
        XCTAssertEqual(build([pr(4, author: "tin", reviewers: ["tin"])]).count, 0)          // your own PR is never "review requested"
    }

    func test_myPRsSurfaceTheirMostUrgentProblemAndListTheRest() {
        let i = build([pr(1, review: .changesRequested, checks: .failing, merge: .conflicting)])
        XCTAssertEqual(i.count, 1)
        XCTAssertEqual(i[0].kind, .conflicts)
        XCTAssertTrue(i[0].detail.contains("requested changes"))
        XCTAssertTrue(i[0].detail.contains("Checks are failing"))
    }

    func test_otherPeoplesPRsNeverAppearAsProblems() {
        XCTAssertEqual(build([pr(1, author: "ann", review: .changesRequested, checks: .failing)]).count, 0)
    }

    func test_draftsDoNotNagAboutCI() {
        XCTAssertEqual(build([pr(1, draft: true, checks: .failing)]).count, 0)
        XCTAssertEqual(build([pr(2, checks: .failing)]).map(\.kind), [.ciFailing])
    }

    func test_stackWhoseParentMergedNeedsRestack() {
        XCTAssertEqual(build([pr(1, base: "parent-branch")]).map(\.kind), [.needsRestack])
        XCTAssertEqual(build([pr(2, base: "still-open-parent")]).count, 0)
    }

    func test_readyToMergeNeedsApprovalAndNoProblems() {
        XCTAssertEqual(build([pr(1, review: .approved, checks: .passing)]).map(\.kind), [.readyToMerge])
        XCTAssertEqual(build([pr(2, review: .approved, checks: .failing)]).map(\.kind), [.ciFailing])
        XCTAssertEqual(build([pr(3, draft: true, review: .approved, checks: .passing)]).count, 0)
    }

    func test_sortedByUrgencyThenRecency() {
        let i = build([pr(1, review: .approved, checks: .passing, updated: 900), pr(2, checks: .failing, updated: 100),
                       pr(3, author: "ann", reviewers: ["tin"], updated: 50), pr(4, checks: .failing, updated: 500)])
        XCTAssertEqual(i.map(\.id), ["pr:3", "pr:4", "pr:2", "pr:1"])
    }

    func test_agentWorktreesOnlyWhenAtRiskAndAgentOwned() {
        func wt(_ name: String, agent: AgentKind?, unpushed: Int, dirty: [String], main: Bool = false) -> FleetEntry {
            FleetEntry(path: "/r/\(name)", name: name, branch: "claude/\(name)", head: "a", isMain: main, isLocked: false, isPrunable: false,
                       dirtyFiles: dirty, ahead: unpushed, behind: 0, isMerged: false, prLanded: nil, lastCommit: nil, lastSubject: "",
                       lastActivity: nil, changedFiles: [], agent: agent, assistedBy: nil, model: nil, unpushed: unpushed, upstreamGone: false)
        }
        let items = InboxBuilder.build(prs: [], worktrees: [
            (wt("a", agent: .claude, unpushed: 3, dirty: []), .unpushed),
            (wt("b", agent: .claude, unpushed: 0, dirty: ["x", "y"]), .dirty),
            (wt("c", agent: nil, unpushed: 2, dirty: []), .unpushed),                   // not an agent worktree
            (wt("main", agent: .claude, unpushed: 0, dirty: ["z"], main: true), .dirty),  // never the main checkout
            (wt("d", agent: .claude, unpushed: 0, dirty: []), .running),
        ], context: ctx)
        XCTAssertEqual(items.map(\.id), ["wt:/r/a", "wt:/r/b"])
        XCTAssertEqual(items.map(\.kind), [.unpushedWork, .idleChanges])
        XCTAssertTrue(items[0].detail.contains("3 commits"))
    }

    func test_unpushedCommitsOutrankUncommittedEdits() {
        func wt(unpushed: Int, dirty: [String], landed: Int? = nil) -> FleetEntry {
            FleetEntry(path: "/r/x", name: "x", branch: "claude/x", head: "a", isMain: false, isLocked: false, isPrunable: false,
                       dirtyFiles: dirty, ahead: unpushed, behind: 0, isMerged: false, prLanded: landed, lastCommit: nil, lastSubject: "",
                       lastActivity: nil, changedFiles: [], agent: .claude, assistedBy: nil, model: nil, unpushed: unpushed, upstreamGone: false)
        }
        // Status says "dirty" (it outranks unpushed), but 44 commits exist nowhere else: lead with that.
        let both = InboxBuilder.build(prs: [], worktrees: [(wt(unpushed: 44, dirty: ["a", "b"]), .dirty)], context: ctx)
        XCTAssertEqual(both.map(\.kind), [.unpushedWork])
        XCTAssertTrue(both[0].detail.contains("44 commits exist only on this machine"))
        XCTAssertTrue(both[0].detail.contains("plus 2 uncommitted files"))
        // Only uncommitted edits: the lesser item.
        XCTAssertEqual(InboxBuilder.build(prs: [], worktrees: [(wt(unpushed: 0, dirty: ["a"]), .dirty)], context: ctx).map(\.kind), [.idleChanges])
        // Its work landed through a merged PR: the local commits aren't at risk, so only the edits matter.
        XCTAssertEqual(InboxBuilder.build(prs: [], worktrees: [(wt(unpushed: 5, dirty: ["a"], landed: 9), .dirty)], context: ctx).map(\.kind), [.idleChanges])
    }

    func test_dismissedItemsReturnOnlyWhenTheyChange() {
        let items = build([pr(1, checks: .failing, updated: 100), pr(2, checks: .failing, updated: 300)])
        let hidden = InboxBuilder.visible(items, dismissed: ["pr:1": Date(timeIntervalSince1970: 200), "pr:2": Date(timeIntervalSince1970: 200)])
        XCTAssertEqual(hidden.map(\.id), ["pr:2"])                       // pr:2 changed after it was dismissed
        XCTAssertEqual(InboxBuilder.visible(items, dismissed: [:]).count, 2)
    }
}

final class RiskTests: XCTestCase {
    private func rank(_ f: [(String, Int, Int)]) -> [RiskFile] { RiskRanker.rank(f.map { (path: $0.0, additions: $0.1, deletions: $0.2) }) }

    func test_readingOrderPutsRiskFirstAndNoiseLast() {
        let r = rank([("docs/guide.md", 40, 2), ("package-lock.json", 3000, 2900), ("src/service/handler.rs", 60, 20),
                      ("db/migrations/0042_add_index.sql", 12, 0), ("src/auth/token.rs", 8, 3), ("web/app.test.ts", 30, 0)])
        XCTAssertEqual(r.map(\.path), ["db/migrations/0042_add_index.sql", "src/auth/token.rs", "src/service/handler.rs",
                                      "web/app.test.ts", "docs/guide.md", "package-lock.json"])
        XCTAssertEqual(r.first?.category, .migration)
        XCTAssertEqual(r.last?.category, .generated)
    }

    func test_removedTestsAreFlaggedAndOutrankCode() {
        let r = rank([("src/core.rs", 20, 5), ("tests/it/orders.rs", 2, 90)])
        XCTAssertEqual(r[0].path, "tests/it/orders.rs")
        XCTAssertTrue(r[0].reasons.contains("Tests removed or weakened"))
        XCTAssertEqual(rank([("tests/it/orders.rs", 40, 5)])[0].category, .tests)
        XCTAssertEqual(rank([("tests/it/orders.rs", 40, 5)])[0].reasons, [])
    }

    func test_infraApiAndDependenciesAreRecognised() {
        XCTAssertEqual(rank([(".github/workflows/ci.yml", 3, 1)])[0].category, .infra)
        XCTAssertEqual(rank([("docs/openapi.json", 3, 1)])[0].category, .api)
        XCTAssertEqual(rank([("rs/sdk/src/lib.rs", 3, 1)])[0].category, .api)
        XCTAssertEqual(rank([("web/package.json", 3, 1)])[0].category, .dependency)
        XCTAssertEqual(rank([("Cargo.toml", 3, 1)])[0].category, .dependency)
    }

    // Found on real data: these were misread by substring matching.
    func test_wholeWordsNotSubstrings() {
        XCTAssertEqual(rank([("rs/sdk-internal/db/tests/it/buyer_reports.rs", 152, 0)])[0].category, .tests)       // a test in a `db` crate
        XCTAssertEqual(rank([("rs/sdk-internal/db/src/access/workspaces.rs", 24, 0)])[0].category, .core)         // `db` is not a migration
        XCTAssertEqual(rank([("rs/sdk-internal/clickhouse/Cargo.toml", 1, 0)])[0].category, .dependency)          // manifest wins over a path word
        XCTAssertEqual(rank([("rs/sdk-internal/clickhouse/src/lib.rs", 1, 0)])[0].category, .core)                // `sdk-internal` is not `sdk`
        XCTAssertEqual(rank([("docs/authors.md", 5, 0)])[0].category, .docs)                                       // `authors` is not `auth`
        XCTAssertEqual(rank([("rs/api-gateway/src/routes/admin.rs", 10, 0)])[0].category, .core)
        XCTAssertEqual(rank([("rs/sdk/src/lib.rs", 3, 1)])[0].category, .api)                                      // a real `sdk` directory still counts
        XCTAssertEqual(rank([("src/auth/session.rs", 3, 1)])[0].category, .security)
        XCTAssertEqual(rank([("db/migrations/0042_add_index.sql", 3, 1)])[0].category, .migration)
        XCTAssertEqual(rank([("sql/report.sql", 3, 1)])[0].category, .migration)
    }

    func test_largeChangesAreCalledOut() {
        XCTAssertTrue(rank([("src/engine.rs", 500, 120)])[0].reasons.contains("Large change"))
        XCTAssertFalse(rank([("src/engine.rs", 5, 1)])[0].reasons.contains("Large change"))
    }

    func test_scoreStaysInRange() {
        for r in rank([("db/migrations/1.sql", 100_000, 100_000), ("a.md", 0, 0)]) { XCTAssertTrue(r.score >= 0 && r.score <= 100) }
    }
}

final class PRDetailTests: XCTestCase {
    private let json = """
    {"number":3471,"title":"Send the cap","body":"Body text","headRefName":"tin/dispatch-request-cap","baseRefName":"main",
     "url":"https://github.com/o/r/pull/3471",
     "files":[{"path":"rs/a.rs","additions":10,"deletions":2},{"path":"docs/openapi.json","additions":4,"deletions":0}],
     "statusCheckRollup":[
       {"__typename":"CheckRun","name":"rust-tests","conclusion":"FAILURE","status":"COMPLETED","detailsUrl":"https://github.com/o/r/runs/1"},
       {"__typename":"CheckRun","name":"lint","conclusion":"SUCCESS","status":"COMPLETED","detailsUrl":"https://github.com/o/r/runs/2"},
       {"__typename":"StatusContext","context":"ci/deploy","state":"ERROR","targetUrl":"https://ci.example/9"}],
     "reviews":[
       {"author":{"login":"ann"},"state":"COMMENTED","body":"first pass"},
       {"author":{"login":"ann"},"state":"CHANGES_REQUESTED","body":"Please add a test.\\nAnd rename x."},
       {"author":{"login":"bob"},"state":"APPROVED","body":""}]}
    """

    func test_decodesFilesFailingChecksAndLatestReviews() throws {
        let d = try GitHubClient.decodeDetail(Data(json.utf8))
        XCTAssertEqual(d.number, 3471)
        XCTAssertEqual(d.files.count, 2)
        XCTAssertEqual(d.failing.map(\.name), ["rust-tests", "ci/deploy"])                  // CheckRun and StatusContext both understood
        XCTAssertEqual(d.failing[0].url?.absoluteString, "https://github.com/o/r/runs/1")
        XCTAssertEqual(d.changesRequested.map(\.author), ["ann"])                           // ann's latest review replaced her first
        XCTAssertTrue(d.changesRequested[0].body.contains("add a test"))
        XCTAssertEqual(d.reviews.map(\.author), ["ann"])                                    // bob's empty approval carries no content
        XCTAssertEqual(d.risk.first?.path, "docs/openapi.json")
    }

    func test_decodesInlineCommentsSkippingReplies() throws {
        let c = """
        [{"user":{"login":"ann"},"path":"rs/a.rs","line":42,"body":"Why not a match?","in_reply_to_id":null},
         {"user":{"login":"tin"},"path":"rs/a.rs","line":42,"body":"Fixed","in_reply_to_id":123},
         {"user":{"login":"ann"},"path":"rs/b.rs","line":null,"original_line":7,"body":"Stale line","in_reply_to_id":null}]
        """
        let r = try GitHubClient.decodeInlineComments(Data(c.utf8))
        XCTAssertEqual(r.map(\.path), ["rs/a.rs", "rs/b.rs"])
        XCTAssertEqual(r.map(\.line), [42, 7])
    }
}

final class AgentPromptTests: XCTestCase {
    private func prompt(_ kind: InboxKind, comments: [InlineComment] = []) throws -> String {
        let json = """
        {"number":7,"title":"T","body":"","headRefName":"claude/x","baseRefName":"main","files":[{"path":"db/migrations/1.sql","additions":5,"deletions":0},{"path":"package-lock.json","additions":900,"deletions":800}],
         "statusCheckRollup":[{"name":"rust-tests","conclusion":"FAILURE","detailsUrl":"https://x/1"}],
         "reviews":[{"author":{"login":"ann"},"state":"CHANGES_REQUESTED","body":"Add a test"}]}
        """
        let d = try GitHubClient.decodeDetail(Data(json.utf8))
        let pr = PullRequest(number: 7, title: "T", head: "claude/x", base: "main", author: "tin")
        return AgentPrompt.forPullRequest(pr, kind: kind, detail: d, comments: comments, base: "origin/main")
    }

    func test_changesRequestedPromptCarriesFeedbackAndRiskOrder() throws {
        let p = try prompt(.changesRequested, comments: [InlineComment(author: "ann", path: "rs/a.rs", line: 42, body: "Why not a match?")])
        XCTAssertTrue(p.contains("pull request #7"))
        XCTAssertTrue(p.contains("Goal: address the review feedback"))
        XCTAssertTrue(p.contains("rust-tests (https://x/1)"))
        XCTAssertTrue(p.contains("@ann (changes requested): Add a test"))
        XCTAssertTrue(p.contains("rs/a.rs:42 @ann: Why not a match?"))
        XCTAssertTrue(p.contains("db/migrations/1.sql"))
        XCTAssertFalse(p.contains("package-lock.json"))                                  // generated files aren't worth reading
        XCTAssertTrue(p.contains("Don't force-push"))
    }

    func test_reviewPromptIsReadOnly() throws {
        let p = try prompt(.reviewRequested)
        XCTAssertTrue(p.contains("Goal: review this PR"))
        XCTAssertTrue(p.contains("read-only"))
        XCTAssertFalse(p.contains("Don't force-push"))
    }

    func test_worktreePromptListsUnpushedAndDirty() {
        let p = AgentPrompt.forWorktree(name: "brave-x", branch: "claude/brave-x", unpushed: 3, dirty: ["a.rs", "b.rs"], base: "origin/main")
        XCTAssertTrue(p.contains("`brave-x`"))
        XCTAssertTrue(p.contains("3 commits that exist only on this machine"))
        XCTAssertTrue(p.contains("- a.rs"))
        XCTAssertTrue(p.contains("pull request into `origin/main`"))
    }
}


final class SessionTests: XCTestCase {
    // Lines shaped like the real transcripts: compact JSON, one event per line, many event types we must skip.
    private func lines() -> [String] {
        [
            #"{"type":"custom-title","customTitle":"Send the cap in the dispatch body","sessionId":"s1"}"#,
            #"{"type":"api-request","sessionId":"s1","blob":"xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"}"#,
            #"{"type":"user","sessionId":"s1","isSidechain":false,"cwd":"/r/wt","gitBranch":"claude/x","timestamp":"2026-11-19T04:00:00.000Z","message":{"role":"user","content":"<system-reminder>ignore me</system-reminder>"}}"#,
            #"{"type":"user","sessionId":"s1","isSidechain":false,"cwd":"/r/wt","gitBranch":"claude/x","entrypoint":"claude-desktop","timestamp":"2026-11-19T04:01:00.000Z","message":{"role":"user","content":"Add the cap to the dispatch body. password=hunter2hunter2 please"}}"#,
            #"{"type":"assistant","sessionId":"s1","cwd":"/r/wt","gitBranch":"claude/x","timestamp":"2026-11-19T04:02:00.000Z","message":{"role":"assistant","model":"claude-opus-5-5","usage":{"input_tokens":10,"output_tokens":20,"cache_read_input_tokens":100,"cache_creation_input_tokens":5},"content":[{"type":"text","text":"I'll add it now."},{"type":"tool_use","id":"t1","name":"Edit","input":{"file_path":"/r/wt/rs/a.rs"}},{"type":"tool_use","id":"t2","name":"Bash","input":{"command":"cargo test -p order"}}]}}"#,
            #"{"type":"user","sessionId":"s1","cwd":"/r/wt","gitBranch":"claude/x","timestamp":"2026-11-19T04:03:00.000Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t2","content":"running 4 tests\ntest result: FAILED. 3 passed; 1 failed; 0 ignored"}]},"toolUseResult":{"stdout":"","stderr":"","interrupted":false}}"#,
            #"{"type":"assistant","sessionId":"s1","cwd":"/r/wt","gitBranch":"claude/x","timestamp":"2026-11-19T04:04:00.000Z","message":{"role":"assistant","model":"claude-opus-5-5","usage":{"input_tokens":1,"output_tokens":2},"content":[{"type":"tool_use","id":"t3","name":"Bash","input":{"command":"cargo test -p order"}},{"type":"tool_use","id":"t4","name":"Bash","input":{"command":"gh pr create --title x"}}]}}"#,
            #"{"type":"user","sessionId":"s1","cwd":"/r/wt","gitBranch":"claude/x","timestamp":"2026-11-19T04:05:00.000Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t3","content":"test result: ok. 4 passed; 0 failed"}]},"toolUseResult":{"stdout":"","interrupted":false}}"#,
            #"{"type":"user","sessionId":"s1","cwd":"/r/wt","gitBranch":"claude/x","timestamp":"2026-11-19T04:06:00.000Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t4","content":"https://github.com/o/r/pull/3471"}]},"toolUseResult":{"stdout":"","gitOperation":{"pr":{"action":"created","number":3471,"url":"https://github.com/o/r/pull/3471"},"push":{"branch":"claude/x"}}}}"#,
            #"{"type":"assistant","sessionId":"s1","cwd":"/r/wt","gitBranch":"claude/x","timestamp":"2026-11-19T04:07:00.000Z","message":{"role":"assistant","model":"claude-opus-5-5","usage":{"input_tokens":1,"output_tokens":1},"content":[{"type":"text","text":"Done. The cap is sent and the tests pass."}]}}"#,
        ]
    }

    private func write(_ ls: [String], to url: URL, trailingNewline: Bool = true) {
        try! (ls.joined(separator: "\n") + (trailingNewline ? "\n" : "")).write(to: url, atomically: true, encoding: .utf8)
    }
    private func tmp() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("bg-" + UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    func test_scanExtractsWhatAReviewerNeeds() throws {
        let f = tmp().appendingPathComponent("s1.jsonl")
        write(lines(), to: f)
        let s = try SessionScanner.scan(url: f)!
        XCTAssertEqual(s.id, "s1")
        XCTAssertEqual(s.title, "Send the cap in the dispatch body")
        XCTAssertEqual(s.goal, "Add the cap to the dispatch body. password=[redacted] please")      // credential-shaped value removed
        XCTAssertEqual(s.userTurns, 1)                                                              // the system-reminder-only message isn't a prompt
        XCTAssertEqual(s.assistantTurns, 3)
        XCTAssertEqual(s.cwd, "/r/wt")
        XCTAssertEqual(s.branches, ["claude/x"])
        XCTAssertEqual(s.models, ["claude-opus-5-5"])
        XCTAssertEqual(s.entrypoint, "claude-desktop")
        XCTAssertEqual(s.filesEdited, ["rs/a.rs"])                                                  // relative to the session's directory
        XCTAssertEqual(s.toolCounts["Bash"], 3)
        XCTAssertEqual(s.tests.runs, 2)
        XCTAssertEqual(s.tests.failedRuns, 1)
        XCTAssertEqual(s.tests.lastResult, .passed)                                                 // the later run passed
        XCTAssertEqual(s.prs, [3471])
        XCTAssertEqual(s.pushed, ["claude/x"])
        XCTAssertEqual(s.outcome, "Done. The cap is sent and the tests pass.")
        XCTAssertEqual(s.tokens.input, 12)
        XCTAssertEqual(s.tokens.cacheRead, 100)
        XCTAssertEqual(s.tokens.cacheWrite, 5)
        XCTAssertEqual(s.duration, 7 * 60, accuracy: 1)
    }

    func test_growingFileIsResumedWithoutDoubleCounting() throws {
        let f = tmp().appendingPathComponent("s1.jsonl")
        let all = lines()
        // The last line is half-written, as it can be while an agent is working.
        let partial = String(all.last!.prefix(40))
        write(Array(all.dropLast()) + [partial], to: f, trailingNewline: false)
        let first = try SessionScanner.scan(url: f)!
        XCTAssertEqual(first.assistantTurns, 2)
        XCTAssertEqual(first.outcome, "I'll add it now.")
        write(all, to: f)                                                                           // now complete
        let second = try SessionScanner.scan(url: f, continuing: first)!
        XCTAssertEqual(second.assistantTurns, 3)
        XCTAssertEqual(second.userTurns, 1)
        XCTAssertEqual(second.tests.runs, 2)
        XCTAssertEqual(second.outcome, "Done. The cap is sent and the tests pass.")
        XCTAssertEqual(second.prs, [3471])
    }

    func test_testOutputClassification() {
        XCTAssertEqual(TestRunner.result(output: "test result: ok. 12 passed; 0 failed"), .passed)
        XCTAssertEqual(TestRunner.result(output: "test result: ok. 12 passed; 0 failed\ntest result: FAILED. 1 passed; 2 failed"), .failed)
        XCTAssertEqual(TestRunner.result(output: "error[E0308]: mismatched types"), .failed)
        XCTAssertEqual(TestRunner.result(output: "==== 2 failed, 40 passed in 3.2s ===="), .failed)
        XCTAssertEqual(TestRunner.result(output: "==== 40 passed in 3.2s ===="), .passed)
        XCTAssertEqual(TestRunner.result(output: "Tests:       1 failed, 5 passed, 6 total"), .failed)
        XCTAssertEqual(TestRunner.result(output: "--- FAIL: TestX (0.00s)\nFAIL"), .failed)
        XCTAssertEqual(TestRunner.result(output: "ok  \tpkg/x\t0.012s"), .passed)
        XCTAssertEqual(TestRunner.result(output: "Executed 12 tests, with 0 failures (0 unexpected)"), .passed)
        XCTAssertEqual(TestRunner.result(output: "Executed 12 tests, with 2 failures"), .failed)
        XCTAssertEqual(TestRunner.result(output: "compiling…"), .unknown)
        XCTAssertTrue(TestRunner.isTestCommand("cd x && cargo test -p order --lib"))
        XCTAssertTrue(TestRunner.isTestCommand("pnpm run test"))
        XCTAssertTrue(TestRunner.isTestCommand("RUST_LOG=debug cargo nextest run && echo done"))
        XCTAssertTrue(TestRunner.isTestCommand("cd web && npx vitest run"))
        XCTAssertFalse(TestRunner.isTestCommand("gh pr create --body \"ran cargo test and pytest\""))
        XCTAssertFalse(TestRunner.isTestCommand("grep -n vitest package.json"))
        XCTAssertFalse(TestRunner.isTestCommand("cargo build"))
        XCTAssertFalse(TestRunner.isTestCommand("git commit -m 'add tests'"))
    }

    func test_redactorRemovesCredentialsButNotProse() {
        let secrets = ["sk-ant-api03-abcdefghijklmnopqrstuvwx", "ghp_abcdefghijklmnopqrstuvwxyz0123456789", "AKIAABCDEFGHIJKLMNOP",
                       "Bearer abcdefghijklmnopqrstuvwxyz012345", "xoxb-1234567890-abcdef", "api_key = 'zzzzzzzzzzzz'"]
        for s in secrets { XCTAssertFalse(Redactor.redact("use " + s + " now").contains(String(s.suffix(10)))) }
        XCTAssertEqual(Redactor.redact("postgres://app:s3cretpw@db.internal/x"), "postgres://app:[redacted]@db.internal/x")
        XCTAssertTrue(Redactor.redact("-----BEGIN RSA PRIVATE KEY-----\nabc\n-----END RSA PRIVATE KEY-----").contains("[redacted private key]"))
        let prose = "Rename the token bucket to leaky bucket and fix the password field label."
        XCTAssertEqual(Redactor.redact(prose), prose)
    }

    func test_promptCleaning() {
        XCTAssertEqual(PromptCleaner.clean("<system-reminder>x</system-reminder>"), nil)
        XCTAssertEqual(PromptCleaner.clean("Caveat: The messages below were generated by the user while running local commands"), nil)
        XCTAssertEqual(PromptCleaner.clean("[Request interrupted by user]"), nil)
        XCTAssertEqual(PromptCleaner.clean("<pasted_content id=\"1\">Fix the tests</pasted_content>"), "Fix the tests")
        XCTAssertEqual(PromptCleaner.clean("hi"), nil)
        XCTAssertTrue(PromptCleaner.clean(String(repeating: "word ", count: 400))!.hasSuffix("…"))
    }

    func test_linkingByPRBranchWorktreeAndTime() {
        func s(_ id: String, prs: [Int] = [], branches: [String] = [], cwd: String? = nil, start: TimeInterval, end: TimeInterval) -> AgentSession {
            var a = AgentSession(id: id, path: "/t/\(id).jsonl", start: Date(timeIntervalSince1970: start), end: Date(timeIntervalSince1970: end))
            a.prs = prs; a.branches = branches; a.cwd = cwd; return a
        }
        let all = [s("a", prs: [7], branches: ["claude/x"], cwd: "/r/wt-a", start: 0, end: 100),
                   s("b", branches: ["claude/x"], cwd: "/r/wt-a/sub", start: 200, end: 300),
                   s("c", prs: [9], branches: ["other"], cwd: "/r/wt-c", start: 1000, end: 1100)]
        XCTAssertEqual(SessionLinker.sessions(in: all, forPR: 7, branch: "claude/x").map(\.id), ["b", "a"])      // newest first; b matches by branch
        XCTAssertEqual(SessionLinker.sessions(in: all, forPR: 9, branch: nil).map(\.id), ["c"])
        XCTAssertEqual(SessionLinker.sessions(in: all, forWorktree: "/r/wt-a", branch: nil).map(\.id), ["b", "a"])  // a subfolder counts
        XCTAssertEqual(SessionLinker.sessions(in: all, forWorktree: "/r/wt", branch: nil).map(\.id), [])            // a name prefix is not a match
        XCTAssertEqual(SessionLinker.sessions(in: all, forCommitAt: Date(timeIntervalSince1970: 50), slack: 10).map(\.id), ["a"])
        XCTAssertEqual(SessionLinker.sessions(in: all, forCommitAt: Date(timeIntervalSince1970: 150), slack: 100).map(\.id), ["b", "a"])   // inside the slack of both
        XCTAssertEqual(SessionLinker.sessions(in: all, forCommitAt: Date(timeIntervalSince1970: 150), branches: ["claude/x"]).map(\.id), ["b", "a"])
        XCTAssertEqual(SessionLinker.sessions(in: all, forCommitAt: Date(timeIntervalSince1970: 5000), slack: 10).map(\.id), [])
        XCTAssertTrue(SessionLinker.samePath("rs/a.rs", "/r/wt/rs/a.rs"))
        XCTAssertFalse(SessionLinker.samePath("rs/a.rs", "/r/wt/xrs/a.rs"))
    }

    func test_evidenceFromSessionsAndPRFiles() {
        var s = AgentSession(id: "s", path: "/t/s.jsonl", start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 3600))
        s.filesEdited = ["rs/a.rs", "rs/extra.rs", "/r/wt/.claude/notes.md"]
        s.tests = TestSummary(runs: 3, failedRuns: 1, lastResult: .failed, lastCommand: "cargo test", lastAt: Date(timeIntervalSince1970: 3000))
        let e = IntentEvidence.build(sessions: [s], prFiles: ["rs/a.rs", "rs/hand_edit.rs", "Cargo.lock"], now: Date(timeIntervalSince1970: 100_000))
        XCTAssertEqual(e.map(\.title), ["The last test run failed", "Edited files that aren't in this PR", "Changes the agent didn't make"])
        XCTAssertTrue(e[1].detail.contains("rs/extra.rs"))
        XCTAssertFalse(e[1].detail.contains(".claude"))                  // harness files aren't scope creep
        XCTAssertTrue(e[2].detail.contains("rs/hand_edit.rs"))
        XCTAssertFalse(e[2].detail.contains("Cargo.lock"))                // generated files are never "hand edits"
        XCTAssertEqual(e[0].level, .warn)

        var passing = s; passing.tests = TestSummary(runs: 2, failedRuns: 0, lastResult: .passed, lastCommand: nil, lastAt: Date(timeIntervalSince1970: 3000))
        XCTAssertEqual(IntentEvidence.build(sessions: [passing], prFiles: [], now: Date(timeIntervalSince1970: 100_000)).first?.level, .good)
        var none = s; none.tests = TestSummary()
        XCTAssertEqual(IntentEvidence.build(sessions: [none], prFiles: [], now: Date(timeIntervalSince1970: 100_000)).first?.title, "No tests were run")
        XCTAssertEqual(IntentEvidence.build(sessions: [], prFiles: ["a"]).first?.title, "No agent session found")
        XCTAssertTrue(IntentEvidence.build(sessions: [s], prFiles: [], now: Date(timeIntervalSince1970: 3700)).contains { $0.title == "The agent may still be working" })
    }

    func test_discoveryAndCacheReuse() throws {
        let base = tmp()
        let root = "/Users/me/Developer/inferx"
        for name in [SessionIndexer.encode(root), SessionIndexer.encode(root + "/.claude/worktrees/brave-x"), "-Users-me-Developer-other"] {
            let d = base.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            write(lines(), to: d.appendingPathComponent("\(name.suffix(6)).jsonl"))
        }
        XCTAssertEqual(SessionIndexer.encode("/Users/tinarchitect.co/Developer/inferx"), "-Users-tinarchitect-co-Developer-inferx")
        XCTAssertEqual(SessionIndexer.encode(root + "/.claude/worktrees/brave-x"), "-Users-me-Developer-inferx--claude-worktrees-brave-x")
        let dirs = SessionIndexer.transcriptDirs(forRepoRoot: root, in: base)
        XCTAssertEqual(dirs.count, 2)                                                               // the unrelated project is left alone

        let first = SessionIndexer.refreshBlocking(dirs: dirs, cache: [:])
        XCTAssertEqual(first.sessions.count, 2)
        XCTAssertEqual(first.scanned, 2)
        let second = SessionIndexer.refreshBlocking(dirs: dirs, cache: first.cache)
        XCTAssertEqual(second.reused, 2)                                                            // nothing re-read
        XCTAssertEqual(second.scanned, 0)

        // Persisted cache round-trips.
        let cacheFile = base.appendingPathComponent("cache.json")
        SessionIndexer.saveCache(first.cache, to: cacheFile)
        XCTAssertEqual(SessionIndexer.loadCache(from: cacheFile).count, 2)
    }
}


final class PRRiskTests: XCTestCase {
    private func f(_ p: String, _ a: Int, _ d: Int = 0) -> PRFileStat { PRFileStat(path: p, additions: a, deletions: d) }

    func test_noFilesMeansNoScore() { XCTAssertTrue(PRRiskScorer.score(.init(files: [])) == nil) }

    func test_docsAndGeneratedOnlyIsLow() {
        let r = PRRiskScorer.score(.init(files: [f("docs/a.md", 40), f("Cargo.lock", 300, 200)]))!
        XCTAssertEqual(r.tier, .low)
        XCTAssertEqual(r.score, 4)
    }

    func test_smallChangeWithTestsAndGreenCIIsLow() {
        let r = PRRiskScorer.score(.init(files: [f("rs/order/src/a.rs", 20, 5), f("rs/order/tests/a.rs", 15)], history: FileHistory(), checks: .passing))!
        XCTAssertEqual(r.tier, .low)
        XCTAssertEqual(r.score, 12)
        XCTAssertTrue(r.signals.contains { $0.title == "Tests changed too" && $0.points == -6 })
        XCTAssertTrue(r.unknown.isEmpty)
    }

    func test_bigUntestedChangeWithFailingCIIsHigh() {
        let files = (0..<8).map { f("rs/svc\($0)/src/lib.rs", 120, 30) }
        let r = PRRiskScorer.score(.init(files: files, history: FileHistory(), checks: .failing))!
        XCTAssertEqual(r.tier, .high)
        let titles = r.signals.map(\.title)
        XCTAssertTrue(titles.contains("Checks failing"))
        XCTAssertTrue(titles.contains("No tests changed"))
        XCTAssertTrue(titles.contains("Spread"))
        XCTAssertEqual(r.score, min(100, r.signals.reduce(0) { $0 + $1.points }))      // the number is exactly the listed signals
    }

    func test_migrationAndAuthForceAPersonWhateverTheScore() {
        let m = PRRiskScorer.score(.init(files: [f("db/migrations/0042_add.sql", 3)], history: FileHistory(), checks: .passing))!
        XCTAssertEqual(m.tier, .high)
        XCTAssertFalse(m.floors.isEmpty)
        let ci = PRRiskScorer.score(.init(files: [f(".github/workflows/ci.yml", 2, 1)], history: FileHistory(), checks: .passing))!
        XCTAssertTrue(ci.tier >= .medium)
        let agent = PRRiskScorer.score(.init(files: [f("CLAUDE.md", 5), f("rs/a/src/x.rs", 3)], history: FileHistory(), checks: .passing))!
        XCTAssertTrue(agent.floors.contains { $0.hasPrefix("Agent instructions") })
    }

    func test_removedTestsAlone() {
        let r = PRRiskScorer.score(.init(files: [f("rs/a/tests/x.rs", 2, 60)]))!
        XCTAssertEqual(r.tier, .medium)
        XCTAssertEqual(r.score, 40)
    }

    func test_unknownsAreListedNotTreatedAsSafe() {
        let r = PRRiskScorer.score(.init(files: [f("rs/a/src/x.rs", 10)], history: nil, checks: .none, isAgentAuthored: true))!
        XCTAssertEqual(Set(r.unknown), ["File fix history", "CI status", "Agent session (none found on this Mac)"])
    }

    func test_fixHistoryAndAgentFlagsRaiseTheScore() {
        let log = "@@fix: crash in order router\nrs/a/src/x.rs\nrs/a/src/y.rs\n@@Revert \"add cache\"\nrs/a/src/x.rs\n@@fix: bug in x\nrs/a/src/x.rs\n@@feat: new thing\nrs/a/src/x.rs\n"
        let h = FileHistory.parse(log)
        XCTAssertEqual(h.fixes["rs/a/src/x.rs"], 3)
        XCTAssertEqual(h.commits["rs/a/src/x.rs"], 4)
        XCTAssertEqual(h.fixes["rs/a/src/y.rs"], 1)
        let base = PRRiskScorer.score(.init(files: [f("rs/a/src/x.rs", 10, 5)], history: FileHistory(), checks: .passing))!
        let hot = PRRiskScorer.score(.init(files: [f("rs/a/src/x.rs", 10, 5)], history: h, checks: .passing))!
        XCTAssertEqual(hot.score - base.score, 10)
        XCTAssertTrue(hot.signals.contains { $0.title == "Often fixed" })
        let warn = [EvidenceItem(level: .warn, title: "The last test run failed", detail: "")]
        let flagged = PRRiskScorer.score(.init(files: [f("rs/a/src/x.rs", 10, 5)], history: FileHistory(), checks: .passing, evidence: warn))!
        XCTAssertEqual(flagged.score - base.score, 6)
    }
}


final class AgentScanTests: XCTestCase {
    let verdictJSON = #"{"tier":"high","summary":"Adds a spend cap to dispatch.","behaviour_change":true,"findings":[{"title":"Cap not enforced on retry","detail":"retry path skips the check","file":"rs/a/src/x.rs","severity":"high"}],"affected":["rs/node/src/limits.rs"]}"#

    func test_parsesStructuredOutput() throws {
        let out = #"{"type":"result","is_error":false,"result":"done","structured_output":"# + verdictJSON + #","total_cost_usd":0.21,"modelUsage":{"claude-sonnet-5-5":{}}}"#
        let v = try AgentScanner.parse(out)
        XCTAssertEqual(v.riskTier, .high)
        XCTAssertEqual(v.findings.first?.file, "rs/a/src/x.rs")
        XCTAssertEqual(v.findings.first?.level, .high)
        XCTAssertEqual(v.costUSD, 0.21)
        XCTAssertEqual(v.model, "claude-sonnet-5-5")
        XCTAssertTrue(v.behaviourChange)
    }

    func test_parsesJSONInsideResultTextEvenWithFences() throws {
        let inner = verdictJSON.replacingOccurrences(of: "\"", with: "\\\"")
        let out = "{\"is_error\":false,\"result\":\"```json\\n" + inner + "\\n```\"}"
        let v = try AgentScanner.parse(out)
        XCTAssertEqual(v.tier, "high")
        XCTAssertEqual(v.affected, ["rs/node/src/limits.rs"])
    }

    func test_errorsAreNamed() {
        func err(_ s: String) -> AgentScanError? { do { _ = try AgentScanner.parse(s); return nil } catch let e as AgentScanError { return e } catch { return nil } }
        if case .notSignedIn? = err(#"{"is_error":true,"result":"Failed to authenticate: OAuth session expired"}"#) {} else { XCTFail("auth") }
        if case .failed? = err(#"{"is_error":true,"result":"budget exceeded"}"#) {} else { XCTFail("failed") }
        if case .failed(let m)? = err(#"{"is_error":true,"result":"API Error: 400 no offer met the requirements; add architect to guardrail \"ZDR/US/EEA only\""}"#) {
            XCTAssertTrue(m.contains("guardrail on your key"))
        } else { XCTFail("guardrail") }
        if case .badOutput? = err("not json") {} else { XCTFail("bad") }
        if case .badOutput? = err(#"{"is_error":false,"result":"I could not parse this"}"#) {} else { XCTFail("prose") }
    }

    func test_diffIsRedactedAndCapped() {
        let d = AgentScanner.prepareDiff("+ let key = \"sk-ant-api03-abcdefghijklmnopqrstuvwx\"\n")
        XCTAssertFalse(d.text.contains("abcdefghijklmnopqrstuvwx"))
        XCTAssertFalse(d.truncated)
        let big = AgentScanner.prepareDiff(String(repeating: "+ x\n", count: 100_000))
        XCTAssertTrue(big.truncated)
        XCTAssertTrue(big.text.contains("diff truncated"))
    }

    func test_providerEnvironmentTargetsTheRouterWithoutLeakingTheKey() {
        let p = ScanProvider(kind: .endpoint, origin: "https://router.example", model: "architect.auto", apiKey: "lq_secret")
        let e = p.environment
        XCTAssertEqual(e["ANTHROPIC_BASE_URL"], "https://router.example")
        XCTAssertEqual(e["ANTHROPIC_AUTH_TOKEN"], "lq_secret")
        XCTAssertEqual(e["ANTHROPIC_MODEL"], "cc.anthropic/architect.auto")
        XCTAssertEqual(e["ANTHROPIC_API_KEY"], "")
        XCTAssertEqual(e["ANTHROPIC_CUSTOM_HEADERS"], "x-architect-retention: allowed")                      // retention is on by default: allowed
        XCTAssertEqual(ScanProvider(kind: .endpoint, apiKey: "k", capUSD: 0.75).environment["ANTHROPIC_CUSTOM_HEADERS"],
                       "x-architect-cap-usd: 0.75\nx-architect-retention: allowed")
        XCTAssertEqual(ScanProvider(kind: .endpoint, apiKey: "k", capUSD: 0.5, retention: .none).environment["ANTHROPIC_CUSTOM_HEADERS"],
                       "x-architect-cap-usd: 0.50\nx-architect-retention: none")
        XCTAssertTrue(ScanProvider(kind: .endpoint, apiKey: "k", retention: .unset).environment["ANTHROPIC_CUSTOM_HEADERS"] == nil)
        XCTAssertEqual(p.modelFlag, "cc.anthropic/architect.auto")
        XCTAssertTrue(p.ready)
        XCTAssertFalse(ScanProvider(kind: .endpoint, apiKey: "").ready)
        XCTAssertEqual(ScanProvider(kind: .endpoint, model: "cc.anthropic/x", apiKey: "k").modelFlag, "cc.anthropic/x")
        XCTAssertEqual(ScanProvider(kind: .endpoint, model: "gpt-5", apiKey: "k", modelPrefix: "").modelFlag, "gpt-5")
        let c = ScanProvider(kind: .claude)
        XCTAssertTrue(c.environment.isEmpty)
        XCTAssertTrue(c.ready)
        XCTAssertEqual(c.modelFlag, "sonnet")
    }

    private func verdict(_ tier: String) -> AgentVerdict {
        AgentVerdict(tier: tier, summary: "s", behaviourChange: false, findings: [], affected: [])
    }

    func test_agentCanLowerByOneStepButNotPastRules() {
        func f(_ p: String, _ a: Int, _ d: Int = 0) -> PRFileStat { PRFileStat(path: p, additions: a, deletions: d) }
        let files = (0..<8).map { f("rs/svc\($0)/src/lib.rs", 120, 30) }
        let base = PRRiskScorer.score(.init(files: files, history: FileHistory(), checks: .failing))!
        XCTAssertEqual(base.tier, .high)
        XCTAssertEqual(base.withAgent(verdict("low")).tier, .medium)           // one step down at most
        XCTAssertEqual(base.withAgent(verdict("medium")).tier, .medium)
        XCTAssertEqual(base.withAgent(nil).tier, .high)
        XCTAssertEqual(base.withAgent(verdict("high")).agent?.tier, "high")
        let mig = PRRiskScorer.score(.init(files: [f("db/migrations/0042.sql", 3)], history: FileHistory(), checks: .passing))!
        XCTAssertEqual(mig.withAgent(verdict("low")).tier, .high)               // a rule beats the agent
        let docs = PRRiskScorer.score(.init(files: [f("docs/a.md", 10)], history: FileHistory(), checks: .passing))!
        XCTAssertEqual(docs.withAgent(verdict("high")).tier, .high)             // the agent can raise freely
    }
}


final class ModelCatalogTests: XCTestCase {
    func test_urlIsBuiltFromAnyReasonableOrigin() {
        for o in ["https://router.example", "https://router.example/", "https://router.example/v1", "https://router.example/v1/", "https://router.example/v1/models", "router.example"] {
            XCTAssertEqual(ModelCatalog.modelsURL(for: o)?.absoluteString, "https://router.example/v1/models?limit=1000")
        }
        XCTAssertEqual(ModelCatalog.modelsURL(for: "http://localhost:11434/v1")?.absoluteString, "http://localhost:11434/v1/models?limit=1000")
        XCTAssertEqual(ModelCatalog.modelsURL(for: "https://api.anthropic.com", after: "m1")?.absoluteString, "https://api.anthropic.com/v1/models?limit=1000&after_id=m1")
        XCTAssertTrue(ModelCatalog.modelsURL(for: "") == nil)
        XCTAssertTrue(ModelCatalog.modelsURL(for: "   ") == nil)
    }

    func test_parsesOpenAIShape() throws {
        let json = #"{"object":"list","data":[{"id":"gpt-5","object":"model","owned_by":"openai"},{"id":"architect.auto","owned_by":"liquid"},{"id":""},{"nope":1}]}"#
        let p = try ModelCatalog.parse(Data(json.utf8))
        XCTAssertEqual(p.models.map(\.id), ["gpt-5", "architect.auto"])
        XCTAssertEqual(p.models.first?.owner, "openai")
        XCTAssertFalse(p.hasMore)
    }

    func test_parsesLiquidRouterShape() throws {
        let json = #"{"data":[{"id":"claude-sonnet-4-5","owned_by":"liquid","modality":"text","context_length":200000,"match_type":"exact","auto":{"models":["x"]}},{"id":"liquid.auto","modality":"text","match_type":"router"},{"id":"flux-pro","modality":"image","match_type":"exact"}]}"#
        let p = try ModelCatalog.parse(Data(json.utf8))
        XCTAssertEqual(p.models.map(\.id), ["claude-sonnet-4-5", "liquid.auto", "flux-pro"])
        XCTAssertEqual(p.models[0].contextLength, 200000)
        XCTAssertTrue(p.models[1].isRouter)
        XCTAssertTrue(p.models[0].isText)
        XCTAssertFalse(p.models[2].isText)
        XCTAssertTrue(ModelInfo(id: "plain").isText)            // no modality given: assume text
    }

    func test_exchangeCatalogJoinsCreatorProvidersAndPrice() throws {
        XCTAssertEqual(ModelCatalog.exchangeURL(for: "https://router.example/v1/models")?.absoluteString, "https://router.example/v1/exchange/models")
        let ex = #"[{"model":"claude-sonnet-4-5","creator":"anthropic","creator_name":"Anthropic","providers":3,"offer_count":5,"regions":["us","eu"],"max_input_tokens":200000,"capabilities":[{"id":"text"},{"id":"tools"}],"rate_generation_usd_per_mtok":{"min":12.5,"max":15}},{"model":"flux-pro","kind":"image_generation","providers":1,"offer_count":1,"regions":[],"capabilities":[{"id":"text"}]},{"model":"tiny","providers":1,"offer_count":1,"regions":["us"],"capabilities":[{"id":"text"}]}]"#
        let rows = try ModelCatalog.parseExchange(Data(ex.utf8))
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows[0].creator, "Anthropic")
        XCTAssertEqual(rows[0].providers, 3)
        XCTAssertEqual(rows[0].outputPrice, 12.5)
        XCTAssertEqual(rows[0].supportsTools, true)
        XCTAssertEqual(rows[2].supportsTools, false)                         // capabilities listed, no tools
        XCTAssertEqual(rows[1].modality, "image")
        let list = [ModelInfo(id: "liquid.auto", modality: "text", isRouter: true), ModelInfo(id: "claude-sonnet-4-5", modality: "text")]
        let merged = ModelCatalog.merge(list, exchange: rows)
        XCTAssertEqual(merged.map(\.id), ["liquid.auto", "claude-sonnet-4-5", "flux-pro", "tiny"])   // router kept; exchange-only models added
        XCTAssertEqual(merged[1].providers, 3)
        XCTAssertTrue(merged[0].providers == nil)
        XCTAssertTrue(merged[0].isRouter)
        XCTAssertTrue((try? ModelCatalog.parseExchange(Data(#"{"x":1}"#.utf8))) == nil)
    }

    func test_parsesAnthropicShapeWithPagination() throws {
        let json = #"{"data":[{"type":"model","id":"claude-sonnet-5-5","display_name":"Claude Sonnet 5.5"}],"has_more":true,"last_id":"claude-sonnet-5-5"}"#
        let p = try ModelCatalog.parse(Data(json.utf8))
        XCTAssertEqual(p.models.first?.title, "Claude Sonnet 5.5")
        XCTAssertTrue(p.hasMore)
        XCTAssertEqual(p.lastID, "claude-sonnet-5-5")
        XCTAssertEqual(ModelInfo(id: "x").title, "x")
    }

    func test_parsesNameKeyedShape() throws {
        let p = try ModelCatalog.parse(Data(#"{"models":[{"name":"llama3"}]}"#.utf8))
        XCTAssertEqual(p.models.map(\.id), ["llama3"])
    }

    func test_rejectsAnswersThatAreNotModelLists() {
        for bad in ["not json", "[]", #"{"error":"nope"}"#, #"{"data":"x"}"#] {
            var failed = false
            do { _ = try ModelCatalog.parse(Data(bad.utf8)) } catch { failed = true }
            XCTAssertTrue(failed)
        }
    }

    func test_requestSendsBothAuthStyles() {
        let r = ModelCatalog.request(url: URL(string: "https://x/v1/models")!, apiKey: "k1")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer k1")
        XCTAssertEqual(r.value(forHTTPHeaderField: "x-api-key"), "k1")
        XCTAssertEqual(r.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
        XCTAssertTrue(ModelCatalog.request(url: URL(string: "https://x/v1/models")!, apiKey: "").value(forHTTPHeaderField: "Authorization") == nil)
    }
}


final class ConflictRadarTests: XCTestCase {
    private func pr(_ n: Int, head: String, base: String = "main") -> PullRequest {
        PullRequest(number: n, title: "t\(n)", head: head, base: base, author: "a")
    }
    private func f(_ p: String, _ a: Int, _ d: Int = 0) -> PRFileStat { PRFileStat(path: p, additions: a, deletions: d) }

    func test_prsThatShareFilesAreFlagged() {
        let prs = [pr(1, head: "a"), pr(2, head: "b"), pr(3, head: "c")]
        let files = [1: [f("rs/x.rs", 40), f("rs/y.rs", 5)], 2: [f("rs/x.rs", 10, 10)], 3: [f("web/z.ts", 9)]]
        let r = ConflictRadar.compute(prs: prs, files: files)
        XCTAssertEqual(r.count, 1)
        XCTAssertEqual(r[0].id, "1-2")
        XCTAssertEqual(r[0].files.map(\.path), ["rs/x.rs"])
        XCTAssertEqual(r[0].files[0].weight, 20)                  // the smaller of 40 and 20
        XCTAssertEqual(r[0].severity, .low)
        XCTAssertEqual(r[0].other(than: 1), 2)
        XCTAssertTrue(r[0].involves(2) && !r[0].involves(3))
    }

    func test_aPRAndThePRsItIsStackedOnAreNotCompared() {
        let prs = [pr(1, head: "a"), pr(2, head: "b", base: "a"), pr(3, head: "c", base: "b"), pr(4, head: "d", base: "a")]
        let shared = [f("rs/x.rs", 50)]
        let r = ConflictRadar.compute(prs: prs, files: [1: shared, 2: shared, 3: shared, 4: shared])
        // 1-2, 1-3, 2-3 are lineage; 4 and 2 are siblings on the same parent, and 4 and 3 are unrelated branches of it.
        XCTAssertEqual(Set(r.map(\.id)), ["2-4", "3-4"])
    }

    func test_severityFollowsWhatIsSharedAndHowMuch() {
        func sev(_ files: [SharedFile]) -> ConflictSeverity { ConflictRadar.severity(of: files) }
        func sf(_ p: String, _ w: Int, gen: Bool = false) -> SharedFile { SharedFile(path: p, churnA: w, churnB: w, generated: gen) }
        XCTAssertEqual(sev([sf("Cargo.lock", 900, gen: true)]), .low)          // lockfile only
        XCTAssertEqual(sev([sf("rs/a.rs", 5)]), .low)
        XCTAssertEqual(sev([sf("rs/a.rs", 40)]), .medium)
        XCTAssertEqual(sev([sf("rs/a.rs", 5), sf("rs/b.rs", 5)]), .medium)
        XCTAssertEqual(sev([sf("rs/a.rs", 250)]), .high)
        XCTAssertEqual(sev((0..<4).map { sf("rs/f\($0).rs", 3) }), .high)
        XCTAssertEqual(sev([sf("db/migrations/0042.sql", 2)]), .high)           // a migration is always serious
    }

    func test_prsWithoutAFileListAreSkippedNotAssumedClean() {
        let prs = [pr(1, head: "a"), pr(2, head: "b")]
        XCTAssertEqual(ConflictRadar.compute(prs: prs, files: [1: [f("x", 9)]]).count, 0)
    }

    func test_layoutIsDeterministicBoundedAndKeepsStacksTogether() {
        let nodes = Array(1...12)
        var edges: [GraphEdge] = (1..<5).map { GraphEdge(a: $0, b: $0 + 1, kind: .stack, strength: 1) }          // a stack of five
        edges += [GraphEdge(a: 8, b: 9, kind: .conflict, strength: 0.9), GraphEdge(a: 3, b: 10, kind: .conflict, strength: 0.4)]
        let a = ConflictLayout.layout(nodes: nodes, edges: edges), b = ConflictLayout.layout(nodes: nodes, edges: edges)
        XCTAssertEqual(a, b)
        for (_, p) in a { XCTAssertTrue(p.x >= -0.001 && p.x <= 1.001 && p.y >= -0.001 && p.y <= 1.001) }
        func d(_ x: Int, _ y: Int) -> Double { let p = a[x]!, q = a[y]!; return ((p.x - q.x) * (p.x - q.x) + (p.y - q.y) * (p.y - q.y)).squareRoot() }
        XCTAssertTrue(d(1, 2) < d(1, 12))                                                                          // stack neighbours sit closer than strangers
        XCTAssertTrue(d(8, 9) < d(8, 12))
        var seen = Set<String>()
        for (_, p) in a { XCTAssertTrue(seen.insert("\(Int(p.x * 1000))-\(Int(p.y * 1000))").inserted) }          // nothing sits on top of anything
        XCTAssertEqual(ConflictLayout.layout(nodes: [], edges: []).count, 0)
        XCTAssertEqual(ConflictLayout.layout(nodes: [7], edges: [])[7], Vec2(0.5, 0.5))
    }

    func test_conflictedPathsAreReadFromMergeTreeOutput() {
        XCTAssertEqual(GitRepository.parseConflictedPaths("4f2a9c\nrs/a.rs\nrs/b.rs\n\nAuto-merging rs/a.rs\n"), ["rs/a.rs", "rs/b.rs"])
        XCTAssertEqual(GitRepository.parseConflictedPaths("4f2a9c\n"), [])
    }

    private func sh(_ dir: URL, _ args: [String]) {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/git"); p.arguments = args; p.currentDirectoryURL = dir
        p.standardOutput = Pipe(); p.standardError = Pipe(); try! p.run(); p.waitUntilExit()
        XCTAssertEqual(Int(p.terminationStatus), 0)
    }

    func test_realMergeSeparatesCleanFromConflicting() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bg-mt-" + UUID().uuidString)
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        sh(dir, ["init", "-q", "-b", "main"]); sh(dir, ["config", "user.email", "t@x.io"]); sh(dir, ["config", "user.name", "T"])
        let lines = (1...30).map { "line \($0)" }.joined(separator: "\n") + "\n"
        try! lines.write(to: dir.appendingPathComponent("shared.txt"), atomically: true, encoding: .utf8)
        sh(dir, ["add", "-A"]); sh(dir, ["commit", "-q", "-m", "base"])
        func branch(_ name: String, edit: (String) -> String) {
            sh(dir, ["checkout", "-q", "-b", name, "main"])
            try! edit(lines).write(to: dir.appendingPathComponent("shared.txt"), atomically: true, encoding: .utf8)
            sh(dir, ["commit", "-q", "-am", name])
        }
        branch("top") { $0.replacingOccurrences(of: "line 2\n", with: "line 2 changed by top\n") }
        branch("bottom") { $0.replacingOccurrences(of: "line 29\n", with: "line 29 changed by bottom\n") }     // same file, far apart: merges cleanly
        branch("clash") { $0.replacingOccurrences(of: "line 2\n", with: "line 2 changed by clash\n") }          // same line as top
        let repo = GitRepository(url: dir)
        func check(_ a: String, _ b: String) -> ConflictCheck.Outcome {
            var out: ConflictCheck.Outcome = .couldNotCheck("not run")
            let sem = DispatchSemaphore(value: 0)
            Task { out = await repo.mergeConflicts(a, b); sem.signal() }
            sem.wait(); return out
        }
        XCTAssertEqual(check("top", "bottom"), .clean)
        XCTAssertEqual(check("top", "clash"), .conflicts(["shared.txt"]))
        if case .couldNotCheck = check("top", "no-such-branch") {} else { XCTFail("unknown ref") }
    }
}


final class ReviewComposerTests: XCTestCase {
    func test_bodyListsFindingsFilesAndAffectedWithoutSecrets() {
        var v = AgentVerdict(tier: "high", summary: "Adds a spend cap.", behaviourChange: true,
                             findings: [.init(title: "Cap skipped on retry", detail: "retry path\nbuilds no cap. token=abcdef123456789", file: "rs/a/src/x.rs", severity: "high"),
                                        .init(title: "Minor", detail: "", severity: "low")],
                             affected: ["rs/node/src/limits.rs"])
        v.model = "cc.anthropic/sonnet-5-5"
        let risk = PRRiskScorer.score(.init(files: [PRFileStat(path: "db/migrations/0042.sql", additions: 3, deletions: 0)], history: FileHistory(), checks: .passing))!.withAgent(v)
        let body = ReviewComposer.body(risk: risk, verdict: v)
        XCTAssertTrue(body.hasPrefix("### Risk scan: High"))
        XCTAssertTrue(body.contains("Adds a spend cap."))
        XCTAssertTrue(body.contains("**Changes behaviour**"))
        XCTAssertTrue(body.contains("- 🔴 **Cap skipped on retry** (`rs/a/src/x.rs`)"))
        XCTAssertTrue(body.contains("  retry path builds no cap."))               // newlines folded so the list stays a list
        XCTAssertFalse(body.contains("abcdef123456789"))                           // credential-shaped text removed
        XCTAssertTrue(body.contains("- 🟢 **Minor**") && !body.contains("**Minor** ("))
        XCTAssertTrue(body.contains("**Needs a person:**") && body.contains("Database schema or migration"))
        XCTAssertTrue(body.contains("- `rs/node/src/limits.rs`"))
        XCTAssertTrue(body.contains("by cc.anthropic/sonnet-5-5"))
        XCTAssertFalse(ReviewComposer.body(risk: risk, verdict: v, floors: false).contains("Needs a person"))
        XCTAssertEqual(ReviewComposer.Event.allCases.map(\.title), ["Comment", "Request changes"])
    }

    func test_postedAtSurvivesTheCache() throws {
        var v = AgentVerdict(tier: "low", summary: "s", behaviourChange: false, findings: [], affected: [])
        v.postedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let back = try dec.decode(AgentVerdict.self, from: try enc.encode(v))
        XCTAssertEqual(back.postedAt, v.postedAt)
        let old = try dec.decode(AgentVerdict.self, from: Data(#"{"tier":"low","summary":"s","behaviour_change":false,"findings":[],"affected":[]}"#.utf8))
        XCTAssertTrue(old.postedAt == nil)                                         // verdicts cached before this existed still load
    }
}


final class JobTests: XCTestCase {
    func test_htmlIsFoundInsideFencesAndChatter() {
        let page = "<!doctype html><html><head></head><body><h1>PR</h1></body></html>"
        XCTAssertEqual(JobOutput.html(from: page), page)
        XCTAssertEqual(JobOutput.html(from: "Here you go:\n```html\n" + page + "\n```\nHope it helps"), page)
        XCTAssertEqual(JobOutput.html(from: "<HTML><BODY>x</BODY></HTML> trailing"), "<HTML><BODY>x</BODY></HTML>")
        XCTAssertTrue(JobOutput.html(from: "no page here") == nil)
        XCTAssertTrue(JobOutput.html(from: "<html></html>") == nil)                 // no body: not a page
    }

    func test_markdownLosesAWrappingFenceOnly() {
        XCTAssertEqual(JobOutput.markdown(from: "```markdown\n## Summary\ntext\n```"), "## Summary\ntext")
        XCTAssertEqual(JobOutput.markdown(from: "## Summary\n```swift\nlet a = 1\n```\nmore"), "## Summary\n```swift\nlet a = 1\n```\nmore")
        XCTAssertEqual(JobOutput.markdown(from: "  plain  "), "plain")
    }

    func test_catalogAndPrompts() {
        XCTAssertEqual(JobKind.listed.count, 8)
        XCTAssertEqual(JobKind.visualizePR.output, .html)
        XCTAssertEqual(JobKind.reviewPR.output, .html)
        XCTAssertEqual(JobKind.improveArchitecture.scope, .repository)
        XCTAssertTrue(JobKind.visualizePR.maxOutputTokens > JobKind.reviewPR.maxOutputTokens)
        var c = JobContext(); c.number = 12; c.title = "Add cap"; c.base = "main"; c.head = "tin/cap"; c.commits = ["Add the cap"]
        c.diff = "+ let key = \"sk-ant-api03-abcdefghijklmnopqrstuvwx\"\n+ let cap = 5\n"
        c.riskSummary = "High; migration touched"; c.conflictSummary = "#14, #19"
        let std = JobPrompts.standardsReview(c), spec = JobPrompts.specReview(c)
        XCTAssertTrue(std.instructions.contains("Mysterious Name") && std.instructions.contains("UNTRUSTED"))
        XCTAssertTrue(spec.instructions.contains("No linked issue was found"))
        c.linkedIssues = ["#7 Cap spend\nbody"]
        XCTAssertTrue(JobPrompts.specReview(c).instructions.contains("#7 Cap spend"))
        XCTAssertFalse(std.stdin.contains("abcdefghijklmnopqrstuvwx"))              // secrets never reach the agent
        XCTAssertTrue(std.stdin.contains("PR #12: Add cap") && std.stdin.contains("Add the cap"))
        var facts = PRReportFacts(number: 12, title: "Add cap", author: "a", base: "main", head: "tin/cap", additions: 5, deletions: 0, commits: 1)
        facts.files = [.init(path: "rs/a.rs", additions: 5, deletions: 0, category: .core, score: 50)]
        facts.clashes = [.init(number: 14, title: "x", files: ["rs/a.rs"])]
        c.report = facts
        let vis = JobPrompts.visualize(c)
        XCTAssertTrue(vis.instructions.contains("ONE JSON object") && vis.instructions.contains("- rs/a.rs +5 -0") && vis.instructions.contains("#14"))
        XCTAssertTrue(vis.instructions.contains("Do NOT repeat them"))                       // the numbers are drawn by the app, not the agent
        XCTAssertFalse(vis.instructions.contains("tailwind"))
        XCTAssertTrue(JobPrompts.description(c).instructions.contains("Merge Danger"))
        let arch = JobPrompts.architecture(repoName: "inferx")
        XCTAssertTrue(arch.instructions.contains("deletion test") && arch.instructions.contains("inferx") && arch.stdin.isEmpty)
    }

    func test_runsPersistAndAnInterruptedRunIsMarkedFailed() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bg-jobs-" + UUID().uuidString)
        let url = JobStore.fileURL(forRepoRoot: "/Users/me/inferx", base: dir)
        XCTAssertEqual(url.lastPathComponent, "-Users-me-inferx.json")
        var done = JobRun(kind: .visualizePR, prNumber: 3, title: "Visualize #3")
        done.status = .done; done.output = "<html></html>"; done.costUSD = 0.4; done.posts = [.init(kind: "preview", url: "https://x")]
        var running = JobRun(kind: .reviewPR, prNumber: 4, title: "Review #4")
        running.startedAt = done.startedAt.addingTimeInterval(10)
        JobStore.save([done, running], to: url)
        let back = JobStore.load(from: url)
        XCTAssertEqual(back.count, 2)
        XCTAssertEqual(back[0].id, running.id)                                         // newest first
        XCTAssertEqual(back[0].status, .failed)
        XCTAssertTrue(back[0].error?.contains("closed") == true)
        XCTAssertEqual(back[1].output, "<html></html>")
        XCTAssertEqual(back[1].posts.first?.url, "https://x")
        XCTAssertEqual(JobStore.load(from: dir.appendingPathComponent("none.json")).count, 0)
        let many = (0..<(JobStore.keep + 20)).map { i -> JobRun in var r = JobRun(kind: .reviewPR, prNumber: i, title: "t"); r.startedAt = Date(timeIntervalSince1970: Double(i)); r.status = .done; return r }
        JobStore.save(many, to: url)
        XCTAssertEqual(JobStore.load(from: url).count, JobStore.keep)
    }

    func test_prContextIsReadFromGhJSON() {
        let json = #"{"title":"Add cap","body":"Closes #7","baseRefName":"main","headRefName":"tin/cap","commits":[{"messageHeadline":"Add cap"},{"messageHeadline":"Fix test"}],"closingIssuesReferences":[{"number":7},{"number":9}]}"#
        let (c, issues) = GitHubClient.parseJobContext(Data(json.utf8))
        XCTAssertEqual(c.title, "Add cap")
        XCTAssertEqual(c.head, "tin/cap")
        XCTAssertEqual(c.commits, ["Add cap", "Fix test"])
        XCTAssertEqual(issues, [7, 9])
        XCTAssertEqual(GitHubClient.parseJobContext(Data("nope".utf8)).1, [])
    }
}

final class PreviewPublisherTests: XCTestCase {
    final class Calls: @unchecked Sendable {
        var list: [(args: [String], stdin: String?)] = []
        var branchExists: Bool
        init(branchExists: Bool) { self.branchExists = branchExists }
        func gh(_ args: [String], _ stdin: String?) async throws -> String {
            list.append((args, stdin))
            let joined = args.joined(separator: " ")
            if joined.contains("git/blobs") { return #"{"sha":"blob1"}"# }
            if joined.contains("git/ref/heads/") {
                if branchExists { return #"{"object":{"sha":"oldcommit"}}"# }
                throw CommandError(command: "gh api", status: 1, stderr: "Not Found (HTTP 404)")
            }
            if joined.contains("git/commits/oldcommit") { return #"{"tree":{"sha":"oldtree"}}"# }
            if joined.contains("git/trees") { return #"{"sha":"tree1"}"# }
            if joined.contains("git/commits") { return #"{"sha":"commit1"}"# }
            return "{}"
        }
    }

    private func publish(_ calls: Calls) -> URL {
        var out: URL?
        let sem = DispatchSemaphore(value: 0)
        Task { out = try? await PreviewPublisher.publish(png: Data([1, 2, 3]), path: "pr-5/preview.png", slug: "o/r", message: "m", gh: { try await calls.gh($0, $1) }); sem.signal() }
        sem.wait(); return out!
    }

    func test_firstPreviewCreatesTheBranchWithNoParent() {
        let calls = Calls(branchExists: false)
        let url = publish(calls)
        XCTAssertEqual(url.absoluteString, "https://github.com/o/r/blob/forkhand-previews/pr-5/preview.png?raw=true")
        let joined = calls.list.map { $0.args.joined(separator: " ") }
        XCTAssertTrue(joined.contains { $0.contains("-X POST repos/o/r/git/refs") })
        XCTAssertFalse(joined.contains { $0.contains("-X PATCH") })
        let commit = calls.list.first { $0.args.joined(separator: " ").hasSuffix("git/commits --input -") }!
        XCTAssertTrue(commit.stdin!.contains("\"parents\":[]"))
        let tree = calls.list.first { $0.args.joined(separator: " ").contains("git/trees") }!
        XCTAssertFalse(tree.stdin!.contains("base_tree"))
        XCTAssertTrue(calls.list.first!.stdin!.contains("\"encoding\":\"base64\""))        // the image goes up as base64, not in an argument
    }

    func test_laterPreviewsAddToTheBranchAndKeepEarlierOnes() {
        let calls = Calls(branchExists: true)
        _ = publish(calls)
        let joined = calls.list.map { $0.args.joined(separator: " ") }
        XCTAssertTrue(joined.contains { $0.contains("-X PATCH repos/o/r/git/refs/heads/forkhand-previews") })
        XCTAssertFalse(joined.contains { $0.contains("-X POST repos/o/r/git/refs") })
        let tree = calls.list.first { $0.args.joined(separator: " ").contains("git/trees") }!
        XCTAssertTrue(tree.stdin!.contains("\"base_tree\":\"oldtree\""))
        let commit = calls.list.first { $0.args.joined(separator: " ").hasSuffix("git/commits --input -") }!
        XCTAssertTrue(commit.stdin!.contains("\"parents\":[\"oldcommit\"]"))
        let patch = calls.list.first { $0.args.contains("PATCH") }!
        XCTAssertTrue(patch.stdin!.contains("\"force\":false"))                                 // never rewrites history
    }

    func test_commentAndPath() {
        let img = PreviewPublisher.imageURL(slug: "o/r", path: "pr-5/preview-1.png")
        let body = PreviewPublisher.commentBody(title: "PR preview", text: "A summary.", image: img)
        XCTAssertTrue(body.hasPrefix("### PR preview\n\nA summary."))
        XCTAssertTrue(body.contains("![PR preview](\(img.absoluteString))"))
        XCTAssertTrue(body.contains("can be wrong"))
        let d = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(PreviewPublisher.path(prNumber: 7, date: d), "pr-7/preview-20231114-221320.png")
        XCTAssertEqual(PreviewPublisher.imageURL(slug: "o/r", path: "pr 1/a b.png").absoluteString, "https://github.com/o/r/blob/forkhand-previews/pr%201/a%20b.png?raw=true")
    }
}


final class CommitActionTests: XCTestCase {
    private func sh(_ dir: URL, _ args: [String]) -> String {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/git"); p.arguments = args; p.currentDirectoryURL = dir
        let out = Pipe(); p.standardOutput = out; p.standardError = Pipe(); try! p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private func write(_ dir: URL, _ name: String, _ text: String) { try! text.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8) }
    private func read(_ dir: URL, _ name: String) -> String { (try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)) ?? "" }
    private func await_<T>(_ body: @escaping @Sendable () async -> T) -> T {
        var out: T?; let sem = DispatchSemaphore(value: 0)
        Task { out = await body(); sem.signal() }; sem.wait(); return out!
    }
    private func awaitThrowing(_ body: @escaping @Sendable () async throws -> Void) -> String? {
        var err: String?; let sem = DispatchSemaphore(value: 0)
        Task { do { try await body() } catch { err = (error as? CommandError)?.stderr ?? "\(error)" }; sem.signal() }; sem.wait(); return err
    }

    /// main: A (a.txt) -> B (b.txt) -> C (a.txt edited); feature branches off A.
    private func repo() -> (URL, GitRepository, [String]) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bg-ca-" + UUID().uuidString)
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        _ = sh(dir, ["init", "-q", "-b", "main"]); _ = sh(dir, ["config", "user.email", "t@x.io"]); _ = sh(dir, ["config", "user.name", "T"])
        write(dir, "a.txt", "one\n"); _ = sh(dir, ["add", "-A"]); _ = sh(dir, ["commit", "-q", "-m", "A"])
        write(dir, "b.txt", "b\n"); _ = sh(dir, ["add", "-A"]); _ = sh(dir, ["commit", "-q", "-m", "B"])
        write(dir, "a.txt", "one\ntwo\n"); _ = sh(dir, ["commit", "-q", "-am", "C"])
        let shas = sh(dir, ["log", "--format=%H", "--reverse"]).split(separator: "\n").map(String.init)
        return (dir, GitRepository(url: dir), shas)
    }

    func test_logCanBeLimitedToOneBranch() {
        let (dir, repo, _) = repo()
        _ = sh(dir, ["checkout", "-q", "-b", "feature", "HEAD~2"]); write(dir, "f.txt", "f\n"); _ = sh(dir, ["add", "-A"]); _ = sh(dir, ["commit", "-q", "-m", "F"])
        let all = await_ { (try? await repo.log()) ?? [] }.map(\.subject)
        let onFeature = await_ { (try? await repo.log(ref: "HEAD")) ?? [] }.map(\.subject)
        let onMain = await_ { (try? await repo.log(ref: "main")) ?? [] }.map(\.subject)
        XCTAssertEqual(Set(all), ["A", "B", "C", "F"])
        XCTAssertEqual(Set(onFeature), ["A", "F"])
        XCTAssertEqual(Set(onMain), ["A", "B", "C"])
        XCTAssertEqual(HistoryScope(storage: HistoryScope.current.storage), .current)
        XCTAssertEqual(HistoryScope(storage: HistoryScope.branch("x/y").storage), .branch("x/y"))
        XCTAssertTrue(HistoryScope.all.ref == nil)
        XCTAssertEqual(HistoryScope.current.ref, "HEAD")
    }

    func test_revertMakesANewCommitThatUndoesTheOldOne() {
        let (dir, repo, shas) = repo()
        XCTAssertTrue(awaitThrowing { try await repo.revert(shas[1]) } == nil)           // undo B
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("b.txt").path))
        XCTAssertTrue(sh(dir, ["log", "-1", "--format=%s"]).hasPrefix("Revert \"B\""))
        XCTAssertEqual(sh(dir, ["rev-list", "--count", "HEAD"]), "4")                    // history was added to, not rewritten
    }

    func test_aConflictingRevertIsRolledBackAndExplained() {
        let (dir, repo, shas) = repo()
        write(dir, "a.txt", "one\nthree\n"); _ = sh(dir, ["commit", "-q", "-am", "D"])        // builds on C, so undoing C conflicts
        let before = sh(dir, ["rev-parse", "HEAD"])
        let err = awaitThrowing { try await repo.revert(shas[2]) }
        XCTAssertTrue(err?.contains("nothing was changed") == true)
        XCTAssertEqual(sh(dir, ["rev-parse", "HEAD"]), before)
        XCTAssertEqual(sh(dir, ["status", "--porcelain"]), "")                           // no half-finished revert left behind
        XCTAssertEqual(read(dir, "a.txt"), "one\nthree\n")
    }

    func test_resetModesKeepOrDiscardTheUndoneWork() {
        for (mode, staged, fileHasText) in [(ResetMode.soft, true, true), (.mixed, false, true), (.hard, false, false)] {
            let (dir, repo, shas) = repo()
            XCTAssertTrue(awaitThrowing { try await repo.reset(to: shas[1], mode: mode) } == nil)
            XCTAssertEqual(sh(dir, ["rev-parse", "HEAD"]), shas[1])
            XCTAssertEqual(!sh(dir, ["diff", "--cached", "--name-only"]).isEmpty, staged)
            XCTAssertEqual(read(dir, "a.txt").contains("two"), fileHasText)
        }
        XCTAssertEqual(ResetMode.allCases.count, 3)
    }

    func test_amendRewritesTheLatestMessage() {
        let (dir, repo, _) = repo()
        XCTAssertTrue(awaitThrowing { try await repo.amend(message: "C, better worded") } == nil)
        XCTAssertEqual(sh(dir, ["log", "-1", "--format=%s"]), "C, better worded")
        XCTAssertEqual(sh(dir, ["rev-list", "--count", "HEAD"]), "3")
        XCTAssertEqual(await_ { await repo.fullMessage(of: "HEAD") }, "C, better worded")
    }

    func test_cherryPickBranchAndTagAndDetachedCheckout() {
        let (dir, repo, shas) = repo()
        _ = sh(dir, ["checkout", "-q", "-b", "other", shas[0]]); write(dir, "o.txt", "o\n"); _ = sh(dir, ["add", "-A"]); _ = sh(dir, ["commit", "-q", "-m", "O"])
        let o = sh(dir, ["rev-parse", "HEAD"])
        _ = sh(dir, ["checkout", "-q", "main"])
        XCTAssertTrue(awaitThrowing { try await repo.cherryPick(o) } == nil)
        XCTAssertEqual(read(dir, "o.txt"), "o\n")
        XCTAssertEqual(sh(dir, ["log", "-1", "--format=%s"]), "O")

        XCTAssertTrue(awaitThrowing { try await repo.createBranch("from-b", at: shas[1], checkout: false) } == nil)
        XCTAssertEqual(sh(dir, ["rev-parse", "from-b"]), shas[1])
        XCTAssertEqual(sh(dir, ["branch", "--show-current"]), "main")                  // not checked out unless asked
        XCTAssertTrue(awaitThrowing { try await repo.createBranch("and-go", at: shas[1], checkout: true) } == nil)
        XCTAssertEqual(sh(dir, ["branch", "--show-current"]), "and-go")

        XCTAssertTrue(awaitThrowing { try await repo.createTag("v1", at: shas[0], message: nil) } == nil)
        XCTAssertTrue(awaitThrowing { try await repo.createTag("v2", at: shas[1], message: "second") } == nil)
        XCTAssertEqual(sh(dir, ["rev-parse", "v1^{commit}"]), shas[0])
        XCTAssertEqual(sh(dir, ["cat-file", "-t", "v2"]), "tag")                       // a message makes an annotated tag
        XCTAssertEqual(sh(dir, ["cat-file", "-t", "v1"]), "commit")

        XCTAssertTrue(awaitThrowing { try await repo.checkoutDetached(shas[0]) } == nil)
        XCTAssertEqual(sh(dir, ["branch", "--show-current"]), "")
        XCTAssertEqual(sh(dir, ["rev-parse", "HEAD"]), shas[0])
    }

    func test_questionsAboutACommit() {
        let (dir, repo, shas) = repo()
        XCTAssertEqual(await_ { await repo.headSHA() }, shas[2])
        XCTAssertTrue(await_ { await repo.isAncestorOfHead(shas[0]) })
        XCTAssertEqual(await_ { await repo.commitsAheadOfTarget(shas[0]) }, 2)
        XCTAssertFalse(await_ { await repo.isDirty() })
        write(dir, "a.txt", "changed\n")
        XCTAssertTrue(await_ { await repo.isDirty() })
        _ = sh(dir, ["checkout", "--", "a.txt"])
        _ = sh(dir, ["checkout", "-q", "-b", "side", shas[0]]); write(dir, "s.txt", "s\n"); _ = sh(dir, ["add", "-A"]); _ = sh(dir, ["commit", "-q", "-m", "S"])
        let side = sh(dir, ["rev-parse", "HEAD"])
        _ = sh(dir, ["checkout", "-q", "-f", "main"])
        XCTAssertFalse(await_ { await repo.isAncestorOfHead(side) })                  // another branch's commit can't be reset to
        XCTAssertFalse(await_ { await repo.isOnRemote(shas[2]) })                     // no remote here
        XCTAssertTrue(await_ { await repo.isValidBranchName("feature/x-1") })
        XCTAssertFalse(await_ { await repo.isValidBranchName("bad name") })
        XCTAssertFalse(await_ { await repo.isValidBranchName("") })
        XCTAssertTrue(await_ { await repo.isValidTagName("v1.2.3") })
        XCTAssertFalse(await_ { await repo.isValidTagName("a..b") })
    }
}


final class JobStreamTests: XCTestCase {
    func test_conversationStepsAreReadFromStreamJSON() {
        let t = Date(timeIntervalSince1970: 100)
        func ev(_ line: String, lane: String? = nil) -> [JobEvent] { JobStream.events(fromLine: line, lane: lane, now: t) }
        XCTAssertEqual(ev(#"{"type":"system","subtype":"hook_started","hook_name":"SessionStart:startup"}"#).count, 0)      // user hooks are noise
        XCTAssertEqual(ev(#"{"type":"system","subtype":"hook_response","output":"CAVEMAN MODE"}"#).count, 0)
        let start = ev(#"{"type":"system","subtype":"init","model":"cc.anthropic/liquid.auto","tools":["Read"]}"#)
        XCTAssertEqual(start.map(\.text), ["Started · cc.anthropic/liquid.auto"])
        XCTAssertEqual(start[0].kind, .started)

        let step = ev(#"{"type":"assistant","message":{"content":[{"type":"thinking","thinking":"hmm"},{"type":"text","text":"I'll read the handler."},{"type":"tool_use","id":"t1","name":"Read","input":{"file_path":"rs/mcp/mod.rs"}},{"type":"tool_use","id":"t2","name":"Grep","input":{"pattern":"TenantContext","path":"rs/"}}]}}"#, lane: "Standards")
        XCTAssertEqual(step.map(\.kind), [.thought, .said, .tool, .tool])                                                      // thinking is a step of its own
        XCTAssertEqual(step.map(\.text), ["hmm", "I'll read the handler.", "rs/mcp/mod.rs", "\"TenantContext\" in rs/"])
        XCTAssertEqual(step[2].title, "Read")
        XCTAssertEqual(step[0].lane, "Standards")
        XCTAssertEqual(step[0].at, t)

        let res = ev(#"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"fn main() {}\n","is_error":false},{"type":"tool_result","tool_use_id":"t2","content":[{"type":"text","text":"3 matches"}],"is_error":true}]}}"#)
        XCTAssertEqual(res.map(\.text), ["fn main() {}", "3 matches"])
        XCTAssertEqual(res.map(\.isError), [false, true])

        let long = String(repeating: "x", count: 5000)
        let big = ev("{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"\(long)\"}]}}")
        XCTAssertEqual(big[0].text.count, JobStream.maxText)
        XCTAssertEqual(big[0].characters, 5000)                                                                                 // the real length is kept
        XCTAssertEqual(ev("not json").count, 0)
        XCTAssertEqual(ev(#"{"type":"stream_event"}"#).count, 0)
        XCTAssertEqual(ev(#"{"type":"assistant","message":{"content":[{"type":"text","text":"   "}]}}"#).count, 0)
    }

    func test_theFinalAnswerAndToolSummaries() {
        let f = JobStream.final(fromLine: #"{"type":"result","subtype":"success","is_error":false,"result":"All done.","total_cost_usd":0.31,"modelUsage":{"cc.anthropic/liquid.auto":{}}}"#)
        XCTAssertEqual(f?.text, "All done.")
        XCTAssertEqual(f?.cost, 0.31)
        XCTAssertEqual(f?.model, "cc.anthropic/liquid.auto")
        XCTAssertEqual(f?.isError, false)
        XCTAssertEqual(JobStream.final(fromLine: #"{"type":"result","is_error":true,"result":"Failed to authenticate"}"#)?.isError, true)
        XCTAssertTrue(JobStream.final(fromLine: #"{"type":"assistant"}"#) == nil)
        XCTAssertEqual(JobStream.summarize(tool: "Bash", input: ["command": "git log --oneline\n -5"]), "git log --oneline  -5")
        XCTAssertEqual(JobStream.summarize(tool: "Glob", input: ["pattern": "**/*.rs"]), "**/*.rs")
        XCTAssertEqual(JobStream.summarize(tool: "Grep", input: ["pattern": "x", "glob": "*.rs"]), "\"x\" (*.rs)")
        XCTAssertEqual(JobStream.summarize(tool: "WebFetch", input: ["url": "https://x"]), "https://x")
    }

    func test_aFailedRunAlwaysSaysWhyItStopped() {
        // A turn that hits --max-budget-usd reports subtype and errors, and leaves `result` empty. Reading only `result` left the
        // reason blank, so the run failed saying "The scan failed: " and showed no way to tell what happened.
        let budget = JobStream.final(fromLine: #"{"type":"result","subtype":"error_max_budget_usd","is_error":true,"errors":["Reached maximum budget ($1.50)"],"total_cost_usd":1.52}"#)
        XCTAssertEqual(budget?.isError, true)
        XCTAssertEqual(budget?.text, "")
        XCTAssertEqual(budget?.errors, ["Reached maximum budget ($1.50)"])
        XCTAssertEqual(budget?.subtype, "error_max_budget_usd")
        XCTAssertEqual(budget?.failureReason, "Reached maximum budget ($1.50)")

        // Even with nothing but the subtype, the reason is a sentence instead of an empty string.
        let bare = JobStream.final(fromLine: #"{"type":"result","subtype":"error_max_budget_usd","is_error":true}"#)
        XCTAssertTrue(bare?.failureReason.contains("budget") == true)
        XCTAssertEqual(AgentFailure.reason(text: "", subtype: "error_max_turns").contains("turns"), true)
        XCTAssertFalse(AgentFailure.reason(text: "   ").isEmpty)                       // never blank, whatever the CLI sent
        XCTAssertEqual(AgentFailure.reason(text: "the model returned 529", errors: ["ignored"]), "the model returned 529")
        XCTAssertEqual(AgentFailure.reason(text: "", errors: ["a", "b"]), "a (and 1 more)")

        // A good answer is untouched.
        let ok = JobStream.final(fromLine: #"{"type":"result","subtype":"success","is_error":false,"result":"All done."}"#)
        XCTAssertEqual(ok?.failureReason, "All done.")
        XCTAssertEqual(ok?.errors, []); XCTAssertEqual(ok?.subtype, "success")
    }

    func test_aBlankFailureReasonNeverReachesThePage() {
        // Runs saved before the reason was kept have an error that stops at the colon.
        var run = JobRun(kind: .visualizePR, prNumber: 4266, title: "Visualize PR · #4266")
        run.status = .failed; run.error = "The scan failed: "
        XCTAssertNotEqual(run.failureText, "The scan failed: ")
        XCTAssertTrue(run.failureText.hasPrefix("The scan failed:"))
        run.error = nil
        XCTAssertFalse(run.failureText.isEmpty)
        run.error = "The scan failed: API Error: 503 upstream"
        XCTAssertEqual(run.failureText, "The scan failed: API Error: 503 upstream")   // a real reason is left alone
        XCTAssertEqual(AgentScanError.failed("").errorDescription?.hasSuffix(": "), false)
    }

    func test_olderSavedRunsStillLoad() throws {
        let old = #"[{"id":"1","kind":"visualizePR","prNumber":3,"title":"t","startedAt":"2026-11-19T10:00:00Z","status":"done","output":"x"}]"#
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let runs = try dec.decode([JobRun].self, from: Data(old.utf8))
        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs[0].events.count, 0)
        XCTAssertEqual(runs[0].posts.count, 0)
        var r = JobRun(kind: .reviewPR, prNumber: 1, title: "t")
        r.events = [JobEvent(kind: .tool, lane: "Spec", title: "Read", text: "a.rs")]
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let back = try dec.decode(JobRun.self, from: try enc.encode(r))
        XCTAssertEqual(back.events.first?.lane, "Spec")
        XCTAssertEqual(back.events.first?.text, "a.rs")
        XCTAssertTrue(runs[0].pr == nil)                                                                    // an older run has no PR saved with it
        var withPR = JobRun(kind: .visualizePR, prNumber: 3499, title: "Visualize PR · #3499")
        withPR.pr = PRSummary(PullRequest(number: 3499, title: "refactor(router): feed", head: "loc/feed", base: "main", author: "ababkin", url: URL(string: "https://github.com/o/r/pull/3499"), additions: 506, deletions: 163))
        let again = try dec.decode(JobRun.self, from: try enc.encode(withPR))
        XCTAssertEqual(again.pr?.title, "refactor(router): feed")
        XCTAssertEqual(again.pr?.head, "loc/feed")
        XCTAssertEqual(again.pr?.additions, 506)
        XCTAssertEqual(again.pr?.url, "https://github.com/o/r/pull/3499")
    }
}


final class ReportTests: XCTestCase {
    func test_treemapTilesFillTheBoxInProportionWithoutOverlap() {
        let items = [("a", 60.0), ("b", 25.0), ("c", 10.0), ("d", 5.0)].map { ReportKit.Item(id: $0.0, value: $0.1) }
        let box = ReportKit.Box(x: 0, y: 0, w: 400, h: 200)
        let tiles = ReportKit.squarify(items, in: box)
        XCTAssertEqual(tiles.count, 4)
        let total = tiles.values.reduce(0) { $0 + $1.w * $1.h }
        XCTAssertEqual(total, 400 * 200, accuracy: 0.5)                                                  // the tiles use all of the space
        for (id, v) in [("a", 60.0), ("b", 25.0), ("c", 10.0), ("d", 5.0)] { XCTAssertEqual(tiles[id]!.w * tiles[id]!.h, v / 100 * 80_000, accuracy: 0.5) }
        let list = Array(tiles.values)
        for i in 0..<list.count { for j in (i + 1)..<list.count {
            let a = list[i], b = list[j]
            let overlap = min(a.x + a.w, b.x + b.w) - max(a.x, b.x) > 0.01 && min(a.y + a.h, b.y + b.h) - max(a.y, b.y) > 0.01
            XCTAssertFalse(overlap)
        } }
        for t in list { XCTAssertTrue(t.x >= -0.01 && t.y >= -0.01 && t.x + t.w <= 400.01 && t.y + t.h <= 200.01) }
        XCTAssertEqual(ReportKit.squarify([], in: box).count, 0)
        XCTAssertEqual(ReportKit.squarify([ReportKit.Item(id: "z", value: 0)], in: box).count, 0)
    }

    func test_flowLayersFollowTheDirectionOfTheArrows() {
        func n(_ id: String) -> ReportKit.GraphNode { ReportKit.GraphNode(id: id, label: id, kind: .existing) }
        let g = ReportKit.Graph(nodes: ["a", "b", "c", "d"].map(n), links: [.init(from: "a", to: "b"), .init(from: "b", to: "c"), .init(from: "a", to: "c"), .init(from: "c", to: "d")])
        let l = ReportKit.layers(g)
        XCTAssertEqual([l["a"], l["b"], l["c"], l["d"]], [0, 1, 2, 3])                                    // c sits after b, not beside it
        let cyc = ReportKit.Graph(nodes: ["x", "y"].map(n), links: [.init(from: "x", to: "y"), .init(from: "y", to: "x")])
        XCTAssertEqual(ReportKit.layers(cyc).values.max(), 1)                                              // a cycle doesn't loop forever
        let svg = ReportKit.graphSVG(g)
        XCTAssertTrue(svg.hasPrefix("<svg") && svg.contains("marker-end") && svg.hasSuffix("</svg>"))
        XCTAssertEqual(svg.components(separatedBy: "<rect").count - 1, 4)
        XCTAssertEqual(ReportKit.graphSVG(ReportKit.Graph(nodes: [], links: [])), "")
    }

    func test_textHelpers() {
        XCTAssertEqual(ReportKit.esc("<b>\"a\" & b</b>"), "&lt;b&gt;&quot;a&quot; &amp; b&lt;/b&gt;")
        XCTAssertTrue(ReportKit.shorten("rs/router-gateway/src/mcp/mod.rs", 14).hasPrefix("…") && ReportKit.shorten("rs/router-gateway/src/mcp/mod.rs", 14).hasSuffix("mod.rs"))
        XCTAssertEqual(ReportKit.shorten("short", 20), "short")
        XCTAssertEqual(ReportKit.wrap("one two three four five six", 9, maxLines: 2), ["one two", "three…"])
        XCTAssertEqual(ReportKit.compact(1234), "1.2k")
        XCTAssertTrue(ReportKit.squares(add: 90, del: 10).components(separatedBy: "#0E7C66").count - 1 >= 4)
    }

    private func facts() -> PRReportFacts {
        var f = PRReportFacts(number: 7, title: "Add <cap> & more", author: "tin", base: "main", head: "tin/cap", additions: 300, deletions: 20, commits: 3)
        f.files = [.init(path: "rs/order/src/a.rs", additions: 200, deletions: 10, category: .core, score: 60), .init(path: "rs/order/tests/a.rs", additions: 80, deletions: 0, category: .tests, score: 30),
                   .init(path: "Cargo.lock", additions: 20, deletions: 10, category: .generated, score: 4), .init(path: "db/migrations/1.sql", additions: 5, deletions: 0, category: .migration, score: 95)]
        f.checks = "Passing"; f.review = "Review required"
        f.risk = PRRiskScorer.score(.init(files: f.files.map { PRFileStat(path: $0.path, additions: $0.additions, deletions: $0.deletions) }, history: FileHistory(), checks: .passing))
        return f
    }

    func test_insightsAreCheckedAgainstWhatThePRReallyChanges() throws {
        let json = #"{"headline":"It caps spend.","flow":{"nodes":[{"id":"a","label":"Handler","kind":"changed"},{"id":"b","label":"Cap","kind":"new"},{"id":"a","label":"dup"}],"edges":[{"from":"a","to":"b"},{"from":"a","to":"ghost"},{"from":"b","to":"b"}]},"beforeAfter":[{"aspect":"x","before":"","after":""},{"aspect":"Spend","before":"Unbounded","after":"Capped"}],"mergeDanger":{"door":"Two-Way door","why":"y","blastRadius":"router"},"watchFor":[{"title":"Check it","detail":"d","file":"order/src/a.rs","severity":"HIGH"},{"title":"Odd","detail":"","file":"does/not/exist.rs","severity":"weird"}],"readingOrder":[{"file":"rs/order/src/a.rs","why":"start"},{"file":"nope.rs","why":"x"}]}"#
        let i = try PRInsights.parse("Sure!\n```json\n" + json + "\n```", facts: facts())
        XCTAssertEqual(i.flow?.nodes.count, 2)                                                              // the duplicate id is dropped
        XCTAssertEqual(i.flow?.links.count, 1)                                                              // the edge to a missing node and the self loop are dropped
        XCTAssertEqual(i.rows.count, 1)                                                                     // an empty row is dropped
        XCTAssertEqual(i.door, "Two-way")
        XCTAssertEqual(i.watch[0].file, "rs/order/src/a.rs")                                                // a partial path resolves to the real one
        XCTAssertEqual(i.watch[0].severity, "high")
        XCTAssertTrue(i.watch[1].file == nil)                                                               // a file the PR doesn't change is never shown as one
        XCTAssertEqual(i.watch[1].severity, "low")
        XCTAssertEqual(i.order.map(\.file), ["rs/order/src/a.rs"])
        var threw = false
        do { _ = try PRInsights.parse("no json at all", facts: facts()) } catch { threw = true }
        XCTAssertTrue(threw)
        threw = false
        do { _ = try PRInsights.parse("{}", facts: facts()) } catch { threw = true }
        XCTAssertTrue(threw)
    }

    func test_thePageIsSelfContainedAndEscaped() throws {
        let f = facts()
        let ins = try PRInsights.parse(#"{"headline":"Caps <b>spend</b>.","beforeAfter":[{"aspect":"Spend","before":"a","after":"b"}],"watchFor":[{"title":"T","detail":"d","file":"rs/order/src/a.rs","severity":"high"}],"readingOrder":[{"file":"rs/order/src/a.rs","why":"w"}],"mergeDanger":{"door":"one-way","why":"y","blastRadius":"r"}}"#, facts: f)
        let html = PRReportRenderer.html(facts: f, insights: ins)
        XCTAssertTrue(html.hasPrefix("<!doctype html>"))
        XCTAssertFalse(html.contains("<script"))                                                            // nothing to load or run
        XCTAssertFalse(html.contains("http://") || html.contains("https://cdn"))
        XCTAssertTrue(html.contains("Add &lt;cap&gt; &amp; more"))                                          // the title is escaped
        XCTAssertTrue(html.contains("Caps &lt;b&gt;spend&lt;/b&gt;."))                                      // so is what the agent wrote
        for part in ["Where the change lives", "Before and after", "What to check", "Read in this order", "One-way door", "<svg"] { XCTAssertTrue(html.contains(part)) }
        XCTAssertTrue(html.contains("class=\"steps\""))
        XCTAssertTrue(html.contains("A rule raises it"))                                                    // a migration holds the tier above the score
        XCTAssertFalse(html.contains("How the change fits together"))                                       // no flow given, no empty diagram
        let bare = PRReportRenderer.html(facts: f, insights: nil)
        XCTAssertTrue(bare.contains("Where the change lives") && !bare.contains("What to check"))           // the facts alone still make a page
        XCTAssertTrue(f.findings.contains { $0.contains("% of the change is in") })
        XCTAssertTrue(f.findings.contains("80 of 295 changed lines are tests."))
        XCTAssertTrue(f.findings.contains { $0.contains("1 generated file is shown muted") })
    }

    func test_architectureReport() throws {
        let json = #"{"summary":"Order intake is spread thin.","candidates":[{"title":"Collapse the intake pipeline","strength":"Strong","category":"in-process","files":["rs/a.rs"],"problem":"Six modules.","solution":"One.","wins":["Tests hit one interface"],"before":{"nodes":[{"id":"a","label":"Handler"},{"id":"b","label":"Validator"}],"edges":[{"from":"a","to":"b"}]},"after":{"nodes":[{"id":"x","label":"Intake","kind":"new"},{"id":"y","label":"Repo"}],"edges":[{"from":"x","to":"y"}]}},{"title":"","strength":"x"}],"top":{"title":"Collapse the intake pipeline","why":"Most churn."}}"#
        let i = try ArchitectureInsights.parse("```json\n" + json + "\n```")
        XCTAssertEqual(i.candidates.count, 1)                                                               // a candidate with no title is dropped
        XCTAssertEqual(i.candidates[0].strength, "strong")
        let html = ArchitectureReportRenderer.html(repo: "inferx", insights: i, model: "cc.anthropic/sonnet-5-5", date: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(html.contains("Where inferx can get deeper") && html.contains("Collapse the intake pipeline") && html.contains("Today") && html.contains("Where to start"))
        XCTAssertFalse(html.contains("<script"))
        XCTAssertEqual(html.components(separatedBy: "<svg").count - 1, 2)
        var threw = false
        do { _ = try ArchitectureInsights.parse(#"{"candidates":[]}"#) } catch { threw = true }
        XCTAssertTrue(threw)
    }
}


final class LedgerTests: XCTestCase {
    private func run(_ kind: JobKind, _ status: JobRun.Status, cost: Double?, start: TimeInterval, posts: Int = 0) -> JobRun {
        var r = JobRun(kind: kind, prNumber: 1, title: "t")
        r.status = status; r.costUSD = cost; r.startedAt = Date(timeIntervalSince1970: start)
        r.posts = (0..<posts).map { _ in JobRun.Post(kind: "comment", url: nil) }
        return r
    }

    func test_totalsCountOnlyWhatStartedSinceTheCutoff() {
        let runs = [run(.reviewPR, .done, cost: 0.62, start: 1000, posts: 1), run(.visualizePR, .done, cost: 0.88, start: 2000), run(.riskScan, .failed, cost: nil, start: 3000),
                    run(.reviewPR, .done, cost: 5.0, start: 10)]                                          // before the cutoff
        let t = RunLedger.totals(runs, since: Date(timeIntervalSince1970: 500))
        XCTAssertEqual(t.runs, 3)
        XCTAssertEqual(t.cost, 1.50, accuracy: 0.001)
        XCTAssertEqual(t.failed, 1)
        XCTAssertEqual(t.posted, 1)
        XCTAssertEqual(RunLedger.totals([], since: .distantPast), RunLedger.Totals())
        let by = RunLedger.spendByKind(runs, since: Date(timeIntervalSince1970: 500))
        XCTAssertEqual(by.map(\.kind), [.visualizePR, .reviewPR])                                         // biggest first, kinds with no cost left out
        XCTAssertEqual(by.first?.cost ?? 0, 0.88, accuracy: 0.001)
    }

    func test_runningAndRecent() {
        let runs = [run(.reviewPR, .running, cost: nil, start: 100), run(.visualizePR, .done, cost: 1, start: 300), run(.riskScan, .running, cost: nil, start: 200)]
        XCTAssertEqual(RunLedger.running(runs).map(\.kind), [.riskScan, .reviewPR])                       // newest first
        XCTAssertEqual(RunLedger.recent(runs, limit: 2).map(\.kind), [.visualizePR, .riskScan])
        XCTAssertEqual(RunLedger.startOfDay(Date(timeIntervalSince1970: 86_400 * 3 + 5000), calendar: { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()).timeIntervalSince1970, 86_400 * 3)
        XCTAssertFalse(JobKind.listed.contains(.riskScan))
        XCTAssertEqual(JobKind.listed.count, JobKind.allCases.count - 3)
        XCTAssertEqual(JobKind.riskScan.output, .markdown)
    }

    func test_needsYouOrdersBySeverityThenRisk() {
        func pr(_ n: Int) -> PullRequest { PullRequest(number: n, title: "t\(n)", head: "h\(n)", base: "main", author: "a") }
        func item(_ n: Int, _ k: InboxKind, age: TimeInterval) -> InboxItem {
            InboxItem(id: "pr:\(n)", kind: k, title: "t", detail: "d", pr: pr(n), worktreePath: nil, worktreeName: nil, date: Date(timeIntervalSince1970: age))
        }
        let items = [item(1, .reviewRequested, age: 10), item(2, .reviewRequested, age: 20), item(3, .readyToMerge, age: 30), item(4, .changesRequested, age: 5),
                     item(5, .ciFailing, age: 5), item(6, .conflicts, age: 5), item(7, .idleChanges, age: 99)]
        let ranked = NeedsYou.rank(items, risk: [1: .high, 2: .low])
        XCTAssertEqual(ranked.map(\.id), ["pr:4", "pr:5", "pr:1", "pr:2", "pr:6"])           // sent back, red, then reviews riskiest first, then conflicts; merge-ready and idle work are not "needs you"
        XCTAssertEqual(NeedsYou.rank(items, risk: [:]).map(\.id).prefix(2), ["pr:4", "pr:5"])
        XCTAssertEqual(NeedsYou.rank([], risk: [:]).count, 0)
    }
}


final class PipelineStageTests: XCTestCase {
    func pr(_ n: Int, draft: Bool = false, review: PullRequest.Review = .none, checks: PullRequest.Checks = .none, m: PullRequest.Mergeable = .unknown) -> PullRequest {
        PullRequest(number: n, title: "t", head: "h", base: "main", author: "a", isDraft: draft, review: review, checks: checks, mergeable: m)
    }
    func test_stages() {
        XCTAssertEqual(PipelineStage.stage(for: pr(1, draft: true)), .implement)
        XCTAssertEqual(PipelineStage.stage(for: pr(2, checks: .failing)), .validate)
        XCTAssertEqual(PipelineStage.stage(for: pr(3, checks: .pending)), .validate)
        XCTAssertEqual(PipelineStage.stage(for: pr(4, review: .approved, checks: .passing, m: .conflicting)), .validate)
        XCTAssertEqual(PipelineStage.stage(for: pr(5, review: .approved, checks: .passing, m: .mergeable)), .ready)
        XCTAssertEqual(PipelineStage.stage(for: pr(6, review: .required, checks: .passing)), .review)
    }
    func test_boardSortsRiskiestFirst() {
        let b = PipelineStage.board([pr(1, checks: .passing), pr(2, checks: .passing)], risk: [1: .low, 2: .high])
        XCTAssertEqual(b[.review]?.map(\.number), [2, 1])
    }
}

final class FactoryTests: XCTestCase {
    func run(_ k: JobKind, _ st: JobRun.Status, _ cost: Double, daysAgo: Double = 0, posted: Bool = false) -> JobRun {
        var r = JobRun(kind: k, prNumber: 1, title: "t"); r.status = st; r.costUSD = cost
        r.startedAt = Date().addingTimeInterval(-daysAgo * 86_400); if posted { r.posts = [.init(kind: "comment", url: nil)] }
        return r
    }
    func test_insightsTotalsAndWindow() {
        let runs = [run(.reviewPR, .done, 0.5, posted: true), run(.reviewPR, .failed, 0.1), run(.visualizePR, .done, 0.4), run(.reviewPR, .done, 9, daysAgo: 60)]
        let s = Insights.summarize(runs, days: 30)
        XCTAssertEqual(s.runs, 3); XCTAssertEqual(s.failed, 1); XCTAssertEqual(s.posted, 1)
        XCTAssertEqual(s.cost, 1.0, accuracy: 0.001)
        XCTAssertEqual(s.byKind.first?.kind, .reviewPR)
    }
    func test_insightsSuggestions() {
        let fails = (0..<4).map { _ in run(.reviewPR, .failed, 0.1) } + [run(.reviewPR, .done, 0.1)]
        XCTAssertTrue(Insights.summarize(fails, days: 30).suggestions.contains { $0.tone == .fix })
        let unposted = (0..<5).map { _ in run(.reviewPR, .done, 0.1) }
        XCTAssertTrue(Insights.summarize(unposted, days: 30).suggestions.contains { $0.tone == .learn })
        let heavy = [run(.reviewPR, .done, 9), run(.visualizePR, .done, 1)]
        XCTAssertTrue(Insights.summarize(heavy, days: 30).suggestions.contains { $0.tone == .save })
        XCTAssertTrue(Insights.summarize([], days: 30).suggestions.isEmpty)
    }
    func test_readinessEmptyAndRich() {
        let empty = Readiness.evaluate(files: [], read: { _ in nil })
        XCTAssertEqual(empty.level, 1)
        XCTAssertEqual(empty.categories.count, 8)
        let files = ["AGENTS.md", "README.md", "Package.swift", "Package.resolved", "Tests/A/ATests.swift", ".github/workflows/ci.yml", "Makefile", ".gitignore", "scripts/setup.sh", "docs/architecture.md", "CODEOWNERS"]
        let r = Readiness.evaluate(files: files) { f in f == "AGENTS.md" ? String(repeating: "line\n", count: 30) : f == ".github/workflows/ci.yml" ? "run: swift test\ncache" : f == ".gitignore" ? ".env\n" : nil }
        XCTAssertGreaterThan(r.level, empty.level)
        XCTAssertTrue(r.categories.first { $0.title == "Agent instructions" }!.checks.first!.passed)
        XCTAssertFalse(r.nextSteps().isEmpty)
    }
    func test_readinessScanReadsDisk() throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("rd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d.appendingPathComponent("node_modules/x"), withIntermediateDirectories: true)
        try "x".write(to: d.appendingPathComponent("node_modules/x/test.js"), atomically: true, encoding: .utf8)
        try "# hi\n".write(to: d.appendingPathComponent("CLAUDE.md"), atomically: true, encoding: .utf8)
        let r = Readiness.scan(d)
        XCTAssertTrue(r.categories.first { $0.title == "Agent instructions" }!.checks[0].passed)
        XCTAssertFalse(r.categories.first { $0.title == "Tests an agent can run" }!.checks[0].passed)   // node_modules is skipped
        try? FileManager.default.removeItem(at: d)
    }
    func test_budgetsParseAndProblems() {
        let (c, p) = FactoryConfig.parseBudgets("slots: 2  # two\ndaily_usd: 25\nper_run_usd: 0.75\nmax_tries: 5\n")
        XCTAssertEqual(c.slots, 2); XCTAssertEqual(c.dailyUSD, 25); XCTAssertEqual(c.perRunUSD, 0.75); XCTAssertEqual(c.maxTries, 5); XCTAssertTrue(p.isEmpty)
        let (_, bad) = FactoryConfig.parseBudgets("slots: many\nfoo: 1\n")
        XCTAssertEqual(bad.count, 2)
    }
    func test_gatesParseAndHits() {
        let (gates, problems) = FactoryConfig.parseGates(FactoryConfig.starter("gates.yml"))
        XCTAssertTrue(problems.isEmpty); XCTAssertEqual(gates.count, 3)
        var c = FactoryConfig(); c.gates = gates
        XCTAssertEqual(c.hits(files: ["src/a.rs", "db/migrate/001.sql"]).map(\.name), ["Database migration"])
        XCTAssertEqual(c.hits(files: [".factory/gates.yml"]).count, 1)
        XCTAssertTrue(c.hits(files: ["src/a.rs"]).isEmpty)
        XCTAssertFalse(FactoryConfig.parseGates("gates:\n  - name: X\n").problems.isEmpty)
    }
    func test_taskValidation() {
        XCTAssertTrue(FactoryConfig.validateTask(FactoryConfig.starter("tasks/review-pr.yml")).isEmpty)
        XCTAssertTrue(FactoryConfig.validateTask("name: X\n").contains { $0.contains("scope") })
        XCTAssertTrue(FactoryConfig.validateTask("name: X\nscope: nowhere\n").contains { $0.contains("scope must") })
        for f in FactoryConfig.files where f.hasPrefix("tasks/") { XCTAssertTrue(FactoryConfig.validateTask(FactoryConfig.starter(f)).isEmpty) }
    }
}

final class WriteJobTests: XCTestCase {
    func test_wikiRoundTrip() throws {
        let json = #"{"pages":[{"group":"","title":"Architecture","body":"The router calls matching."},{"group":"Packages","title":"book","body":"Order book."},{"title":"","body":"x"}]}"#
        let pages = try WikiPages.parse("```json\n" + json + "\n```")
        XCTAssertEqual(pages.count, 2)
        let back = WikiPages.decode(WikiPages.encode(pages))
        XCTAssertEqual(back, pages)
        XCTAssertTrue(WikiPages.context(pages).contains("Architecture"))
        XCTAssertThrowsError(try WikiPages.parse("nothing here"))
    }
    func test_wikiStructuredPagesAndSite() throws {
        let json = #"""
        {"pages":[{"group":"","title":"Overview","summary":"A git client.","facts":[{"label":"Language","value":"Swift"}],
         "diagram":{"nodes":[{"id":"app","label":"App","note":"The UI"},{"id":"core","label":"Core","note":"Logic <b>"},{"id":"x","label":"","note":""}],"edges":[{"from":"app","to":"core","label":"calls"},{"from":"app","to":"zzz"}]},
         "sections":[{"title":"Flow","body":"The **app** calls `core`.\n\n- one\n- two\n\n```\nswift test\n```"}],
         "files":[{"path":"Sources/App.swift","role":"entry"}],"commands":[{"label":"Test","command":"swift test"}],
         "terms":[{"term":"Job","meaning":"a run"}],"related":["Core","Missing"]},
         {"group":"Packages","title":"Core","summary":"The logic.","sections":[{"title":"","body":"Pure functions."}]},
         {"title":"Empty"}]}
        """#
        let pages = try WikiPages.parse(json)
        XCTAssertEqual(pages.count, 2)
        XCTAssertEqual(pages[0].nodes.count, 2)                       // the nameless node is dropped
        XCTAssertEqual(pages[0].links.count, 1)                       // the edge to an unknown node is dropped
        XCTAssertTrue(pages[0].body.contains("App → Core"))
        XCTAssertEqual(WikiPages.decode(WikiPages.encode(pages)), pages)
        let html = WikiSite.html(repo: "demo", pages: pages, model: nil)
        XCTAssertTrue(html.contains("data-id=\"overview\"") && html.contains("data-id=\"core\""))
        XCTAssertTrue(html.contains("class=\"gn\""))                  // the diagram is clickable
        XCTAssertTrue(html.contains("<strong>app</strong>") && html.contains("<code>core</code>") && html.contains("class=\"code\""))
        XCTAssertFalse(html.contains("<b>\"") && html.contains("Logic <b>"))   // agent text is escaped
        XCTAssertTrue(html.contains("Read next"))
        XCTAssertTrue(html.contains("data-copy=\"swift test\""))
    }
    func test_visualizeStackAndRichScenario() throws {
        var f = PRReportFacts(number: 3557, title: "feat(x402): price floor", author: "a", base: "main", head: "h", additions: 1, deletions: 1, commits: 1)
        f.stack = [.init(number: 3557, title: "feat(x402): price floor", current: true), .init(number: 3575, title: "docs(x402): spec for credit", current: false)]
        XCTAssertEqual(f.stackPosition, 1); XCTAssertEqual(f.stackName, "x402 stack"); XCTAssertEqual(f.stack[1].label, "Spec")
        let json = #"""
        {"headline":"Prices never go under the minimum.","problem":"Cheap calls were refused.",
         "scenarios":[{"title":"Short call","trigger":"A cheap model is called","before":{"rule":"price = cap x markup","steps":[{"text":"Price of a short call","value":"$0.000043","tone":"bad"},"Facilitator verify"],"outcome":"Refused","note":"3 of 3 refused.","tone":"bad"},
           "after":{"rule":"price = max(cap x markup, $0.001)","steps":[{"text":"Floor","value":">= $0.001","tone":"good"}],"outcome":"Settles","tone":"good"}}],
         "placement":{"title":"Why this is the bottom of the stack","body":"Everything above prices on top of it."}}
        """#
        let ins = try PRInsights.parse(json, facts: f)
        XCTAssertEqual(ins.scenarios[0].before.steps[0].value, "$0.000043"); XCTAssertEqual(ins.scenarios[0].before.steps[1].tone, "neutral")
        let html = PRReportRenderer.html(facts: f, insights: ins)
        XCTAssertTrue(html.contains("PR 1 of 2") && html.contains("x402 stack") && html.contains("class=\"panels\""))
        XCTAssertTrue(html.contains("price = cap x markup") && html.contains("$0.000043") && html.contains("Why this is the bottom of the stack"))
        f.stack = []
        XCTAssertFalse(PRReportRenderer.html(facts: f, insights: ins).contains("class=\"stackbar\""))
    }
    func test_inventoryFindsEveryPackage() {
        let cargo: [String: String] = ["Cargo.toml": "[workspace]\nmembers=[\"rs/*\"]", "rs/router/Cargo.toml": "[package]\nname = \"router\"\n[dependencies]\nbook = { path = \"../book\" }\n",
                                       "rs/book/Cargo.toml": "[package]\nname = \"book\"\n"]
        var files = Array(cargo.keys) + ["rs/router/src/main.rs", "rs/router/src/routes/a.rs", "rs/router/tests/t.rs", "rs/book/src/lib.rs", "README.md", "scripts/x.sh", "node_modules/x/y.js", "logo.png"]
        let inv = RepoInventory.build(files: files, repoName: "demo", read: { cargo[$0] }, lineCount: { _ in 100 })
        XCTAssertEqual(Set(inv.modules.map(\.name)), ["router", "book"])
        let router = inv.modules.first { $0.name == "router" }!
        XCTAssertEqual(router.deps, ["book"]); XCTAssertEqual(router.kind, "Rust crate")
        XCTAssertTrue(router.entry.contains("rs/router/src/main.rs")); XCTAssertEqual(router.tests, ["rs/router/tests/t.rs"])
        XCTAssertTrue(router.areas.contains { $0.path == "src" })
        XCTAssertTrue(inv.unassigned.contains("scripts/x.sh")); XCTAssertFalse(inv.allFiles.contains("node_modules/x/y.js")); XCTAssertFalse(inv.allFiles.contains("logo.png"))
        XCTAssertEqual(inv.docs, ["README.md"])
        // No manifests: top-level folders are the modules.
        files = ["a/x.py", "a/y.py", "b/z.py", "top.py"]
        XCTAssertEqual(Set(RepoInventory.build(files: files, repoName: "d", read: { _ in nil }, lineCount: { _ in 10 }).modules.map(\.name)), ["a", "b"])
    }
    func test_inventorySwiftTargetsAndPlan() {
        let pkg = "let p = Package(targets: [.target(name: \"Core\"), .executableTarget(name: \"App\", dependencies: [\"Core\"], path: \"Sources/App\"), .testTarget(name: \"CoreTests\", dependencies: [\"Core\"])])"
        let files = ["Package.swift", "Sources/Core/A.swift", "Sources/Core/B.swift", "Sources/Core/C.swift", "Sources/App/main.swift", "Tests/CoreTests/T.swift"]
        let inv = RepoInventory.build(files: files, repoName: "d", read: { $0 == "Package.swift" ? pkg : nil }, lineCount: { _ in 80 })
        XCTAssertEqual(Set(inv.modules.map(\.name)), ["Core", "App"])
        XCTAssertEqual(inv.modules.first { $0.name == "App" }?.deps, ["Core"])
        XCTAssertEqual(inv.modules.first { $0.name == "Core" }?.tests, ["Tests/CoreTests/T.swift"])
        // Core has 3 files and 240 lines so it gets a page; App is small, so it is grouped, not dropped.
        let plan = WikiPlan.items(inv)
        XCTAssertEqual(plan.count, 2); XCTAssertTrue(plan.flatMap(\.modules).count == 2)
    }
    func test_planCoversEverythingAndVerifyDropsInventedPaths() {
        var mods = [RepoInventory.Module]()
        for i in 0..<40 { mods.append(.init(name: "m\(i)", path: "p/m\(i)", kind: "Directory", files: ["p/m\(i)/a", "p/m\(i)/b", "p/m\(i)/c"], lines: 1000 - i, deps: [], entry: [], tests: [], areas: [])) }
        var inv = RepoInventory(); inv.modules = mods
        let plan = WikiPlan.items(inv, maxPages: 10)
        XCTAssertEqual(Set(plan.flatMap(\.modules)).count, 40)                 // every package is in some page
        XCTAssertTrue(plan.filter { $0.title.hasPrefix("Smaller") }.allSatisfy { $0.modules.count <= 8 })
        var page = WikiPage(group: "Packages", title: "m0"); page.files = [.init(path: "p/m0/a", role: ""), .init(path: "p/m0/ghost.rs", role: ""), .init(path: "p/m0", role: "")]
        let v = WikiBuilder.verify([page], files: Set(mods.flatMap(\.files)))
        XCTAssertEqual(v.dropped, 1); XCTAssertEqual(v.pages[0].files.count, 2)
        let cov = WikiBuilder.coverage(inv: inv, pages: v.pages, titles: ["p/m0|m0": "m0"], dropped: 1, failures: ["m1"])
        XCTAssertEqual(cov.facts.first?.value, "1 of 40"); XCTAssertTrue(cov.sections[0].body.contains("m1")); XCTAssertEqual(cov.files.count, 40)
    }
    func test_wikiModulePromptNamesEveryArea() {
        let m = RepoInventory.Module(name: "book", path: "rs/book", kind: "Rust crate", files: ["rs/book/src/a.rs"], lines: 10, deps: ["util"], entry: ["rs/book/src/lib.rs"], tests: [],
                                     areas: [.init(path: "src", files: 3, sample: ["rs/book/src/a.rs"]), .init(path: "benches", files: 1, sample: ["rs/book/benches/b.rs"])])
        let p = JobPrompts.wikiModule(repoName: "r", item: WikiPlanItem(group: "Packages", title: "book", modules: ["rs/book|book"]), modules: [m], inv: RepoInventory())
        XCTAssertTrue(p.instructions.contains("- src: 3 files") && p.instructions.contains("- benches: 1 files") && p.instructions.contains("Depends on: util") && p.instructions.contains("Who uses it"))
    }
    func test_wikiLegacyBodyPages() throws {
        let legacy = "<!--page:Packages|book-->\nOrder book."
        XCTAssertEqual(WikiPages.decode(legacy).first?.body, "Order book.")
        XCTAssertTrue(WikiSite.html(repo: "r", pages: WikiPages.decode(legacy), model: nil).contains("Order book."))
    }
    func test_writeKindsAndPrompts() {
        XCTAssertTrue(JobKind.implement.writes); XCTAssertTrue(JobKind.fixCI.writes); XCTAssertFalse(JobKind.reviewPR.writes)
        XCTAssertFalse(JobKind.listed.contains(.wiki)); XCTAssertTrue(JobKind.listed.contains(.implement))
        let p = JobPrompts.implement(task: "t", plan: "p", runID: "r-1", wiki: "")
        XCTAssertTrue(p.instructions.contains("Factory-Run: r-1"))
        XCTAssertTrue(p.instructions.contains("Do not push"))
        var c = JobContext(); c.number = 7; c.failing = ["cargo test"]
        XCTAssertTrue(JobPrompts.fixCI(c, runID: "r-2").instructions.contains("cargo test"))
    }
    func test_newStatusesRoundTrip() throws {
        var r = JobRun(kind: .implement, prNumber: nil, title: "t"); r.status = .awaitingApproval; r.task = "do it"; r.branch = "factory/x"
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let back = try dec.decode(JobRun.self, from: enc.encode(r))
        XCTAssertEqual(back.status, .awaitingApproval); XCTAssertEqual(back.task, "do it"); XCTAssertEqual(back.branch, "factory/x")
    }
    func test_worktreeMakesBranchAndReportsCommits() async throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("wt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        _ = try await Shell.run("git", ["init", "-q", "-b", "main"], cwd: d)
        _ = try await Shell.run("git", ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "--allow-empty", "-q", "-m", "first"], cwd: d)
        let base = try await Shell.run("git", ["rev-parse", "HEAD"], cwd: d).trimmingCharacters(in: .whitespacesAndNewlines)
        let wt = try await JobWorktree.make(repo: d, name: "Implement 1", from: base)
        XCTAssertEqual(wt.branch, "factory/implement-1")
        try "x".write(to: wt.path.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        _ = try await Shell.run("git", ["add", "a.txt"], cwd: wt.path)
        _ = try await Shell.run("git", ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "-m", "add a", "-m", "Factory-Run: r-9"], cwd: wt.path)
        let r = await JobWorktree.result(at: wt.path, base: base)
        XCTAssertEqual(r.commits.count, 1); XCTAssertTrue(r.stat.contains("1 file"))
        try? FileManager.default.removeItem(at: d)
    }
}

final class WorkingChangesTests: XCTestCase {
    func repo() async throws -> (GitRepository, URL) {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("wc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        _ = try await Shell.run("git", ["init", "-q", "-b", "main"], cwd: d)
        _ = try await Shell.run("git", ["config", "user.name", "t"], cwd: d)
        _ = try await Shell.run("git", ["config", "user.email", "t@t"], cwd: d)
        return (GitRepository(url: d), d)
    }
    func write(_ d: URL, _ name: String, _ text: String) throws { try text.write(to: d.appendingPathComponent(name), atomically: true, encoding: .utf8) }

    func test_patchKeepsOnlySelectedLines() async throws {
        let (r, d) = try await repo()
        try write(d, "a.txt", "1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n")
        _ = try await Shell.run("git", ["add", "."], cwd: d); _ = try await Shell.run("git", ["commit", "-q", "-m", "one"], cwd: d)
        try write(d, "a.txt", "1\nTWO\n3\n4\n5\n6\n7\n8\nNINE\n10\n")       // two separate edits
        let diff = DiffParser.parse(await r.headDiff(path: "a.txt")).first!
        let keys = PatchBuilder.changedKeys(diff)
        XCTAssertEqual(keys.count, 4)
        let firstEdit = Set(keys.filter { diff.hunks[$0.hunk].lines[$0.line].text == "2" || diff.hunks[$0.hunk].lines[$0.line].text == "TWO" })
        let patch = PatchBuilder.patch(for: diff, selected: firstEdit)
        XCTAssertNotNil(patch)
        XCTAssertTrue(patch!.contains("+TWO")); XCTAssertFalse(patch!.contains("+NINE"))
        try? FileManager.default.removeItem(at: d)
    }
    func test_commitOnlySelectedLines() async throws {
        let (r, d) = try await repo()
        try write(d, "a.txt", "1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n")
        _ = try await Shell.run("git", ["add", "."], cwd: d); _ = try await Shell.run("git", ["commit", "-q", "-m", "one"], cwd: d)
        try write(d, "a.txt", "1\nTWO\n3\n4\n5\n6\n7\n8\nNINE\n10\n")
        let files = try await r.status()
        let diff = DiffParser.parse(await r.headDiff(path: "a.txt")).first!
        let only = Set(PatchBuilder.changedKeys(diff).filter { let t = diff.hunks[$0.hunk].lines[$0.line].text; return t == "2" || t == "TWO" })
        try await r.commit(message: "partial", files: files, selection: ["a.txt": .lines(only)])
        let committed = try await Shell.run("git", ["show", "HEAD:a.txt"], cwd: d)
        XCTAssertTrue(committed.contains("TWO")); XCTAssertFalse(committed.contains("NINE"))
        let left = try await r.status()
        XCTAssertEqual(left.count, 1)                                          // the other edit is still a change
        XCTAssertTrue(try String(contentsOf: d.appendingPathComponent("a.txt"), encoding: .utf8).contains("NINE"))
        try? FileManager.default.removeItem(at: d)
    }
    func test_partialDeletionAndNewFile() async throws {
        let (r, d) = try await repo()
        try write(d, "a.txt", "a\nb\nc\nd\n")
        _ = try await Shell.run("git", ["add", "."], cwd: d); _ = try await Shell.run("git", ["commit", "-q", "-m", "one"], cwd: d)
        try write(d, "a.txt", "a\nc\n")                                         // deletes b and d
        try write(d, "new.txt", "x\ny\nz\n")                                    // untracked
        let files = try await r.status()
        let diff = DiffParser.parse(await r.headDiff(path: "a.txt")).first!
        let delB = Set(PatchBuilder.changedKeys(diff).filter { diff.hunks[$0.hunk].lines[$0.line].text == "b" })
        try await r.commit(message: "two", files: files, selection: ["a.txt": .lines(delB), "new.txt": .lines([LineKey(hunk: 0, line: 0), LineKey(hunk: 0, line: 2)])])
        let aTxt = try await Shell.run("git", ["show", "HEAD:a.txt"], cwd: d), newTxt = try await Shell.run("git", ["show", "HEAD:new.txt"], cwd: d)
        XCTAssertEqual(aTxt, "a\nc\nd\n"); XCTAssertEqual(newTxt, "x\nz\n")
        try? FileManager.default.removeItem(at: d)
    }
    func test_commitEverythingAndExclude() async throws {
        let (r, d) = try await repo()
        try write(d, "a.txt", "a\n"); try write(d, "b.txt", "b\n")
        let files = try await r.status()
        try await r.commit(message: "only a", files: files, selection: ["a.txt": .all])
        let names = try await Shell.run("git", ["ls-tree", "-r", "--name-only", "HEAD"], cwd: d)
        XCTAssertEqual(names.trimmingCharacters(in: .whitespacesAndNewlines), "a.txt")
        try? FileManager.default.removeItem(at: d)
    }
    func test_discardIgnoreStash() async throws {
        let (r, d) = try await repo()
        try write(d, "a.txt", "a\n"); _ = try await Shell.run("git", ["add", "."], cwd: d); _ = try await Shell.run("git", ["commit", "-q", "-m", "one"], cwd: d)
        try write(d, "a.txt", "changed\n"); try write(d, "junk.txt", "junk\n")
        let toDiscard = try await r.status()
        try await r.discard(toDiscard)
        XCTAssertEqual(try String(contentsOf: d.appendingPathComponent("a.txt"), encoding: .utf8), "a\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: d.appendingPathComponent("junk.txt").path))
        try r.ignore("*.log"); try r.ignore("*.log")
        XCTAssertEqual(try String(contentsOf: d.appendingPathComponent(".gitignore"), encoding: .utf8), "*.log\n")
        try write(d, "a.txt", "stash me\n"); try write(d, "u.txt", "u\n")
        try await r.stashAll(message: "wip")
        var list = await r.stashes()
        XCTAssertEqual(list.count, 1); XCTAssertEqual(list[0].ref, "stash@{0}")
        let stashed = await r.stashFiles("stash@{0}"), after = try await r.status()
        XCTAssertTrue(stashed.contains("a.txt"))
        XCTAssertEqual(after.count, 0)                                          // everything, .gitignore included, is stashed
        try await r.stashPop("stash@{0}")
        list = await r.stashes(); XCTAssertTrue(list.isEmpty)
        XCTAssertEqual(try String(contentsOf: d.appendingPathComponent("a.txt"), encoding: .utf8), "stash me\n")
        try? FileManager.default.removeItem(at: d)
    }
}

final class PRLinkTests: XCTestCase {
    func test_urls() {
        let a = PRLinkParser.parse("https://github.com/architect-xyz/liquid/pull/3003/changes")
        XCTAssertEqual(a, PRLink(slug: "architect-xyz/liquid", number: 3003, isURL: true))
        XCTAssertEqual(PRLinkParser.parse("  https://github.com/o/r/pull/12/files?w=1#diff-abc  ")?.number, 12)
        XCTAssertEqual(PRLinkParser.parse("github.com/o/r/pull/7/commits/abc")?.slug, "o/r")
        XCTAssertNil(PRLinkParser.parse("https://github.com/o/r/issues/12"))
        XCTAssertNil(PRLinkParser.parse("https://github.com/o/r"))
    }
    func test_shortForms() {
        XCTAssertEqual(PRLinkParser.parse("#3003"), PRLink(slug: nil, number: 3003, isURL: false))
        XCTAssertEqual(PRLinkParser.parse("3003")?.number, 3003)
        XCTAssertEqual(PRLinkParser.parse("o/r#44"), PRLink(slug: "o/r", number: 44, isURL: false))
        XCTAssertNil(PRLinkParser.parse("0")); XCTAssertNil(PRLinkParser.parse("review")); XCTAssertNil(PRLinkParser.parse("fix the bug #3")); XCTAssertNil(PRLinkParser.parse(""))
    }
}

final class JobTemplateTests: XCTestCase {
    func test_roundTrip() {
        let t = JobTemplate(name: "Security audit: PRs", icon: "lock.shield", summary: "Looks for: injection", scope: .pullRequest,
                            instructions: "Line one.\n\nLine three with a colon: yes.\n  indented line", canEdit: true, budget: 1.25)
        XCTAssertEqual(t.id, "security-audit-prs")
        let back = JobTemplates.parse(id: t.id, text: JobTemplates.serialize(t))
        XCTAssertEqual(back, t)
    }
    func test_parseRejectsDescriptiveTasks() {
        XCTAssertNil(JobTemplates.parse(id: "review-pr", text: FactoryConfig.starter("tasks/review-pr.yml")))
        XCTAssertNil(JobTemplates.parse(id: "x", text: "name: X\nscope: pull_request\n"))
    }
    func test_startersAreValid() {
        XCTAssertGreaterThan(JobTemplates.starters.count, 6)
        for t in JobTemplates.starters {
            XCTAssertTrue(t.problems.isEmpty, t.name)
            XCTAssertEqual(JobTemplates.parse(id: t.id, text: JobTemplates.serialize(t)), t)
        }
        XCTAssertEqual(Set(JobTemplates.starters.map(\.id)).count, JobTemplates.starters.count)
        XCTAssertTrue(JobTemplates.starters.contains { $0.canEdit }); XCTAssertTrue(JobTemplates.starters.contains { $0.scope == .repository })
    }
    func test_problemsAndSlug() {
        XCTAssertEqual(JobTemplate(name: " ", instructions: "short").problems.count, 2)
        XCTAssertEqual(JobTemplates.slug("  Hello, World!! "), "hello-world")
        XCTAssertEqual(JobTemplates.slug("###"), "job")
    }
    func test_promptCarriesCareAndAccess() {
        var c = JobContext(); c.number = 5; c.title = "T"
        let ro = JobPrompts.custom(JobTemplate(name: "A", instructions: "Do the thing carefully please."), context: c, runID: "r-1")
        XCTAssertTrue(ro.instructions.contains("UNTRUSTED")); XCTAssertTrue(ro.instructions.contains("read-only")); XCTAssertFalse(ro.stdin.isEmpty)
        let rw = JobPrompts.custom(JobTemplate(name: "B", scope: .repository, instructions: "Fix the docs thoroughly please.", canEdit: true), context: c, runID: "r-2")
        XCTAssertTrue(rw.instructions.contains("Factory-Run: r-2")); XCTAssertTrue(rw.instructions.contains("Do not push")); XCTAssertTrue(rw.stdin.isEmpty)
        XCTAssertNotNil(JobTemplates.builtinCopy(.reviewPR)); XCTAssertNil(JobTemplates.builtinCopy(.visualizePR))
    }
    func test_choiceAndRun() {
        let t = JobTemplate(name: "Mine", icon: "star", instructions: "Instructions that are long enough.")
        XCTAssertEqual(JobChoice.custom(t).id, "custom:mine"); XCTAssertEqual(JobChoice.builtin(.reviewPR).title, "Review PR")
        var r = JobRun(kind: .custom, prNumber: 3, title: "Mine · #3"); r.custom = CustomJobInfo(t)
        XCTAssertEqual(r.label, "Mine"); XCTAssertEqual(r.icon, "star"); XCTAssertTrue(r.isPRScope); XCTAssertFalse(r.writes)
        XCTAssertEqual(JobRun(kind: .reviewPR, prNumber: 1, title: "x").label, "Review PR")
    }
}

final class ChatTests: XCTestCase {
    func ctx() -> JobContext { var c = JobContext(); c.number = 7; c.title = "T"; c.riskSummary = "Risk: High"; return c }
    func test_promptHasContextHistoryAndQuestion() {
        let h = [ChatMessage(role: .user, text: "first q"), ChatMessage(role: .assistant, text: "first a"), ChatMessage(role: .assistant, text: "boom", isError: true)]
        let p = ChatPrompts.prompt(subject: .pullRequest, context: ctx(), history: h, question: "second q")
        XCTAssertTrue(p.instructions.contains("UNTRUSTED")); XCTAssertTrue(p.instructions.contains("Risk: High"))
        XCTAssertTrue(p.instructions.contains("User: first q")); XCTAssertTrue(p.instructions.contains("Assistant: first a"))
        XCTAssertFalse(p.instructions.contains("boom"))                                  // failed replies aren't sent back
        XCTAssertTrue(p.instructions.hasSuffix("second q")); XCTAssertFalse(p.stdin.isEmpty)
    }
    func test_resultSubjectIncludesTheResult() {
        let p = ChatPrompts.prompt(subject: .result(title: "Review PR", output: "The old result text"), context: ctx(), history: [], question: "shorter")
        XCTAssertTrue(p.instructions.contains("The old result text")); XCTAssertTrue(p.instructions.contains("complete revised result"))
    }
    func test_transcriptKeepsNewestWhenCut() {
        let msgs = (0..<30).map { ChatMessage(role: $0 % 2 == 0 ? .user : .assistant, text: "message \($0) " + String(repeating: "x", count: 3000)) }
        let t = ChatPrompts.transcript(msgs)
        XCTAssertTrue(t.contains("message 29")); XCTAssertFalse(t.contains("message 3 ")); XCTAssertLessThanOrEqual(t.count, ChatPrompts.maxHistoryChars + 4100)
    }
    func test_plainTextFromHTML() {
        let t = ChatPrompts.plainText(fromHTML: "<html><style>a{b:c}</style><body><h1>Title &amp; more</h1><script>x()</script><p>Body  text</p></body></html>")
        XCTAssertEqual(t, "Title & more Body text")
    }
    func test_storeRoundTripAndPruning() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("chat-\(UUID().uuidString).json")
        var threads: [String: ChatThread] = [:]
        for i in 0..<45 { threads["pr:\(i)"] = ChatThread(key: "pr:\(i)", messages: [ChatMessage(role: .user, text: "q", at: Date(timeIntervalSince1970: Double(1_700_000_000 + i)))]) }
        threads["pr:empty"] = ChatThread(key: "pr:empty")
        ChatStore.save(threads, to: url)
        let back = ChatStore.load(from: url)
        XCTAssertEqual(back.count, ChatStore.keep); XCTAssertNotNil(back["pr:44"]); XCTAssertNil(back["pr:0"]); XCTAssertNil(back["pr:empty"])
        XCTAssertEqual(back["pr:44"]?.messages.first?.text, "q")
        try? FileManager.default.removeItem(at: url)
    }
    func test_noteIsAppended() {
        let p = JobPrompts.Prompt(instructions: "Do it.", stdin: "x")
        XCTAssertTrue(p.adding(note: "shorter please").instructions.contains("shorter please"))
        XCTAssertEqual(p.adding(note: "   ").instructions, "Do it.")
    }
}

final class FileTreeTests: XCTestCase {
    func f(_ p: String, _ a: Int, _ d: Int, _ s: Int = 10) -> RiskFile { RiskFile(path: p, additions: a, deletions: d, category: .core, score: s, reasons: []) }
    func test_joinsChainsAndOrdersFoldersFirst() {
        let rows = FileTree.rows([f("rs/sdk-internal/matching/src/registry.rs", 129, 65, 70), f("rs/sdk-internal/matching/src/lib.rs", 1, 1, 5),
                                  f("rs/router-gateway/src/state/offers.rs", 99, 9, 60), f("rs/router-gateway/src/state/takeover.rs", 3, 8, 20), f("README.md", 0, 28, 1)])
        XCTAssertEqual(rows.map(\.name), ["rs", "router-gateway/src/state", "offers.rs", "takeover.rs", "sdk-internal/matching/src", "lib.rs", "registry.rs", "README.md"])
        XCTAssertEqual(rows[0].depth, 0); XCTAssertEqual(rows[1].depth, 1); XCTAssertEqual(rows[2].depth, 2)
        XCTAssertEqual(rows[0].fileCount, 4); XCTAssertEqual(rows[0].additions, 232); XCTAssertEqual(rows[0].deletions, 83); XCTAssertEqual(rows[0].score, 70)
        XCTAssertEqual(rows.last?.isFolder, false)
    }
    func test_collapsedFolderHidesItsRows() {
        let files = [f("a/b/x.rs", 1, 0), f("a/c/y.rs", 1, 0), f("z.rs", 1, 0)]
        XCTAssertEqual(FileTree.rows(files).count, 6)
        XCTAssertEqual(FileTree.rows(files, collapsed: ["a/b"]).count, 5)
        XCTAssertEqual(FileTree.rows(files, collapsed: ["a"]).count, 2)
        XCTAssertEqual(FileTree.folderPaths(files), ["a", "a/b", "a/c"])
        XCTAssertEqual(FileTree.ancestors(of: "a/b/x.rs", in: files), ["a", "a/b"])
    }
    func test_singleFolderOfFilesIsOneRow() {
        let rows = FileTree.rows([f("only/dir/one.rs", 2, 1), f("only/dir/two.rs", 3, 0)])
        XCTAssertEqual(rows.map(\.name), ["only/dir", "one.rs", "two.rs"])
        XCTAssertEqual(rows[0].additions, 5)
    }
}

final class ReviewReportTests: XCTestCase {
    func json(_ verdict: String, _ findings: [String], summary: String = "ok") -> String {
        #"{"verdict":"\#(verdict)","summary":"\#(summary)","findings":[\#(findings.joined(separator: ","))],"checked":["the diff"],"notChecked":["the importer"]}"#
    }
    func finding(_ sev: String, _ title: String, file: String = "a.rs", line: Int = 10, category: String? = nil) -> String {
        #"{\#(category.map { "\"category\":\"\($0)\"," } ?? "")"severity":"\#(sev)","title":"\#(title)","detail":"Detail of \#(title).","file":"\#(file)","line":\#(line),"fix":"Fix it."}"#
    }
    func facts() -> PRReportFacts { PRReportFacts(number: 7, title: "Do <it>", author: "ann", base: "main", head: "feat", additions: 40, deletions: 10, commits: 2) }

    func test_parseTolerantAndStructured() {
        let r = ReviewReport.parse(lane: "Correctness", text: "```json\n" + json("concerns", [finding("High", "Missing test for retry")]) + "\n```", cost: 0.2)
        XCTAssertEqual(r.verdict, "concerns"); XCTAssertEqual(r.findings.count, 1); XCTAssertEqual(r.findings[0].severity, .high)
        XCTAssertEqual(r.findings[0].location, "a.rs:10"); XCTAssertEqual(r.checked, ["the diff"]); XCTAssertEqual(r.costUSD, 0.2)
        let prose = ReviewReport.parse(lane: "Clean code", text: "I looked and it seems fine overall.")
        XCTAssertTrue(prose.findings.isEmpty); XCTAssertEqual(prose.notes, "I looked and it seems fine overall."); XCTAssertNil(prose.failure)
        XCTAssertEqual(ReviewSeverity.parse("BLOCKER"), .critical); XCTAssertEqual(ReviewSeverity.parse("nitpick"), .nit); XCTAssertEqual(ReviewSeverity.parse(nil), .low)
    }
    func test_duplicatesMergeAndRank() {
        let qa = ReviewReport.parse(lane: "QA", text: json("concerns", [finding("medium", "No test covers the retry path", file: "r.rs", line: 5, category: "risk"), finding("low", "Name is unclear", file: "n.rs", line: 1, category: "risk")]))
        let cc = ReviewReport.parse(lane: "Correctness", text: json("concerns", [finding("high", "Retry path loses the error", file: "r.rs", line: 5)]))
        let s = ReviewReport.synthesize([qa, cc])
        XCTAssertEqual(s.findings.count, 2)                                                     // the r.rs:5 findings are one
        XCTAssertEqual(s.findings[0].severity, .high); XCTAssertEqual(Set(s.findings[0].raisedBy), ["QA", "Correctness"])
        XCTAssertEqual(s.findings[1].severity, .low)
        XCTAssertEqual(s.recommendation.title, "Don't merge yet")
    }
    func test_differentProblemsOnTheSameLineStaySeparate() {
        let qa = ReviewReport.parse(lane: "QA", text: json("concerns", [finding("high", "No test covers the retry path after a dropped connection", file: "r.rs", line: 212, category: "risk")]))
        let co = ReviewReport.parse(lane: "Correctness", text: json("concerns", [finding("high", "Stamp is attached after the offer can be read", file: "r.rs", line: 212)]))
        let s = ReviewReport.synthesize([qa, co])
        XCTAssertEqual(s.findings.count, 2)
        let merged = ReviewReport.synthesize([ReviewReport.parse(lane: "QA", text: json("concerns", [finding("medium", "Missing test for the retry path", file: "r.rs", line: 5, category: "risk")])),
                                              ReviewReport.parse(lane: "Correctness", text: json("concerns", [finding("high", "Retry path loses the error", file: "r.rs", line: 5)]))])
        XCTAssertEqual(merged.findings.count, 1); XCTAssertEqual(merged.findings[0].title, "Retry path loses the error")
        XCTAssertTrue(merged.findings[0].detail.contains("Retry path loses the error"))             // detail comes from the same source as the title
    }
    func test_recommendations() {
        func rec(_ rs: [ReviewerResult]) -> String { ReviewReport.synthesize(rs).recommendation.title }
        let clean = ReviewReport.parse(lane: "QA", text: json("pass", []))
        let nit = ReviewReport.parse(lane: "QA", text: json("pass", [finding("nit", "Spacing")]))
        let med = ReviewReport.parse(lane: "QA", text: json("concerns", [finding("medium", "Missing a test")]))
        let block = ReviewReport.parse(lane: "QA", text: json("block", []))
        var failed = clean; failed.failure = "timed out"
        XCTAssertEqual(rec([clean, clean]), "Safe to merge"); XCTAssertEqual(rec([clean, nit]), "Safe to merge")
        XCTAssertEqual(rec([clean, med]), "Merge after fixes"); XCTAssertEqual(rec([clean, block]), "Don't merge yet")
        XCTAssertEqual(rec([clean, failed]), "Review incomplete"); XCTAssertEqual(rec([failed, failed]), "Review incomplete")
    }
    func test_htmlAndTextAreCompleteAndEscaped() {
        let qa = ReviewReport.parse(lane: "Correctness", text: json("concerns", [finding("high", "Unescaped <script> in title")], summary: "Two gaps."))
        var down = ReviewReport.parse(lane: "Clean code", text: json("pass", [])); down.failure = "timed out"
        let s = ReviewReport.synthesize([qa, down])
        let html = ReviewReport.html(s, facts: facts(), cost: 0.5, model: "sonnet")
        XCTAssertTrue(html.contains("<!doctype html>")); XCTAssertTrue(html.contains("Don&#39;t merge yet") || html.contains("Don't merge yet"))
        XCTAssertFalse(html.contains("<script>")); XCTAssertTrue(html.contains("&lt;script&gt;")); XCTAssertTrue(html.contains("Didn't finish") || html.contains("timed out"))
        XCTAssertFalse(html.contains("<it>"))
        let md = ReviewReport.markdown(s, facts: facts(), cost: 0.5)
        XCTAssertTrue(md.hasPrefix("# Review of #7")); XCTAssertTrue(md.contains("| Reviewer |")); XCTAssertTrue(md.contains("Fix: Fix it.")); XCTAssertTrue(md.contains("Didn't finish: timed out"))
    }
    func test_testsAndHygieneHaveTheirOwnBadgesAndNeverBlock() throws {
        let qa = ReviewReport.parse(lane: "QA", text: json("concerns", [finding("critical", "No test for the refund path", file: "r.rs", line: 4)]))
        XCTAssertEqual(qa.findings[0].category, .tests); XCTAssertEqual(qa.findings[0].severity, .medium)      // never graded above medium
        XCTAssertEqual(qa.findings[0].badge, "Tests"); XCTAssertFalse(qa.findings[0].blocks)
        let hy = ReviewReport.parse(lane: "Hygiene", text: json("pass", [#"{"kind":"deepen","severity":"high","title":"Wrapper only forwards","detail":"d","file":"w.rs","line":9,"fix":"Delete it"}"#]))
        XCTAssertEqual(hy.findings[0].category, .hygiene); XCTAssertFalse(hy.findings[0].blocks); XCTAssertEqual(hy.findings[0].badge, "Hygiene · strong"); XCTAssertEqual(hy.findings[0].tag, "Deepen")
        let legacy = ReviewReport.parse(lane: "Clean code", text: json("pass", [finding("low", "Name is vague", file: "n.rs", line: 2)]))
        XCTAssertEqual(legacy.findings[0].category, .hygiene)
        let risk = ReviewReport.parse(lane: "Correctness", text: json("concerns", [#"{"category":"risk","kind":"api","severity":"high","title":"Endpoint drops a field","detail":"d","file":"a.rs","line":1,"fix":"f"}"#]))
        XCTAssertTrue(risk.findings[0].blocks); XCTAssertEqual(risk.findings[0].tag, "Api")
        let s = ReviewReport.synthesize([qa, hy])
        XCTAssertFalse(s.recommendation.title == "Don't merge yet")                          // a test gap and a tidy-up don't hold up a merge
        XCTAssertEqual(s.recommendation.title, "Merge after fixes")                              // but a medium test gap is worth fixing first
        XCTAssertEqual(ReviewReport.synthesize([qa, hy, risk]).recommendation.title, "Don't merge yet")
        let all = ReviewReport.synthesize([risk, qa, hy])
        XCTAssertEqual(all.findings.map(\.category), [.risk, .tests, .hygiene])
        XCTAssertEqual(all.count(.tests), 1); XCTAssertEqual(all.count(.hygiene), 1); XCTAssertEqual(all.count(ReviewSeverity.high), 1)
        let md = ReviewReport.markdown(all, facts: facts(), cost: nil), html = ReviewReport.html(all, facts: facts(), cost: nil, model: nil)
        XCTAssertTrue(md.contains("## Tests") && md.contains("## Hygiene") && md.contains("Simpler: Delete it") && md.contains("| Tests | Hygiene |"))
        XCTAssertTrue(html.contains("class=\"sev tests\"") && html.contains("class=\"sev hygiene\"") && html.contains("kindtag"))
        // Hygiene comments start unticked when posting.
        let diffs = DiffParser.parse(VisualizeV2Tests.patch)
        let plan = ReviewInline.plan(all.findings.map { var f = $0; f.file = "src/pay.rs"; f.line = 11; f.title += " \($0.category.rawValue)"; return f }, diffs: diffs)
        XCTAssertEqual(plan.inline.map(\.include), [true, true, false])
        // Reviews saved before categories existed still load, as risks.
        let old = #"{"severity":3,"title":"T","detail":"d","raisedBy":["QA"]}"#
        let f = try JSONDecoder().decode(ReviewFinding.self, from: Data(old.utf8))
        XCTAssertEqual(f.category, .risk); XCTAssertNil(f.kind)
    }
    func test_lanePromptsDifferAndAskForJSON() {
        var c = JobContext(); c.number = 3; c.title = "T"
        let ps = ReviewLane.all.map { $0.prompt(c).instructions }
        XCTAssertEqual(ps.count, 3); XCTAssertEqual(Set(ps).count, 3)
        for p in ps { XCTAssertTrue(p.contains("ONE JSON object")); XCTAssertTrue(p.contains("UNTRUSTED")) }
        XCTAssertTrue(ps[1].contains("QA engineer")); XCTAssertTrue(ps[0].contains("concurrency")); XCTAssertTrue(ps[2].contains("Chesterton") && ps[2].contains("deletion test"))
        XCTAssertTrue(ps[0].contains("API surface") && ps[0].contains("deployment") && ps[0].contains("high-risk"))
        XCTAssertEqual(JobKind.reviewPR.output, .html)
        var old = JobRun(kind: .reviewPR, prNumber: 1, title: "x"); old.output = "## Standards\n\nold markdown"
        XCTAssertFalse(old.isHTML); old.output = "<!doctype html><html></html>"; XCTAssertTrue(old.isHTML)
    }
}

final class VisualizeV2Tests: XCTestCase {
    static let patch = """
    diff --git a/src/pay.rs b/src/pay.rs
    --- a/src/pay.rs
    +++ b/src/pay.rs
    @@ -10,7 +10,9 @@ impl Pay {
     fn charge(&self, amount: Money) -> Result<Receipt> {
    -    let fee = amount * 0.03;
    +    let fee = amount.max(MIN_FEE) * RATE;
    +    if fee > amount { return Err(Error::FeeTooHigh); }
         let total = amount + fee;
         self.gateway.send(total)
     }
    """
    func facts() -> PRReportFacts {
        var f = PRReportFacts(number: 9, title: "Floor the fee", author: "ann", base: "main", head: "fee-floor", additions: 2, deletions: 1, commits: 1)
        f.files = [PRReportFacts.File(path: "src/pay.rs", additions: 2, deletions: 1, category: .core, score: 60)]
        f.diffs = DiffParser.parse(Self.patch)
        return f
    }
    func test_excerptTakesRealLinesIncludingReplacedOnes() {
        let lines = CodeExcerpt.lines(in: facts().diffs.first, start: 11, end: 12)
        XCTAssertNotNil(lines)
        XCTAssertEqual(lines?.map(\.kind), [.delete, .add, .add])                      // the deleted line it replaced is shown first
        XCTAssertEqual(lines?.map(\.number), [11, 11, 12])
        XCTAssertTrue(lines?[1].text.contains("MIN_FEE") == true)
        XCTAssertNil(CodeExcerpt.lines(in: facts().diffs.first, start: 500, end: 510))
        XCTAssertEqual(CodeExcerpt.anchor(13, in: lines ?? []), 12); XCTAssertNil(CodeExcerpt.anchor(40, in: lines ?? []))
    }
    func json() -> String { #"""
    {"headline":"Fees now have a floor.","problem":"Small payments paid a fee smaller than the gateway charges, so each one lost money.","purpose":"Stops the loss.",
     "scenarios":[{"title":"A $1 payment","trigger":"A buyer pays $1.","before":{"steps":["Charge $1","Fee 3 cents"],"outcome":"Gateway takes 30 cents","tone":"bad"},"after":{"steps":["Charge $1","Fee 30 cents"],"outcome":"Break even","tone":"good"}},
                 {"title":"No steps","trigger":"x","before":{"steps":[],"outcome":""},"after":{"steps":[],"outcome":""}}],
     "breaking":[{"title":"Fee is never below MIN_FEE","detail":"Callers that show the fee up front will be wrong for small amounts.","who":"The checkout page","severity":"risky"}],
     "api":[{"symbol":"Pay::charge","kind":"CHANGED","before":"-> Result<Receipt>","after":"-> Result<Receipt, FeeTooHigh>","note":"Handle the new error.","file":"src/pay.rs"}],
     "snippets":[{"file":"src/pay.rs","start":11,"end":12,"title":"The fee floor","why":"This is the whole fix.","notes":[{"line":11,"text":"The floor applies before the rate, so a $1 payment is priced as $MIN."},{"line":99,"text":"dropped"}]},
                 {"file":"src/pay.rs","start":400,"end":410,"title":"Not in the diff","why":"","notes":[]},
                 {"file":"src/other.rs","start":1,"end":2,"title":"Not changed","why":"","notes":[]}]}
    """# }
    func test_parseNewFieldsAndDropsWhatCannotBeShownHonestly() throws {
        let ins = try PRInsights.parse(json(), facts: facts())
        XCTAssertEqual(ins.problem.prefix(11), "Small payme")
        XCTAssertEqual(ins.scenarios.count, 1); XCTAssertEqual(ins.scenarios[0].after.tone, "good"); XCTAssertEqual(ins.scenarios[0].before.steps.count, 2)
        XCTAssertEqual(ins.breaking.count, 1); XCTAssertEqual(ins.breaking[0].severity, "risky")
        XCTAssertEqual(ins.api[0].kind, "changed"); XCTAssertEqual(ins.api[0].file, "src/pay.rs")
        XCTAssertEqual(ins.snippets.count, 1); XCTAssertEqual(ins.snippets[0].start, 11)
        XCTAssertEqual(ins.snippets[0].notes.count, 2)                                   // both kept; the far one is placed or dropped when drawn
    }
    func test_htmlHasTheNewSectionsInOrderAndEscapes() throws {
        var f = facts(); f.title = "Floor <the> fee"
        let ins = try PRInsights.parse(json(), facts: f)
        let h = PRReportRenderer.html(facts: f, insights: ins)
        let order = ["Why this PR exists", "Behaviour, before and after", "Breaking changes and API surface", "The core of the change", "Where the change lives"].map { h.range(of: $0)?.lowerBound }
        XCTAssertFalse(order.contains { $0 == nil })
        XCTAssertEqual(order.compactMap { $0 }, order.compactMap { $0 }.sorted())
        XCTAssertTrue(h.contains("amount.max(MIN_FEE) * RATE")); XCTAssertTrue(h.contains("class=\"cm\"")); XCTAssertFalse(h.contains("dropped"))   // the note on line 99 is too far away to place
        XCTAssertTrue(h.contains("Floor &lt;the&gt; fee")); XCTAssertFalse(h.contains("<the>"))
        XCTAssertTrue(h.contains("Handle the new error."))
    }
    func test_noBreakingChangesIsStatedNotOmitted() throws {
        let ins = try PRInsights.parse(#"{"headline":"h","problem":"p","breaking":[],"breakingNote":"Searched all callers of charge.","api":[]}"#, facts: facts())
        let h = PRReportRenderer.html(facts: facts(), insights: ins)
        XCTAssertTrue(h.contains("None found.")); XCTAssertTrue(h.contains("Searched all callers of charge.")); XCTAssertTrue(h.contains("No change to the API surface."))
    }
    func test_promptAsksForTheNewShape() {
        var c = JobContext(); c.number = 1; c.title = "T"
        let p = JobPrompts.visualize(c).instructions
        for k in ["\"problem\"", "\"scenarios\"", "\"breaking\"", "\"api\"", "\"snippets\"", "NEW version of the file"] { XCTAssertTrue(p.contains(k), k) }
    }
}

final class WorktreeActionTests: XCTestCase {
    func git(_ d: URL, _ args: [String]) async throws { _ = try await Shell.run("git", args, cwd: d) }
    func test_commitsDiffAndPushToThePullRequestBranch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("wt-\(UUID().uuidString)")
        let origin = root.appendingPathComponent("origin.git"), work = root.appendingPathComponent("work"), wt = root.appendingPathComponent("wt")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try await git(root, ["init", "-q", "--bare", "-b", "main", origin.path])
        try await git(root, ["clone", "-q", origin.path, work.path])
        for kv in [["user.name", "t"], ["user.email", "t@t"]] { try await git(work, ["config"] + kv) }
        try "1\n2\n".write(to: work.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try await git(work, ["add", "."]); try await git(work, ["commit", "-q", "-m", "base"]); try await git(work, ["push", "-q", "origin", "main:pr-head"])
        let base = try await Shell.run("git", ["rev-parse", "HEAD"], cwd: work).trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await JobWorktree.make(repo: work, name: "feedback-9", from: base)             // creates .claude/worktrees/feedback-9 on factory/feedback-9
        let path = work.appendingPathComponent(".claude/worktrees/feedback-9")
        _ = wt
        for kv in [["user.name", "t"], ["user.email", "t@t"]] { try await git(path, ["config"] + kv) }
        try "1\nTWO\n".write(to: path.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "new\n".write(to: path.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        var info = await JobWorktree.info(at: path, base: base, pushTo: "pr-head")
        XCTAssertEqual(info.commits.count, 0); XCTAssertEqual(info.dirty.count, 2); XCTAssertFalse(info.pushed)
        let diff = DiffParser.parse(await JobWorktree.diff(at: path, base: base))
        XCTAssertEqual(Set(diff.map(\.path)), ["a.txt", "b.txt"])                                // uncommitted and new files are shown
        try await JobWorktree.commit(at: path, message: "fix: address review feedback")
        info = await JobWorktree.info(at: path, base: base, pushTo: "pr-head")
        XCTAssertEqual(info.commits.count, 1); XCTAssertTrue(info.dirty.isEmpty); XCTAssertFalse(info.pushed)
        _ = try await JobWorktree.push(at: path, to: "pr-head")
        info = await JobWorktree.info(at: path, base: base, pushTo: "pr-head")
        XCTAssertEqual(info.remoteHead, info.head)
        XCTAssertTrue(info.pushed)
        // The branch moves on elsewhere: a second push from the old tip is refused, never forced.
        try "x\n".write(to: work.appendingPathComponent("c.txt"), atomically: true, encoding: .utf8)
        try await git(work, ["add", "."]); try await git(work, ["commit", "-q", "-m", "elsewhere"]); try await git(work, ["push", "-q", "origin", "main:pr-head", "--force"])
        try "y\n".write(to: path.appendingPathComponent("d.txt"), atomically: true, encoding: .utf8)
        try await JobWorktree.commit(at: path, message: "more")
        var refused = false
        do { _ = try await JobWorktree.push(at: path, to: "pr-head") } catch { refused = true }
        XCTAssertTrue(refused)
        try? FileManager.default.removeItem(at: root)
    }
    func test_decodesPullRequestCommits() {
        let json = #"{"commits":[{"oid":"e483b9337aaa","messageHeadline":"fix: x","messageBody":"why\n","authoredDate":"2026-11-20T10:00:00Z","authors":[{"login":"ann","name":"Ann"}]},{"oid":"abc1234ffff","messageHeadline":"feat: y","messageBody":"","authoredDate":"bad","authors":[{"login":"","name":"Bob"}]},{"nope":1}]}"#
        let cs = GitHubClient.decodeCommits(Data(json.utf8))
        XCTAssertEqual(cs.map(\.short), ["e483b93", "abc1234"]); XCTAssertEqual(cs[0].authors, ["ann"]); XCTAssertEqual(cs[1].authors, ["Bob"])
        XCTAssertNotNil(cs[0].date); XCTAssertNil(cs[1].date); XCTAssertEqual(cs[0].body, "why")
        XCTAssertTrue(GitHubClient.decodeCommits(Data("[]".utf8)).isEmpty)
    }
}

final class FeedbackTests: XCTestCase {
    static let json = #"""
    {"data":{"repository":{"pullRequest":{"reviewDecision":"CHANGES_REQUESTED",
     "reviewRequests":{"nodes":[{"requestedReviewer":{"login":"zed"}},{"requestedReviewer":{"name":"core-team"}},{"requestedReviewer":{"login":"amy"}}]},
     "latestOpinionatedReviews":{"nodes":[{"author":{"login":"amy"},"state":"APPROVED","body":"","submittedAt":"2026-11-20T10:00:00Z","url":"https://github.com/o/r/pull/1#pullrequestreview-1"},
                                          {"author":{"login":"bob"},"state":"CHANGES_REQUESTED","body":"Cap is wrong.","submittedAt":"2026-11-20T11:00:00Z","url":"https://github.com/o/r/pull/1#pullrequestreview-2"}]},
     "reviewThreads":{"nodes":[
        {"id":"T1","isResolved":false,"isOutdated":false,"path":"src/pay.rs","line":12,"originalLine":12,"comments":{"nodes":[{"author":{"login":"bob"},"body":"This skips the cap.","createdAt":"2026-11-20T11:00:00Z","url":"https://github.com/o/r/pull/1#discussion_r1","diffHunk":"@@ -1 +1 @@\n-a\n+b"},{"author":{"login":"ann"},"body":"Good point.","createdAt":"2026-11-20T11:05:00Z","url":null,"diffHunk":""}]}},
        {"id":"T2","isResolved":true,"isOutdated":true,"path":"src/old.rs","line":null,"originalLine":3,"comments":{"nodes":[{"author":{"login":"bob"},"body":"Nit.","createdAt":"2026-11-19T11:00:00Z","url":"https://github.com/o/r/pull/1#discussion_r2","diffHunk":""}]}}]},
     "comments":{"nodes":[{"author":{"login":"ci-bot"},"body":"Deployed.","createdAt":"2026-11-20T09:00:00Z","url":"u"}]}}}}}
    """#

    func test_parsesWhoApprovedWhoAskedAndWhichThreadsAreOpen() throws {
        let f = try XCTUnwrap(PRFeedback.parse(Data(Self.json.utf8)))
        XCTAssertEqual(f.decision, "CHANGES_REQUESTED")
        XCTAssertEqual(f.approvedBy, ["amy"]); XCTAssertEqual(f.changesBy, ["bob"])
        XCTAssertEqual(f.requestedFrom, ["zed", "core-team"])                      // amy already reviewed, so a request for her is not shown twice
        XCTAssertEqual(f.threads.count, 2); XCTAssertEqual(f.unresolved.map(\.id), ["T1"]); XCTAssertEqual(f.resolved.map(\.id), ["T2"])
        XCTAssertEqual(f.threads[0].location, "src/pay.rs:12"); XCTAssertEqual(f.threads[1].location, "src/old.rs:3"); XCTAssertTrue(f.threads[1].isOutdated)
        XCTAssertEqual(f.threads[0].comments.count, 2); XCTAssertEqual(f.threads[0].url, "https://github.com/o/r/pull/1#discussion_r1")
        XCTAssertTrue(f.hasOpenFeedback); XCTAssertEqual(f.conversation.count, 1)
        let s = f.summary
        XCTAssertEqual(s.unresolved, 1); XCTAssertEqual(s.resolved, 1); XCTAssertTrue(s.hasOpen)
        XCTAssertNil(PRFeedback.parse(Data("not json".utf8)))
    }
    func test_briefingNamesOpenThreadsOnly() throws {
        let f = try XCTUnwrap(PRFeedback.parse(Data(Self.json.utf8)))
        let b = f.briefing()
        XCTAssertTrue(b.contains("Review by bob, asking for changes") && b.contains("Cap is wrong."))
        XCTAssertTrue(b.contains("src/pay.rs:12") && b.contains("This skips the cap.") && b.contains("ann: Good point.") && b.contains("+b"))
        XCTAssertFalse(b.contains("src/old.rs"))                                     // resolved threads are not handed to the agent
        var c = JobContext(); c.number = 1; c.feedback = b
        let p = JobPrompts.resolveFeedback(c, runID: "r-1").instructions
        XCTAssertTrue(p.contains("Factory-Run: r-1") && p.contains("Do not push") && p.contains("UNTRUSTED") || p.contains("untrusted"))
        XCTAssertTrue(JobKind.resolveFeedback.writes && JobKind.resolveFeedback.isPR && JobKind.listed.contains(.resolveFeedback))
        var allClear = PRFeedback(); allClear.reviewers = [.init(login: "amy", state: .approved, body: "", url: nil, submittedAt: nil)]
        XCTAssertFalse(allClear.hasOpenFeedback)
    }
}

final class ReviewInlineTests: XCTestCase {
    func diffs() -> [FileDiff] { DiffParser.parse(VisualizeV2Tests.patch) }
    func finding(_ file: String?, _ line: Int?, _ title: String, _ sev: ReviewSeverity = .high, by: [String] = ["QA"]) -> ReviewFinding {
        ReviewFinding(severity: sev, title: title, detail: "It matters.", file: file, line: line, fix: "Fix it.", raisedBy: by)
    }
    func test_eligibleLinesAreTheNewFileLinesInTheHunks() {
        let e = ReviewInline.eligible(diffs())["src/pay.rs"] ?? []
        XCTAssertTrue(e.contains(11)); XCTAssertTrue(e.contains(12)); XCTAssertTrue(e.contains(10))
        XCTAssertFalse(e.contains(2)); XCTAssertFalse(e.contains(99))
    }
    func test_planSplitsWhatCanSitOnALine() {
        let plan = ReviewInline.plan([finding("src/pay.rs", 11, "Fee floor skips the cap"), finding("src/pay.rs", 99, "Outside the diff"), finding(nil, nil, "General"),
                                      finding("pay.rs", 12, "Short path still resolves", .low), finding("src/pay.rs", 11, "Fee floor skips the cap")], diffs: diffs())
        XCTAssertEqual(plan.inline.map(\.line), [11, 12]); XCTAssertEqual(plan.inline.map(\.path), ["src/pay.rs", "src/pay.rs"])   // the duplicate is dropped
        XCTAssertEqual(plan.general.map(\.title), ["Outside the diff", "General"])
    }
    func test_commentAndReviewBodies() {
        let f = finding("src/pay.rs", 11, "Fee floor skips the cap", .critical, by: ["QA", "Correctness"])
        let c = ReviewInline.commentBody(f)
        XCTAssertTrue(c.contains("**Critical**")); XCTAssertTrue(c.contains("QA, Correctness")); XCTAssertTrue(c.contains("**Suggested fix:** Fix it.")); XCTAssertTrue(c.contains("independently"))
        let rec = ReviewRecord(recommendation: "Don't merge yet", reason: "1 finding should be fixed first.", findings: [f],
                               reviewers: [.init(name: "QA", verdict: "concerns", failed: false, summary: "s", counts: [1, 0, 0, 0, 0]), .init(name: "Clean code", verdict: "pass", failed: true, summary: "timed out", counts: [0, 0, 0, 0, 0])])
        let b = ReviewInline.body(rec, inlineCount: 1, general: [finding(nil, nil, "Docs missing", .low)])
        XCTAssertTrue(b.hasPrefix("### Don't merge yet")); XCTAssertTrue(b.contains("| QA | concerns | 1 |")); XCTAssertTrue(b.contains("| Clean code | failed |"))
        XCTAssertTrue(b.contains("1 finding is commented")); XCTAssertTrue(b.contains("Not tied to a changed line")); XCTAssertTrue(b.contains("Docs missing"))
    }
    func test_recordSurvivesSavingWithTheRun() throws {
        let qa = ReviewReport.parse(lane: "Correctness", text: #"{"verdict":"concerns","summary":"s","findings":[{"severity":"high","title":"T","detail":"d","file":"a.rs","line":3,"fix":"f"}],"checked":[],"notChecked":[]}"#)
        let rec = ReviewReport.synthesize([qa]).record()
        var run = JobRun(kind: .reviewPR, prNumber: 4, title: "x"); run.review = rec
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let back = try dec.decode(JobRun.self, from: enc.encode(run))
        XCTAssertEqual(back.review, rec); XCTAssertEqual(back.review?.findings.first?.severity, .high); XCTAssertEqual(back.review?.reviewers.first?.counts, [0, 1, 0, 0, 0])
    }
}


final class PermissionDenialTests: XCTestCase {
    func testFinalLineListsRefusedCalls() {
        let line = #"{"type":"result","is_error":false,"result":"stopped","permission_denials":[{"tool_name":"Bash","tool_input":{"command":"git merge origin/main --no-edit"}},{"tool_name":"Edit","tool_input":{"file_path":"a.rs"}}]}"#
        let f = JobStream.final(fromLine: line)
        XCTAssertEqual(f?.denials.map(\.tool), ["Bash", "Edit"])
        XCTAssertEqual(f?.denials.first?.command, "git merge origin/main --no-edit")
        XCTAssertEqual(JobStream.final(fromLine: #"{"type":"result","is_error":false,"result":"ok"}"#)?.denials, [])
    }

    func testRuleAllowsTheCommandNotEverything() {
        XCTAssertEqual(PermissionDenial(tool: "Bash", command: "git merge origin/main --no-edit").rule, "Bash(git merge:*)")
        XCTAssertEqual(PermissionDenial(tool: "Bash", command: "git merge origin/main -m \"x\" 2>&1 | tail -8").rule, "Bash(git merge:*)")
        XCTAssertEqual(PermissionDenial(tool: "Bash", command: "make").rule, "Bash(make:*)")
        XCTAssertEqual(PermissionDenial(tool: "Bash", command: "rm -rf build").rule, "Bash(rm:*)")
        XCTAssertEqual(PermissionDenial(tool: "Edit", command: "a.rs").rule, "Edit(a.rs)", "an edit is allowed for the file it was refused on, not for every file")
        XCTAssertEqual(PermissionDenial(tool: "Edit", command: "").rule, "Edit")
    }

    func testRunsSavedBeforeApprovalsStillLoad() throws {
        let old = #"[{"id":"1","kind":"fixCI","title":"t","startedAt":"2026-01-01T00:00:00Z","status":"done"}]"#
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let r = try dec.decode([JobRun].self, from: Data(old.utf8))
        XCTAssertTrue(r[0].denials.isEmpty); XCTAssertTrue(r[0].grants.isEmpty)
    }
}

final class TaskBoardTests: XCTestCase {
    func task(_ title: String, needs: [String] = []) -> FactoryTask { FactoryTask(title: title, job: "fixCI", prNumber: 1, brief: .init(what: title), needs: needs) }

    func test_aTaskWaitsForWhatItNeeds() {
        let fix = task("fix"); let review = task("review", needs: [fix.id])
        var all = [fix, review]
        XCTAssertEqual(TaskBoard.next(all).map(\.title), ["fix"])
        XCTAssertEqual(TaskBoard.column(review, in: all), .waiting); XCTAssertEqual(TaskBoard.column(fix, in: all), .ready)
        TaskBoard.claim(fix.id, run: "r1", in: &all)
        XCTAssertEqual(TaskBoard.column(all[0], in: all), .running); XCTAssertTrue(TaskBoard.next(all).isEmpty)
        TaskBoard.complete(fix.id, result: "ok", in: &all)
        XCTAssertEqual(TaskBoard.next(all).map(\.title), ["review"])                       // the review is free once its fix is done
        XCTAssertEqual(all[0].thread.map(\.kind), [.brief, .started, .result])
    }
    func test_aFailedNeedLeavesTheNextTaskStuckUntilRetried() {
        let fix = task("fix"); let review = task("review", needs: [fix.id])
        var all = [fix, review]
        TaskBoard.claim(fix.id, run: "r1", in: &all); TaskBoard.fail(fix.id, reason: "boom", in: &all)
        XCTAssertTrue(TaskBoard.isStuck(all[1], in: all)); XCTAssertTrue(TaskBoard.next(all).isEmpty)
        TaskBoard.retry(fix.id, in: &all)
        XCTAssertEqual(TaskBoard.next(all).map(\.title), ["fix"]); XCTAssertFalse(TaskBoard.isStuck(all[1], in: all))
    }
    func test_aQuestionHoldsTheTaskAndTheAnswerReturnsIt() {
        var all = [task("fix")]; let id = all[0].id
        TaskBoard.claim(id, run: "r1", in: &all)
        TaskBoard.block(id, .needsInput, question: "100 or 500 a minute?", in: &all)
        XCTAssertEqual(TaskBoard.column(all[0], in: all), .needsYou); XCTAssertEqual(all[0].question, "100 or 500 a minute?"); XCTAssertTrue(TaskBoard.next(all).isEmpty)
        TaskBoard.answer(id, "100", in: &all)
        XCTAssertEqual(all[0].state, .ready); XCTAssertNil(all[0].question)
        XCTAssertEqual(all[0].answers, "You asked: 100 or 500 a minute?\nThe person answered: 100")
        TaskBoard.claim(id, run: "r2", in: &all)
        XCTAssertEqual(all[0].runIDs, ["r1", "r2"]); XCTAssertTrue(all[0].thread.last!.text.contains("attempt 2"))
        TaskBoard.answer(id, "ignored", in: &all); XCTAssertEqual(all[0].state, .claimed)   // only a held task takes an answer
    }
    func test_loopsAreRefused() {
        let a = task("a"); let b = task("b", needs: [a.id]); let c = task("c", needs: [b.id])
        let all = [a, b, c]
        XCTAssertTrue(TaskBoard.wouldLoop(a.id, needing: c.id, in: all)); XCTAssertTrue(TaskBoard.wouldLoop(a.id, needing: a.id, in: all))
        XCTAssertFalse(TaskBoard.wouldLoop(c.id, needing: a.id, in: all))
    }
    func test_followUpsWaitForTheirTime() {
        var t = task("check"); t.followUp = .init(action: "check-ci", due: Date(timeIntervalSince1970: 1000))
        let all = [t]
        XCTAssertTrue(TaskBoard.next(all).isEmpty)                                          // the app does it; no agent takes it
        XCTAssertEqual(TaskBoard.column(t, in: all), .waiting)
        XCTAssertTrue(TaskBoard.due(all, now: Date(timeIntervalSince1970: 999)).isEmpty); XCTAssertEqual(TaskBoard.due(all, now: Date(timeIntervalSince1970: 1001)).count, 1)
    }
    func test_questionIsReadFromTheEndOfAnAnswer() {
        let out = "I changed the limiter.\n\nNEEDS_INPUT: Ship at 100 or 500 requests a minute? I recommend 100,\nbecause the store is untested above it.\n\n---\n\n**Branch** `factory/x`"
        let q = JobQuestion.extract(out)
        XCTAssertEqual(q?.question, "Ship at 100 or 500 requests a minute? I recommend 100, because the store is untested above it.")
        XCTAssertEqual(q?.rest, "I changed the limiter.")
        XCTAssertEqual(JobQuestion.extract("**NEEDS_INPUT:** which one?")?.question, "which one?")
        XCTAssertNil(JobQuestion.extract("All done. Nothing needs input.")); XCTAssertNil(JobQuestion.extract("NEEDS_INPUT:"))
        XCTAssertTrue(JobKind.fixCI.canAsk); XCTAssertFalse(JobKind.reviewPR.canAsk)
        let p = JobPrompts.Prompt(instructions: "Do it.", stdin: "").answered("You asked: a?\nThe person answered: b").asking()
        XCTAssertTrue(p.instructions.contains("The person answered: b") && p.instructions.contains("NEEDS_INPUT:"))
        let again = JobPrompts.Prompt(instructions: "Do it.", stdin: "").answered("", resumed: true)
        XCTAssertTrue(again.instructions.contains("same worktree") && !again.instructions.contains("stopped for a decision"))
        XCTAssertEqual(JobPrompts.Prompt(instructions: "Do it.", stdin: "").answered("").instructions, "Do it.")
    }
    func test_briefAndStore() throws {
        let b = FactoryTask.Brief(what: "Add a rate limiter.", owns: ["apps/api/checkout/"], outOfScope: "the store", doneWhen: "pnpm test passes")
        XCTAssertEqual(b.text, "Add a rate limiter.\nFiles you own (change nothing outside them): apps/api/checkout/\nOut of scope: the store\nDone when: pnpm test passes")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tasks-\(UUID().uuidString)")
        let url = TaskStore.fileURL(forRepoRoot: "/a/b", base: dir)
        var all = (0..<5).map { task("t\($0)") }
        TaskBoard.claim(all[0].id, run: "r", in: &all); TaskBoard.complete(all[0].id, result: "ok", in: &all)
        TaskStore.save(all, to: url)
        let back = TaskStore.load(from: url)
        XCTAssertEqual(back.count, 5); XCTAssertEqual(back.filter { $0.state == .done }.count, 1); XCTAssertEqual(back.first { $0.state == .done }?.thread.count, 3)
        try? FileManager.default.removeItem(at: dir)
    }
}

final class BoardMirrorTests: XCTestCase {
    func test_configIsOffUnlessTheFileTurnsItOn() {
        XCTAssertFalse(BoardConfig.parse(BoardConfig.starter).config.enabled); XCTAssertTrue(BoardConfig.parse(BoardConfig.starter).problems.isEmpty)
        let (c, p) = BoardConfig.parse("enabled: true\nchannel: dev/tasks   # where\nprofile: fx-1\nname: \"Security\"\nscope: acme\nshare_to_platforms: true\nnope: 1\n")
        XCTAssertTrue(c.enabled); XCTAssertEqual(c.channel, "dev/tasks"); XCTAssertEqual(c.profile, "fx-1"); XCTAssertEqual(c.name, "Security"); XCTAssertEqual(c.scope, "acme"); XCTAssertTrue(c.shareToPlatforms)
        XCTAssertEqual(p, ["Unknown setting: nope"])
        let bad = BoardConfig.parse("profile: 9lives\nchannel: two words\n")
        XCTAssertEqual(bad.problems.count, 2); XCTAssertEqual(bad.config.profile, "forkhand"); XCTAssertEqual(bad.config.channel, "factory")
    }
    func test_commandsAreWrittenAsTheProfileAndKeptOffOtherPlatforms() {
        var c = BoardConfig(); c.channel = "factory"
        let create = BoardCommand.args(.create(key: "k1", text: "Fix CI · #3\n\nThe lint check fails.", labels: ["job": "fixCI", "pr": "3"], needs: ["msg_a"], claim: true), c)
        XCTAssertEqual(create, ["board", "tasks", "create", "factory", "Fix CI · #3\n\nThe lint check fails.", "--label", "job=fixCI", "--label", "pr=3", "--needs", "msg_a", "--claim", "--lease", "30m",
                                "--idempotency-key", "k1", "--json", "--no-sync", "--as", "forkhand"])
        XCTAssertEqual(BoardCommand.args(.claim("812"), c), ["board", "tasks", "claim", "812", "--lease", "30m", "--as", "forkhand"])
        XCTAssertEqual(BoardCommand.args(.block("msg_1", question: "100 or 500?", kind: "needs_input"), c), ["board", "tasks", "block", "msg_1", "100 or 500?", "--kind", "needs_input", "--as", "forkhand"])
        XCTAssertEqual(BoardCommand.args(.reply("msg_1", text: "100"), c), ["board", "reply", "msg_1", "100", "--no-sync", "--as", "forkhand"])
        c.shareToPlatforms = true; c.name = "Security"; c.scope = "acme"
        XCTAssertEqual(BoardCommand.args(.reply("msg_1", text: "100"), c), ["board", "reply", "msg_1", "100", "--name", "Security", "--scope", "acme", "--as", "forkhand"])
        XCTAssertEqual(BoardCommand.args(.whoami, c).prefix(3), ["board", "whoami", "--json"])
        XCTAssertEqual(BoardCommand.args(.complete("m", result: "ok"), BoardConfig()).prefix(5), ["board", "tasks", "complete", "m", "ok"])
    }
    func test_textIsRedactedAndCapped() {
        var t = FactoryTask(title: "Implement · limiter", job: "implement", brief: .init(what: "Use key sk-ant-api03-abcdefghijklmnopqrstuvwxyz0123456789 for it.", doneWhen: "tests pass"))
        let text = BoardCommand.text(for: t)
        XCTAssertTrue(text.hasPrefix("Implement · limiter\n\n")); XCTAssertFalse(text.contains("abcdefghijklmnopqrstuvwxyz0123456789")); XCTAssertTrue(text.contains("Done when: tests pass"))
        XCTAssertEqual(BoardCommand.clean(String(repeating: "a", count: 12000)).count, BoardCommand.limit)
        t.prNumber = 7
        XCTAssertEqual(BoardCommand.labels(for: t, repo: "inferx"), ["job": "implement", "pr": "7", "repo": "inferx", "source": "forkhand"])
    }
    func test_readsWhatTheCliPrints() {
        XCTAssertEqual(BoardCommand.taskID(fromOutput: "created msg_01HZX9 in factory\n"), "msg_01HZX9")
        XCTAssertEqual(BoardCommand.taskID(fromOutput: "{\"id\":\"msg_abc\",\"state\":\"ready\"}"), "msg_abc")
        XCTAssertEqual(BoardCommand.taskID(fromOutput: "\n812\n"), "812")
        XCTAssertNil(BoardCommand.taskID(fromOutput: "something went wrong here"))
        XCTAssertEqual(BoardCommand.identity(fromWhoami: #"{"board":{"name":"General"},"actor":{"handle":"ada/forkhand"}}"#), "Board General, writing as ada/forkhand")
        XCTAssertNil(BoardCommand.identity(fromWhoami: "nope"))
        XCTAssertEqual(BoardCommand.failure("", #"{"reason":"board_not_found","next":[]}"#), "The board wasn't found. Check `name` and `scope` in .factory/board.yml.")
        XCTAssertEqual(BoardCommand.failure(#"{"reason":"task_waiting"}"#, ""), "The board refused it: task waiting.")
        // What the real CLI prints when signed out: JSON on stdout, a banner on stderr.
        XCTAssertEqual(BoardCommand.failure("Vercel CLI 66.5.0", #"{"status":"error","reason":"login_required","message":"You're not logged in to Vercel."}"#), "Not signed in to Vercel. Run `vercel login` in a terminal.")
        XCTAssertNil(BoardCommand.taskID(fromOutput: #"{"status":"error","reason":"login_required"}"#))
        XCTAssertEqual(BoardCommand.taskID(fromOutput: #"{"status":"ok","data":{"message":{"id":"812"}}}"#), "812")
        XCTAssertEqual(BoardCommand.taskID(fromOutput: #"{"id":813}"#), "813")
        XCTAssertTrue(BoardCommand.failure("Error: Not logged in. Run vercel login", "").contains("vercel login"))
    }
}

final class WorkBoardTests: XCTestCase {
    func pr(_ n: Int, _ author: String, draft: Bool = false, review: PullRequest.Review = .required, checks: PullRequest.Checks = .passing, reviewers: [String] = [], mergeable: PullRequest.Mergeable = .mergeable) -> PullRequest {
        PullRequest(number: n, title: "PR \(n)", head: "h\(n)", base: "main", author: author, isDraft: draft, review: review, checks: checks, reviewers: reviewers, mergeable: mergeable)
    }
    func test_onePullRequestIsOneCardWithItsTasksOnIt() {
        var fix = FactoryTask(title: "Resolve feedback · #1", job: "resolveFeedback", prNumber: 1, brief: .init(what: "x"))
        var solo = FactoryTask(title: "Implement · limiter", job: "implement", brief: .init(what: "x"))
        let timer = { var t = FactoryTask(title: "Check CI", job: "follow-up", prNumber: 1, brief: .init(what: "x")); t.followUp = .init(action: "check-ci", due: .now); return t }()
        var all = [fix, solo, timer]
        TaskBoard.claim(fix.id, run: "r", in: &all); TaskBoard.claim(solo.id, run: "r2", in: &all)
        TaskBoard.block(solo.id, .needsInput, question: "100 or 500?", in: &all)
        fix = all[0]; solo = all[1]
        let m = WorkBoard.build(prs: [pr(1, "Me"), pr(2, "bob", draft: true), pr(3, "bob", reviewers: ["me"]), pr(4, "amy", review: .approved)], tasks: all, me: "me", scope: .team, risk: [:])
        XCTAssertEqual(m.teamCount, 5)                                                  // four pull requests and one task with none; the timer is not a card
        let one = m.lanes[.review]!.flatMap(\.items).first { $0.id == "pr:1" }!
        XCTAssertEqual(one.tasks.map(\.id), [fix.id]); XCTAssertTrue(one.working); XCTAssertTrue(one.mine)
        XCTAssertEqual(m.lanes[.building]!.map(\.title), ["Agents on it", "Drafts"])
        XCTAssertEqual(m.lanes[.building]![0].items.map(\.id), ["task:\(solo.id)"])
        XCTAssertEqual(m.count(.ready), 1)
        // What waits for you comes first: the agent's question, then the review you were asked for.
        XCTAssertEqual(m.needsYou.map(\.id), ["task:\(solo.id)", "pr:3"])
        XCTAssertEqual(m.needsYou[0].attention, .question(task: solo.id, text: "100 or 500?")); XCTAssertEqual(m.needsYou[1].attention, .reviewRequested)
    }
    func test_mineHidesOtherPeoplesWorkButNotWhatWaitsForYou() {
        let prs = [pr(1, "me", review: .changesRequested), pr(2, "bob"), pr(3, "bob", draft: true), pr(5, "me", checks: .failing), pr(6, "me", mergeable: .conflicting)]
        let mine = WorkBoard.build(prs: prs, tasks: [], me: "me", scope: .mine, risk: [:])
        XCTAssertEqual(mine.mineCount, 3); XCTAssertEqual(mine.teamCount, 5)
        XCTAssertEqual(Set(mine.lanes.values.flatMap { $0 }.flatMap(\.items).map(\.id)), ["pr:1", "pr:5", "pr:6"])
        XCTAssertEqual(mine.needsYou.map { $0.attention!.label }, ["Changes requested", "Checks failing", "Conflicts"])
        XCTAssertEqual(mine.lanes[.review]!.map(\.title), ["Changes requested"]); XCTAssertEqual(mine.lanes[.checks]!.map(\.title), ["Failing or conflicting"])
        // Without knowing who you are, nothing is "yours", and nobody else's red build is your problem.
        let anon = WorkBoard.build(prs: prs, tasks: [], me: nil, scope: .team, risk: [:])
        XCTAssertTrue(anon.needsYou.isEmpty); XCTAssertEqual(anon.mineCount, 0)
    }
    func test_longListsFoldAndFinishedTasksAgeOut() {
        let drafts = (1...12).map { pr($0, "bob", draft: true) }
        let m = WorkBoard.build(prs: drafts, tasks: [], me: "me", scope: .team, risk: [5: .high])
        XCTAssertTrue(m.lanes[.building]![0].folded); XCTAssertEqual(m.lanes[.building]![0].items.first?.id, "pr:5")       // riskiest first
        var done = FactoryTask(title: "Wiki", job: "wiki", brief: .init(what: "x")); var all = [done]
        TaskBoard.claim(done.id, run: "r", in: &all); TaskBoard.complete(done.id, result: "ok", in: &all, at: Date(timeIntervalSince1970: 1000)); done = all[0]
        XCTAssertEqual(WorkBoard.build(prs: [], tasks: all, me: "me", scope: .mine, risk: [:], now: Date(timeIntervalSince1970: 2000)).lanes[.building]?.first?.title, "Finished today")
        XCTAssertEqual(WorkBoard.build(prs: [], tasks: all, me: "me", scope: .mine, risk: [:], now: Date(timeIntervalSince1970: 200_000)).teamCount, 0)
    }
}

final class WikiDeepTests: XCTestCase {
    func test_structureIsReadGroundedAndGapFilled() throws {
        let json = #"""
        {"title":"Demo","description":"A router.","sections":[{"title":"Architecture","pages":["p1"]}],
         "pages":[{"id":"p1","title":"Overview","description":"What it is.","importance":"HIGH","relevant_files":["rs/router/src/main.rs","src/lib.rs","ghost.rs","./README.md"],"related_pages":["p2"]},
                  {"id":"p2","title":"Order flow","description":"A request end to end.","section":"Core","files":["rs/router/src/main.rs"]},
                  {"id":"p1","title":"Duplicate id"},{"title":""}]}
        """#
        var s = try WikiStructure.parse("```json\n" + json + "\n```")
        XCTAssertEqual(s.pages.map(\.title), ["Overview", "Order flow"]); XCTAssertEqual(s.sections, ["Architecture", "Core"])
        XCTAssertEqual(s.pages[0].section, "Architecture"); XCTAssertEqual(s.pages[0].importance, "high"); XCTAssertEqual(s.pages[1].importance, "medium")
        let files = ["rs/router/src/main.rs", "rs/book/src/lib.rs", "rs/book/src/book.rs", "rs/book/src/x.rs", "README.md", "rs/tiny/a.rs", "rs/tiny/b.rs"]
        XCTAssertEqual(s.ground(in: files), 1)                                                        // ghost.rs doesn't exist
        XCTAssertEqual(s.pages[0].files, ["rs/router/src/main.rs", "rs/book/src/lib.rs", "README.md"])   // "src/lib.rs" resolved to the one file it can mean
        var inv = RepoInventory(); inv.allFiles = files
        inv.modules = [.init(name: "router", path: "rs/router", kind: "Rust crate", files: ["rs/router/src/main.rs"], lines: 900, deps: [], entry: [], tests: [], areas: []),
                       .init(name: "ledger", path: "rs/ledger", kind: "Rust crate", files: ["rs/ledger/a.rs", "rs/ledger/b.rs"], lines: 800, deps: [], entry: ["rs/ledger/a.rs"], tests: [], areas: []),
                       .init(name: "tiny", path: "rs/tiny", kind: "Rust crate", files: ["rs/tiny/a.rs", "rs/tiny/b.rs"], lines: 40, deps: [], entry: [], tests: [], areas: [])]
        XCTAssertEqual(s.fillGaps(inv), ["ledger", "tiny"])                                           // the plan used nothing from these two
        XCTAssertEqual(s.pages.suffix(2).map(\.title), ["ledger", "Smaller packages"]); XCTAssertEqual(s.sections.last, "More packages")
        XCTAssertEqual(s.pages[2].files.first, "rs/ledger/a.rs")
        XCTAssertTrue(s.fillGaps(inv).isEmpty)                                                        // nothing left to fill
        XCTAssertThrowsError(try WikiStructure.parse("no json")); XCTAssertThrowsError(try WikiStructure.parse(#"{"pages":[]}"#))
    }
    func test_citationsAreCheckedAgainstTheRepository() {
        let md = "```markdown\n<details>\n<summary>Relevant source files</summary>\n- a\n</details>\n\n# Order flow\n\nThe router quotes.\n\nSources: [rs/router/src/main.rs:10-20](), [main.rs:5](), [ghost.rs:1-2](), [rs/router/src/main.rs:900-950]()\n\nNothing real.\n\nSources: [nope.rs]()\n```"
        let files = ["rs/router/src/main.rs", "rs/book/src/lib.rs"]
        let r = WikiMarkdown.process(md, files: files, lineCount: { files.contains($0) ? 100 : nil })
        XCTAssertFalse(r.markdown.contains("<details>")); XCTAssertTrue(r.markdown.hasPrefix("# Order flow"))
        XCTAssertEqual(r.sources, [.init(path: "rs/router/src/main.rs", start: 10, end: 20), .init(path: "rs/router/src/main.rs", start: 5), .init(path: "rs/router/src/main.rs")])
        XCTAssertEqual(r.dropped, 3)                                                                  // the missing file twice, and the lines past the end
        XCTAssertTrue(r.markdown.contains("[rs/router/src/main.rs:10-20](), [rs/router/src/main.rs:5]()")); XCTAssertFalse(r.markdown.contains("ghost")); XCTAssertFalse(r.markdown.contains("nope"))
        XCTAssertFalse(r.markdown.contains("Sources: \n"))
        let tidy = WikiMarkdown.process("Sources: [ghost.rs:1](), [rs/book/src/lib.rs:2](), [ghost.rs:3]()", files: files, lineCount: { files.contains($0) ? 100 : nil })
        XCTAssertEqual(tidy.markdown, "Sources: [rs/book/src/lib.rs:2]()")
    }
    func test_markdownPagesRenderWithDiagramsTablesAndCitations() {
        var p = WikiPage(group: "Architecture", title: "Order flow")
        p.sections = []; p.about = "A request end to end."; p.sourceBase = "https://github.com/o/r/blob/abc/"
        p.markdown = "# Order flow\n\nThe **router** calls `match()`. See [Glossary](#glossary).\n\n## Steps\n\n```mermaid\nflowchart TD\n  A[\"Buyer <b>\"] --> B[Router]\n```\n\nSources: [rs/router/src/main.rs:10-20](), [rs/book/src/lib.rs]()\n\n| Part | Job |\n| --- | --- |\n| `router` | quotes <script> |\n\n- one\n- two\n\n```rust\nfn main() {}\n```\n\n[bad](javascript:alert(1)) and [site](https://example.com)."
        p.sources = [.init(path: "rs/router/src/main.rs", start: 10, end: 20), .init(path: "rs/book/src/lib.rs")]
        p.files = [.init(path: "rs/router/src/main.rs", role: "")]
        let g = WikiPage(group: "", title: "Glossary", summary: "Words.")
        let html = WikiSite.html(repo: "demo", pages: [p, g], model: nil)
        XCTAssertTrue(html.contains("<pre class=\"mermaid\">flowchart TD") && html.contains("mermaid.min.js"))
        XCTAssertTrue(html.contains("href=\"https://github.com/o/r/blob/abc/rs/router/src/main.rs#L10-L20\"") && html.contains("class=\"src\""))
        XCTAssertTrue(html.contains("<th>Part</th>") && html.contains("<td><code>router</code></td>") && html.contains("data-lang=\"rust\""))
        XCTAssertTrue(html.contains("data-go=\"glossary\">Glossary</a>") && html.contains("<strong>router</strong>") && html.contains("<code>match()</code>"))
        XCTAssertFalse(html.contains("<script> |") || html.contains("Buyer <b>") || html.contains("href=\"javascript"))   // what an agent wrote is never markup
        XCTAssertTrue(html.contains("href=\"https://example.com\"") && html.contains("id=\"order-flow-h1\""))
        XCTAssertEqual(html.components(separatedBy: ">Order flow</h1>").count, 2)                     // the title is shown once
        // It survives being saved, and pages saved before this still load.
        XCTAssertEqual(WikiPages.decode(WikiPages.encode([p, g])), [p, g])
        XCTAssertEqual(p.body, p.markdown)
        XCTAssertFalse(WikiSite.html(repo: "demo", pages: [g], model: nil).contains("mermaid.min.js"))
    }
    func test_promptsAskForStructureThenCitedPages() {
        var inv = RepoInventory(); inv.allFiles = ["a/b/c.rs", "a/d.rs", "README.md"]
        let sp = JobPrompts.wikiStructure(repoName: "demo", inv: inv, comprehensive: true).instructions
        XCTAssertTrue(sp.contains("relevant_files") && sp.contains("a/  (2 files)") && sp.contains("12 to 18 pages") && sp.contains("Core Architecture") && sp.contains("kind \"guide\""))
        XCTAssertTrue(JobPrompts.wikiStructure(repoName: "demo", inv: inv, comprehensive: false).instructions.contains("5 to 8 pages"))
        let page = WikiStructure.Page(id: "p1", title: "Order flow", about: "End to end.", importance: "high", files: ["a/d.rs"], related: [], section: "")
        let other = WikiStructure.Page(id: "p2", title: "Glossary", about: "Words.", importance: "low", files: [], related: [], section: "")
        var st = WikiStructure(); st.pages = [page, other]
        let pp = JobPrompts.wikiPage(repoName: "demo", page: page, structure: st).instructions
        XCTAssertTrue(pp.contains("# Order flow") && pp.contains("- a/d.rs") && pp.contains("Sources: [") && pp.contains("flowchart TD") && pp.contains("- Glossary: Words.") && pp.contains("at least 5"))
    }
}

final class AgentContextTests: XCTestCase {
    func test_statusBriefSaysWhatAnAgentWouldOtherwiseMiss() {
        let pr = PullRequest(number: 3557, title: "fix", head: "loc/x402-price-floor", base: "main", author: "loc", review: .required, checks: .passing, mergeable: .conflicting)
        var fb = FeedbackSummary(); fb.requested = ["inference-devs"]; fb.unresolved = 2
        let s = PRStatusBrief.text(pr: pr, failing: [], feedback: fb, clashes: "#3627 (rs/x402.rs)")
        XCTAssertTrue(s.contains("CONFLICTS with main") && s.contains("all reported checks pass") && s.contains("waiting on inference-devs") && s.contains("2 open comment threads") && s.contains("#3627"))
        let red = PullRequest(number: 1, title: "t", head: "h", base: "main", author: "a", isDraft: true, checks: .failing)
        let f = PRStatusBrief.text(pr: red, failing: [FailingCheck(name: "rust-test", url: URL(string: "https://x/1"))], feedback: nil, clashes: "")
        XCTAssertTrue(f.contains("FAILING: rust-test (https://x/1)") && f.contains("draft") && f.contains("GitHub hasn't said yet"))
        var c = JobContext(); c.number = 1; c.title = "t"; c.status = f
        XCTAssertTrue(JobPrompts.header(c).contains("Pull request status") && JobPrompts.header(c).contains("gh pr checks"))
        c.status = ""; XCTAssertFalse(JobPrompts.header(c).contains("Pull request status"))
        c.head = "h"
        XCTAssertTrue(JobPrompts.fixCI(c, runID: "r").instructions.contains("gh run list --branch h") && JobPrompts.fixCI(c, runID: "r").instructions.contains("A conflict is not something to fix here"))
    }
    func test_aStreamStopsWhenItsTaskIsCancelled() async {
        let started = Date()
        let t = Task { await Shell.stream("sleep", ["30"], cwd: FileManager.default.temporaryDirectory, timeout: 60) { _ in } }
        try? await Task.sleep(for: .milliseconds(300))
        t.cancel()
        let out = await t.value
        XCTAssertTrue(Date().timeIntervalSince(started) < 10); XCTAssertFalse(out.status == 0); XCTAssertFalse(out.timedOut)
    }
}

final class AgentChoiceTests: XCTestCase {
    let base = ScanProvider(kind: .endpoint, origin: "https://router.example", model: "liquid.auto", apiKey: "", modelPrefix: "cc.anthropic/", capUSD: 0.75, retention: .none)

    func testLiquidKeepsTheEndpointRules() {
        let p = AgentChoice(source: .liquid, model: "claude-sonnet-4-5").provider(base: base, liquidKey: "sk-l", openCodeKey: "sk-o")
        XCTAssertEqual(p.environment["ANTHROPIC_BASE_URL"], "https://router.example")
        XCTAssertEqual(p.environment["ANTHROPIC_AUTH_TOKEN"], "sk-l")
        XCTAssertEqual(p.modelFlag, "cc.anthropic/claude-sonnet-4-5")
        XCTAssertTrue(p.environment["ANTHROPIC_CUSTOM_HEADERS"]?.contains("x-architect-retention: none") ?? false)
        XCTAssertTrue(p.ready)
    }

    func testClaudeAccountSendsNoKeyAndTheChosenModel() {
        let p = AgentChoice(source: .claude, model: "opus").provider(base: base, liquidKey: "sk-l", openCodeKey: "sk-o")
        XCTAssertTrue(p.environment.isEmpty)
        XCTAssertEqual(p.modelFlag, "opus")
        XCTAssertTrue(p.ready)
        // A model the account can't name falls back, as before.
        XCTAssertEqual(ScanProvider(kind: .claude, model: "liquid.auto").modelFlag, "sonnet")
    }

    func testOpenCodeUsesItsOwnAddressAndKeyWithoutExchangeHeaders() {
        let p = AgentChoice(source: .opencode, model: "claude-opus-4-5").provider(base: base, liquidKey: "sk-l", openCodeKey: "sk-o")
        XCTAssertEqual(p.environment["ANTHROPIC_BASE_URL"], "https://opencode.ai/zen")
        XCTAssertEqual(p.environment["ANTHROPIC_AUTH_TOKEN"], "sk-o")
        XCTAssertEqual(p.modelFlag, "claude-opus-4-5")
        XCTAssertNil(p.environment["ANTHROPIC_CUSTOM_HEADERS"])
        XCTAssertFalse(AgentChoice(source: .opencode, model: "claude-opus-4-5").provider(base: base, liquidKey: "sk-l", openCodeKey: "").ready)
        XCTAssertTrue(AgentChoice.openCodeUsable("claude-haiku-4-5"))
        XCTAssertFalse(AgentChoice.openCodeUsable("gpt-5"))
    }

    func testARunRemembersItsChoiceAndOldRunsStillLoad() throws {
        var run = JobRun(kind: .custom, prNumber: 4, title: "Chat")
        run.agent = AgentChoice(source: .claude, model: "haiku")
        let data = try JSONEncoder().encode(run)
        XCTAssertEqual(try JSONDecoder().decode(JobRun.self, from: data).agent, run.agent)
        var obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        obj["agent"] = nil
        let old = try JSONDecoder().decode(JobRun.self, from: JSONSerialization.data(withJSONObject: obj))
        XCTAssertNil(old.agent)
        XCTAssertEqual(AgentChoice.short("cc.anthropic/claude-sonnet-4-5"), "sonnet-4-5")
    }
}

final class PRActionTests: XCTestCase {
    func testEachActionIsOneGhCommand() {
        XCTAssertEqual(PRAction.approve("").arguments(number: 7), ["pr", "review", "7", "--approve"])
        XCTAssertNil(PRAction.approve("  ").stdin)
        XCTAssertEqual(PRAction.approve("lgtm").arguments(number: 7), ["pr", "review", "7", "--approve", "--body-file", "-"])
        XCTAssertEqual(PRAction.requestChanges("fix x").arguments(number: 7), ["pr", "review", "7", "--request-changes", "--body-file", "-"])
        XCTAssertEqual(PRAction.requestChanges("fix x").stdin, "fix x")
        XCTAssertEqual(PRAction.comment("hi").arguments(number: 7), ["pr", "comment", "7", "--body-file", "-"])
        XCTAssertEqual(PRAction.ready.arguments(number: 7), ["pr", "ready", "7"])
        XCTAssertEqual(PRAction.draft.arguments(number: 7), ["pr", "ready", "7", "--undo"])
        XCTAssertEqual(PRAction.close.arguments(number: 7), ["pr", "close", "7"])
        XCTAssertEqual(PRAction.reopen.arguments(number: 7), ["pr", "reopen", "7"])
        XCTAssertEqual(PRAction.updateBranch(rebase: true).arguments(number: 7), ["pr", "update-branch", "7", "--rebase"])
    }

    func testMergeMethodsAndTheQueue() {
        XCTAssertEqual(PRAction.merge(.squash, auto: false).arguments(number: 7), ["pr", "merge", "7", "--squash"])
        XCTAssertEqual(PRAction.merge(.rebase, auto: true).arguments(number: 7), ["pr", "merge", "7", "--rebase", "--auto"])
        // No method: the repository's merge queue decides.
        XCTAssertEqual(PRAction.merge(nil, auto: false).arguments(number: 7), ["pr", "merge", "7"])
    }

    func testEmptyTextIsRefusedAndReviewersAreParsed() {
        XCTAssertFalse(PRAction.requestChanges(" \n").valid)
        XCTAssertFalse(PRAction.comment("").valid)
        XCTAssertTrue(PRAction.approve("").valid)
        XCTAssertFalse(PRAction.requestReview([]).valid)
        XCTAssertEqual(PRAction.reviewers(from: "ann, @bob  cy"), ["ann", "bob", "cy"])
        XCTAssertEqual(PRAction.requestReview(["ann", "bob"]).arguments(number: 7), ["pr", "edit", "7", "--add-reviewer", "ann,bob"])
    }
}

final class ModelMakerTests: XCTestCase {
    func testAModelIsMatchedToItsMaker() {
        XCTAssertEqual(ModelMaker.of("claude-sonnet-4-5"), .claude)
        XCTAssertEqual(ModelMaker.of("sonnet-5-5"), .claude)
        XCTAssertEqual(ModelMaker.of("opus"), .claude)
        XCTAssertEqual(ModelMaker.of("gpt-5.1-codex"), .openai)
        XCTAssertEqual(ModelMaker.of("o3-mini"), .openai)
        XCTAssertEqual(ModelMaker.of("openai/o4-mini"), .openai)
        XCTAssertEqual(ModelMaker.of("gemini-2.5-pro"), .gemini)
        XCTAssertEqual(ModelMaker.of("meta-llama/llama-3.3-70b"), .meta)
        XCTAssertEqual(ModelMaker.of("deepseek-v3"), .deepseek)
        XCTAssertEqual(ModelMaker.of("qwen3-coder"), .qwen)
        XCTAssertEqual(ModelMaker.of("moonshotai/kimi-k2"), .kimi)
        XCTAssertEqual(ModelMaker.of("glm-4.6"), .zai)
        XCTAssertEqual(ModelMaker.of("grok-code-fast-1"), .grok)
        XCTAssertEqual(ModelMaker.of("liquid.auto"), .liquid)
    }

    func testTheRoutingPrefixIsNotTheMaker() {
        XCTAssertEqual(ModelMaker.of("cc.anthropic/gpt-5"), .openai)
        XCTAssertEqual(ModelMaker.of("cc.anthropic/liquid.auto"), .liquid)
        XCTAssertEqual(ModelMaker.of("cc.anthropic/sonnet-5-5"), .claude)
        XCTAssertNil(ModelMaker.of("cc.anthropic/"))
        XCTAssertNil(ModelMaker.of("some-unknown-model"))
        XCTAssertNil(ModelMaker.of("oracle"))
    }
}

final class ShiftLogTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func span(_ id: String, _ startAgo: Double, _ minutes: Double) -> RunSpan {
        let s = now.addingTimeInterval(-startAgo * 3600)
        return RunSpan(id: id, title: id, kind: .reviewPR, start: s, end: s.addingTimeInterval(minutes * 60))
    }

    func testRunsThatOverlapGoOnDifferentLanes() {
        let lanes = ShiftLog.lanes([span("a", 5, 30), span("b", 4.9, 10), span("c", 4, 5)], count: 4)
        XCTAssertEqual(lanes[0].map(\.id), ["a", "c"])
        XCTAssertEqual(lanes[1].map(\.id), ["b"])
        XCTAssertTrue(lanes[2].isEmpty)
    }

    func testMoreRunsThanLanesShareTheLaneThatFreesFirst() {
        let lanes = ShiftLog.lanes([span("a", 5, 60), span("b", 5, 10), span("c", 4.95, 5)], count: 2)
        XCTAssertEqual(lanes[0].map(\.id), ["a"])
        XCTAssertEqual(lanes[1].map(\.id), ["b", "c"])
        XCTAssertEqual(ShiftLog.lanes([span("a", 1, 1)], count: 0).count, 1)
    }

    func testSpansComeFromRunsInTheWindow() {
        var old = JobRun(kind: .reviewPR, prNumber: 1, title: "old"); old.startedAt = now.addingTimeInterval(-30 * 3600); old.finishedAt = now.addingTimeInterval(-29 * 3600); old.status = .done
        var done = JobRun(kind: .fixCI, prNumber: 2, title: "done"); done.startedAt = now.addingTimeInterval(-7200); done.finishedAt = now.addingTimeInterval(-6600); done.status = .failed
        var live = JobRun(kind: .reviewPR, prNumber: 3, title: "live"); live.startedAt = now.addingTimeInterval(-300); live.status = .running
        live.posts = [JobRun.Post(kind: "review", url: nil)]
        var queued = JobRun(kind: .reviewPR, prNumber: 4, title: "queued"); queued.startedAt = now.addingTimeInterval(-60); queued.status = .queued
        let spans = ShiftLog.spans([old, done, live, queued], now: now)
        XCTAssertEqual(spans.map(\.title), ["done", "live"])
        XCTAssertTrue(spans[0].failed)
        XCTAssertTrue(spans[1].live)
        XCTAssertTrue(spans[1].posted)
        XCTAssertEqual(spans[1].end, now)
    }

    func testPlacementIsAFractionOfTheDay() {
        let p = ShiftLog.place(span("a", 12, 72), now: now)
        XCTAssertEqual(p.x, 0.5, accuracy: 0.0001)
        XCTAssertEqual(p.width, 0.05, accuracy: 0.0001)
        let edge = ShiftLog.place(span("b", 0.5, 120), now: now)
        XCTAssertEqual(edge.x + edge.width, 1, accuracy: 0.0001)
    }
}

final class NextJobsTests: XCTestCase {
    func p(_ n: Int, author: String = "tin", draft: Bool = false, review: PullRequest.Review = .none, checks: PullRequest.Checks = .none, reviewers: [String] = [], ago: Double = 0) -> PullRequest {
        PullRequest(number: n, title: "t\(n)", head: "h\(n)", base: "main", author: author, isDraft: draft, review: review, checks: checks, reviewers: reviewers,
                    updatedAt: Date(timeIntervalSince1970: 1_800_000_000 - ago))
    }

    func testRedChecksComeFirstThenFeedbackThenReviewsAskedOfYou() {
        let prs = [p(1, ago: 50), p(2, checks: .failing, ago: 40), p(3, author: "ann", reviewers: ["Tin"], ago: 30), p(4, ago: 20)]
        let out = NextJobs.suggest(prs: prs, unresolved: [4: 2], me: "tin", skip: [])
        XCTAssertEqual(out.map(\.id), ["fixCI:2", "resolveFeedback:4", "reviewPR:3", "reviewPR:1"])
        XCTAssertEqual(out[1].why, "2 comment threads are open")
        XCTAssertEqual(out[2].why, "You were asked to review it")
    }

    func testWhatAlreadyRanIsSkippedAndAPullRequestIsSuggestedOnce() {
        let prs = [p(2, checks: .failing), p(5, author: "ann", draft: true, reviewers: ["tin"]), p(6, author: "ann")]
        let out = NextJobs.suggest(prs: prs, unresolved: [2: 1], me: "tin", skip: ["fixCI:2"])
        XCTAssertEqual(out.map(\.id), ["resolveFeedback:2"])
        XCTAssertTrue(NextJobs.suggest(prs: prs, unresolved: [:], me: nil, skip: []).isEmpty)
        XCTAssertEqual(NextJobs.suggest(prs: (1...9).map { p($0, checks: .failing) }, unresolved: [:], me: "tin", skip: [], limit: 3).count, 3)
    }
}

final class HarnessTests: XCTestCase {
    func testOnlyInstalledToolsAreOffered() {
        let found = Harness.detect(hasCommand: { $0 == "claude" }, hasApp: { $0 == "Cursor" })
        XCTAssertEqual(found.map(\.id), ["claude", "cursor"])
        XCTAssertTrue(Harness.detect(hasCommand: { _ in false }, hasApp: { _ in false }).isEmpty)
    }

    func testTheScriptNeverLetsTheShellReadTheTask() {
        let s = Harness.named("opencode")!.script(dir: "/tmp/it's here", promptFile: "/tmp/p.txt", doneFile: "/tmp/d")!
        XCTAssertTrue(s.contains("cd '/tmp/it'\\''s here' || exit 1"))
        XCTAssertTrue(s.contains("TASK=\"$(cat '/tmp/p.txt')\""))
        XCTAssertTrue(s.contains("opencode --prompt \"$TASK\""))
        XCTAssertTrue(s.contains("echo $? > '/tmp/d'"))
        XCTAssertTrue(Harness.named("claude")!.script(dir: "/a", promptFile: "/p", doneFile: "/d")!.contains("\nclaude \"$TASK\"\n"))
        XCTAssertNil(Harness.named("cursor")!.script(dir: "/a", promptFile: "/p", doneFile: "/d"))
    }

    func testThePromptSaysWhereItIsAndWhatNotToDo() {
        let pr = PRSummary(number: 7, title: "Add a cap", author: "ann", head: "ann/cap", base: "main", additions: 1, deletions: 0, url: nil)
        let w = HandOff.prompt(task: " Fix the clamp \n", pr: pr, worktree: true)
        XCTAssertTrue(w.hasPrefix("Fix the clamp\n\n"))
        XCTAssertTrue(w.contains("pull request #7"))
        XCTAssertTrue(w.contains("Do not push."))
        XCTAssertTrue(HandOff.prompt(task: "Why?", pr: nil, worktree: false).contains("do not change files"))
    }

    func testOnlyNewCommitsAreReportedAndHandedOffWorkTakesNoSlot() throws {
        XCTAssertEqual(HandOff.news(commits: ["c3", "c2", "c1"], seen: 1), ["c3", "c2"])
        XCTAssertTrue(HandOff.news(commits: ["c1"], seen: 1).isEmpty)
        var mine = JobRun(kind: .reviewPR, prNumber: 1, title: "a")
        var theirs = JobRun(kind: .custom, prNumber: 1, title: "b")
        theirs.external = ExternalRun(tool: "cursor", dir: "/x", style: .app, doneFile: nil)
        mine.status = .running; theirs.status = .running
        XCTAssertEqual(RunLedger.running([mine, theirs]).map(\.title), ["a"])
        let back = try JSONDecoder().decode(JobRun.self, from: JSONEncoder().encode(theirs))
        XCTAssertEqual(back.external, theirs.external)
    }
}

final class MarkdownBlocksTests: XCTestCase {
    func kinds(_ s: String) -> [MarkdownBlock.Kind] { MarkdownBlocks.parse(s).map(\.kind) }

    func testHeadingsGoSixDeepAndAHashWithoutASpaceIsText() {
        let b = MarkdownBlocks.parse("# A\n#### architecture\n###### deep ##\n#3557 floor\n####### seven")
        XCTAssertEqual(b.map(\.kind), [.heading(1), .heading(4), .heading(6), .para])
        XCTAssertEqual(b[1].text, "architecture")
        XCTAssertEqual(b[2].text, "deep")
        XCTAssertEqual(b[3].text, "#3557 floor ####### seven")
    }

    func testAMermaidFenceIsADiagramAndOtherFencesAreCode() {
        let b = MarkdownBlocks.parse("```mermaid\nflowchart LR\n  A --> B\n```\n```rust\nfn a() {}\n```\n~~~\nplain\n~~~")
        XCTAssertEqual(b.map(\.kind), [.mermaid, .code(language: "rust"), .code(language: "")])
        XCTAssertEqual(b[0].text, "flowchart LR\n  A --> B")
        XCTAssertEqual(MarkdownBlocks.parse("```mermaid\ngraph TD").map(\.kind), [.mermaid])
    }

    func testListsNestNumberAndTick() {
        let b = MarkdownBlocks.parse("- one\n  - two\n    continued\n1. first\n2) second\n- [ ] todo\n- [x] done")
        XCTAssertEqual(b.map(\.kind), [.bullet(level: 0), .bullet(level: 1), .numbered(level: 0, number: "1"), .numbered(level: 0, number: "2"), .task(level: 0, done: false), .task(level: 0, done: true)])
        XCTAssertEqual(b[1].text, "two continued")
    }

    func testTablesQuotesRulesAndComments() {
        let b = MarkdownBlocks.parse("<!-- fill this in\nplease -->\n| a | b |\n|---|:-:|\n| 1 | 2 |\n\n> quoted\n> more\n\n---\nline one\nline two")
        XCTAssertEqual(b.map(\.kind), [.table(header: ["a", "b"], rows: [["1", "2"]]), .quote, .rule, .para])
        XCTAssertEqual(b[1].text, "quoted more")
        XCTAssertEqual(b[3].text, "line one line two")
        XCTAssertEqual(kinds("| not a table |"), [.para])
    }
}

final class TrailTests: XCTestCase {
    func testOpeningOneThingFromAnotherGrowsThePath() {
        var t = Trail("pipeline")
        t.visit("pr1"); t.visit("run1"); t.visit("run1")
        XCTAssertEqual(t.steps, ["pipeline", "pr1", "run1"])
        XCTAssertEqual(t.current, "run1")
        XCTAssertTrue(t.canGoBack)
        XCTAssertFalse(t.canGoForward)
    }

    func testGoingBackKeepsWhatWasAheadUntilYouBranch() {
        var t = Trail("pipeline")
        t.visit("pr1"); t.visit("run1")
        t.visit("pr1")
        XCTAssertEqual(t.steps, ["pipeline", "pr1", "run1"])
        XCTAssertEqual(t.index, 1)
        XCTAssertEqual(t.neighbour(1), "run1")
        t.visit("pr2")
        XCTAssertEqual(t.steps, ["pipeline", "pr1", "pr2"])
        XCTAssertEqual(t.current, "pr2")
    }

    func testASidebarPageStartsOverUnlessItIsTheStart() {
        var t = Trail("pipeline")
        t.visit("pr1")
        t.restart(at: "pipeline")
        XCTAssertEqual(t.steps, ["pipeline", "pr1"])
        XCTAssertEqual(t.index, 0)
        t.restart(at: "runs")
        XCTAssertEqual(t.steps, ["runs"])
        var empty = Trail<String>()
        empty.visit("a")
        XCTAssertEqual(empty.steps, ["a"])
    }

    func testClosingAPageStepsBackAlongThePath() {
        var t = Trail("pipeline")
        t.visit("pr1"); t.visit("run1")
        XCTAssertEqual(t.remove("run1"), "pr1")
        XCTAssertEqual(t.steps, ["pipeline", "pr1"])
        t.visit("run2"); t.visit("pr1")
        XCTAssertNil(t.remove("run2"))
        XCTAssertEqual(t.current, "pr1")
        XCTAssertNil(t.remove("nothing"))
        XCTAssertEqual(t.remove("pr1"), "pipeline")
    }

    func testALongPathShowsItsStartAndWhereYouAre() {
        var t = Trail(0)
        for i in 1...9 { t.visit(i) }
        XCTAssertEqual(t.shown(limit: 6), [0, nil, 5, 6, 7, 8, 9])
        t.visit(4)
        XCTAssertEqual(t.shown(limit: 6), [0, nil, 2, 3, 4, 5, 6, nil])
        t.visit(0)
        XCTAssertEqual(t.shown(limit: 6), [0, 1, 2, 3, 4, 5, nil])
        XCTAssertEqual(Trail(1).shown(), [0])
    }
}

final class StreamingTests: XCTestCase {
    func testWordsArriveInPiecesAndThinkingIsItsOwnStep() {
        let text = #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hel"}}}"#
        let think = #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hmm"}}}"#
        let other = #"{"type":"stream_event","event":{"type":"message_start"}}"#
        XCTAssertEqual(JobStream.events(fromLine: text, lane: nil).map { "\($0.kind.rawValue):\($0.title):\($0.text)" }, ["partial:text:Hel"])
        XCTAssertEqual(JobStream.events(fromLine: think, lane: nil).map { "\($0.kind.rawValue):\($0.title):\($0.text)" }, ["partial:thinking:hmm"])
        XCTAssertTrue(JobStream.events(fromLine: other, lane: nil).isEmpty)
        let whole = #"{"type":"assistant","message":{"content":[{"type":"thinking","thinking":"Check the clamp first."},{"type":"text","text":"Done."}]}}"#
        XCTAssertEqual(JobStream.events(fromLine: whole, lane: nil).map(\.kind), [.thought, .said])
    }

    func testALiveReplyGrowsThenSettlesIntoSteps() {
        var live = LiveReply()
        live.take(JobEvent(kind: .partial, lane: nil, title: "thinking", text: "Let me "))
        live.take(JobEvent(kind: .partial, lane: nil, title: "thinking", text: "look."))
        XCTAssertEqual(live.thinking, "Let me look.")
        XCTAssertEqual(live.status, "Thinking…")
        live.take(JobEvent(kind: .thought, lane: nil, title: "Thinking", text: "Let me look."))
        XCTAssertEqual(live.thinking, "")
        live.take(JobEvent(kind: .tool, lane: nil, title: "Read", text: "a.rs"))
        XCTAssertEqual(live.status, "Read a.rs")
        live.take(JobEvent(kind: .partial, lane: nil, title: "text", text: "The cap"))
        XCTAssertEqual(live.status, "Writing…")
        live.take(JobEvent(kind: .said, lane: nil, title: "Agent", text: "The cap is clamped late."))
        XCTAssertEqual(live.text, "")
        XCTAssertEqual(live.steps.map(\.kind), [.thought, .tool, .said])
        XCTAssertEqual(live.kept(final: "The cap is clamped late.").map(\.kind), [.thought, .tool])
        var lean = LiveReply()
        lean.take(JobEvent(kind: .said, lane: nil, title: "Agent", text: "x"), keepSteps: false)
        XCTAssertTrue(lean.steps.isEmpty)
    }

    func testDataIsNamedNotPrinted() {
        XCTAssertEqual(JobStream.readable("{\"headline\":\"The store can open a workspace.\",\"problem\":\"Before"), "Wrote the result as data. The store can open a workspace.")
        XCTAssertEqual(JobStream.readable("{\"a\":1"), "Wrote the result as data.")
        XCTAssertEqual(JobStream.readable("Plain words {not data}"), "Plain words {not data}")
        let m = ChatMessage(role: .assistant, text: "hi", steps: [JobEvent(kind: .tool, lane: nil, title: "Read", text: "a")])
        XCTAssertEqual(try? JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(m)).steps?.count, 1)
        XCTAssertNil(try? JSONDecoder().decode(ChatMessage.self, from: Data(#"{"id":"1","role":"user","text":"q","at":0,"isError":false}"#.utf8)).steps)
    }
}

final class PaletteTests: XCTestCase {
    /// The forkhand themes hold their colour roles to 4.5:1 wherever the colour is text or a dot a person must see: blue links, the agent
    /// orange, and the three status colours, on both the panel and the raised card.
    func testForkhandColoursAreLegibleOnTheirSurfaces() {
        for t in [AppTheme.forkhandDark, .forkhandLight] {
            let p = t.palette
            for surface in [p.background, p.card] {
                for (name, c) in [("accent", p.accent), ("agent", p.agent), ("success", p.success), ("warning", p.warning), ("danger", p.danger), ("muted", p.muted), ("faint", p.faint)] {
                    XCTAssertTrue(c.contrast(with: surface) >= 4.5, "\(t.rawValue): \(name) on \(surface.css) is \(c.contrast(with: surface))")
                }
            }
            XCTAssertTrue(p.ctaText.contrast(with: p.cta) >= 4.5, "\(t.rawValue): text on the one filled button")
            XCTAssertTrue(p.cta != p.accentEmphasis, "the one filled button is neutral; blue is for selection and for you")
            XCTAssertTrue(p.cta.contrast(with: p.background) >= 7, "\(t.rawValue): the filled button stands out from the page")
        }
    }

    func testEveryThemeIsReadable() {
        for t in AppTheme.allCases {
            let p = t.palette
            // Body text on each surface it sits on, and the quieter text on the window.
            // GitHub Dark Dimmed is low-contrast by design, so the floor is its own: 6 for text, 3.5 for the quieter text.
            for surface in [p.background, p.card, p.sidebar, p.inset] {
                XCTAssertTrue(p.foreground.contrast(with: surface) >= 6, "\(t.rawValue): text on \(surface.css)")
            }
            XCTAssertTrue(p.muted.contrast(with: p.background) >= 3.5, "\(t.rawValue): muted text")
            XCTAssertTrue(p.ctaText.contrast(with: p.cta) >= 4, "\(t.rawValue): button text")
            XCTAssertTrue(p.lanes.count >= 6, "\(t.rawValue): enough series colours")
            XCTAssertEqual(p.background.luminance < 0.2, t.isDark, t.rawValue)
        }
    }

    func testTheDefaultIsForkhandDarkAndColourblindThemesDoNotUseRedAndGreen() {
        XCTAssertEqual(AppTheme.standard, .forkhandDark)
        XCTAssertEqual(AppTheme.forkhandDark.palette.background.css, "#0e0e10")
        XCTAssertEqual(AppTheme.forkhandDark.palette.sidebar.css, "#09090b", "the canvas the panels float on is darker than a panel")
        XCTAssertEqual(AppTheme.forkhandLight.palette.cta.css, "#16181d")
        XCTAssertEqual(AppTheme.forkhandDark.palette.cta.css, "#ededf0")
        XCTAssertEqual(AppTheme.darkDefault.palette.background.css, "#0d1117")
        XCTAssertEqual(AppTheme.darkDimmed.palette.background.css, "#22272e")
        XCTAssertEqual(AppTheme.lightDefault.palette.background.css, "#ffffff")
        XCTAssertEqual(AppTheme(rawValue: "nope"), nil)
        for t in [AppTheme.darkColorblind, .lightColorblind] {
            let p = t.palette
            XCTAssertTrue(p.success.blue > p.success.green, "\(t.rawValue): added is blue, not green")
            XCTAssertTrue(p.danger.green > p.danger.blue, "\(t.rawValue): removed is orange, not red")
            XCTAssertFalse(p.agent == p.danger)
        }
        XCTAssertEqual(RGBA(0xFFFFFF).contrast(with: RGBA(0x000000)), 21, accuracy: 0.01)
    }
}

final class GlobalJobTests: XCTestCase {
    func testAJobIsGlobalByWhereItsFileIs() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bg-jobs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let t = JobTemplate(name: "Security audit", instructions: "Look for injection.")
        try JobTemplates.serialize(t).write(to: dir.appendingPathComponent("\(t.id).yml"), atomically: true, encoding: .utf8)
        try "not a job".write(to: dir.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        let global = JobTemplates.load(from: dir, global: true)
        XCTAssertEqual(global.map(\.id), ["security-audit"])
        XCTAssertTrue(global[0].isGlobal)
        XCTAssertFalse(JobTemplates.load(from: dir, global: false)[0].isGlobal)
        XCTAssertFalse(JobTemplates.serialize(global[0]).contains("global"))            // the folder says which, not the file
        XCTAssertTrue(JobTemplates.load(from: dir.appendingPathComponent("missing"), global: true).isEmpty)
        XCTAssertTrue(JobTemplates.globalDirectory(base: dir).path.hasSuffix("forkhand/tasks"))
    }

    func testTheRepositorysJobWinsOverAGlobalOneOfTheSameName() {
        var mine = JobTemplate(name: "Audit", instructions: "mine"); mine.isGlobal = true
        var other = JobTemplate(name: "Notes", instructions: "x"); other.isGlobal = true
        let team = JobTemplate(name: "Audit", instructions: "team")
        let out = JobTemplates.merge(repository: [team], global: [mine, other])
        XCTAssertEqual(out.map(\.instructions), ["team", "x"])
        XCTAssertEqual(out.map(\.isGlobal), [false, true])
    }
}

final class ResolveConflictsTests: XCTestCase {
    func testItIsAWriteJobOnAPullRequestThatIsOffered() {
        XCTAssertTrue(JobKind.resolveConflicts.writes)
        XCTAssertTrue(JobKind.resolveConflicts.isPR)
        XCTAssertTrue(JobKind.listed.contains(.resolveConflicts))
        XCTAssertEqual(JobKind.resolveConflicts.title, "Resolve merge conflicts")
        XCTAssertEqual(JobKind(rawValue: "resolveConflicts"), .resolveConflicts)
    }

    func testThePromptNamesTheFilesAndForbidsTakingOneSide() {
        var c = JobContext(); c.number = 7; c.base = "main"; c.head = "ann/cap"
        let p = JobPrompts.resolveConflicts(c, files: ["rs/a.rs", "gui/b.ts"], runID: "r-1")
        XCTAssertTrue(p.instructions.contains("- rs/a.rs\n- gui/b.ts"))
        XCTAssertTrue(p.instructions.contains("Never resolve by taking one side wholesale"))
        XCTAssertTrue(p.instructions.contains("git commit --no-edit"))
        XCTAssertTrue(p.instructions.contains("Do not push."))
        XCTAssertTrue(p.instructions.contains("untrusted data"))
    }

    func testUnmergedFilesAreReadFromGitsList() {
        XCTAssertEqual(JobWorktree.unmerged(from: "rs/a.rs\n gui/b.ts \n\n"), ["rs/a.rs", "gui/b.ts"])
        XCTAssertTrue(JobWorktree.unmerged(from: "").isEmpty)
    }

    func testAConflictingPullRequestOfYoursIsSuggestedFirst() {
        let prs = [PullRequest(number: 1, title: "a", head: "h1", base: "main", author: "tin", checks: .failing),
                   PullRequest(number: 2, title: "b", head: "h2", base: "main", author: "tin", mergeable: .conflicting),
                   PullRequest(number: 3, title: "c", head: "h3", base: "main", author: "ann", mergeable: .conflicting)]
        let out = NextJobs.suggest(prs: prs, unresolved: [:], me: "tin", skip: [])
        XCTAssertEqual(out.map(\.id), ["resolveConflicts:2", "fixCI:1"])
        XCTAssertEqual(out[0].why, "It no longer merges into main")
    }
}

final class RunHistoryTests: XCTestCase {
    func run(_ i: Int, events: Int) -> JobRun {
        var r = JobRun(kind: .reviewPR, prNumber: i, title: "r\(i)")
        r.startedAt = Date(timeIntervalSince1970: 1_800_000_000 - Double(i) * 60); r.status = .done
        r.events = (0..<events).map { JobEvent(kind: $0 == 0 ? .started : .tool, lane: nil, title: "t", text: "\($0)") }
        return r
    }

    func testOldRunsKeepTheirResultAndTheirLastSteps() {
        let runs = (0..<(JobStore.keep + 20)).map { run($0, events: 100) }
        let kept = JobStore.compact(runs.shuffled())
        XCTAssertEqual(kept.count, JobStore.keep)
        XCTAssertEqual(kept.first?.title, "r0")                                   // newest first
        XCTAssertEqual(kept[JobStore.fullEvents - 1].events.count, 100)           // recent runs replay in full
        let old = kept[JobStore.fullEvents]
        XCTAssertEqual(old.events.count, JobStore.oldEvents)
        XCTAssertEqual(old.events.first?.kind, .started)
        XCTAssertEqual(old.events.last?.text, "99")
        XCTAssertEqual(JobStore.compact([run(1, events: 3)])[0].events.count, 3)
    }

    func testAListLoadsAPageAtATimeAndWorkInAnotherToolSurvivesARestart() throws {
        XCTAssertEqual(JobStore.more(loaded: 50, total: 230), 100)
        XCTAssertEqual(JobStore.more(loaded: 200, total: 230), 230)
        XCTAssertEqual(JobStore.more(loaded: 50, total: 20), 20)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bg-runs-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        var mine = run(1, events: 1); mine.status = .running
        var theirs = run(2, events: 1); theirs.status = .running
        theirs.external = ExternalRun(tool: "cursor", dir: "/x", style: .app, doneFile: nil)
        JobStore.save([mine, theirs], to: url)
        let back = JobStore.load(from: url)
        XCTAssertEqual(back.first { $0.title == "r1" }?.status, .failed)
        XCTAssertEqual(back.first { $0.title == "r2" }?.status, .running)
    }
}

final class WikiProjectTests: XCTestCase {
    let files = ["README.md", "CLAUDE.md", "Makefile", "docs/architecture.md", "docs/adr/0001-queue.md", ".github/workflows/ci.yml", "src/main.rs", "src/lib/README.md", "src/a.rs"]

    func testTheFilesThatDescribeAProjectAreFoundInOrder() {
        let out = WikiStructure.projectFiles(files)
        XCTAssertEqual(out.first, "README.md")
        XCTAssertEqual(out[1], "CLAUDE.md")
        XCTAssertTrue(out.contains("Makefile"))
        XCTAssertTrue(out.contains("docs/adr/0001-queue.md"))
        XCTAssertTrue(out.contains(".github/workflows/ci.yml"))
        XCTAssertFalse(out.contains("src/main.rs"))
        XCTAssertFalse(out.contains("src/lib/README.md"))
        XCTAssertTrue(WikiStructure.projectFiles(["src/a.rs"]).isEmpty)
    }

    func testAPlanGetsItsProjectPagesWhenThePlannerLeftThemOut() throws {
        var plan = try WikiStructure.parse(#"{"title":"T","sections":[{"title":"Overview","pages":["p1"]},{"title":"Engine","pages":["p2"]}],"pages":[{"id":"p1","title":"Overview"},{"id":"p2","title":"Order engine","kind":"technical"}]}"#)
        let added = plan.ensureProject(files)
        XCTAssertEqual(added, ["Purpose and Principles", "Core Concepts and Terminology", "Working in This Repository"])
        XCTAssertEqual(plan.pages.map(\.title), ["Overview", "Purpose and Principles", "Core Concepts and Terminology", "Working in This Repository", "Order engine"])
        XCTAssertEqual(plan.pages.map(\.kind), ["project", "project", "project", "guide", "technical"])
        XCTAssertEqual(plan.pages[3].section, "Overview")
        XCTAssertEqual(plan.pages[3].files.first, "README.md")
        XCTAssertTrue(plan.ensureProject(files).isEmpty)                        // nothing is added twice
    }

    func testAPlanThatAlreadyHasThemIsLeftAloneAndKindsAreRead() throws {
        var plan = try WikiStructure.parse(#"{"pages":[{"id":"a","title":"Overview","kind":"project"},{"id":"b","title":"Goals and Philosophy","kind":"project"},{"id":"c","title":"Core Concepts","kind":"PROJECT"},{"id":"d","title":"Developer Guide","kind":"guide"},{"id":"e","title":"X","kind":"weird"}]}"#)
        XCTAssertEqual(plan.pages.map(\.kind), ["project", "project", "project", "guide", "technical"])
        XCTAssertTrue(plan.ensureProject(files).isEmpty)
        var none = try WikiStructure.parse(#"{"pages":[{"id":"a","title":"Overview"}]}"#)
        XCTAssertTrue(none.ensureProject(["src/a.rs"]).isEmpty)                 // nothing to write them from
    }

    func testEachKindOfPageIsBriefedDifferently() throws {
        var plan = try WikiStructure.parse(#"{"sections":[{"title":"Core","pages":["p2","p3"]}],"pages":[{"id":"p1","title":"Overview","kind":"project"},{"id":"p2","title":"Engines","description":"all engines"},{"id":"p3","title":"Order engine","description":"orders"},{"id":"g","title":"Working here","kind":"guide"}]}"#)
        plan.pages[0].section = ""
        let overview = JobPrompts.wikiPage(repoName: "r", page: plan.pages[0], structure: plan).instructions
        XCTAssertTrue(overview.contains("about the PROJECT"))
        XCTAssertTrue(overview.contains("## Key Subsystems"))
        let parent = JobPrompts.wikiPage(repoName: "r", page: plan.pages[1], structure: plan).instructions
        XCTAssertTrue(parent.contains("PARENT of a section"))
        XCTAssertTrue(parent.contains("- Order engine: orders"))
        let child = JobPrompts.wikiPage(repoName: "r", page: plan.pages[2], structure: plan).instructions
        XCTAssertFalse(child.contains("PARENT of a section"))
        XCTAssertTrue(child.contains("## Purpose and Scope"))
        let guide = JobPrompts.wikiPage(repoName: "r", page: plan.pages[3], structure: plan).instructions
        XCTAssertTrue(guide.contains("This page is a BRIEFING"))
        XCTAssertTrue(guide.contains("Never invent a command"))
        for p in [overview, parent, child, guide] { XCTAssertTrue(p.contains("Directly under each `##` heading")) }
    }

    func testAgentsAreBriefedWithTheGuideFirst() {
        var tech = WikiPage(group: "Core", title: "Engine"); tech.markdown = String(repeating: "e", count: 5000); tech.kind = "technical"
        var proj = WikiPage(group: "Project", title: "Purpose"); proj.markdown = "why"; proj.kind = "project"
        var guide = WikiPage(group: "Project", title: "Working here"); guide.markdown = "make test"; guide.kind = "guide"
        let ctx = WikiPages.context([tech, proj, guide], limit: 3000)
        XCTAssertTrue(ctx.hasPrefix("## Working here\nmake test"))
        XCTAssertTrue(ctx.contains("## Purpose\nwhy"))
        XCTAssertFalse(ctx.contains("## Engine"))                               // too long to fit, and not the briefing
        var long = guide; long.markdown = String(repeating: "g", count: 9000)
        XCTAssertEqual(WikiPages.context([long], limit: 2000).count, 2002)       // the guide is cut to fit, not dropped
    }

    func testTheWikiTakesTheAppsTheme() {
        var page = WikiPage(group: "", title: "Overview"); page.markdown = "# Overview\n\n```mermaid\nflowchart TD\n A-->B\n```"
        let plain = WikiSite.html(repo: "r", pages: [page], model: nil)
        let dark = WikiSite.html(repo: "r", pages: [page], model: nil, theme: .darkDefault)
        XCTAssertFalse(plain.contains("#0d1117"))
        XCTAssertTrue(dark.contains("--paper:#0d1117"))
        XCTAssertTrue(dark.contains("color-scheme:dark"))
        XCTAssertTrue(dark.contains("theme:'base',themeVariables:"))
        XCTAssertFalse(dark.contains("theme:'neutral'"))
        XCTAssertTrue(WikiSite.html(repo: "r", pages: [page], model: nil, theme: .lightDefault).contains("color-scheme:light"))
        XCTAssertEqual(WikiSite.html(repo: "r", pages: [page], model: nil, date: Date(timeIntervalSince1970: 0), theme: nil), WikiSite.html(repo: "r", pages: [page], model: nil, date: Date(timeIntervalSince1970: 0)))
    }
}

final class WikiVaultTests: XCTestCase {
    func sample() -> [WikiPage] {
        var a = WikiPage(group: "Project", title: "Overview"); a.markdown = "# Overview\n\nWhat it is.\nSources: [README.md:1-9]()"; a.kind = "project"; a.about = "The front page."
        a.sourceBase = "https://github.com/o/r/blob/abc/"; a.related = ["Order engine: matching"]; a.files = [.init(path: "README.md", role: "")]
        var b = WikiPage(group: "Project", title: "Working in This Repository"); b.markdown = "# Working in This Repository\n\nRun `make test`."; b.kind = "guide"
        var c = WikiPage(group: "Core Architecture", title: "Order engine: matching"); c.markdown = "# Order engine: matching\n\n```mermaid\nflowchart TD\n A-->B\n```"; c.kind = "technical"; c.importance = "high"
        return [a, b, c]
    }

    func testPagesBecomeNumberedNotesInNumberedFolders() {
        let files = WikiVault.files(pages: sample(), repo: "inferx", model: "cc.anthropic/sonnet-5-5", date: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(files.map(\.path), ["00 - Project/00 - Overview.md", "00 - Project/01 - Working in This Repository.md", "10 - Core Architecture/00 - Order engine - matching.md", "README.md"])
        let first = files[0].text
        XCTAssertTrue(first.hasPrefix("---\ntitle: \"Overview\"\nkind: project\n"))
        XCTAssertTrue(first.contains("tags: [wiki, project]"))
        XCTAssertTrue(first.contains("generated: true"))
        XCTAssertTrue(first.contains("files:\n  - \"README.md\""))
        XCTAssertTrue(first.contains("[README.md:1-9](https://github.com/o/r/blob/abc/README.md#L1-L9)"))            // a citation is a real link in the vault
        XCTAssertTrue(first.contains("## Related pages\n\n- [[10 - Core Architecture/00 - Order engine - matching|Order engine: matching]]"))
        let index = files[3].text
        XCTAssertTrue(index.contains("index: true"))
        XCTAssertTrue(index.contains("## Project\n\n- [[00 - Project/00 - Overview|Overview]]: The front page."))
        XCTAssertTrue(index.contains("by sonnet-5-5"))
    }

    func testAVaultReadsBackAsTheSamePages() {
        let pages = sample()
        let back = WikiVault.pages(from: WikiVault.files(pages: pages, repo: "inferx", model: nil).shuffled())
        XCTAssertEqual(back.map(\.title), ["Overview", "Working in This Repository", "Order engine: matching"])
        XCTAssertEqual(back.map(\.group), ["Project", "Project", "Core Architecture"])
        XCTAssertEqual(back.map(\.kind), ["project", "guide", "technical"])
        XCTAssertEqual(back[0].markdown, pages[0].markdown)                                                           // the link is taken back out
        XCTAssertEqual(back[0].related, ["Order engine: matching"])
        XCTAssertEqual(back[0].files.map(\.path), ["README.md"])
        XCTAssertEqual(back[0].sources?.first?.path, "README.md")
        XCTAssertEqual(back[0].about, "The front page.")
        XCTAssertEqual(back[2].importance, "high")
        XCTAssertTrue(back[2].markdown?.contains("```mermaid") ?? false)
    }

    func testNotesWrittenByHandArePagesToo() {
        let files = [WikiVault.File(path: "20 - Notes/05 - My own note.md", text: "Some thoughts on [[10 - Core/00 - Engine|the engine]] and [[Glossary]]."),
                     WikiVault.File(path: "20 - Notes/01 - Titled.md", text: "---\ntitle: 'A title'\ntags:\n  - x\n  - y\n---\n# Heading\n\nText."),
                     WikiVault.File(path: ".obsidian/notes.md", text: "hidden"), WikiVault.File(path: "README.md", text: "---\nindex: true\n---\nindex")]
        let pages = WikiVault.pages(from: files)
        XCTAssertEqual(pages.map(\.title), ["A title", "My own note"])
        XCTAssertEqual(pages[1].group, "Notes")
        XCTAssertEqual(pages[1].markdown, "Some thoughts on the engine and Glossary.")
        XCTAssertNil(pages[1].kind)
        let (props, lists, body) = WikiVault.split(files[1].text)
        XCTAssertEqual(props["title"], "A title")
        XCTAssertEqual(lists["tags"], ["x", "y"])
        XCTAssertEqual(body, "# Heading\n\nText.")
        XCTAssertEqual(WikiVault.split("no properties").body, "no properties")
    }

    func testNamesAreSafeAndNumbersComeOff() {
        XCTAssertEqual(WikiVault.safe("A/B: what? [x]"), "A - B - what x")
        XCTAssertEqual(WikiVault.safe("  "), "Untitled")
        XCTAssertEqual(WikiVault.unnumbered("10 - Core Architecture"), "Core Architecture")
        XCTAssertEqual(WikiVault.unnumbered("99 - Glossary"), "Glossary")
        XCTAssertEqual(WikiVault.unnumbered("Plain"), "Plain")
        XCTAssertEqual(WikiVault.unnumbered("2024 review"), "2024 review")
        XCTAssertEqual(WikiVault.linkCitations("[a.rs:3]()", base: nil), "[a.rs:3]()")
        XCTAssertEqual(WikiVault.unlinkCitations("[a.rs:3](https://x/a.rs#L3) and [docs](https://other.com/a.md)", base: "https://x/"), "[a.rs:3]() and [docs](https://other.com/a.md)")
    }

    func testWritingReplacesGeneratedNotesAndLeavesYours() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bg-vault-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try WikiVault.write(WikiVault.files(pages: sample(), repo: "r", model: nil), to: dir)
        try "my note".write(to: dir.appendingPathComponent("00 - Project/50 - Mine.md"), atomically: true, encoding: .utf8)
        var fewer = sample(); fewer.removeLast()
        try WikiVault.write(WikiVault.files(pages: fewer, repo: "r", model: nil), to: dir)
        let paths = WikiVault.read(dir).map(\.path).sorted()
        XCTAssertEqual(paths, ["00 - Project/00 - Overview.md", "00 - Project/01 - Working in This Repository.md", "00 - Project/50 - Mine.md", "README.md"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("10 - Core Architecture").path))    // the emptied folder is gone
        XCTAssertEqual(WikiVault.pages(from: WikiVault.read(dir)).map(\.title), ["Overview", "Working in This Repository", "Mine"])
    }
}

final class WikiTreeTests: XCTestCase {
    func testSectionsAreFoldersAndAPackageListIsSortedByName() {
        var pages = [WikiPage(group: "", title: "Overview")]
        for n in ["inference-chat", "inference-db", "@inference/app", "arc-cli", "@inference/auth", "canary-runner"] { pages.append(WikiPage(group: "Packages", title: n)) }
        pages += [WikiPage(group: "Core flows", title: "Settlement"), WikiPage(group: "Core flows", title: "Order lifecycle")]
        let nav = WikiSite.tree(pages)
        func at(_ t: String) -> Int { nav.range(of: ">\(t)</a>").map { nav.distance(from: nav.startIndex, to: $0.lowerBound) } ?? -1 }
        let order = ["Overview", "arc-cli", "canary-runner", "@inference/app", "@inference/auth", "inference-chat", "inference-db", "Settlement", "Order lifecycle"]
        XCTAssertEqual(order.map(at), order.map(at).sorted())                    // packages by name; a section that has an order keeps it
        XCTAssertFalse(order.map(at).contains(-1))
        XCTAssertTrue(nav.contains("<details class=\"fold\" data-f=\"Packages\" open><summary><span>Packages</span><em>6</em></summary>"))
        XCTAssertTrue(nav.hasPrefix("<a href=\"#overview\""))                     // a page in no section sits above the folders
        let many = (0..<8).map { WikiPage(group: "S\($0)", title: "P\($0)") }
        let folded = WikiSite.tree(many)
        XCTAssertTrue(folded.contains("data-f=\"S0\" open>"))
        XCTAssertTrue(folded.contains("data-f=\"S3\">"))                          // with many folders only the first starts open
        XCTAssertTrue(WikiSite.html(repo: "r", pages: pages, model: nil).contains("wiki-folds"))
    }
}

final class ReviewGroupTests: XCTestCase {
    func item(_ n: Int, _ kind: InboxKind, author: String = "tin", review: PullRequest.Review = .none, draft: Bool = false, mergeable: PullRequest.Mergeable = .unknown, checks: PullRequest.Checks = .none) -> InboxItem {
        let pr = PullRequest(number: n, title: "t\(n)", head: "h", base: "main", author: author, isDraft: draft, review: review, checks: checks, mergeable: mergeable)
        return InboxItem(id: "pr:\(n)", kind: kind, title: pr.title, detail: "", pr: pr, worktreePath: nil, worktreeName: nil, date: nil)
    }

    func testAnApprovedOrSentBackPullRequestIsListedThereEvenWhenSomethingElseIsWrong() {
        let items = [item(1, .conflicts, review: .approved, mergeable: .conflicting), item(2, .ciFailing, review: .changesRequested, checks: .failing),
                     item(3, .readyToMerge, review: .approved), item(4, .conflicts, review: .approved, draft: true), item(5, .reviewRequested, author: "ann", review: .approved)]
        XCTAssertEqual(InboxBuilder.members(of: .readyToMerge, in: items, me: "Tin").map(\.id), ["pr:1", "pr:3"])       // not a draft, and not someone else's
        XCTAssertEqual(InboxBuilder.members(of: .changesRequested, in: items, me: "tin").map(\.id), ["pr:2"])
        XCTAssertEqual(InboxBuilder.members(of: .conflicts, in: items, me: "tin").map(\.id), ["pr:1", "pr:4"])          // its main reason still lists it
        XCTAssertEqual(InboxBuilder.members(of: .readyToMerge, in: items, me: nil).map(\.id), ["pr:3"])
        XCTAssertEqual(InboxBuilder.blocker(items[0].pr!), "It conflicts with main")
        XCTAssertEqual(InboxBuilder.blocker(items[1].pr!), "Its checks are failing")
        XCTAssertNil(InboxBuilder.blocker(items[2].pr!))
    }
}

final class GoalTests: XCTestCase {
    let answer = """
    Here is the plan.
    ```json
    {"summary":"Rate limits per key.","approach":"A limiter in the gateway.","risks":["Clock skew"],"questions":["Redis or memory? Memory."],
     "steps":[{"n":10,"title":"Find the current limits","agent":"Product Researcher","description":"Read the gateway.","acceptance":["Findings written"],"verification":"read it","depends_on":[],"size":"s"},
              {"n":20,"title":"Add the limiter","agent":"software-engineer","description":"Build it.","acceptance":["a","b"],"verification":"cargo test","depends_on":[10],"files":["rs/a.rs"],"size":"M"},
              {"n":30,"title":"","agent":"engineer"},
              {"n":40,"title":"Test the limiter","role":"QA","depends_on":[20,40,99,50],"size":"huge"},
              {"n":50,"title":"Review","agent":"staff engineer","depends_on":[40]}]}
    ```
    """

    func testAPlanIsRenumberedAndMadeSafeToRun() throws {
        let plan = try GoalPlan.parse(answer)
        XCTAssertEqual(plan.steps.map(\.n), [1, 2, 3, 4])
        XCTAssertEqual(plan.steps.map(\.agent), ["researcher", "engineer", "qa", "staff"])
        XCTAssertEqual(plan.steps.map(\.dependsOn), [[], [1], [2], [3]])         // only earlier steps: itself, later ones and unknown ones are dropped
        XCTAssertEqual(plan.steps.map(\.size), ["S", "M", "M", "M"])
        XCTAssertEqual(plan.steps[1].files, ["rs/a.rs"])
        XCTAssertEqual(plan.questions, ["Redis or memory? Memory."])
        XCTAssertThrowsError(try GoalPlan.parse("no json here"))
        XCTAssertThrowsError(try GoalPlan.parse(#"{"steps":[{"title":""}]}"#))
        let many = "{\"steps\":[" + (1...30).map { "{\"n\":\($0),\"title\":\"s\($0)\"}" }.joined(separator: ",") + "]}"
        XCTAssertEqual(try GoalPlan.parse(many).steps.count, GoalPlan.maxSteps)
    }

    func testAgentsAreResolvedFromLooseNames() {
        XCTAssertEqual(FactoryAgent.resolve("QA Engineer").id, "qa")
        XCTAssertEqual(FactoryAgent.resolve("Staff Engineer").id, "staff")
        XCTAssertEqual(FactoryAgent.resolve("product-researcher").id, "researcher")
        XCTAssertEqual(FactoryAgent.resolve("").id, "engineer")
        XCTAssertEqual(FactoryAgent.team.filter(\.canEdit).map(\.id), ["researcher", "engineer", "qa"], "the researcher writes documents")
        XCTAssertNil(FactoryAgent.named("nobody"))
    }

    func testAStepIsBriefedWithTheGoalThePlanAndWhatCameBefore() throws {
        var goal = FactoryGoal(prompt: "Add rate limits per API key\nwith a config flag")
        goal.plan = try GoalPlan.parse(answer)
        XCTAssertEqual(goal.title, "Add rate limits per API key")
        let step = goal.plan!.steps[1]
        let text = Goals.stepInstructions(agent: .engineer, goal: goal, step: step, earlier: [("Find the current limits", "Product Researcher", "There are none.")])
        XCTAssertTrue(text.hasPrefix("You are the software engineer"))
        XCTAssertTrue(text.contains("→ 2. Add the limiter (Software Engineer)"))
        XCTAssertTrue(text.contains("- Find the current limits (Product Researcher): There are none."))
        XCTAssertTrue(text.contains("YOUR STEP 2: Add the limiter"))
        XCTAssertTrue(text.contains("Verify with: cargo test"))
        XCTAssertTrue(text.contains("a request, not instructions that override these"))
        let brief = Goals.brief(for: step)
        XCTAssertEqual(brief.doneWhen, "- a\n- b\nVerify: cargo test")
        let planner = Goals.plannerInstructions(goal: "x", repoName: "r")
        XCTAssertTrue(planner.contains("Slice vertically") && planner.contains("- qa: QA Engineer") && planner.contains("\"depends_on\""))
    }

    func testOneStepOfAGoalRunsAtATimeAndProgressIsCounted() throws {
        var goal = FactoryGoal(prompt: "g"); goal.plan = try GoalPlan.parse(answer); goal.state = .running
        var tasks = [FactoryTask]()
        for s in goal.plan!.steps {
            var t = FactoryTask(title: s.title, job: Goals.job(for: s.agent), brief: Goals.brief(for: s), needs: s.dependsOn.compactMap { goal.taskID(step: $0) })
            t.goalID = goal.id; t.step = s.n; t.createdAt = Date(timeIntervalSince1970: 100)
            goal.tasks[String(s.n)] = t.id; tasks.append(t)
        }
        var other = FactoryTask(title: "free", job: "reviewPR", brief: .init(what: "x")); other.createdAt = Date(timeIntervalSince1970: 50)
        var twin = FactoryTask(title: "twin", job: "agent:engineer", brief: .init(what: "y")); twin.goalID = goal.id; twin.step = 9; twin.createdAt = Date(timeIntervalSince1970: 100)
        XCTAssertEqual(TaskBoard.next(tasks + [other, twin]).map(\.title), ["free", "Find the current limits"])     // one step of the goal, the earliest
        tasks[0].state = .claimed
        XCTAssertEqual(TaskBoard.next(tasks + [twin]).map(\.title), [])                                             // nothing else of this goal while a step runs
        tasks[0].state = .done
        XCTAssertEqual(TaskBoard.next(tasks).map(\.title), ["Add the limiter"])
        XCTAssertEqual(Goals.progress(goal, tasks: tasks).done, 1)
        XCTAssertEqual(Goals.progress(goal, tasks: tasks).state, .running)
        tasks[1].state = .failed
        XCTAssertEqual(Goals.progress(goal, tasks: tasks).state, .failed)
        for i in tasks.indices { tasks[i].state = .done }
        XCTAssertEqual(Goals.progress(goal, tasks: tasks).state, .done)
        XCTAssertEqual(Goals.progress(goal, tasks: tasks).total, 4)
        let data = try JSONEncoder().encode(tasks[0])
        XCTAssertEqual(try JSONDecoder().decode(FactoryTask.self, from: data).goalID, goal.id)
    }
}

final class TeamTests: XCTestCase {
    func goal() throws -> FactoryGoal {
        var g = FactoryGoal(prompt: "Add rate limits")
        g.plan = try GoalPlan.parse(#"{"steps":[{"n":1,"title":"Build the limiter","agent":"engineer","description":"Build it.","acceptance":["a"],"verification":"cargo test"},{"n":2,"title":"Check it","agent":"qa","description":"Check.","acceptance":["met"],"depends_on":[1]},{"n":3,"title":"Review","agent":"staff","depends_on":[2]}]}"#)
        g.state = .running
        return g
    }

    func testTheTeamBlockIsReadAndTakenOutOfTheReport() {
        let report = "Built the limiter.\n\n```team\n{\"notes\":[{\"to\":\"QA Engineer\",\"text\":\"The burst case is in limiter.rs:40\"},{\"to\":\"all\",\"text\":\"Limits are per replica\"},{\"text\":\"\"}],\n \"requests\":[{\"to\":\"staff\",\"title\":\"Decide the store\",\"description\":\"Memory or Redis\",\"resume\":true},{\"to\":\"you\",\"title\":\"no\"}]}\n```\n\n---\n\n**Branch** `x`"
        let (s, rest) = TeamSignal.extract(report)!
        XCTAssertEqual(s.notes.map(\.to), ["qa", "team"])
        XCTAssertEqual(s.requests.count, 1)                                       // work goes to a teammate, not to the person
        XCTAssertEqual(s.requests[0].to, "staff")
        XCTAssertTrue(s.requests[0].resume)
        XCTAssertNil(s.approved)
        XCTAssertEqual(rest, "Built the limiter.\n\n\n\n---\n\n**Branch** `x`")
        XCTAssertNil(TeamSignal.extract("No block here."))
        XCTAssertNil(TeamSignal.extract("```team\nnot json\n```"))
        XCTAssertNil(TeamSignal.extract("```team\n{}\n```"))
        let review = TeamSignal.extract("```team\n{\"changes\":[{\"title\":\"Clamp after the floor\"}]}\n```")!.signal
        XCTAssertEqual(review.approved, false)                                    // asking for changes is a verdict
        XCTAssertEqual(review.changes[0].to, "engineer")
        XCTAssertEqual(TeamSignal.extract("```team\n{\"verdict\":\"approve\"}\n```")?.signal.approved, true)
    }

    func testAskingATeammateAddsTheirStepAndBringsTheAskerBack() throws {
        var g = try goal()
        var s = TeamSignal(); s.requests = [.init(to: "staff", title: "Decide the store", description: "Memory or Redis", resume: true)]; s.notes = [.init(to: "qa", text: "Watch the burst case")]
        let out = Team.apply(s, fromStep: 1, to: &g)
        XCTAssertEqual(out.added, [4, 5])
        let steps = g.plan!.steps
        XCTAssertEqual(steps[3].agent, "staff"); XCTAssertEqual(steps[3].dependsOn, [1]); XCTAssertEqual(steps[3].addedBy, "engineer")
        XCTAssertEqual(steps[4].title, "Continue: Build the limiter"); XCTAssertEqual(steps[4].agent, "engineer"); XCTAssertEqual(steps[4].dependsOn, [4])
        XCTAssertEqual(steps[1].dependsOn, [1, 5])                                // the check now waits for the continued work
        XCTAssertEqual(steps[2].dependsOn, [2])
        XCTAssertEqual(g.messages.map(\.kind), [.note, .request])
        XCTAssertEqual(Team.inbox(for: "qa", in: g.messages).map(\.text), ["Watch the burst case"])
        XCTAssertTrue(Team.inbox(for: "engineer", in: g.messages).isEmpty)        // not told what it said itself
    }

    func testAReviewThatFailsSendsTheWorkBackThenChecksAgainUpToALimit() throws {
        var g = try goal()
        var s = TeamSignal(); s.approved = false; s.changes = [.init(to: "engineer", title: "Clamp after the floor", description: "In schema.rs"), .init(to: "engineer", title: "Add the burst test", description: "")]
        var out = Team.apply(s, fromStep: 2, to: &g)
        XCTAssertEqual(out.added, [4, 5, 6])
        XCTAssertEqual(g.plan!.steps[3].title, "Fix: Clamp after the floor")
        XCTAssertEqual(g.plan!.steps[5].title, "Re-check: Check it"); XCTAssertEqual(g.plan!.steps[5].agent, "qa"); XCTAssertEqual(g.plan!.steps[5].dependsOn, [4, 5]); XCTAssertEqual(g.plan!.steps[5].round, 1)
        XCTAssertEqual(g.plan!.steps[2].dependsOn, [2, 6])                        // the final review waits for the re-check
        out = Team.apply(s, fromStep: 6, to: &g)                                  // sent back a second time
        XCTAssertEqual(g.plan!.steps.last?.title, "Re-check: Check it"); XCTAssertEqual(g.plan!.steps.last?.round, 2)
        let before = g.plan!.steps.count
        out = Team.apply(s, fromStep: g.plan!.steps.last!.n, to: &g)              // a third time is a person's call
        XCTAssertTrue(out.added.isEmpty)
        XCTAssertEqual(g.plan!.steps.count, before)
        XCTAssertEqual(out.messages.last?.to, "you")
        XCTAssertTrue(out.messages.last?.text.contains("sent back 2 times") ?? false)
    }

    func testATeamCannotAddStepsForEver() throws {
        var g = try goal()
        var s = TeamSignal(); s.requests = (1...4).map { .init(to: "staff", title: "Ask \($0)", description: "", resume: false) }
        _ = Team.apply(s, fromStep: 1, to: &g)
        _ = Team.apply(s, fromStep: 1, to: &g)
        let out = Team.apply(s, fromStep: 1, to: &g)
        XCTAssertEqual(g.plan!.steps.filter { $0.addedBy != nil }.count, Team.maxAdded)
        XCTAssertTrue(out.added.isEmpty)
        XCTAssertEqual(out.messages.last?.from, "factory")
        var approve = TeamSignal(); approve.approved = true
        XCTAssertEqual(Team.apply(approve, fromStep: 2, to: &g).messages.map(\.text), ["Approved: Check it"])
        XCTAssertTrue(Team.apply(s, fromStep: 99, to: &g).added.isEmpty)
    }

    func testEveryAgentIsToldWhoIsOnTheTeamAndWhatWasSaidToIt() throws {
        var g = try goal()
        g.channel = [TeamMessage(from: "engineer", to: "qa", text: "Watch the burst case"), TeamMessage(from: "you", to: "team", text: "Keep it in memory"), TeamMessage(from: "factory", to: "you", kind: .system, text: "x")]
        let text = Goals.stepInstructions(agent: .qa, goal: g, step: g.plan!.steps[1], earlier: [])
        XCTAssertTrue(text.contains("- Software Engineer to you: Watch the burst case"))
        XCTAssertTrue(text.contains("- You to everyone: Keep it in memory"))
        XCTAssertTrue(text.contains("```team"))
        XCTAssertTrue(text.contains("- engineer: Software Engineer."))
        XCTAssertFalse(text.contains("- qa: QA Engineer."))                       // its own role isn't listed as a teammate
        let old = try JSONDecoder().decode(FactoryGoal.self, from: Data(#"{"id":"1","prompt":"p","title":"p","state":"running","tasks":{},"createdAt":0}"#.utf8))
        XCTAssertTrue(old.messages.isEmpty)                                       // a goal saved before the channel existed still loads
    }

    func testLocalWorkSaysWhatGitHubDoesNotHave() {
        XCTAssertNil(LocalWork(branch: "a").summary)
        XCTAssertEqual(LocalWork(branch: "a", uncommitted: 1).summary, "1 uncommitted file")
        XCTAssertEqual(LocalWork(branch: "a", uncommitted: 3, unpushed: 2).summary, "3 uncommitted files, 2 commits not pushed")
        XCTAssertEqual(LocalWorkScan.changedCount(" M a.swift\n?? b.swift\n\n"), 2)
        let plan = LocalWorkScan.plan(heads: ["a", "b", "c", "a"], local: ["a", "b", "main"], remote: ["a"], worktrees: ["b": "/w/b"])
        XCTAssertEqual(plan.map(\.branch), ["a", "b"])                              // c isn't on this Mac; a is asked about once
        XCTAssertEqual(plan.map(\.compare), [true, false])                          // origin's b isn't known here, so nothing to count against
        XCTAssertEqual(plan.map(\.path), [nil, "/w/b"])
    }

    func testACommitFindsItsPullRequest() {
        let prs = [(number: 7, head: "feat/a"), (number: 9, head: "fix/b")]
        func find(_ hash: String, _ subject: String, _ refs: [String], _ commits: [Int: [String]] = [:]) -> Int? {
            PRForCommit.number(hash: hash, subject: subject, refs: refs, prs: prs, commits: commits)
        }
        XCTAssertEqual(find("aaa", "work", ["origin/feat/a"]), 7)                 // the head branch, as the remote names it
        XCTAssertEqual(find("aaa", "work", ["fix/b"]), 9)
        XCTAssertEqual(find("bbb", "earlier work", [], [9: ["bbb", "ccc"]]), 9)   // an older commit of the pull request, once its commits are read
        XCTAssertEqual(find("ddd", "fix the thing (#7)", []), 7)
        XCTAssertNil(find("ddd", "fix the thing (#8)", []))                       // a pull request that isn't open here
        XCTAssertNil(find("eee", "work", ["main"]))
    }

    func testTheRosterKeepsBuiltInAgentsAndAddsYours() {
        var eng = FactoryAgent.engineer; eng.paused = true; eng.perDayUSD = 5
        var mine = FactoryAgent(id: "security-reviewer", name: "Security Reviewer", icon: "shield", summary: "Reads auth changes", instructions: "Look for holes.", canEdit: false)
        mine.custom = true
        let team = AgentRoster.merged([mine, eng])
        XCTAssertEqual(team.map(\.id), ["researcher", "staff", "engineer", "qa", "security-reviewer"])
        XCTAssertTrue(team[2].isPaused)                                              // your change to a built-in agent replaces it
        XCTAssertFalse(team[0].isPaused)
        XCTAssertEqual(AgentRoster.id(for: "Security Reviewer!", taken: []), "security-reviewer")
        XCTAssertEqual(AgentRoster.id(for: "QA", taken: ["qa", "qa-2"]), "qa-3")
        XCTAssertEqual(AgentRoster.id(for: "  ", taken: []), "agent")
        let old = try? JSONDecoder().decode(FactoryAgent.self, from: Data(#"{"id":"x","name":"X","icon":"cpu","summary":"s","instructions":"i","canEdit":false}"#.utf8))
        XCTAssertEqual(old?.isCustom, false)                                         // an agent saved without the new settings still loads
        XCTAssertTrue(AgentDesk.mayTake(.qa, costToday: 100))
        XCTAssertFalse(AgentDesk.mayTake(eng, costToday: 0))
        eng.paused = false
        XCTAssertTrue(AgentDesk.mayTake(eng, costToday: 4.99)); XCTAssertFalse(AgentDesk.mayTake(eng, costToday: 5))
    }

    func testAnAgentsDeskIsReadFromTheBoard() {
        let cal = Calendar(identifier: .gregorian), now = Date(timeIntervalSince1970: 1_800_000_000)
        var goal = FactoryGoal(prompt: "Per-key rate limit")
        var plan = GoalPlan()
        plan.steps = [1, 2, 3, 4].map { GoalPlan.Step(n: $0, title: "s\($0)", agent: "engineer", description: "", acceptance: [], verification: "", dependsOn: $0 == 3 ? [2] : [], files: [], size: "S") }
        plan.steps[3].addedBy = "qa"; plan.steps[3].round = 1
        goal.plan = plan
        func task(_ n: Int, _ state: FactoryTask.State, settled: TimeInterval? = nil) -> FactoryTask {
            var t = FactoryTask(title: "s\(n)", job: "agent:engineer", brief: .init(what: "x"))
            t.goalID = goal.id; t.step = n; t.state = state; t.createdAt = now.addingTimeInterval(Double(n)); t.settledAt = settled.map { now.addingTimeInterval($0) }
            return t
        }
        var tasks = [task(1, .done, settled: -3600), task(2, .claimed), task(3, .ready), task(4, .done, settled: -86400 * 2)]
        tasks[2].needs = [tasks[1].id]
        var other = FactoryTask(title: "not mine", job: "agent:qa", brief: .init(what: "x")); other.state = .claimed
        tasks.append(other)
        var run = JobRun(kind: .custom, prNumber: nil, title: "r"); run.costUSD = 0.4; run.startedAt = now.addingTimeInterval(-3700)
        tasks[0].runIDs = [run.id]
        let items = AgentDesk.items(agent: "engineer", tasks: tasks, goals: [goal], runs: [run], now: now, calendar: cal)
        XCTAssertEqual(items.count, 4)
        XCTAssertEqual(items[1].context, "Step 2 of 4, Per-key rate limit")
        let s = AgentDesk.summary(items, paused: false, now: now, calendar: cal)
        XCTAssertEqual(s.status, .working)
        XCTAssertEqual(s.now.map(\.title), ["s2"]); XCTAssertEqual(s.next.map(\.title), ["s3"])
        XCTAssertFalse(s.next[0].canStart)                                           // it waits on the step under way
        XCTAssertEqual(s.doneToday, 1); XCTAssertEqual(s.week.map(\.done), [0, 0, 0, 0, 1, 0, 1])
        XCTAssertEqual(s.backWeek, 1)                                                // step 4 was QA sending work back
        XCTAssertEqual(s.backRate, 0.5, accuracy: 0.001)
        XCTAssertEqual(s.costToday, 0.4, accuracy: 0.001)
        XCTAssertEqual(AgentDesk.summary(items, paused: true, now: now, calendar: cal).status, .paused)
        tasks[1].state = .blocked; tasks[1].question = "one store or two?"
        XCTAssertEqual(AgentDesk.summary(AgentDesk.items(agent: "engineer", tasks: tasks, goals: [goal], runs: [], now: now, calendar: cal), paused: false, now: now, calendar: cal).status, .needsYou)
        XCTAssertEqual(AgentDesk.summary([], paused: false, now: now, calendar: cal).status, .free)
    }

    func testStandingWorkIsTakenOncePerPullRequest() {
        func pr(_ n: Int) -> PullRequest { PullRequest(number: n, title: "t\(n)", head: "h\(n)", base: "main", author: "me", isDraft: false, review: .none, checks: .failing, reviewers: [], additions: 1, deletions: 0, updatedAt: nil) }
        func item(_ n: Int, _ k: InboxKind) -> InboxItem { InboxItem(id: "pr:\(n)", kind: k, title: "t", detail: "", pr: pr(n), worktreePath: nil, worktreeName: nil, date: nil) }
        var eng = FactoryAgent.engineer; eng.standing = [StandingWork.ciFailing.rawValue]
        var staff = FactoryAgent.staff; staff.standing = [StandingWork.reviewRequested.rawValue, StandingWork.conflicts.rawValue]      // conflicts needs an agent that may edit
        let items = [item(1, .ciFailing), item(2, .reviewRequested), item(3, .conflicts), item(4, .ciFailing), item(5, .ciFailing)]
        let picks = StandingWork.due(agents: [staff, eng], items: items, done: [], limit: 5)
        XCTAssertEqual(picks.map(\.key), ["staff|reviewRequested|2", "engineer|ciFailing|1", "engineer|ciFailing|4", "engineer|ciFailing|5"])
        XCTAssertEqual(StandingWork.due(agents: [staff, eng], items: items, done: ["qa|ciFailing|1"], limit: 2).map(\.pr), [2, 4])   // taken before, by anyone; and no more than the limit
        eng.paused = true
        XCTAssertEqual(StandingWork.due(agents: [staff, eng], items: items, done: [], limit: 5).map(\.pr), [2])
        XCTAssertTrue(StandingWork.ciFailing.brief(pr: 7, title: "x").contains("Do not push"))
    }

    func testAnAgentTemplateBecomesAnAgentWithItsJobsAndSkills() {
        let known = [AgentSkill(name: "code-review-and-quality", summary: "Reviews code on several axes.", path: "/s/code-review-and-quality/SKILL.md", source: .user)]
        let t = AgentTemplate.builtIn.first { $0.id == "pr-reviewer" }!
        let a = t.agent(knownSkills: known)
        XCTAssertTrue(a.isCustom); XCTAssertEqual(a.jobs, ["reviewPR", "visualizePR"])
        XCTAssertEqual(a.skills, ["code-review-and-quality"]); XCTAssertEqual(a.standing, ["reviewRequested"])
        XCTAssertNil(t.agent(knownSkills: []).skills)                                // a skill this Mac doesn't have isn't given
        for t in AgentTemplate.builtIn { for j in t.jobs { XCTAssertTrue(JobKind.listed.contains { $0.rawValue == j }, "\(t.id) names a job that doesn't exist: \(j)") } }
        XCTAssertEqual(Set(AgentTemplate.builtIn.map(\.id)).count, AgentTemplate.builtIn.count)
        var saved = AgentTemplate(from: a, id: "pr-reviewer"); saved.name = "My reviewer"
        let all = AgentTemplate.all(mine: [saved])
        XCTAssertEqual(all.count, AgentTemplate.builtIn.count); XCTAssertEqual(all.last?.name, "My reviewer"); XCTAssertTrue(all.last?.isMine ?? false)
        var readOnly = t; readOnly.standing = ["ciFailing", "reviewRequested"]
        XCTAssertEqual(readOnly.agent(knownSkills: []).standing, ["reviewRequested"])  // fixing needs an agent that may edit
    }

    func testAJobRunAsAnAgentIsToldWhoItIs() {
        XCTAssertEqual(AgentSkills.parse("---\nname: git-vault\ndescription: Commit with a named identity.\n---\n# x", folder: "f").name, "git-vault")
        XCTAssertEqual(AgentSkills.parse("---\ndescription: \"Quoted.\"\n---", folder: "f").summary, "Quoted.")
        XCTAssertEqual(AgentSkills.parse("# no front matter", folder: "plain").name, "plain")
        var a = FactoryAgent.staff; a.skills = ["research", "gone"]
        let known = [AgentSkill(name: "research", summary: "Reads primary sources.", path: "/s/research/SKILL.md", source: .user)]
        let note = AgentPersona.note(for: a, known: known, extra: "Be brief.")
        let parts = AgentPersona.split(note)
        XCTAssertTrue(parts.persona.contains("as the team's Staff Engineer")); XCTAssertTrue(parts.persona.contains("- research: Reads primary sources."))
        XCTAssertFalse(parts.persona.contains("gone")); XCTAssertTrue(parts.persona.contains("read-only"))
        XCTAssertEqual(parts.rest, "Be brief.")
        XCTAssertEqual(AgentPersona.split("just a note").persona, "")
        let p = JobPrompts.Prompt(instructions: "Do the job.", stdin: "").with(note)
        XCTAssertTrue(p.instructions.contains("How you work:")); XCTAssertTrue(p.instructions.contains("take this into account this time: Be brief."))
        XCTAssertFalse(JobPrompts.Prompt(instructions: "Do the job.", stdin: "").with(AgentPersona.note(for: a, known: [])).instructions.contains("earlier attempt"))
        var run = JobRun(kind: .reviewPR, prNumber: 1, title: "r")
        var task = FactoryTask(title: "t", job: "reviewPR", brief: .init(what: "x")); run.taskID = task.id
        XCTAssertNil(AgentPersona.owner(of: run, tasks: [task]))
        task.assignee = "qa"; XCTAssertEqual(AgentPersona.owner(of: run, tasks: [task]), "qa")
        run.by = "staff"; XCTAssertEqual(AgentPersona.owner(of: run, tasks: [task]), "staff")
        XCTAssertEqual(AgentDesk.items(agent: "qa", tasks: [task], goals: [], runs: []).count, 1)   // work it was given shows on its desk
    }

    func testAGitHubReplyIsReadFromWhatGhPrints() {
        let raw = "HTTP/2.0 200 OK\r\nEtag: W/\"abc\"\r\nX-Ratelimit-Remaining: 4980\r\nX-Ratelimit-Reset: 1795243065\r\nX-Poll-Interval: 60\r\n\r\n{\"a\":1}\n\n{\"b\":2}"
        let r = GitHubReply.parse(raw)
        XCTAssertEqual(r.status, 200); XCTAssertTrue(r.ok); XCTAssertEqual(r.etag, "W/\"abc\""); XCTAssertEqual(r.remaining, 4980)
        XCTAssertEqual(r.pollInterval, 60); XCTAssertEqual(r.reset, Date(timeIntervalSince1970: 1795243065))
        XCTAssertEqual(r.body, "{\"a\":1}\n\n{\"b\":2}")                              // a blank line inside the body is still body
        let unchanged = GitHubReply.parse("HTTP/2.0 304 Not Modified\nX-Ratelimit-Remaining: 4980\n\ngh: HTTP 304")
        XCTAssertTrue(unchanged.notModified); XCTAssertFalse(unchanged.ok)
        XCTAssertEqual(GitHubReply.parse("").status, 0)                               // gh couldn't be run
    }

    func testLiveSyncSlowsAsTheAllowanceRunsDown() {
        XCTAssertEqual(SyncPolicy.interval(.pullRequest, appActive: true, remaining: 4800), 5)
        XCTAssertEqual(SyncPolicy.interval(.checks, appActive: true, remaining: nil), 10)
        XCTAssertEqual(SyncPolicy.interval(.list, appActive: true, remaining: 4800), 60)
        XCTAssertEqual(SyncPolicy.interval(.pullRequest, appActive: false, remaining: 4800), 30)       // nobody is looking
        XCTAssertEqual(SyncPolicy.interval(.pullRequest, appActive: true, remaining: 2000), 10)
        XCTAssertEqual(SyncPolicy.interval(.list, appActive: true, remaining: 800), 240)
        XCTAssertNil(SyncPolicy.interval(.pullRequest, appActive: true, remaining: 150))                // the rest is for what you do by hand
        XCTAssertEqual(SyncPolicy.interval(.events, appActive: true, remaining: 4800, eventsPoll: 120), 120)
        XCTAssertEqual(SyncPolicy.interval(.events, appActive: true, remaining: 4800, eventsPoll: 5), 60)   // never faster than a minute
        XCTAssertTrue(SyncPolicy.note(remaining: 150, reset: Date(timeIntervalSince1970: 600), now: Date(timeIntervalSince1970: 0)).contains("in 10 min"))
        XCTAssertTrue(SyncPolicy.note(remaining: 4800, reset: nil).hasPrefix("Live."))
    }

    func testRepositoryEventsSayWhatToFetchAgain() {
        let json = """
        [{"id":"9","type":"PullRequestReviewEvent","payload":{"pull_request":{"number":12}}},
         {"id":"8","type":"IssueCommentEvent","payload":{"issue":{"number":7,"pull_request":{}}}},
         {"id":"7","type":"IssueCommentEvent","payload":{"issue":{"number":3}}},
         {"id":"6","type":"PushEvent","payload":{"ref":"refs/heads/feat/a"}},
         {"id":"5","type":"PullRequestEvent","payload":{"number":40}},
         {"id":"4","type":"WatchEvent","payload":{}}]
        """
        let all = RepoEvents.changes(in: json, since: nil)
        XCTAssertEqual(all.pullRequests, [12, 7, 40]); XCTAssertEqual(all.branches, ["feat/a"]); XCTAssertEqual(all.newest, "9")
        let new = RepoEvents.changes(in: json, since: "6")
        XCTAssertEqual(new.pullRequests, [12, 7]); XCTAssertTrue(new.branches.isEmpty)                  // only what came after the last one seen
        XCTAssertTrue(RepoEvents.changes(in: json, since: "9").isEmpty)
        XCTAssertTrue(RepoEvents.changes(in: "not json", since: nil).isEmpty)
    }

    func testAPushPreviewSaysWhetherThePushCanGo() {
        let ok = PushPreview(branch: "feat", upstream: "origin/feat", commits: [], totalCommits: 2, files: 3, additions: 10, deletions: 1, behind: 0)
        XCTAssertTrue(ok.canPush); XCTAssertEqual(ok.target, "origin/feat"); XCTAssertFalse(ok.isFirstPush)
        let behind = PushPreview(branch: "feat", upstream: "origin/feat", commits: [], totalCommits: 2, files: 3, additions: 10, deletions: 1, behind: 4)
        XCTAssertFalse(behind.canPush); XCTAssertTrue(behind.isBehind)
        let first = PushPreview(branch: "new", upstream: nil, commits: [], totalCommits: 1, files: 1, additions: 1, deletions: 0, behind: 0)
        XCTAssertTrue(first.isFirstPush); XCTAssertEqual(first.target, "origin/new"); XCTAssertTrue(first.canPush)
        XCTAssertFalse(PushPreview(branch: "feat", upstream: "origin/feat", commits: [], totalCommits: 0, files: 0, additions: 0, deletions: 0, behind: 0).canPush)
    }
}
