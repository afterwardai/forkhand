import SwiftUI
import ForkhandCore

/// What the agent was asked, what it said it did, and whether the evidence agrees. Read from local transcripts only.
struct IntentCard: View {
    let sessions: [AgentSession]
    let loading: Bool
    /// The PR's changed files, when the card sits on a PR; lets the evidence compare intent to diff.
    var prFiles: [String]? = nil
    var heading = "Intent"
    /// For commits: the match is by time, so it says "probably".
    var approximate = false

    @State private var expanded = false

    var body: some View {
        if loading && sessions.isEmpty {
            Box(title: heading) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading agent sessions on this Mac…").font(.scaled(size: 12.5)).foregroundStyle(Theme.dim)
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if let s = sessions.first {
            let evidence = prFiles.map { IntentEvidence.build(sessions: sessions, prFiles: $0) } ?? []
            Box(title: approximate ? "Probably written in this session" : heading, count: sessions.count > 1 ? sessions.count : nil,
                trailing: AnyView(Text("local").font(.scaled(size: 11)).foregroundStyle(Theme.faint)
                    .help("Read from ~/.claude/projects on this Mac. Secrets are redacted and nothing is uploaded."))) {
                VStack(alignment: .leading, spacing: 12) {
                    if !evidence.isEmpty { evidenceList(evidence) }
                    section("Asked") { Text(verbatim: s.goal.isEmpty ? "—" : s.goal).lineLimit(expanded ? nil : 5) }
                    if !s.outcome.isEmpty { section("Agent said") { Text(verbatim: s.outcome).lineLimit(expanded ? nil : 6) } }
                    meta(s)
                    if !s.filesEdited.isEmpty { files(s) }
                    if sessions.count > 1 { others }
                    if s.goal.count > 280 || s.outcome.count > 360 {
                        Button(expanded ? "Show less" : "Show more") { expanded.toggle() }.buttonStyle(.plain)
                            .font(.scaled(size: 12)).foregroundStyle(Theme.accent)
                    }
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if !loading {
            Box(title: heading) {
                let e = prFiles.map { IntentEvidence.build(sessions: [], prFiles: $0) } ?? []
                VStack(alignment: .leading, spacing: 8) {
                    if let first = e.first { evidenceList([first]) }
                    else { Text("No agent session found for this.").font(.scaled(size: 12.5)).foregroundStyle(Theme.dim) }
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func evidenceList(_ items: [EvidenceItem]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(items, id: \.title) { e in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: icon(e.level)).foregroundStyle(color(e.level)).font(.scaled(size: 12.5)).frame(width: 16).accessibilityLabel(e.level == .good ? "Good" : e.level == .warn ? "Warning" : "Info")
                    VStack(alignment: .leading, spacing: 1) {
                        Text(e.title).font(.scaled(size: 12.5, weight: .semibold))
                        Text(verbatim: e.detail.replacingOccurrences(of: "`", with: "")).font(.scaled(size: 12)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func icon(_ l: EvidenceItem.Level) -> String {
        switch l { case .good: "checkmark.circle.fill"; case .info: "info.circle"; case .warn: "exclamationmark.triangle.fill" }
    }
    private func color(_ l: EvidenceItem.Level) -> Color {
        switch l { case .good: Theme.good; case .info: Theme.dim; case .warn: Theme.warn }
    }

    private func section<C: View>(_ label: String, @ViewBuilder _ body: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.scaled(size: 11.5, weight: .medium)).foregroundStyle(Theme.faint)
            body().font(.scaled(size: 12.5)).foregroundStyle(Theme.text).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func meta(_ s: AgentSession) -> some View {
        let model = s.models.first.map { $0.replacingOccurrences(of: "claude-", with: "") }
        var parts: [String] = []
        parts.append(Self.duration(s.duration))
        parts.append("\(s.userTurns) prompt\(s.userTurns == 1 ? "" : "s")")
        parts.append("\(s.toolCallTotal) tool calls")
        if s.tokens.total > 0 { parts.append(Self.compact(s.tokens.total) + " tokens") }
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if let model { ModelLabel(model: model, size: 12, font: .scaled(size: 12)) }
                Text(verbatim: parts.joined(separator: " · ")).font(.scaled(size: 12))
            }.foregroundStyle(Theme.dim)
            if s.tests.runs > 0 {
                HStack(spacing: 5) {
                    Image(systemName: s.tests.lastResult == .failed ? "xmark.circle.fill" : s.tests.lastResult == .passed ? "checkmark.circle.fill" : "questionmark.circle")
                        .foregroundStyle(s.tests.lastResult == .failed ? Theme.bad : s.tests.lastResult == .passed ? Theme.good : Theme.dim).accessibilityLabel(s.tests.lastResult == .failed ? "Last run failed" : s.tests.lastResult == .passed ? "Last run passed" : "No result yet")
                    Text(verbatim: "Tests ran \(s.tests.runs)×" + (s.tests.failedRuns > 0 ? ", \(s.tests.failedRuns) failed" : "")).foregroundStyle(Theme.dim)
                }.font(.scaled(size: 12))
            }
        }
    }

    private func files(_ s: AgentSession) -> some View {
        section("Edited \(s.filesEdited.count) file\(s.filesEdited.count == 1 ? "" : "s")") {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(s.filesEdited.prefix(expanded ? 60 : 6), id: \.self) { f in
                    Text(verbatim: f).font(.scaled(size: 12, design: .monospaced)).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.head)
                }
                if !expanded && s.filesEdited.count > 6 {
                    Text(verbatim: "+\(s.filesEdited.count - 6) more").font(.scaled(size: 12)).foregroundStyle(Theme.faint)
                }
            }
        }
    }

    private var others: some View {
        section("Also") {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(sessions.dropFirst().prefix(4), id: \.id) { o in
                    Text(verbatim: "\(o.displayTitle) · \(o.end.formatted(date: .abbreviated, time: .shortened))")
                        .font(.scaled(size: 12)).foregroundStyle(Theme.dim).lineLimit(1)
                }
            }
        }
    }

    static func duration(_ t: TimeInterval) -> String {
        let m = Int(t / 60)
        if m < 1 { return "under a minute" }
        if m < 60 { return "\(m) min" }
        let h = m / 60
        return h < 24 ? "\(h) h \(m % 60) min" : "\(h / 24) d"
    }

    static func compact(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1_000_000) : n >= 1000 ? "\(n / 1000)k" : "\(n)"
    }
}
