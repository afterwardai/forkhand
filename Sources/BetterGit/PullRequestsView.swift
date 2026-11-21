import SwiftUI
import BetterGitCore

/// Every open pull request, in the view that suits the question: a flat table grouped by person, the stacks they form, or a canvas of which ones may conflict.
struct PullRequestsView: View {
    @Environment(AppState.self) private var state
    @AppStorage("prsMode") private var storedMode = PRViewMode.flat.rawValue
    @State private var filter: StackFilter = .all
    @State private var minimum: ConflictSeverity = .low
    @State private var showStackLines = true

    private var mode: PRViewMode {
        if Snapshot.active { return Snapshot.view == "stacks-canvas" ? .canvas : (Snapshot.view == "stacks" || Snapshot.view == "shell-stacks") ? .stacks : .flat }
        return PRViewMode(rawValue: storedMode) ?? .flat
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Rectangle().fill(Theme.line).frame(height: 1)
            switch mode {
            case .flat: OwnersView()
            case .stacks: OwnersView(stacksFilter: filter)
            case .canvas: StacksContent(mode: mode, filter: filter, minimum: minimum, showStackLines: showStackLines)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var toolbar: some View {
        let overlaps = state.conflicts.filter { !$0.realFiles.isEmpty && !state.isVerifiedClean($0) }.count
        return HStack(spacing: 14) {
            SegmentedTabs(items: PRViewMode.allCases.map { ($0, $0.rawValue) }, selection: Binding(get: { mode }, set: { storedMode = $0.rawValue }))
            if mode == .stacks {
                SegmentedTabs(items: StackFilter.allCases.map { ($0, $0.rawValue) }, selection: $filter)
            } else if mode == .canvas {
                SegmentedTabs(items: [(ConflictSeverity.low, "All overlaps"), (.medium, "Medium and up"), (.high, "High only")], selection: $minimum)
                Toggle("Stack lines", isOn: $showStackLines).toggleStyle(.switch).controlSize(.small)
            }
            Spacer(minLength: 8)
            if state.riskScanning {
                HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Reading files \(state.riskDone)/\(state.riskTotal)") }.foregroundStyle(Theme.faint)
            }
            Text("\(state.pullRequests.count) open").foregroundStyle(Theme.mutedForeground)
            Text("\(state.stacks.filter(\.isStacked).count) stacks").foregroundStyle(Theme.mutedForeground)
            Text("\(overlaps) overlap").foregroundStyle(overlaps > 0 ? Theme.warning : Theme.mutedForeground)
        }
        .font(Theme.Font.body).padding(.horizontal, 16).frame(height: 41).background(Theme.card)
    }
}
