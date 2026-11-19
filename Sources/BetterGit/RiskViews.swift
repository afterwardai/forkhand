import SwiftUI
import BetterGitCore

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
                Circle().fill(r.tier.color).frame(width: 6, height: 6)
                Text(r.tier.title).foregroundStyle(r.tier == .low ? Theme.dim : Theme.text)
                if r.agent != nil { Image(systemName: "sparkle").font(.system(size: 8)).foregroundStyle(Theme.faint) }
                else if !r.unknown.isEmpty { Text("?").foregroundStyle(Theme.faint) }
            }
            .font(.system(size: 12)).fixedSize()
            .help(Self.tip(r))
        } else if scanning {
            ProgressView().controlSize(.mini)
        } else {
            Text("—").font(.system(size: 12)).foregroundStyle(Theme.faint)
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

    var body: some View {
        let risk = state.prRisks[number]
        let pr = state.pullRequests.first { $0.number == number }
        let running = state.agentScanning.contains(number)
        if let r = risk {
            Box(title: "Risk", trailing: AnyView(HStack(spacing: 6) {
                Circle().fill(r.tier.color).frame(width: 7, height: 7)
                Text(r.tier.title).font(.system(size: 12.5, weight: .semibold))
            })) {
                VStack(alignment: .leading, spacing: 12) {
                    agentSection(r, running: running, pr: pr)
                    ForEach(r.floors, id: \.self) { f in
                        row(icon: "hand.raised.fill", color: Theme.warn, title: "Needs a person", detail: f)
                    }
                    if let a = r.agent, a.riskTier < r.heuristicTier {
                        Text("File signals said \(r.heuristicTier.title.lowercased()); the agent read the code and lowered it one step.")
                            .font(.system(size: 12)).foregroundStyle(Theme.dim)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("FILE SIGNALS · \(r.score)").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.faint).tracking(0.6)
                        ForEach(r.signals, id: \.title) { s in
                            HStack(alignment: .top, spacing: 8) {
                                Text(verbatim: (s.points > 0 ? "+" : s.points < 0 ? "−" : "") + String(abs(s.points)))
                                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                                    .foregroundStyle(s.points > 0 ? Theme.warn : Theme.good).frame(width: 32, alignment: .trailing)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(verbatim: s.title).font(.system(size: 12.5, weight: .semibold))
                                    Text(verbatim: s.detail).font(.system(size: 12)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                    if !r.unknown.isEmpty {
                        Text(verbatim: "Not checked, so not counted as safe: " + r.unknown.joined(separator: ", ") + ".")
                            .font(.system(size: 12)).foregroundStyle(Theme.faint)
                    }
                    footer
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if state.riskScanning {
            Box(title: "Risk") {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading the changed files…").font(.system(size: 12.5)).foregroundStyle(Theme.dim) }
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder private func agentSection(_ r: PRRisk, running: Bool, pr: PullRequest?) -> some View {
        if let a = r.agent {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkle").font(.system(size: 11)).foregroundStyle(Theme.dim)
                    Text("Read by an agent").font(.system(size: 12.5, weight: .semibold))
                    Spacer(minLength: 8)
                    scanButton(title: "Rescan", running: running)
                }
                Text(verbatim: a.summary).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if a.behaviourChange { Text("Changes behaviour for existing callers or users.").font(.system(size: 12)).foregroundStyle(Theme.warn) }
                ForEach(a.findings, id: \.self) { f in
                    HStack(alignment: .top, spacing: 8) {
                        Circle().fill(f.level.color).frame(width: 6, height: 6).padding(.top, 5).frame(width: 16)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: f.title).font(.system(size: 12.5, weight: .semibold))
                            Text(verbatim: f.detail).font(.system(size: 12)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                            if let file = f.file, !file.isEmpty { Text(verbatim: file).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Theme.faint).lineLimit(1).truncationMode(.head) }
                        }
                    }
                }
                if !a.affected.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("AFFECTED").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.faint).tracking(0.6)
                        ForEach(a.affected, id: \.self) { Text(verbatim: $0).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.head) }
                    }
                }
                Text(verbatim: [a.model.map { $0.replacingOccurrences(of: "claude-", with: "") }, a.costUSD.map { String(format: "$%.2f", $0) },
                                a.scannedAt.formatted(.relative(presentation: .named)), a.truncated ? "diff truncated" : nil]
                    .compactMap { $0 }.joined(separator: " · ")).font(.system(size: 11.5)).foregroundStyle(Theme.faint)
            }
            Divider().overlay(Theme.lineMuted)
        } else {
            HStack(spacing: 8) {
                if running { ProgressView().controlSize(.small); Text("An agent is reading the diff and searching the repository…").font(.system(size: 12.5)).foregroundStyle(Theme.dim) }
                else if let e = state.lastAgentFailure[number] { Text(verbatim: e).font(.system(size: 12.5)).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true); Spacer(minLength: 8); scanButton(title: "Retry", running: false) }
                else if let e = state.agentScanError {
                    Text(verbatim: e).font(.system(size: 12.5)).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Settings") { state.showScanSettings = true }.buttonStyle(PrimerButtonStyle(accent: true))
                    scanButton(title: "Retry", running: false)
                }
                else {
                    Text(state.agentScanEnabled && pr?.isDraft != true ? "Waiting for an agent scan. Showing file signals only." : "Not read by an agent yet. Showing file signals only.")
                        .font(.system(size: 12.5)).foregroundStyle(Theme.dim)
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
                .font(.system(size: 11.5)).foregroundStyle(Theme.faint)
            Spacer(minLength: 6)
            Button { state.showScanSettings = true } label: { Text(verbatim: state.scanKind.rawValue + " ›") }
                .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(Theme.accent)
            if state.agentSpend > 0 { Text(verbatim: String(format: "$%.2f this session", state.agentSpend)).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.faint) }
        }
        .help("Each scan runs Claude Code read-only (Read, Grep, Glob) on the diff, with secrets removed. The newest 12 open PRs are scanned automatically.")
        .sheet(isPresented: $s.showScanSettings) { ScanSettingsSheet() }
    }

    private func row(icon: String, color: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundStyle(color).font(.system(size: 12)).frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12.5, weight: .semibold))
                Text(verbatim: detail).font(.system(size: 12)).foregroundStyle(Theme.dim)
            }
        }
    }
}


