import SwiftUI
import BetterGitCore

// MARK: Status helpers

func statusColor(_ pr: PullRequest) -> Color {
    if pr.isDraft { return Theme.faint }
    if pr.checks == .failing || pr.review == .changesRequested { return Theme.bad }
    if pr.review == .approved { return Theme.good }
    if pr.checks == .pending || pr.review == .required { return Theme.warn }
    return Theme.accent
}

struct PRBadges: View {
    let pr: PullRequest
    var body: some View {
        HStack(spacing: 6) {
            if pr.isDraft { Pill(text: "Draft", color: Theme.faint) }
            else {
                switch pr.review {
                case .approved: Pill(text: "Approved", color: Theme.good)
                case .changesRequested: Pill(text: "Changes requested", color: Theme.bad)
                case .required: Pill(text: "Needs review", color: Theme.warn)
                case .none: EmptyView()
                }
            }
            switch pr.checks {
            case .passing: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.good).help("Checks passing")
            case .failing: Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.bad).help("Checks failing")
            case .pending: Image(systemName: "clock.fill").foregroundStyle(Theme.warn).help("Checks running")
            case .none: EmptyView()
            }
        }
    }
}

// MARK: Stack drawn as a graph rail

/// A stack reads like a branch of the commit graph: avatar nodes on one rail, newest PR on top,
/// trunk as a hollow node at the bottom. The ring on each node carries the PR's status.
struct StackCard: View {
    @Environment(AppState.self) private var state
    let stack: PRStack
    var showAuthor = true

    /// "3 draft · 5 need review · 2 may conflict": what the stack is waiting on.
    private var summary: String {
        let prs = stack.entries.map(\.pr)
        var parts: [String] = []
        let ready = prs.filter { !$0.isDraft && $0.review == .approved && $0.checks != .failing }.count
        let draft = prs.filter(\.isDraft).count
        let review = prs.filter { !$0.isDraft && ($0.review == .required || $0.review == .none) }.count
        let blocked = prs.filter { !$0.isDraft && ($0.checks == .failing || $0.review == .changesRequested) }.count
        if ready > 0 { parts.append("\(ready) ready") }
        if review > 0 { parts.append("\(review) need review") }
        if blocked > 0 { parts.append("\(blocked) blocked") }
        if draft > 0 { parts.append("\(draft) draft") }
        let clash = prs.filter { state.conflictCount(for: $0.number) > 0 }.count
        if clash > 0 { parts.append("\(clash) may conflict") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let ordered = Array(stack.entries.reversed())
        VStack(alignment: .leading, spacing: 0) {
            if stack.isStacked {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Stack of \(stack.entries.count)").font(.system(size: 14, weight: .semibold))
                        Text(verbatim: summary).font(.system(size: 12)).foregroundStyle(Theme.dim)
                    }
                    Spacer()
                    Text("+\(stack.additions)").foregroundStyle(Theme.good)
                    Text("−\(stack.deletions)").foregroundStyle(Theme.bad)
                }
                .font(.caption.monospacedDigit())
                .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 4)
            }
            ForEach(Array(ordered.enumerated()), id: \.element.id) { i, e in
                StackRow(entry: e, isTop: i == 0, below: i + 1 < ordered.count ? ordered[i + 1] : nil,
                         all: stack.entries, showAuthor: showAuthor)
            }
            TrunkRow(name: stack.trunk)
        }
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.line))
    }
}

private let railX: CGFloat = 26

struct StackRow: View {
    let entry: StackEntry
    let isTop: Bool
    let below: StackEntry?
    let all: [StackEntry]
    let showAuthor: Bool
    @Environment(\.openURL) private var openURL
    @Environment(AppState.self) private var state

