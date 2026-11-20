import SwiftUI
import BetterGitCore

/// Open work as a board: each pull request sits in the column that says what it waits for.
struct PipelineView: View {
    @Environment(AppState.self) private var state
    @AppStorage("pipelineMode") private var mode = "prs"
    @State private var composing = false

    var body: some View {
        let board = PipelineStage.board(state.pullRequests, risk: state.prRisks.mapValues(\.tier))
        let working = state.fleet.filter { state.fleetStatus($0) == .running && !$0.isMain }
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                Text("Pipeline").font(Theme.Font.title)
                SegmentedTabs(items: [("prs", "Pull requests"), ("tasks", "Tasks" + (state.heldTasks.isEmpty ? "" : " · \(state.heldTasks.count) need you"))], selection: $mode)
                Text(mode == "tasks" ? "What agents were asked to do, what each waits for, and what is held for you." : "Work moves left to right. A card waits only where a person or a check is needed.")
                    .font(.scaled(size: 13)).foregroundStyle(Theme.dim).lineLimit(1)
                Spacer()
                if mode == "tasks" { Button { composing = true } label: { Label("New task", systemImage: "plus") }.buttonStyle(PrimerButtonStyle(variant: .default, size: .sm)) }
            }.padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 14)
            .sheet(isPresented: $composing) { TaskComposer() }
            if mode == "tasks" { BoardStrip(); TaskBoardView() } else {
            GeometryReader { g in
                let cols = HStack(alignment: .top, spacing: 12) {
                    ForEach(PipelineStage.allCases) { stage in
                        column(stage, board[stage] ?? [], working: stage == .implement ? working : []).frame(minWidth: 250)
                    }
                }.padding(.horizontal, 24).padding(.bottom, 20)
                if Snapshot.active { cols.frame(width: g.size.width, height: g.size.height, alignment: .top) }
                else { ScrollView(.horizontal) { cols.frame(minWidth: g.size.width, minHeight: g.size.height, maxHeight: g.size.height) } }
            }
            }
        }
        .task(id: state.repo?.url.path ?? "") { if !Snapshot.active { await state.loadFleet() } }
    }

    private func column(_ stage: PipelineStage, _ prs: [PullRequest], working: [FleetEntry]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: icon(stage)).font(.scaled(size: 12)).foregroundStyle(Theme.dim)
                Text(stage.title).font(Theme.Font.headline)
                Counter(n: prs.count + working.count)
                Spacer(minLength: 4)
                Text(stage.waitsFor).font(Theme.Font.caption).foregroundStyle(Theme.faint)
            }.padding(.horizontal, 6).frame(height: 28)
            PageScroll { VStack(alignment: .leading, spacing: 8) {
                ForEach(working, id: \.path) { w in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) { Chip(text: "Agent working", tone: .agent, dot: true); Spacer(minLength: 0) }
                        Text(w.name).font(.scaled(size: 12.5, weight: .medium)).lineLimit(1)
                        Text(w.lastSubject ?? "Working").font(Theme.Font.caption).foregroundStyle(Theme.dim).lineLimit(2)
                    }.card()
                }
                ForEach(prs) { pr in prCard(pr, stage) }
                if prs.isEmpty && working.isEmpty { Text("Nothing here").font(Theme.Font.caption).foregroundStyle(Theme.faint).padding(.horizontal, 6).padding(.top, 2) }
            } }
        }
        .padding(8).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.inset).clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Theme.lineMuted))
    }

    private func icon(_ s: PipelineStage) -> String {
        switch s { case .implement: "hammer"; case .validate: "checkmark.shield"; case .review: "eye"; case .ready: "shippingbox" }
    }

    private func prCard(_ pr: PullRequest, _ stage: PipelineStage) -> some View {
        let tier = state.prRisks[pr.number]?.tier
        let cc = state.conflictCount(for: pr.number)
        return Button { state.openPR(pr.number) } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    if let t = tier { Chip(text: t.title, tone: t == .high ? .bad : t == .medium ? .warn : .good) }
                    Text(Theme.prNumber(pr.number)).font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.faint)
                    Spacer(minLength: 4)
                    if stage == .validate {
                        Chip(text: pr.mergeable == .conflicting ? "Conflicts" : pr.checks == .failing ? "Checks failing" : "Checks running",
                             tone: pr.checks == .pending && pr.mergeable != .conflicting ? .neutral : .bad, dot: true)
                    }
                }
                Text(pr.title).font(.scaled(size: 12.5)).lineLimit(2).multilineTextAlignment(.leading)
                Rectangle().fill(Theme.lineMuted).frame(height: 1)
                HStack(spacing: 8) {
                    Text(pr.author).font(Theme.Font.caption).foregroundStyle(Theme.dim).lineLimit(1)
                    Spacer(minLength: 4)
                    PostedIcons(pr: pr.number); FeedbackBadges(pr: pr)
                    if cc > 0 { Label("\(cc)", systemImage: "arrow.triangle.merge").labelStyle(.titleAndIcon).font(Theme.Font.caption.monospacedDigit()).foregroundStyle(Theme.warn).help("May conflict with \(cc) other open PRs") }
                    Text("+\(pr.additions)").font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.good)
                    Text("−\(pr.deletions)").font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.bad)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).card()
        }.buttonStyle(.plain)
    }
}

private extension View {
    func card() -> some View {
        padding(11).frame(maxWidth: .infinity, alignment: .leading).background(Theme.panel)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.row + 2)).overlay(RoundedRectangle(cornerRadius: Theme.Radius.row + 2).strokeBorder(Theme.line))
    }
}
