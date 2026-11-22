import SwiftUI
import ForkhandCore

/// While a run is out with another tool: where it is, and the two things you can do about it from here.
struct ExternalBar: View {
    @Environment(AppState.self) private var state
    let run: JobRun
    var body: some View {
        let tool = run.external.flatMap { Harness.named($0.tool) }
        HStack(spacing: 10) {
            Image(systemName: "arrow.up.forward.app").foregroundStyle(Theme.agent).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: "Working in \(tool?.name ?? "another tool")").font(Theme.Font.bodyStrong)
                Text(run.external?.style == .terminal ? "This ends by itself when the tool exits." : "Mark it done when you have finished there.")
                    .font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground)
            }
            Spacer(minLength: 8)
            if let tool { Button("Open again") { state.open(run, in: tool) }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm)) }
            Button("Mark done") { state.finishExternal(run.id) }.buttonStyle(PrimerButtonStyle(size: .sm))
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(Theme.agent.opacity(0.08))
        .overlay(alignment: .top) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
    }
}

/// What a run is made of, beside its chat: where it works, which model, how much it has done and spent, what it may do, what it produced,
/// and the tools on this Mac it can be carried on in. Everything here is read from the run; nothing is a setting.
struct RunSessionPane: View {
    @Environment(AppState.self) private var state
    let run: JobRun

