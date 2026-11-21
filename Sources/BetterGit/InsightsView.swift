import SwiftUI
import BetterGitCore

/// What the factory costs and what it gets you, from the run ledger.
struct InsightsView: View {
    @Environment(AppState.self) private var state
    @State private var days = 30
    @State private var width: CGFloat = 0

    var body: some View {
        let s = Insights.summarize(state.jobRuns, days: days)
        PageScroll {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("Insights").font(.scaled(size: 20, weight: .semibold))
                    Text("What the factory costs and what it gets you").font(.scaled(size: 13)).foregroundStyle(Theme.dim)
                    Spacer()
                    SegmentedTabs(items: [(7, "7 days"), (30, "30 days"), (90, "90 days")], selection: $days)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 168), spacing: 12)], spacing: 12) {
                    KPITile(label: "Spend", value: MissionControlView.money(s.cost), note: "\(s.runs) runs", icon: "dollarsign.circle")
                    KPITile(label: "Cost per run", value: s.runs == 0 ? "–" : String(format: "$%.2f", s.avgCost), note: "average", icon: "divide.circle")
                    KPITile(label: "Posted to GitHub", value: s.finished == 0 ? "–" : "\(Int((s.postedRate * 100).rounded()))%", note: "of finished runs", icon: "paperplane")
                    KPITile(label: "Failed", value: s.runs == 0 ? "–" : "\(Int((s.failureRate * 100).rounded()))%", note: "\(s.failed) of \(s.runs)", tone: s.failureRate >= 0.4 ? Theme.warn : Theme.text, icon: "exclamationmark.triangle")
                    KPITile(label: "Busiest task", value: s.byKind.first?.kind.title ?? "–", note: s.byKind.first.map { "\($0.runs) runs" } ?? "", icon: "chart.bar")
                }
                Adaptive(width: width, breakpoint: 820, side: nil) {
                    Box(title: "Spend by task", icon: "chart.bar", trailing: AnyView(Text(MissionControlView.money(s.cost)).font(.scaled(size: 12)).foregroundStyle(Theme.faint))) {
                        if s.byKind.isEmpty { empty("No runs in this period.") } else {
                            let top = max(s.byKind.first?.cost ?? 1, 0.0001)
                            VStack(spacing: 10) {
                                ForEach(s.byKind, id: \.kind) { row in
                                    HStack(spacing: 12) {
                                        Text(row.kind.title).font(Theme.Font.body).frame(width: 130, alignment: .leading)
                                        ThinBar(value: row.cost / top, height: 6)
                                        Text(MissionControlView.money(row.cost)).font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.dim).frame(width: 56, alignment: .trailing)
                                    }
                                }
                            }.padding(13)
                        }
                    }
                } second: {
                    Box(title: "Runs and failures", icon: "waveform.path.ecg", trailing: AnyView(Text("weekly").font(.scaled(size: 12)).foregroundStyle(Theme.faint))) {
                        VStack(alignment: .leading, spacing: 8) {
                            WeeklyChart(weeks: s.weeks).frame(height: 150)
                            HStack(spacing: 16) {
                                Pill(text: "Runs", color: Theme.accent)
                                Pill(text: "Failed", color: Theme.warn)
                            }
                        }.padding(13)
                    }
                }
                Box(title: "What the numbers suggest", icon: "lightbulb", trailing: AnyView(Text("from the run ledger").font(.scaled(size: 12)).foregroundStyle(Theme.faint))) {
                    if s.suggestions.isEmpty { empty(s.runs < 5 ? "Suggestions appear once there are a few runs to learn from." : "Nothing stands out. The runs look healthy.") } else {
                        VStack(spacing: 0) {
                            ForEach(s.suggestions, id: \.self) { sg in
                                HStack(alignment: .top, spacing: 14) {
                                    Chip(text: tone(sg.tone), tone: sg.tone == .save ? .good : sg.tone == .fix ? .warn : .accent).frame(width: 52, alignment: .leading)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(sg.title).font(.scaled(size: 13, weight: .semibold))
                                        Text(sg.detail).font(.scaled(size: 12.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer(minLength: 8)
                                    Button(sg.tone == .fix ? "Open runs" : "Open Factory") { state.section = sg.tone == .fix ? .jobs : .factory }.buttonStyle(PrimerButtonStyle()).lineLimit(1).fixedSize()
                                }.padding(.horizontal, 16).padding(.vertical, 10)
                                .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
                            }
                        }
                    }
                }
            }.padding(20).frame(maxWidth: 1180, alignment: .leading).frame(maxWidth: .infinity, alignment: .top).measuredWidth($width)
        }.onAppear { state.loadJobs() }
    }

    private func tone(_ t: InsightsSummary.Suggestion.Tone) -> String { switch t { case .save: "Save"; case .fix: "Fix"; case .learn: "Learn" } }
    private func color(_ t: InsightsSummary.Suggestion.Tone) -> Color { switch t { case .save: Theme.good; case .fix: Theme.warn; case .learn: Theme.accent } }

    private func empty(_ t: String) -> some View { Text(t).font(.scaled(size: 12.5)).foregroundStyle(Theme.faint).frame(maxWidth: .infinity, alignment: .leading).padding(13) }
}

/// Runs per week as columns of dots, with the failed ones drawn beneath in amber.
struct WeeklyChart: View {
    let weeks: [InsightsSummary.Week]
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if weeks.isEmpty { Text("No runs yet").font(Theme.Font.caption).foregroundStyle(Theme.faint).frame(maxWidth: .infinity, maxHeight: .infinity) }
            else {
                DotMatrix(values: weeks.map { Double($0.runs) }, tone: Theme.accent, rows: 9)
                DotMatrix(values: weeks.map { Double($0.failed) }, tone: Theme.warn, rows: 3, dot: 4).frame(height: 18)
                HStack {
                    Text(weeks.first.map { $0.start.formatted(.dateTime.month(.abbreviated).day()) } ?? "").frame(maxWidth: .infinity, alignment: .leading)
                    Text(weeks.last.map { $0.start.formatted(.dateTime.month(.abbreviated).day()) } ?? "").frame(maxWidth: .infinity, alignment: .trailing)
                }.font(Theme.Font.mono).foregroundStyle(Theme.faint)
            }
        }
    }
}
