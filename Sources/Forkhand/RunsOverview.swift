import SwiftUI
import ForkhandCore

/// The Runs page when no run is open: tabs, a chart of the last month, filters, and a roomy table grouped by day.
/// Built from the pattern components (design-system/components/Patterns). Opening a row switches the page to the run's own view.
struct RunsOverview<Catalog: View>: View {
    @Environment(AppState.self) private var state
    /// Inside the Agents page the jobs have a tab of their own, so this shows the runs alone.
    var tabs = true
    @ViewBuilder let catalog: Catalog

    enum PageTab: Hashable { case runs, jobs }
    enum Split: Hashable { case agent, status, job }
    enum Status: Hashable { case any, running, needsYou, failed, done }
    enum SortKey: Hashable { case started, title, cost, status }

    @State private var tab = PageTab.runs
    @State private var split = Split.agent
    @State private var status = Status.any
    @State private var kind = "all"
    /// "all", an agent's id, or "none" for runs no agent of the team did.
    @State private var who = "all"
    /// How many rows of the table are built. More are added as you reach the end.
    @State private var loaded = JobStore.page
    @State private var sort = SortKey.started
    @State private var ascending = false

    private let days = 30
    private let statusColors: [Color] = [Theme.success, Theme.danger, Theme.agent]
    private let statusNames = ["Done", "Failed", "Running"]

    var body: some View {
        VStack(spacing: 0) {
            if tabs { IconTabs(items: [(PageTab.runs, "Runs", "list.bullet"), (PageTab.jobs, "Run a job", "play")], selection: $tab) }
            if tabs && tab == .jobs { catalog } else { runs }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.background)
    }

    // MARK: data

    private var cal: Calendar { .current }

    private func needsYou(_ r: JobRun) -> Bool {
        r.status == .awaitingApproval || !r.denials.isEmpty || (r.status == .failed && r.posts.isEmpty && r.error != nil && r.kind != .riskScan) || state.task(forRun: r.id)?.state == .blocked
    }
    private func matches(_ r: JobRun) -> Bool {
        let s: Bool = switch status {
        case .any: true
        case .running: r.status == .running || r.status == .queued
        case .needsYou: needsYou(r)
        case .failed: r.status == .failed
        case .done: r.status == .done
        }
        let owner = who == "all" ? nil : state.owner(of: r)?.id
        return s && (kind == "all" || r.label == kind) && (who == "all" || (who == "none" ? owner == nil : owner == who))
    }
    private var shown: [JobRun] {
        let rows = state.jobRuns.filter(matches)
        let sorted = rows.sorted { a, b in
            switch sort {
            case .started: a.startedAt < b.startedAt
            case .title: a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
            case .cost: (a.costUSD ?? 0) < (b.costUSD ?? 0)
            case .status: a.status.rawValue < b.status.rawValue
            }
        }
        return ascending ? sorted : sorted.reversed()
    }
    private var kinds: [String] { Array(Set(state.jobRuns.map(\.label))).sorted() }

    /// Who the runs of the last month belong to, most first: each agent in its own colour, runs you started yourself in lead blue, the rest folded together.
    private func agentSeries(_ recent: [JobRun]) -> [(name: String, color: Color)] {
        var count: [String: Int] = [:]
        for r in recent { count[state.owner(of: r)?.name ?? "Direct", default: 0] += 1 }
        let ranked = count.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
        func color(_ n: String) -> Color { n == "Direct" ? Theme.accent : state.teamAgents.first { $0.name == n }.map { Theme.identity($0.id) } ?? Theme.faint }
        var out = ranked.prefix(7).map { (name: $0, color: color($0)) }
        if ranked.count > 7 { out.append((name: "Other", color: Theme.faint.opacity(0.55))) }
        return out
    }

