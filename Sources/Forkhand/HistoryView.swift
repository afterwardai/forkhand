import SwiftUI
import ForkhandCore

enum GraphStyle {
    static let rowHeight: CGFloat = 36
    static let laneWidth: CGFloat = 16
    static let maxLanes = 6
    static let palette: [Color] = [0x5B8CFF, 0x3DD68C, 0xFFB454, 0xB07CFF, 0xFF6B9A, 0x2FD0D0, 0xFF7A59, 0x9AA7FF]
        .map { Color(hex: $0) }
    static func color(_ lane: Int) -> Color { palette[lane % palette.count] }
    static func x(_ lane: Int) -> CGFloat { laneWidth * CGFloat(min(lane, maxLanes - 1)) + laneWidth / 2 + 6 }
}

/// "15m", "3h", "2d", "5w", "8mo", "2y": short enough never to wrap.
func shortAge(_ d: Date) -> String {
    let s = max(0, Int(Date.now.timeIntervalSince(d)))
    switch s {
    case ..<60: return "now"
    case ..<3600: return "\(s / 60)m"
    case ..<86_400: return "\(s / 3600)h"
    case ..<604_800: return "\(s / 86_400)d"
    case ..<2_592_000: return "\(s / 604_800)w"
    case ..<31_536_000: return "\(s / 2_592_000)mo"
    default: return "\(s / 31_536_000)y"
    }
}

/// Which columns fit. Message always gets whatever is left.
struct Columns {
    let gutter: CGFloat, chipMax: CGFloat
    let author: CGFloat?   // nil = hidden
    let sha: Bool
    static func forWidth(_ w: CGFloat) -> Columns {
        if w >= 760 { return Columns(gutter: 170, chipMax: 118, author: 120, sha: true) }
        if w >= 560 { return Columns(gutter: 126, chipMax: 84, author: 96, sha: false) }
        return Columns(gutter: 112, chipMax: 84, author: nil, sha: false)
    }
}

struct HistoryView: View {
    @Environment(AppState.self) private var state
    @AppStorage("detailWidth") private var storedDetail = 480.0
    @FocusState private var focused: Bool
    @State private var confirm: CommitConfirm?

    /// A commit action that creates a commit or moves HEAD, confirmed in one click.
    struct CommitConfirm: Identifiable { enum Kind { case revert, cherryPick }; let kind: Kind; let commit: Commit; var id: String { "\(kind)-\(commit.hash)" } }

