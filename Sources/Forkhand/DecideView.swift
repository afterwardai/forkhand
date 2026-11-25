import SwiftUI
import ForkhandCore

extension AppState {
    /// Everything waiting for a decision: questions agents stopped to ask, plans to approve, and commands agents were refused.
    var decisions: [Decision] {
        DecisionQueue.build(tasks: tasks, goals: goals, runs: jobRuns, agentName: { [self] t in agent(for: t)?.name })
    }
}

/// The decision queue: one card at a time, with the rest listed on the left. Each card names who is waiting, says what they suggest, and settles it
/// with a button, so nothing needs a page of its own. Return accepts, S skips, J and K move.
struct DecideView: View {
    @Environment(AppState.self) private var state
    @State private var current: String?
    @State private var skipped: [String] = []
    @State private var lastIndex = 0
    @State private var writing = false
    @State private var draft = ""
    @State private var unticked: Set<String> = []
    @State private var changing = false
    @State private var hovered: String?
    @State private var note = ""
    @State private var startCount = 0
    @FocusState private var typing: Bool
    @FocusState private var focused: Bool

    /// The queue as it is to be taken: what you skipped goes to the end, in the order you skipped it.
    private func ordered(_ all: [Decision]) -> [Decision] {
        let rest = all.filter { !skipped.contains($0.id) }
        return rest + skipped.compactMap { id in all.first { $0.id == id } }
    }

    var body: some View {
        let all = ordered(state.decisions)
        let fallback = min(lastIndex, max(all.count - 1, 0))
        let shown: Decision? = all.first { $0.id == current } ?? (all.indices.contains(fallback) ? all[fallback] : nil)
        HStack(spacing: 0) {
            rail(all, shown: shown)
            Rectangle().fill(Theme.line).frame(width: 1)
            Group {
                if let shown { stage(shown, all) } else { allClear }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.background)
        }
        .background(Theme.card)
        .focusable().focused($focused).focusEffectDisabled()
        .onAppear { startCount = max(startCount, state.decisions.count); focused = true; if let f = state.decideFocus { current = f; state.decideFocus = nil } }
        .onChange(of: state.decisions.count) { _, n in startCount = max(startCount, n) }
        .onChange(of: state.decideFocus) { _, f in if let f { current = f; state.decideFocus = nil } }
        .onKeyPress(.return) { guard !typing, let d = shown else { return .ignored }; primary(d); return .handled }
        .onKeyPress("s") { guard !typing, let d = shown, all.count > 1 else { return .ignored }; skip(d); return .handled }
        .onKeyPress("j") { guard !typing else { return .ignored }; move(1, all, shown); return .handled }
        .onKeyPress("k") { guard !typing else { return .ignored }; move(-1, all, shown); return .handled }
        .onChange(of: shown?.id) { _, id in writing = false; draft = ""; changing = false; note = ""; unticked = []; if let id, let i = all.firstIndex(where: { $0.id == id }) { lastIndex = i } }
    }

    // MARK: rail

