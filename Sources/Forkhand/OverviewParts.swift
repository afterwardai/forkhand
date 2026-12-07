import SwiftUI
import Charts
import ForkhandCore

// The parts of the Overview page (Mission Control): a tile with one number and one small chart, the runs-by-agent chart you can read by hovering,
// and the card that says what was cleared this week. They follow the design system's rules: one number per tile, orange only for what an agent
// is doing, a change as a small tag and never a sentence.

// MARK: Tag

/// A change or a qualifier as a small tag: "↑ 12%", "of $40".
struct TagChip: View {
    enum Tone { case good, warn, bad, neutral }
    let text: String
    var tone: Tone = .neutral
    var color: Color { switch tone { case .good: Theme.success; case .warn: Theme.warning; case .bad: Theme.bad; case .neutral: Theme.dim } }
    var body: some View {
        Text(verbatim: text).font(.scaled(size: 10.5).monospacedDigit()).foregroundStyle(color).lineLimit(1).fixedSize()
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(color.opacity(tone == .neutral ? 0.10 : 0.14), in: RoundedRectangle(cornerRadius: 3))
    }
}

// MARK: Tile

struct StatTile<Viz: View>: View {
    let title: String
    let value: String
    var tag: TagChip? = nil
    let caption: String
    let footer: String
    let action: () -> Void
    @ViewBuilder var viz: Viz
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(title).font(.scaled(size: 14)).foregroundStyle(Theme.foreground).lineLimit(1)
                    Spacer(minLength: 4)
                }
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(verbatim: value).font(.scaled(size: 28)).tracking(-0.7).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                    if let tag { tag }
                }
                Text(verbatim: caption).font(.scaled(size: 12)).foregroundStyle(Theme.faint).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                viz.frame(height: 50).padding(.top, 2)
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 12)
            Spacer(minLength: 0)
            Rectangle().fill(Theme.lineMuted).frame(height: 1)
            Button(action: action) {
                HStack {
                    Text(footer).font(.scaled(size: 12.5)).foregroundStyle(hover ? Theme.foreground : Theme.dim)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.scaled(size: 10, weight: .semibold)).foregroundStyle(Theme.faint).accessibilityHidden(true)
                }.padding(.horizontal, 16).frame(height: 36).contentShape(Rectangle())
            }.buttonStyle(.plain).onHover { hover = $0 }
        }
        .frame(maxWidth: .infinity, minHeight: 204, alignment: .topLeading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(hover ? Theme.borderStrong : Theme.line))
        .animation(.easeOut(duration: 0.12), value: hover)
    }
}

/// One thin bar per thing, in the colour of what it is. `pointer` marks a place along the bars with a small label.
struct TickGauge: View {
    let colors: [Color]
    var maxTick: CGFloat = 6
    var pointer: (at: Double, label: String)? = nil
    var axis: (String, String)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ZStack(alignment: .topLeading) {
                HStack(spacing: 2) {
                    ForEach(Array(colors.enumerated()), id: \.offset) { _, c in Rectangle().fill(c).frame(maxWidth: maxTick) }
                    Spacer(minLength: 0)
                }
                .frame(height: axis == nil ? 44 : 34)
                if let pointer {
                    GeometryReader { g in
                        let x = max(0, min(g.size.width, g.size.width * pointer.at))
                        ZStack(alignment: .topLeading) {
                            Rectangle().fill(Theme.agent).frame(width: 1.5, height: 34).offset(x: x - 0.75, y: 6)
                            Circle().fill(Theme.agent).frame(width: 7, height: 7).offset(x: x - 3.5, y: 8)
                            Text(verbatim: pointer.label).font(.scaled(size: 10.5).monospacedDigit()).foregroundStyle(Theme.foreground)
                                .padding(.horizontal, 5).background(Theme.panel, in: RoundedRectangle(cornerRadius: 3))
                                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.line))
                                .fixedSize().offset(x: min(max(x - 20, 0), max(g.size.width - 52, 0)), y: -8)
                        }
                    }.frame(height: 44).allowsHitTesting(false)
                }
            }
            if let axis {
                HStack { Text(axis.0); Spacer(); Text(axis.1) }.font(.scaled(size: 10).monospacedDigit()).foregroundStyle(Theme.faint)
            }
        }
        .padding(.top, pointer == nil ? 0 : 12)
        .accessibilityHidden(true)
    }
}

