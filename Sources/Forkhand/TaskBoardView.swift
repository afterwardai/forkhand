import SwiftUI
import ForkhandCore

struct TaskCard: View {
    @Environment(AppState.self) private var state
    let task: FactoryTask

    var body: some View {
        let waiting = TaskBoard.waitingOn(task, in: state.tasks)
        let stuck = TaskBoard.isStuck(task, in: state.tasks)
        Button { state.openTaskID = task.id } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    if let a = state.agent(for: task) { AgentAvatar(id: a.id, icon: a.icon, size: 18).help(a.name) }
                    stateChip
                    if let n = task.prNumber { Text(Theme.prNumber(n)).font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.faint).opensPR(n) }
                    Spacer(minLength: 4)
                    if task.runIDs.count > 1 { Text("attempt \(task.runIDs.count)").font(Theme.Font.caption).foregroundStyle(Theme.faint) }
                }
                Text(verbatim: task.title).font(.scaled(size: 12.5, weight: .medium)).lineLimit(2).multilineTextAlignment(.leading)
                GoalTag(task: task)
                if let q = task.question, task.state == .blocked {
                    Text(verbatim: q).font(Theme.Font.caption).foregroundStyle(Theme.warning).lineLimit(3).multilineTextAlignment(.leading)
                } else if !waiting.isEmpty {
                    Label(stuck ? "Needs \"\(waiting[0].title)\", which failed" : "After \"\(waiting[0].title)\"" + (waiting.count > 1 ? " and \(waiting.count - 1) more" : ""), systemImage: stuck ? "exclamationmark.triangle" : "arrow.turn.down.right")
                        .font(Theme.Font.caption).foregroundStyle(stuck ? Theme.danger : Theme.mutedForeground).lineLimit(2).multilineTextAlignment(.leading)
                } else if let f = task.followUp, task.state == .ready {
                    Label("Runs \(f.due.formatted(.relative(presentation: .named)))", systemImage: "clock").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground)
                } else if let last = task.thread.last, last.kind == .result || last.kind == .failed {
                    Text(verbatim: last.text).font(Theme.Font.caption).foregroundStyle(last.kind == .failed ? Theme.danger : Theme.mutedForeground).lineLimit(2).multilineTextAlignment(.leading)
                }
            }
            .laneCard(edge: task.state == .blocked ? Theme.warning : task.state == .claimed ? Theme.agent : task.state == .failed ? Theme.danger : Theme.border)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if task.state == .failed { Button("Try again") { state.retryTask(task.id) } }
            Button("Delete task", role: .destructive) { state.deleteTask(task.id) }
        }
    }

    @ViewBuilder private var stateChip: some View {
        let label = state.choice(for: task.job)?.title ?? (task.job == "follow-up" ? "Follow-up" : task.job)
        switch task.state {
        case .claimed: Chip(text: label, tone: .agent, dot: true)
        case .blocked: Chip(text: task.hold == .awaitingApproval ? "Needs approval" : "Question", tone: .warn, dot: true)
        case .failed: Chip(text: "Failed", tone: .bad)
        case .done: Chip(text: label, tone: .good, icon: "checkmark")
        case .ready: Chip(text: label, tone: .neutral)
        case .suspended: Chip(text: "Suspended", tone: .neutral, icon: "pause.circle")
        }
    }
}

