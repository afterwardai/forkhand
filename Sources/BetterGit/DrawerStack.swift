import SwiftUI
import BetterGitCore

/// One drawer over the right side of the app, holding every open panel. The drawer has a single width, which you drag from its left edge;
/// the panels inside all share it equally, and scroll sideways once splitting it would make them narrower than `minPanel`.
struct DrawerStack: View {
    @Environment(AppState.self) private var state
    @AppStorage("sidebarVisible") private var sidebarVisible = true
    @AppStorage("sidebarWidth") private var sidebarWidth = 250.0
    static let minPanel: CGFloat = 420
    static let autoPanel: CGFloat = 520

    /// How wide the whole drawer is, and the most it may be. Docked, the page keeps room for its sidebar and a usable list; floating, only a strip.
    static func layout(width: CGFloat, panels: Int, wanted: Double?, docked: Bool, sidebar: CGFloat) -> (total: CGFloat, avail: CGFloat) {
        let n = CGFloat(max(panels, 1))
        let avail = max(docked ? width - sidebar - 340 : width - 48, minPanel)
        return (min(max(wanted.map { CGFloat($0) } ?? n * autoPanel, minPanel), avail), avail)
    }

    var body: some View {
        GeometryReader { geo in
            let n = max(state.drawers.count, 1)
            let (total, avail) = Self.layout(width: geo.size.width, panels: n, wanted: state.drawerTotal, docked: state.drawerDocked, sidebar: sidebarVisible ? CGFloat(sidebarWidth) : 0)
            let panelW = max(Self.minPanel, (total / CGFloat(n)).rounded(.down))
            let scrolls = panelW * CGFloat(n) > total + 0.5
            let panes = HStack(spacing: 0) {
                ForEach(Array(state.drawers.enumerated()), id: \.element.id) { i, d in
                    if i > 0 { Rectangle().fill(Theme.line).frame(width: 1) }
                    DrawerPane(item: d, isLast: d.id == state.drawers.last?.id).frame(width: panelW).id(d.id)
                }
            }
            Group {
                if Snapshot.active { panes }
                else {
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: scrolls) { panes }
                            .onChange(of: state.drawerFocus) { _, f in
                                if let f { withAnimation(.snappy(duration: 0.25)) { proxy.scrollTo(f.id, anchor: .center) } }
                            }
                    }
                }
            }
            .frame(width: total, height: geo.size.height)
            .background(Theme.background)
            .overlay(alignment: .leading) { EdgeHandle(total: total, avail: avail) }
            .shadow(color: .black.opacity(state.drawerDocked ? 0.25 : 0.55), radius: state.drawerDocked ? 10 : 24, x: -8)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .trailing)
        }
        .allowsHitTesting(!state.drawers.isEmpty && !state.drawerHidden)
    }
}

/// The drawer's left edge: drag to make the whole drawer wider or narrower. Double-click lets it size itself again.
private struct EdgeHandle: View {
    @Environment(AppState.self) private var state
    let total: CGFloat
    let avail: CGFloat
    @State private var start: CGFloat?

    var body: some View {
        DrawerHandle(help: "Drag to resize the drawer. Double-click to size it to its panels.",
                     drag: { t in
                         if start == nil { start = total }
                         state.drawerTotal = Double(min(max((start ?? total) - t, DrawerStack.minPanel), avail))
                     },
                     end: { start = nil },
                     reset: { state.drawerTotal = nil })
    }
}

/// One panel's content.
private struct DrawerPane: View {
    @Environment(AppState.self) private var state
    let item: DrawerItem
    let isLast: Bool

    var body: some View {
        switch item.kind {
        case .pr(let n):
            if let pr = state.pullRequest(n) { PRDrawer(pr: pr, drawerID: item.id, isLast: isLast) }
            else { missing("Pull request \(Theme.prNumber(n)) isn't loaded. It may be closed or in another repository.") }
        case .run(let id):
            if let run = state.jobRun(id) { RunDrawer(run: run, drawerID: item.id, isLast: isLast) }
            else { missing("That run was deleted.") }
        }
    }

