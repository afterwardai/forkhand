import SwiftUI
import ForkhandCore

/// One goal as a conversation. On the left, a chat: every agent's report, question and result as it happens, with a box to talk to the team.
/// On the right, the goal's steps as a timeline; expanded, the same work as the kanban board.
struct GoalRoom<Board: View>: View {
    @Environment(AppState.self) private var state
    let goal: FactoryGoal
    @ViewBuilder let board: () -> Board
    @State private var expanded = false
    @State private var draft = ""
    @State private var to = "team"
    /// What the thread shows of a working agent: just that it is working and on what, or every thought and tool call.
    @State private var everyStep = false
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if expanded {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Text("Board").font(Theme.Font.headline)
                        Text(verbatim: goal.title).font(Theme.Font.caption).foregroundStyle(Theme.faint).lineLimit(1)
                        Spacer()
                        Button { withAnimation(.snappy(duration: 0.2)) { expanded = false } } label: { Label("Back to the chat", systemImage: "arrow.down.right.and.arrow.up.left") }
                            .buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm))
                    }.padding(.horizontal, 24).padding(.bottom, 10)
                    board()
                }
            } else {
                HStack(alignment: .top, spacing: 12) {
                    thread.frame(maxWidth: .infinity, maxHeight: .infinity).island()
                    timeline.frame(width: 380).frame(maxHeight: .infinity).island()
                }.padding(.horizontal, 24).padding(.bottom, 16)
            }
        }
    }

    // MARK: the thread

    private struct Line: Identifiable {
        let id: String
        let at: Date
        let who: String            // display name
        let icon: String
        let mine: Bool
        let kind: Kind
        let text: String
        var task: FactoryTask?
        var step: Int?
        enum Kind { case say, question, answer, result, failed, system, started }
    }

    private func agentOf(_ t: FactoryTask) -> FactoryAgent? {
        guard let n = t.step, let id = goal.plan?.steps.first(where: { $0.n == n })?.agent else { return nil }
        return FactoryAgent.named(id)
    }

    private var lines: [Line] {
        var out: [Line] = []
        if let plan = goal.plan {
            out.append(Line(id: "plan", at: goal.createdAt, who: "Planner", icon: "list.bullet.clipboard", mine: false, kind: .say,
                            text: plan.summary.isEmpty ? "Planned \(plan.steps.count) steps." : plan.summary + "\n\nPlanned \(plan.steps.count) steps."))
        }
        let tasks = goal.tasks.values.compactMap { id in state.tasks.first { $0.id == id } }
        var answered = Set<String>()
        for t in tasks {
            let agent = agentOf(t)
            for n in t.thread where n.kind != .brief {
                if n.kind == .answer { answered.insert(n.text) }
                let (kind, who, icon): (Line.Kind, String, String) = switch n.kind {
                case .started: (.started, agent?.name ?? "Agent", agent?.icon ?? "sparkles")
                case .question: (.question, agent?.name ?? "Agent", agent?.icon ?? "sparkles")
                case .answer: (.answer, "You", "person.fill")
                case .result: (.result, agent?.name ?? "Agent", agent?.icon ?? "sparkles")
                case .failed: (.failed, agent?.name ?? "Factory", agent?.icon ?? "exclamationmark.triangle")
                case .suspended: (.system, "Factory", "pause.circle")
                case .followUp, .brief: (.system, "Factory", "clock")
                }
                out.append(Line(id: n.id, at: n.at, who: who, icon: icon, mine: kind == .answer, kind: kind, text: n.text, task: t, step: t.step))
            }
        }
        for m in goal.messages where !(m.from == "you" && answered.contains(m.text)) {
            let fromYou = m.from == "you", sys = m.kind == .system
            let a = FactoryAgent.named(m.from)
            let to = m.to == "team" || m.to == "you" ? "" : " to \(TeamMessage.name(m.to))"
            out.append(Line(id: m.id, at: m.at, who: (fromYou ? "You" : sys ? "Factory" : (a?.name ?? m.from)) + to, icon: fromYou ? "person.fill" : (a?.icon ?? "gearshape"),
                            mine: fromYou, kind: sys ? .system : .say, text: m.text, step: m.step))
        }
        return out.sorted { $0.at < $1.at }
    }

    private var thread: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.line).frame(height: 1)
            ScrollViewReader { proxy in
                let all = lines
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if goal.state == .awaitingApproval { approval }
                        ForEach(all) { l in row(l).id(l.id) }
                        ForEach(running) { t in LiveStep(task: t, agent: agentOf(t), detailed: everyStep).id("live-" + t.id) }
                        if all.isEmpty && goal.state == .planning { Text("The planner is reading the repository…").font(Theme.Font.caption).foregroundStyle(Theme.faint) }
                    }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                }
                .defaultScrollAnchor(.bottom)
                .onChange(of: all.last?.id) { _, id in if let id { withAnimation(.snappy(duration: 0.2)) { proxy.scrollTo(id, anchor: .bottom) } } }
            }
            Rectangle().fill(Theme.line).frame(height: 1)
            composer
        }
    }

    /// The steps an agent has right now.
    private var running: [FactoryTask] {
        goal.tasks.values.compactMap { id in state.tasks.first { $0.id == id } }.filter { $0.state == .claimed }.sorted { ($0.step ?? 0) < ($1.step ?? 0) }
    }

    private var header: some View {
        let p = Goals.progress(goal, tasks: state.tasks)
        return HStack(spacing: 10) {
            Image(systemName: "target").foregroundStyle(Theme.agent).accessibilityHidden(true)
            Text(verbatim: goal.title).font(Theme.Font.bodyStrong).lineLimit(1)
            ForEach(running) { t in
                HStack(spacing: 5) {
                    Circle().fill(Theme.agent).frame(width: 6, height: 6).accessibilityHidden(true)
                    Text(verbatim: agentOf(t)?.name ?? "Agent").font(Theme.Font.caption).foregroundStyle(Theme.agent).lineLimit(1)
                }.padding(.horizontal, 7).frame(height: 20).background(Theme.agent.opacity(0.12), in: Capsule())
                    .help("\(agentOf(t)?.name ?? "An agent") is working on step \(t.step.map(String.init) ?? "")")
            }
            Spacer(minLength: 8)
            if !goal.tasks.isEmpty { Text("\(p.done) of \(p.total) steps").font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.dim) }
            Picker("Detail", selection: $everyStep) { Text("Conversation").tag(false); Text("Every step").tag(true) }
                .pickerStyle(.segmented).labelsHidden().frame(width: 190).help("Conversation shows what agents say. Every step adds their thinking and tool calls as they work.")
            if goal.state == .running { Button("Stop") { state.cancelGoal(goal.id) }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .xs)) }
            if let r = state.goalReviewRun(goal), !goal.isOpen || goal.state == .running {
                Button { state.openRun(r.id) } label: { Label("Review the branch", systemImage: "arrow.triangle.branch") }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .xs))
            }
        }.padding(.horizontal, 16).frame(height: 44)
    }

    /// The plan, waiting for a yes: the same card as before, but in the conversation.
    private var approval: some View {
        GoalCard(goal: goal, expanded: true) {}
    }

    @ViewBuilder private func row(_ l: Line) -> some View {
        if l.kind == .system || l.kind == .started {
            HStack(spacing: 6) {
                Image(systemName: l.icon).font(.scaled(size: 10)).accessibilityHidden(true)
                Text(verbatim: l.kind == .started ? "\(l.who) · \(l.text)" : l.text).lineLimit(2)
                Text(l.at, style: .time)
            }.font(Theme.Font.caption).foregroundStyle(Theme.faint).frame(maxWidth: .infinity, alignment: .center)
        } else if l.mine {
            HStack {
                Spacer(minLength: 60)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(verbatim: l.text).font(Theme.Font.body).padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Theme.secondary, in: RoundedRectangle(cornerRadius: 14)).textSelection(.enabled)
                    Text(l.at, style: .time).font(Theme.Font.caption).foregroundStyle(Theme.faint)
                }
            }
        } else {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: l.icon).font(.scaled(size: 12)).foregroundStyle(l.kind == .failed ? Theme.danger : Theme.agent)
                    .frame(width: 26, height: 26).background(Theme.card, in: Circle()).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(verbatim: l.who).font(Theme.Font.bodyStrong)
                        if let n = l.step { Text("step \(n)").font(Theme.Font.mono).foregroundStyle(Theme.faint) }
                        if l.kind == .question { Chip(text: "Asks you", tone: .warn, dot: true) }
                        if l.kind == .failed { Chip(text: "Failed", tone: .bad) }
                        Text(l.at, style: .time).font(Theme.Font.caption).foregroundStyle(Theme.faint)
                    }
                    Text(verbatim: l.text).font(Theme.Font.body).foregroundStyle(l.kind == .failed ? Theme.danger : Theme.foreground)
                        .lineLimit(l.kind == .result ? 12 : nil).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    if l.kind == .result || l.kind == .failed || l.kind == .question, let run = l.task?.lastRun.flatMap({ state.jobRun($0) }), state.events(of: run).contains(where: { $0.kind == .tool || $0.kind == .thought }) {
                        WorkLog(run: run, live: false)
                    }
                    if l.kind == .question, let t = l.task, t.state == .blocked, t.question == l.text { QuickAnswer(task: t) }
                    if l.kind == .result || l.kind == .failed, let t = l.task, let run = t.lastRun, state.jobRun(run) != nil {
                        Button("Open the run") { state.openRun(run) }.buttonStyle(.plain).font(Theme.Font.caption).foregroundStyle(Theme.info)
                    }
                }
            }
        }
    }

    /// The box follows the one for a new chat: the text on top, a bar under it with who it is for and the send button. Smaller, and no model choice:
    /// each step runs with its own agent's model.
    private var composer: some View {
        let waiting = state.tasks.contains { $0.goalID == goal.id && $0.state == .blocked && $0.hold == .needsInput }
        let agents = Array(Set((goal.plan?.steps ?? []).map(\.agent))).compactMap { FactoryAgent.named($0) }.sorted { $0.name < $1.name }
        let empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 0) {
            PromptField(text: $draft, placeholder: waiting ? "Answer the agent, or tell the team something…" : "Tell the team: a decision, a constraint, what to watch for…",
                        minLines: 1, maxLines: 6, focus: $focused) { send() }
                .padding(.horizontal, 10).padding(.vertical, 6)
            Rectangle().fill(Theme.lineMuted).frame(height: 1)
            HStack(spacing: 10) {
                Menu {
                    Button { to = "team" } label: { Label("The whole team", systemImage: "person.3") }
                    Divider()
                    ForEach(agents) { a in Button { to = a.id } label: { Label(a.name, systemImage: a.icon) } }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: to == "team" ? "person.3" : (FactoryAgent.named(to)?.icon ?? "person")).font(.scaled(size: 10)).accessibilityHidden(true)
                        Text(verbatim: "To " + (to == "team" ? "the team" : TeamMessage.name(to))).font(.scaled(size: 11.5, weight: .medium))
                    }.foregroundStyle(Theme.info)
                }.menuStyle(.borderlessButton).fixedSize().help("Who this is for. Each agent reads it when its step starts.")
                Text(waiting ? "Answers the agent that is waiting for you" : "↵ send   ⇧↵ new line").font(Theme.Font.caption).foregroundStyle(Theme.faint).lineLimit(1)
                Spacer(minLength: 4)
                Button { send() } label: { Label("Send", systemImage: "arrow.up") }
                    .buttonStyle(PrimerButtonStyle(variant: .default, size: .xs)).disabled(empty)
            }.padding(.horizontal, 10).padding(.vertical, 5)
        }
        .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.lg))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg).strokeBorder(focused ? Theme.ring : Theme.input))
        .padding(12)
    }

    private func send() {
        state.postToTeam(goal.id, draft, to: to); draft = ""
    }

    // MARK: the timeline

    private var timeline: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Timeline").font(Theme.Font.headline)
                Spacer()
                Button { withAnimation(.snappy(duration: 0.2)) { expanded = true } } label: { Label("Board", systemImage: "arrow.up.left.and.arrow.down.right") }
                    .buttonStyle(PrimerButtonStyle(variant: .outline, size: .xs)).help("Show every step as a kanban board")
            }.padding(.horizontal, 14).frame(height: 44)
            Rectangle().fill(Theme.line).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let plan = goal.plan {
                        ForEach(Array(plan.steps.enumerated()), id: \.element.n) { i, s in step(s, last: i == plan.steps.count - 1) }
                    } else {
                        Text("No plan yet.").font(Theme.Font.caption).foregroundStyle(Theme.faint)
                    }
                }.padding(14)
            }
        }
    }

    private func step(_ s: GoalPlan.Step, last: Bool) -> some View {
        let t = state.task(goal.taskID(step: s.n))
        let (color, icon, word): (Color, String, String) = {
            guard let t else { return (Theme.faint, "circle.dashed", goal.tasks.isEmpty ? "Planned" : "Removed") }
            switch t.state {
            case .done: return (Theme.success, "checkmark.circle.fill", "Done")
            case .failed: return (Theme.danger, "xmark.circle.fill", "Failed")
            case .claimed: return (Theme.agent, "circle.inset.filled", "Working")
            case .blocked: return (Theme.warning, "questionmark.circle.fill", "Needs you")
            case .suspended: return (Theme.faint, "pause.circle", "Suspended")
            case .ready: return (Theme.faint, "circle", TaskBoard.canStart(t, in: state.tasks) ? "Next" : "Waiting")
            }
        }()
        let agent = FactoryAgent.named(s.agent)
        return Button { if let t { state.openTaskID = t.id } } label: {
            HStack(alignment: .top, spacing: 10) {
                VStack(spacing: 0) {
                    Image(systemName: icon).font(.scaled(size: 13)).foregroundStyle(color).frame(width: 18, height: 18).accessibilityHidden(true)
                    if !last { Rectangle().fill(Theme.line).frame(width: 1).frame(maxHeight: .infinity) }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: s.title).font(Theme.Font.body).foregroundStyle(Theme.foreground).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        Text(verbatim: "\(s.n) · \(agent?.name ?? s.agent)").font(Theme.Font.caption).foregroundStyle(Theme.faint)
                        Text(word).font(Theme.Font.caption).foregroundStyle(color)
                        if let by = s.addedBy { Text("added by \(TeamMessage.name(by))").font(Theme.Font.caption).foregroundStyle(Theme.faint) }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.bottom, 12).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

/// An answer box under a question in the thread.
struct QuickAnswer: View {
    @Environment(AppState.self) private var state
    let task: FactoryTask
    @State private var text = ""
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 8) {
            PromptField(text: $text, placeholder: "Your answer", minLines: 1, maxLines: 4, focus: $focused) { send() }
                .padding(.horizontal, 8).padding(.vertical, 2)
                .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.borderStrong))
            Button("Answer") { send() }.buttonStyle(PrimerButtonStyle(variant: .default, size: .sm))
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !state.scanProvider.ready)
        }
    }
    private func send() { state.answerTask(task.id, text); text = "" }
}

