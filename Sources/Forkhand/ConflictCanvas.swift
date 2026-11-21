import SwiftUI
import AppKit
import ForkhandCore

extension ConflictSeverity {
    var color: Color { switch self { case .low: Theme.dim; case .medium: Theme.warn; case .high: Theme.bad } }
}

/// What the canvas shows: the PRs that overlap with another (and their stack neighbours), where they sit, and how they connect.
struct ConflictGraph {
    var nodes: [Int] = []
    var edges: [GraphEdge] = []
    var positions: [Int: Vec2] = [:]
    var hidden = 0                       // open PRs with nothing to show

    static func build(prs: [PullRequest], stacks: [PRStack], conflicts: [PRConflict], minimum: ConflictSeverity, showStacks: Bool,
                      isClean: (PRConflict) -> Bool) -> ConflictGraph {
        let shown = conflicts.filter { $0.severity >= minimum && !$0.realFiles.isEmpty && !isClean($0) }
        var ids = Set(shown.flatMap { [$0.a, $0.b] })
        var edges = shown.map { c -> GraphEdge in
            GraphEdge(a: c.a, b: c.b, kind: .conflict, strength: min(1, Double(c.weight) / 300 + (c.severity == .high ? 0.4 : c.severity == .medium ? 0.2 : 0)))
        }
        // A stack that has any PR on the canvas comes whole, so its shape is readable.
        var stackEdges: [GraphEdge] = []
        if showStacks {
            for s in stacks where s.isStacked && s.entries.contains(where: { ids.contains($0.pr.number) }) {
                for e in s.entries {
                    guard let parent = s.entries.first(where: { $0.pr.head == e.pr.base }) else { continue }
                    stackEdges.append(GraphEdge(a: parent.pr.number, b: e.pr.number, kind: .stack, strength: 1))
                }
            }
        }
        for e in stackEdges { ids.insert(e.a); ids.insert(e.b) }
        edges += stackEdges
        let nodes = ids.sorted()
        return ConflictGraph(nodes: nodes, edges: edges, positions: ConflictLayout.layout(nodes: nodes, edges: edges),
                             hidden: max(0, prs.count - nodes.count))
    }
}

struct ConflictCanvasView: View {
    @Environment(AppState.self) private var state
    var minimum: ConflictSeverity
    var showStacks: Bool
    @Binding var selected: Int?
    @State private var graph = ConflictGraph()
    @State private var builtFor = ""
    @State private var zoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var dragStart: CGSize?
    @State private var hover: Int?
    @State private var hovering = false
    @State private var monitor: Any?

