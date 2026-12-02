import SwiftUI
import ForkhandCore

// Goals: you give the factory a prompt; it plans the work into steps, you approve the plan, and the board runs each step with the agent it
// was given to, in order, on one branch.

extension AppState {
    private var goalsURL: URL? { (worktrees.first?.path ?? repo?.url.path).map { GoalStore.fileURL(forRepoRoot: $0) } }

    func loadGoals() {
        guard !Snapshot.active, let url = goalsURL else { return }
        goals = GoalStore.load(from: url)
        // A goal that was being planned when the app quit has no planner any more.
        for i in goals.indices where goals[i].state == .planning {
            if let r = goals[i].planRun.flatMap({ jobRun($0) }), r.status == .running || r.status == .queued { continue }
            goals[i].state = .failed; goals[i].error = "The app closed while this was being planned. Plan it again."
        }
    }

    func saveGoals() { if !Snapshot.active, let url = goalsURL { GoalStore.save(goals, to: url) } }
    func goal(_ id: String?) -> FactoryGoal? { id.flatMap { id in goals.first { $0.id == id } } }
    private func changeGoal(_ id: String, _ f: (inout FactoryGoal) -> Void) { if let i = goals.firstIndex(where: { $0.id == id }) { f(&goals[i]); saveGoals() } }

    // MARK: Templates

    static func agentTemplate(_ a: FactoryAgent, instructions: String) -> JobTemplate {
        // The skills it was given go with every step it takes.
        let skills = AgentPersona.skillsText(a.skills ?? [], known: AgentRoster.skills)
        return JobTemplate(id: Goals.templateID(for: a.id), name: a.name, icon: a.icon, summary: a.summary, scope: .repository, instructions: instructions + (skills.isEmpty ? "" : "\n\n" + skills), canEdit: a.canEdit)
    }

    /// The template a goal's run is started from, rebuilt from the run: the planner's, or an agent's with everything its step needs to know.
    func goalTemplate(for run: JobRun) -> JobTemplate? {
        guard let tid = run.custom?.templateID else { return nil }
        if tid == Goals.planTemplateID {
            return JobTemplate(id: tid, name: "Plan", icon: "list.bullet.clipboard", summary: "Plans a goal into steps", scope: .repository,
                               instructions: Goals.plannerInstructions(goal: run.task ?? "", repoName: repoDisplayName), canEdit: false)
        }
        guard tid.hasPrefix("agent-"), let agent = FactoryAgent.named(String(tid.dropFirst(6))) else { return nil }
        guard let t = task(forRun: run.id), let g = goal(t.goalID), let step = g.plan?.steps.first(where: { $0.n == t.step }) else {
            var tpl = Self.agentTemplate(agent, instructions: agent.instructions + "\n\n" + (run.task ?? ""))
            if run.custom?.scope == JobTemplate.Scope.pullRequest.rawValue { tpl.scope = .pullRequest }      // a task about a pull request, not a step of a goal
            return tpl
        }
        // What the steps this one depends on reported, passed on so it doesn't start from nothing.
        let earlier: [(title: String, agent: String, result: String)] = step.dependsOn.compactMap { n in
            guard let s = g.plan?.steps.first(where: { $0.n == n }), let dep = task(g.taskID(step: n)) else { return nil }
            let result = dep.thread.last { $0.kind == .result }?.text ?? dep.lastRun.flatMap { jobRun($0)?.output }.map { String($0.prefix(1200)) } ?? "Done."
            return (s.title, FactoryAgent.named(s.agent)?.name ?? s.agent, String(result.prefix(1200)))
        }
        return Self.agentTemplate(agent, instructions: Goals.stepInstructions(agent: agent, goal: g, step: step, earlier: earlier))
    }

    /// The worktree a goal's steps share, once the first step that edits has made it.
    func goalWorktree(forRun id: String) -> URL? {
        guard let goalID = task(forRun: id)?.goalID else { return nil }
        let path = tasks.filter { $0.goalID == goalID }.flatMap(\.runIDs).compactMap { jobRun($0)?.worktree }.first { FileManager.default.fileExists(atPath: $0) }
        return path.map { URL(fileURLWithPath: $0) }
    }

    // MARK: Lifecycle

