import SwiftUI
import ForkhandCore

/// The accordion on a pull request row: which PRs are open, and the one dictionary of runs the table reads from.
enum PRRunsAccordion {
    /// Snapshots only: the PRs that start open.
    nonisolated(unsafe) static var initiallyExpanded: Set<Int> = []
    static let maxShown = 8
    /// Width of the disclosure chevron, so the column header and the expanded area can line up with the title.
    static let toggleWidth: CGFloat = 22

    /// Every run that belongs to a pull request, grouped once per render.
    static func group(_ runs: [JobRun]) -> [Int: [JobRun]] {
        var out: [Int: [JobRun]] = [:]
        for r in runs { if let n = r.prNumber { out[n, default: []].append(r) } }
        return out
    }
}

/// The chevron that opens a row, with a count of runs beside it.
struct PRRunsToggle: View {
    let count: Int
    let open: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Image(systemName: "chevron.right")
                .font(.scaled(size: 11, weight: .semibold)).foregroundStyle(Theme.mutedForeground)
                .rotationEffect(.degrees(open ? 90 : 0))
                .frame(width: PRRunsAccordion.toggleWidth, height: Theme.Control.xs).contentShape(Rectangle())
                .accessibilityHidden(true)
        }
        .buttonStyle(.plain)
        .help(open ? "Hide agent runs" : "Show agent runs")
        .accessibilityLabel(open ? "Hide agent runs" : (count == 0 ? "Show agent runs" : "Show \(count) agent run\(count == 1 ? "" : "s")"))
        .accessibilityValue(open ? "Expanded" : "Collapsed")
    }
}

struct PRRunsChip: View {
    let count: Int
    let open: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Text(verbatim: "\(count) run\(count == 1 ? "" : "s")")
                .font(Theme.Font.micro).foregroundStyle(Theme.mutedForeground)
                .padding(.horizontal, 6).frame(height: 18)
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.chip).strokeBorder(Theme.line))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(open ? "Hide agent runs" : "Show \(count) agent run\(count == 1 ? "" : "s")")
        .accessibilityValue(open ? "Expanded" : "Collapsed")
    }
}

/// The runs under an expanded row, newest first. Built only for rows that are open.
struct PRRunsList: View {
    @Environment(AppState.self) private var state
    let pr: PullRequest
    let runs: [JobRun]
    let indent: CGFloat
    @State private var showAll = false

    var body: some View {
        let sorted = runs.sorted { $0.startedAt > $1.startedAt }
        let shown = showAll ? sorted : Array(sorted.prefix(PRRunsAccordion.maxShown))
        VStack(alignment: .leading, spacing: 0) {
            if sorted.isEmpty {
                HStack(spacing: 10) {
                    Text("No agent has run on this pull request yet.").font(Theme.Font.body).foregroundStyle(Theme.mutedForeground)
                    RunJobMenu(pr: pr)
                    Spacer(minLength: 0)
                }.padding(.vertical, 8)
            } else {
                ForEach(shown) { r in runRow(r) }
                if sorted.count > shown.count {
                    Button("Show all \(sorted.count) runs") { showAll = true }
                        .buttonStyle(PrimerButtonStyle(variant: .ghost, size: .xs)).padding(.vertical, 6)
                }
            }
        }
        .padding(.leading, indent).padding(.trailing, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
        .accessibilityElement(children: .contain)
    }

    private func runRow(_ r: JobRun) -> some View {
        let chat = r.custom?.templateID == AppState.chatTemplateID || r.external != nil
        let name = chat ? r.title : r.label
        let owner = state.owner(of: r)
        return Button { state.selectedJobID = r.id; state.section = .jobs } label: {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Circle().fill(Self.tone(r.status)).frame(width: 6, height: 6).accessibilityHidden(true)
                    Text(verbatim: Self.word(r.status)).foregroundStyle(Theme.mutedForeground)
                }.frame(width: 84, alignment: .leading)
                Text(verbatim: name).font(Theme.Font.body).foregroundStyle(Theme.foreground).lineLimit(1)
                if let m = r.agent?.model ?? r.model { ModelLabel(model: m, size: 11, font: Theme.Font.caption).foregroundStyle(Theme.faint).fixedSize() }
                if let a = owner { Label(a.name, systemImage: a.icon).labelStyle(.titleAndIcon).foregroundStyle(Theme.faint).lineLimit(1).fixedSize() }
                if let p = r.posts.last { PostChip(post: p, pr: pr.number) }
                Spacer(minLength: 8)
                if let c = r.costUSD { Text(verbatim: String(format: "$%.2f", c)).foregroundStyle(Theme.faint).monospacedDigit() }
                Text(verbatim: RunsWorkspace.ago(r.startedAt)).foregroundStyle(Theme.faint).frame(width: 34, alignment: .trailing)
            }
            .font(Theme.Font.caption)
            .padding(.vertical, 5).frame(minHeight: Theme.Control.sm)
            .contentShape(Rectangle())
        }
        .buttonStyle(PRRunRowStyle())
        .help("Open this run")
    }

    static func tone(_ s: JobRun.Status) -> Color {
        switch s { case .running: Theme.agent; case .done: Theme.success; case .failed: Theme.danger; case .queued: Theme.faint; case .awaitingApproval: Theme.warning }
    }
    static func word(_ s: JobRun.Status) -> String {
        switch s { case .running: "Running"; case .done: "Done"; case .failed: "Failed"; case .queued: "Queued"; case .awaitingApproval: "Needs you" }
    }
}

private struct PRRunRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(configuration.isPressed ? Theme.rowSelected : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.row))
    }
}

// MARK: Snapshot fixture

@MainActor
func prRunsFixture(_ state: AppState) -> AnyView {
    state.injectSamplePRs()
    func run(_ pr: Int, _ kind: JobKind, _ status: JobRun.Status, ago: Double, cost: Double?, model: String = "cc.anthropic/sonnet-5-5", post: String? = nil) -> JobRun {
        var r = JobRun(kind: kind, prNumber: pr, title: "\(kind.title) · #\(pr)")
        r.status = status; r.startedAt = .now.addingTimeInterval(-ago); r.costUSD = cost; r.model = model
        if let post { r.posts = [.init(kind: post, url: nil)] }
        return r
    }
    var runs = [
        run(101, .visualizePR, .done, ago: 600, cost: 0.12, post: "preview"),
        run(101, .visualizePR, .running, ago: 30, cost: 0.02),
        run(101, .visualizePR, .failed, ago: 90_000, cost: nil, model: "cc.anthropic/opus-4-7"),
        run(101, .visualizePR, .queued, ago: 4000, cost: nil),
        run(101, .visualizePR, .awaitingApproval, ago: 7200, cost: 0.31),
        run(102, .visualizePR, .done, ago: 5000, cost: 0.40),
    ]
    for i in 0..<7 { runs.append(run(101, .visualizePR, .done, ago: Double(200_000 + i * 5000), cost: 0.05)) }
    state.jobRuns = runs
    PRRunsAccordion.initiallyExpanded = [101, 103]
    return AnyView(PullRequestsView())
}
