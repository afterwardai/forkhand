import SwiftUI
import ForkhandCore

/// An agent's run as a terminal-agent transcript: its words as paragraphs, each tool call as one line with a short result under it, thinking folded to a line,
/// quiet runs of reading folded into a summary, and, while it works, the words as they are written and a status line.
/// One piece of the transcript. They are built from the run's events and each is drawn as a row of its own, so a long run builds only the rows in view.
enum TranscriptBlock: Identifiable {
    case started(JobEvent)
    case text(JobEvent)
    case thought(JobEvent)
    case tool(call: JobEvent, result: JobEvent?)
    /// Three or more reads and searches in a row, folded.
    case explore([(call: JobEvent, result: JobEvent?)])
    var id: String {
        switch self {
        case .started(let e), .text(let e), .thought(let e): e.id
        case .tool(let c, _): c.id
        case .explore(let g): "x-" + (g.first?.call.id ?? "")
        }
    }

    private static let quiet: Set<String> = ["Read", "Grep", "Glob", "LS", "NotebookRead"]

    static func build(_ events: [JobEvent]) -> [TranscriptBlock] {
        var out: [TranscriptBlock] = []
        var i = 0
        var pending: [(call: JobEvent, result: JobEvent?)] = []
        func flush() {
            if pending.count >= 3 { out.append(.explore(pending)) } else { out += pending.map { .tool(call: $0.call, result: $0.result) } }
            pending = []
        }
        while i < events.count {
            let e = events[i]
            switch e.kind {
            case .tool:
                var result: JobEvent?
                if i + 1 < events.count, events[i + 1].kind == .toolResult, events[i + 1].lane == e.lane { result = events[i + 1]; i += 1 }
                if quiet.contains(e.title) { pending.append((e, result)) } else { flush(); out.append(.tool(call: e, result: result)) }
            case .toolResult: break
            case .said: flush(); out.append(.text(e))
            case .thought: flush(); out.append(.thought(e))
            case .started: flush(); out.append(.started(e))
            case .partial: break
            }
            i += 1
        }
        flush()
        return out
    }
}

/// One row of the transcript.
struct TranscriptRow: View {
    @Environment(AppState.self) private var state
    let run: JobRun
    let block: TranscriptBlock
    let isLast: Bool
    let working: Bool
    @State private var open: Set<String> = []