    private func missing(_ text: String) -> some View {
        VStack(spacing: 12) {
            HStack { Spacer(); IconButton(symbol: "xmark", help: "Close") { state.closeDrawer(item.id) } }.padding(10)
            Text(text).font(Theme.Font.body).foregroundStyle(Theme.mutedForeground).multilineTextAlignment(.center).padding(24)
            Spacer()
        }.background(Theme.background)
    }
}

/// Close button for a panel. Escape closes the one on the far right, so it peels them off one at a time.
struct DrawerClose: View {
    @Environment(AppState.self) private var state
    let id: UUID
    let isLast: Bool
    var body: some View {
        let b = IconButton(symbol: "xmark", help: isLast ? "Close (Esc)" : "Close this panel") { state.closeDrawer(id) }
        HStack(spacing: 6) {
            if isLast {
                IconButton(symbol: state.drawerDocked ? "rectangle.on.rectangle" : "sidebar.right", help: state.drawerDocked ? "Float over the page (⇧⌘\\)" : "Dock beside the page (⇧⌘\\)") {
                    withAnimation(.snappy(duration: 0.22)) { state.drawerDocked.toggle() }
                }
                IconButton(symbol: "eye.slash", help: "Hide the drawer, keep its panels (⌘\\)") { state.toggleDrawer() }
            }
            if isLast && state.drawers.count > 1 {
                IconButton(symbol: "rectangle.stack.badge.minus", help: "Close all \(state.drawers.count) panels") { state.closeAllDrawers() }
            }
            if isLast { b.keyboardShortcut(.cancelAction) } else { b }
        }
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
                Image(systemName: live.icon).font(.scaled(size: 13)).foregroundStyle(Theme.agent)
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
                Button { state.selectedJobID = live.id; state.section = .jobs; state.closeAllDrawers() } label: { Image(systemName: "arrow.up.forward.square") }
                    .buttonStyle(PrimerButtonStyle(variant: .ghost, size: .icon)).help("Open in Runs")
                DrawerClose(id: drawerID, isLast: isLast)
            }
            .padding(.horizontal, 14).frame(height: 46).background(Theme.card)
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
                        Image(systemName: "chevron.right").font(.scaled(size: 9, weight: .bold)).rotationEffect(.degrees(open ? 90 : 0)).foregroundStyle(Theme.faint)
                        Text("Related").font(Theme.Font.bodyStrong)
                        Text("\(total)").font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.faint)
                        Text("open beside this one").font(Theme.Font.caption).foregroundStyle(Theme.faint)
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                if open {
                    ForEach(gs) { g in
                        VStack(alignment: .leading, spacing: 5) {
                            Label { Text("\(g.title) · \(g.items.count)") } icon: { Image(systemName: g.icon) }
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
            .padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading).background(Theme.card)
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

/// The grab bar on the drawer's left edge: a visible grip that lights up on hover, with a generous hit area and the resize cursor.
struct DrawerHandle: View {
    var help = ""
    let drag: (CGFloat) -> Void           // total horizontal drag so far; negative is leftwards
    let end: () -> Void
    let reset: () -> Void
    @State private var hover = false
    @State private var dragging = false

    var body: some View {
        ZStack {
            Rectangle().fill(hover || dragging ? Theme.primary.opacity(0.7) : Theme.line).frame(width: hover || dragging ? 2 : 1)
            Capsule().fill(hover || dragging ? Theme.primary : Theme.faint.opacity(0.7)).frame(width: 4, height: 34)
        }
        .frame(width: 14).frame(maxHeight: .infinity).contentShape(Rectangle())
        .padding(.horizontal, -3)                                           // overlap the neighbours so the visible line stays one point wide
        .onHover { inside in
            hover = inside
            if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        }
        .onTapGesture(count: 2) { reset() }
        .highPriorityGesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { v in dragging = true; drag(v.translation.width) }
                .onEnded { _ in dragging = false; end() }
        )
        .help(help)
        .onDisappear { if hover { NSCursor.pop(); hover = false } }
    }
}