/// A step an agent has right now: who, how long, and what it is doing, with its thinking and tool calls as they come.
struct LiveStep: View {
    @Environment(AppState.self) private var state
    let task: FactoryTask
    let agent: FactoryAgent?
    var detailed = true
    var body: some View {
        let run = task.lastRun.flatMap { state.jobRun($0) }
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: agent?.icon ?? "sparkles").font(.scaled(size: 12)).foregroundStyle(Theme.agent)
                .frame(width: 26, height: 26).background(Theme.agent.opacity(0.14), in: Circle()).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(verbatim: agent?.name ?? "Agent").font(Theme.Font.bodyStrong)
                    if let n = task.step { Text("step \(n)").font(Theme.Font.mono).foregroundStyle(Theme.faint) }
                    Chip(text: run?.status == .queued ? "Waiting for a slot" : "Working", tone: .agent, dot: true)
                    if let at = run?.startedAt {
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            let s = max(0, Int(ctx.date.timeIntervalSince(at)))
                            Text(verbatim: String(format: "%d:%02d", s / 60, s % 60)).font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.faint)
                        }
                    }
                }
                Text(verbatim: task.title).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).lineLimit(2)
                if let run, !detailed {
                    // The conversation view: one line for what it is doing now.
                    Text(verbatim: state.liveLine(run.id) ?? "Starting…").font(Theme.Font.caption).foregroundStyle(Theme.dim).lineLimit(1)
                }
                if let run, detailed {
                    WorkLog(run: run, live: true)
                    if let p = state.liveReply(run.id), !(p.text.isEmpty && p.thinking.isEmpty) {
                        Text(verbatim: p.text.isEmpty ? "Thinking: " + String(p.thinking.suffix(240)) : String(p.text.suffix(240))).font(Theme.Font.caption.italic())
                            .foregroundStyle(Theme.dim).lineLimit(4).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10).background(Theme.card.opacity(0.6), in: RoundedRectangle(cornerRadius: Theme.Radius.lg))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg).strokeBorder(Theme.agent.opacity(0.3)))
    }
}