struct MiniSpark: View {
    let values: [Int]
    var body: some View {
        let m = Double(max(values.max() ?? 1, 1))
        Chart(Array(values.enumerated()), id: \.offset) { i, v in
            AreaMark(x: .value("Week", i), y: .value("Runs", Double(v)), series: .value("s", "a")).interpolationMethod(.monotone)
                .foregroundStyle(LinearGradient(colors: [Theme.agent.opacity(0.35), Theme.agent.opacity(0)], startPoint: .top, endPoint: .bottom))
            LineMark(x: .value("Week", i), y: .value("Runs", Double(v)), series: .value("s", "b")).interpolationMethod(.monotone)
                .foregroundStyle(Theme.agent).lineStyle(StrokeStyle(lineWidth: 1.5))
            if i == values.count - 1 { PointMark(x: .value("Week", i), y: .value("Runs", Double(v))).foregroundStyle(Theme.agent).symbolSize(26) }
        }
        .chartXAxis(.hidden).chartYAxis(.hidden).chartYScale(domain: 0...(m * 1.15)).chartLegend(.hidden)
        .accessibilityHidden(true)
    }
}

// MARK: Runs by agent

/// Runs started each day, stacked by agent. Hover (or the arrow keys) to read a day; the legend turns an agent off.
struct RunsByAgentChart: View {
    @Environment(AppState.self) private var state
    @AppStorage("activityRange") private var range = 90
    @AppStorage("activityBy") private var by = "agent"
    @State private var hidden: Set<String> = []
    @State private var hovered: Date?

    private func name(_ r: JobRun) -> String {
        if by == "agent" { return state.owner(of: r)?.name ?? "Direct" }
        return r.custom?.name ?? r.kind.title
    }

    private func color(_ i: Int, _ s: String) -> Color {
        if s == RunTally.other { return Theme.faint.opacity(0.55) }
        if by == "agent" {
            if s == "Direct" { return Theme.accent }
            if let a = state.teamAgents.first(where: { $0.name == s }) { return Theme.identity(a.id) }
        }
        let lanes = Theme.palette.lanes
        return lanes.isEmpty ? Theme.agent : Color(lanes[i % lanes.count])
    }

    private func counts(_ tally: RunTally.Result) -> [Date: [String: Int]] {
        var out: [Date: [String: Int]] = [:]
        for b in tally.buckets where !hidden.contains(b.series) { out[b.day, default: [:]][b.series] = b.count }
        return out
    }