    var body: some View {
        let pr = entry.pr
        let color = statusColor(pr)
        let clashes = state.conflictCount(for: pr.number)
        // Only name the parent when it isn't simply the PR drawn directly beneath.
        let parent = all.first { $0.pr.head == pr.base }
        let showParent = parent != nil && parent?.id != below?.id

        HStack(spacing: 10) {
            Color.clear.frame(width: 40, height: 56)
                .overlay {
                    ZStack {
                        Canvas { ctx, size in
                            var p = Path()
                            p.move(to: CGPoint(x: railX - 8, y: isTop ? size.height / 2 : 0))
                            p.addLine(to: CGPoint(x: railX - 8, y: size.height))
                            ctx.stroke(p, with: .color(Theme.faint.opacity(0.7)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        }
                        Group {
                            if showAuthor { Avatar(login: pr.author, size: 24, ring: color) }
                            else { Circle().fill(Theme.panel).frame(width: 14, height: 14)
                                .overlay(Circle().strokeBorder(color, lineWidth: 2.5)) }
                        }.position(x: railX - 8, y: 28)
                    }
                }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: pr.title).font(.callout.weight(.medium)).foregroundStyle(Theme.text).lineLimit(1)
                HStack(spacing: 8) {
                    Text(verbatim: Theme.prNumber(pr.number)).font(.system(.caption, design: .monospaced)).foregroundStyle(Theme.dim)
                    BranchRef(name: pr.head)
                    if let k = pr.agent { AgentTag(kind: k) }
                    if showParent, let p = parent { Pill(text: "on " + Theme.prNumber(p.pr.number), color: Theme.accent) }
                }.font(.system(.caption, design: .monospaced))
            }
            Spacer(minLength: 8)
            if clashes > 0 {
                Label("\(clashes)", systemImage: "arrow.triangle.merge").font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.warn)
                    .help("May conflict with \(clashes) other open PR\(clashes == 1 ? "" : "s"). Open the Canvas to see which.")
            }
            RiskLabel(risk: state.prRisks[pr.number])
            PRBadges(pr: pr)
            HStack(spacing: 4) {
                Text("+\(pr.additions)").foregroundStyle(Theme.good)
                Text("−\(pr.deletions)").foregroundStyle(Theme.bad)
            }.font(.caption.monospacedDigit())
        }
        .padding(.trailing, 14)
        .contentShape(Rectangle())
        .actionRow(radius: 0)
        .onTapGesture { state.openPR(pr.number) }
        .contextMenu {
            Button("Open details") { state.openPR(pr.number) }
            if let u = pr.url { Button("Open on GitHub") { openURL(u) } }
            Text("\(pr.head) into \(pr.base)")
        }
    }

}