    var body: some View {
        blockView(block, isLast: isLast, working: working)
            .padding(.horizontal, 16).padding(.vertical, 5).frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: pieces

    @ViewBuilder private func blockView(_ b: TranscriptBlock, isLast: Bool, working: Bool) -> some View {
        switch b {
        case .started(let e):
            Text(verbatim: e.text).font(.scaled(size: 12)).foregroundStyle(Theme.faint)
        case .text(let e):
            bullet(Theme.foreground) { textBody(e) }
        case .thought(let e):
            thought(e)
        case .tool(let call, let result):
            toolLine(call, result, running: working && isLast && result == nil)
        case .explore(let group):
            explore(group, running: working && isLast)
        }
    }

    private func bullet<C: View>(_ color: Color, @ViewBuilder _ content: () -> C) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("●").font(.scaled(size: 8)).foregroundStyle(color).frame(width: 10).accessibilityHidden(true)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func textBody(_ e: JobEvent) -> some View {
        let plain = JobStream.readable(e.text)
        if plain != e.text, !open.contains(e.id) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: plain).font(.scaled(size: 13)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                Button("Show the data") { open.insert(e.id) }.buttonStyle(.plain).font(.scaled(size: 11.5)).foregroundStyle(Theme.accent)
            }
        } else {
            let long = e.text.count > 1800 && !open.contains(e.id)
            VStack(alignment: .leading, spacing: 4) {
                MarkdownView(text: long ? String(e.text.prefix(1800)) + "…" : e.text).font(.scaled(size: 13))
                if e.text.count > 1800 { toggle(e.id, more: "Show all \(e.text.count) characters") }
            }
        }
    }

    private func thought(_ e: JobEvent) -> some View {
        let shown = open.contains(e.id)
        let first = String(e.text.split(separator: "\n").first ?? "").prefix(140)
        return Button { toggleOpen(e.id) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("✻").font(.scaled(size: 11)).foregroundStyle(Theme.faint).frame(width: 10).accessibilityHidden(true)
                if shown { Text(verbatim: e.text).font(.scaled(size: 12.5)).italic().foregroundStyle(Theme.dim).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                else { (Text("Thinking  ").foregroundStyle(Theme.faint) + Text(verbatim: String(first) + (e.text.count > 140 ? "…" : "")).italic().foregroundStyle(Theme.dim)).font(.scaled(size: 12.5)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading) }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func toolLine(_ call: JobEvent, _ result: JobEvent?, running: Bool) -> some View {
        let isOpen = open.contains(call.id)
        let color: Color = result?.isError == true ? Theme.danger : running ? Theme.agent : Theme.success
        let summary = result.map { Self.summary(call: call, result: $0) }
        return VStack(alignment: .leading, spacing: 2) {
            Button { if result != nil { toggleOpen(call.id) } } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("●").font(.scaled(size: 8)).foregroundStyle(color).frame(width: 10).opacity(running ? 0.5 : 1).accessibilityHidden(true)
                    (Text(verbatim: Self.verb(call.title)).fontWeight(.semibold).foregroundStyle(Theme.foreground)
                     + Text(verbatim: "  " + target(call)).font(Theme.Font.mono).foregroundStyle(Theme.mutedForeground))
                        .font(.scaled(size: 12.5)).lineLimit(isOpen ? nil : 1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                    if let l = call.lane, lanes > 1 { Text(verbatim: l).font(.scaled(size: 11)).foregroundStyle(Theme.accent) }
                    Text(call.at, style: .time).font(.scaled(size: 10.5).monospacedDigit()).foregroundStyle(Theme.faint)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if let summary, let result {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("⎿").font(.scaled(size: 11)).foregroundStyle(Theme.faint)
                    Text(verbatim: summary).font(.scaled(size: 12, design: .monospaced)).foregroundStyle(result.isError ? Theme.danger : Theme.faint).lineLimit(1)
                    if result.text.contains("\n") || result.characters > 0 { Text(isOpen ? "less" : "more").font(.scaled(size: 11)).foregroundStyle(Theme.accent) }
                }.padding(.leading, 18)
                if isOpen {
                    ScrollView { Text(verbatim: result.text).font(.scaled(size: 11.5, design: .monospaced)).foregroundStyle(result.isError ? Theme.danger : Theme.mutedForeground).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8) }
                        .frame(maxHeight: 260).background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.md)).padding(.leading, 18)
                }
            }
        }
    }

    private var lanes: Int { Set(state.events(of: run).compactMap(\.lane)).count }

    private func explore(_ group: [(call: JobEvent, result: JobEvent?)], running: Bool) -> some View {
        let id = "x-" + (group.first?.call.id ?? "")
        let isOpen = open.contains(id) || running
        let reads = group.filter { $0.call.title == "Read" }.count
        let searches = group.filter { $0.call.title == "Grep" || $0.call.title == "Glob" || $0.call.title == "LS" }.count
        var parts: [String] = []
        if reads > 0 { parts.append("read \(reads) file\(reads == 1 ? "" : "s")") }
        if searches > 0 { parts.append("searched \(searches) time\(searches == 1 ? "" : "s")") }
        let title = (parts.joined(separator: ", ")).prefix(1).uppercased() + parts.joined(separator: ", ").dropFirst()
        return VStack(alignment: .leading, spacing: 6) {
            Button { toggleOpen(id) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("●").font(.scaled(size: 8)).foregroundStyle(running ? Theme.agent : Theme.success).frame(width: 10).accessibilityHidden(true)
                    Text(verbatim: title).font(.scaled(size: 12.5, weight: .semibold)).foregroundStyle(Theme.foreground)
                    Image(systemName: "chevron.right").font(.scaled(size: 8, weight: .bold)).foregroundStyle(Theme.faint).rotationEffect(.degrees(isOpen ? 90 : 0)).accessibilityHidden(true)
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if isOpen {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(group.enumerated()), id: \.offset) { _, g in toolLine(g.call, g.result, running: false) }
                }.padding(.leading, 18)
            }
        }
    }

    // MARK: words

    private func toggleOpen(_ id: String) { withAnimation(.snappy(duration: 0.15)) { if open.contains(id) { open.remove(id) } else { open.insert(id) } } }
    private func toggle(_ id: String, more: String) -> some View {
        Button(open.contains(id) ? "Show less" : more) { toggleOpen(id) }.buttonStyle(.plain).font(.scaled(size: 11.5)).foregroundStyle(Theme.accent)
    }

    /// `Read` becomes "Read", `Bash` stays, a tool from an MCP server is shown as the tool's own name.
    static func verb(_ tool: String) -> String {
        switch tool {
        case "Grep": "Search"; case "Glob": "Find files"; case "LS": "List"; case "MultiEdit": "Edit"; case "NotebookEdit": "Edit notebook"
        case "WebFetch": "Fetch"; case "WebSearch": "Web search"; case "Task": "Agent"; case "TodoWrite": "Plan"
        default: tool.hasPrefix("mcp__") ? String(tool.split(separator: "_").last ?? Substring(tool)) : tool
        }
    }

    /// The call without the folders everything lives in: the worktree and the home folder are dropped from a path.
    private func target(_ e: JobEvent) -> String {
        var t = String(e.text.split(separator: "\n").first ?? "")
        if let wt = run.worktree { t = t.replacingOccurrences(of: wt + "/", with: "") }
        if let repo = state.repo?.url.path { t = t.replacingOccurrences(of: repo + "/", with: "") }
        t = t.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        // Long absolute paths inside a worktree: keep what is after `.claude/worktrees/<name>/`.
        if let r = t.range(of: #"\.claude/worktrees/[^/]+/"#, options: .regularExpression) { t = String(t[r.upperBound...]) }
        return t
    }

    /// One line for what came back, in the words of what was done.
    static func summary(call: JobEvent, result: JobEvent) -> String {
        let lines = result.text.split(separator: "\n", omittingEmptySubsequences: true)
        let first = String(lines.first ?? "").prefix(140)
        if result.isError { return String(first.isEmpty ? "It failed." : first) }
        switch call.title {
        case "Read": return result.characters > 0 ? "Read \(result.characters) characters" : "Read \(lines.count) line\(lines.count == 1 ? "" : "s")"
        case "Edit", "MultiEdit", "Write", "NotebookEdit":
            let t = result.text.lowercased()
            return t.contains("updated") ? "Updated" : t.contains("created") ? "Created" : String(first)
        case "Grep": return lines.isEmpty ? "No matches" : "\(lines.count) match\(lines.count == 1 ? "" : "es")"
        case "Glob", "LS": return lines.isEmpty ? "Nothing found" : "\(lines.count) file\(lines.count == 1 ? "" : "s")"
        case "Bash": return lines.isEmpty ? "Done, no output" : String(first) + (lines.count > 1 ? "  (+\(lines.count - 1) lines)" : "")
        default: return String(first) + (lines.count > 1 ? "  (+\(lines.count - 1) lines)" : "")
        }
    }
}

