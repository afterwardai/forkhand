import SwiftUI
import Charts
import ForkhandCore

// MARK: Formatting (fixed en_US so numbers read the same on every locale)

enum Fmt {
    private static let grouped: NumberFormatter = {
        let f = NumberFormatter(); f.numberStyle = .decimal; f.locale = Locale(identifier: "en_US"); return f
    }()
    static func n(_ v: Int) -> String { grouped.string(from: NSNumber(value: v)) ?? String(v) }
    static func signed(_ v: Int) -> String { (v >= 0 ? "+" : "−") + n(abs(v)) }
    static func compact(_ v: Int) -> String {
        switch v {
        case 1_000_000...: return String(format: "%.1fM", Double(v) / 1_000_000)
        case 10_000...: return "\(v / 1000)k"
        case 1000...: return String(format: "%.1fk", Double(v) / 1000)
        default: return String(v)
        }
    }
    static func one(_ v: Double) -> String { String(format: "%.1f", v) }
    /// "just now", "18h ago", "2w ago".
    static func ago(_ d: Date) -> String { let a = shortAge(d); return a == "now" ? "just now" : a + " ago" }
    /// "+12" / "−12" in colour, a quiet "0" when there is nothing to show.
    static func count(_ v: Int, sign: String) -> String { v == 0 ? "0" : sign + n(v) }
}

// MARK: Ranking keys

enum LeaderKey: String, CaseIterable {
    case score = "Productivity", commits = "Commits", additions = "Additions", deletions = "Deletions"
    case net = "Net lines", active = "Active days", perDay = "Lines per active day"

    func value(_ c: Contributor) -> Double {
        switch self {
        case .score: c.score
        case .commits: Double(c.commits)
        case .additions: Double(c.additions)
        case .deletions: Double(c.deletions)
        case .net: Double(c.net)
        case .active: Double(c.activeDays)
        case .perDay: c.linesPerActiveDay
        }
    }
}

/// Column tiers by *table* width. The contributor name always keeps ~190pt; extra columns only join when
/// there is room, and below ~560pt the table drops its bars and shows numbers only.
private struct Cols {
    let lines: Bool, net: Bool, active: Bool, trend: Bool, compact: Bool
    var commitsW: CGFloat { compact ? 52 : 130 }
    var scoreW: CGFloat { compact ? 96 : 130 }
    static func forWidth(_ tw: CGFloat) -> Cols {
        Cols(lines: tw >= 760, net: tw >= 860, active: tw >= 940, trend: tw >= 1040, compact: tw < 560)
    }
}

// MARK: Page

struct ActivityView: View {
    @Environment(AppState.self) private var state
    @State private var selected: String? = Snapshot.owner
    @State private var sortKey: LeaderKey = .score
    @State private var ascending = false
    @State private var showHelp = false

    var body: some View {
        VStack(spacing: 0) {
            controls
            Rectangle().fill(Theme.line).frame(height: 1)
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: "\(state.activityDays)|\(state.activityAllBranches)|\(state.repo?.url.path ?? "")|\(state.dataVersion)") {
            if !Snapshot.active { await state.loadActivity() }
        }
    }

    // MARK: controls

    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { title; Spacer(minLength: 8); filters }
            VStack(alignment: .leading, spacing: 10) { title; filters }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    private var title: some View {
        HStack(spacing: 8) {
            Text("Activity").font(.scaled(size: 20, weight: .semibold))
            if state.activityLoading { ProgressView().controlSize(.small) }
        }
    }

