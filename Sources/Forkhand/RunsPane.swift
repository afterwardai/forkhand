import SwiftUI
import ForkhandCore

private struct ShowRunKey: EnvironmentKey { static let defaultValue: ((String) -> Void)? = nil }
extension EnvironmentValues {
    /// Set by a page that shows runs inside itself: a new attempt started from a run's chat is shown there instead of opening a view.
    var showRun: ((String) -> Void)? { get { self[ShowRunKey.self] } set { self[ShowRunKey.self] = newValue } }
}

/// The agent work on one pull request: every run and chat in a list on the left, and the selected one's own page beside it, with its
/// conversation, changes and commits. "New chat" starts a conversation with an agent, with or without a worktree, on the model you pick.
struct RunsWorkspace: View {
    @Environment(AppState.self) private var state
    let pr: PullRequest
    let viewID: UUID
    /// In a narrow pane: the list of runs on top, the chosen one under it.
    var stacked = false
    @State private var selected: String?
    @State private var composing = Snapshot.composing
    @AppStorage("runsListWidth") private var listWidth = 248.0

    private var list: [JobRun] { state.jobRuns.filter { $0.prNumber == pr.number } }

    var body: some View {
        let runs = list
        let shown = composing ? nil : runs.first { $0.id == selected } ?? runs.first
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            if stacked {
                sidebar(runs, shown: shown?.id).frame(height: min(CGFloat(runs.count) * 46 + 52, 190)).clipped()
                Rectangle().fill(Theme.line).frame(height: 1)
            } else {
                sidebar(runs, shown: shown?.id).frame(width: listWidth)
                Rectangle().fill(Theme.line).frame(width: 1)
            }
            Group {
                if let shown { JobResultView(run: shown).id(shown.id) }
                else { NewChatPane(pr: pr, viewID: viewID, hasRuns: !runs.isEmpty) { show($0) } }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.showRun, { show($0) })
        }
    }

    private func show(_ id: String) { selected = id; composing = false }

    private func sidebar(_ runs: [JobRun], shown: String?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { composing = true } label: {
                HStack(spacing: 8) {
                    Image(systemName: "square.and.pencil").font(.scaled(size: 12)).accessibilityHidden(true)
                    Text("New chat").font(Theme.Font.bodyStrong)
                    Spacer()
                }
                .padding(.horizontal, 10).frame(height: 29)
                .background(shown == nil ? Theme.accentFill : Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(shown == nil ? Theme.ring : Theme.input))
                .contentShape(Rectangle())
            }.buttonStyle(.plain).padding(10).help("Start a conversation with an agent about this pull request")
            Rectangle().fill(Theme.lineMuted).frame(height: 1)
            if runs.isEmpty {
                Text("Nothing has run here yet. Chats and jobs you start are listed here.").font(Theme.Font.caption).foregroundStyle(Theme.faint).padding(10)
                Spacer(minLength: 0)
            } else if Snapshot.active {
                VStack(spacing: 0) { ForEach(runs.prefix(12)) { row($0, on: $0.id == shown) } }
                Spacer(minLength: 0)
            } else {
                ScrollView { LazyVStack(spacing: 0) { ForEach(runs) { row($0, on: $0.id == shown) } } }
            }
        }
        .background(Theme.card)
    }

    private func row(_ r: JobRun, on: Bool) -> some View {
        let chat = r.custom?.templateID == AppState.chatTemplateID || r.external != nil
        return Button { if NSEvent.modifierFlags.contains(.command) { state.openRun(r.id, from: viewID) } else { show(r.id) } } label: {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: r.icon).font(.scaled(size: 11)).foregroundStyle(on ? Theme.agent : Theme.mutedForeground).frame(width: 16).padding(.top, 2).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: chat ? r.title : r.label).font(Theme.Font.body.weight(on ? .semibold : .regular)).foregroundStyle(Theme.foreground).lineLimit(1)
                    HStack(spacing: 6) {
                        Circle().fill(tone(r.status)).frame(width: 6, height: 6).accessibilityHidden(true)
                        Text(verbatim: r.status == .running ? r.external.flatMap { Harness.named($0.tool) }.map { "In " + $0.name } ?? word(r.status) : word(r.status)).foregroundStyle(Theme.mutedForeground).lineLimit(1)
                        if r.writes { Image(systemName: "arrow.triangle.branch").font(.scaled(size: 9)).foregroundStyle(Theme.faint).help("Works in its own worktree").accessibilityLabel("Works in its own worktree") }
                        if let m = r.agent?.model ?? r.model { ModelLabel(model: m, size: 11, font: Theme.Font.caption).foregroundStyle(Theme.faint) }
                        Spacer(minLength: 2)
                        Text(verbatim: Self.ago(r.startedAt)).foregroundStyle(Theme.faint).fixedSize()
                    }.font(Theme.Font.caption)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(on ? Theme.accentFill : .clear)
            .overlay(alignment: .leading) { if on { Rectangle().fill(Theme.agent).frame(width: 2) } }
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Show this run. Hold ⌘ to add it to Views.")
        .contextMenu {
            Button("Open as a view") { state.openRun(r.id, from: viewID) }
            if r.status == .running { Button("Stop") { state.stopRun(r.id) } }
        }
    }

    private func tone(_ s: JobRun.Status) -> Color {
        switch s { case .running: Theme.agent; case .done: Theme.success; case .failed: Theme.danger; case .queued: Theme.faint; case .awaitingApproval: Theme.warn }
    }
    private func word(_ s: JobRun.Status) -> String {
        switch s { case .running: "Running"; case .done: "Done"; case .failed: "Failed"; case .queued: "Queued"; case .awaitingApproval: "Needs you" }
    }
    static func ago(_ d: Date) -> String {
        let s = Int(Date.now.timeIntervalSince(d))
        return s < 60 ? "now" : s < 3600 ? "\(s / 60)m" : s < 86_400 ? "\(s / 3600)h" : "\(s / 86_400)d"
    }
}

