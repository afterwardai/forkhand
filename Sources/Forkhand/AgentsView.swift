import SwiftUI
import AppKit
import ForkhandCore

/// A small purple tag for an agent. `assisted` is the quieter version: a person's worktree or commit that an agent helped with.
struct AgentTag: View {
    let kind: AgentKind
    var assisted = false
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "sparkle").font(.scaled(size: 9)).accessibilityHidden(true)
            Text(verbatim: assisted ? "\(kind.rawValue) assisted" : kind.rawValue)
        }
        .font(.scaled(size: 12)).foregroundStyle(assisted ? Theme.faint : Theme.dim).fixedSize()
    }
}

private enum FleetTab: String, CaseIterable {
    case all = "All", live = "Live", attention = "Needs attention", review = "In review", cleanup = "Cleanup"

    func matches(_ s: FleetStatus) -> Bool {
        switch self {
        case .all: true
        case .live: s == .running || s == .active
        case .attention: s == .dirty || s == .unpushed
        case .review: s == .inReview || s == .pushed
        case .cleanup: s == .merged
        }
    }
}

private enum FleetSort: String { case status, name, activity }

private struct FleetRow: Identifiable {
    let entry: FleetEntry
    let status: FleetStatus
    var id: String { entry.id }
}

struct AgentsView: View {
    @Environment(AppState.self) private var state
    @State private var tab: FleetTab = .all
    @State private var query = ""
    @State private var sort: FleetSort = .status
    @State private var targets: [FleetEntry] = []
    @State private var showRemove = false
    @State private var showAllOverlaps = false

    var body: some View {
        let rows = state.fleet.map { FleetRow(entry: $0, status: state.fleetStatus($0)) }
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.line).frame(height: 1)
            if state.fleet.isEmpty && state.fleetLoading {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Inspecting worktrees…").foregroundStyle(Theme.dim)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if state.fleet.isEmpty {
                ContentUnavailableView("No worktrees", systemImage: "cpu",
                                       description: Text("Agents working in git worktrees show up here, with what each one is doing."))
            } else {
                GeometryReader { geo in
                    PageScroll { page(rows, width: geo.size.width) }
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: state.repo?.url.path ?? "") {
            guard !Snapshot.active else { return }
            // Switching tabs shouldn't rescan 160 worktrees every time.
            if state.fleet.isEmpty || (state.fleetScannedAt.map { Date.now.timeIntervalSince($0) > 120 } ?? true) { await state.loadFleet() }
        }
        .sheet(isPresented: $showRemove) {
            RemoveSheet(targets: targets, prURL: state.prURL) { paths in
                showRemove = false
                Task { await state.removeWorktrees(paths) }
            } onCancel: { showRemove = false }
        }
    }

