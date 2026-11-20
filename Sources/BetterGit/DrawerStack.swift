import SwiftUI
import BetterGitCore

/// The panels over the right side of the app. They sit on top of the page rather than pushing it, stand side by side, scroll sideways when they
/// don't all fit, and each can be dragged wider or narrower by its left edge.
struct DrawerStack: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        GeometryReader { geo in
            let avail = max(geo.size.width - 48, 360)                       // always leave a strip of the page visible
            let total = state.drawers.reduce(0) { $0 + CGFloat($1.width) + 1 }
            let last = state.drawers.last?.id
            let panes = HStack(spacing: 0) {
                ForEach($state.drawers) { $d in DrawerPane(item: $d, isLast: d.id == last).id(d.id) }
            }
            Group {
                if Snapshot.active { panes }
                else {
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: total > avail) { panes }
                            .onChange(of: state.drawerFocus) { _, f in
                                if let f { withAnimation(.snappy(duration: 0.25)) { proxy.scrollTo(f.id, anchor: .center) } }
                            }
                            .onAppear { if let l = last { proxy.scrollTo(l, anchor: .trailing) } }
                    }
                }
            }
            .frame(width: min(total, avail), height: geo.size.height)
            .background(Theme.background)
            .overlay(alignment: .leading) { Rectangle().fill(Theme.line).frame(width: 1) }
            .shadow(color: .black.opacity(0.55), radius: 24, x: -8)
            .overlay(alignment: .bottomLeading) {
                if state.drawers.count > 1 {
                    Button { state.closeAllDrawers() } label: { Label("Close all \(state.drawers.count)", systemImage: "xmark") }
                        .buttonStyle(PrimerButtonStyle(variant: .secondary, size: .sm)).padding(12).shadow(color: .black.opacity(0.4), radius: 8, y: 2)
                }
            }
            .allowsHitTesting(true)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .trailing)
        }
        .allowsHitTesting(!state.drawers.isEmpty)
    }
}

/// One panel: a drag handle on its left edge and its content.
private struct DrawerPane: View {
    @Environment(AppState.self) private var state
    @Binding var item: DrawerItem
    let isLast: Bool

    var body: some View {
        HStack(spacing: 0) {
            ResizeHandle(width: $item.width, range: 380...1100, direction: -1, reset: item.kind.isRun ? 640 : 560)
            content.frame(width: CGFloat(item.width))
        }
        .onChange(of: item.width) { _, w in if !item.kind.isRun { state.drawerWidth = w } }
    }

    @ViewBuilder private var content: some View {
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
        if isLast { b.keyboardShortcut(.cancelAction) } else { b }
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
                Image(systemName: live.icon).font(.system(size: 13)).foregroundStyle(Theme.agent)
                Text(live.label).font(Theme.Font.bodyStrong).lineLimit(1)
                switch live.status {
                case .running: Chip(text: "Running", tone: .agent, dot: true)
                case .done: Chip(text: "Done", tone: .good)
                case .failed: Chip(text: "Failed", tone: .bad)
                case .queued: Chip(text: "Queued", tone: .neutral)
                case .awaitingApproval: Chip(text: "Needs approval", tone: .warn, dot: true)
                }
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

/// Where a PR leads: the PR it is stacked on, PRs stacked on it, PRs that may conflict with it, and PRs its description mentions.
struct RelatedBar: View {
    @Environment(AppState.self) private var state
    let pr: PullRequest
    let drawerID: UUID

    private struct Rel: Identifiable { let number: Int; let why: String; let icon: String; var id: Int { number } }

    private var related: [Rel] {
        var out: [Rel] = []
        func add(_ n: Int, _ why: String, _ icon: String) { if n != pr.number, !out.contains(where: { $0.number == n }), state.pullRequest(n) != nil { out.append(Rel(number: n, why: why, icon: icon)) } }
        if let parent = state.pullRequests.first(where: { $0.head == pr.base }) { add(parent.number, "stacked on", "arrow.turn.left.up") }
        for c in state.pullRequests where c.base == pr.head { add(c.number, "stacked on this", "arrow.turn.right.down") }
        for c in state.conflicts where c.involves(pr.number) && !c.realFiles.isEmpty && !state.isVerifiedClean(c) { add(c.other(than: pr.number), "may conflict", "arrow.triangle.merge") }
        let body = state.prDetails[pr.number]?.body ?? ""
        var i = body.startIndex
        while let h = body[i...].firstIndex(of: "#") {
            let digits = body[body.index(after: h)...].prefix { $0.isNumber }
            if let n = Int(digits), !digits.isEmpty { add(n, "mentioned", "number") }
            i = body.index(after: h)
        }
        return out
    }

    var body: some View {
        let rel = related
        if !rel.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "point.3.connected.trianglepath.dotted").font(.system(size: 11)).foregroundStyle(Theme.mutedForeground)
                    Text("Related").font(Theme.Font.bodyStrong)
                    Text("opens beside this one").font(Theme.Font.caption).foregroundStyle(Theme.faint)
                }
                FlowLayout(spacing: 6) {
                    ForEach(rel.prefix(12)) { r in
                        Button { state.openPR(r.number, from: drawerID) } label: {
                            HStack(spacing: 6) {
                                Image(systemName: r.icon).font(.system(size: 10)).foregroundStyle(r.why == "may conflict" ? Theme.warning : Theme.mutedForeground)
                                Text(Theme.prNumber(r.number)).font(Theme.Font.mono.monospacedDigit())
                                Text(r.why).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground)
                                if let t = state.pullRequest(r.number)?.title { Text(t).font(Theme.Font.caption).foregroundStyle(Theme.faint).lineLimit(1).frame(maxWidth: 160) }
                            }
                            .padding(.horizontal, 8).frame(height: 24)
                            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.input))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10).background(Theme.card)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
        }
    }
}