    private var filters: some View {
        HStack(spacing: 12) {
            Segmented(items: [(7, "7 days"), (30, "30 days"), (90, "90 days"), (365, "1 year")],
                      selection: Binding(get: { state.activityDays }, set: { state.activityDays = $0 }))
            Segmented(items: [(ActivityFilter.all, "Everyone"), (.humans, "Humans"), (.agents, "With agents"), (.bots, "Bots")],
                      selection: Binding(get: { state.activityFilter }, set: { state.activityFilter = $0; state.recomputeActivity() }))
            Menu {
                Button { state.activityAllBranches = true } label: { Label("All branches", systemImage: state.activityAllBranches ? "checkmark" : "") }
                Button { state.activityAllBranches = false } label: { Label("Current branch", systemImage: state.activityAllBranches ? "" : "checkmark") }
            } label: {
                Text(state.activityAllBranches ? "All branches" : "Current branch")
            }
            .menuStyle(.button).buttonStyle(PrimerButtonStyle()).fixedSize()
            Toggle(isOn: Binding(get: { state.activityIgnoreGenerated },
                                 set: { state.activityIgnoreGenerated = $0; state.recomputeActivity() })) {
                Text("Ignore lockfiles & generated files").font(.scaled(size: 12.5)).foregroundStyle(Theme.dim)
            }
            .toggleStyle(.switch).controlSize(.small)
            Button { showHelp.toggle() } label: { Image(systemName: "questionmark.circle").accessibilityLabel("How is this calculated?") }
                .buttonStyle(.plain).foregroundStyle(Theme.dim).help("How is this calculated?")
                .popover(isPresented: $showHelp, arrowEdge: .bottom) { HelpPopover() }
        }
    }

    // MARK: content

