import SwiftUI
import ForkhandCore

/// One place on the path: a sidebar page, a pull request, or a run.
enum TrailStep: Hashable, Sendable {
    case section(String)
    case pr(Int)
    case run(String)
    init(_ kind: DrawerItem.Kind) { switch kind { case .pr(let n): self = .pr(n); case .run(let id): self = .run(id) } }
}

extension AppState {
    /// Called whenever the page on screen changes: keeps the path in step with it.
    func trailMoved() {
        if let v = activeView, let item = drawers.first(where: { $0.id == v }) {
            // The path starts at the sidebar page you were on when you opened the first thing.
            if trail.steps.count <= 1, trail.steps.first != .section(section.rawValue) { trail = Trail(.section(section.rawValue)) }
            trail.visit(TrailStep(item.kind))
        } else if activeView == nil {
            trail.restart(at: .section(section.rawValue))
        }
    }

    /// Goes to a step on the path. A page that was closed since is opened again.
    func go(to step: TrailStep) {
        switch step {
        case .section(let raw):
            if let s = Section(rawValue: raw), s != section { section = s } else { activeView = nil }
        case .pr(let n): show(.pr(n))
        case .run(let id): show(.run(id))
        }
    }

    private func show(_ kind: DrawerItem.Kind) {
        if let existing = drawers.first(where: { $0.kind == kind }) { activeView = existing.id; return }
        let item = DrawerItem(kind: kind)
        drawers.append(item); activeView = item.id
    }

    func trailBack() { if let s = trail.neighbour(-1) { go(to: s) } }
    func trailForward() { if let s = trail.neighbour(1) { go(to: s) } }

    func trailLabel(_ step: TrailStep) -> (icon: String, text: String) {
        switch step {
        case .section(let raw): return (Section(rawValue: raw)?.icon ?? "square", raw)
        case .pr(let n): return ("arrow.triangle.pull", Theme.prNumber(n) + " " + (pullRequest(n)?.title ?? "Pull request"))
        case .run(let id): return (jobRun(id)?.icon ?? "sparkles", jobRun(id)?.title ?? "Run")
        }
    }
}

/// The path you took, across the top of the page: where you started, each thing you opened from the last, and where you are. Click a step to
/// go back to it. Steps after where you are stay, dimmed, until you open something else from here.
struct TrailBar: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let trail = state.trail
        HStack(spacing: 2) {
            Button { state.trailBack() } label: { Image(systemName: "chevron.left").font(.scaled(size: 10, weight: .semibold)).accessibilityLabel("Back") }
                .buttonStyle(PrimerButtonStyle(variant: .ghost, size: .icon)).disabled(!trail.canGoBack).help("Back (⌘[)")
            Button { state.trailForward() } label: { Image(systemName: "chevron.right").font(.scaled(size: 10, weight: .semibold)).accessibilityLabel("Forward") }
                .buttonStyle(PrimerButtonStyle(variant: .ghost, size: .icon)).disabled(!trail.canGoForward).help("Forward (⌘])")
            Rectangle().fill(Theme.lineMuted).frame(width: 1, height: 14).padding(.horizontal, 6)
            ForEach(Array(trail.shown().enumerated()), id: \.offset) { pos, i in
                if pos > 0 { Image(systemName: "chevron.right").font(.scaled(size: 8, weight: .semibold)).foregroundStyle(Theme.faint).padding(.horizontal, 2).accessibilityHidden(true) }
                if let i { crumb(trail.steps[i], at: i, current: trail.index) }
                else { Text("…").font(Theme.Font.caption).foregroundStyle(Theme.faint).help("Steps not shown. Use Back to reach them.") }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).frame(height: 27)
        .background(Theme.sidebar)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private func crumb(_ step: TrailStep, at i: Int, current: Int) -> some View {
        let label = state.trailLabel(step)
        let here = i == current, ahead = i > current
        return Button { state.go(to: step) } label: {
            HStack(spacing: 5) {
                Image(systemName: label.icon).font(.scaled(size: 10)).accessibilityHidden(true)
                Text(verbatim: label.text).font(.scaled(size: 12, weight: here ? .semibold : .regular)).lineLimit(1).truncationMode(.tail)
            }
            .foregroundStyle(here ? Theme.foreground : ahead ? Theme.faint : Theme.mutedForeground)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(here ? Theme.accentFill : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
            .frame(maxWidth: here ? 320 : 220, alignment: .leading).fixedSize()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(here).layoutPriority(here ? 1 : 0)
        .help(here ? "You are here" : ahead ? "Go forward to \(label.text)" : "Go back to \(label.text)")
    }
}
