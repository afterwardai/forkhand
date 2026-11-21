import SwiftUI
import ForkhandCore

/// Every goal as one chip in a row above the board, with a button to start another. A chip says how far its goal is; choosing one shows the board
/// for that goal alone, with its plan above it. Goals are not a second place to look: their steps are the cards on the board.
struct GoalsBar: View {
    @Environment(AppState.self) private var state
    @State private var composing = false
    @State private var showDone = false

    var body: some View {
        let live = state.goals.filter(\.isOpen)
        let settled = state.goals.filter { !$0.isOpen }.sorted { ($0.settledAt ?? $0.createdAt) > ($1.settledAt ?? $1.createdAt) }
        let shown = live + (showDone ? settled : Array(settled.prefix(2)))
        HStack(spacing: 8) {
            Text("Goals").font(Theme.Font.headline)
            if !state.goals.isEmpty { Counter(n: live.count) }
            Button { composing.toggle() } label: { Label("New goal", systemImage: "plus") }
                .buttonStyle(PrimerButtonStyle(variant: .outline, size: .xs)).help("Say what should exist when it is done. An agent plans it; you approve.")
                .popover(isPresented: $composing, arrowEdge: .bottom) { GoalComposer { composing = false } }
            if state.goals.isEmpty {
                Text("Nothing planned. A goal becomes steps on this board.").font(Theme.Font.caption).foregroundStyle(Theme.faint)
            } else {
                let row = HStack(spacing: 6) {
                    chip(title: "Whole board", state: nil, id: nil)
                    ForEach(shown) { g in chip(title: g.title, state: g, id: g.id) }
                    if settled.count > 2 { Button(showDone ? "Fewer" : "\(settled.count - 2) older") { showDone.toggle() }.buttonStyle(.plain).font(Theme.Font.caption).foregroundStyle(Theme.accent) }
                }
                if Snapshot.active { row } else { ScrollView(.horizontal, showsIndicators: false) { row }.frame(height: 30) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24).padding(.bottom, 12)
    }

    private func chip(title: String, state g: FactoryGoal?, id: String?) -> some View {
        let on = state.focusedGoalID == id
        let p = g.map { Goals.progress($0, tasks: state.tasks) }
        return Button { withAnimation(.snappy(duration: 0.18)) { state.focusedGoalID = on && id != nil ? nil : id } } label: {
            HStack(spacing: 6) {
                if let g { Circle().fill(color(g)).frame(width: 7, height: 7).accessibilityHidden(true) }
                Text(verbatim: title).font(.scaled(size: 12, weight: on ? .semibold : .regular)).lineLimit(1).frame(maxWidth: 230)
                if let g, let p {
                    if g.state == .awaitingApproval { Text("approve").font(Theme.Font.caption).foregroundStyle(Theme.warning) }
                    else if g.state == .planning { Text("planning").font(Theme.Font.caption).foregroundStyle(Theme.agent) }
                    else if !g.tasks.isEmpty { Text("\(p.done)/\(p.total)").font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.dim) }
                }
            }
            .foregroundStyle(on ? Theme.foreground : Theme.mutedForeground)
            .padding(.horizontal, 10).frame(height: 26)
            .background(on ? Theme.secondary : Color.clear, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(on ? Theme.borderStrong : Theme.line))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(g == nil ? "Show the whole board" : "Show only the goal \(title)")
    }

    private func color(_ g: FactoryGoal) -> Color {
        switch g.state {
        case .planning, .running: Theme.agent
        case .awaitingApproval: Theme.warning
        case .done: Theme.success
        case .failed: Theme.danger
        case .cancelled: Theme.faint
        }
    }
}

/// The goal the board is showing: its plan and what you can do about it, above the cards that are its steps.
struct GoalFocus: View {
    @Environment(AppState.self) private var state
    let goal: FactoryGoal
    @State private var open = true
    var body: some View {
        GoalCard(goal: goal, expanded: open || goal.state == .awaitingApproval) { open.toggle() }
            .padding(.horizontal, 24).padding(.bottom, 12)
    }
}

/// Writing a new goal, in a popover from the bar.
struct GoalComposer: View {
    @Environment(AppState.self) private var state
    let done: () -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        let ready = state.scanProvider.ready
        let empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 10) {
            Text("What should exist when it is done?").font(Theme.Font.bodyStrong)
            PromptField(text: $draft, placeholder: "Describe the result, not the steps", maxLines: 8, focus: $focused)
                .padding(8).background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(focused ? Theme.ring : Theme.borderStrong))
            HStack(spacing: 6) {
                ForEach(FactoryAgent.team) { a in AgentBadge(agent: a) }
            }
            HStack {
                Text("An agent plans it. You approve before anything is built. Nothing is pushed.").font(Theme.Font.caption).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button { if let id = state.startGoal(draft) { draft = ""; state.focusedGoalID = id; done() } } label: { Label("Plan it", systemImage: "list.bullet.clipboard") }
                    .buttonStyle(PrimerButtonStyle(accent: true, size: .sm)).disabled(empty || !ready).keyboardShortcut(.return, modifiers: .command)
                    .help(ready ? "Plan it (⌘↩)" : "Add an API key in Settings first")
            }
        }
        .padding(14).frame(width: 460)
        .onAppear { focused = true }
    }
}