    /// Takes a prompt and starts planning it. Nothing is built until you approve the plan.
    @discardableResult
    func startGoal(_ prompt: String) -> String? {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, repo != nil else { return nil }
        guard scanProvider.ready else { toast(.warning, "Add an API key first", "Agents need one in Settings."); return nil }
        var g = FactoryGoal(prompt: text)
        let planner = JobTemplate(id: Goals.planTemplateID, name: "Plan", icon: "list.bullet.clipboard", scope: .repository, instructions: "", canEdit: false)
        g.planRun = runJob(.custom, pr: nil, task: text, template: planner)
        if g.planRun == nil { g.state = .failed; g.error = "The planner couldn't be started." }
        goals.insert(g, at: 0); saveGoals()
        if let r = g.planRun.flatMap({ jobRun($0) }), r.status == .failed { goalPlanChanged(r) }
        return g.id
    }

    /// The planner's run finished: read its plan, and hold the goal for your approval.
    func goalPlanChanged(_ run: JobRun) {
        guard run.custom?.templateID == Goals.planTemplateID, let g = goals.first(where: { $0.planRun == run.id && $0.state == .planning }) else { return }
        switch run.status {
        case .done:
            do {
                let plan = try GoalPlan.parse(run.output ?? "")
                changeGoal(g.id) { $0.plan = plan; $0.state = .awaitingApproval; $0.error = nil }
                toast(.info, "A plan is ready", "\(plan.steps.count) steps for: \(g.title)")
                notify("A plan is ready for your approval", g.title)
            } catch {
                changeGoal(g.id) { $0.state = .failed; $0.error = "The planner's answer couldn't be read as a plan. Plan it again." }
            }
        case .failed:
            changeGoal(g.id) { $0.state = .failed; $0.error = run.error?.isEmpty == false ? run.failureText : "Planning failed." }
        default: break
        }
    }

    /// You approved the plan: every step becomes a task, waiting on the steps it depends on, and the board starts what can start.
    func approveGoal(_ id: String) {
        guard var g = goal(id), g.state == .awaitingApproval, let plan = g.plan else { return }
        let base = Date()
        for s in plan.steps {
            let agent = FactoryAgent.named(s.agent) ?? .engineer
            var t = FactoryTask(title: s.title, job: Goals.job(for: agent.id), brief: Goals.brief(for: s), needs: s.dependsOn.compactMap { g.taskID(step: $0) })
            t.goalID = g.id; t.step = s.n
            t.createdAt = base.addingTimeInterval(Double(s.n) * 0.001)          // the plan's order is the board's order
            tasks.insert(t, at: 0)
            g.tasks[String(s.n)] = t.id
            mirror(.created(claimed: false), task: t.id)
        }
        g.state = .running
        changeGoal(id) { $0 = g }
        saveTasks()
        dispatchTasks()
    }

    /// Plans the goal again, with what you want changed about the last plan.
    func replanGoal(_ id: String, note: String = "") {
        guard let g = goal(id), g.state == .awaitingApproval || g.state == .failed, g.tasks.isEmpty else { return }
        guard scanProvider.ready else { toast(.warning, "Add an API key first", "Agents need one in Settings."); return }
        let clean = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = clean.isEmpty ? g.prompt : g.prompt + "\n\nAbout the last plan, the person said: " + clean
        let planner = JobTemplate(id: Goals.planTemplateID, name: "Plan", icon: "list.bullet.clipboard", scope: .repository, instructions: "", canEdit: false)
        let run = runJob(.custom, pr: nil, task: prompt, template: planner)
        changeGoal(id) { $0.state = run == nil ? .failed : .planning; $0.planRun = run; $0.error = run == nil ? "The planner couldn't be started." : nil; if !clean.isEmpty { $0.prompt = prompt } }
    }

    /// Stops a goal: its running step is stopped, the steps not yet started are removed, and what was already built stays on its branch.
    func cancelGoal(_ id: String) {
        guard let g = goal(id), g.isOpen else { return }
        if g.state == .planning, let r = g.planRun { stopRun(r) }
        for t in tasks where t.goalID == id {
            if t.state == .claimed, let r = t.lastRun { stopRun(r) }
            else if t.state == .ready { deleteTask(t.id) }
        }
        changeGoal(id) { $0.state = .cancelled; $0.settledAt = .now }
        saveTasks()
    }

    func deleteGoal(_ id: String) {
        guard let g = goal(id), !g.isOpen else { return }
        goals.removeAll { $0.id == id }; saveGoals()
    }

    // MARK: The team

