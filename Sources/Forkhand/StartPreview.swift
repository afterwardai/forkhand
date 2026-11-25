import SwiftUI
import ForkhandCore

/// Asking to start agents on one or more pull requests. Nothing starts until the sheet says what will happen and you agree.
struct StartPreviewRequest: Identifiable {
    let id = UUID()
    var kind: JobKind
    var prs: [PullRequest]
}

extension AppState {
    /// Opens the preview for starting `kind` on these pull requests. Starting from a keyboard shortcut or a row both come here.
    func previewStart(_ kind: JobKind, prs: [PullRequest]) {
        guard !prs.isEmpty else { return }
        startPreview = StartPreviewRequest(kind: kind, prs: prs)
    }

    /// Starts the previewed runs, and lets you take them back for a few seconds.
    func confirmStart(_ r: StartPreviewRequest) {
        startPreview = nil
        let ids = r.prs.compactMap { runJob(r.kind, pr: $0) }
        guard !ids.isEmpty else { return }
        toast(.success, ids.count == 1 ? "Started \(r.kind.title.lowercased())" : "Started \(ids.count) agents", "They work in their own worktrees. Nothing is pushed.", undo: { [weak self] in
            guard let self else { return }
            for id in ids { if self.jobRun(id)?.status == .queued { self.cancelQueued(id) } else { self.stopRun(id) } }
        })
    }
}

struct StartPreviewSheet: View {
    @Environment(AppState.self) private var state
    let request: StartPreviewRequest

    var body: some View {
        let n = request.prs.count
        let each = RunPreview.estimate(request.kind, runs: state.jobRuns, fallback: state.factory.perRunUSD)
        let spent = state.spentToday, cap = state.factory.dailyUSD
        let over = RunPreview.overBudget(spent: spent, estimate: each, count: n, cap: cap)
        let list = RunPreview.head(request.prs, limit: 4)
        let allowed = RunPreview.head(state.agentAllow, limit: 5)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(n == 1 ? "\(request.kind.title) on \(Theme.prNumber(request.prs[0].number))?" : "Start \(n) agents?").font(.scaled(size: 17, weight: .medium))
                Text(n == 1 ? request.prs[0].title : "\(request.kind.title), one agent on each.").font(Theme.Font.body).foregroundStyle(Theme.dim).lineLimit(2)
            }.padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 8)
            VStack(spacing: 0) {
                row("Works on") {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(list.shown) { pr in HStack(spacing: 8) { Text(verbatim: Theme.prNumber(pr.number)).font(Theme.Font.mono).foregroundStyle(Theme.faint); Text(verbatim: pr.title).lineLimit(1) } }
                        if list.more > 0 { Text("and \(list.more) more").foregroundStyle(Theme.faint) }
                    }
                }
                row("Where") { Text("A new worktree for each, cut from the pull request's branch. Your checkout is not touched.") }
                row("May run") {
                    if allowed.shown.isEmpty { Text("Only what is allowed in Settings, which is nothing yet.") }
                    else { FlowLayout(spacing: 4) { ForEach(allowed.shown, id: \.self) { chip(SafeCommands.command(of: $0) ?? $0) }; if allowed.more > 0 { Text("+\(allowed.more)").foregroundStyle(Theme.faint) } } }
                }
                row("Cannot") { FlowLayout(spacing: 4) { chip("git push", bad: true); chip("gh pr merge", bad: true) } }
                row("Cost") {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("About \(MissionControlView.money(each)) each. ") + Text(MissionControlView.money(each * Double(n))).fontWeight(.medium) + Text(" in all.")
                        Text("Today: \(MissionControlView.money(spent)) of \(MissionControlView.money(cap)), then \(MissionControlView.money(spent + each * Double(n)))." + (over ? " That is over your cap." : ""))
                            .foregroundStyle(over ? Theme.warning : Theme.faint)
                    }
                }
            }.font(Theme.Font.body).padding(.horizontal, 20)
            Divider().overlay(Theme.line)
            HStack(spacing: 8) {
                Text("Nothing is pushed. You can discard each worktree afterwards.").font(Theme.Font.caption).foregroundStyle(Theme.faint)
                Spacer(minLength: 8)
                Button("Cancel") { state.startPreview = nil }.buttonStyle(PrimerButtonStyle(variant: .outline)).keyboardShortcut(.cancelAction)
                Button { state.confirmStart(request) } label: { HStack(spacing: 6) { Text(over ? "Start anyway" : "Start"); Text("⏎").font(Theme.Font.mono).opacity(0.7) } }
                    .buttonStyle(PrimerButtonStyle(variant: .default)).keyboardShortcut(.defaultAction).disabled(!state.scanProvider.ready)
                    .help(state.scanProvider.ready ? "" : "Add an API key in Settings first")
            }.padding(.horizontal, 20).padding(.vertical, 14)
        }
        .frame(width: 520).background(Theme.panel)
    }

    private func row<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label).foregroundStyle(Theme.faint).frame(width: 84, alignment: .leading)
            content().frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(Theme.text)
        }
        .padding(.vertical, 8).overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
    }

    private func chip(_ t: String, bad: Bool = false) -> some View {
        Text(verbatim: t).font(Theme.Font.mono).foregroundStyle(bad ? Theme.bad : Theme.dim).padding(.horizontal, 6).padding(.vertical, 1)
            .background(Theme.inset, in: RoundedRectangle(cornerRadius: 3)).overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(bad ? Theme.bad.opacity(0.4) : Theme.line))
    }
}
