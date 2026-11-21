import SwiftUI
import ForkhandCore

/// Shown when an agent was refused commands that need a person's approval. A background run can't stop and ask, so it finishes without them;
/// this asks afterwards. The person can allow exactly those commands, or turn every permission check off ("YOLO"), and the job runs again.
struct ApprovalBar: View {
    @Environment(AppState.self) private var state
    let run: JobRun
    @State private var confirmYolo = false

    private var pr: PullRequest? { run.prNumber.flatMap { n in state.pullRequests.first { $0.number == n } } }
    private var canRun: Bool { state.scanProvider.ready && !(run.isPRScope && pr == nil) }

    var body: some View {
        let n = run.denials.count
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill").foregroundStyle(Theme.warn).accessibilityHidden(true)
                Text(n == 1 ? "The agent needs your approval to run this" : "The agent needs your approval to run these \(n) commands").font(Theme.Font.body.weight(.semibold))
            }
            Text("It ran without anyone to ask, so these were refused and it stopped short. Approve them to run the job again with them allowed.")
                .font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(run.denials.prefix(6)) { d in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: d.tool).font(Theme.Font.caption.weight(.semibold)).foregroundStyle(Theme.faint)
                        Text(verbatim: d.command).font(Theme.Font.mono).lineLimit(2).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if n > 6 { Text(verbatim: "and \(n - 6) more").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground) }
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading).background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
            FlowLayout(spacing: 8) {
                Button { state.resolveDenials(run, pr: pr, yolo: false) } label: { Label("Approve and run again", systemImage: "checkmark.shield") }
                    .buttonStyle(PrimerButtonStyle(accent: true)).disabled(!canRun)
                    .help("Allow " + Set(run.denials.map(\.rule)).sorted().joined(separator: ", ") + " and run the job again as a new run")
                Menu {
                    Button("For every agent") { state.alwaysAllow(run, pr: pr, forAgent: false) }
                    if let a = run.by.flatMap({ FactoryAgent.named($0) }) { Button("Only for \(a.name)") { state.alwaysAllow(run, pr: pr, forAgent: true) } }
                } label: { Label("Always allow", systemImage: "checklist.checked") }
                    .menuStyle(.button).buttonStyle(PrimerButtonStyle(variant: .outline)).fixedSize().disabled(!canRun)
                    .help("Add these commands to the allowed list, so no job is refused them again, and run this one again")
                Button { confirmYolo = true } label: { Label("YOLO", systemImage: "bolt.fill") }
                    .buttonStyle(PrimerButtonStyle(danger: true)).disabled(!canRun)
                    .help("Run again with every permission check off")
                Button("Dismiss") { state.dismissDenials(run.id) }.buttonStyle(PrimerButtonStyle(variant: .ghost))
                    .help("I'll do these steps myself")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading).background(Theme.warn.opacity(0.08))
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
        .alert("Run with every permission check off?", isPresented: $confirmYolo) {
            Button("YOLO", role: .destructive) { state.resolveDenials(run, pr: pr, yolo: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(run.writes ? "The agent can run any command without asking, inside its own worktree copy of the repository. Nothing is pushed for you, but commands can still reach outside it, such as the network or your home folder."
                            : "The agent can run any command without asking, in your repository, not a worktree copy. Use it only when you trust the job.")
        }
    }
}
