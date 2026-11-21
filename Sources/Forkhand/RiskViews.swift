import SwiftUI
import ForkhandCore

extension RiskTier {
    var color: Color { switch self { case .low: Theme.good; case .medium: Theme.warn; case .high: Theme.bad } }
}

/// A dot and a word. Hover for the main reasons.
struct RiskLabel: View {
    let risk: PRRisk?
    var scanning = false
    var body: some View {
        if let r = risk {
            HStack(spacing: 5) {
                Circle().fill(r.tier.color).frame(width: 6, height: 6).accessibilityHidden(true)
                Text(r.tier.title).foregroundStyle(r.tier == .low ? Theme.dim : Theme.text)
                if r.agent != nil { Image(systemName: "sparkle").font(.scaled(size: 8)).foregroundStyle(Theme.faint).accessibilityLabel("Read by an agent") }
                else if !r.unknown.isEmpty { Text("?").foregroundStyle(Theme.faint) }
            }
            .font(.scaled(size: 12)).fixedSize()
            .help(Self.tip(r))
        } else if scanning {
            ProgressView().controlSize(.mini)
        } else {
            Text("—").font(.scaled(size: 12)).foregroundStyle(Theme.faint)
        }
    }

    static func tip(_ r: PRRisk) -> String {
        var lines = ["\(r.tier.title) risk" + (r.agent != nil ? ", read by an agent" : ", from file signals only")]
        if let a = r.agent { lines.append(a.summary) }
        lines += r.signals.prefix(4).map { "\($0.points > 0 ? "+" : "")\($0.points)  \($0.title)" }
        lines += r.floors.prefix(2).map { "Needs a person: " + $0 }
        if !r.unknown.isEmpty { lines.append("Not checked: " + r.unknown.joined(separator: ", ")) }
        return lines.joined(separator: "\n")
    }
}

/// Why a pull request got its label: what the agent found, then every file-level point.
struct RiskCard: View {
    @Environment(AppState.self) private var state
    let number: Int
    @State private var posting = false