/// Which endpoint the scanning agent uses. The key goes to the Keychain, never to a file or a command line.
struct ScanSettingsSheet: View {
    @Environment(AppState.self) private var state
    @State private var kind: ScanProvider.Kind = .liquid
    @State private var origin = ""
    @State private var model = ""
    @State private var key = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Agent scan settings").font(.system(size: 15, weight: .semibold))
            Picker("Run scans on", selection: $kind) {
                ForEach(ScanProvider.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            if kind == .liquid {
                field("Router", $origin, "https://router.inference.ai.exchange")
                field("Model", $model, "architect.auto")
                VStack(alignment: .leading, spacing: 4) {
                    Text("API key").font(.system(size: 12)).foregroundStyle(Theme.dim)
                    SecureField("lq_…", text: $key).textFieldStyle(.roundedBorder)
                }
                Text("Claude Code runs against the router with this key and the cc.anthropic/ model id. Use a workspace with a credit limit, since every open PR gets a scan. The key is kept in your Keychain.")
                    .font(.system(size: 12)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Uses the account the `claude` command is signed in to. Run `claude` in a terminal to sign in.")
                    .font(.system(size: 12)).foregroundStyle(Theme.dim)
            }
            HStack {
                Spacer()
                Button("Cancel") { state.showScanSettings = false }.buttonStyle(PrimerButtonStyle())
                Button("Save") { save() }.buttonStyle(PrimerButtonStyle(accent: true))
            }
        }
        .padding(20).frame(width: 440)
        .onAppear { kind = state.scanKind; origin = state.scanOrigin; model = state.scanModel; key = state.scanKey }
    }

    private func field(_ label: String, _ text: Binding<String>, _ prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 12)).foregroundStyle(Theme.dim)
            TextField(prompt, text: text).textFieldStyle(.roundedBorder)
        }
    }

    private func save() {
        state.scanKind = kind
        state.scanOrigin = origin.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? ScanProvider.defaultOrigin : origin.trimmingCharacters(in: CharacterSet(charactersIn: "/ \n"))
        state.scanModel = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? ScanProvider.defaultModel : model.trimmingCharacters(in: .whitespacesAndNewlines)
        state.scanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        state.agentScanError = nil
        state.showScanSettings = false
        Task { await state.scanWithAgents() }
    }
}