    // MARK: header

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { title; Spacer(minLength: 8); controls }
            VStack(alignment: .leading, spacing: 10) { title; controls }
        }.padding(.horizontal, 16).padding(.vertical, 10)
    }

    private var title: some View {
        HStack(spacing: 8) {
            Text("Worktrees").font(.scaled(size: 20, weight: .semibold))
            if state.fleetLoading {
                ProgressView().controlSize(.small)
                Text(verbatim: state.fleetTotal > 0 ? "Inspecting \(state.fleetDone) of \(state.fleetTotal)" : "Starting…")
                    .font(.scaled(size: 12)).foregroundStyle(Theme.dim)
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.faint).accessibilityHidden(true)
                TextField("Filter worktrees", text: $query).textFieldStyle(.plain).frame(width: 150)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").accessibilityLabel("Clear filter") }.buttonStyle(.plain).foregroundStyle(Theme.faint)
                }
            }
            .padding(.horizontal, 10).frame(height: 27)
            .background(Theme.inset, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
            Button { Task { await state.loadFleet() } } label: { Label("Rescan", systemImage: "arrow.clockwise") }
                .buttonStyle(PrimerButtonStyle()).disabled(state.fleetLoading)
        }
    }

    // MARK: page

    private func page(_ rows: [FleetRow], width w: CGFloat) -> some View {
        let removable = rows.filter { Fleet.isRemovable($0.entry, status: $0.status) }
        let missing = rows.filter { $0.entry.isPrunable }
        let overlaps = FleetOverlap.find(state.fleet) { state.fleetStatus($0) }
        return VStack(spacing: 16) {
            summary(rows)
            if !removable.isEmpty { cleanupBanner(removable) }
            if !missing.isEmpty { missingBanner(missing.count) }
            if !state.fleetPRDataOK { notice("GitHub's merged pull requests couldn't be loaded, so merge detection is limited to what git shows. A deleted remote branch is treated as merged.", Theme.warn) }
            if !overlaps.isEmpty { radar(overlaps) }
            table(rows, width: w)
        }.padding(13)
    }

    private func summary(_ rows: [FleetRow]) -> some View {
        func n(_ s: FleetStatus...) -> Int { rows.filter { s.contains($0.status) }.count }
        let cells: [(String, String, Color, String)] = [
            ("Worktrees", String(rows.count), Theme.text, "against \(state.fleetBase)"),
            ("Running", String(n(.running)), n(.running) > 0 ? Theme.good : Theme.dim, "agent process inside"),
            ("Needs attention", String(n(.dirty, .unpushed)), n(.dirty, .unpushed) > 0 ? Theme.warn : Theme.dim, "\(n(.unpushed)) unpushed, \(n(.dirty)) uncommitted"),
            ("In review", String(n(.inReview, .pushed)), Theme.done, "\(n(.inReview)) with an open PR"),
            ("Landed", String(n(.merged)), n(.merged) > 0 ? Theme.accent : Theme.dim, "safe to remove"),
        ]
        return Box {
            HStack(spacing: 0) {
                ForEach(Array(cells.enumerated()), id: \.offset) { i, c in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(c.0).font(.scaled(size: 12)).foregroundStyle(Theme.dim)
                        Text(verbatim: c.1).font(.scaled(size: 24, weight: .semibold).monospacedDigit()).foregroundStyle(c.2)
                        Text(verbatim: c.3).font(.scaled(size: 11.5)).foregroundStyle(Theme.faint).lineLimit(1)
                    }
                    .padding(13).frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .leading) { if i > 0 { Rectangle().fill(Theme.line).frame(width: 1) } }
                }
            }
        }
    }

    private func cleanupBanner(_ removable: [FleetRow]) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.seal.fill").font(.scaled(size: 20)).foregroundStyle(Theme.accent).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "\(removable.count) worktree\(removable.count == 1 ? "" : "s") already landed").font(.scaled(size: 13.5, weight: .semibold))
                Text("Their work is in \(state.fleetBase) through a merged pull request, and they have nothing uncommitted. Removing deletes the folders only; branches and commits stay.")
                    .font(.scaled(size: 12.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Review and remove…") { targets = removable.map(\.entry); showRemove = true }
                .buttonStyle(PrimerButtonStyle(accent: true))
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.accent.opacity(0.35)))
    }

    private func missingBanner(_ n: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "folder.badge.questionmark").foregroundStyle(Theme.warn).accessibilityHidden(true)
            Text(verbatim: "\(n) worktree record\(n == 1 ? "" : "s") point\(n == 1 ? "s" : "") to folders that no longer exist.").font(.scaled(size: 12.5))
            Spacer()
            Button("Clear records") { Task { await state.pruneMissingWorktrees() } }.buttonStyle(PrimerButtonStyle())
        }
        .padding(10).background(Theme.warn.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.warn.opacity(0.35)))
    }

    private func notice(_ text: String, _ color: Color) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(color).accessibilityHidden(true)
            Text(text).font(.scaled(size: 12.5)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(color.opacity(0.35)))
    }

    // MARK: overlap radar

    private func radar(_ overlaps: [FleetOverlap]) -> some View {
        let hot = overlaps.filter(\.isHot)
        let shown = showAllOverlaps ? overlaps : Array(overlaps.prefix(6))
        return Box(title: "Overlapping changes", count: overlaps.count, trailing: AnyView(
            Text(verbatim: "\(hot.count) with an agent working or uncommitted edits").font(.scaled(size: 12)).foregroundStyle(Theme.dim)
        )) {
            VStack(spacing: 0) {
                ForEach(shown) { o in
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.scaled(size: 11)).foregroundStyle(o.isHot ? Theme.warn : Theme.faint).accessibilityHidden(true)
                        Text(verbatim: o.file).font(.scaled(size: 12.5, design: .monospaced)).lineLimit(1).truncationMode(.head)
                        Spacer(minLength: 8)
                        Text(verbatim: o.worktrees.prefix(3).joined(separator: ", ") + (o.worktrees.count > 3 ? " +\(o.worktrees.count - 3)" : ""))
                            .font(.scaled(size: 12)).foregroundStyle(Theme.dim).lineLimit(1)
                        Counter(n: o.worktrees.count)
                    }
                    .padding(.horizontal, 16).frame(height: 34)
                    .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
                }
                if overlaps.count > 6 {
                    Button(showAllOverlaps ? "Show fewer" : "Show all \(overlaps.count)") { showAllOverlaps.toggle() }
                        .buttonStyle(.plain).foregroundStyle(Theme.accent).font(.scaled(size: 12.5)).padding(10)
                }
            }
        }
    }

    // MARK: table

    private func table(_ rows: [FleetRow], width w: CGFloat) -> some View {
        let q = query.trimmingCharacters(in: .whitespaces)
        let counts = Dictionary(uniqueKeysWithValues: FleetTab.allCases.map { t in (t, rows.filter { t.matches($0.status) }.count) })
        let visible = rows.filter { tab.matches($0.status) }
            .filter { q.isEmpty || $0.entry.name.localizedCaseInsensitiveContains(q) || ($0.entry.branch ?? "").localizedCaseInsensitiveContains(q)
                || $0.entry.lastSubject.localizedCaseInsensitiveContains(q) }
            .sorted(by: order)
        let wide = w >= 860
        return Box {
            VStack(spacing: 0) {
                UnderlineTabs(items: FleetTab.allCases.map { ($0, $0.rawValue, counts[$0]) }, selection: $tab)
                    .padding(.horizontal, 8).background(Theme.panel)
                columnHeader(wide: wide)
                Rectangle().fill(Theme.line).frame(height: 1)
                if visible.isEmpty {
                    ContentUnavailableView("Nothing here", systemImage: "tray", description: Text("No worktrees match this view."))
                        .padding(.vertical, 30)
                } else {
                    if Snapshot.active { VStack(spacing: 0) { ForEach(visible.prefix(14)) { row($0, wide: wide) } } }   // ImageRenderer can't draw lazy stacks
                    else { LazyVStack(spacing: 0) { ForEach(visible) { row($0, wide: wide) } } }
                }
            }
        }
    }

    private func order(_ a: FleetRow, _ b: FleetRow) -> Bool {
        switch sort {
        case .status:
            if a.status != b.status { return a.status < b.status }
            return (a.entry.lastActivity ?? .distantPast) > (b.entry.lastActivity ?? .distantPast)
        case .name: return a.entry.name.localizedCaseInsensitiveCompare(b.entry.name) == .orderedAscending
        case .activity: return (a.entry.lastActivity ?? .distantPast) > (b.entry.lastActivity ?? .distantPast)
        }
    }

    private func columnHeader(wide: Bool) -> some View {
        HStack(spacing: 12) {
            head("Status", .status).frame(width: 112, alignment: .leading)
            head("Worktree", .name).frame(maxWidth: .infinity, alignment: .leading)
            if wide { Text("Changes").frame(width: 120, alignment: .leading) }
            if wide { Text("Pull request").frame(width: 92, alignment: .leading) }
            head("Active", .activity).frame(width: 52, alignment: .trailing)
            Color.clear.frame(width: 26)
        }
        .font(.scaled(size: 12, weight: .semibold)).foregroundStyle(Theme.dim)
        .padding(.horizontal, 16).frame(height: 31).background(Theme.panel)
    }

    private func head(_ title: String, _ key: FleetSort) -> some View {
        Button { sort = key } label: {
            HStack(spacing: 3) {
                Text(title)
                if sort == key { Image(systemName: "arrow.down").font(.scaled(size: 8, weight: .bold)).accessibilityLabel("Sorted descending") }
            }.foregroundStyle(sort == key ? Theme.text : Theme.dim)
        }.buttonStyle(.plain)
    }

    private func row(_ r: FleetRow, wide: Bool) -> some View {
        let e = r.entry
        let running = state.runningAgent(in: e)
        return HStack(spacing: 12) {
            StatusPill(status: r.status, running: running?.kind).frame(width: 112, alignment: .leading)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Button { Task { await state.open(URL(fileURLWithPath: e.path)) } } label: {
                        Text(verbatim: e.name).font(.scaled(size: 14, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    }.buttonStyle(.plain).help("Open this worktree")
                    if let k = e.agent { AgentTag(kind: k) }
                    else if let k = e.assistedBy { AgentTag(kind: k, assisted: true) }
                    if e.isMain { Pill(text: "main checkout", color: Theme.accent) }
                    if e.isLocked { Image(systemName: "lock.fill").font(.scaled(size: 10)).foregroundStyle(Theme.dim).accessibilityLabel("Locked") }
                }
                HStack(spacing: 8) {
                    if let b = e.branch { BranchRef(name: b) } else { Text("detached").font(.scaled(size: 11.5)).foregroundStyle(Theme.faint) }
                    if !e.lastSubject.isEmpty {
                        Text(verbatim: e.lastSubject).font(.scaled(size: 12)).foregroundStyle(Theme.dim).lineLimit(1)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)

            if wide {
                VStack(alignment: .leading, spacing: 3) {
                    if !e.dirtyFiles.isEmpty {
                        Text(verbatim: "\(e.dirtyFiles.count) uncommitted").foregroundStyle(Theme.warn)
                    }
                    HStack(spacing: 8) {
                        if e.ahead > 0 { Text(verbatim: "↑\(e.ahead)") }
                        if e.behind > 0 { Text(verbatim: "↓\(e.behind)").foregroundStyle(Theme.faint) }
                        if e.unpushed > 0 && r.status != .merged { Image(systemName: "icloud.slash").foregroundStyle(Theme.bad).help("\(e.unpushed) commits exist only here").accessibilityLabel("\(e.unpushed) commits exist only here") }
                    }.foregroundStyle(Theme.dim)
                }
                .font(.scaled(size: 12).monospacedDigit()).frame(width: 120, alignment: .leading)

                prCell(e).frame(width: 92, alignment: .leading)
            }

            Text(verbatim: e.lastActivity.map(shortAge) ?? "—").font(.scaled(size: 12).monospacedDigit()).foregroundStyle(Theme.dim)
                .frame(width: 52, alignment: .trailing)

            menu(e, status: r.status).frame(width: 26)
        }
        .padding(.horizontal, 16).frame(height: 58)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
        .actionRow(radius: 0)
    }

    @ViewBuilder private func prCell(_ e: FleetEntry) -> some View {
        if let pr = state.openPR(for: e) {
            Button { state.openPR(pr.number) } label: { Text(verbatim: Theme.prNumber(pr.number)).font(.scaled(size: 12.5, design: .monospaced)).foregroundStyle(statusColor(pr)) }.buttonStyle(.plain).help("Open this pull request")
        } else if let n = e.prLanded {
            HStack(spacing: 4) {
                HoverLink(text: Theme.prNumber(n), url: state.prURL(n), font: .scaled(size: 12.5, design: .monospaced), color: Theme.done)
                Image(systemName: "checkmark").font(.scaled(size: 9, weight: .bold)).foregroundStyle(Theme.done).accessibilityLabel("Merged")
            }.help("Merged")
        } else {
            Text("—").foregroundStyle(Theme.faint)
        }
    }

    private func menu(_ e: FleetEntry, status: FleetStatus) -> some View {
        Menu {
            Button("Open worktree") { Task { await state.open(URL(fileURLWithPath: e.path)) } }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: e.path)]) }
            Divider()
            Button("Copy path") { copy(e.path) }
            if let b = e.branch { Button("Copy branch name") { copy(b) } }
            if Fleet.isRemovable(e, status: status) {
                Divider()
                Button("Remove worktree…", role: .destructive) { targets = [e]; showRemove = true }
            }
        } label: { Image(systemName: "ellipsis").foregroundStyle(Theme.dim).frame(width: 26, height: 26).contentShape(Rectangle()).accessibilityLabel("More actions") }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string)
    }
}