/// An agent of the team, as a small labelled mark.
struct AgentBadge: View {
    let agent: FactoryAgent
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: agent.icon).font(.scaled(size: 9.5)).accessibilityHidden(true)
            Text(agent.name).font(.scaled(size: 11.5, weight: .medium)).lineLimit(1)
        }
        .foregroundStyle(Theme.mutedForeground)
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(Theme.secondary, in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
        .help("\(agent.summary) \(agent.canEdit ? "May edit and commit in the goal's worktree." : "Read-only.")")
    }
}

/// One goal: where it stands, what you can do about it now, and, opened, its plan step by step.
struct GoalCard: View {
    @Environment(AppState.self) private var state
    let goal: FactoryGoal
    let expanded: Bool
    let toggle: () -> Void
    @State private var changing = false
    @State private var note = ""

    var body: some View {
        let p = Goals.progress(goal, tasks: state.tasks)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button(action: toggle) {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right").font(.scaled(size: 9, weight: .bold)).foregroundStyle(Theme.faint).rotationEffect(.degrees(expanded ? 90 : 0)).frame(width: 10).accessibilityHidden(true)
                        chip
                        Text(verbatim: goal.title).font(Theme.Font.bodyStrong).lineLimit(1)
                        if goal.plan != nil, !goal.tasks.isEmpty {
                            Text("\(p.done) of \(p.total)").font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.dim)
                            ThinBar(value: Double(p.done) / Double(max(p.total, 1)), tone: p.failed > 0 ? Theme.bad : Theme.success).frame(width: 70)
                        } else if let n = goal.plan?.steps.count { Text("\(n) steps").font(Theme.Font.caption).foregroundStyle(Theme.dim) }
                        if let now = current { Text(verbatim: now).font(Theme.Font.caption).foregroundStyle(Theme.agent).lineLimit(1) }
                        Spacer(minLength: 4)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                actions
            }.padding(.horizontal, 12).frame(minHeight: 38)
            if let e = goal.error, goal.state == .failed, goal.tasks.isEmpty {
                Text(verbatim: e).font(Theme.Font.caption).foregroundStyle(Theme.bad).padding(.horizontal, 12).padding(.bottom, 8)
            }
            if expanded, let plan = goal.plan {
                Rectangle().fill(Theme.lineMuted).frame(height: 1)
                planView(plan)
            }
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(goal.state == .awaitingApproval ? Theme.warning.opacity(0.6) : Theme.line))
    }

    private var chip: some View {
        switch goal.state {
        case .planning: Chip(text: "Planning", tone: .agent, dot: true)
        case .awaitingApproval: Chip(text: "Approve the plan", tone: .warn, dot: true)
        case .running: Chip(text: "Building", tone: .agent, dot: true)
        case .done: Chip(text: "Done", tone: .good, dot: true)
        case .failed: Chip(text: goal.tasks.isEmpty ? "Not planned" : "Stuck", tone: .bad, dot: true)
        case .cancelled: Chip(text: "Stopped", tone: .neutral, dot: true)
        }
    }

    /// The step under way, and who has it.
    private var current: String? {
        guard goal.state == .running, let plan = goal.plan else { return nil }
        for s in plan.steps {
            guard let t = state.task(goal.taskID(step: s.n)) else { continue }
            if t.state == .claimed { return "\(FactoryAgent.named(s.agent)?.name ?? s.agent): \(s.title)" }
            if t.state == .blocked { return "Waiting for you: \(s.title)" }
        }
        return nil
    }

    @ViewBuilder private var actions: some View {
        switch goal.state {
        case .planning:
            if let r = goal.planRun { Button("Watch") { state.openRun(r) }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .xs)) }
            Button("Stop") { state.cancelGoal(goal.id) }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .xs))
        case .awaitingApproval:
            Button { state.approveGoal(goal.id) } label: { Label("Approve and start", systemImage: "checkmark") }.buttonStyle(PrimerButtonStyle(accent: true, size: .sm))
                .help("Each step becomes a task and runs in order. You are asked again only where a step has a question.")
            Button("Change…") { changing = true }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm))
                .popover(isPresented: $changing, arrowEdge: .bottom) { changeForm }
            Button("Discard") { state.cancelGoal(goal.id) }.buttonStyle(PrimerButtonStyle(variant: .ghost, size: .sm))
        case .running:
            Button("Stop") { state.cancelGoal(goal.id) }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .xs))
                .help("Stops the step under way and removes the steps not started. What was built stays on its branch.")
        case .done, .cancelled, .failed:
            if let r = state.goalReviewRun(goal) {
                Button { state.openRun(r.id) } label: { Label("Review the branch", systemImage: "arrow.triangle.branch") }.buttonStyle(PrimerButtonStyle(variant: goal.state == .done ? .default : .outline, size: .sm))
                    .help("Open the last step's run to read the changes and commits, and push when you are ready.")
            }
            if goal.state == .failed, goal.tasks.isEmpty { Button("Plan again") { state.replanGoal(goal.id) }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm)) }
            Button { state.deleteGoal(goal.id) } label: { Image(systemName: "xmark").accessibilityLabel("Remove this goal from the list") }.buttonStyle(PrimerButtonStyle(variant: .ghost, size: .icon)).help("Remove this goal from the list. Its tasks and branch are kept.")
        }
    }

    private var changeForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What should change about this plan?").font(Theme.Font.bodyStrong)
            TextEditor(text: $note).font(Theme.Font.body).scrollContentBackground(.hidden).padding(6).frame(width: 380, height: 100)
                .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.md)).overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.input))
            HStack {
                Spacer()
                Button("Cancel") { changing = false }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm))
                Button("Plan again") { state.replanGoal(goal.id, note: note); note = ""; changing = false }.buttonStyle(PrimerButtonStyle(accent: true, size: .sm))
                    .disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(14)
    }

    // MARK: the plan

    private func planView(_ plan: GoalPlan) -> some View {
        let content = VStack(alignment: .leading, spacing: 12) {
            if !plan.summary.isEmpty { Text(verbatim: plan.summary).font(Theme.Font.body).fixedSize(horizontal: false, vertical: true) }
            if !plan.approach.isEmpty { Text(verbatim: plan.approach).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true) }
            VStack(spacing: 0) { ForEach(plan.steps) { step($0, plan) } }
                .background(Theme.background, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.lineMuted))
            if goal.state == .running || !goal.messages.isEmpty { TeamChannel(goal: goal) }
            if !plan.questions.isEmpty { notes("Decided for you, unless you say otherwise", plan.questions, Theme.warning) }
            if !plan.risks.isEmpty { notes("What could go wrong", plan.risks, Theme.faint) }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
        return Group {
            if Snapshot.active { content } else { ScrollView { content }.frame(maxHeight: 340) }
        }
    }

    private func notes(_ title: String, _ items: [String], _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.scaled(size: 11.5, weight: .semibold)).foregroundStyle(color)
            ForEach(items, id: \.self) { i in
                HStack(alignment: .firstTextBaseline, spacing: 6) { Text("•").foregroundStyle(Theme.faint); Text(verbatim: i).fixedSize(horizontal: false, vertical: true) }.font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground)
            }
        }
    }

    private func step(_ s: GoalPlan.Step, _ plan: GoalPlan) -> some View {
        let task = state.task(goal.taskID(step: s.n))
        let agent = FactoryAgent.named(s.agent) ?? .engineer
        let (word, color): (String, Color) = {
            guard let task else { return goal.tasks.isEmpty ? ("", Theme.faint) : ("Removed", Theme.faint) }
            switch task.state {
            case .done: return ("Done", Theme.success)
            case .failed: return ("Failed", Theme.bad)
            case .claimed: return ("Working", Theme.agent)
            case .blocked: return ("Needs you", Theme.warning)
            case .suspended: return ("Suspended", Theme.faint)
            case .ready: return (TaskBoard.canStart(task, in: state.tasks) ? "Next" : "Waiting", Theme.faint)
            }
        }()
        return Button { if let task { state.openTaskID = task.id } } label: {
            HStack(alignment: .top, spacing: 10) {
                Text("\(s.n)").font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.faint).frame(width: 18, alignment: .trailing)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(verbatim: s.title).font(.scaled(size: 13, weight: .medium)).lineLimit(1)
                        AgentBadge(agent: agent)
                        Text(verbatim: s.size).font(Theme.Font.mono).foregroundStyle(Theme.faint)
                        if !s.dependsOn.isEmpty { Text(verbatim: "after " + s.dependsOn.map(String.init).joined(separator: ", ")).font(Theme.Font.caption).foregroundStyle(Theme.faint) }
                        if let by = s.addedBy { Text(verbatim: "added by \(TeamMessage.name(by))").font(Theme.Font.caption).foregroundStyle(Theme.agent) }
                    }
                    if task == nil || task?.state == .claimed || task?.state == .failed {
                        ForEach(s.acceptance, id: \.self) { a in
                            HStack(alignment: .firstTextBaseline, spacing: 5) { Image(systemName: "square").font(.scaled(size: 9)).foregroundStyle(Theme.faint).accessibilityHidden(true); Text(verbatim: a).fixedSize(horizontal: false, vertical: true) }
                                .font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground)
                        }
                        if !s.verification.isEmpty { Text(verbatim: "Verify: " + s.verification).font(Theme.Font.mono).foregroundStyle(Theme.faint).lineLimit(1).truncationMode(.middle) }
                    }
                }
                Spacer(minLength: 6)
                if !word.isEmpty {
                    HStack(spacing: 5) { Circle().fill(color).frame(width: 6, height: 6).accessibilityHidden(true); Text(word).foregroundStyle(color) }.font(.scaled(size: 12, weight: .medium)).fixedSize()
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: s.n == plan.steps.count ? 0 : 1) }
            .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(task == nil).help(task == nil ? "" : "Open this step's task")
    }
}


