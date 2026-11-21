import SwiftUI
import ForkhandCore

/// The messages of a conversation with an agent, and what it is doing while you wait. Shown on its own under a pull request, and at the end of a
/// run's thread, after the agent's own steps, so a run reads as one conversation.
struct ChatMessages: View {
    @Environment(AppState.self) private var state
    let key: String
    let subject: () -> ChatPrompts.Subject
    var pr: PullRequest? = nil
    var runID: String? = nil
    @State private var openSteps: Set<String> = []
    @State private var copied: String?

    var body: some View {
        let thread = state.thread(key), busy = state.chatBusy[key]
        LazyVStack(alignment: .leading, spacing: 12) {
            ForEach(thread.messages) { m in bubble(m).id(m.id) }
            if let live = state.chatLive[key], busy != nil { LiveReplyView(live: live).id("live") }
            if let busy {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).tint(Theme.agent)
                    Text(busy).font(Theme.Font.mono).foregroundStyle(Theme.agent).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Button("Stop") { state.stopChat(key) }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .xs)).help("Stop this reply (Esc)")
                }.id("busy")
            }
        }
    }

    @ViewBuilder private func bubble(_ m: ChatMessage) -> some View {
        if m.role == .user {
            VStack(alignment: .trailing, spacing: 4) {
                HStack {
                    Spacer(minLength: 40)
                    Text(verbatim: m.text).font(Theme.Font.body).textSelection(.enabled)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Theme.accentFill, in: RoundedRectangle(cornerRadius: Theme.Radius.lg))
                }
                // What you can do with a message you sent: the same four things, always in the same place.
                HStack(spacing: 10) {
                    Text(verbatim: Ago.short(m.at) == "now" ? "just now" : Ago.short(m.at) + " ago").font(Theme.Font.caption).foregroundStyle(Theme.faint)
                    action("arrow.clockwise", "Ask this again") { resend(m.text) }.disabled(state.chatBusy[key] != nil)
                    action("pencil", "Edit: put it back in the box, and take it and what followed out of the thread") { edit(m) }.disabled(state.chatBusy[key] != nil)
                    action(copied == m.id ? "checkmark" : "doc.on.doc", "Copy") { copy(m.text); flash(m.id) }
                    action("trash", "Remove this message and its reply") { remove(m) }.disabled(state.chatBusy[key] != nil)
                }.padding(.trailing, 2)
            }
        } else if m.isError {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").font(.scaled(size: 12)).foregroundStyle(Theme.warning).padding(.top, 2).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: m.text).font(Theme.Font.body).foregroundStyle(Theme.foreground).fixedSize(horizontal: false, vertical: true)
                    if let q = lastQuestion(before: m) {
                        Button("Try again") { retry(q, replacing: m) }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .xs)).disabled(state.chatBusy[key] != nil)
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Circle().fill(Theme.agent).frame(width: 6, height: 6).accessibilityHidden(true)
                    Text("Agent").font(Theme.Font.micro).foregroundStyle(Theme.mutedForeground)
                    if let model = m.model { ModelLabel(model: model, size: 12).foregroundStyle(Theme.faint) }
                    if let c = m.costUSD { Text(String(format: "$%.2f", c)).font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.faint) }
                    Text(verbatim: m.at.formatted(date: .omitted, time: .shortened)).font(Theme.Font.mono).foregroundStyle(Theme.faint)
                }
                if let steps = m.steps, !steps.isEmpty {
                    let n = steps.filter { $0.kind == .tool }.count, thought = steps.contains { $0.kind == .thought }
                    Button { if openSteps.contains(m.id) { openSteps.remove(m.id) } else { openSteps.insert(m.id) } } label: {
                        HStack(spacing: 5) {
                            Image(systemName: openSteps.contains(m.id) ? "chevron.down" : "chevron.right").font(.scaled(size: 8, weight: .semibold)).accessibilityHidden(true)
                            Text(verbatim: (thought ? "Thought" : "Worked") + (n > 0 ? (thought ? " and made " : ": ") + "\(n) tool call\(n == 1 ? "" : "s")" : thought ? "" : " it out"))
                        }.font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).contentShape(Rectangle())
                    }.buttonStyle(.plain).help("Show what the agent thought and did before answering")
                    if openSteps.contains(m.id) { StepList(steps: steps).padding(.leading, 4) }
                }
                MarkdownView(text: m.text).font(.scaled(size: 13)).textSelection(.enabled)
                HStack(spacing: 12) {
                    Button { copy(m.text); flash(m.id) } label: { Label(copied == m.id ? "Copied" : "Copy", systemImage: copied == m.id ? "checkmark" : "doc.on.doc") }
                    if let q = lastQuestion(before: m) {
                        Button { retry(q, replacing: m) } label: { Label("Answer again", systemImage: "arrow.clockwise") }.disabled(state.chatBusy[key] != nil)
                            .help("Ask the same question again and replace this reply")
                    }
                    if let runID, canReplace {
                        Button { state.useAsResult(runID, text: m.text) } label: { Label("Use as the result", systemImage: "arrow.triangle.2.circlepath") }
                            .help("Replace this job's result with this reply")
                    }
                }.font(Theme.Font.caption).buttonStyle(.plain).foregroundStyle(Theme.mutedForeground)
            }
        }
    }

    private func copy(_ text: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }

    private func action(_ icon: String, _ help: String, _ perform: @escaping () -> Void) -> some View {
        Button(action: perform) { Image(systemName: icon).font(.scaled(size: 11)).frame(width: 18, height: 18).contentShape(Rectangle()).accessibilityLabel(help) }
            .buttonStyle(.plain).foregroundStyle(Theme.mutedForeground).help(help)
    }

    private func flash(_ id: String) {
        copied = id
        Task { try? await Task.sleep(for: .seconds(1.5)); if copied == id { copied = nil } }
    }

    /// Takes a message and everything after it out of the thread and puts its words back in the box, to change and send again.
    private func edit(_ m: ChatMessage) {
        var t = state.thread(key)
        guard let i = t.messages.firstIndex(where: { $0.id == m.id }) else { return }
        t.messages.removeSubrange(i...)
        state.chats[key] = t
        state.chatEdit[key] = m.text
    }

    /// Removes a message you sent, and the reply to it.
    private func remove(_ m: ChatMessage) {
        var t = state.thread(key)
        guard let i = t.messages.firstIndex(where: { $0.id == m.id }) else { return }
        let end = (i + 1 < t.messages.count && t.messages[i + 1].role == .assistant) ? i + 1 : i
        t.messages.removeSubrange(i...end)
        state.chats[key] = t
    }

    /// Only a text result can be swapped for a reply; a visual report is rebuilt by running the job again.
    private var canReplace: Bool { runID.flatMap { state.jobRun($0) }.map { !$0.isHTML } ?? false }

    private func lastQuestion(before m: ChatMessage) -> String? {
        let msgs = state.thread(key).messages
        guard let i = msgs.firstIndex(where: { $0.id == m.id }) else { return nil }
        return msgs[..<i].last(where: { $0.role == .user })?.text
    }

    private func resend(_ q: String) { state.sendChat(key, subject: subject(), pr: pr, question: q, agent: runID.flatMap { state.jobRun($0)?.agent }) }

    /// Asks the question again in place of a reply: the reply and its question are removed first, so the thread doesn't repeat itself.
    private func retry(_ q: String, replacing m: ChatMessage) {
        var t = state.thread(key)
        t.messages.removeAll { $0.id == m.id }
        if t.messages.last?.role == .user, t.messages.last?.text == q { t.messages.removeLast() }
        state.chats[key] = t
        resend(q)
    }
}

