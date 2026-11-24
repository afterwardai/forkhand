import SwiftUI
import ForkhandCore

/// One run in the list. It is drawn from a small value of its own, not from the run, so a run that is streaming steps redraws only its own
/// row, and only when something the row shows has changed.
struct RunListRow: View, Equatable {
    struct Model: Equatable, Identifiable {
        let id: String
        let title: String
        let icon: String
        /// The agent that ran it, when it was run as one: its colour marks the row.
        let by: String?
        let status: JobRun.Status
        let prTitle: String?
        let prNumber: Int?
        let startedAt: Date
        let cost: Double?
        let post: JobRun.Post?
        var selected: Bool
        /// What the filters above the list need, so they can be answered from the rows alone.
        let taskID: String?
        let hasError: Bool
        let isRiskScan: Bool
        /// The job this is a run of: a built-in's name, or `custom:` and the file's name. Matches `JobChoice.id`.
        let jobKey: String

        func selecting(_ on: Bool) -> Model { var m = self; m.selected = on; return m }

        init(_ r: JobRun, pr: PRSummary?, selected: Bool) {
            id = r.id; title = r.title; icon = r.icon; by = r.by; status = r.status; prTitle = pr?.title; prNumber = pr?.number ?? r.prNumber
            startedAt = r.startedAt; cost = r.costUSD; post = r.posts.last; self.selected = selected
            taskID = r.taskID; hasError = r.error != nil; isRiskScan = r.kind == .riskScan
            jobKey = r.custom.map { "custom:" + $0.templateID } ?? r.kind.rawValue
        }
    }

    @Environment(AppState.self) private var state
    @State private var hover = false
    let model: Model

    static func == (a: RunListRow, b: RunListRow) -> Bool { a.model == b.model }

    var body: some View {
        let r = model
        Button { state.selectedJobID = r.id } label: {
            HStack(alignment: .top, spacing: 10) {
                Group {
                    if r.by != nil { AgentAvatar(id: r.by, icon: r.icon, size: 22) }
                    else { Image(systemName: r.icon).font(.scaled(size: 13)).foregroundStyle(Theme.dim).accessibilityHidden(true) }
                }.frame(width: 22).padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: r.title).font(.scaled(size: 13, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    if let t = r.prTitle {
                        Text(verbatim: t).font(.scaled(size: 12.5)).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.tail).opensPR(r.prNumber)
                    }
                    HStack(spacing: 6) {
                        switch r.status {
                        case .running: Chip(text: "Running", tone: .agent, dot: true)
                        case .done: Chip(text: "Done", tone: .good)
                        case .failed: Chip(text: "Failed", tone: .bad)
                        case .queued: Chip(text: "Queued", tone: .neutral)
                        case .awaitingApproval: Chip(text: "Needs approval", tone: .warn, dot: true)
                        }
                        if let p = r.post { PostChip(post: p, pr: r.prNumber) }
                        Text(verbatim: Ago.short(r.startedAt) == "now" ? "just now" : Ago.short(r.startedAt) + " ago").lineLimit(1).fixedSize()
                        if let c = r.cost { Text(verbatim: String(format: "$%.2f", c)).monospacedDigit().lineLimit(1).fixedSize() }
                        Spacer(minLength: 0)
                    }.font(.scaled(size: 12)).foregroundStyle(Theme.dim)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
            .background(r.selected ? Theme.rowSelected : hover ? Theme.rowSelected.opacity(0.45) : Color.clear)
            .onHover { hover = $0 }
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
        .contextMenu { Button("Delete run", role: .destructive) { state.deleteRun(r.id) } }
    }
}

/// The "Runs" column. It is a view of its own, reading only `runRows` (replaced when a row's own fields change), so the steps a running
/// agent streams into a run do not rebuild the list.
struct RunsListColumn: View {
    @Environment(AppState.self) private var state
    @State private var filter: JobsView.RunFilter = .all
    /// How many rows of the list are built. More are added as you reach the end.
    @State private var loaded = JobStore.page

    var body: some View {
        let rows = state.runRows
        let selected = state.selectedJobID
        VStack(spacing: 0) {
            HStack {
                Text("Runs").font(.scaled(size: 20, weight: .semibold))
                Spacer()
                if selected != nil { Button { state.selectedJobID = nil } label: { Label("New", systemImage: "plus") }.buttonStyle(PrimerButtonStyle()) }
            }.padding(.horizontal, 16).frame(height: 56)
            SegmentedTabs(items: JobsView.RunFilter.allCases.map { ($0, $0.rawValue) }, selection: $filter).padding(.horizontal, 14).padding(.vertical, 6)
            Rectangle().fill(Theme.line).frame(height: 1)
            // Which tasks wait on a person is only looked up while that filter is on.
            let blocked: Set<String> = filter == .needsYou ? Set(state.tasks.filter { $0.state == .blocked }.flatMap { [$0.id] + $0.runIDs }) : []
            let shown = filter == .all ? rows : rows.filter { filter.matches($0, blocked: blocked) }
            if rows.isEmpty {
                Text("Nothing run yet.").font(.scaled(size: 13)).foregroundStyle(Theme.dim).padding(13).frame(maxWidth: .infinity, alignment: .leading)
                Spacer()
            } else if shown.isEmpty {
                Text("No runs match.").font(.scaled(size: 13)).foregroundStyle(Theme.dim).padding(13).frame(maxWidth: .infinity, alignment: .leading)
                Spacer()
            } else {
                SnapScroll(spacing: 0) {
                    ForEach(shown.prefix(loaded)) { r in
                        RunListRow(model: r.selecting(selected == r.id)).equatable()
                    }
                    if loaded < shown.count {
                        // Reaching this row loads the next page.
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Loading more of \(shown.count)…").font(.scaled(size: 12)).foregroundStyle(Theme.faint) }
                            .frame(maxWidth: .infinity).padding(.vertical, 10)
                            .onAppear { loaded = JobStore.more(loaded: loaded, total: shown.count) }
                    }
                }
                .onChange(of: filter) { _, _ in loaded = JobStore.page }
            }
        }.background(Theme.panel)
    }
}
