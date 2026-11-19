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
            switch pr.review {
            case .approved: Pill(text: "Approved", color: Theme.good)
            case .changesRequested: Pill(text: "Changes requested", color: Theme.bad)
            case .required: Pill(text: "Needs review", color: Theme.warn)
            case .none: EmptyView()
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
    let stack: PRStack
    var showAuthor = true

    var body: some View {
        let ordered = Array(stack.entries.reversed())
        VStack(alignment: .leading, spacing: 0) {
            if stack.isStacked {
                HStack {
                    Text("Stack of \(stack.entries.count)").font(.callout.weight(.semibold))
                    Spacer()
                    Text("+\(stack.additions)").foregroundStyle(Theme.good)
                    Text("−\(stack.deletions)").foregroundStyle(Theme.bad)
                }
                .font(.caption.monospacedDigit())
                .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 2)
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

    var body: some View {
        let pr = entry.pr
        let color = statusColor(pr)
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
                HoverLink(text: pr.title, url: pr.url, font: .callout.weight(.medium), color: Theme.text)
                HStack(spacing: 8) {
                    HoverLink(text: Theme.prNumber(pr.number), url: pr.url, font: .system(.caption, design: .monospaced), color: Theme.dim)
                    BranchRef(name: pr.head)
                    if let k = pr.agent { AgentTag(kind: k) }
                    if showParent, let p = parent { Pill(text: "on " + Theme.prNumber(p.pr.number), color: Theme.accent) }
                }.font(.system(.caption, design: .monospaced))
            }
            Spacer(minLength: 8)
            PRBadges(pr: pr)
            HStack(spacing: 4) {
                Text("+\(pr.additions)").foregroundStyle(Theme.good)
                Text("−\(pr.deletions)").foregroundStyle(Theme.bad)
            }.font(.caption.monospacedDigit())
        }
        .padding(.trailing, 14)
        .contentShape(Rectangle())
        .contextMenu {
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
    @State private var onlyStacked = false

    var body: some View {
        let shown = state.stacks.filter { !onlyStacked || $0.isStacked }
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Toggle("Stacked only", isOn: $onlyStacked).toggleStyle(.switch).controlSize(.small)
                Spacer()
                Text("\(state.pullRequests.count) open").foregroundStyle(Theme.dim)
                Text("\(state.stacks.filter(\.isStacked).count) stacks").foregroundStyle(Theme.dim)
            }
            .font(.callout).padding(.horizontal, 16).padding(.vertical, 10)
            Divider().overlay(Theme.line)
            if let e = state.prError {
                PRErrorView(message: e)
            } else if shown.isEmpty && !state.prLoading {
                ContentUnavailableView("No open pull requests", systemImage: "tray",
                    description: Text("Open PRs on this repository appear here, grouped into stacks."))
            } else {
                Scroller(spacing: 14) { ForEach(shown) { StackCard(stack: $0) } }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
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
