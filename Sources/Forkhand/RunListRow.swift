import SwiftUI
import ForkhandCore

/// One run in the list. It is drawn from a small value of its own, not from the run, so a run that is streaming steps redraws only its own
/// row, and only when something the row shows has changed.
struct RunListRow: View, Equatable {
    struct Model: Equatable {
        let id: String
        let title: String
        let icon: String
        let status: JobRun.Status
        let prTitle: String?
        let prNumber: Int?
        let startedAt: Date
        let cost: Double?
        let post: JobRun.Post?
        let selected: Bool

        init(_ r: JobRun, pr: PRSummary?, selected: Bool) {
            id = r.id; title = r.title; icon = r.icon; status = r.status; prTitle = pr?.title; prNumber = pr?.number ?? r.prNumber
            startedAt = r.startedAt; cost = r.costUSD; post = r.posts.last; self.selected = selected
        }
    }

    @Environment(AppState.self) private var state
    let model: Model

    static func == (a: RunListRow, b: RunListRow) -> Bool { a.model == b.model }

    var body: some View {
        let r = model
        Button { state.selectedJobID = r.id } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: r.icon).font(.scaled(size: 13)).foregroundStyle(Theme.dim).frame(width: 18).padding(.top, 2).accessibilityHidden(true)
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
            .background(r.selected ? Theme.rowSelected : Color.clear)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
        .contextMenu { Button("Delete run", role: .destructive) { state.deleteRun(r.id) } }
    }
}
