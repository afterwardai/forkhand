import SwiftUI
import BetterGitCore

/// The one place a pull request opens, from every page: a drawer on the right with the PR in full and every action on it
/// (run a job, scan, copy a brief for an agent, post, open the worktree) and a button to view it on GitHub.
struct PRDrawer: View {
    @Environment(AppState.self) private var state
    let pr: PullRequest
    let drawerID: UUID
    var isLast = true

    var body: some View {
        let item = state.inboxItems.first { $0.id == "pr:\(pr.number)" }
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                PRIcon(color: pr.isDraft ? Theme.mutedForeground : Theme.success, size: 15)
                Text("Pull request").font(Theme.Font.bodyStrong).foregroundStyle(Theme.mutedForeground).lineLimit(1).fixedSize().layoutPriority(0)
                Text(verbatim: Theme.prNumber(pr.number)).font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.faint).lineLimit(1).fixedSize()
                PostedIcons(pr: pr.number)
                Spacer(minLength: 8)
                if let u = pr.url ?? state.prURL(pr.number) {
                    Button { NSWorkspace.shared.open(u) } label: { Label("View on GitHub", systemImage: "arrow.up.right.square") }
                        .buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm)).help("Open this pull request on GitHub")
                }
                DrawerClose(id: drawerID, isLast: isLast)
            }
            .padding(.horizontal, 14).frame(height: 46).background(Theme.card)
            Rectangle().fill(Theme.line).frame(height: 1)
            JobBar(pr: pr, drawerID: drawerID)
            RelatedBar(pr: pr, drawerID: drawerID)
            PRDetailPane(item: item, pr: pr, onDismiss: item == nil ? nil : { if let item { state.dismiss(item) }; state.closeDrawer(drawerID) },
                         drawerID: drawerID)
                .id(pr.number)
            PRChat(pr: pr)
        }
        .background(Theme.background)
    }
}