    var body: some View {
        let info = state.worktreeInfo[run.id]
        let tool = run.external.flatMap { Harness.named($0.tool) }
        let chat = state.thread(AppState.chatKey(run: run.id))
        let chatCost = chat.messages.reduce(0) { $0 + ($1.costUSD ?? 0) }
        let allEvents = state.events(of: run)
        let tools = allEvents.filter { $0.kind == .tool }.count
        let end = run.finishedAt ?? .now
        PageScroll {
            VStack(alignment: .leading, spacing: 22) {
                group("Environment") {
                    row("folder", "Repository", state.repoDisplayName)
                    if let wt = run.worktree {
                        HStack(spacing: 8) {
                            row("externaldrive", run.branch != nil ? "Worktree" : "Folder", (wt as NSString).abbreviatingWithTildeInPath, mono: true)
                            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: wt)]) } label: { Image(systemName: "arrow.up.forward.square").accessibilityLabel("Show in Finder") }
                                .buttonStyle(PrimerButtonStyle(variant: .ghost, size: .icon)).help("Show in Finder")
                        }
                    } else { row("externaldrive", "Folder", "Your checkout, read only") }
                    if let b = run.branch ?? run.pr?.head { row("arrow.triangle.branch", "Branch", b, mono: true) }
                    if let base = run.base { row("smallcircle.filled.circle", "Started from", String(base.prefix(8)), mono: true) }
                    if let to = run.pushTo { row("arrow.up", "Pushes to", to, mono: true) }
                    row("cpu", "Runs in", tool.map { "\($0.name), in its own window" } ?? "forkhand, as a headless agent")
                }
                if tool == nil {
                    group("Model") {
                        HStack(spacing: 10) {
                            Image(systemName: "sparkle").font(.scaled(size: 11)).foregroundStyle(Theme.faint).frame(width: 16).accessibilityHidden(true)
                            Text("Model").font(Theme.Font.body).foregroundStyle(Theme.mutedForeground)
                            Spacer(minLength: 8)
                            ModelLabel(model: run.agent?.model ?? run.model ?? state.defaultAgent.model)
                        }
                        row("person.crop.circle", "Account", run.agent.map { $0.source == .liquid ? state.endpointTitle : $0.source.title } ?? (state.scanKind == .claude ? AgentChoice.Source.claude.title : state.endpointTitle))
                    }
                }
                group("Activity") {
                    row("list.bullet", "Steps", "\(allEvents.count)" + (tools > 0 ? ", \(tools) tool call\(tools == 1 ? "" : "s")" : ""))
                    row("clock", "Time", ReplayClock.format(end.timeIntervalSince(run.startedAt)))
                    if tool == nil {
                        row("dollarsign.circle", "Cost", (run.costUSD.map { String(format: "$%.2f", $0) } ?? "–") + (state.factoryHasBudgets ? String(format: " of $%.2f a run", state.factory.perRunUSD) : ""))
                        if chatCost > 0 { row("bubble.left", "Follow-up chat", String(format: "$%.2f in %d message%@", chatCost, chat.messages.count, chat.messages.count == 1 ? "" : "s")) }
                    } else {
                        row("dollarsign.circle", "Cost", "Billed by \(tool?.name ?? "the tool"), not counted here")
                    }
                }
                if tool == nil {
                    group("Permissions") {
                        row("lock", "Files", run.writes ? "May edit and commit in its worktree. Never pushes." : "Read only")
                        if run.grants.yolo { row("exclamationmark.triangle", "Checks", "Every permission check is skipped") }
                        ForEach(run.grants.allow, id: \.self) { rule in row("checkmark", "Also allowed", rule, mono: true) }
                        if !run.denials.isEmpty { row("hand.raised", "Refused", "\(run.denials.count) command\(run.denials.count == 1 ? "" : "s") waiting for your decision") }
                    }
                }
                group("Outputs") {
                    row("doc.text", "Result", run.status == .running ? "Not finished" : run.status == .failed ? "Failed" : run.isHTML ? "A report page" : (run.output ?? "").isEmpty ? "None" : "Text")
                    if run.writes {
                        row("plusminus", "Changes", info.map { $0.stat.isEmpty ? ($0.dirty.isEmpty ? "None" : "\($0.dirty.count) uncommitted file\($0.dirty.count == 1 ? "" : "s")") : $0.stat } ?? "Not read yet")
                        row("point.3.connected.trianglepath.dotted", "Commits", info.map { $0.commits.isEmpty ? "None" : "\($0.commits.count)" + ($0.pushed ? ", pushed" : ", not pushed") } ?? "Not read yet")
                    }
                    if !run.posts.isEmpty {
                        HStack(spacing: 10) {
                            Image(systemName: "paperplane").font(.scaled(size: 11)).foregroundStyle(Theme.faint).frame(width: 16).accessibilityHidden(true)
                            Text("Posted").font(Theme.Font.body).foregroundStyle(Theme.mutedForeground)
                            Spacer(minLength: 8)
                            ForEach(Array(run.posts.enumerated()), id: \.offset) { _, p in PostChip(post: p, pr: run.prNumber) }
                        }
                    }
                }
                if !state.harnesses.isEmpty, run.status != .running || tool != nil {
                    group("Carry on in another tool") {
                        Text("Opens this run's folder in a tool on this Mac, with the task on your clipboard. It runs there under that tool's own account.")
                            .font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
                        FlowLayout(spacing: 8) {
                            ForEach(state.harnesses) { h in
                                Button { state.open(run, in: h) } label: { Label(h.name, systemImage: h.style == .terminal ? "terminal" : "macwindow") }
                                    .buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm))
                            }
                        }
                    }
                }
            }
            .padding(15).frame(maxWidth: 560, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: run.id) { if !Snapshot.active { await state.detectHarnesses(); if run.writes, state.worktreeInfo[run.id] == nil { await state.refreshWorktree(run) } } }
    }

    private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title).font(.scaled(size: 13, weight: .semibold))
            content()
        }
    }

    private func row(_ icon: String, _ label: String, _ value: String, mono: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon).font(.scaled(size: 11)).foregroundStyle(Theme.faint).frame(width: 16).accessibilityHidden(true)
            Text(label).font(Theme.Font.body).foregroundStyle(Theme.mutedForeground)
            Spacer(minLength: 8)
            Text(verbatim: value).font(mono ? Theme.Font.mono : Theme.Font.body).lineLimit(2).multilineTextAlignment(.trailing).truncationMode(.middle).textSelection(.enabled)
        }
    }
}