    /// A step finished. If its agent left word for the team, carry it out: post the notes, add the steps it asked teammates for or sent
    /// back, and make the steps that waited on it wait for those too.
    func teamSpoke(_ run: JobRun) {
        guard let t = task(forRun: run.id), let goalID = t.goalID, let n = t.step, var g = goal(goalID), g.state == .running,
              let (signal, rest) = TeamSignal.extract(run.output ?? "") else { return }
        updateRun(run.id) { $0.output = rest }                        // the block is for the app; the report reads without it
        let asking = run.kind.canAsk && JobQuestion.extract(rest) != nil
        let out = Team.apply(signal, fromStep: n, to: &g, asking: asking)
        guard let plan = g.plan else { return }
        let base = Date()
        for number in out.added {
            guard let s = plan.steps.first(where: { $0.n == number }) else { continue }
            let agent = FactoryAgent.named(s.agent) ?? .engineer
            var new = FactoryTask(title: s.title, job: Goals.job(for: agent.id), brief: Goals.brief(for: s), needs: [])
            new.goalID = g.id; new.step = s.n
            new.createdAt = base.addingTimeInterval(Double(s.n) * 0.001)
            tasks.insert(new, at: 0)
            g.tasks[String(s.n)] = new.id
            mirror(.created(claimed: false), task: new.id)
        }
        // What each step not yet started waits on is read again from the plan, which the team may just have changed.
        for s in plan.steps {
            guard let id = g.taskID(step: s.n), let i = tasks.firstIndex(where: { $0.id == id }), tasks[i].state == .ready || s.n == n else { continue }
            tasks[i].needs = s.dependsOn.compactMap { g.taskID(step: $0) }
        }
        changeGoal(g.id) { $0 = g }
        saveTasks()
        if !out.added.isEmpty { toast(.info, "The team added \(out.added.count) step\(out.added.count == 1 ? "" : "s")", g.title) }
        if out.messages.contains(where: { $0.to == "you" }) { notify("The team needs your decision", g.title) }
    }

    /// A step the team added for a step that is waiting on you cannot wait for that step to finish: it is what that step asked for. Frees
    /// them, so a question and a request never wait on each other for ever.
    func untangleTeamWaits() {
        var changed = false
        for g in goals where g.state == .running {
            guard let plan = g.plan else { continue }
            let held = Set(tasks.filter { $0.goalID == g.id && $0.state == .blocked && $0.hold == .needsInput }.map(\.id))
            guard !held.isEmpty else { continue }
            for s in plan.steps where s.addedBy != nil {
                guard let id = g.taskID(step: s.n), let i = tasks.firstIndex(where: { $0.id == id }), tasks[i].state == .ready else { continue }
                let keep = tasks[i].needs.filter { !held.contains($0) }
                if keep.count != tasks[i].needs.count { tasks[i].needs = keep; changed = true }
            }
        }
        if changed { saveTasks() }
    }

    /// Your word to the team, or to one agent. It is in the brief of every step that starts after this.
    func postToTeam(_ goalID: String, _ text: String, to: String = "team") {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let g = goal(goalID) else { return }
        changeGoal(goalID) { $0.channel = $0.messages + [TeamMessage(from: "you", to: to, text: String(clean.prefix(1200)))] }
        // A step that stopped to ask you cannot read the channel until it runs again, and it only runs again when you answer. So when one of
        // this goal's steps is waiting for you, what you write to the team is its answer.
        if let held = tasks.first(where: { $0.goalID == goalID && $0.state == .blocked && $0.hold == .needsInput && g.isOpen }) {
            answerTask(held.id, clean)
            toast(.info, "Sent as the answer", "\(held.title) is waiting for you, so your message answers it.")
        }
    }

    /// Brings each running goal's state up to date with its tasks, and says so when one finishes or gets stuck.
    func refreshGoals() {
        untangleTeamWaits()
        // A stuck goal is looked at again too, so retrying its failed step on the board sets it going.
        for g in goals where g.state == .running || (g.state == .failed && !g.tasks.isEmpty) {
            let p = Goals.progress(g, tasks: tasks)
            guard p.state != g.state else { continue }
            changeGoal(g.id) { $0.state = p.state; if p.state != .running { $0.settledAt = .now } }
            if p.state == .done {
                toast(.success, "Goal finished", g.title)
                notify("The factory finished a goal", "\(g.title). \(p.total) steps done. Its branch is ready for you to review.")
            } else if p.state == .failed {
                toast(.warning, "A goal is stuck", "A step failed in: \(g.title)")
                notify("A goal needs you", "A step failed in: \(g.title)")
            }
        }
    }

    /// The run to open to review what a goal built: the last step that worked in its worktree.
    func goalReviewRun(_ g: FactoryGoal) -> JobRun? {
        tasks.filter { $0.goalID == g.id }.sorted { ($0.step ?? 0) > ($1.step ?? 0) }.flatMap { $0.runIDs.reversed() }.compactMap { jobRun($0) }.first { $0.worktree != nil && $0.branch != nil }
    }
}