    @ViewBuilder private var content: some View {
        if let e = state.activityError {
            ContentUnavailableView {
                Label("Couldn't read the history", systemImage: "exclamationmark.triangle")
            } description: { Text(e) } actions: {
                Button("Try again") { Task { await state.loadActivity() } }.buttonStyle(PrimerButtonStyle())
            }
        } else if let s = state.activitySummary {
            if s.totalCommits == 0 {
                ContentUnavailableView("No commits in this period", systemImage: "chart.bar",
                                       description: Text("Try a longer range, or include all branches."))
            } else {
                GeometryReader { geo in
                    PageScroll { page(s, width: geo.size.width) }
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                        .opacity(state.activityLoading ? 0.55 : 1)
                }
            }
        } else {
            VStack(spacing: 10) {
                ProgressView()
                Text("Reading history…").foregroundStyle(Theme.dim)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func page(_ s: ActivitySummary, width w: CGFloat) -> some View {
        let sorted = s.contributors.sorted { ascending ? sortKey.value($0) < sortKey.value($1) : sortKey.value($0) > sortKey.value($1) }
        let current = s.contributors.first { $0.id == selected } ?? sorted.first
        return VStack(spacing: 16) {
            summary(s, width: w)
            teamCharts(s, wide: w >= 900)
            AgentInvolvement(summary: s, wide: w >= 900)
            leaderboard(s, sorted: sorted, width: w)
            if let c = current { ContributorDetail(summary: s, contributor: c, rank: (s.contributors.firstIndex { $0.id == c.id } ?? 0) + 1, wide: w >= 900) }
        }
        .padding(13)
    }

    // MARK: summary

    private func summary(_ s: ActivitySummary, width w: CGFloat) -> some View {
        let days = max(1, Calendar.current.dateComponents([.day], from: s.start, to: s.end).day.map { $0 + 1 } ?? 1)
        let cells: [(String, String, Color, String)] = [
            ("Contributors", Fmt.n(s.contributors.count), Theme.text, "\(s.contributors.filter { $0.activeDays >= 5 }.count) active 5+ days"),
            ("Commits", Fmt.n(s.totalCommits), Theme.text, "\(Fmt.one(Double(s.totalCommits) / Double(days))) per day"),
            ("With agents", "\(Int((s.agentShare * 100).rounded()))%", Theme.agent,
             "\(Fmt.n(s.agentInvolvedCommits)) of \(Fmt.n(s.allCommits)) commits"),
            ("Additions", "+" + Fmt.n(s.totalAdditions), Theme.good, "lines added"),
            ("Deletions", "−" + Fmt.n(s.totalDeletions), Theme.bad, "lines removed"),
            ("Net", Fmt.signed(s.totalAdditions - s.totalDeletions), s.totalAdditions >= s.totalDeletions ? Theme.good : Theme.bad,
             "\(Fmt.n(s.totalFiles)) file changes"),
        ]
        let perRow = w >= 980 ? 6 : 3
        let rows = stride(from: 0, to: cells.count, by: perRow).map { Array(cells[$0..<min($0 + perRow, cells.count)]) }
        return Box {
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { ri, row in
                    if ri > 0 { Rectangle().fill(Theme.line).frame(height: 1) }
                    HStack(spacing: 0) {
                        ForEach(Array(row.enumerated()), id: \.offset) { ci, cell in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(cell.0).font(.scaled(size: 12)).foregroundStyle(Theme.dim)
                                Text(verbatim: cell.1).font(.scaled(size: 24, weight: .semibold).monospacedDigit()).foregroundStyle(cell.2)
                                Text(verbatim: cell.3).font(.scaled(size: 11.5)).foregroundStyle(Theme.faint)
                            }
                            .padding(13).frame(maxWidth: .infinity, alignment: .leading)
                            .overlay(alignment: .leading) { if ci > 0 { Rectangle().fill(Theme.line).frame(width: 1) } }
                        }
                        ForEach(0..<(perRow - row.count), id: \.self) { _ in Color.clear.frame(maxWidth: .infinity) }
                    }
                }
            }
        }
    }

    // MARK: team charts

    @ViewBuilder private func teamCharts(_ s: ActivitySummary, wide: Bool) -> some View {
        let perUnit = s.unit == .day ? "day" : "week"
        let commits = Box(title: "Commits per \(perUnit)") { CommitsChart(buckets: s.buckets, unit: s.unit).padding(13) }
        let lines = Box(title: "Lines changed per \(perUnit)", trailing: AnyView(Legend())) {
            LinesChart(buckets: s.buckets, unit: s.unit).padding(13)
        }
        if wide { HStack(alignment: .top, spacing: 16) { commits; lines } }
        else { VStack(spacing: 16) { commits; lines } }
    }

    // MARK: leaderboard

    private func leaderboard(_ s: ActivitySummary, sorted: [Contributor], width w: CGFloat) -> some View {
        let cols = Cols.forWidth(w - 32)
        let maxCommits = Double(s.contributors.map(\.commits).max() ?? 1)
        return Box(title: "Contributors", count: s.contributors.count, trailing: AnyView(
            HStack(spacing: 6) {
                Text("Ranked by").foregroundStyle(Theme.dim)
                Menu {
                    ForEach(LeaderKey.allCases, id: \.self) { k in Button(k.rawValue) { sortKey = k; ascending = false } }
                } label: { Text(sortKey.rawValue) }
                .menuStyle(.button).buttonStyle(PrimerButtonStyle()).fixedSize()
            }.font(.scaled(size: 12.5))
        )) {
            VStack(spacing: 0) {
                header(cols)
                Rectangle().fill(Theme.line).frame(height: 1)
                ForEach(Array(sorted.enumerated()), id: \.element.id) { i, c in
                    row(c, rank: i + 1, cols: cols, summary: s, maxCommits: maxCommits, isSelected: c.id == (selected ?? sorted.first?.id))
                }
            }
        }
    }

    private func header(_ c: Cols) -> some View {
        HStack(spacing: 12) {
            Text("#").frame(width: 30, alignment: .leading)
            Text("Contributor").frame(maxWidth: .infinity, alignment: .leading)
            sortHead("Commits", .commits).frame(width: c.commitsW, alignment: .leading)
            if c.lines {
                sortHead("Additions", .additions).frame(width: 84, alignment: .trailing)
                sortHead("Deletions", .deletions).frame(width: 84, alignment: .trailing)
            }
            if c.net { sortHead("Net", .net).frame(width: 84, alignment: .trailing) }
            if c.active { sortHead("Active", .active).frame(width: 64, alignment: .trailing) }
            sortHead(c.compact ? "Score" : "Productivity", .score).frame(width: c.scoreW, alignment: .leading)
            if c.trend { Text("Trend").frame(width: 100, alignment: .leading) }
        }
        .font(.scaled(size: 12, weight: .semibold)).foregroundStyle(Theme.dim)
        .padding(.horizontal, 16).frame(height: 31).background(Theme.panel)
    }

    private func sortHead(_ title: String, _ key: LeaderKey) -> some View {
        Button { if sortKey == key { ascending.toggle() } else { sortKey = key; ascending = false } } label: {
            HStack(spacing: 3) {
                Text(title)
                if sortKey == key { Image(systemName: ascending ? "arrow.up" : "arrow.down").font(.scaled(size: 8, weight: .bold)).accessibilityLabel(ascending ? "Sorted ascending" : "Sorted descending") }
            }.foregroundStyle(sortKey == key ? Theme.text : Theme.dim)
        }.buttonStyle(.plain)
    }

    private func row(_ c: Contributor, rank: Int, cols: Cols, summary s: ActivitySummary, maxCommits: Double, isSelected: Bool) -> some View {
        HStack(spacing: 12) {
            RankBadge(rank: rank).frame(width: 30, alignment: .leading)
            HStack(spacing: 10) {
                Avatar(login: c.name, email: c.email, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: c.name).font(.scaled(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 6) {
                        Text(verbatim: "last commit " + Fmt.ago(c.last)).foregroundStyle(Theme.faint)
                        if c.agentCommits > 0 {
                            Text(verbatim: "\(Int((c.agentShare * 100).rounded()))% with agents").foregroundStyle(Theme.agent)
                        }
                    }.font(.scaled(size: 11.5))
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                if !cols.compact { Meter(value: Double(c.commits) / max(maxCommits, 1), color: Theme.accent).frame(width: 56) }
                Text(verbatim: Fmt.n(c.commits)).font(.scaled(size: 13).monospacedDigit())
            }.frame(width: cols.commitsW, alignment: .leading)
            if cols.lines {
                Text(verbatim: Fmt.count(c.additions, sign: "+")).foregroundStyle(c.additions == 0 ? Theme.faint : Theme.good).font(.scaled(size: 13).monospacedDigit())
                    .frame(width: 84, alignment: .trailing)
                Text(verbatim: Fmt.count(c.deletions, sign: "−")).foregroundStyle(c.deletions == 0 ? Theme.faint : Theme.bad).font(.scaled(size: 13).monospacedDigit())
                    .frame(width: 84, alignment: .trailing)
            }
            if cols.net {
                Text(verbatim: Fmt.signed(c.net)).foregroundStyle(c.net >= 0 ? Theme.good : Theme.bad)
                    .font(.scaled(size: 13).monospacedDigit()).frame(width: 84, alignment: .trailing)
            }
            if cols.active {
                Text(verbatim: String(c.activeDays)).font(.scaled(size: 13).monospacedDigit()).foregroundStyle(Theme.dim)
                    .frame(width: 64, alignment: .trailing)
            }
            HStack(spacing: 8) {
                Meter(value: c.score / 100, color: Theme.mutedForeground).frame(width: cols.compact ? 44 : 64)
                Text(verbatim: String(Int(c.score.rounded()))).font(.scaled(size: 13, weight: .semibold).monospacedDigit())
            }.frame(width: cols.scoreW, alignment: .leading)
            if cols.trend { Sparkline(buckets: s.series(for: c), unit: s.unit).frame(width: 100, height: 24) }
        }
        .padding(.horizontal, 16).frame(height: 52)
        .background(isSelected ? Theme.accent.opacity(0.08) : .clear)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
        .contentShape(Rectangle())
        .onTapGesture { selected = c.id }
    }
}

// MARK: Contributor detail

private struct ContributorDetail: View {
    let summary: ActivitySummary
    let contributor: Contributor
    let rank: Int
    let wide: Bool

    var body: some View {
        let c = contributor, s = summary
        let series = s.series(for: c)
        let share = s.totalCommits == 0 ? 0 : Double(c.commits) / Double(s.totalCommits) * 100
        let perUnit = s.unit == .day ? "day" : "week"
        Box {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    Avatar(login: c.name, email: c.email, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: c.name).font(.scaled(size: 18, weight: .semibold))
                        Text(verbatim: c.email).font(.scaled(size: 12)).foregroundStyle(Theme.dim)
                    }
                    Pill(text: "Rank \(rank) of \(s.contributors.count)", color: Theme.mutedForeground)
                    Spacer()
                    Text(verbatim: "\(c.first.formatted(.dateTime.month(.abbreviated).day())) – \(c.last.formatted(.dateTime.month(.abbreviated).day()))")
                        .font(.scaled(size: 12)).foregroundStyle(Theme.dim)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .leading), count: wide ? 4 : 2), alignment: .leading, spacing: 14) {
                    stat("Commits", Fmt.n(c.commits), Theme.text)
                    stat("Additions", "+" + Fmt.n(c.additions), Theme.good)
                    stat("Deletions", "−" + Fmt.n(c.deletions), Theme.bad)
                    stat("Files changed", Fmt.n(c.files), Theme.text)
                    stat("Active days", String(c.activeDays), Theme.text)
                    stat("Commits per active day", Fmt.one(c.commitsPerActiveDay), Theme.text)
                    stat("Lines per commit", String(Int(c.linesPerCommit.rounded())), Theme.text)
                    stat("Share of team commits", Fmt.one(share) + "%", Theme.text)
                }
                let charts = Group {
                    chartCard("Commits per \(perUnit)") { CommitsChart(buckets: series, unit: s.unit, height: 130) }
                    chartCard("Lines changed per \(perUnit)") { LinesChart(buckets: series, unit: s.unit, height: 130) }
                    chartCard("By weekday") { WeekdayChart(counts: s.weekdayCommits(for: c), height: 130) }
                }
                if wide { HStack(alignment: .top, spacing: 16) { charts } } else { VStack(spacing: 16) { charts } }
            }
            .padding(13)
        }
    }

    private func stat(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.scaled(size: 11.5)).foregroundStyle(Theme.dim).lineLimit(1)
            Text(verbatim: value).font(.scaled(size: 18, weight: .semibold).monospacedDigit()).foregroundStyle(color)
        }
    }

    private func chartCard<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.scaled(size: 12, weight: .semibold)).foregroundStyle(Theme.dim)
            content()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Charts