struct StatusPill: View {
    let status: FleetStatus
    var running: AgentKind? = nil

    var body: some View {
        let (text, color, icon): (String, Color, String) = switch status {
        case .running: ("Running", Theme.good, "circle.fill")
        case .active: ("Active", Theme.accent, "bolt.fill")
        case .dirty: ("Uncommitted", Theme.warn, "pencil")
        case .inReview: ("In review", Theme.done, "arrow.triangle.pull")
        case .merged: ("Merged", Theme.faint, "checkmark")
        case .unpushed: ("Unpushed", Theme.bad, "icloud.slash")
        case .pushed: ("Pushed", Theme.accent, "icloud")
        case .stale: ("Stale", Theme.faint, "clock")
        case .clean: ("Clean", Theme.dim, "circle")
        }
        Pill(text: text, color: color, icon: icon).help(running.map { "\($0.rawValue) is working in this worktree" } ?? text)
    }
}

private struct RemoveSheet: View {
    let targets: [FleetEntry]
    let prURL: (Int) -> URL?
    let onConfirm: ([String]) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "trash").font(.scaled(size: 17)).foregroundStyle(Theme.bad).accessibilityHidden(true)
                Text(verbatim: "Remove \(targets.count) worktree\(targets.count == 1 ? "" : "s")?").font(.scaled(size: 15, weight: .semibold))
            }
            Text("Each one's work is already in the base branch through a merged pull request, and nothing in it is uncommitted. Only the worktree folders are deleted. Branches and commits stay in the repository.")
                .font(.scaled(size: 13)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(targets) { e in
                        HStack(spacing: 10) {
                            Text(verbatim: e.name).font(.scaled(size: 13, weight: .medium)).lineLimit(1)
                            Spacer(minLength: 8)
                            if let n = e.prLanded { Text(verbatim: "merged in " + Theme.prNumber(n)).font(.scaled(size: 12)).foregroundStyle(Theme.dim) }
                            else if e.isMerged { Text("in the base branch").font(.scaled(size: 12)).foregroundStyle(Theme.dim) }
                        }
                        .padding(.horizontal, 12).frame(height: 29)
                        .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
                    }
                }
            }
            .frame(maxHeight: 240).background(Theme.bg, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).buttonStyle(PrimerButtonStyle()).keyboardShortcut(.cancelAction)
                Button { onConfirm(targets.map(\.path)) } label: { Text(verbatim: "Remove \(targets.count)") }
                    .buttonStyle(PrimerButtonStyle(danger: true))
            }
        }
        .padding(16).frame(width: 520).background(Theme.panel)
    }
}