/// What an agent did on the way: its thinking and each tool it used. Open while the step runs; folded to one line afterwards.
struct WorkLog: View {
    @Environment(AppState.self) private var state
    let run: JobRun
    let live: Bool
    @State private var open: Bool

    init(run: JobRun, live: Bool) { self.run = run; self.live = live; _open = State(initialValue: live) }

    var body: some View {
        let steps = state.events(of: run).filter { $0.kind == .tool || $0.kind == .thought }
        let tools = steps.filter { $0.kind == .tool }.count
        VStack(alignment: .leading, spacing: 4) {
            Button { withAnimation(.snappy(duration: 0.15)) { open.toggle() } } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right").font(.scaled(size: 8, weight: .bold)).rotationEffect(.degrees(open ? 90 : 0)).accessibilityHidden(true)
                    Text(live ? (steps.isEmpty ? "Starting…" : "Working: \(tools) tool call\(tools == 1 ? "" : "s")")
                              : "Worked: \(tools) tool call\(tools == 1 ? "" : "s")" + (steps.contains { $0.kind == .thought } ? ", with thinking" : ""))
                }.font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if open {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(steps.suffix(live ? 10 : 60)) { e in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: e.kind == .thought ? "brain" : "wrench.and.screwdriver").font(.scaled(size: 9)).foregroundStyle(e.isError ? Theme.danger : Theme.faint).frame(width: 12).accessibilityHidden(true)
                            if e.kind == .thought {
                                Text(verbatim: String(e.text.prefix(400))).font(Theme.Font.caption.italic()).foregroundStyle(Theme.dim).lineLimit(3)
                            } else {
                                (Text(verbatim: e.title + " ").font(Theme.Font.mono).foregroundStyle(Theme.mutedForeground)
                                 + Text(verbatim: String(String(e.text.split(separator: "\n").first ?? "").prefix(120))).font(Theme.Font.mono).foregroundStyle(e.isError ? Theme.danger : Theme.faint)).lineLimit(1)
                            }
                        }
                    }
                }.padding(.leading, 4)
            }
        }
    }
}