private extension View {
    func activityAxes() -> some View {
        self
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 6)) { _ in
                    AxisGridLine().foregroundStyle(Theme.lineMuted)
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day()).foregroundStyle(Theme.dim)
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading) { v in
                    AxisGridLine().foregroundStyle(Theme.lineMuted)
                    AxisValueLabel { if let n = v.as(Int.self) { Text(verbatim: (n < 0 ? "−" : "") + Fmt.compact(abs(n))) } }.foregroundStyle(Theme.dim)
                }
            }
    }
}

private func nearest(_ buckets: [Bucket], to date: Date) -> Bucket? { buckets.last { $0.start <= date } ?? buckets.first }

struct CommitsChart: View {
    let buckets: [Bucket]
    let unit: Calendar.Component
    var height: CGFloat = 150
    @State private var hover: Date?

    var body: some View {
        Chart {
            ForEach(buckets) { b in
                BarMark(x: .value("Date", b.start, unit: unit), y: .value("Commits", b.commits))
                    .foregroundStyle(Theme.accent).cornerRadius(2)
            }
            if let h = hover, let b = nearest(buckets, to: h) {
                RuleMark(x: .value("Date", b.start, unit: unit)).foregroundStyle(Theme.faint.opacity(0.6))
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        Tip(date: b.start, lines: ["\(b.commits) commit\(b.commits == 1 ? "" : "s")"])
                    }
            }
        }
        .chartXSelection(value: $hover)
        .activityAxes()
        .frame(height: height)
    }
}