/// One task's thread: the brief, each attempt, the questions and answers, and the result. A held task is answered here.
struct TaskSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let taskID: String
    @State private var answer = ""

    var body: some View {
        if let t = state.task(taskID) {
            let waiting = TaskBoard.waitingOn(t, in: state.tasks)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: t.title).font(Theme.Font.title).lineLimit(2)
                        HStack(spacing: 8) {
                            Chip(text: TaskBoard.column(t, in: state.tasks).title, tone: t.state == .blocked ? .warn : t.state == .failed ? .bad : t.state == .done ? .good : t.state == .claimed ? .agent : .neutral)
                            if let n = t.prNumber { Button(Theme.prNumber(n)) { dismiss(); state.openPR(n) }.buttonStyle(.plain).font(Theme.Font.mono).foregroundStyle(Theme.info) }
                            if !waiting.isEmpty { Text("after " + waiting.map { "\"\($0.title)\"" }.joined(separator: ", ")).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).lineLimit(1) }
                        }
                    }
                    Spacer()
                    Button("Done") { dismiss() }.buttonStyle(PrimerButtonStyle()).keyboardShortcut(.cancelAction)
                }.padding(15)
                Rectangle().fill(Theme.line).frame(height: 1)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        TaskThreadList(task: t)
                        if let plan = waitingPlan(t) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("The plan").font(Theme.Font.bodyStrong)
                                MarkdownView(text: plan.output ?? "").padding(10).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                            }.padding(.horizontal, 18).padding(.vertical, 6)
                        }
                    }.padding(.vertical, 5)
                }
                Rectangle().fill(Theme.line).frame(height: 1)
                footer(t)
            }
            .frame(width: 640, height: 600).background(Theme.popover)
        }
    }

    /// The run whose plan this task is held for, if that is why it waits.
    private func waitingPlan(_ t: FactoryTask) -> JobRun? {
        guard t.state == .blocked, t.hold == .awaitingApproval, let r = t.lastRun.flatMap({ state.jobRun($0) }), r.status == .awaitingApproval else { return nil }
        return r
    }

    @ViewBuilder private func footer(_ t: FactoryTask) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if t.state == .blocked, t.hold == .needsInput {
                TextField("Your answer. The task goes back to the queue with it.", text: $answer, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...4)
                    .onSubmit { send(t) }
            }
            HStack(spacing: 8) {
                Button(role: .destructive) { state.deleteTask(t.id); dismiss() } label: { Label("Delete", systemImage: "trash") }.buttonStyle(PrimerButtonStyle(variant: .ghost))
                Spacer()
                if let run = t.lastRun, state.jobRun(run) != nil {
                    Button { dismiss(); state.openRun(run) } label: { Label("Open the run", systemImage: "arrow.up.right.square") }.buttonStyle(PrimerButtonStyle(variant: .outline))
                }
                if let plan = waitingPlan(t) {
                    Button("Decline") { state.rejectPlan(plan.id) }.buttonStyle(PrimerButtonStyle())
                    Button { state.approvePlan(plan.id, plan: plan.output ?? "") } label: { Label("Approve and build", systemImage: "hammer") }
                        .buttonStyle(PrimerButtonStyle(variant: .default)).disabled(!state.scanProvider.ready)
                        .help("The agent writes the change in its own worktree and commits. Nothing is pushed.")
                }
                if t.state == .blocked { Button { state.suspendTask(t.id, reason: "Cancelled by you.") } label: { Label("Suspend", systemImage: "pause.circle") }.buttonStyle(PrimerButtonStyle(variant: .outline)).help("Cancel the question for now. It moves to Suspended and can be resumed.") }
                if t.state == .suspended { Button { state.resumeTask(t.id) } label: { Label("Resume", systemImage: "play.circle") }.buttonStyle(PrimerButtonStyle(variant: .default)) }
                if t.state == .failed { Button { state.retryTask(t.id) } label: { Label("Try again", systemImage: "arrow.clockwise") }.buttonStyle(PrimerButtonStyle(variant: .default)) }
                if t.state == .blocked, t.hold == .needsInput {
                    Button { send(t) } label: { Label("Answer and continue", systemImage: "paperplane") }.buttonStyle(PrimerButtonStyle(variant: .default))
                        .disabled(answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !state.scanProvider.ready)
                }
            }
        }.padding(12)
    }

    private func send(_ t: FactoryTask) { state.answerTask(t.id, answer); answer = "" }
}

/// Add a task: which job, on what, the brief, and what it should wait for.
struct TaskComposer: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State private var jobID = JobKind.reviewPR.rawValue
    @State private var prNumber: Int?
    @State private var what = ""
    @State private var owns = ""
    @State private var outOfScope = ""
    @State private var doneWhen = ""
    @State private var after: String = ""

    var body: some View {
        let choices = state.jobChoices(pullRequest: true) + state.jobChoices(pullRequest: false)
        let choice = choices.first { $0.id == jobID } ?? choices.first
        let open = state.tasks.filter(\.isOpen)
        VStack(alignment: .leading, spacing: 14) {
            Text("New task").font(Theme.Font.title)
            Text("It starts when what it waits for is done and an agent is free. Write the brief for someone who has never seen this code.").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
            row("Job") {
                Picker("", selection: $jobID) { ForEach(choices) { Text($0.title).tag($0.id) } }.labelsHidden().frame(maxWidth: 280)
            }
            if choice?.isPR == true {
                row("Pull request") {
                    Picker("", selection: $prNumber) {
                        Text("Choose…").tag(Int?.none)
                        ForEach(state.pullRequests.prefix(60)) { Text(verbatim: "\(Theme.prNumber($0.number)) \($0.title.prefix(60))").tag(Int?.some($0.number)) }
                    }.labelsHidden().frame(maxWidth: 440)
                }
            }
            row(choice?.isPR == true ? "Note" : "What to do") {
                TextField(choice?.isPR == true ? "Anything the agent should know (optional)" : "What to build, in a sentence or two", text: $what, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(2...5)
            }
            if choice?.writes == true {
                row("Owns") { TextField("Folders or files it may change, separated by commas (optional)", text: $owns).textFieldStyle(.roundedBorder) }
                row("Out of scope") { TextField("What to leave alone (optional)", text: $outOfScope).textFieldStyle(.roundedBorder) }
                row("Done when") { TextField("The command or check that proves it works (optional)", text: $doneWhen).textFieldStyle(.roundedBorder) }
            }
            row("Start after") {
                Picker("", selection: $after) {
                    Text("Right away").tag("")
                    ForEach(open) { Text(verbatim: String($0.title.prefix(60))).tag($0.id) }
                }.labelsHidden().frame(maxWidth: 440)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(PrimerButtonStyle()).keyboardShortcut(.cancelAction)
                Button("Add task") {
                    guard let choice else { return }
                    let brief = FactoryTask.Brief(what: what, owns: owns.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }, outOfScope: outOfScope, doneWhen: doneWhen)
                    state.createTask(choice, pr: prNumber.flatMap { state.pullRequest($0) }, brief: brief, needs: after.isEmpty ? [] : [after])
                    dismiss()
                }
                .buttonStyle(PrimerButtonStyle(variant: .default)).keyboardShortcut(.defaultAction)
                .disabled(choice == nil || (choice?.isPR == true ? prNumber == nil : what.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }
        .padding(22).frame(width: 600).background(Theme.popover)
    }

    private func row<V: View>(_ label: String, @ViewBuilder _ content: () -> V) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).font(Theme.Font.bodyStrong).frame(width: 96, alignment: .leading)
            content()
        }
    }
}

