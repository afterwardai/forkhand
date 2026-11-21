import SwiftUI
import ForkhandCore

// Picking the account and model for one run or one chat, and starting a free-form chat with an agent on a pull request.

extension AppState {
    static let chatTemplateID = "chat"

    /// The OpenCode Zen key, in the Keychain like the other one. Read once per launch.
    var openCodeKey: String {
        get {
            if let k = cachedOpenCodeKey { return k }
            let k = KeychainStore.get("opencode-api-key") ?? ProcessInfo.processInfo.environment["OPENCODE_API_KEY"] ?? ""
            cachedOpenCodeKey = k
            return k
        }
        set { cachedOpenCodeKey = newValue; KeychainStore.set(newValue, for: "opencode-api-key") }
    }

    /// What Settings says: the choice a run gets when you don't pick one.
    var defaultAgent: AgentChoice {
        scanKind == .claude ? AgentChoice(source: .claude, model: "sonnet") : AgentChoice(source: .liquid, model: scanModel)
    }

    func provider(for choice: AgentChoice?) -> ScanProvider {
        guard let choice else { return scanProvider }
        let base = ScanProvider(kind: .endpoint, origin: scanOrigin, model: scanModel, apiKey: "", modelPrefix: scanModelPrefix, capUSD: agentScanBudget, retention: scanRetention)
        return choice.provider(base: base, liquidKey: scanKey, openCodeKey: openCodeKey)
    }

    /// The endpoint in Settings is Liquid Inference unless its address was changed.
    var endpointTitle: String { scanOrigin.contains("inference.ai.exchange") ? AgentChoice.Source.liquid.title : "API endpoint" }

    func fetchOpenCodeModels() async {
        guard !openCodeKey.isEmpty else { return }
        guard let list = try? await ModelCatalog.fetch(origin: AgentChoice.openCodeOrigin, apiKey: openCodeKey) else { return }
        openCodeModels = list
        if let d = try? JSONEncoder().encode(list) { UserDefaults.standard.set(d, forKey: "openCodeModelsCache") }
    }

    /// A chat is a job with no file behind it: what you wrote is the task.
    static func chatTemplate(_ run: JobRun) -> JobTemplate? {
        guard let info = run.custom, info.templateID == chatTemplateID else { return nil }
        return chatTemplate(message: run.task ?? "", onPR: info.scope == JobTemplate.Scope.pullRequest.rawValue, worktree: info.canEdit)
    }

    static func chatTemplate(message: String, onPR: Bool, worktree: Bool) -> JobTemplate {
        let lead = onPR ? "You are working with the person on this pull request." : "You are working with the person on this repository."
        let how = worktree ? "Do what they ask. When you change code, keep the change small and say what you changed and why."
                           : "Answer what they ask. Say exactly where in the code your answer comes from."
        return JobTemplate(id: chatTemplateID, name: "Chat", icon: "bubble.left.and.text.bubble.right", summary: "A conversation with an agent",
                           scope: onPR ? .pullRequest : .repository, instructions: "\(lead) \(how)\n\nThey wrote:\n\(message)", canEdit: worktree)
    }

    /// Starts a new chat with an agent. With a worktree it may edit, on its own branch from the pull request's head; without one it only reads.
    @discardableResult
    func startChat(_ message: String, pr: PullRequest?, worktree: Bool, agent: AgentChoice?) -> String? {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard provider(for: agent).ready else { toast(.warning, "Add an API key first", "This model's account needs one in Settings."); return nil }
        let t = Self.chatTemplate(message: text, onPR: pr != nil, worktree: worktree)
        let id = runJob(.custom, pr: pr, task: text, template: t, agent: agent)
        if let id, let agent { chatAgents[Self.chatKey(run: id)] = agent }
        return id
    }
}

/// The model menu: every account that is set up, with its models. Picking one changes it for this run or chat only.
struct AgentPicker: View {
    @Environment(AppState.self) private var state
    @Binding var selection: AgentChoice
    @State private var showKey = false
    @State private var keyDraft = ""

    var body: some View {
        let liquid = state.availableModels.filter { ($0.modality ?? "text") == "text" }
        let zen = state.openCodeModels.map(\.id).filter(AgentChoice.openCodeUsable)
        Menu {
            SwiftUI.Section(state.endpointTitle + (state.scanKey.isEmpty ? " · no key" : "")) {
                if liquid.isEmpty { item(.liquid, state.scanModel, state.scanModel) }
                ForEach(liquid.prefix(40)) { m in item(.liquid, m.id, m.name ?? m.id) }
            }
            SwiftUI.Section(AgentChoice.Source.claude.title) {
                ForEach(AgentChoice.claudeModels, id: \.id) { m in item(.claude, m.id, m.name) }
            }
            SwiftUI.Section(AgentChoice.Source.opencode.title + (state.openCodeKey.isEmpty ? " · no key" : "")) {
                if state.openCodeKey.isEmpty { Button("Add an OpenCode key…") { keyDraft = ""; showKey = true } }
                else {
                    ForEach(zen.isEmpty ? AgentChoice.openCodeFallback : zen, id: \.self) { id in item(.opencode, id, id) }
                    Button("Change the key…") { keyDraft = ""; showKey = true }
                }
            }
        } label: {
            HStack(spacing: 5) {
                // A menu label draws an image at its own size, so the mark used here is one already scaled.
                if let maker = ModelMaker.of(selection.model), let img = ModelIcon.menuImage(maker) { Image(nsImage: img) } else { Image(systemName: "cpu").font(.scaled(size: 10)).accessibilityHidden(true) }
                Text(verbatim: selection.short).font(Theme.Font.mono).lineLimit(1)
            }
        }
        .menuStyle(.borderlessButton).fixedSize()
        .help("\(selection.source == .liquid ? state.endpointTitle : selection.source.title) · \(selection.model). Applies to this conversation only.")
        .task { if state.openCodeModels.isEmpty { await state.fetchOpenCodeModels() } }
        .popover(isPresented: $showKey, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 10) {
                Text("OpenCode Zen key").font(Theme.Font.bodyStrong)
                Text("Kept in your Keychain. Sent only to opencode.ai.").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground)
                SecureField("sk-…", text: $keyDraft).textFieldStyle(.roundedBorder).frame(width: 300).onSubmit { saveKey() }
                HStack {
                    Spacer()
                    Button("Cancel") { showKey = false }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm))
                    Button("Save") { saveKey() }.buttonStyle(PrimerButtonStyle(accent: true)).disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }.padding(12)
        }
    }

    private func saveKey() {
        let k = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return }
        state.openCodeKey = k; showKey = false
        Task { await state.fetchOpenCodeModels() }
    }

    private func item(_ source: AgentChoice.Source, _ id: String, _ name: String) -> some View {
        let c = AgentChoice(source: source, model: id)
        return Button { selection = c } label: {
            // Menus draw images at their own size, so the mark is scaled first.
            if let maker = ModelMaker.of(id), let img = ModelIcon.menuImage(maker) { Label { Text(verbatim: (c == selection ? "✓ " : "") + name) } icon: { Image(nsImage: img) } }
            else { Text(verbatim: (c == selection ? "✓ " : "") + name) }
        }
    }
}
