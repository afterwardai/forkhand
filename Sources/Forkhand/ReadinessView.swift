import SwiftUI
import ForkhandCore

/// How well this repository lets an agent work without a person, read from its files.
struct ReadinessView: View {
    @Environment(AppState.self) private var state
    @State private var width: CGFloat = 0

    var body: some View {
        PageScroll {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("Readiness").font(.scaled(size: 20, weight: .semibold))
                    Text("How well this repository lets an agent work without a person").font(.scaled(size: 13)).foregroundStyle(Theme.dim)
                    Spacer()
                    if state.readinessScanning { ProgressView().controlSize(.small) }
                    Button("Rescan") { state.scanReadiness() }.buttonStyle(PrimerButtonStyle()).disabled(state.readinessScanning)
                }
                if let r = state.readiness { content(r) }
                else {
                    Text(state.readinessScanning ? "Reading the repository…" : "Press Rescan to score this repository.").font(.scaled(size: 13)).foregroundStyle(Theme.dim).padding(.top, 20)
                }
            }.padding(20).frame(maxWidth: 1180, alignment: .leading).frame(maxWidth: .infinity, alignment: .top).measuredWidth($width)
        }
        .task(id: state.repo?.url.path ?? "") { if state.readiness == nil, !Snapshot.active { state.scanReadiness() } }
    }

    @ViewBuilder private func content(_ r: ReadinessReport) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 168), spacing: 12)], spacing: 12) {
            KPITile(label: "Level", value: "\(r.level) of 5", note: "agent readiness", icon: "gauge.with.needle")
            KPITile(label: "Checks passed", value: "\(r.categories.map(\.passed).reduce(0, +))", note: "of \(r.categories.map { $0.checks.count }.reduce(0, +))", icon: "checkmark.circle")
            KPITile(label: "Progress", value: "\(Int((r.progress * 100).rounded()))%", note: "of all checks", icon: "chart.line.uptrend.xyaxis") { ThinBar(value: r.progress) }
        }
        Adaptive(width: width, breakpoint: 980, side: nil) {
            Box(title: "Category breakdown", icon: "list.bullet.rectangle", trailing: AnyView(Text("\(state.repoDisplayName) · level \(r.level)").font(.scaled(size: 12)).foregroundStyle(Theme.faint))) {
                VStack(spacing: 0) { ForEach(r.categories) { c in category(c) } }.padding(.vertical, 4)
            }.frame(maxWidth: width == 0 || width >= 980 ? 560 : .infinity)
        } second: {
            VStack(spacing: 16) {
                Box(title: "Level over time", icon: "chart.xyaxis.line", trailing: AnyView(Text("each scan").font(.scaled(size: 12)).foregroundStyle(Theme.faint))) {
                    LevelChart(points: state.readinessHistory).frame(height: 150).padding(13)
                }
                Box(title: "To reach level \(min(5, r.level + 1))", icon: "flag") {
                    let steps = r.nextSteps(4)
                    if steps.isEmpty { Text("Every check passes.").font(.scaled(size: 12.5)).foregroundStyle(Theme.faint).padding(13).frame(maxWidth: .infinity, alignment: .leading) }
                    VStack(spacing: 0) {
                        ForEach(Array(steps.enumerated()), id: \.offset) { _, st in
                            HStack(spacing: 10) {
                                Circle().fill(Theme.warn).frame(width: 7, height: 7).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(st.check).font(.scaled(size: 12.5)).lineLimit(1)
                                    Text(st.category).font(.scaled(size: 11.5)).foregroundStyle(Theme.faint)
                                }
                                Spacer(minLength: 8)
                                Button("Create task") { state.runJob(.implement, pr: nil, task: "Make this repository more ready for agents: \(st.check.lowercased()) (\(st.category.lowercased())). Add only what is missing."); state.section = .jobs }
                                    .buttonStyle(PrimerButtonStyle()).lineLimit(1).fixedSize().disabled(!state.scanProvider.ready)
                            }.padding(.horizontal, 16).padding(.vertical, 6)
                        }
                    }
                }
            }
        }
    }

    private func category(_ c: ReadinessReport.Category) -> some View {
        HStack(spacing: 12) {
            Text(c.title).font(.scaled(size: 12.5)).frame(width: 190, alignment: .leading)
            HStack(spacing: 3) {
                ForEach(0..<5, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 2).fill(i < c.level ? (c.level <= 2 ? Theme.warn : Theme.accent) : Theme.raised).frame(height: 6)
                }
            }
            Text("Level \(c.level)").font(.scaled(size: 12)).foregroundStyle(c.level <= 2 ? Theme.warn : Theme.faint).frame(width: 58, alignment: .trailing)
        }.padding(.horizontal, 16).padding(.vertical, 6)
        .help(c.checks.map { ($0.passed ? "✓ " : "✗ ") + $0.title }.joined(separator: "\n"))
    }
}

struct LevelChart: View {
    let points: [AppState.ReadinessPoint]
    var body: some View { GeometryReader { g in chart(g.size) } }

    private func chart(_ size: CGSize) -> some View {
        func pt(_ i: Int, _ l: Int) -> CGPoint {
            CGPoint(x: points.count <= 1 ? size.width / 2 : size.width * CGFloat(i) / CGFloat(points.count - 1), y: size.height * (1 - CGFloat(l - 1) / 4) * 0.9 + 4)
        }
        var path = Path()
        for (i, q) in points.enumerated() { i == 0 ? path.move(to: pt(i, q.level)) : path.addLine(to: pt(i, q.level)) }
        return ZStack {
            ForEach(1...5, id: \.self) { l in
                Rectangle().fill(Theme.lineMuted).frame(height: 1).position(x: size.width / 2, y: pt(0, l).y)
                Text("\(l)").font(.scaled(size: 10)).foregroundStyle(Theme.faint).position(x: 6, y: pt(0, l).y - 8)
            }
            path.stroke(Theme.accent, lineWidth: 2.2)
            ForEach(Array(points.enumerated()), id: \.offset) { i, q in Circle().fill(Theme.accent).frame(width: 7, height: 7).position(pt(i, q.level)) }
            if points.count <= 1 { Text("Rescan on another day to see a trend").font(.scaled(size: 11.5)).foregroundStyle(Theme.faint).position(x: size.width / 2, y: size.height - 6) }
        }
    }
}