struct TrunkRow: View {
    let name: String
    var body: some View {
        HStack(spacing: 10) {
            Color.clear.frame(width: 40, height: 34)
                .overlay {
                    ZStack {
                        Canvas { ctx, size in
                            var p = Path(); p.move(to: CGPoint(x: railX - 8, y: 0)); p.addLine(to: CGPoint(x: railX - 8, y: size.height / 2))
                            ctx.stroke(p, with: .color(Theme.faint.opacity(0.7)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        }
                        Circle().fill(Theme.panel).frame(width: 10, height: 10)
                            .overlay(Circle().strokeBorder(Theme.dim, lineWidth: 2)).position(x: railX - 8, y: 17)
                    }
                }
            Text(name).font(.system(.caption, design: .monospaced).weight(.medium)).foregroundStyle(Theme.dim)
            Spacer()
        }
    }
}

// MARK: Stacks tab

struct StacksView: View {
    @Environment(AppState.self) private var state
    private enum Mode: String, CaseIterable { case stacks = "Stacks", canvas = "Canvas" }
    private enum Filter: String, CaseIterable { case all = "All", stacked = "Stacked", conflicting = "Conflicting" }
    @State private var mode: Mode = Snapshot.view == "stacks-canvas" ? .canvas : .stacks
    @State private var filter: Filter = .all
    @State private var minimum: ConflictSeverity = .low
    @State private var showStackLines = true
    @State private var selected: Int?

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider().overlay(Theme.line)
            if let e = state.prError {
                PRErrorView(message: e)
            } else if state.stacks.isEmpty && !state.prLoading {
                ContentUnavailableView("No open pull requests", systemImage: "tray",
                    description: Text("Open PRs on this repository appear here, grouped into stacks."))
            } else if mode == .stacks {
                let shown = state.stacks.filter {
                    switch filter {
                    case .all: true
                    case .stacked: $0.isStacked
                    case .conflicting: $0.entries.contains { state.conflictCount(for: $0.pr.number) > 0 }
                    }
                }
                if shown.isEmpty { ContentUnavailableView("Nothing here", systemImage: "line.3.horizontal.decrease.circle",
                                                           description: Text(filter == .conflicting ? "No stack has a PR that overlaps another." : "No stacks match.")) }
                else { Scroller(spacing: 14) { ForEach(shown) { StackCard(stack: $0) } } }
            } else {
                canvas
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var toolbar: some View {
        let overlaps = state.conflicts.filter { !$0.realFiles.isEmpty && !state.isVerifiedClean($0) }.count
        return HStack(spacing: 14) {
            Picker("", selection: $mode) { ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().frame(width: 170)
            if mode == .stacks {
                Picker("", selection: $filter) { ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 270)
            } else {
                Picker("", selection: $minimum) {
                    Text("All overlaps").tag(ConflictSeverity.low); Text("Medium and up").tag(ConflictSeverity.medium); Text("High only").tag(ConflictSeverity.high)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 330)
                Toggle("Stack lines", isOn: $showStackLines).toggleStyle(.switch).controlSize(.small)
            }
            Spacer()
            if state.riskScanning {
                HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Reading files \(state.riskDone)/\(state.riskTotal)") }.foregroundStyle(Theme.faint)
            }
            Text("\(state.pullRequests.count) open").foregroundStyle(Theme.dim)
            Text("\(state.stacks.filter(\.isStacked).count) stacks").foregroundStyle(Theme.dim)
            Text("\(overlaps) overlap").foregroundStyle(overlaps > 0 ? Theme.warn : Theme.dim)
        }
        .font(.system(size: 13)).padding(.horizontal, 16).padding(.vertical, 9)
    }

    @ViewBuilder private var canvas: some View {
        if state.conflicts.isEmpty && state.riskScanning {
            VStack(spacing: 10) { ProgressView(); Text("Reading what each PR changes…").foregroundStyle(Theme.dim) }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if state.conflicts.isEmpty {
            ContentUnavailableView("No overlaps", systemImage: "checkmark.circle",
                description: Text("No two open PRs change the same files, so none is likely to conflict."))
        } else {
            HStack(spacing: 0) {
                ConflictCanvasView(minimum: minimum, showStacks: showStackLines, selected: $selected)
                Rectangle().fill(Theme.line).frame(width: 1)
                ConflictInspector(selected: $selected).frame(width: 340)
            }
        }
    }
}

struct PRErrorView: View {
    @Environment(AppState.self) private var state
    let message: String

    var body: some View {
        let m = message.lowercased()
        if m.contains("no git remotes") {
            ContentUnavailableView("No GitHub remote", systemImage: "link.badge.plus",
                description: Text("Add a GitHub remote to this repository to see its pull requests."))
        } else if m.contains("http 5") || m.contains("timeout") || m.contains("timed out") {
            ContentUnavailableView {
                Label("GitHub didn't respond in time", systemImage: "clock.badge.exclamationmark")
            } description: {
                Text("GitHub returned a server error while loading pull requests. This is usually temporary.")
            } actions: {
                Button("Try again") { Task { await state.loadPullRequests() } }.buttonStyle(PrimerButtonStyle())
            }
        } else if m.contains("auth") || m.contains("login") || m.contains("401") || m.contains("not logged") {
            ContentUnavailableView {
                Label("GitHub CLI isn't signed in", systemImage: "person.crop.circle.badge.exclamationmark")
            } description: {
                Text("Run `gh auth login` in Terminal, then try again.")
            } actions: {
                Button("Try again") { Task { await state.loadPullRequests() } }.buttonStyle(PrimerButtonStyle())
            }
        } else {
            ContentUnavailableView {
                Label("Can't load pull requests", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try again") { Task { await state.loadPullRequests() } }.buttonStyle(PrimerButtonStyle())
            }
        }
    }
}

/// Centered, width-capped scrolling column. Snapshot mode swaps in a plain VStack (ImageRenderer can't draw scroll views).
struct Scroller<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        if Snapshot.active {
            VStack(spacing: spacing) { content }
                .padding(16).frame(maxWidth: 820).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else {
            ScrollView {
                LazyVStack(spacing: spacing) { content }
                    .padding(16).frame(maxWidth: 820).frame(maxWidth: .infinity)
            }
        }
    }
}