    var body: some View {
        let tally = RunTally.byDay(state.jobRuns, days: range, series: name)
        let scale = Array(tally.series.enumerated()).map { color($0.offset, $0.element) }
        let by = counts(tally)
        let totals = by.mapValues { $0.values.reduce(0, +) }
        let peak = totals.max { $0.value < $1.value }?.key
        let day = hovered.flatMap { h in tally.days.first { Calendar.current.isDate($0, inSameDayAs: h) } } ?? peak
        let top = max(totals.values.max() ?? 0, 1)
        let yMax = Double(((top + 3) / 4) * 4)
        let shown = tally.buckets.filter { !hidden.contains($0.series) }
        let noun = self.by == "agent" ? "agent" : "job"
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Runs by \(noun)").font(.scaled(size: 14))
                Text(verbatim: "\(totals.values.reduce(0, +).formatted()) in \(range) days").font(.scaled(size: 12.5)).foregroundStyle(Theme.faint)
                Spacer(minLength: 0)
                Menu {
                    Button("Last 30 days") { range = 30 }
                    Button("Last 90 days") { range = 90 }
                    Divider()
                    Button(self.by == "agent" ? "Group by job" : "Group by agent") { self.by = self.by == "agent" ? "job" : "agent"; hidden = [] }
                } label: {
                    HStack(spacing: 8) {
                        Text("Last \(range) days").font(.scaled(size: 13)).foregroundStyle(Theme.foreground)
                        Image(systemName: "chevron.down").font(.scaled(size: 9, weight: .bold)).foregroundStyle(Theme.dim)
                    }
                    .padding(.horizontal, 11).frame(height: 28)
                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(Theme.line))
                }.menuStyle(.button).buttonStyle(.plain).fixedSize()
            }
            if tally.total == 0 {
                Text("Runs show up here as agents work.").font(Theme.Font.caption).foregroundStyle(Theme.faint).frame(maxWidth: .infinity, minHeight: 190, alignment: .center)
            } else {
                Chart {
                    if let day {
                        RectangleMark(xStart: .value("From", day), xEnd: .value("To", Calendar.current.date(byAdding: .day, value: 1, to: day) ?? day), yStart: .value("Bottom", 0), yEnd: .value("Top", yMax))
                            .foregroundStyle(Theme.agent.opacity(0.10))
                    }
                    ForEach(shown) { b in
                        BarMark(x: .value("Day", b.day, unit: .day), y: .value("Runs", b.count), width: .ratio(0.62))
                            .foregroundStyle(by: .value("Series", b.series)).cornerRadius(1)
                    }
                    if let day, let t = totals[day], t > 0 {
                        PointMark(x: .value("Day", day, unit: .day), y: .value("Runs", t)).symbol { Circle().fill(Theme.card).frame(width: 7, height: 7).overlay(Circle().strokeBorder(Theme.agent, lineWidth: 2)) }
                    }
                }
                .chartForegroundStyleScale(domain: tally.series, range: scale)
                .chartLegend(.hidden)
                .chartXScale(domain: (tally.days.first ?? .now)...(Calendar.current.date(byAdding: .day, value: 1, to: tally.days.last ?? .now) ?? .now))
                .chartYScale(domain: 0...yMax)
                .chartYAxis {
                    AxisMarks(position: .leading, values: Array(stride(from: 0.0, through: yMax, by: yMax / 4))) { v in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: v.index == 0 ? [] : [1, 5])).foregroundStyle(v.index == 0 ? Theme.line : Theme.lineMuted)
                        AxisValueLabel().font(.scaled(size: 10.5).monospacedDigit()).foregroundStyle(Theme.faint)
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day, count: range > 30 ? 15 : 5)) { _ in
                        AxisValueLabel(format: .dateTime.day().month(.abbreviated), anchor: .top).font(.scaled(size: 10.5)).foregroundStyle(Theme.faint)
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onContinuousHover { phase in
                                if case .active(let p) = phase, let frame = proxy.plotFrame, let d: Date = proxy.value(atX: p.x - geo[frame].origin.x) { hovered = d }
                            }
                        if let day, let x = proxy.position(forX: day), let frame = proxy.plotFrame {
                            tooltip(day, by[day] ?? [:], tally: tally, colors: scale)
                                .position(x: min(max(x + geo[frame].origin.x + 100, 100), geo.size.width - 100), y: 62).allowsHitTesting(false)
                        }
                    }
                }
                .frame(height: 230)
                .accessibilityLabel("Runs per day for \(range) days, by \(noun)")
                FlowLayout(spacing: 14) {
                    ForEach(Array(tally.series.enumerated()), id: \.element) { i, s in
                        Button { if hidden.contains(s) { hidden.remove(s) } else { hidden.insert(s) } } label: {
                            HStack(spacing: 6) {
                                RoundedRectangle(cornerRadius: 2).fill(color(i, s)).frame(width: 8, height: 8).accessibilityHidden(true)
                                Text(verbatim: s).font(.scaled(size: 12.5)).foregroundStyle(Theme.dim).lineLimit(1)
                                Text(verbatim: String(tally.buckets.filter { $0.series == s }.reduce(0) { $0 + $1.count })).font(.scaled(size: 12).monospacedDigit()).foregroundStyle(Theme.faint)
                            }.opacity(hidden.contains(s) ? 0.4 : 1).contentShape(Rectangle())
                        }.buttonStyle(.plain).help(hidden.contains(s) ? "Show \(s)" : "Hide \(s)")
                    }
                }
            }
        }
        .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Theme.line))
    }

    private func tooltip(_ day: Date, _ c: [String: Int], tally: RunTally.Result, colors: [Color]) -> some View {
        let rows = tally.series.enumerated().filter { (c[$0.element] ?? 0) > 0 }
        return VStack(alignment: .leading, spacing: 4) {
            Text(day.formatted(.dateTime.day().month(.abbreviated))).font(.scaled(size: 12, weight: .medium))
            ForEach(rows, id: \.element) { i, s in
                HStack(spacing: 7) {
                    RoundedRectangle(cornerRadius: 2).fill(colors[i]).frame(width: 8, height: 8)
                    Text(verbatim: s).font(.scaled(size: 12)).foregroundStyle(Theme.dim).lineLimit(1)
                    Spacer(minLength: 10)
                    Text(verbatim: String(c[s] ?? 0)).font(.scaled(size: 12).monospacedDigit())
                }
            }
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack { Text("Total").font(.scaled(size: 12)).foregroundStyle(Theme.dim); Spacer(); Text(verbatim: String(c.values.reduce(0, +))).font(.scaled(size: 12).monospacedDigit()) }
        }
        .padding(.horizontal, 10).padding(.vertical, 8).frame(width: 190)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.line))
        .shadow(color: .black.opacity(0.4), radius: 8, y: 3)
    }
}