/// The page for a chat that hasn't started: what to ask, whether the agent may edit, and which model answers. The ready-made jobs sit under it.
struct NewChatPane: View {
    @Environment(AppState.self) private var state
    let pr: PullRequest
    let viewID: UUID
    let hasRuns: Bool
    let started: (String) -> Void
    @State private var draft = ""
    @State private var worktree = false
    @State private var agent: AgentChoice?
    /// Where the chat runs: "" is here, with our own agent; otherwise the id of a tool on this Mac.
    @State private var place = ""
    @State private var opening = false
    @FocusState private var focused: Bool

    private var choice: AgentChoice { agent ?? state.defaultAgent }

    var body: some View {
        let tool = Harness.named(place).flatMap { t in state.harnesses.first { $0.id == t.id } }
        let ready = tool != nil || state.provider(for: choice).ready
        let empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "New chat on \(Theme.prNumber(pr.number))").font(.scaled(size: 17, weight: .semibold))
                Text(verbatim: pr.title).font(Theme.Font.body).foregroundStyle(Theme.mutedForeground).lineLimit(1)
            }
            VStack(alignment: .leading, spacing: 0) {
                TextField(worktree ? "What should the agent change?" : "What do you want to know?", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain).font(Theme.Font.body).lineLimit(3...10).focused($focused)
                    .onSubmit { send() }
                    .padding(10)
                Rectangle().fill(Theme.lineMuted).frame(height: 1)
                HStack(spacing: 12) {
                    SegmentedTabs(items: [(false, "Read only"), (true, "In a worktree")], selection: $worktree)
                    if tool == nil { AgentPicker(selection: Binding(get: { choice }, set: { agent = $0 })) }
                    Spacer(minLength: 4)
                    if let tool {
                        Button { send() } label: { Label("Open in \(tool.name)", systemImage: "arrow.up.forward.app") }
                            .buttonStyle(PrimerButtonStyle(accent: true)).disabled(empty || opening)
                            .help("Opens \(tool.name) on this task. It runs there, under your \(tool.name) account.")
                    } else {
                        Button { send() } label: { Label(worktree ? "Start" : "Ask", systemImage: worktree ? "hammer.fill" : "arrow.up") }
                            .buttonStyle(PrimerButtonStyle(variant: worktree ? .agent : .default)).disabled(empty || !ready)
                            .help(ready ? "Start the chat (Return)" : "This model's account needs a key first")
                    }
                }.padding(.horizontal, 10).padding(.vertical, 6)
            }
            .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.lg))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg).strokeBorder(focused ? Theme.ring : Theme.input))
            if !state.harnesses.isEmpty {
                HStack(spacing: 10) {
                    Text("Run in").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground)
                    SegmentedTabs(items: [("", "forkhand")] + state.harnesses.map { ($0.id, $0.name) }, selection: $place)
                }
            }
            if let tool {
                Text(tool.style == .terminal
                     ? "\(tool.name) opens in a terminal window with this task\(worktree ? ", in its own worktree" : ", in your checkout"). It uses your \(tool.name) account and settings. You are told here when it commits and when it exits."
                     : "\(tool.name) opens on \(worktree ? "a new worktree" : "your checkout") and the task is copied to your clipboard to paste. It uses your \(tool.name) account. You are told here when it commits; mark it done when you are finished.")
                    .font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
            } else {
            Text(worktree
                 ? "The agent gets its own worktree on a new branch from this pull request's head. It may edit and commit there. Nothing is pushed until you push it."
                 : "The agent reads the pull request and the repository and answers. It changes nothing.")
                .font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
            }
            if !ready {
                Text(choice.source == .opencode ? "Add an OpenCode key from the model menu to use this model." : choice.source == .liquid ? "Add an API key in Settings to use this model." : "")
                    .font(Theme.Font.caption).foregroundStyle(Theme.warn)
            }
            JobBar(pr: pr, drawerID: viewID, onRun: started).clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card))
            Spacer(minLength: 0)
        }
        .padding(22).frame(maxWidth: 720, alignment: .leading).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear { focused = true }
        .task { await state.detectHarnesses() }
    }

    private func send() {
        if let tool = state.harnesses.first(where: { $0.id == place }) {
            let text = draft
            opening = true
            Task { defer { opening = false }; if let id = await state.handOff(text, pr: pr, worktree: worktree, to: tool) { draft = ""; started(id) } }
            return
        }
        guard let id = state.startChat(draft, pr: pr, worktree: worktree, agent: agent) else { return }
        draft = ""; started(id)
    }
}