    var body: some View {
        let risk = state.prRisks[number]
        let pr = state.pullRequests.first { $0.number == number }
        let running = state.agentScanning.contains(number)
        if let r = risk {
            Box(title: "Risk", trailing: AnyView(HStack(spacing: 6) {
                Circle().fill(r.tier.color).frame(width: 7, height: 7).accessibilityHidden(true)
                Text(r.tier.title).font(.scaled(size: 12.5, weight: .semibold))
            })) {
                VStack(alignment: .leading, spacing: 12) {
                    agentSection(r, running: running, pr: pr)
                    ForEach(r.floors, id: \.self) { f in
                        row(icon: "hand.raised.fill", color: Theme.warn, title: "Needs a person", detail: f)
                    }
                    if let a = r.agent, a.riskTier < r.heuristicTier {
                        Text("File signals said \(r.heuristicTier.title.lowercased()); the agent read the code and lowered it one step.")
                            .font(.scaled(size: 12)).foregroundStyle(Theme.dim)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("File signals · \(r.score)").font(.scaled(size: 11.5, weight: .medium)).foregroundStyle(Theme.faint)
                        ForEach(r.signals, id: \.title) { s in
                            HStack(alignment: .top, spacing: 8) {
                                Text(verbatim: (s.points > 0 ? "+" : s.points < 0 ? "−" : "") + String(abs(s.points)))
                                    .font(.scaled(size: 12, weight: .medium, design: .monospaced))
                                    .foregroundStyle(s.points > 0 ? Theme.warn : Theme.good).frame(width: 32, alignment: .trailing)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(verbatim: s.title).font(.scaled(size: 12.5, weight: .semibold))
                                    Text(verbatim: s.detail).font(.scaled(size: 12)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                    if !r.unknown.isEmpty {
                        Text(verbatim: "Not checked, so not counted as safe: " + r.unknown.joined(separator: ", ") + ".")
                            .font(.scaled(size: 12)).foregroundStyle(Theme.faint)
                    }
                    footer
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if state.riskScanning {
            Box(title: "Risk") {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading the changed files…").font(.scaled(size: 12.5)).foregroundStyle(Theme.dim) }
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder private func agentSection(_ r: PRRisk, running: Bool, pr: PullRequest?) -> some View {
        if let a = r.agent {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkle").font(.scaled(size: 11)).foregroundStyle(Theme.dim).accessibilityHidden(true)
                    Text("Read by an agent").font(.scaled(size: 12.5, weight: .semibold))
                    Spacer(minLength: 8)
                    if let at = a.postedAt {
                        Text(verbatim: "Posted \(at.formatted(.relative(presentation: .named)))").font(.scaled(size: 12)).foregroundStyle(Theme.faint)
                    }
                    Button { posting = true } label: { Label(a.postedAt == nil ? "Post review…" : "Post again…", systemImage: "text.bubble") }
                        .buttonStyle(PrimerButtonStyle(accent: a.postedAt == nil)).help("Write these findings on the pull request as a review")
                    scanButton(title: "Rescan", running: running)
                }
                .sheet(isPresented: $posting) { PostReviewSheet(number: number, risk: r, verdict: a) }
                Text(verbatim: a.summary).font(.scaled(size: 12.5)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if a.behaviourChange { Text("Changes behaviour for existing callers or users.").font(.scaled(size: 12)).foregroundStyle(Theme.warn) }
                ForEach(a.findings, id: \.self) { f in
                    HStack(alignment: .top, spacing: 8) {
                        Circle().fill(f.level.color).frame(width: 6, height: 6).padding(.top, 5).frame(width: 16)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: f.title).font(.scaled(size: 12.5, weight: .semibold))
                            Text(verbatim: f.detail).font(.scaled(size: 12)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                            if let file = f.file, !file.isEmpty { Text(verbatim: file).font(.scaled(size: 11.5, design: .monospaced)).foregroundStyle(Theme.faint).lineLimit(1).truncationMode(.head) }
                        }
                    }
                }
                if !a.affected.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Affected").font(.scaled(size: 11.5, weight: .medium)).foregroundStyle(Theme.faint)
                        ForEach(a.affected, id: \.self) { Text(verbatim: $0).font(.scaled(size: 12, design: .monospaced)).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.head) }
                    }
                }
                HStack(spacing: 6) {
                    if let m = a.model { ModelLabel(model: m, size: 12, font: .scaled(size: 11.5)) }
                    Text(verbatim: [a.costUSD.map { String(format: "$%.2f", $0) },
                                    a.scannedAt.formatted(.relative(presentation: .named)), a.truncated ? "diff truncated" : nil]
                        .compactMap { $0 }.joined(separator: " · ")).font(.scaled(size: 11.5))
                }.foregroundStyle(Theme.faint)
            }
            Divider().overlay(Theme.lineMuted)
        } else {
            HStack(spacing: 8) {
                if running { ProgressView().controlSize(.small); Text("An agent is reading the diff and searching the repository…").font(.scaled(size: 12.5)).foregroundStyle(Theme.dim) }
                else if let e = state.lastAgentFailure[number] { Text(verbatim: e).font(.scaled(size: 12.5)).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true); Spacer(minLength: 8); scanButton(title: "Retry", running: false) }
                else if let e = state.agentScanError {
                    Text(verbatim: e).font(.scaled(size: 12.5)).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Settings") { state.section = .settings }.buttonStyle(PrimerButtonStyle(accent: true))
                    scanButton(title: "Retry", running: false)
                }
                else {
                    Text(state.agentScanEnabled && pr?.isDraft != true ? "Waiting for an agent scan. Showing file signals only." : "Not read by an agent yet. Showing file signals only.")
                        .font(.scaled(size: 12.5)).foregroundStyle(Theme.dim)
                    Spacer(minLength: 8)
                    scanButton(title: "Scan with agent", running: false)
                }
            }
            Divider().overlay(Theme.lineMuted)
        }
    }

    private func scanButton(title: String, running: Bool) -> some View {
        Button { state.agentScanError = nil; state.lastAgentFailure[number] = nil; Task { await state.scanWithAgent(number) } } label: {
            if running { ProgressView().controlSize(.mini) } else { Text(title) }
        }.buttonStyle(PrimerButtonStyle()).disabled(running)
    }

    private var footer: some View {
        @Bindable var s = state
        return HStack(spacing: 10) {
            Toggle("Scan new PRs with an agent", isOn: $s.agentScanEnabled).toggleStyle(.switch).controlSize(.mini)
                .font(.scaled(size: 11.5)).foregroundStyle(Theme.faint)
            Spacer(minLength: 6)
            Button { state.section = .settings } label: { Text(verbatim: state.scanKind == .endpoint ? "Agent settings ›" : "Claude account ›") }
                .buttonStyle(.plain).font(.scaled(size: 11.5)).foregroundStyle(Theme.accent)
            if state.agentSpend > 0 { Text(verbatim: String(format: "$%.2f this session", state.agentSpend)).font(.scaled(size: 11.5).monospacedDigit()).foregroundStyle(Theme.faint) }
        }
        .help("Each scan runs Claude Code read-only (Read, Grep, Glob) on the diff, with secrets removed. The newest 12 open PRs are scanned automatically.")
    }

    private func row(icon: String, color: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundStyle(color).font(.scaled(size: 12)).frame(width: 16).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.scaled(size: 12.5, weight: .semibold))
                Text(verbatim: detail).font(.scaled(size: 12)).foregroundStyle(Theme.dim)
            }
        }
    }
}


/// A preview of the review before it goes to GitHub. The text is editable; nothing is posted until the button is pressed.
struct PostReviewSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let number: Int
    let risk: PRRisk
    let verdict: AgentVerdict
    @State private var text = ""
    @State private var event: ReviewComposer.Event = .comment
    @State private var error: String?

    var body: some View {
        let busy = state.reviewPosting.contains(number)
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: "Post a review on \(Theme.prNumber(number))").font(.scaled(size: 15, weight: .semibold))
            Text("This is written on the pull request as a review from your GitHub account, and everyone who follows it will see it. Edit it first if you like.")
                .font(.scaled(size: 12.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text).font(.scaled(size: 12.5, design: .monospaced)).scrollContentBackground(.hidden)
                .padding(8).frame(minHeight: 260).background(Theme.inset, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.line))
            Picker("", selection: $event) { ForEach(ReviewComposer.Event.allCases, id: \.self) { Text($0.title).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 300)
            if event == .requestChanges {
                Text("Request changes blocks merging until you or the reviewer dismiss it. You can't request changes on your own PR.")
                    .font(.scaled(size: 12)).foregroundStyle(Theme.warn)
            }
            if let error { Text(verbatim: error).font(.scaled(size: 12.5)).foregroundStyle(Theme.bad).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(PrimerButtonStyle())
                Button {
                    Task {
                        error = await state.postReview(number: number, body: text, event: event)
                        if error == nil { dismiss() }
                    }
                } label: { if busy { ProgressView().controlSize(.small) } else { Text(verbatim: "Post to \(Theme.prNumber(number))") } }
                    .buttonStyle(PrimerButtonStyle(accent: true)).disabled(busy || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16).frame(width: 640)
        .onAppear { if text.isEmpty { text = ReviewComposer.body(risk: risk, verdict: verdict) } }
    }
}