    private var signature: String {
        "\(state.pullRequests.count)|\(state.conflicts.count)|\(state.conflicts.reduce(0) { $0 &+ $1.weight })|\(minimum.rawValue)|\(showStacks)|\(state.conflictChecks.count)"
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack(alignment: .topTrailing) {
                Canvas { ctx, sz in draw(&ctx, sz) }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 3)
                            .onChanged { v in
                                if dragStart == nil { dragStart = pan }
                                pan = CGSize(width: (dragStart?.width ?? 0) + v.translation.width, height: (dragStart?.height ?? 0) + v.translation.height)
                            }.onEnded { _ in dragStart = nil }
                    )
                    .simultaneousGesture(SpatialTapGesture().onEnded { t in selected = node(at: t.location, in: size) })
                    .gesture(MagnifyGesture().onChanged { v in zoom = min(4, max(0.3, zoom * (1 + (v.magnification - 1) * 0.12))) })
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let p): hovering = true; hover = node(at: p, in: size)
                        case .ended: hovering = false; hover = nil
                        }
                    }
                controls
            }
            .background(Theme.bg)
        }
        .onAppear {
            rebuild()
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { e in
                guard hovering else { return e }
                if e.modifierFlags.contains(.command) || e.modifierFlags.contains(.control) {
                    zoom = min(4, max(0.3, zoom * (1 + e.scrollingDeltaY * 0.01)))
                } else {
                    pan = CGSize(width: pan.width + e.scrollingDeltaX, height: pan.height + e.scrollingDeltaY)
                }
                return nil
            }
        }
        .onDisappear { if let m = monitor { NSEvent.removeMonitor(m); monitor = nil } }
        .onChange(of: signature) { rebuild() }
    }

    private func makeGraph() -> ConflictGraph {
        ConflictGraph.build(prs: state.pullRequests, stacks: state.stacks, conflicts: state.conflicts, minimum: minimum,
                            showStacks: showStacks, isClean: { state.isVerifiedClean($0) })
    }

    private func rebuild() {
        guard builtFor != signature else { return }
        builtFor = signature
        graph = makeGraph()
    }

    /// The graph to draw. Before `onAppear` has run (and in offscreen snapshots, where it never does) it is built on the spot.
    private var current: ConflictGraph { builtFor.isEmpty ? makeGraph() : graph }

    // MARK: geometry

    private func screen(_ v: Vec2, _ size: CGSize) -> CGPoint {
        let side = min(size.width, size.height) * 0.78 * zoom
        return CGPoint(x: size.width / 2 + pan.width + (v.x - 0.5) * side * (size.width > size.height ? 1.15 : 1),
                       y: size.height / 2 + pan.height + (v.y - 0.5) * side)
    }

    private func radius(_ n: Int) -> CGFloat {
        guard let pr = state.pullRequests.first(where: { $0.number == n }) else { return 8 }
        return 6 + min(9, CGFloat(log2(Double(pr.additions + pr.deletions) + 1)) * 0.9)
    }

    private func node(at p: CGPoint, in size: CGSize) -> Int? {
        current.nodes.filter { id in
            guard let v = current.positions[id] else { return false }
            let c = screen(v, size); let r = radius(id) + 4
            return (c.x - p.x) * (c.x - p.x) + (c.y - p.y) * (c.y - p.y) <= r * r
        }.min { a, b in radius(a) > radius(b) }
    }

    private func neighbours(of n: Int) -> Set<Int> {
        Set(current.edges.filter { $0.a == n || $0.b == n }.flatMap { [$0.a, $0.b] })
    }

    // MARK: drawing

    private func draw(_ ctx: inout GraphicsContext, _ size: CGSize) {
        let focus = selected ?? hover
        let near = focus.map(neighbours) ?? []
        let byID = Dictionary(state.conflicts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        let g = current
        for e in g.edges {
            guard let pa = g.positions[e.a], let pb = g.positions[e.b] else { continue }
            let a = screen(pa, size), b = screen(pb, size)
            let incident = focus == nil || e.a == focus || e.b == focus
            var path = Path(); path.move(to: a); path.addLine(to: b)
            switch e.kind {
            case .stack:
                ctx.stroke(path, with: .color(Theme.faint.opacity(incident ? 0.7 : 0.18)), style: StrokeStyle(lineWidth: 1.2, dash: [3, 4]))
            case .conflict:
                let sev = byID["\(min(e.a, e.b))-\(max(e.a, e.b))"]?.severity ?? .low
                ctx.stroke(path, with: .color(sev.color.opacity(incident ? 0.85 : 0.12)), style: StrokeStyle(lineWidth: 1 + 3.2 * e.strength, lineCap: .round))
            }
        }

        for id in g.nodes {
            guard let v = g.positions[id] else { continue }
            let c = screen(v, size), r = radius(id)
            let isFocus = id == focus
            let dim = focus != nil && !isFocus && !near.contains(id)
            let tier = state.prRisks[id]?.tier
            let ring = tier?.color ?? Theme.dim
            let rect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
            ctx.fill(Path(ellipseIn: rect), with: .color(Theme.panel.opacity(dim ? 0.5 : 1)))
            ctx.stroke(Path(ellipseIn: rect), with: .color(ring.opacity(dim ? 0.25 : 1)), lineWidth: isFocus ? 3.5 : 2.2)
            if isFocus { ctx.stroke(Path(ellipseIn: rect.insetBy(dx: -4, dy: -4)), with: .color(Theme.accent.opacity(0.7)), lineWidth: 1.5) }
            if zoom >= 0.7 || isFocus || near.contains(id) {
                let label = Text(verbatim: "#\(id)").font(.scaled(size: 10.5, weight: isFocus ? .semibold : .regular, design: .monospaced))
                    .foregroundColor(dim ? Theme.faint : Theme.dim)
                ctx.draw(ctx.resolve(label), at: CGPoint(x: c.x, y: c.y + r + 9))
            }
        }

        if let h = hover ?? selected, let pr = state.pullRequests.first(where: { $0.number == h }), let v = g.positions[h] {
            let c = screen(v, size)
            let text = ctx.resolve(Text(verbatim: String(pr.title.prefix(70))).font(.scaled(size: 12, weight: .medium)).foregroundColor(Theme.text))
            let ts = text.measure(in: CGSize(width: 420, height: 40))
            let box = CGRect(x: min(max(8, c.x - ts.width / 2 - 8), size.width - ts.width - 24), y: max(8, c.y - radius(h) - ts.height - 22), width: ts.width + 16, height: ts.height + 10)
            ctx.fill(Path(roundedRect: box, cornerRadius: 6), with: .color(Theme.raised))
            ctx.stroke(Path(roundedRect: box, cornerRadius: 6), with: .color(Theme.line), lineWidth: 1)
            ctx.draw(text, at: CGPoint(x: box.midX, y: box.midY))
        }
    }

    private var controls: some View {
        HStack(spacing: 2) {
            Button { zoom = max(0.3, zoom / 1.25) } label: { Image(systemName: "minus").accessibilityLabel("Zoom out") }
            Button { zoom = 1; pan = .zero } label: { Text("Fit").font(.scaled(size: 12)) }
            Button { zoom = min(4, zoom * 1.25) } label: { Image(systemName: "plus").accessibilityLabel("Zoom in") }
        }
        .buttonStyle(.plain).foregroundStyle(Theme.dim)
        .padding(.horizontal, 10).frame(height: 25)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 7)).overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.line))
        .padding(10)
    }
}

