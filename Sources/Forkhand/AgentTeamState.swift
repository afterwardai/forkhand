import SwiftUI
import ForkhandCore

// The team as you manage it: who is on it, what each may do and spend, and the work each picks up without being asked.

extension AppState {
    func loadTeam() {
        if !Snapshot.active { AgentRoster.set(AgentRoster.load(from: AgentRoster.fileURL())) }
        teamAgents = AgentRoster.all
        if !Snapshot.active {
            myAgentTemplates = AgentTemplate.load(from: AgentTemplate.fileURL())
            let repo = repo?.url
            Task { let found = await Task.detached { AgentSkills.scan(repo: repo) }.value; agentSkills = found; AgentRoster.skills = found }
        }
    }

    var agentTemplates: [AgentTemplate] { AgentTemplate.all(mine: myAgentTemplates) }

    /// Keeps an agent as a template, to make more like it.
    func saveTemplate(from a: FactoryAgent) {
        let id = AgentRoster.id(for: a.name, taken: Set(AgentTemplate.builtIn.map(\.id)))
        myAgentTemplates = myAgentTemplates.filter { $0.id != id } + [AgentTemplate(from: a, id: id)]
        if !Snapshot.active { AgentTemplate.save(myAgentTemplates, to: AgentTemplate.fileURL()) }
        toast(.success, "Saved as a template", a.name)
    }
    func deleteTemplate(_ id: String) {
        myAgentTemplates.removeAll { $0.id == id }
        if !Snapshot.active { AgentTemplate.save(myAgentTemplates, to: AgentTemplate.fileURL()) }
    }

    /// Every job there is, to give to an agent: the app's and yours.
    var allJobChoices: [JobChoice] { JobKind.listed.map(JobChoice.builtin) + customJobs.map(JobChoice.custom) }
    func jobs(of a: FactoryAgent) -> [JobChoice] { (a.jobs ?? []).compactMap { id in allJobChoices.first { $0.id == id } } }

    /// Starts a job as one of the team: with its brief and skills, on its model, within its budget, and listed as its work.
    @discardableResult
    func run(_ choice: JobChoice, pr: PullRequest?, task: String = "", as agentID: String?) -> String? {
        guard let a = agentID.flatMap({ FactoryAgent.named($0) }) else {
            if case .builtin(let k) = choice, k == .implement { return runJob(k, pr: pr, task: task) }
            return run(choice, pr: pr)
        }
        guard AgentDesk.mayTake(a, costToday: a.perDayUSD == nil ? 0 : desk(a.id).costToday) else {
            toast(.warning, a.isPaused ? "\(a.name) is paused" : "\(a.name) has spent today's budget", "Resume it or raise its budget on its page."); return nil
        }
        let note = AgentPersona.note(for: a, known: agentSkills)
        let id: String? = switch choice {
        case .builtin(let k): runJob(k, pr: pr, task: task, note: note, agent: a.model, by: a.id)
        case .custom(let t): runJob(.custom, pr: pr, task: task, template: t, note: note, agent: a.model, by: a.id)
        }
        if let t = id.flatMap({ jobRun($0)?.taskID }) { TaskBoard.change(t, in: &tasks) { $0.assignee = a.id }; saveTasks() }
        return id
    }

    func owner(of run: JobRun) -> FactoryAgent? { AgentPersona.owner(of: run, tasks: tasks).flatMap { FactoryAgent.named($0) } }

    /// Saves one agent: a changed built-in one, or one of yours. Everything that reads the team sees it at once.
    func saveAgent(_ agent: FactoryAgent) {
        var all = teamAgents
        if let i = all.firstIndex(where: { $0.id == agent.id }) { all[i] = agent } else { all.append(agent) }
        storeTeam(all)
        dispatchTasks()             // resuming an agent, or raising its budget, may free work that was waiting for it
    }

    private func storeTeam(_ all: [FactoryAgent]) {
        // Only what differs from the app's own agents is kept, so a built-in agent you never touched follows the app when it improves.
        let saved = all.filter { a in !FactoryAgent.builtIn.contains(a) }
        AgentRoster.set(saved)
        if !Snapshot.active { AgentRoster.save(saved, to: AgentRoster.fileURL()) }
        teamAgents = AgentRoster.all
    }

    /// Makes a new agent of yours and returns its id.
    @discardableResult
    func addAgent(_ draft: FactoryAgent) -> String {
        var a = draft
        a.id = AgentRoster.id(for: a.name, taken: Set(teamAgents.map(\.id)))
        a.custom = true
        storeTeam(teamAgents + [a])
        return a.id
    }

    /// Removes an agent you made, or puts a built-in one back the way the app ships it. Its unfinished tasks stay on the board, failed, for you to hand on.
    func removeAgent(_ id: String) {
        storeTeam(teamAgents.filter { $0.id != id })
        if FactoryAgent.named(id) == nil {
            for t in tasks where t.job == Goals.job(for: id) && t.state == .ready { TaskBoard.fail(t.id, reason: "Its agent was deleted. Give it to another agent.", in: &tasks) }
            saveTasks()
        }
    }

