import SwiftUI
import BetterGitCore

/// The board of tasks: what waits on something, what an agent can take, what one is doing, what is held for you, and what is finished.
struct TaskBoardView: View {
    @Environment(AppState.self) private var state
    var body: some View {
        let cols = TaskBoard.columns(state.tasks)
        GeometryReader { g in
            let row = HStack(alignment: .top, spacing: 12) {
                ForEach(TaskBoard.Column.allCases) { c in column(c, cols[c] ?? []).frame(minWidth: 240) }
            }.padding(.horizontal, 24).padding(.bottom, 20)
            if Snapshot.active { row.frame(width: g.size.width, height: g.size.height, alignment: .top) }
            else { ScrollView(.horizontal) { row.frame(minWidth: g.size.width, minHeight: g.size.height, maxHeight: g.size.height) } }
        }
        .sheet(item: Binding(get: { state.task(state.openTaskID) }, set: { state.openTaskID = $0?.id })) { t in TaskSheet(taskID: t.id) }
        .onAppear { state.loadJobs() }
    }

    private func column(_ c: TaskBoard.Column, _ tasks: [FactoryTask]) -> some View {
        let shown = c == .done ? Array(tasks.prefix(20)) : tasks
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: icon(c)).font(.scaled(size: 12)).foregroundStyle(c == .needsYou && !tasks.isEmpty ? Theme.warning : Theme.dim)
                Text(c.title).font(Theme.Font.headline).lineLimit(1).fixedSize().layoutPriority(1)
                Counter(n: tasks.count)
                Spacer(minLength: 4)
                Text(c.hint).font(Theme.Font.caption).foregroundStyle(Theme.faint).lineLimit(1)
            }.padding(.horizontal, 6).frame(height: 28)
            PageScroll { VStack(alignment: .leading, spacing: 8) {
                ForEach(shown) { t in TaskCard(task: t) }
                if tasks.isEmpty { Text(empty(c)).font(Theme.Font.caption).foregroundStyle(Theme.faint).padding(.horizontal, 6).padding(.top, 2).fixedSize(horizontal: false, vertical: true) }
            } }
        }
        .padding(8).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.inset).clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Theme.lineMuted))
    }

    private func icon(_ c: TaskBoard.Column) -> String {
        switch c { case .waiting: "hourglass"; case .ready: "tray"; case .running: "sparkles"; case .needsYou: "hand.raised"; case .done: "checkmark.circle" }
    }
    private func empty(_ c: TaskBoard.Column) -> String {
        switch c {
        case .waiting: "Tasks that start after another one, or on a timer, wait here."
        case .ready: "Nothing is queued. Add a task and the next free agent takes it."
        case .running: "No agent is working."
        case .needsYou: "No questions or approvals are waiting."
        case .done: "Nothing has finished yet."
        }
    }
}

struct TaskCard: View {
    @Environment(AppState.self) private var state
    let task: FactoryTask

    var body: some View {
        let waiting = TaskBoard.waitingOn(task, in: state.tasks)
        let stuck = TaskBoard.isStuck(task, in: state.tasks)
        Button { state.openTaskID = task.id } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    stateChip
                    if let n = task.prNumber { Text(Theme.prNumber(n)).font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.faint) }
                    Spacer(minLength: 4)
                    if task.runIDs.count > 1 { Text("attempt \(task.runIDs.count)").font(Theme.Font.caption).foregroundStyle(Theme.faint) }
                }
                Text(verbatim: task.title).font(.scaled(size: 12.5, weight: .medium)).lineLimit(2).multilineTextAlignment(.leading)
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
            .padding(11).frame(maxWidth: .infinity, alignment: .leading).background(Theme.panel)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.row + 2))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.row + 2).strokeBorder(task.state == .blocked ? Theme.warning.opacity(0.5) : Theme.line))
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
                }.padding(18)
                Rectangle().fill(Theme.line).frame(height: 1)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        TaskThreadList(task: t)
                        if let plan = waitingPlan(t) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("The plan").font(Theme.Font.bodyStrong)
                                MarkdownView(text: plan.output ?? "").padding(12).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                            }.padding(.horizontal, 18).padding(.vertical, 8)
                        }
                    }.padding(.vertical, 6)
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
                if t.state == .failed { Button { state.retryTask(t.id) } label: { Label("Try again", systemImage: "arrow.clockwise") }.buttonStyle(PrimerButtonStyle(variant: .default)) }
                if t.state == .blocked, t.hold == .needsInput {
                    Button { send(t) } label: { Label("Answer and continue", systemImage: "paperplane") }.buttonStyle(PrimerButtonStyle(variant: .default))
                        .disabled(answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !state.scanProvider.ready)
                }
            }
        }.padding(14)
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
        .padding(.horizontal, 16).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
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
        case .started: ("play.circle", Theme.agent)
        case .question: ("questionmark.circle.fill", Theme.warning)
        case .answer: ("arrowshape.turn.up.left.fill", Theme.info)
        case .result: ("checkmark.circle.fill", Theme.success)
        case .failed: ("xmark.octagon.fill", Theme.danger)
        case .followUp: ("clock", Theme.mutedForeground)
        }
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).font(.scaled(size: 13)).foregroundStyle(color).frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: label(n)).font(Theme.Font.bodyStrong)
                    Text(verbatim: n.at.formatted(.relative(presentation: .named))).font(Theme.Font.caption).foregroundStyle(Theme.faint)
                }
                Text(verbatim: n.text).font(Theme.Font.body).foregroundStyle(Theme.foreground).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }.padding(.horizontal, 18).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func label(_ n: FactoryTask.Note) -> String {
        switch n.kind {
        case .brief: "\(n.author) asked"; case .started: "Agent"; case .question: "Agent asks"; case .answer: "You answered"
        case .result: "Result"; case .failed: "Failed"; case .followUp: "Follow-up"
        }
    }
}