struct LinesChart: View {
    let buckets: [Bucket]
    let unit: Calendar.Component
    var height: CGFloat = 150
    @State private var hover: Date?

    var body: some View {
        Chart {
            ForEach(buckets) { b in
                BarMark(x: .value("Date", b.start, unit: unit), y: .value("Added", b.additions)).foregroundStyle(Theme.good)
                BarMark(x: .value("Date", b.start, unit: unit), y: .value("Deleted", -b.deletions)).foregroundStyle(Theme.bad)
            }
            RuleMark(y: .value("Zero", 0)).foregroundStyle(Theme.line)
            if let h = hover, let b = nearest(buckets, to: h) {
                RuleMark(x: .value("Date", b.start, unit: unit)).foregroundStyle(Theme.faint.opacity(0.6))
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        Tip(date: b.start, lines: ["+\(Fmt.n(b.additions))", "−\(Fmt.n(b.deletions))"])
                    }
            }
        }
        .chartXSelection(value: $hover)
        .activityAxes()
        .frame(height: height)
    }
}

private struct WeekdayChart: View {
    let counts: [Int]
    var height: CGFloat = 130
    private let names = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

    var body: some View {
        Chart {
            ForEach(Array(counts.enumerated()), id: \.offset) { i, n in
                BarMark(x: .value("Day", names[i]), y: .value("Commits", n))
                    .foregroundStyle(i >= 5 ? Theme.faint : Theme.accent).cornerRadius(2)
            }
        }
        .chartXAxis { AxisMarks { _ in AxisValueLabel().foregroundStyle(Theme.dim) } }
        .chartYAxis {
            AxisMarks(position: .leading) { _ in
                AxisGridLine().foregroundStyle(Theme.lineMuted); AxisValueLabel().foregroundStyle(Theme.dim)
            }
        }
        .frame(height: height)
    }
}