    func setPaused(_ id: String, _ paused: Bool) {
        if var a = FactoryAgent.named(id) { a.paused = paused ? true : nil; saveAgent(a) }
        if paused { suspendHeldForPausedAgents() }
    }

    /// A question held for an agent that is paused has nobody to go back to: it is cancelled and moved to Suspended, where it waits to be resumed.
    func suspendHeldForPausedAgents() {
        var changed = false
        for t in tasks where t.state == .blocked && t.hold == .needsInput {
            guard let a = agent(for: t), a.isPaused else { continue }
            TaskBoard.suspend(t.id, reason: "\(a.name) is paused, so this was cancelled and suspended. Resume it when \(a.name) is back.", in: &tasks); changed = true
        }
        if changed { saveTasks() }
    }
    func suspendTask(_ id: String, reason: String) { TaskBoard.suspend(id, reason: reason, in: &tasks); saveTasks() }
    func resumeTask(_ id: String) { TaskBoard.resume(id, in: &tasks); saveTasks() }

    func setStanding(_ id: String, _ work: StandingWork, on: Bool) {
        guard var a = FactoryAgent.named(id) else { return }
        var list = (a.standing ?? []).filter { $0 != work.rawValue }
        if on { list.append(work.rawValue) }
        a.standing = list.isEmpty ? nil : list
        saveAgent(a)
        if on { runStandingWork() }
    }

    func agent(forJob job: String) -> FactoryAgent? { job.hasPrefix("agent:") ? FactoryAgent.named(String(job.dropFirst(6))) : nil }
    func agent(for t: FactoryTask) -> FactoryAgent? { agent(forJob: t.job) ?? t.assignee.flatMap { FactoryAgent.named($0) } }

    func desk(_ id: String) -> AgentDesk.Summary {
        AgentDesk.summary(AgentDesk.items(agent: id, tasks: tasks, goals: goals, runs: jobRuns), paused: FactoryAgent.named(id)?.isPaused ?? false)
    }

    /// May this task start now, as far as its agent goes: the agent isn't paused and hasn't spent its day's budget.
    func agentMayTake(_ t: FactoryTask) -> Bool {
        guard let a = agent(for: t) else { return true }
        return AgentDesk.mayTake(a, costToday: a.perDayUSD == nil ? 0 : desk(a.id).costToday)
    }

    /// The agent's own budget for a step, when the run is one of its steps and it has one.
    func agentBudget(forRun id: String) -> Double? {
        guard let r = jobRun(id) else { return nil }
        return owner(of: r)?.perStepUSD
    }

    /// What an agent's task runs as. A task about a pull request is given the pull request, as a job on one is.
    func agentChoice(for t: FactoryTask) -> JobChoice? {
        guard let a = agent(forJob: t.job) else { return choice(for: t.job) }
        var tpl = Self.agentTemplate(a, instructions: a.instructions)
        if t.prNumber != nil { tpl.scope = .pullRequest }
        return .custom(tpl)
    }

    /// A task you hand straight to one agent. It starts when the agent is free.
    @discardableResult
    func giveTask(_ text: String, to id: String) -> String? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let a = FactoryAgent.named(id) else { return nil }
        let t = FactoryTask(title: String((clean.split(separator: "\n").first.map(String.init) ?? clean).prefix(80)), job: Goals.job(for: a.id), brief: .init(what: clean))
        tasks.insert(t, at: 0); saveTasks()
        mirror(.created(claimed: false), task: t.id)
        dispatchTasks()
        return t.id
    }

    // MARK: Standing work

    private var standingDone: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "standingWorkDone") ?? []) }
        set { UserDefaults.standard.set(Array(newValue.sorted().suffix(2000)), forKey: "standingWorkDone") }
    }

    /// Puts on the board what the team picks up by itself: a pull request waiting on you or one of yours that is red, conflicting or sent
    /// back, for the agent you gave that work to. Each pull request is taken once per kind of work.
    func runStandingWork() {
        guard !Snapshot.active, repo != nil, scanProvider.ready else { return }
        let picks = StandingWork.due(agents: teamAgents, items: inboxItems, done: standingDone)
        guard !picks.isEmpty else { return }
        var done = standingDone
        for p in picks {
            done.insert(p.key)
            guard let pr = pullRequest(p.pr) else { continue }
            var t = FactoryTask(title: p.work.taskTitle(pr: p.pr).replacingOccurrences(of: "#\(p.pr)", with: Theme.prNumber(p.pr)), job: Goals.job(for: p.agent), prNumber: p.pr, brief: .init(what: p.work.brief(pr: p.pr, title: pr.title)))
            t.thread[0].author = "App"
            tasks.insert(t, at: 0)
            mirror(.created(claimed: false), task: t.id)
            toast(.info, "\(FactoryAgent.named(p.agent)?.name ?? "An agent") picked up \(t.title)", pr.title)
        }
        standingDone = done
        saveTasks(); dispatchTasks()
    }
}