    private func rail(_ all: [Decision], shown: Decision?) -> some View {
        let groups = Dictionary(grouping: all) { $0.goal ?? "Other" }
        let order = all.reduce(into: [String]()) { out, d in let g = d.goal ?? "Other"; if !out.contains(g) { out.append(g) } }
        return VStack(alignment: .leading, spacing: 0) {
            HStack { Text("Queue").font(.scaled(size: 12, weight: .regular)).foregroundStyle(Theme.faint); Spacer(); Text("\(all.count) open").font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.faint) }.padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 6)
            SnapScroll(spacing: 2) {
                ForEach(order, id: \.self) { g in
                    HStack {
                        Text(verbatim: g).font(Theme.Font.caption).foregroundStyle(Theme.faint).lineLimit(1)
                        Spacer(minLength: 6)
                        Text(verbatim: "\(groups[g]?.count ?? 0)").font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.faint)
                    }.padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 3)
                    ForEach(groups[g] ?? []) { d in row(d, on: d.id == shown?.id) }
                }
            }.padding(.horizontal, 6)
            railFooter(open: all.count)
        }
        .frame(width: 270).background(Theme.bg)
    }

    /// How far through the queue you are: decided so far, out of what was waiting when you came.
    private func railFooter(open: Int) -> some View {
        let total = max(startCount, open), done = total - open
        return VStack(alignment: .leading, spacing: 6) {
            Capsule().fill(Theme.line).frame(height: 4).overlay(alignment: .leading) { GeometryReader { g in Capsule().fill(Theme.success).frame(width: total == 0 ? 0 : g.size.width * Double(done) / Double(total)) } }
            Text("\(done) of \(total) decided").font(Theme.Font.caption).foregroundStyle(Theme.faint)
        }
        .padding(.horizontal, 16).padding(.vertical, 12).overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private func row(_ d: Decision, on: Bool) -> some View {
        Button { current = d.id } label: {
            HStack(alignment: .top, spacing: 9) {
                Circle().fill(color(d.kind)).frame(width: 8, height: 8).padding(.top, 6).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: d.title).font(.scaled(size: 12.5)).foregroundStyle(Theme.foreground).lineLimit(2).multilineTextAlignment(.leading)
                    Text(verbatim: label(d)).font(Theme.Font.caption).foregroundStyle(Theme.faint).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 6).contentShape(Rectangle())
            .background(on ? Theme.accentFill : hovered == d.id ? Theme.accentFill.opacity(0.5) : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
            .onHover { hovered = $0 ? d.id : (hovered == d.id ? nil : hovered) }
        }.buttonStyle(.plain).accessibilityLabel(d.title)
    }

    private func color(_ k: Decision.Kind) -> Color { switch k { case .question: Theme.warning; case .plan: Theme.info; case .permission: Theme.faint } }
    private func label(_ d: Decision) -> String {
        switch d.kind { case .question: "Question" + (d.agent.map { " · " + $0 } ?? ""); case .plan: "Plan"; case .permission: "Permission" }
    }

    // MARK: stage

    private func stage(_ d: Decision, _ all: [Decision]) -> some View {
        let pos = (all.firstIndex(of: d) ?? 0) + 1
        return SnapScroll(spacing: 0) {
            VStack(spacing: 14) {
                HStack(spacing: 8) {
                    Chip(text: label(d).components(separatedBy: " · ").first ?? "", tone: d.kind == .question ? .warn : d.kind == .plan ? .accent : .neutral)
                    if let g = d.goal, d.kind != .permission { Text(verbatim: g).font(Theme.Font.caption).foregroundStyle(Theme.faint).lineLimit(1) }
                    Spacer()
                    Text("\(pos) of \(all.count)").font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.faint)
                }
                card(d, all)
                keys
            }
            .padding(.horizontal, 28).padding(.vertical, 22).frame(maxWidth: 780).frame(maxWidth: .infinity)
        }
    }

    private func card(_ d: Decision, _ all: [Decision]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let who = d.agent {
                HStack(spacing: 10) {
                    AgentAvatar(id: d.taskID.flatMap { state.task($0) }.flatMap { state.agent(for: $0) }?.id, icon: icon(for: d), size: 28)
                    Text(verbatim: who).font(Theme.Font.bodyStrong)
                    if let n = d.step { Text("step \(n)").font(Theme.Font.mono).foregroundStyle(Theme.faint) }
                    if d.kind == .question { Chip(text: "Paused, waiting for you", tone: .agent, dot: true) }
                }
            }
            Text(verbatim: d.title).font(.scaled(size: 21)).tracking(-0.3).fixedSize(horizontal: false, vertical: true)
            if d.body != d.title, !d.body.hasPrefix(d.title) {
                Text(verbatim: d.body).font(Theme.Font.body).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            } else if d.body.count > d.title.count + 4 {
                Text(verbatim: String(d.body.dropFirst(d.title.count)).trimmingCharacters(in: .whitespaces)).font(Theme.Font.body).foregroundStyle(Theme.mutedForeground)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if d.kind == .question { workSoFar(d) }
            switch d.kind {
            case .question: questionBody(d)
            case .plan: planBody(d)
            case .permission: permissionBody(d)
            }
            if let line = nextLine(d) {
                HStack(spacing: 6) { Image(systemName: "arrow.turn.down.right").font(.scaled(size: 10)).accessibilityHidden(true); Text(line) }
                    .font(Theme.Font.caption).foregroundStyle(Theme.faint)
            }
            if d.kind == .question, let run = d.taskID.flatMap({ state.task($0)?.lastRun }).flatMap({ state.jobRun($0) }),
               state.events(of: run).contains(where: { $0.kind == .tool || $0.kind == .thought }) {
                Rectangle().fill(Theme.lineMuted).frame(height: 1)
                WorkLog(run: run, live: false)
            }
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.lg))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg).strokeBorder(Theme.line))
    }

    private func icon(for d: Decision) -> String {
        if let t = d.taskID.flatMap({ state.task($0) }), let a = state.agent(for: t) { return a.icon }
        return d.kind == .plan ? "list.bullet.clipboard" : "sparkles"
    }

    private func nextLine(_ d: Decision) -> String? {
        switch d.kind {
        case .question: d.agent.map { "\($0) picks this up again with your answer." }
        case .plan: "Each step becomes a task on its own branch. Nothing is pushed."
        case .permission: "Each agent carries on where it stopped, as a new run."
        }
    }

    private var keys: some View {
        HStack(spacing: 14) {
            ForEach(["⏎ accept", "S skip", "J K move"], id: \.self) { Text($0).font(Theme.Font.caption).foregroundStyle(Theme.faint) }
        }
    }

    // MARK: a question

    /// What the agent had produced when it stopped: its report so far, in a box that scrolls, so the question can be judged without leaving the card.
    @ViewBuilder private func workSoFar(_ d: Decision) -> some View {
        if let id = d.taskID, let run = state.task(id)?.lastRun.flatMap({ state.jobRun($0) }), let out = run.output {
            let text = (JobQuestion.extract(out)?.rest ?? out).trimmingCharacters(in: .whitespacesAndNewlines)
            if text.count > 40 {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        Text("What it has so far").font(Theme.Font.caption.weight(.medium)).foregroundStyle(Theme.mutedForeground)
                        Text(verbatim: "\(text.count) characters").font(Theme.Font.caption).foregroundStyle(Theme.faint)
                        Spacer()
                        if run.worktree != nil { Text("Edits are in its worktree").font(Theme.Font.caption).foregroundStyle(Theme.faint) }
                        Button("Open run") { state.openRun(run.id) }.buttonStyle(.plain).font(Theme.Font.caption).foregroundStyle(Theme.info)
                    }.padding(.horizontal, 12).frame(height: 30).background(Theme.panel)
                    Rectangle().fill(Theme.line).frame(height: 1)
                    ScrollView { MarkdownView(text: text).font(.scaled(size: 12.5)).padding(12).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 240)
                }
                .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.md)).clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.line))
            }
        }
    }

    @ViewBuilder private func questionBody(_ d: Decision) -> some View {
        if let rec = d.recommendation {
            VStack(alignment: .leading, spacing: 4) {
                Text("Suggested").font(Theme.Font.caption.weight(.semibold)).foregroundStyle(Theme.info)
                Text(verbatim: rec.prefix(1).uppercased() + rec.dropFirst()).font(Theme.Font.body).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.info.opacity(0.10), in: RoundedRectangle(cornerRadius: Theme.Radius.md))
            .overlay(alignment: .leading) { Rectangle().fill(Theme.info).frame(width: 3).clipShape(RoundedRectangle(cornerRadius: 2)) }
        }
        if writing {
            PromptField(text: $draft, placeholder: "Tell the agent what to do. It reads this when it picks the task up again.", minLines: 2, maxLines: 8, focus: $typing) { sendOwn(d) }
                .padding(.horizontal, 10).padding(.vertical, 6).background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(typing ? Theme.ring : Theme.input))
                .onAppear { typing = true }
        }
        HStack(spacing: 8) {
            if writing {
                Button { sendOwn(d) } label: { Label("Send my answer", systemImage: "paperplane") }
                    .buttonStyle(PrimerButtonStyle(variant: .default)).disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button { writing = false; draft = ""; typing = false; focused = true } label: { Text(d.recommendation == nil ? "Cancel" : "Back") }.buttonStyle(PrimerButtonStyle(variant: .outline))
            } else {
                if d.recommendation != nil {
                    Button { accept(d) } label: { HStack(spacing: 6) { Text("Accept suggestion"); Text("⏎").font(Theme.Font.mono).opacity(0.7) } }
                        .buttonStyle(PrimerButtonStyle(variant: .default)).disabled(!state.scanProvider.ready)
                }
                Button { writing = true } label: { Text(d.recommendation == nil ? "Write an answer" : "Write my own") }
                    .buttonStyle(PrimerButtonStyle(variant: d.recommendation == nil ? .default : .outline))
                if let run = d.taskID.flatMap({ state.task($0)?.lastRun }), state.jobRun(run) != nil {
                    Button("Open the run") { state.openRun(run) }.buttonStyle(PrimerButtonStyle(variant: .ghost))
                }
            }
            Spacer()
            if state.decisions.count > 1, !writing { Button { skip(d) } label: { Text("Skip") }.buttonStyle(PrimerButtonStyle(variant: .ghost)) }
        }
        if !state.scanProvider.ready { Text("Add an API key in Settings first: answering starts the agent again.").font(Theme.Font.caption).foregroundStyle(Theme.warning) }
    }

    private func accept(_ d: Decision) {
        guard let rec = d.recommendation, let t = d.taskID else { return }
        state.answerTask(t, "Go with your suggestion: \(rec).")
        state.toast(.success, "Answered", d.agent.map { "\($0) picks it up again." })
    }
    private func sendOwn(_ d: Decision) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let t = d.taskID else { return }
        state.answerTask(t, text)
        state.toast(.success, "Answered", d.agent.map { "\($0) picks it up again." })
    }

    // MARK: a plan

    @ViewBuilder private func planBody(_ d: Decision) -> some View {
        if let g = d.goalID.flatMap({ id in state.goals.first { $0.id == id } }), let plan = g.plan {
            VStack(spacing: 0) {
                ForEach(plan.steps) { s in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(s.n)").font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.faint).frame(width: 22, alignment: .trailing)
                        Text(verbatim: s.title).font(Theme.Font.body).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Text(verbatim: "\(FactoryAgent.named(s.agent)?.name ?? s.agent) · \(s.size)").font(Theme.Font.caption).foregroundStyle(Theme.faint).lineLimit(1)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7).overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
                }
            }.background(Theme.background, in: RoundedRectangle(cornerRadius: Theme.Radius.md)).overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.lineMuted))
            HStack(spacing: 8) {
                Button { state.approveGoal(g.id); state.toast(.success, "Plan approved", "The goal is starting.") } label: { HStack(spacing: 6) { Text("Approve and start"); Text("⏎").font(Theme.Font.mono).opacity(0.7) } }
                    .buttonStyle(PrimerButtonStyle(variant: .default))
                Button("Change…") { changing = true }.buttonStyle(PrimerButtonStyle(variant: .outline))
                    .popover(isPresented: $changing, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("What should change about this plan?").font(Theme.Font.bodyStrong)
                            TextEditor(text: $note).font(Theme.Font.body).scrollContentBackground(.hidden).padding(6).frame(width: 360, height: 90)
                                .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.md)).overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.input))
                            HStack { Spacer(); Button("Plan again") { state.replanGoal(g.id, note: note); changing = false; note = "" }.buttonStyle(PrimerButtonStyle(accent: true, size: .sm)).disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
                        }.padding(14)
                    }
                Spacer()
                Button("Discard") { state.cancelGoal(g.id) }.buttonStyle(PrimerButtonStyle(variant: .ghost))
            }
        }
    }

    // MARK: refused commands

    @ViewBuilder private func permissionBody(_ d: Decision) -> some View {
        VStack(spacing: 0) {
            ForEach(d.refusals) { r in
                let on = !unticked.contains(r.id)
                Button { if on { unticked.insert(r.id) } else { unticked.remove(r.id) } } label: {
                    HStack(spacing: 10) {
                        Image(systemName: on ? "checkmark.square.fill" : "square").foregroundStyle(on ? Theme.info : Theme.faint).accessibilityHidden(true)
                        Text(verbatim: r.label).font(Theme.Font.body).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(verbatim: r.command).font(Theme.Font.mono).foregroundStyle(Theme.mutedForeground).lineLimit(1).truncationMode(.middle)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8).contentShape(Rectangle())
                    .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
                }.buttonStyle(.plain).accessibilityLabel("\(r.label): \(r.command)").accessibilityValue(on ? "Selected" : "Not selected")
            }
        }.background(Theme.background, in: RoundedRectangle(cornerRadius: Theme.Radius.md)).overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.lineMuted))
        let chosen = d.refusals.filter { !unticked.contains($0.id) }
        HStack(spacing: 8) {
            Button { allow(d, forEveryone: true) } label: { HStack(spacing: 6) { Text(d.rules.isEmpty ? "Always allow \(d.rule ?? "")" : "Always allow these \(d.rules.count)"); Text("⏎").font(Theme.Font.mono).opacity(0.7) } }
                .buttonStyle(PrimerButtonStyle(variant: .default)).disabled(chosen.isEmpty || !state.scanProvider.ready)
                .help("Adds the rule to the app's allowed list, so no agent is refused it again, and runs each agent again")
            let who = Array(Set(runs(d).compactMap(\.by))).sorted()
            if !who.isEmpty && d.rules.isEmpty {
                Menu("Just for…") {
                    ForEach(who, id: \.self) { id in Button(FactoryAgent.named(id)?.name ?? id) { allow(d, agent: id) } }
                }.menuStyle(.button).buttonStyle(PrimerButtonStyle(variant: .outline)).fixedSize().disabled(!state.scanProvider.ready)
                    .help("Adds the rule to one agent's own list, so only that agent may use it")
            }
            Button("Allow once") { allow(d, forEveryone: false) }.buttonStyle(PrimerButtonStyle(variant: .outline)).disabled(chosen.isEmpty || !state.scanProvider.ready)
                .help("Runs each agent again with this command allowed for that run only")
            Spacer()
            Button("Dismiss") { dismiss(d) }.buttonStyle(PrimerButtonStyle(variant: .ghost)).help("I will do these steps myself")
        }
        Text("Pushing is never offered here. Add a rule for it yourself in Settings if you want one.").font(Theme.Font.caption).foregroundStyle(Theme.faint)
    }

    private func runs(_ d: Decision) -> [JobRun] {
        var seen = Set<String>()
        return d.refusals.filter { !unticked.contains($0.id) }.compactMap { r in seen.insert(r.runID).inserted ? state.jobRun(r.runID) : nil }
    }
    private func allow(_ d: Decision, forEveryone: Bool) {
        let rs = runs(d)
        if forEveryone && !d.rules.isEmpty {
            state.allowRules(d.rules, in: rs)      // the read-only set: these rules only, never what else a run was refused
        } else {
            for r in rs {
                let pr = r.prNumber.flatMap { state.pullRequest($0) }
                if forEveryone { state.alwaysAllow(r, pr: pr, forAgent: false) } else { state.resolveDenials(r, pr: pr, yolo: false) }
            }
        }
        state.toast(.success, forEveryone ? "Allowed for every agent" : "Allowed once", "\(rs.count) agent\(rs.count == 1 ? "" : "s") started again.")
    }
    /// The rule goes on one agent's own list; the other agents stay refused.
    private func allow(_ d: Decision, agent id: String) {
        let rs = runs(d).filter { $0.by == id }
        for r in rs { state.alwaysAllow(r, pr: r.prNumber.flatMap { state.pullRequest($0) }, forAgent: true) }
        state.toast(.success, "Allowed for \(FactoryAgent.named(id)?.name ?? id)", "\(rs.count) run\(rs.count == 1 ? "" : "s") started again.")
    }
    private func dismiss(_ d: Decision) { for r in runs(d) { state.dismissDenials(r.id) } }

    // MARK: moving around

    private func primary(_ d: Decision) {
        switch d.kind {
        case .question: if writing { sendOwn(d) } else if d.recommendation != nil { accept(d) } else { writing = true }
        case .plan: if let id = d.goalID { state.approveGoal(id); state.toast(.success, "Plan approved", "The goal is starting.") }
        case .permission: if state.scanProvider.ready { allow(d, forEveryone: true) }
        }
    }
    private func skip(_ d: Decision) { skipped.removeAll { $0 == d.id }; skipped.append(d.id); current = nil }
    private func move(_ by: Int, _ all: [Decision], _ shown: Decision?) {
        guard let shown, let i = all.firstIndex(of: shown) else { return }
        current = all[min(max(i + by, 0), all.count - 1)].id
    }

    // MARK: nothing left

    private var allClear: some View {
        let working = RunLedger.running(state.jobRuns)
        return VStack(spacing: 12) {
            Image(systemName: "checkmark").font(.scaled(size: 22, weight: .semibold)).foregroundStyle(Theme.success).frame(width: 54, height: 54)
                .background(Theme.success.opacity(0.14), in: Circle()).accessibilityHidden(true)
            Text("Nothing needs you").font(.scaled(size: 20, weight: .semibold))
            Text(working.isEmpty ? "No agent is waiting, and none is working." : "\(working.count) agent\(working.count == 1 ? " is" : "s are") working. Questions will show up here.")
                .font(Theme.Font.body).foregroundStyle(Theme.mutedForeground)
            if !working.isEmpty { Button("See what they are doing") { state.section = .agents }.buttonStyle(PrimerButtonStyle(variant: .outline)) }
        }.padding(40)
    }
}