private struct Sparkline: View {
    let buckets: [Bucket]
    let unit: Calendar.Component
    var body: some View {
        Chart(buckets) { b in
            BarMark(x: .value("Date", b.start, unit: unit), y: .value("Commits", b.commits)).foregroundStyle(Theme.accent.opacity(0.85))
        }
        .chartXAxis(.hidden).chartYAxis(.hidden)
    }
}

private struct Tip: View {
    let date: Date
    let lines: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(date.formatted(.dateTime.month(.abbreviated).day())).font(.scaled(size: 10.5)).foregroundStyle(Theme.dim)
            ForEach(lines, id: \.self) { Text(verbatim: $0).font(.scaled(size: 12, weight: .semibold).monospacedDigit()) }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
    }
}

// MARK: Small components

private struct Legend: View {
    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) { Circle().fill(Theme.good).frame(width: 8, height: 8).accessibilityHidden(true); Text("Added") }
            HStack(spacing: 4) { Circle().fill(Theme.bad).frame(width: 8, height: 8).accessibilityHidden(true); Text("Removed") }
        }.font(.scaled(size: 12)).foregroundStyle(Theme.dim)
    }
}

private struct Meter: View {
    let value: Double
    let color: Color
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.faint.opacity(0.3))
                Capsule().fill(color).frame(width: max(3, g.size.width * min(max(value, 0), 1)))
            }
        }.frame(height: 6)
    }
}

private struct RankBadge: View {
    let rank: Int
    var body: some View {
        let medal: Color? = rank == 1 ? Color(hex: 0xD4A72C) : rank == 2 ? Color(hex: 0x9DA7B3) : rank == 3 ? Color(hex: 0xBC8C5F) : nil
        Text(verbatim: String(rank))
            .font(.scaled(size: 12, weight: .bold).monospacedDigit())
            .foregroundStyle(medal ?? Theme.dim)
            .frame(width: 22, height: 22)
            .overlay { if let medal { Circle().strokeBorder(medal, lineWidth: 1.5) } }
    }
}

struct Segmented<T: Hashable>: View {
    let items: [(T, String)]
    @Binding var selection: T
    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                let on = item.0 == selection
                Button { selection = item.0 } label: {
                    Text(item.1).font(.scaled(size: 12.5, weight: on ? .semibold : .regular))
                        .foregroundStyle(on ? Theme.text : Theme.dim)
                        .padding(.horizontal, 10).frame(height: 25)
                        .background(on ? Theme.rowSelected : .clear)
                }.buttonStyle(.plain)
                if i < items.count - 1 { Rectangle().fill(Theme.line).frame(width: 1) }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
        .fixedSize()
    }
}

/// Primer "Box": bordered, rounded, optional header with counter and trailing content.
struct Box<Content: View>: View {
    var title: String? = nil
    var icon: String? = nil
    var count: Int? = nil
    var trailing: AnyView? = nil
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            if let title {
                HStack(spacing: 8) {
                    if let icon { Image(systemName: icon).font(.scaled(size: 12)).foregroundStyle(Theme.dim).accessibilityHidden(true) }
                    Text(title).font(Theme.Font.headline).lineLimit(1).fixedSize()
                    if let count { Counter(n: count) }
                    Spacer(minLength: 8)
                    trailing.lineLimit(1).fixedSize()
                }
                .padding(.horizontal, 16).frame(height: 40)
                Rectangle().fill(Theme.lineMuted).frame(height: 1)
            }
            content
        }
        .background(Theme.panel)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Theme.line))
        .frame(maxWidth: .infinity)
    }
}

/// Scrolls normally; ImageRenderer (snapshot mode) can't draw scroll views.
struct PageScroll<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        if Snapshot.active { content.frame(maxHeight: .infinity, alignment: .top) }
        else { ScrollView { content } }
    }
}