/// What the agents on a goal said to each other and to you, and a box to say something to them. A message you post is in the brief of
/// every step that starts after it.
struct TeamChannel: View {
    @Environment(AppState.self) private var state
    let goal: FactoryGoal
    @State private var draft = ""
    @State private var to = "team"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Team channel").font(.scaled(size: 11.5, weight: .semibold)).foregroundStyle(Theme.mutedForeground)
            if goal.messages.isEmpty {
                Text("Nothing said yet. Agents leave notes for each other here, ask each other for work, and send work back from review.").font(Theme.Font.caption).foregroundStyle(Theme.faint)
            }
            ForEach(goal.messages.suffix(14)) { m in message(m) }
            if goal.isOpen {
                HStack(spacing: 8) {
                    Menu {
                        Button("The whole team") { to = "team" }
                        ForEach(FactoryAgent.team) { a in Button(a.name) { to = a.id } }
                    } label: { Text(verbatim: "To " + TeamMessage.name(to)).font(Theme.Font.caption) }
                    .menuStyle(.borderlessButton).fixedSize()
                    TextField("Tell the team something: a decision, a constraint, what to watch for…", text: $draft).textFieldStyle(.plain).font(Theme.Font.body).onSubmit { send() }
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.md)).overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.input))
                    Button("Post") { send() }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .xs)).disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .help("Every step that starts after this is told. A step already running is not.")
                }
            }
        }
    }

    private func send() { state.postToTeam(goal.id, draft, to: to); draft = "" }

    private func message(_ m: TeamMessage) -> some View {
        let (icon, color): (String, Color) = switch m.kind {
        case .note: ("text.bubble", Theme.accent)
        case .request: ("arrowshape.turn.up.right", Theme.agent)
        case .review: ("checkmark.seal", m.text.hasPrefix("Approved") ? Theme.success : Theme.warning)
        case .system: ("exclamationmark.triangle", Theme.warning)
        }
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).font(.scaled(size: 10)).foregroundStyle(color).frame(width: 14).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(verbatim: TeamMessage.name(m.from)).font(.scaled(size: 12, weight: .semibold))
                    Image(systemName: "arrow.right").font(.scaled(size: 8)).foregroundStyle(Theme.faint).accessibilityHidden(true)
                    Text(verbatim: m.to == "team" ? "everyone" : TeamMessage.name(m.to)).font(.scaled(size: 12)).foregroundStyle(m.to == "you" ? Theme.warning : Theme.mutedForeground)
                    if let n = m.step { Text(verbatim: "step \(n)").font(Theme.Font.mono).foregroundStyle(Theme.faint) }
                    Text(verbatim: Ago.short(m.at) == "now" ? "just now" : Ago.short(m.at) + " ago").font(Theme.Font.caption).foregroundStyle(Theme.faint)
                }
                Text(verbatim: m.text).font(Theme.Font.caption).foregroundStyle(Theme.foreground).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
    }
}