    /// One column per day, oldest first, each split by who ran it, by status or by job.
    private func bars(names: [String]) -> (values: [[Double]], legend: [(String, Color)], markers: [(Int, String)], total: Int, cost: Double) {
        let today = cal.startOfDay(for: .now)
        let start = cal.date(byAdding: .day, value: -(days - 1), to: today)!
        let recent = state.jobRuns.filter { $0.startedAt >= start }
        let who = agentSeries(recent)
        let width = split == .status ? 3 : split == .agent ? max(who.count, 1) : max(names.count, 1)
        var grid = Array(repeating: Array(repeating: 0.0, count: width), count: days)
        for r in recent {
            let d = cal.dateComponents([.day], from: start, to: cal.startOfDay(for: r.startedAt)).day ?? 0
            guard (0..<days).contains(d) else { continue }
            let c: Int = switch split {
            case .status: r.status == .failed ? 1 : (r.status == .done ? 0 : 2)
            case .agent: who.firstIndex { $0.name == (state.owner(of: r)?.name ?? "Direct") } ?? (who.count - 1)
            case .job: names.firstIndex(of: r.label) ?? 0
            }
            grid[d][c] += 1
        }
        let legend: [(String, Color)] = split == .status ? Array(zip(statusNames, statusColors)) : split == .agent ? who.map { ($0.name, $0.color) } : names.enumerated().map { ($0.element, Theme.series($0.offset)) }
        var marks = [(Int, String)]()
        for d in stride(from: 0, to: days, by: 7) { marks.append((d, cal.date(byAdding: .day, value: d, to: start)!.formatted(.dateTime.month(.abbreviated).day()))) }
        return (grid, legend, marks, recent.count, recent.reduce(0) { $0 + ($1.costUSD ?? 0) })
    }

    // MARK: runs

    private var runs: some View {
        PageScroll {
            VStack(alignment: .leading, spacing: Theme.Space.gap) {
                if state.jobRuns.isEmpty {
                    Text(tabs ? "Nothing run yet. Open Run a job to start one." : "Nothing run yet. Start one from Jobs, or give an agent a task.").font(Theme.Font.body).foregroundStyle(Theme.mutedForeground).padding(.top, 8)
                } else {
                    // Worked out once per draw and handed down, not recomputed by each part that needs it.
                    let all = shown, names = kinds
                    chart(names: names)
                    filters(count: all.count, names: names)
                    VStack(spacing: 0) { header; table(all) }.padding(.top, 4)
                }
            }.padding(Theme.Space.page)
        }
    }

