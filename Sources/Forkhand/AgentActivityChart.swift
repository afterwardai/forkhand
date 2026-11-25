import SwiftUI
import Charts
import ForkhandCore

/// Runs started each day for the last 30 days, stacked by who ran them: one bar a day, one colour an agent. It answers "who has been busy" at a glance, and
/// is the one chart on the page with several colours: elsewhere colour means a state.
struct AgentActivityChart: View {
    @Environment(AppState.self) private var state
    @AppStorage("activityBy") private var by = "agent"

    private func name(_ r: JobRun) -> String {
        if by == "agent" { return state.owner(of: r)?.name ?? "Direct" }
        return r.custom?.name ?? r.kind.title
    }

    private func color(_ i: Int, _ s: String) -> Color {
        if s == RunTally.other { return Theme.faint.opacity(0.55) }
        if by == "agent" {
            // An agent keeps its own colour here and everywhere else; runs you started yourself are blue, as you are.
            if s == "Direct" { return Theme.accent }
            if let a = state.teamAgents.first(where: { $0.name == s }) { return Theme.identity(a.id) }
        }
        let lanes = Theme.palette.lanes
        return lanes.isEmpty ? Theme.agent : Color(lanes[i % lanes.count])
    }

    var body: some View {
        let tally = RunTally.byDay(state.jobRuns, days: 90, series: name)
        let scale = Array(tally.series.enumerated()).map { color($0.offset, $0.element) }
        let noun = by == "agent" ? "agent" : "job"
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: tally.total == 0 ? "No runs in the last 90 days" : "\(tally.total.formatted()) runs across \(tally.series.count) \(noun)\(tally.series.count == 1 ? "" : "s") in the last 90 days")
                    .font(.scaled(size: 13)).foregroundStyle(Theme.mutedForeground)
                Spacer(minLength: 0)
                HStack(spacing: 2) {
                    ForEach([("agent", "By agent"), ("job", "By job")], id: \.0) { v in
                        Button { by = v.0 } label: {
                            Text(v.1).font(.scaled(size: 12, weight: .medium)).foregroundStyle(by == v.0 ? Theme.foreground : Theme.faint)
                                .padding(.horizontal, 8).frame(height: 22)
                                .background(by == v.0 ? Theme.secondary : .clear, in: Capsule()).contentShape(Capsule())
                        }.buttonStyle(.plain)
                    }
                }
            }
            if tally.total == 0 {
                Text("Runs show up here as agents work.").font(Theme.Font.caption).foregroundStyle(Theme.faint).frame(maxWidth: .infinity, minHeight: 90, alignment: .center)
            } else {
                Chart(tally.buckets) { b in
                    BarMark(x: .value("Day", b.day, unit: .day), y: .value("Runs", b.count), width: .ratio(0.78))
                        .foregroundStyle(by: .value("Series", b.series)).cornerRadius(1)
                }
                .chartForegroundStyleScale(domain: tally.series, range: scale)
                .chartLegend(.hidden)
                .chartXScale(domain: (tally.days.first ?? .now)...(Calendar.current.date(byAdding: .day, value: 1, to: tally.days.last ?? .now) ?? .now))
                // Headroom above the tallest day, so the dates over the chart never sit on a bar.
                .chartYScale(domain: 0...max(Double(Dictionary(grouping: tally.buckets, by: \.day).values.map { $0.reduce(0) { $0 + $1.count } }.max() ?? 1) * 1.5, 3))
                .chartYAxis(.hidden)
                .chartXAxis {
                    // The date sits above the chart, on a dashed line that runs down through the bars.
                    AxisMarks(position: .top, values: .stride(by: .day, count: 15)) { _ in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [2, 3])).foregroundStyle(Theme.borderStrong)
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day(), anchor: .topLeading).font(.scaled(size: 11.5)).foregroundStyle(Theme.faint)
                    }
                }
                .frame(height: 118)
                .accessibilityLabel("Runs per day for 90 days, by \(noun)")
                FlowLayout(spacing: 16) {
                    ForEach(Array(tally.series.enumerated()), id: \.element) { i, s in
                        HStack(spacing: 6) {
                            Circle().fill(color(i, s)).frame(width: 7, height: 7).accessibilityHidden(true)
                            Text(verbatim: s).font(.scaled(size: 12)).foregroundStyle(Theme.mutedForeground).lineLimit(1)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Theme.line))
    }
}