// MARK: Cleared this week

/// What agents cleared this week, said as a sentence over a rising line. The line runs to the card's edges.
struct ClearedCard: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let w = RunTrend.cleared(state.jobRuns, kind: .resolveConflicts)
        let n = w.total
        let pct = w.change.percent
        let tail: String = {
            guard n > 0, let p = pct, p != 0 else { return "" }
            return p > 0 ? ", up \(p)%" : ", down \(abs(p))%"
        }()
        let cal = Calendar.current
        let days = (0..<7).map { cal.date(byAdding: .day, value: $0 - 6, to: .now) ?? .now }
        let cum = w.cumulative
        let peak = w.perDay.enumerated().max { $0.element < $1.element }
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: n == 0 ? "No conflicts cleared this week" : "Agents cleared \(n) conflict\(n == 1 ? "" : "s") this week\(tail)")
                .font(n == 0 ? .scaled(size: 15, weight: .medium) : .scaled(size: 30)).tracking(n == 0 ? 0 : -0.9).lineSpacing(1).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 440, alignment: .leading).padding(.horizontal, 18).padding(.top, 18)
            Spacer(minLength: 16)
            if n == 0 {
                VStack(alignment: .leading, spacing: 8) {
                    Text("When an agent resolves a conflict, it is counted here.").font(.scaled(size: 12.5)).foregroundStyle(Theme.faint).padding(.horizontal, 18)
                    DotField().frame(height: n == 0 ? 96 : 150)
                }.padding(.bottom, 0)
            } else {
            Chart {
                ForEach(Array(cum.enumerated()), id: \.offset) { i, v in
                    AreaMark(x: .value("Day", i), y: .value("Cleared", v), series: .value("s", "a")).interpolationMethod(.monotone)
                        .foregroundStyle(LinearGradient(colors: [Theme.agent.opacity(n == 0 ? 0 : 0.5), Theme.agent.opacity(0)], startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("Day", i), y: .value("Cleared", v), series: .value("s", "b")).interpolationMethod(.monotone)
                        .foregroundStyle(n == 0 ? Theme.faint.opacity(0.5) : Theme.agent).lineStyle(StrokeStyle(lineWidth: 1.75))
                }
                if n > 0, let peak, peak.element > 0 {
                    RuleMark(x: .value("Day", peak.offset)).foregroundStyle(Theme.faint.opacity(0.6)).lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    PointMark(x: .value("Day", peak.offset), y: .value("Cleared", cum[peak.offset])).symbol { Circle().fill(Theme.card).frame(width: 9, height: 9).overlay(Circle().strokeBorder(Theme.agent, lineWidth: 2.5)) }
                        .annotation(position: .top, spacing: 8) {
                            HStack(spacing: 8) { Text(days[peak.offset].formatted(.dateTime.weekday(.abbreviated))).foregroundStyle(Theme.faint); Text("+\(peak.element)") }
                                .font(.scaled(size: 11.5).monospacedDigit()).padding(.horizontal, 8).padding(.vertical, 2)
                                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 3)).overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.line))
                        }
                }
            }
            .chartXAxis(.hidden).chartYAxis(.hidden).chartLegend(.hidden)
            .chartYScale(domain: 0...Double(max((cum.last ?? 0) + 4, 4)))
            .chartXScale(domain: 0...6)
            .chartPlotStyle { $0.padding(.top, 6) }
            .frame(height: 190)
            .accessibilityLabel(n == 0 ? "No conflicts cleared this week" : "Conflicts cleared, running total by day, \(n) this week")
            }
        }
        .frame(maxWidth: .infinity, minHeight: 300, alignment: .topLeading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Theme.line))
    }
}

extension String { var nonEmpty: String? { isEmpty ? nil : self } }

// MARK: Recent agent runs