/// A conversation with an agent: the messages so far and a box to write the next one.
/// Under a pull request it is the whole chat. On a run its messages sit in the run's thread (`showsTranscript: false`) and this is the box below it.
struct ChatView: View {
    @Environment(AppState.self) private var state
    let key: String
    let subject: () -> ChatPrompts.Subject
    var pr: PullRequest? = nil
    var placeholder = "Ask an agent about this change…"
    var suggestions: [String] = ChatPrompts.prSuggestions
    /// Set for a job's result: the run whose result a revised reply can replace, and a way to have the agent act on a message.
    var runID: String? = nil
    var rerun: ((String) -> Void)? = nil
    var maxTranscript: CGFloat = 340
    var showsTranscript = true
    @State private var draft = ""
    @State private var showTranscript = true
    @State private var acting = false
    @FocusState private var focused: Bool

    var body: some View {
        let thread = state.thread(key), busy = state.chatBusy[key]
        VStack(spacing: 0) {
            if showsTranscript, !thread.messages.isEmpty || busy != nil {
                if showTranscript { transcript(thread, busy: busy) }
                HStack(spacing: 6) {
                    Button { showTranscript.toggle() } label: {
                        Label(showTranscript ? "Hide conversation" : "Show conversation · \(thread.messages.count)", systemImage: showTranscript ? "chevron.down" : "chevron.up").font(Theme.Font.caption)
                    }.buttonStyle(.plain).foregroundStyle(Theme.mutedForeground)
                    Spacer()
                }.padding(.horizontal, 14).frame(height: 23)
            } else if thread.messages.isEmpty && busy == nil && draft.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(suggestions, id: \.self) { s in
                        Button { send(s) } label: {
                            Text(s).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).padding(.horizontal, 9).frame(height: 24)
                                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.input)).contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(!state.scanProvider.ready)
                    }
                }.padding(.horizontal, 14).padding(.top, 10).frame(maxWidth: .infinity, alignment: .leading)
            }
            helper
            composer(busy: busy != nil)
            footer(thread)
        }
        .background(Theme.card)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
        .onAppear { state.loadChats() }
    }

    private func transcript(_ thread: ChatThread, busy: String?) -> some View {
        let content = ChatMessages(key: key, subject: subject, pr: pr, runID: runID).padding(12).frame(maxWidth: .infinity, alignment: .leading)
        return Group {
            if Snapshot.active { content.frame(maxHeight: maxTranscript, alignment: .top).clipped() }
            else {
                ScrollViewReader { proxy in
                    ScrollView { content }.frame(maxHeight: maxTranscript)
                        .onChange(of: thread.messages.count) { _, _ in withAnimation { proxy.scrollTo(busy == nil ? thread.messages.last?.id : "busy", anchor: .bottom) } }
                        .onChange(of: busy == nil) { _, _ in proxy.scrollTo(thread.messages.last?.id, anchor: .bottom) }
                        .onAppear { proxy.scrollTo(thread.messages.last?.id, anchor: .bottom) }
                }
            }
        }
    }

    // MARK: commands and file mentions

    private struct Command: Identifiable { let id: String; let help: String; let run: () -> Void }

    /// What you can type after a slash. Only the ones that apply here are offered.
    private var commands: [Command] {
        var c = [Command]()
        if rerun != nil {
            c.append(.init(id: "/act", help: "The agent does what you write next, in the run's worktree") { acting = true; draft = "" })
            c.append(.init(id: "/ask", help: "The agent only answers; it changes nothing") { acting = false; draft = "" })
            c.append(.init(id: "/retry", help: "Run this job again as it is") { rerun?(""); draft = "" })
        }
        if let runID, state.jobRun(runID)?.status == .running { c.append(.init(id: "/stop", help: "Stop the run") { state.stopRun(runID); draft = "" }) }
        if state.chatBusy[key] != nil { c.append(.init(id: "/stop", help: "Stop this reply") { state.stopChat(key); draft = "" }) }
        c.append(.init(id: "/copy", help: "Copy the agent's last reply") {
            if let last = state.thread(key).messages.last(where: { $0.role == .assistant && !$0.isError }) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(last.text, forType: .string) }
            draft = ""
        })
        c.append(.init(id: "/clear", help: "Delete this conversation") { state.clearChat(key); draft = "" })
        if let n = pr?.number { c.append(.init(id: "/pr", help: "Open the pull request") { state.openPR(n); draft = "" }) }
        return c
    }

    private var matchingCommands: [Command] {
        guard draft.hasPrefix("/"), !draft.contains(" ") else { return [] }
        return commands.filter { $0.id.hasPrefix(draft.lowercased()) }
    }

    /// The word being typed, when it starts with @: the start of a file's name.
    private var mention: String? {
        guard let last = draft.split(separator: " ", omittingEmptySubsequences: false).last, last.hasPrefix("@") else { return nil }
        return String(last.dropFirst()).lowercased()
    }

    /// Files worth naming: the ones this pull request changes.
    private var mentionFiles: [String] {
        guard let m = mention, let n = pr?.number else { return [] }
        let files = (state.prDetails[n]?.files.map(\.path) ?? [])
        let hits = m.isEmpty ? files : files.filter { $0.lowercased().contains(m) }
        return Array(hits.sorted { ($0.lowercased().hasSuffix(m) ? 0 : 1, $0.count) < ($1.lowercased().hasSuffix(m) ? 0 : 1, $1.count) }.prefix(7))
    }

    private func insert(file: String) {
        var words = draft.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        if !words.isEmpty { words.removeLast() }
        draft = (words + ["`\(file)`"]).joined(separator: " ") + " "
    }

    @ViewBuilder private var helper: some View {
        let cmds = matchingCommands, files = mentionFiles
        if !cmds.isEmpty || !files.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(cmds) { c in
                    Button(action: c.run) {
                        HStack(spacing: 10) {
                            Text(c.id).font(Theme.Font.mono).foregroundStyle(Theme.info).frame(width: 64, alignment: .leading)
                            Text(c.help).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).lineLimit(1)
                            Spacer()
                        }.padding(.horizontal, 12).frame(height: 25).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                ForEach(files, id: \.self) { f in
                    Button { insert(file: f) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "doc").font(.scaled(size: 10)).foregroundStyle(Theme.faint).accessibilityHidden(true)
                            Text(verbatim: f).font(Theme.Font.mono).foregroundStyle(Theme.foreground).lineLimit(1).truncationMode(.head)
                            Spacer()
                        }.padding(.horizontal, 12).frame(height: 23).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            .padding(.vertical, 4).background(Theme.popover, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
            .padding(.horizontal, 12).padding(.top, 8)
        }
    }

    // MARK: composer

    private func composer(busy: Bool) -> some View {
        let running = runID.flatMap { state.jobRun($0) }?.status == .running
        return HStack(alignment: .bottom, spacing: 8) {
            if rerun != nil {
                SegmentedTabs(items: [(false, "Ask"), (true, "Act")], selection: $acting)
                    .help(acting ? "The agent does what you write, in this run's worktree, as a new attempt of the same task." : "The agent answers and changes nothing.")
            }
            PromptField(text: $draft, placeholder: acting ? "Tell the agent what to do next…" : placeholder, minLines: 1, maxLines: 8, focus: $focused) { submit() }
                .onChange(of: state.chatEdit[key]) { _, text in if let text { draft = text; state.chatEdit[key] = nil; focused = true } }
                .disabled(busy && !draft.hasPrefix("/"))
                .onKeyPress(.upArrow) {
                    // Up in an empty box brings back what you last wrote.
                    guard draft.isEmpty, let last = state.thread(key).messages.last(where: { $0.role == .user }) else { return .ignored }
                    draft = last.text; return .handled
                }
                .onKeyPress(.tab) {
                    if let f = mentionFiles.first { insert(file: f); return .handled }
                    if let c = matchingCommands.first { draft = c.id; return .handled }
                    return .ignored
                }
                .onKeyPress(.escape) {
                    if busy { state.stopChat(key); return .handled }
                    if !draft.isEmpty { draft = ""; return .handled }
                    return .ignored
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(focused ? Theme.ring : Theme.input))
            if busy || running {
                Button { if busy { state.stopChat(key) } else if let runID { state.stopRun(runID) } } label: { Image(systemName: "stop.fill").font(.scaled(size: 11, weight: .bold)).accessibilityLabel(busy ? "Stop this reply" : "Stop the run") }
                    .buttonStyle(PrimerButtonStyle(variant: .destructive, size: .icon)).help(busy ? "Stop this reply (Esc)" : "Stop the run")
            } else {
                Button { submit() } label: { Image(systemName: acting ? "hammer.fill" : "arrow.up").font(.scaled(size: 12, weight: .bold)).accessibilityLabel(acting ? "Have the agent do this" : "Send") }
                    .buttonStyle(PrimerButtonStyle(variant: acting ? .agent : .default, size: .icon))
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !state.provider(for: agent).ready)
                    .help(state.provider(for: agent).ready ? (acting ? "Have the agent do this (Return)" : "Send (Return). Shift-Return adds a line.") : "Add an API key in Settings first")
            }
        }.padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 6)
    }

    /// One quiet line under the box: which model answers (click to change), what this conversation has cost, and the keys.
    private func footer(_ thread: ChatThread) -> some View {
        let cost = thread.messages.reduce(0) { $0 + ($1.costUSD ?? 0) }
        return HStack(spacing: 10) {
            AgentPicker(selection: Binding(get: { agent }, set: { state.chatAgents[key] = $0 }))
            if cost > 0 { Text(String(format: "$%.2f in this chat", cost)).font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.faint) }
            Spacer(minLength: 4)
            Text("/ commands   @ files   ↑ last message").font(Theme.Font.caption).foregroundStyle(Theme.faint).lineLimit(1)
        }.padding(.horizontal, 14).padding(.bottom, 8)
    }

    /// Who answers here: what you picked for this conversation, else what the run used, else Settings.
    private var agent: AgentChoice { state.chatAgents[key] ?? runID.flatMap { state.jobRun($0)?.agent } ?? state.defaultAgent }

    private func submit() {
        if let c = matchingCommands.first, draft.hasPrefix("/") { c.run(); return }
        if acting, let rerun {
            let note = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !note.isEmpty else { return }
            // What you asked goes in the thread, so the conversation shows why the next attempt started.
            var t = state.thread(key); t.messages.append(ChatMessage(role: .user, text: note)); state.chats[key] = t
            rerun(note); draft = ""
            return
        }
        send(draft)
    }

    private func send(_ text: String) {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, state.chatBusy[key] == nil else { return }
        state.sendChat(key, subject: subject(), pr: pr, question: q, agent: agent)
        draft = ""
        showTranscript = true
    }
}

