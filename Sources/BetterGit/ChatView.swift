import SwiftUI
import BetterGitCore

/// A conversation with an agent: the messages so far, what it is doing while you wait, and a box to ask the next thing.
/// Used for a pull request ("Ask about this PR") and for a job's result ("Refine this result").
struct ChatView: View {
    @Environment(AppState.self) private var state
    let key: String
    let subject: () -> ChatPrompts.Subject
    var pr: PullRequest? = nil
    var placeholder = "Ask an agent about this change…"
    var suggestions: [String] = ChatPrompts.prSuggestions
    /// Set for a job's result: the run whose result a revised reply can replace, and a way to run the job again with the note.
    var runID: String? = nil
    var rerun: ((String) -> Void)? = nil
    var maxTranscript: CGFloat = 340
    @State private var draft = ""
    @State private var showTranscript = true

    var body: some View {
        let thread = state.thread(key), busy = state.chatBusy[key]
        VStack(spacing: 0) {
            if !thread.messages.isEmpty || busy != nil {
                if showTranscript { transcript(thread, busy: busy) }
                HStack(spacing: 6) {
                    Button { showTranscript.toggle() } label: {
                        Label(showTranscript ? "Hide conversation" : "Show conversation · \(thread.messages.count)", systemImage: showTranscript ? "chevron.down" : "chevron.up")
                            .font(Theme.Font.caption)
                    }.buttonStyle(.plain).foregroundStyle(Theme.mutedForeground)
                    Spacer()
                    if busy == nil { Button { state.clearChat(key) } label: { Label("Clear", systemImage: "trash").font(Theme.Font.caption) }.buttonStyle(.plain).foregroundStyle(Theme.mutedForeground).help("Delete this conversation") }
                }.padding(.horizontal, 14).frame(height: 26)
            } else {
                FlowLayout(spacing: 6) {
                    ForEach(suggestions, id: \.self) { s in
                        Button { send(s) } label: {
                            Text(s).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).padding(.horizontal, 9).frame(height: 24)
                                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.input)).contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(!state.scanProvider.ready)
                    }
                }.padding(.horizontal, 14).padding(.top, 10)
            }
            composer(busy: busy != nil)
        }
        .background(Theme.card)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
        .onAppear { state.loadChats() }
    }

    // MARK: transcript

    private func transcript(_ thread: ChatThread, busy: String?) -> some View {
        let content = LazyVStack(alignment: .leading, spacing: 12) {
            ForEach(thread.messages) { m in bubble(m).id(m.id) }
            if let busy {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).tint(Theme.agent)
                    Text(busy).font(Theme.Font.mono).foregroundStyle(Theme.agent).lineLimit(1).truncationMode(.middle)
                }.id("busy")
            }
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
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

    @ViewBuilder private func bubble(_ m: ChatMessage) -> some View {
        if m.role == .user {
            HStack {
                Spacer(minLength: 40)
                Text(verbatim: m.text).font(Theme.Font.body).textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Theme.secondary, in: RoundedRectangle(cornerRadius: Theme.Radius.lg))
                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg).strokeBorder(Theme.border))
            }
        } else if m.isError {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").font(.scaled(size: 12)).foregroundStyle(Theme.warning).padding(.top, 2)
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: m.text).font(Theme.Font.body).foregroundStyle(Theme.foreground).fixedSize(horizontal: false, vertical: true)
                    if let q = lastQuestion(before: m) {
                        Button("Try again") { send(q, retry: m) }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .xs)).disabled(state.chatBusy[key] != nil)
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles").font(.scaled(size: 10)).foregroundStyle(Theme.agent)
                    Text("Agent").font(Theme.Font.micro).foregroundStyle(Theme.mutedForeground)
                    if let c = m.costUSD { Text(String(format: "$%.2f", c)).font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.faint) }
                }
                MarkdownView(text: m.text).font(.scaled(size: 13)).textSelection(.enabled)
                HStack(spacing: 10) {
                    Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(m.text, forType: .string) } label: { Label("Copy", systemImage: "doc.on.doc") }
                    if let runID, canReplace {
                        Button { state.useAsResult(runID, text: m.text) } label: { Label("Use as the result", systemImage: "arrow.triangle.2.circlepath") }
                            .help("Replace this job's result with this reply")
                    }
                }.font(Theme.Font.caption).buttonStyle(.plain).foregroundStyle(Theme.mutedForeground)
            }
        }
    }

    /// Only a text result can be swapped for a reply; a visual report is rebuilt by running the job again.
    private var canReplace: Bool { runID.flatMap { state.jobRun($0) }.map { !$0.isHTML } ?? false }

    private func lastQuestion(before m: ChatMessage) -> String? {
        let msgs = state.thread(key).messages
        guard let i = msgs.firstIndex(where: { $0.id == m.id }) else { return nil }
        return msgs[..<i].last(where: { $0.role == .user })?.text
    }

    // MARK: composer

    private func composer(busy: Bool) -> some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(placeholder, text: $draft, axis: .vertical).textFieldStyle(.plain).font(Theme.Font.body).lineLimit(1...6)
                .onSubmit { send(draft) }.disabled(busy)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.input))
            if let rerun, !draft.trimmingCharacters(in: .whitespaces).isEmpty, !busy {
                Button { rerun(draft); draft = "" } label: { Label("Run again with this", systemImage: "arrow.clockwise") }
                    .buttonStyle(PrimerButtonStyle(variant: .outline, size: .md)).help("Run the job again with this added to its instructions. This result is kept.")
            }
            Button { send(draft) } label: { Image(systemName: busy ? "ellipsis" : "arrow.up").font(.scaled(size: 12, weight: .bold)) }
                .buttonStyle(PrimerButtonStyle(variant: .default, size: .icon))
                .disabled(busy || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !state.scanProvider.ready)
                .help(state.scanProvider.ready ? "Send (Return). Shift-Return adds a line." : "Add an API key in Settings first")
        }.padding(12)
    }

    private func send(_ text: String, retry: ChatMessage? = nil) {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        if let retry { var t = state.thread(key); t.messages.removeAll { $0.id == retry.id }; if t.messages.last?.role == .user, t.messages.last?.text == q { t.messages.removeLast() }; state.chats[key] = t }
        state.sendChat(key, subject: subject(), pr: pr, question: q)
        if retry == nil { draft = "" }
        showTranscript = true
    }
}

/// "Ask about this PR" at the foot of a pull request panel.
struct PRChat: View {
    @Environment(AppState.self) private var state
    let pr: PullRequest
    var body: some View {
        ChatView(key: AppState.chatKey(pr: pr.number), subject: { .pullRequest }, pr: pr,
                 placeholder: "Ask an agent about \(Theme.prNumber(pr.number))…", suggestions: ChatPrompts.prSuggestions)
    }
}

/// "Refine this result" under a finished job: talk about it, or run it again with a note.
struct RunChat: View {
    @Environment(AppState.self) private var state
    let run: JobRun
    var body: some View {
        let pr = run.prNumber.flatMap { state.pullRequest($0) }
        ChatView(key: AppState.chatKey(run: run.id),
                 subject: { .result(title: run.label, output: run.isHTML ? ChatPrompts.plainText(fromHTML: run.output ?? "") : (run.output ?? "")) },
                 pr: pr, placeholder: "Refine this result, or ask about it…", suggestions: ChatPrompts.resultSuggestions, runID: run.id,
                 rerun: { note in state.rerun(run, pr: pr, note: note) }, maxTranscript: 300)
    }
}