/// The last runs, newest first, one line each: who ran it, on what, how it went and what it cost. Click one to open it.
struct RecentRunsPanel: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let runs = Array(state.jobRuns.sorted { $0.startedAt > $1.startedAt }.prefix(7))
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Recent agent runs").font(.scaled(size: 14))
                Spacer(minLength: 0)
                Button("See all runs") { state.section = .jobs }.buttonStyle(.plain).font(.scaled(size: 12.5)).foregroundStyle(Theme.dim)
            }
            if runs.isEmpty {
                Text("Runs show up here as agents work.").font(Theme.Font.body).foregroundStyle(Theme.faint).padding(.vertical, 10)
            }
            VStack(spacing: 0) { ForEach(runs) { row($0) } }
            Spacer(minLength: 0)
        }
        .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Theme.line))
    }

    private func row(_ r: JobRun) -> some View {
        let owner = state.owner(of: r)
        let pr = r.prNumber.flatMap { state.pullRequest($0) }
        return Button { state.openRun(r.id) } label: {
            HStack(spacing: 10) {
                AgentAvatar(id: owner?.id, icon: r.icon, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: r.label + (r.prNumber.map { " · " + Theme.prNumber($0) } ?? "")).font(.scaled(size: 13, weight: .medium)).lineLimit(1)
                    Text(verbatim: pr?.title ?? r.task ?? owner?.name ?? state.repoDisplayName).font(.scaled(size: 12)).foregroundStyle(Theme.faint).lineLimit(1)
                }
                Spacer(minLength: 6)
                status(r)
                if let c = r.costUSD, c > 0 { Text(verbatim: MissionControlView.money(c)).font(.scaled(size: 11.5).monospacedDigit()).foregroundStyle(Theme.faint).frame(width: 40, alignment: .trailing) }
                Text(verbatim: Ago.short(r.finishedAt ?? r.startedAt)).font(.scaled(size: 11.5).monospacedDigit()).foregroundStyle(Theme.faint).frame(width: 30, alignment: .trailing)
            }
            .padding(.vertical, 7).contentShape(Rectangle())
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
        }.buttonStyle(.plain).help("Open this run")
    }

    @ViewBuilder private func status(_ r: JobRun) -> some View {
        switch r.status {
        case .running: TagChip(text: "Running", tone: .warn)
        case .queued: TagChip(text: "Waiting")
        case .failed: TagChip(text: "Failed", tone: .bad)
        case .awaitingApproval: TagChip(text: "Needs a yes", tone: .warn)
        case .done: TagChip(text: "Done", tone: .good)
        }
    }
}

// MARK: Recent actions

/// What the team did lately, as a short feed: runs that finished or failed, what they posted, questions asked and your answers.
struct RecentActionsPanel: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let events = ActivityFeed.build(runs: state.jobRuns, tasks: state.tasks, limit: 7)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Recent actions").font(.scaled(size: 14))
                Text("last 7 days").font(.scaled(size: 12.5)).foregroundStyle(Theme.faint)
                Spacer(minLength: 0)
            }
            if events.isEmpty {
                Text("What agents do, and what you decide, is listed here.").font(Theme.Font.body).foregroundStyle(Theme.faint).padding(.vertical, 10)
            }
            VStack(spacing: 0) { ForEach(events) { row($0) } }
            Spacer(minLength: 0)
        }
        .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Theme.line))
    }

    private func icon(_ k: ActivityFeed.Event.Kind) -> (String, Color) {
        switch k {
        case .finished: ("checkmark", Theme.success)
        case .failed: ("xmark", Theme.bad)
        case .posted: ("arrow.up.right", Theme.agent)
        case .asked: ("questionmark", Theme.warning)
        case .answered: ("person.fill", Theme.accent)
        }
    }

    private func row(_ e: ActivityFeed.Event) -> some View {
        let (sym, tint) = icon(e.kind)
        return Button {
            if let id = e.runID { state.openRun(id) }
            else if let t = e.taskID { state.decideFocus = "task:" + t; state.section = .decide }
            else if let n = e.pr { state.openPR(n) }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: sym).font(.scaled(size: 10, weight: .bold)).foregroundStyle(tint).frame(width: 26, height: 26)
                    .background(tint.opacity(0.14), in: Circle()).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: e.title).font(.scaled(size: 13, weight: .medium)).lineLimit(2).multilineTextAlignment(.leading)
                    if !e.detail.isEmpty { Text(verbatim: e.detail).font(.scaled(size: 12)).foregroundStyle(Theme.faint).lineLimit(1) }
                }
                Spacer(minLength: 6)
                Text(verbatim: Ago.short(e.at)).font(.scaled(size: 11.5).monospacedDigit()).foregroundStyle(Theme.faint)
            }
            .padding(.vertical, 7).contentShape(Rectangle())
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
        }.buttonStyle(.plain)
    }
}