private struct HelpPopover: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("How this is calculated").font(.scaled(size: 14, weight: .semibold))
            Text("**Productivity** is a 0–100 score that compares people in the period you picked. The most active person is the benchmark.")
            VStack(alignment: .leading, spacing: 4) {
                Label("40% commits", systemImage: "circle.fill")
                Label("40% lines changed, on a log scale so one huge change can't dominate", systemImage: "circle.fill")
                Label("20% days with at least one commit", systemImage: "circle.fill")
            }.labelStyle(BulletLabel())
            Text("It measures activity, not impact. It can't see code review, design, mentoring or how good a change is, so use it to start conversations, not to grade people.")
                .foregroundStyle(Theme.dim)
            Divider().overlay(Theme.line)
            Text("Merge commits aren't counted. People who commit under several emails are combined by name. With the switch on, lockfiles, minified files, snapshots, protobuf output and vendor, dist and node_modules folders are left out of line counts.")
                .foregroundStyle(Theme.dim)
        }
        .font(.scaled(size: 12.5)).padding(13).frame(width: 340)
    }
}

private struct BulletLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Circle().fill(Theme.faint).frame(width: 5, height: 5).padding(.top, 6).accessibilityHidden(true)
            configuration.title
        }
    }
}


/// Who wrote the commits: a stacked bar by author type, and which models were named as co-authors.
private struct AgentInvolvement: View {
    let summary: ActivitySummary
    let wide: Bool

    private struct Slice: Identifiable { let id: Attribution.Role; let label: String; let color: Color; let count: Int }

    var body: some View {
        let total = max(summary.allCommits, 1)
        let slices: [Slice] = [
            Slice(id: .assisted, label: "Person with an agent", color: Theme.agent, count: summary.roleCounts[.assisted] ?? 0),
            Slice(id: .agent, label: "Agent identity", color: Theme.agent.opacity(0.55), count: summary.roleCounts[.agent] ?? 0),
            Slice(id: .human, label: "Person alone", color: Theme.faint, count: summary.roleCounts[.human] ?? 0),
            Slice(id: .bot, label: "Bots", color: Theme.warn, count: summary.roleCounts[.bot] ?? 0),
        ].filter { $0.count > 0 }
        let top = Array(summary.models.prefix(5))
        let topMax = Double(top.first?.commits ?? 1)

        Box(title: "Who wrote it") {
            let bar = VStack(alignment: .leading, spacing: 12) {
                GeometryReader { g in
                    HStack(spacing: 2) {
                        ForEach(slices) { sl in
                            RoundedRectangle(cornerRadius: 3).fill(sl.color)
                                .frame(width: max(3, g.size.width * CGFloat(sl.count) / CGFloat(total) - 2))
                        }
                    }
                }.frame(height: 14)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(slices) { sl in
                        HStack(spacing: 8) {
                            Circle().fill(sl.color).frame(width: 8, height: 8).accessibilityHidden(true)
                            Text(sl.label).foregroundStyle(Theme.text)
                            Spacer(minLength: 8)
                            Text(verbatim: Fmt.n(sl.count)).foregroundStyle(Theme.dim).monospacedDigit()
                            Text(verbatim: "\(Int((Double(sl.count) / Double(total) * 100).rounded()))%").frame(width: 38, alignment: .trailing)
                                .foregroundStyle(Theme.faint).monospacedDigit()
                        }.font(.scaled(size: 12.5))
                    }
                }
            }
            let models = VStack(alignment: .leading, spacing: 8) {
                Text("Models named as co-authors").font(.scaled(size: 12, weight: .semibold)).foregroundStyle(Theme.dim)
                if top.isEmpty { Text("No model names in the commit messages.").font(.scaled(size: 12.5)).foregroundStyle(Theme.faint) }
                ForEach(top, id: \.model) { m in
                    HStack(spacing: 10) {
                        HStack(spacing: 6) { ModelIcon(model: m.model, size: 13); Text(verbatim: m.model).font(.scaled(size: 12.5)).lineLimit(1) }.frame(width: 150, alignment: .leading)
                        GeometryReader { g in
                            Capsule().fill(Theme.agent.opacity(0.85)).frame(width: max(4, g.size.width * CGFloat(Double(m.commits) / topMax)))
                        }.frame(height: 6)
                        Text(verbatim: Fmt.n(m.commits)).font(.scaled(size: 12.5).monospacedDigit()).foregroundStyle(Theme.dim)
                            .frame(width: 50, alignment: .trailing)
                    }
                }
            }
            Group {
                if wide { HStack(alignment: .top, spacing: 32) { bar.frame(maxWidth: .infinity); models.frame(maxWidth: .infinity) } }
                else { VStack(alignment: .leading, spacing: 20) { bar; models } }
            }.padding(13)
        }
    }
}