    var body: some View {
        GeometryReader { geo in
            let total = geo.size.width
            // Wide: always show the detail pane. Narrow: only once a commit is selected.
            let showDetail = total >= 1000 || state.selectedCommit != nil
            let detailW = CGFloat(min(max(storedDetail, 320), max(320, Double(total) * 0.68)))
            let listW = total - (showDetail ? detailW + 1 : 0)
            let cols = Columns.forWidth(listW)
            let lanes = max(1, min(state.rows.map(\.laneCount).max() ?? 1, GraphStyle.maxLanes))
            let graphWidth = max(44, CGFloat(lanes) * GraphStyle.laneWidth + 12)   // wide enough for the "Graph" header

            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    scopeBar
                    Rectangle().fill(Theme.line).frame(height: 1)
                    ColumnHeader(graphWidth: graphWidth, cols: cols)
                    Rectangle().fill(Theme.line).frame(height: 1)
                    if Snapshot.active {
                        // ImageRenderer draws neither ScrollView nor lazy stacks.
                        VStack(spacing: 0) { rowItems(graphWidth: graphWidth, cols: cols) }
                            .frame(maxHeight: .infinity, alignment: .top).clipped()
                    } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 0) { rowItems(graphWidth: graphWidth, cols: cols) }
                        }
                        .onChange(of: state.scrollTarget) { _, id in
                            guard let id else { return }
                            withAnimation(.snappy(duration: 0.15)) { proxy.scrollTo(id, anchor: state.scrollCentered ? .center : nil) }
                            state.scrollTarget = nil
                        }
                    }
                    }
                }
                .frame(width: listW)
                if showDetail {
                    ResizeHandle(width: $storedDetail, range: 320...1000, direction: -1, reset: 480)
                    HistoryDetail(row: state.rows.first { $0.id == state.selectedCommit }, files: state.files)
                        .task { if !state.sessionsLoaded { await state.loadSessions() } }
                        .id(state.selectedCommit)
                        .frame(width: detailW)
                        .frame(maxHeight: .infinity)
                        .background(Theme.panel)
                }
            }
            .frame(width: total, height: geo.size.height, alignment: .topLeading)
        }
        .background(Theme.bg)
        .sheet(item: Binding(get: { state.commitSheet }, set: { state.commitSheet = $0 })) { CommitSheetHost(sheet: $0) }
        .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), titleVisibility: .visible, presenting: confirm) { c in
            Button(c.kind == .revert ? "Revert" : "Cherry-pick") {
                Task { if c.kind == .revert { await state.revertCommit(c.commit.hash) } else { await state.cherryPickCommit(c.commit.hash) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { c in
            Text(c.kind == .revert ? "Adds a new commit on \(state.currentBranch ?? "this branch") that undoes “\(c.commit.subject)”. Nothing is rewritten."
                                   : "Adds a copy of “\(c.commit.subject)” to \(state.currentBranch ?? "this branch") as a new commit.")
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onAppear { focused = true }
        .onKeyPress(.downArrow) { Task { await state.moveSelection(1) }; return .handled }
        .onKeyPress(.upArrow) { Task { await state.moveSelection(-1) }; return .handled }
        .onKeyPress(characters: CharacterSet(charactersIn: "j")) { _ in Task { await state.moveSelection(1) }; return .handled }
        .onKeyPress(characters: CharacterSet(charactersIn: "k")) { _ in Task { await state.moveSelection(-1) }; return .handled }
        .onKeyPress(.pageDown) { Task { await state.moveSelection(15) }; return .handled }
        .onKeyPress(.pageUp) { Task { await state.moveSelection(-15) }; return .handled }
        .onKeyPress(.home) { Task { await state.selectRow(at: 0) }; return .handled }
        .onKeyPress(.end) { Task { await state.selectRow(at: state.rows.count - 1) }; return .handled }
        .onKeyPress(.escape) { state.selectedCommit = nil; state.files = []; return .handled }
    }
}

extension HistoryView {
    var confirmTitle: String { confirm.map { $0.kind == .revert ? "Revert this commit?" : "Cherry-pick this commit?" } ?? "" }

    /// What the list shows: every branch, the one you are on, or any other.
    var scopeBar: some View {
        let locals = state.branches.filter { !$0.isRemote }.map(\.name).sorted()
        let label: String = switch state.historyScope {
        case .all: "All branches"
        case .current: state.currentBranch ?? "Current branch"
        case .branch(let b): b
        }
        return HStack(spacing: 8) {
            Menu {
                Button { Task { await state.setHistoryScope(.all) } } label: { Label("All branches", systemImage: state.historyScope == .all ? "checkmark" : "") }
                Button { Task { await state.setHistoryScope(.current) } } label: {
                    Label("Current branch" + (state.currentBranch.map { " (\($0))" } ?? ""), systemImage: state.historyScope == .current ? "checkmark" : "")
                }
                Divider()
                Menu("Another branch") {
                    ForEach(locals.prefix(60), id: \.self) { b in
                        Button { Task { await state.setHistoryScope(.branch(b)) } } label: { Label(b, systemImage: state.historyScope == .branch(b) ? "checkmark" : "") }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.branch").font(.scaled(size: 11)).accessibilityHidden(true)
                    Text("Show").foregroundStyle(Theme.faint)
                    Text(verbatim: label).fontWeight(.medium).lineLimit(1)
                }.font(.scaled(size: 12.5))
            }.menuStyle(.borderlessButton).fixedSize()
            Spacer()
            Text("\(state.rows.count) commits").font(.scaled(size: 12).monospacedDigit()).foregroundStyle(Theme.faint)
        }.padding(.horizontal, 14).frame(height: 29).background(Theme.panel)
    }

    @ViewBuilder func commitMenu(_ c: Commit) -> some View {
        let isHead = c.hash == state.headSHA
        let onBranch = state.headAncestors.contains(c.hash)
        let tags = c.refs.filter { $0.kind == .tag }.map(\.name)
        Button("Amend Commit…") { state.commitSheet = .amend(c.hash) }.disabled(!isHead)
        Button("Reset to Commit…") { state.commitSheet = .reset(c.hash) }.disabled(isHead || !onBranch)
        Button("Checkout Commit") { Task { await state.checkoutCommit(c.hash) } }.disabled(isHead)
        Divider()
        Button("Revert Changes in Commit") { confirm = CommitConfirm(kind: .revert, commit: c) }
        Divider()
        Button("Create Branch from Commit…") { state.commitSheet = .branch(c.hash) }
        Button("Create Tag…") { state.commitSheet = .tag(c.hash) }
        Button("Cherry-pick Commit…") { confirm = CommitConfirm(kind: .cherryPick, commit: c) }.disabled(onBranch)
        Divider()
        Button("Copy SHA") { state.copyToPasteboard(c.hash) }
        if tags.count > 1 { Menu("Copy Tag") { ForEach(tags, id: \.self) { t in Button(t) { state.copyToPasteboard(t) } } } }
        else { Button("Copy Tag") { if let t = tags.first { state.copyToPasteboard(t) } }.disabled(tags.isEmpty) }
        Button("View on GitHub") { if let u = state.commitURL(c.hash) { NSWorkspace.shared.open(u) } }.disabled(state.commitURL(c.hash) == nil)
    }

    @ViewBuilder
    func rowItems(graphWidth: CGFloat, cols: Columns) -> some View {
        if !state.changes.isEmpty {
            WIPRow(count: state.changes.count, lane: state.rows.first?.lane ?? 0, graphWidth: graphWidth, cols: cols)
                .onTapGesture { state.section = .changes }
        }
        ForEach(state.rows) { row in
            CommitRow(row: row, graphWidth: graphWidth, cols: cols, selected: state.selectedCommit == row.id)
                .id(row.id)
                .onTapGesture { focused = true; Task { await state.select(commit: row.id) } }
                .contextMenu { commitMenu(row.commit) }
        }
    }
}

struct ColumnHeader: View {
    let graphWidth: CGFloat
    let cols: Columns
    var body: some View {
        HStack(spacing: 0) {
            Text("Branch").padding(.trailing, 10).frame(width: cols.gutter, alignment: .trailing)
            HStack(spacing: 10) {
                Text("Graph").frame(width: graphWidth, alignment: .leading)
                Text("Message").frame(maxWidth: .infinity, alignment: .leading)
                if let a = cols.author { Text("Author").frame(width: a, alignment: .leading) }
                if cols.sha { Text("SHA").frame(width: 58, alignment: .leading) }
                Text("When").frame(width: 34, alignment: .trailing)
            }.padding(.trailing, 14)
        }
        .font(.scaled(size: 11, weight: .medium)).foregroundStyle(Theme.faint)
        .frame(height: 25)
    }
}

struct CommitRow: View {
    let row: GraphRow
    let graphWidth: CGFloat
    let cols: Columns
    let selected: Bool

    var body: some View {
        let c = row.commit
        let lane = GraphStyle.color(row.lane)
        HStack(spacing: 0) {
            RefGutter(refs: c.refs, color: lane, maxChip: cols.chipMax)
                .frame(width: cols.gutter, alignment: .trailing)
            ZStack(alignment: .leading) {
                LinearGradient(colors: [lane.opacity(selected ? 0.34 : 0.13), lane.opacity(selected ? 0.10 : 0)],
                               startPoint: .leading, endPoint: .trailing)
                HStack(spacing: 10) {
                    GraphCell(row: row, hasRefs: !c.refs.isEmpty)
                        .frame(width: graphWidth, height: GraphStyle.rowHeight)
                    Text(c.subject).lineLimit(1).truncationMode(.tail).foregroundStyle(Theme.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let a = cols.author {
                        Text(c.author).lineLimit(1).foregroundStyle(Theme.dim).frame(width: a, alignment: .leading)
                    }
                    if cols.sha {
                        Text(c.shortHash).font(.system(.caption, design: .monospaced)).foregroundStyle(Theme.faint)
                            .frame(width: 58, alignment: .leading)
                    }
                    Text(shortAge(c.date)).font(.scaled(size: 11).monospacedDigit()).foregroundStyle(Theme.faint)
                        .frame(width: 34, alignment: .trailing)
                }
                .padding(.trailing, 14)
            }
        }
        .font(.scaled(size: 12))
        .frame(height: GraphStyle.rowHeight)
        .contentShape(Rectangle())
    }
}

struct WIPRow: View {
    let count: Int
    let lane: Int
    let graphWidth: CGFloat
    let cols: Columns

    var body: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: cols.gutter)
            ZStack(alignment: .leading) {
                LinearGradient(colors: [Theme.warn.opacity(0.12), .clear], startPoint: .leading, endPoint: .trailing)
                HStack(spacing: 10) {
                    ZStack(alignment: .topLeading) {
                        Circle().strokeBorder(Theme.warn, style: StrokeStyle(lineWidth: 1.6, dash: [3, 2.5]))
                            .frame(width: 18, height: 18)
                            .position(x: GraphStyle.x(lane), y: GraphStyle.rowHeight / 2)
                    }.frame(width: graphWidth, height: GraphStyle.rowHeight)
                    Text("Working changes").italic().foregroundStyle(Theme.dim)
                    Pill(text: "\(count) file\(count == 1 ? "" : "s")", color: Theme.warn)
                    Spacer()
                }
            }
        }
        .font(.scaled(size: 12)).frame(height: GraphStyle.rowHeight).contentShape(Rectangle())
    }
}

/// Branch/tag labels, merged so `main` + `origin/main` is one chip, with a stub that wires into the graph.
struct RefGutter: View {
    let refs: [Ref]
    let color: Color
    let maxChip: CGFloat

    private struct Chip: Hashable { let name: String; let kind: Ref.Kind; let current: Bool; let remote: Bool }

    private var chips: [Chip] {
        func short(_ r: Ref) -> String { r.name.split(separator: "/", maxSplits: 1).last.map(String.init) ?? r.name }
        let locals = refs.filter { $0.kind == .local }
        var out = locals.map { l in
            Chip(name: l.name, kind: .local, current: l.isCurrent,
                 remote: refs.contains { $0.kind == .remote && short($0) == l.name })
        }
        for r in refs where r.kind == .remote && !locals.contains(where: { $0.name == short(r) }) {
            out.append(Chip(name: r.name, kind: .remote, current: false, remote: true))
        }
        out += refs.filter { $0.kind == .tag }.map { Chip(name: $0.name, kind: .tag, current: false, remote: false) }
        return out.sorted { $0.current && !$1.current }
    }

    var body: some View {
        let all = chips
        if all.isEmpty { Color.clear } else {
            HStack(spacing: 4) {
                Spacer(minLength: 0)
                if all.count > 1 { Text("+\(all.count - 1)").font(.scaled(size: 10, weight: .medium)).foregroundStyle(Theme.dim) }
                let c = all[0]
                HStack(spacing: 4) {
                    Image(systemName: c.kind == .tag ? "tag.fill" : (c.current ? "checkmark" : "arrow.triangle.branch"))
                        .font(.scaled(size: 9, weight: .bold)).accessibilityHidden(true)
                    Text(c.name).lineLimit(1).truncationMode(.middle)
                    if c.kind == .local && c.remote { Image(systemName: "cloud.fill").font(.scaled(size: 9)).accessibilityLabel("Also on the remote").opacity(0.7) }
                }
                .font(.scaled(size: 11, weight: c.current ? .bold : .medium, design: .rounded))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(color.opacity(c.current ? 0.95 : 0.18), in: RoundedRectangle(cornerRadius: 6))
                .foregroundStyle(c.current ? Color.black.opacity(0.85) : color)
                .frame(maxWidth: maxChip)
                Rectangle().fill(color).frame(width: 12, height: 2)
            }
        }
    }
}

/// Lane lines (Canvas) with an avatar node on top.
struct GraphCell: View {
    let row: GraphRow
    let hasRefs: Bool

    var body: some View {
        let nx = GraphStyle.x(row.lane), mid = GraphStyle.rowHeight / 2
        let isMerge = row.commit.parents.count > 1
        ZStack(alignment: .topLeading) {
            Canvas { ctx, size in
                let h = size.height, mid = h / 2
                let stroke = StrokeStyle(lineWidth: 2, lineCap: .round)
                func line(_ lane: Int, _ path: Path) {
                    ctx.stroke(path, with: .color(GraphStyle.color(lane).opacity(0.9)), style: stroke)
                }
                for l in row.passing {
                    var p = Path(); p.move(to: CGPoint(x: GraphStyle.x(l), y: 0)); p.addLine(to: CGPoint(x: GraphStyle.x(l), y: h))
                    line(l, p)
                }
                for l in row.incoming {
                    var p = Path(); p.move(to: CGPoint(x: GraphStyle.x(l), y: 0))
                    if l == row.lane { p.addLine(to: CGPoint(x: nx, y: mid)) }
                    else { p.addCurve(to: CGPoint(x: nx, y: mid), control1: CGPoint(x: GraphStyle.x(l), y: mid * 0.7),
                                      control2: CGPoint(x: nx, y: mid * 0.3)) }
                    line(l, p)
                }
                for l in row.outgoing {
                    var p = Path(); p.move(to: CGPoint(x: nx, y: mid))
                    if l == row.lane { p.addLine(to: CGPoint(x: nx, y: h)) }
                    else { p.addCurve(to: CGPoint(x: GraphStyle.x(l), y: h), control1: CGPoint(x: nx, y: mid * 1.7),
                                      control2: CGPoint(x: GraphStyle.x(l), y: mid * 1.3)) }
                    line(l, p)
                }
                if hasRefs {
                    var p = Path(); p.move(to: CGPoint(x: 0, y: mid)); p.addLine(to: CGPoint(x: nx, y: mid))
                    line(row.lane, p)
                }
            }
            Group {
                if isMerge {
                    Circle().fill(Theme.bg).frame(width: 12, height: 12)
                        .overlay(Circle().strokeBorder(GraphStyle.color(row.lane), lineWidth: 2.2))
                } else {
                    Avatar(login: row.commit.author, email: row.commit.email, size: 22, ring: GraphStyle.color(row.lane))
                        .overlay(alignment: .bottomTrailing) { AttributionDot(role: row.commit.attribution.role).offset(x: 4, y: 4) }
                }
            }.position(x: nx, y: mid)
        }
    }
}


/// A tiny corner badge: sparkle for agent involvement, gear for automation. Humans get nothing.
struct AttributionDot: View {
    let role: Attribution.Role
    var body: some View {
        switch role {
        case .human: EmptyView()
        case .assisted, .agent:
            Image(systemName: "sparkles").font(.scaled(size: 7, weight: .bold)).accessibilityLabel("Made with an agent").foregroundStyle(.white)
                .frame(width: 12, height: 12).background(Theme.done, in: Circle())
                .overlay(Circle().strokeBorder(Theme.bg, lineWidth: 1.2))
        case .bot:
            Image(systemName: "gearshape.fill").font(.scaled(size: 6.5)).accessibilityLabel("Bot").foregroundStyle(.white)
                .frame(width: 11, height: 11).background(Theme.faint, in: Circle())
                .overlay(Circle().strokeBorder(Theme.bg, lineWidth: 1.2))
        }
    }
}
