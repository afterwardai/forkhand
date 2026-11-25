import SwiftUI
import ForkhandCore

extension AppState {
    private var tasksURL: URL? { (worktrees.first?.path ?? repo?.url.path).map { TaskStore.fileURL(forRepoRoot: $0) } }

    func loadTasks() {
        guard !Snapshot.active, let url = tasksURL else { return }
        tasks = TaskStore.load(from: url)
        defer { suspendHeldForPausedAgents(); untangleTeamWaits() }
        loadBoardConfig()
        // A task that was running when the app quit has no agent any more: hand it back to the queue's owner as failed, so it can be retried.
        for t in tasks where t.state == .claimed {
            if let r = t.lastRun.flatMap({ jobRun($0) }), r.status == .running || r.status == .queued { continue }
            if let r = t.lastRun.flatMap({ jobRun($0) }), r.status == .done || r.status == .failed { continue }
            TaskBoard.fail(t.id, reason: "The app closed while this was running.", in: &tasks)
        }
        saveTasks()
        // What was waiting for a turn when the app was closed stays waiting until you say so; opening the app must not start agents and spend money.
        heldAtLaunch = Set(tasks.filter { $0.state == .ready && $0.assignee != nil }.map(\.id)); launchBannerDismissed = false
        Task { await runDueFollowUps() }            // anything that came due while the app was closed
        if followUpLoop == nil {
            followUpLoop = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(30))
                    await self?.runDueFollowUps()
                    await self?.renewBoardLeases()
                }
            }
        }
    }

    func saveTasks() { if !Snapshot.active, let url = tasksURL { TaskStore.save(tasks, to: url) } }

    func task(_ id: String?) -> FactoryTask? { id.flatMap { id in tasks.first { $0.id == id } } }
    func task(forRun runID: String) -> FactoryTask? { jobRun(runID)?.taskID.flatMap { task($0) } ?? tasks.first { $0.runIDs.contains(runID) } }
    /// Tasks held for you: an agent's question, or an approval.
    var heldTasks: [FactoryTask] { tasks.filter { $0.state == .blocked } }

    /// Every run is an attempt at a task. A job started from a button gets its task made here, already claimed.
    func adoptTask(for run: JobRun, choice: String, text: String) -> String {
        var t = FactoryTask(title: run.title, job: choice, prNumber: run.prNumber,
                            brief: .init(what: text.isEmpty ? (run.custom?.name ?? run.kind.summary) : text))
        t.state = .claimed; t.runIDs = [run.id]
        t.thread.append(.init(.started, by: "Agent", "Started."))
        tasks.insert(t, at: 0); saveTasks()
        mirror(.created(claimed: true), task: t.id)
        return t.id
    }

    /// A run changed state: move its task. A finished answer that ends in a question holds the task for you instead of completing it.
    func runStatusChanged(_ run: JobRun) {
        goalPlanChanged(run)
        if run.status == .done { teamSpoke(run) }          // before its task is completed, so what it asked for is on the board first
        defer { refreshGoals() }
        guard let id = run.taskID, task(id) != nil else { return }
        switch run.status {
        case .done:
            if run.kind.canAsk, let q = JobQuestion.extract(run.output ?? "") {
                TaskBoard.block(id, .needsInput, question: q.question, in: &tasks)
                if let a = task(id).flatMap({ agent(for: $0) }), a.isPaused {
                    TaskBoard.suspend(id, reason: "\(a.name) is paused, so this question was cancelled and suspended.", in: &tasks)
                    mirror(.blocked(q.question, .needsInput), task: id)
                    return
                }
                let taskID = id
                toast(.warning, "An agent has a question", String(q.question.prefix(120)), open: { [weak self] in self?.decideFocus = "task:" + taskID; self?.section = .decide })
                mirror(.blocked(q.question, .needsInput), task: id)
            } else {
                TaskBoard.complete(id, result: Self.resultLine(run), in: &tasks)
                mirror(.completed(Self.resultLine(run)), task: id)
            }
        case .failed:
            TaskBoard.fail(id, reason: run.error ?? "The job failed.", in: &tasks)
            mirror(.failed(run.error ?? "The job failed."), task: id)
        case .awaitingApproval:
            TaskBoard.block(id, .awaitingApproval, question: "Approve the plan before anything is written.", in: &tasks)
            mirror(.blocked("A plan is waiting for approval in forkhand.", .awaitingApproval), task: id)
        case .running, .queued:
            let fresh = task(id)?.runIDs.contains(run.id) != true || task(id)?.state != .claimed
            TaskBoard.claim(id, run: run.id, in: &tasks)
            if fresh { mirror(.claimed, task: id) }
        }
        saveTasks()
        if run.status == .done || run.status == .failed { dispatchTasks() }
    }

    static func resultLine(_ run: JobRun) -> String {
        if run.isHTML { return "Finished: the report is in the run." }
        let text = (run.output ?? "").components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("---") } ?? "Finished."
        return String(text.prefix(280))
    }

    func choice(for job: String) -> JobChoice? {
        if job.hasPrefix("custom:") { return customJobs.first { "custom:" + $0.id == job }.map(JobChoice.custom) }
        if job.hasPrefix("agent:"), let a = FactoryAgent.named(String(job.dropFirst(6))) { return .custom(Self.agentTemplate(a, instructions: a.instructions)) }
        return JobKind(rawValue: job).map(JobChoice.builtin)
    }

    /// Puts a task on the board. It starts when everything it needs is done and an agent is free.
    @discardableResult
    func createTask(_ choice: JobChoice, pr: PullRequest?, brief: FactoryTask.Brief, needs: [String] = [], title: String? = nil) -> String {
        loadJobs()
        let label = choice.title + (pr.map { " · " + Theme.prNumber($0.number) } ?? "")
        let t = FactoryTask(title: title ?? (brief.what.isEmpty || choice.isPR ? label : choice.title + " · " + String(brief.what.prefix(48))), job: choice.id, prNumber: pr?.number, brief: brief,
                            needs: needs.filter { n in tasks.contains { $0.id == n } })
        tasks.insert(t, at: 0); saveTasks()
        mirror(.created(claimed: false), task: t.id)
        dispatchTasks()
        return t.id
    }

    /// Starts every task that can start. Slots and the daily budget are enforced by the run itself, which queues or refuses.
    func dispatchTasks() {
        untangleTeamWaits()
        for t in TaskBoard.next(tasks) where agentMayTake(t) && !heldAtLaunch.contains(t.id) {
            guard let c = agentChoice(for: t) else { TaskBoard.fail(t.id, reason: "This job no longer exists.", in: &tasks); continue }
            var pr: PullRequest?
            if c.isPR {
                guard let found = t.prNumber.flatMap({ pullRequest($0) }) else { TaskBoard.fail(t.id, reason: "Its pull request is closed or not loaded.", in: &tasks); continue }
                pr = found
            }
            // Mark it before the run exists, so starting it can't start it twice.
            TaskBoard.change(t.id, in: &tasks) { $0.state = .claimed }
            let run: String? = switch c {
            case .builtin(let k): runJob(k, pr: pr, task: t.brief.text, note: t.assignee.flatMap { FactoryAgent.named($0) }.map { AgentPersona.note(for: $0, known: agentSkills) }, taskID: t.id, agent: agent(for: t)?.model, by: t.assignee)
            case .custom(let tpl): runJob(.custom, pr: pr, task: t.brief.text, template: tpl, note: t.assignee.flatMap { FactoryAgent.named($0) }.map { AgentPersona.note(for: $0, known: agentSkills) }, taskID: t.id, agent: agent(for: t)?.model, by: t.assignee)
            }
            if let run { TaskBoard.claim(t.id, run: run, in: &tasks); mirror(.claimed, task: t.id); if let r = jobRun(run), r.status == .failed { runStatusChanged(r) } }
            else { TaskBoard.fail(t.id, reason: "It couldn't be started.", in: &tasks) }
        }
        saveTasks()
    }

    /// The steps held since the app opened that are still waiting, in the order they would start.
    var launchHeld: [FactoryTask] { tasks.filter { heldAtLaunch.contains($0.id) && $0.state == .ready } }

    /// Lets the held steps start, as a normal queue would.
    func resumeHeld() { heldAtLaunch = []; launchBannerDismissed = true; dispatchTasks() }

    /// Your answer to a held task. It goes back to the queue with the question and the answer for the next agent.
    func answerTask(_ id: String, _ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let t = task(id), t.state == .blocked, t.hold != .awaitingApproval || t.lastRun.flatMap({ jobRun($0) })?.status != .awaitingApproval else { return }
        TaskBoard.answer(id, clean, in: &tasks); saveTasks()
        mirror(.answered(clean), task: id)
        dispatchTasks()
    }

    func retryTask(_ id: String) { TaskBoard.retry(id, in: &tasks); saveTasks(); mirror(.reopened, task: id); dispatchTasks() }

    func deleteTask(_ id: String) {
        if let t = task(id), t.isOpen, let remote = t.boardID { mirror(.cancelled(boardID: remote), task: id) }
        tasks.removeAll { $0.id == id }
        for i in tasks.indices { tasks[i].needs.removeAll { $0 == id } }
        if openTaskID == id { openTaskID = nil }
        saveTasks(); dispatchTasks()
    }

    /// Where a write job works. A task that is being picked up again (after your answer, or a retry) carries on in the worktree of its
    /// earlier attempt, so the work done before the question isn't lost. Otherwise a new worktree is made from the PR's head, or from HEAD.
    func worktreeForRun(_ id: String, name: String, pr: Int?) async throws -> (wt: (path: URL, branch: String), base: String, resumed: Bool) {
        guard let repo else { throw AgentScanError.failed("No repository is open.") }
        // Every step of a goal works in the goal's one worktree, on its one branch, so each builds on the last.
        if let goalID = task(forRun: id)?.goalID {
            let siblings = tasks.filter { $0.goalID == goalID }.flatMap(\.runIDs).filter { $0 != id }.compactMap { jobRun($0) }
            if let prior = siblings.first(where: { $0.worktree != nil && $0.branch != nil && $0.base != nil }),
               let path = prior.worktree, let branch = prior.branch, let base = prior.base, FileManager.default.fileExists(atPath: path) {
                return ((URL(fileURLWithPath: path), branch), base, false)
            }
        }
        let earlier = (task(forRun: id)?.runIDs ?? []).filter { $0 != id }.reversed().compactMap { jobRun($0) }
        if let prior = earlier.first(where: { $0.worktree != nil && $0.branch != nil && $0.base != nil }),
           let path = prior.worktree, let branch = prior.branch, let base = prior.base, FileManager.default.fileExists(atPath: path) {
            return ((URL(fileURLWithPath: path), branch), base, true)
        }
        var ref = "HEAD"
        if let pr { _ = try await Shell.run("git", ["fetch", "origin", "pull/\(pr)/head"], cwd: repo.url); ref = "FETCH_HEAD" }
        let sha = try await Shell.run("git", ["rev-parse", ref], cwd: repo.url).trimmingCharacters(in: .whitespacesAndNewlines)
        let made = try await JobWorktree.make(repo: repo.url, name: name, from: sha)
        return ((made.path, made.branch), sha, false)
    }

    // MARK: Follow-ups

    /// After a push: look at the PR's checks in a few minutes, without anyone asking.
    func scheduleCICheck(pr n: Int, after seconds: TimeInterval = 300) {
        guard !tasks.contains(where: { $0.isOpen && $0.followUp?.action == "check-ci" && $0.prNumber == n }) else { return }
        var t = FactoryTask(title: "Check CI on \(Theme.prNumber(n)) after the push", job: "follow-up", prNumber: n,
                            brief: .init(what: "Look at the checks on \(Theme.prNumber(n)) a few minutes after the push. If they fail, offer to run Fix CI."))
        t.thread[0].author = "App"
        t.followUp = .init(action: "check-ci", due: .now.addingTimeInterval(seconds))
        tasks.insert(t, at: 0); saveTasks()
    }

    func runDueFollowUps() async {
        let due = TaskBoard.due(tasks)
        guard !due.isEmpty else { return }
        await loadPullRequests()
        for t in due {
            guard let n = t.prNumber, let pr = pullRequests.first(where: { $0.number == n }) else {
                TaskBoard.complete(t.id, result: "The pull request is no longer open, so there is nothing to check.", in: &tasks); continue
            }
            switch pr.checks {
            case .passing:
                TaskBoard.complete(t.id, result: "Checks pass on \(Theme.prNumber(n)).", in: &tasks)
                toast(.success, "Checks pass", "On \(Theme.prNumber(n)), after your push.")
            case .failing:
                TaskBoard.complete(t.id, result: "Checks are failing on \(Theme.prNumber(n)). A Fix CI task is waiting for your go-ahead.", in: &tasks)
                // Fixing costs money and writes code, so it is offered, not started.
                var fix = FactoryTask(title: "Fix CI · \(Theme.prNumber(n))", job: JobKind.fixCI.rawValue, prNumber: n, brief: .init(what: "The checks failed after the last push. Find the cause and fix it."))
                fix.thread[0].author = "App"
                tasks.insert(fix, at: 0)
                TaskBoard.block(fix.id, .needsInput, question: "The checks failed after your push. Run Fix CI? Answer with anything the agent should know, or just \"yes\".", in: &tasks)
                toast(.warning, "Checks failed after your push", "A Fix CI task on \(Theme.prNumber(n)) is waiting for your go-ahead.")
            case .pending, .none:
                TaskBoard.change(t.id, in: &tasks) { x in
                    x.followUp?.tries += 1; x.followUp?.due = .now.addingTimeInterval(180)
                }
                if (task(t.id)?.followUp?.tries ?? 0) >= 8 { TaskBoard.complete(t.id, result: "Checks were still running after half an hour. Look at the pull request.", in: &tasks) }
            }
        }
        saveTasks()
    }
}