/// Shown on a run whose task is held for an answer: the question, and a place to answer it.
struct QuestionBar: View {
    @Environment(AppState.self) private var state
    let task: FactoryTask
    @State private var answer = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("The agent stopped to ask you", systemImage: "questionmark.circle.fill").font(Theme.Font.bodyStrong).foregroundStyle(Theme.warning)
            Text(verbatim: task.question ?? "").font(Theme.Font.body).foregroundStyle(Theme.foreground).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            HStack(spacing: 8) {
                TextField("Your answer", text: $answer, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...3).onSubmit { send() }
                Button { send() } label: { Label("Answer and continue", systemImage: "paperplane") }.buttonStyle(PrimerButtonStyle(variant: .default))
                    .disabled(answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !state.scanProvider.ready)
            }
            Text("The task goes back to the queue with your answer. A job that edits carries on in the same worktree, so its work so far is kept.").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground)
        }
        .padding(.horizontal, 16).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.warning.opacity(0.08))
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private func send() { state.answerTask(task.id, answer); answer = "" }
}

/// A task's thread as a list: the brief, each attempt, questions, answers and results, oldest first.
struct TaskThreadList: View {
    let task: FactoryTask
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { ForEach(task.thread) { n in note(n) } }
    }

    private func note(_ n: FactoryTask.Note) -> some View {
        let (icon, color): (String, Color) = switch n.kind {
        case .brief: ("doc.text", Theme.mutedForeground)
        case .suspended: ("pause.circle", Theme.faint)
        case .started: ("play.circle", Theme.agent)
        case .question: ("questionmark.circle.fill", Theme.warning)
        case .answer: ("arrowshape.turn.up.left.fill", Theme.info)
        case .result: ("checkmark.circle.fill", Theme.success)
        case .failed: ("xmark.octagon.fill", Theme.danger)
        case .followUp: ("clock", Theme.mutedForeground)
        }
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).font(.scaled(size: 13)).foregroundStyle(color).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: label(n)).font(Theme.Font.bodyStrong)
                    Text(verbatim: n.at.formatted(.relative(presentation: .named))).font(Theme.Font.caption).foregroundStyle(Theme.faint)
                }
                Text(verbatim: n.text).font(Theme.Font.body).foregroundStyle(Theme.foreground).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }.padding(.horizontal, 18).padding(.vertical, 7).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func label(_ n: FactoryTask.Note) -> String {
        switch n.kind {
        case .brief: "\(n.author) asked"; case .started: "Agent"; case .question: "Agent asks"; case .answer: "You answered"
        case .result: "Result"; case .failed: "Failed"; case .followUp: "Follow-up"; case .suspended: "Suspended"
        }
    }
}

/// Which goal a task is a step of, on its card. Choosing it shows the board for that goal.
struct GoalTag: View {
    @Environment(AppState.self) private var state
    let task: FactoryTask
    var body: some View {
        if let id = task.goalID, let g = state.goals.first(where: { $0.id == id }), state.focusedGoalID != id {
            Button { withAnimation(.snappy(duration: 0.18)) { state.focusedGoalID = id } } label: {
                Label((task.step.map { "Step \($0) · " } ?? "") + g.title, systemImage: "target").font(Theme.Font.caption).foregroundStyle(Theme.agent).lineLimit(1)
            }.buttonStyle(.plain).help("Show only this goal on the board")
        }
    }
}