    private func chart(names: [String]) -> some View {
        let b = bars(names: names)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                StatLine("**\(b.total)** run\(b.total == 1 ? "" : "s") in the last \(days) days · **\(String(format: "$%.2f", b.cost))** spent")
                Spacer()
                SegmentedTabs(items: [(Split.agent, "By Agent"), (Split.status, "By Status"), (Split.job, "By Job")], selection: $split)
            }
            StackedBars(values: b.values, colors: split == .status ? statusColors : split == .agent ? b.legend.map { $0.1 } : Theme.series, markers: b.markers.map { (index: $0.0, label: $0.1) }, height: 110)
            ChartLegend(items: b.legend.map { (name: $0.0, color: $0.1) })
        }.padding(15).panel()
    }

    private func filters(count: Int, names: [String]) -> some View {
        HStack(spacing: 10) {
            FilterMenu(options: [(Status.any, "All runs"), (.running, "Running"), (.needsYou, "Needs you"), (.failed, "Failed"), (.done, "Done")], selection: $status)
            FilterMenu(options: [("all", "All jobs")] + names.map { ($0, $0) }, selection: $kind)
            FilterMenu(options: [("all", "All agents")] + state.teamAgents.map { ($0.id, $0.name) } + [("none", "No agent")], selection: $who)
            Spacer()
            Text(verbatim: "\(count) run\(count == 1 ? "" : "s")").font(.scaled(size: 13.5)).foregroundStyle(Theme.mutedForeground)
        }
    }

    // Column widths, shared by the header and the rows so they line up.
    private let wStart: CGFloat = 96, wCost: CGFloat = 72, wModel: CGFloat = 130, wWho: CGFloat = 150, wStatus: CGFloat = 138, wAgo: CGFloat = 72

    private func head(_ title: String, _ key: SortKey?) -> some View {
        SortHeader(title: title, sorted: key == sort, ascending: ascending) {
            guard let key else { return }
            if sort == key { ascending.toggle() } else { sort = key; ascending = key == .title }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            head("Started at", .started).frame(width: wStart, alignment: .leading)
            head("Title", .title).frame(maxWidth: .infinity, alignment: .leading)
            head("Agent", nil).frame(width: wWho, alignment: .leading)
            head("Cost", .cost).frame(width: wCost, alignment: .trailing)
            head("Model", nil).frame(width: wModel, alignment: .leading)
            head("Status", .status).frame(width: wStatus, alignment: .leading)
            head("Updated", nil).frame(width: wAgo, alignment: .trailing)
        }.padding(.horizontal, 24).frame(height: 36)
    }

    private func dayTitle(_ d: Date) -> String {
        cal.isDateInToday(d) ? "Today" : cal.isDateInYesterday(d) ? "Yesterday" : d.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }

    @ViewBuilder private func table(_ all: [JobRun]) -> some View {
        // Only a page of rows is built; reaching the end of it builds the next.
        let rows = Array(all.prefix(loaded))
        if rows.isEmpty {
            Text("No runs match.").font(Theme.Font.body).foregroundStyle(Theme.mutedForeground).padding(20)
        } else {
            let groups = Dictionary(grouping: rows) { cal.startOfDay(for: $0.startedAt) }
            let order = groups.keys.sorted(by: { ascending ? $0 < $1 : $0 > $1 })
            LazyVStack(spacing: 0) {
                if sort == .started {
                    ForEach(order, id: \.self) { day in
                        GroupRow(title: dayTitle(day))
                        ForEach(groups[day] ?? []) { row($0) }
                    }
                } else {
                    ForEach(rows) { row($0) }
                }
                if loaded < all.count {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Loading more of \(all.count)…").font(Theme.Font.caption).foregroundStyle(Theme.faint) }
                        .frame(maxWidth: .infinity).padding(.vertical, 10)
                        .onAppear { loaded = JobStore.more(loaded: loaded, total: all.count) }
                }
            }
        }
    }

    private func row(_ r: JobRun) -> some View {
        Button { state.selectedJobID = r.id } label: {
            HStack(spacing: 12) {
                Text(verbatim: cal.isDateInToday(r.startedAt) || sort != .started ? r.startedAt.formatted(date: sort == .started ? .omitted : .abbreviated, time: .shortened) : r.startedAt.formatted(date: .omitted, time: .shortened))
                    .foregroundStyle(Theme.mutedForeground).lineLimit(1).frame(width: wStart, alignment: .leading)
                HStack(spacing: 10) {
                    Image(systemName: r.icon).font(.scaled(size: 13)).foregroundStyle(Theme.mutedForeground).frame(width: 20).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: r.title).foregroundStyle(Theme.foreground).lineLimit(1)
                        if let pr = state.prSummary(for: r) { Text(verbatim: pr.title).font(.scaled(size: 12.5)).foregroundStyle(Theme.mutedForeground).lineLimit(1).opensPR(pr.number) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                Group {
                    if let a = state.owner(of: r) { HStack(spacing: 8) { AgentAvatar(id: a.id, icon: a.icon, size: 20); Text(verbatim: a.name).font(.scaled(size: 13)) } }
                    else { Text(verbatim: "–") }
                }
                    .foregroundStyle(Theme.mutedForeground).lineLimit(1).frame(width: wWho, alignment: .leading)
                Text(verbatim: r.costUSD.map { String(format: "$%.2f", $0) } ?? "–").monospacedDigit().foregroundStyle(Theme.mutedForeground).frame(width: wCost, alignment: .trailing)
                Group { if let m = r.model { ModelLabel(model: m, size: 14, font: .body) } else { Text(verbatim: "–") } }
                    .foregroundStyle(Theme.mutedForeground).lineLimit(1).frame(width: wModel, alignment: .leading)
                statusPill(r).frame(width: wStatus, alignment: .leading)
                Text(verbatim: { let a = Ago.short(r.finishedAt ?? r.startedAt); return a == "now" ? a : a + " ago" }()).foregroundStyle(Theme.mutedForeground).frame(width: wAgo, alignment: .trailing)
            }
            .font(.scaled(size: 14.5)).padding(.horizontal, 24).frame(height: Theme.Space.rowRoomy).frame(maxWidth: .infinity)
            .overlay(alignment: .top) { Rectangle().fill(Theme.borderMuted).frame(height: 1) }
            .contentShape(Rectangle())
        }.buttonStyle(RowHover())
        .contextMenu { Button("Delete run", role: .destructive) { state.deleteRun(r.id) } }
    }

    @ViewBuilder private func statusPill(_ r: JobRun) -> some View {
        if !r.denials.isEmpty { Chip(text: "Needs approval", tone: .warn, icon: "hand.raised", capsule: true) }
        else {
            switch r.status {
            case .running: Chip(text: "Running", tone: .agent, dot: true, capsule: true)
            case .done: Chip(text: "Done", tone: .good, icon: "checkmark", capsule: true)
            case .failed: Chip(text: "Failed", tone: .bad, icon: "xmark", capsule: true)
            case .queued: Chip(text: "Queued", tone: .outline, icon: "clock", capsule: true)
            case .awaitingApproval: Chip(text: "Needs approval", tone: .warn, icon: "hand.raised", capsule: true)
            }
        }
    }
}

/// A table row's hover fill.
private struct RowHover: ButtonStyle {
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(hover || configuration.isPressed ? Theme.accentFill.opacity(0.5) : .clear).onHover { hover = $0 }
    }
}