/// The end of a running transcript: the words as they arrive, then a status line with what it is doing now, how long it has been, and how to stop it.
struct TranscriptTail: View {
    @Environment(AppState.self) private var state
    let run: JobRun
    let live: LiveReply?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let live, !live.thinking.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("✻").font(.scaled(size: 11)).foregroundStyle(Theme.agent).frame(width: 10).accessibilityHidden(true)
                    Text(verbatim: live.thinking.count > 500 ? "…" + live.thinking.suffix(500) : live.thinking).font(.scaled(size: 12.5)).italic().foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let live, !live.text.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("●").font(.scaled(size: 8)).foregroundStyle(Theme.agent).frame(width: 10).accessibilityHidden(true)
                    (Text(live.text) + Text(" ▍").foregroundStyle(Theme.agent)).font(.scaled(size: 13)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            TimelineView(.animation(minimumInterval: 0.2)) { ctx in
                let glyphs = ["✻", "✺", "✹", "✸", "✷", "✶"]
                let tick = Int(ctx.date.timeIntervalSinceReferenceDate * 5) % glyphs.count
                let secs = max(0, Int(ctx.date.timeIntervalSince(run.startedAt)))
                let events = state.events(of: run)
                HStack(spacing: 8) {
                    Text(glyphs[tick]).font(.scaled(size: 12)).foregroundStyle(Theme.agent).frame(width: 10)
                    Text(verbatim: (live?.status ?? "Working") + (live?.status.hasSuffix("…") == true ? "" : "…")).font(.scaled(size: 12.5, weight: .medium)).foregroundStyle(Theme.agent).lineLimit(1)
                    Text(verbatim: String(format: "(%d:%02d · %d tool calls · Esc to stop)", secs / 60, secs % 60, events.filter { $0.kind == .tool }.count))
                        .font(.scaled(size: 12).monospacedDigit()).foregroundStyle(Theme.faint)
                }
            }
        }.padding(.horizontal, 16).padding(.vertical, 5).frame(maxWidth: .infinity, alignment: .leading)
    }
}
