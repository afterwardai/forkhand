import SwiftUI
import ForkhandCore

/// Close button for a view. Escape closes the view on screen.
struct DrawerClose: View {
    @Environment(AppState.self) private var state
    let id: UUID
    let isLast: Bool
    var body: some View {
        IconButton(symbol: "xmark", help: "Close this view (Esc)") { state.closeDrawer(id) }.keyboardShortcut(.cancelAction)
    }
}

// MARK: Job result in a panel

struct RunDrawer: View {
    @Environment(AppState.self) private var state
    let run: JobRun
    let drawerID: UUID
    let isLast: Bool

    var body: some View {
        let live = state.jobRun(run.id) ?? run
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: live.icon).font(.scaled(size: 13)).foregroundStyle(Theme.agent).accessibilityHidden(true)
                Text(live.label).font(Theme.Font.bodyStrong).lineLimit(1)
                switch live.status {
                case .running: Chip(text: "Running", tone: .agent, dot: true)
                case .done: Chip(text: "Done", tone: .good)
                case .failed: Chip(text: "Failed", tone: .bad)
                case .queued: Chip(text: "Queued", tone: .neutral)
                case .awaitingApproval: Chip(text: "Needs approval", tone: .warn, dot: true)
                }
                if let p = live.posts.last { PostChip(post: p, pr: live.prNumber) }
                Spacer(minLength: 8)
                if let n = live.prNumber, state.pullRequest(n) != nil {
                    Button { state.openPR(n, from: drawerID) } label: { Label(Theme.prNumber(n), systemImage: "arrow.triangle.pull") }
                        .buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm)).help("Open the pull request")
                }
                Button { state.selectedJobID = live.id; state.section = .jobs } label: { Image(systemName: "arrow.up.forward.square").accessibilityLabel("Open in Runs") }
                    .buttonStyle(PrimerButtonStyle(variant: .ghost, size: .icon)).help("Open in Runs")
                DrawerClose(id: drawerID, isLast: isLast)
            }
            .padding(.horizontal, 14).frame(height: 41).background(Theme.card)
            Rectangle().fill(Theme.line).frame(height: 1)
            JobResultView(run: live).id(live.id)
        }.background(Theme.background)
    }
}

// MARK: Related pull requests

/// Where a PR leads, grouped by why: stacked PRs, PRs that may conflict (with how many files they share), PRs its description mentions.
/// Short by default so a PR that clashes with many others doesn't push its own content off the panel.
struct RelatedBar: View {
    @Environment(AppState.self) private var state
    let pr: PullRequest
    let drawerID: UUID
    @State private var open = true
    @State private var expanded: Set<String> = []
    private let shown = 5

    private struct Rel: Identifiable { let number: Int; let files: Int?; var id: Int { number } }
    private struct Group: Identifiable { let title: String; let icon: String; let tint: Color; let items: [Rel]; var id: String { title } }

    private var groups: [Group] {
        var seen: Set<Int> = [pr.number]
        func take(_ items: [Rel]) -> [Rel] { items.filter { seen.insert($0.number).inserted && state.pullRequest($0.number) != nil } }
        let stack = take(([state.pullRequests.first(where: { $0.head == pr.base })?.number].compactMap { $0 } + state.pullRequests.filter { $0.base == pr.head }.map(\.number)).map { Rel(number: $0, files: nil) })
        let clashes = take(state.conflicts.filter { $0.involves(pr.number) && !$0.realFiles.isEmpty && !state.isVerifiedClean($0) }
            .sorted { $0.realFiles.count > $1.realFiles.count }.map { Rel(number: $0.other(than: pr.number), files: $0.realFiles.count) })
        var mentioned: [Rel] = []
        let body = state.prDetails[pr.number]?.body ?? ""
        var i = body.startIndex
        while let h = body[i...].firstIndex(of: "#") {
            let digits = body[body.index(after: h)...].prefix { $0.isNumber }
            if let n = Int(digits), !digits.isEmpty { mentioned.append(Rel(number: n, files: nil)) }
            i = body.index(after: h)
        }
        return [Group(title: "Stacked", icon: "square.stack.3d.up", tint: Theme.mutedForeground, items: stack),
                Group(title: "May conflict", icon: "arrow.triangle.merge", tint: Theme.warning, items: clashes),
                Group(title: "Mentioned", icon: "number", tint: Theme.mutedForeground, items: take(mentioned))].filter { !$0.items.isEmpty }
    }

    var body: some View {
        let gs = groups, total = gs.reduce(0) { $0 + $1.items.count }
        if total > 0 {
            VStack(alignment: .leading, spacing: 8) {
                Button { open.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right").font(.scaled(size: 9, weight: .bold)).rotationEffect(.degrees(open ? 90 : 0)).foregroundStyle(Theme.faint).accessibilityHidden(true)
                        Text("Related").font(Theme.Font.bodyStrong)
                        Text("\(total)").font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.faint)
                        Text("open beside this one").font(Theme.Font.caption).foregroundStyle(Theme.faint)
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                if open {
                    ForEach(gs) { g in
                        VStack(alignment: .leading, spacing: 5) {
                            Label { Text("\(g.title) · \(g.items.count)") } icon: { Image(systemName: g.icon).accessibilityHidden(true) }
                                .font(Theme.Font.caption).foregroundStyle(g.tint)
                            let all = expanded.contains(g.title)
                            FlowLayout(spacing: 5) {
                                ForEach(all ? g.items : Array(g.items.prefix(shown))) { r in chip(r, g) }
                                if g.items.count > shown {
                                    Button { if all { expanded.remove(g.title) } else { expanded.insert(g.title) } } label: {
                                        Text(all ? "Show fewer" : "+\(g.items.count - shown) more").font(Theme.Font.caption).foregroundStyle(Theme.info).padding(.horizontal, 6).frame(height: 24)
                                    }.buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading).background(Theme.card)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
        }
    }

    private func chip(_ r: Rel, _ g: Group) -> some View {
        let title = state.pullRequest(r.number)?.title ?? ""
        return Button { state.openPR(r.number, from: drawerID) } label: {
            HStack(spacing: 5) {
                Text(Theme.prNumber(r.number)).font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.foreground)
                if let f = r.files { Text("\(f) file\(f == 1 ? "" : "s")").font(Theme.Font.caption).foregroundStyle(g.tint) }
                else { Text(title).font(Theme.Font.caption).foregroundStyle(Theme.faint).lineLimit(1).frame(maxWidth: 130, alignment: .leading) }
            }
            .padding(.horizontal, 8).frame(height: 24)
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(g.title == "May conflict" ? Theme.warning.opacity(0.35) : Theme.input))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).help("\(Theme.prNumber(r.number)) \(title)" + (r.files.map { " shares \($0) file\($0 == 1 ? "" : "s") with this PR" } ?? ""))
    }
}
