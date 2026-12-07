import SwiftUI
import ForkhandCore

/// Global settings. Today: the agent that scans pull requests, which endpoint it talks to, and what it may spend.
struct SettingsView: View {
    @Environment(AppState.self) private var state
    @State private var keyDraft = ""
    @State private var showKey = false
    @State private var filter = ""
    @State private var loadedDraft = false
    @State private var textOnly = true

    var body: some View {
        @Bindable var s = state
        PageScroll {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Settings").font(.scaled(size: 22, weight: .semibold))
                    Text("Agents").font(.scaled(size: 13)).foregroundStyle(Theme.dim)
                }
                appearance
                provider
                if state.scanKind == .endpoint { endpoint; modelPicker }
                scanning
                permissions
                Text("Keys are kept in your Keychain. Diffs are redacted for secrets before an agent sees them, and agents get read-only tools.")
                    .font(.scaled(size: 12)).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
            }
            .padding(20).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity, alignment: .top)
        }
        .background(Theme.bg)
        .onAppear {
            if !loadedDraft { keyDraft = state.scanKind == .endpoint ? state.scanKey : ""; loadedDraft = true }
            if state.scanKind == .endpoint, !keyDraft.isEmpty, state.availableModels.isEmpty, !Snapshot.active { Task { await state.fetchModels() } }
        }
        .onDisappear { commitKey() }
    }

    // MARK: sections

    private var appearance: some View {
        @Bindable var s = state
        return Box(title: "Appearance") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Match the Mac's light or dark setting", isOn: $s.followSystem).toggleStyle(.switch).font(Theme.Font.bodyStrong)
                Text("Switches between forkhand Light and forkhand Dark when macOS does. Pick a different theme below and it stays until the Mac changes.")
                    .font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
                Text("Theme").font(Theme.Font.bodyStrong)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 10)], alignment: .leading, spacing: 10) {
                    ForEach(AppTheme.allCases) { t in ThemeSwatch(theme: t, selected: t == s.theme) { s.theme = t } }
                }
                Text("GitHub's own themes. The colourblind themes mark added and removed with blue and orange in place of green and red.")
                    .font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
                Rectangle().fill(Theme.lineMuted).frame(height: 1).padding(.vertical, 4)
                HStack(spacing: 12) {
                    Text("Text size").font(Theme.Font.bodyStrong)
                    SegmentedTabs(items: [(0.86, "Small"), (Theme.defaultTextScale, "Default"), (1.08, "Large"), (1.2, "Largest")], selection: Binding(
                        get: { [0.86, Theme.defaultTextScale, 1.08, 1.2].min { abs($0 - s.textScale) < abs($1 - s.textScale) } ?? Theme.defaultTextScale }, set: { s.textScale = $0 }))
                    Text(verbatim: "\(Int((s.textScale / Theme.defaultTextScale * 100).rounded()))%").font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.faint)
                }
                Text("Applies to the whole app. ⌘+ and ⌘− zoom in steps; ⌘0 goes back to the default. Paths, numbers and code stay in a fixed-width font.").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground)
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var provider: some View {
        @Bindable var s = state
        return Box(title: "Where agents run") {
            VStack(alignment: .leading, spacing: 10) {
                Picker("", selection: $s.scanKind) {
                    ForEach(ScanProvider.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 320)
                Text(state.scanKind == .endpoint
                     ? "Claude Code runs against any Anthropic- or OpenAI-compatible endpoint you point it at: your own router, a hosted API, or a local server."
                     : "Uses the account the `claude` command is signed in to. Run `claude` in a terminal to sign in.")
                    .font(.scaled(size: 12.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var endpoint: some View {
        @Bindable var s = state
        return Box(title: "Endpoint") {
            VStack(alignment: .leading, spacing: 14) {
                field("Base URL") {
                    HStack(spacing: 8) {
                        TextField("https://router.inference.ai.exchange", text: $s.scanOrigin).textFieldStyle(.roundedBorder)
                        Menu {
                            Button("Liquid Inference") { preset("https://router.inference.ai.exchange", prefix: ScanProvider.defaultPrefix) }
                            Button("Anthropic") { preset("https://api.anthropic.com", prefix: "") }
                            Button("OpenAI") { preset("https://api.openai.com", prefix: "") }
                            Button("Ollama (local)") { preset("http://localhost:11434", prefix: "") }
                        } label: { Text("Presets") }.menuStyle(.borderlessButton).fixedSize()
                    }
                }
                field("API key") {
                    HStack(spacing: 8) {
                        Group {
                            if showKey { TextField("sk-liquid-… or sk-ant-…", text: $keyDraft) } else { SecureField("sk-liquid-… or sk-ant-…", text: $keyDraft) }
                        }.textFieldStyle(.roundedBorder).onSubmit { commitKey() }
                        Button { showKey.toggle() } label: { Image(systemName: showKey ? "eye.slash" : "eye") }.buttonStyle(.plain).foregroundStyle(Theme.dim)
                    }
                }
                HStack(spacing: 10) {
                    Button { commitKey(); Task { await state.fetchModels(origin: state.scanOrigin, key: keyDraft) } } label: {
                        if state.modelsLoading { ProgressView().controlSize(.small) } else { Label(state.availableModels.isEmpty ? "Connect and list models" : "Refresh models", systemImage: "arrow.clockwise") }
                    }.buttonStyle(PrimerButtonStyle(accent: state.availableModels.isEmpty)).disabled(state.modelsLoading)
                    status
                    Spacer(minLength: 0)
                }
                field("Data retention") {
                    Picker("", selection: $s.scanRetention) {
                        Text("Allowed").tag(ScanProvider.Retention.allowed)
                        Text("Zero retention only").tag(ScanProvider.Retention.none)
                        Text("Don't send").tag(ScanProvider.Retention.unset)
                    }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 420)
                    Text(retentionNote).font(.scaled(size: 12)).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
                }
                DisclosureGroup("Advanced") {
                    field("Model id prefix") {
                        TextField("cc.anthropic/", text: $s.scanModelPrefix).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                    }.padding(.top, 8)
                    Text("Added in front of the chosen model when the endpoint routes Claude Code by prefixed ids. Leave empty for Anthropic, OpenAI and most local servers.")
                        .font(.scaled(size: 12)).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
                }.font(.scaled(size: 12.5)).foregroundStyle(Theme.dim)
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var retentionNote: String {
        switch state.scanRetention {
        case .allowed: "Sends x-architect-retention: allowed, so any provider may take a scan. A guardrail on your key can still require zero retention; a request can't loosen it."
        case .none: "Sends x-architect-retention: none. Only providers that promise not to keep the prompt can take a scan."
        case .unset: "Sends no retention rule, so your key's defaults apply."
        }
    }

    @ViewBuilder private var status: some View {
        if let e = state.modelsError {
            Label(e, systemImage: "exclamationmark.triangle.fill").font(.scaled(size: 12)).foregroundStyle(Theme.warn).labelStyle(.titleAndIcon)
        } else if !state.availableModels.isEmpty {
            let when = state.modelsFetchedAt.map { " · " + $0.formatted(.relative(presentation: .named)) } ?? " · saved list"
            Label("\(state.availableModels.count) models\(when)", systemImage: "checkmark.circle.fill").font(.scaled(size: 12)).foregroundStyle(Theme.dim)
        }
    }

    private var modelPicker: some View {
        @Bindable var s = state
        let all = state.availableModels
        let pool = textOnly ? all.filter(\.isText) : all
        let shown = filter.isEmpty ? pool : pool.filter { $0.id.localizedCaseInsensitiveContains(filter) || ($0.name ?? "").localizedCaseInsensitiveContains(filter) }
        let hasKinds = all.contains { $0.modality != nil }
        return Box(title: "Model", count: all.isEmpty ? nil : pool.count) {
            VStack(alignment: .leading, spacing: 12) {
                field("Selected") {
                    TextField("model id", text: $s.scanModel).textFieldStyle(.roundedBorder)
                }
                if all.isEmpty {
                    Text("Connect to the endpoint to pick from its model list, or type a model id above.")
                        .font(.scaled(size: 12.5)).foregroundStyle(Theme.dim)
                } else {
                    HStack(spacing: 10) {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass").font(.scaled(size: 12)).foregroundStyle(Theme.faint)
                            TextField("Filter models", text: $filter).textFieldStyle(.plain).font(.scaled(size: 13))
                        }
                        .padding(.horizontal, 10).frame(height: 27)
                        .background(Theme.inset, in: RoundedRectangle(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
                        if hasKinds {
                            Picker("", selection: $textOnly) { Text("Text").tag(true); Text("All").tag(false) }
                                .pickerStyle(.segmented).labelsHidden().frame(width: 110)
                        }
                    }
                    modelList(shown)
                }
                if state.scanKind == .endpoint, state.scanProvider.fullModel != state.scanModel {
                    Text(verbatim: "Sent to the endpoint as \(state.scanProvider.fullModel)").font(.scaled(size: 12, design: .monospaced)).foregroundStyle(Theme.faint)
                }
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func modelList(_ models: [ModelInfo]) -> some View {
        if models.isEmpty {
            Text("No model matches.").font(.scaled(size: 12.5)).foregroundStyle(Theme.dim)
        } else if Snapshot.active {
            VStack(spacing: 0) { modelRows(Array(models.prefix(7))) }
                .clipShape(RoundedRectangle(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.lineMuted))
        } else {
            // Lazy: some endpoints list close to a thousand models.
            ScrollView { LazyVStack(spacing: 0) { modelRows(models) } }.frame(height: min(CGFloat(models.count) * 32 + 2, 280))
                .clipShape(RoundedRectangle(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.lineMuted))
        }
    }

    private func modelRows(_ models: [ModelInfo]) -> some View {
        ForEach(models) { m in
            let on = m.id == state.scanModel
            Button { state.scanModel = m.id } label: {
                HStack(spacing: 10) {
                    Image(systemName: on ? "largecircle.fill.circle" : "circle").font(.scaled(size: 13)).foregroundStyle(on ? Theme.accent : Theme.faint)
                    ModelIcon(model: m.id, size: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: m.title).font(.scaled(size: 13, weight: on ? .semibold : .regular)).foregroundStyle(Theme.text).lineLimit(1)
                        if let sub = Self.subtitle(m) { Text(verbatim: sub).font(.scaled(size: 11.5)).foregroundStyle(Theme.faint).lineLimit(1) }
                    }
                    Spacer(minLength: 8)
                    if m.isRouter { Text("picks for you").font(.scaled(size: 11.5)).foregroundStyle(Theme.accent) }
                    if m.supportsTools == false { Text("no tools").font(.scaled(size: 11.5)).foregroundStyle(Theme.warn).help("This model doesn't list tool use, which an agent needs.") }
                    if let n = m.providers { Text(verbatim: "\(n) provider\(n == 1 ? "" : "s")").font(.scaled(size: 11.5)).foregroundStyle(Theme.faint).frame(minWidth: 70, alignment: .trailing) }
                    if let p = m.outputPrice { Text(verbatim: String(format: p < 0.1 ? "$%.3f/M" : "$%.2f/M", p)).font(.scaled(size: 11.5).monospacedDigit()).foregroundStyle(Theme.faint).frame(minWidth: 58, alignment: .trailing).help("Cheapest live offer, per million generated tokens") }
                    if let c = m.contextLength { Text(verbatim: Self.tokens(c)).font(.scaled(size: 11.5).monospacedDigit()).foregroundStyle(Theme.faint).frame(minWidth: 44, alignment: .trailing) }
                    if m.modality != nil, m.modality != "text" { Text(verbatim: m.modality ?? "").font(.scaled(size: 11.5)).foregroundStyle(Theme.faint) }
                }
                .padding(.horizontal, 10).frame(height: Self.subtitle(m) != nil ? 40 : 32).frame(maxWidth: .infinity, alignment: .leading)
                .background(on ? Theme.rowSelected : Color.clear).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
    }

    private var permissions: some View {
        Box(title: "Permissions") {
            PermissionsEditor(permissions: Binding(get: { state.globalPermissions }, set: { state.globalPermissions = $0 }), scope: .app)
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var scanning: some View {
        @Bindable var s = state
        return Box(title: "PR scanning") {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("Scan open PRs with an agent in the background", isOn: $s.agentScanEnabled).toggleStyle(.switch)
                    .font(.scaled(size: 13))
                stepper("Newest PRs scanned automatically", value: $s.agentScanLimit, range: 1...40, step: 1, format: { "\($0)" })
                stepper("Spend limit per scan", value: Binding(get: { Int((state.agentScanBudget * 100).rounded()) }, set: { state.agentScanBudget = Double($0) / 100 }),
                        range: 10...500, step: 25, format: { String(format: "$%.2f", Double($0) / 100) })
                stepper("Time limit per scan", value: $s.agentScanTimeoutMinutes, range: 1...30, step: 1, format: { "\($0) min" })
                if state.agentSpend > 0 {
                    Text(verbatim: String(format: "$%.2f spent this session", state.agentSpend)).font(.scaled(size: 12).monospacedDigit()).foregroundStyle(Theme.faint)
                }
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: pieces

    private func field<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.scaled(size: 12, weight: .medium)).foregroundStyle(Theme.dim)
            content()
        }
    }

    private func stepper(_ title: String, value: Binding<Int>, range: ClosedRange<Int>, step: Int, format: @escaping (Int) -> String) -> some View {
        HStack {
            Text(title).font(.scaled(size: 13))
            Spacer(minLength: 12)
            Text(verbatim: format(value.wrappedValue)).font(.scaled(size: 13).monospacedDigit()).foregroundStyle(Theme.dim).frame(minWidth: 56, alignment: .trailing)
            Stepper("", value: value, in: range, step: step).labelsHidden()
        }
    }

    /// Who makes it and where it runs, when the endpoint says; otherwise the id if the title is a display name.
    static func subtitle(_ m: ModelInfo) -> String? {
        var parts: [String] = []
        if m.name != nil { parts.append(m.id) }
        if let c = m.creator { parts.append(c) }
        if let r = m.regions, !r.isEmpty { parts.append(r.joined(separator: ", ")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func tokens(_ n: Int) -> String { n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1_000_000) : n >= 1000 ? "\(n / 1000)k" : "\(n)" }

    private func preset(_ origin: String, prefix: String) {
        state.scanOrigin = origin
        state.scanModelPrefix = prefix
        state.availableModels = []
        state.modelsError = nil
    }

    private func commitKey() {
        let trimmed = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if loadedDraft, state.scanKind == .endpoint, trimmed != state.scanKey { state.scanKey = trimmed }
    }
}