/// The side panel of the canvas: what the selected PR may conflict with, and a real merge check for each pair.
struct ConflictInspector: View {
    @Environment(AppState.self) private var state
    @Binding var selected: Int?

    var body: some View {
        PageScroll {
            VStack(alignment: .leading, spacing: 14) {
                if let n = selected, let pr = state.pullRequests.first(where: { $0.number == n }) { detail(pr) } else { overview }
            }.padding(13).frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(Theme.panel)
    }

    // MARK: nothing selected

    private var overview: some View {
        let real = state.conflicts.filter { !$0.realFiles.isEmpty && !state.isVerifiedClean($0) }
        let hot = Dictionary(grouping: real.flatMap { [$0.a, $0.b] }, by: { $0 }).mapValues(\.count).sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(8)
        return VStack(alignment: .leading, spacing: 14) {
            Text("Conflict radar").font(.scaled(size: 15, weight: .semibold))
            Text("Each dot is an open PR. A line joins two PRs that change some of the same files. Thick red lines are the likely painful ones; dashed grey lines are stacks.")
                .font(.scaled(size: 12.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 16) {
                stat("\(real.count)", "pairs overlap"); stat("\(real.filter { $0.severity == .high }.count)", "high"); stat("\(real.filter { $0.severity == .medium }.count)", "medium")
            }
            if !hot.isEmpty {
                Text("Most entangled").font(.scaled(size: 11.5, weight: .medium)).foregroundStyle(Theme.faint)
                ForEach(Array(hot), id: \.key) { n, count in
                    if let pr = state.pullRequests.first(where: { $0.number == n }) {
                        Button { selected = n } label: {
                            HStack(spacing: 8) {
                                Text(verbatim: "#\(n)").font(.scaled(size: 12, design: .monospaced)).foregroundStyle(Theme.dim)
                                Text(verbatim: pr.title).font(.scaled(size: 12.5)).foregroundStyle(Theme.text).lineLimit(1).opensPR(n)
                                Spacer(minLength: 6)
                                Text(verbatim: "\(count)").font(.scaled(size: 12).monospacedDigit()).foregroundStyle(Theme.faint)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
            Text("This is a prediction from file lists. Two PRs can edit one file in different places and merge cleanly: select a PR and check a pair to run the real merge.")
                .font(.scaled(size: 11.5)).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.scaled(size: 20, weight: .semibold).monospacedDigit())
            Text(label).font(.scaled(size: 11.5)).foregroundStyle(Theme.dim)
        }
    }

    // MARK: one PR

    @ViewBuilder private func detail(_ pr: PullRequest) -> some View {
        let mine = state.conflicts.filter { $0.involves(pr.number) && !$0.realFiles.isEmpty }
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button { selected = nil } label: { Label("All", systemImage: "chevron.left") }.buttonStyle(.plain).font(.scaled(size: 12)).foregroundStyle(Theme.accent)
                Spacer()
                RiskLabel(risk: state.prRisks[pr.number])
            }
            Button { state.openPR(pr.number) } label: { Text(verbatim: pr.title).font(.scaled(size: 14, weight: .semibold)).foregroundStyle(Theme.text).multilineTextAlignment(.leading) }.buttonStyle(.plain).help("Open this pull request")
            HStack(spacing: 8) {
                Text(verbatim: Theme.prNumber(pr.number)).font(.scaled(size: 12, design: .monospaced)).foregroundStyle(Theme.dim)
                BranchRef(name: pr.head)
            }
            HStack(spacing: 8) {
                Text(verbatim: pr.author).foregroundStyle(Theme.dim)
                Text(verbatim: "+\(pr.additions)").foregroundStyle(Theme.good); Text(verbatim: "−\(pr.deletions)").foregroundStyle(Theme.bad)
            }.font(.scaled(size: 12).monospacedDigit())
        }
        if mine.isEmpty {
            Text(state.prDetails[pr.number] == nil ? "Its files haven't been read yet." : "No other open PR changes the same files.")
                .font(.scaled(size: 12.5)).foregroundStyle(Theme.dim)
        } else {
            Text("May conflict with · \(mine.count)").font(.scaled(size: 11.5, weight: .medium)).foregroundStyle(Theme.faint)
            ForEach(mine) { c in pair(c, me: pr.number) }
        }
    }

    private func pair(_ c: PRConflict, me: Int) -> some View {
        let other = c.other(than: me)
        let otherPR = state.pullRequests.first { $0.number == other }
        let check = state.conflictChecks[c.id]
        let running = state.conflictChecking.contains(c.id)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Circle().fill(check?.outcome == .clean ? Theme.good : c.severity.color).frame(width: 7, height: 7).padding(.top, 5)
                VStack(alignment: .leading, spacing: 1) {
                    Button { selected = other } label: {
                        Text(verbatim: "#\(other)  \(otherPR?.title ?? "")").font(.scaled(size: 12.5, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(2).multilineTextAlignment(.leading)
                    }.buttonStyle(.plain)
                    Text(verbatim: "\(c.realFiles.count) shared file\(c.realFiles.count == 1 ? "" : "s") · \(c.severity.title.lowercased())")
                        .font(.scaled(size: 11.5)).foregroundStyle(Theme.dim)
                }
            }
            ForEach(c.realFiles.prefix(4), id: \.path) { f in
                Text(verbatim: f.path).font(.scaled(size: 11.5, design: .monospaced)).foregroundStyle(Theme.faint).lineLimit(1).truncationMode(.head).padding(.leading, 15)
            }
            if c.realFiles.count > 4 { Text(verbatim: "+\(c.realFiles.count - 4) more").font(.scaled(size: 11.5)).foregroundStyle(Theme.faint).padding(.leading, 15) }
            HStack(spacing: 8) {
                switch check?.outcome {
                case .clean?: Label("Merges cleanly", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.good)
                case .conflicts(let files)?:
                    Label("Conflicts in \(files.count) file\(files.count == 1 ? "" : "s")", systemImage: "xmark.octagon.fill").foregroundStyle(Theme.bad)
                case .couldNotCheck(let why)?: Text(verbatim: why).foregroundStyle(Theme.warn).lineLimit(2)
                case nil: EmptyView()
                }
                Spacer(minLength: 4)
                Button { Task { await state.checkConflict(c) } } label: {
                    if running { ProgressView().controlSize(.mini) } else { Text(check == nil ? "Check merge" : "Recheck") }
                }.buttonStyle(PrimerButtonStyle()).disabled(running)
            }.font(.scaled(size: 12)).padding(.leading, 15)
            if case .conflicts(let files)? = check?.outcome, !files.isEmpty {
                ForEach(files.prefix(5), id: \.self) { f in
                    Text(verbatim: f).font(.scaled(size: 11.5, design: .monospaced)).foregroundStyle(Theme.bad).lineLimit(1).truncationMode(.head).padding(.leading, 15)
                }
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bg, in: RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.lineMuted))
    }
}