/// "Ask about this PR" on a pull request's page.
struct PRChat: View {
    @Environment(AppState.self) private var state
    let pr: PullRequest
    var body: some View {
        ChatView(key: AppState.chatKey(pr: pr.number), subject: { .pullRequest }, pr: pr,
                 placeholder: "Ask an agent about \(Theme.prNumber(pr.number))…", suggestions: ChatPrompts.prSuggestions)
    }
}

extension RunChat {
    static func subject(_ run: JobRun) -> ChatPrompts.Subject {
        .result(title: run.label, output: run.isHTML ? ChatPrompts.plainText(fromHTML: run.output ?? "") : (run.output ?? ""))
    }
}

/// The message box of a run's thread: ask about the result, or have the agent act on what you write. The messages themselves are in the thread above it.
struct RunChat: View {
    @Environment(AppState.self) private var state
    @Environment(\.showRun) private var showRun
    let run: JobRun
    var body: some View {
        let pr = run.prNumber.flatMap { state.pullRequest($0) }
        ChatView(key: AppState.chatKey(run: run.id), subject: { RunChat.subject(run) },
                 pr: pr, placeholder: "Ask about this run…", suggestions: ChatPrompts.resultSuggestions, runID: run.id,
                 rerun: run.external != nil ? nil : { note in
                     // The next attempt opens where this one is shown, so the conversation carries on in front of you.
                     // A run that only reads (a review, a scan) cannot make changes however it is asked, so acting on it starts a chat in its own
                     // worktree on the pull request's branch, given the run's findings and what you asked.
                     let id: String?
                     if !run.writes, pr != nil {
                         let findings = run.isHTML ? ChatPrompts.plainText(fromHTML: run.output ?? "") : (run.output ?? "")
                         let task = "\(note)\n\nThis is the result of \"\(run.label)\" to work from. Make the changes it calls for:\n\(String(findings.prefix(12_000)))"
                         id = state.startChat(task, pr: pr, worktree: true, agent: state.chatAgents[AppState.chatKey(run: run.id)])
                     } else {
                         id = state.rerun(run, pr: pr, note: note.isEmpty ? nil : note, agent: state.chatAgents[AppState.chatKey(run: run.id)])
                     }
                     guard let id else { return }
                     state.chatAgents[AppState.chatKey(run: id)] = state.chatAgents[AppState.chatKey(run: run.id)]
                     if let showRun { showRun(id) } else if state.activeView != nil { state.openRun(id) }
                 }, showsTranscript: false)
    }
}
