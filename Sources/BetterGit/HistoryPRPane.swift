import SwiftUI
import BetterGitCore

extension AppState {
    /// The open pull request this commit belongs to, if any.
    func pullRequest(forCommit c: Commit) -> PullRequest? {
        let n = PRForCommit.number(hash: c.hash, subject: c.subject, refs: c.refs.filter { $0.kind != .tag }.map(\.name),
                                   prs: pullRequests.map { (number: $0.number, head: $0.head) }, commits: prCommits.mapValues { $0.map(\.oid) })
        return n.flatMap { pullRequest($0) }
    }
}

/// History's side pane. A commit that belongs to an open pull request shows that pull request, as the same page you get when you open it,
/// fitted to the pane. The commit's own changes are one click away, and a commit with no pull request shows them directly.
struct HistoryDetail: View {
    @Environment(AppState.self) private var state
    let row: GraphRow?
    let files: [FileDiff]
    @AppStorage("historyShowsPR") private var showPR = true
    @State private var viewID = UUID()

    var body: some View {
        let commit = row?.commit
        if let commit, let pr = state.pullRequest(forCommit: commit) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    SegmentedTabs(items: [(value: true, title: "Pull request " + Theme.prNumber(pr.number)), (value: false, title: "Commit " + commit.shortHash)], selection: $showPR)
                    Spacer(minLength: 0)
                }.padding(.horizontal, 12).frame(height: 38)
                Rectangle().fill(Theme.line).frame(height: 1)
                if showPR { PRPage(pr: pr, viewID: viewID, embedded: true).id(pr.number) }
                else { CommitDetail(row: row, files: files) }
            }
            .frame(maxHeight: .infinity, alignment: .top).background(Theme.background)
        } else {
            CommitDetail(row: row, files: files)
        }
    }
}
