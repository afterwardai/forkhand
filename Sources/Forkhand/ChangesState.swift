import SwiftUI
import ForkhandCore

/// What is included in the next commit, and the working-tree actions on it: discard, stash, ignore. The checkboxes in Changes are this state.
extension AppState {
    enum Inclusion { case none, some, all }

    /// New files are included by default, as in GitHub Desktop; files that went away are forgotten.
    func syncSelection() {
        let paths = Set(changes.map(\.path))
        for p in paths where selection[p] == nil && !excluded.contains(p) { selection[p] = .all }
        for p in selection.keys where !paths.contains(p) { selection[p] = nil; diffKeys[p] = nil; selectionBasis[p] = nil }
        excluded.formIntersection(paths)
    }

    func inclusion(_ path: String) -> Inclusion {
        switch selection[path] {
        case nil: .none
        case .all: .all
        case .lines(let keys): keys.isEmpty ? .none : (keys.count >= (diffKeys[path]?.count ?? Int.max) ? .all : .some)
        }
    }

    func toggleFile(_ path: String) {
        if inclusion(path) == .none { selection[path] = .all; excluded.remove(path) } else { selection[path] = nil; excluded.insert(path) }
    }

    var includedCount: Int { changes.filter { selection[$0.path] != nil }.count }
    var allIncluded: Inclusion { includedCount == 0 ? .none : includedCount == changes.count ? .all : .some }
    func toggleAllFiles() {
        if allIncluded == .all { for c in changes { selection[c.path] = nil; excluded.insert(c.path) } }
        else { for c in changes { selection[c.path] = .all }; excluded = [] }
    }

    /// Called when a file's diff is shown. If the file changed since lines were chosen, the choice no longer lines up, so the file is included whole again.
    func noteDiff(_ diff: FileDiff) {
        diffKeys[diff.path] = PatchBuilder.changedKeys(diff)
        let basis = diff.text.hashValue
        if case .lines = selection[diff.path], let old = selectionBasis[diff.path], old != basis { selection[diff.path] = .all }
        selectionBasis[diff.path] = basis
    }

    func toggleLine(_ path: String, _ key: LineKey) {
        let all = Set(diffKeys[path] ?? [])
        var keys: Set<LineKey>
        switch selection[path] { case .all: keys = all; case .lines(let k): keys = k; case nil: keys = [] }
        if keys.contains(key) { keys.remove(key) } else { keys.insert(key) }
        setLines(path, keys, all: all)
    }

    func hunkInclusion(_ path: String, hunk: Int) -> Inclusion {
        let mine = Set((diffKeys[path] ?? []).filter { $0.hunk == hunk })
        guard !mine.isEmpty else { return .none }
        let on: Set<LineKey>
        switch selection[path] { case .all: on = mine; case .lines(let k): on = k.intersection(mine); case nil: on = [] }
        return on.isEmpty ? .none : on.count == mine.count ? .all : .some
    }

    func toggleHunk(_ path: String, hunk: Int) {
        let all = Set(diffKeys[path] ?? []), mine = all.filter { $0.hunk == hunk }
        var keys: Set<LineKey>
        switch selection[path] { case .all: keys = all; case .lines(let k): keys = k; case nil: keys = [] }
        if hunkInclusion(path, hunk: hunk) == .all { keys.subtract(mine) } else { keys.formUnion(mine) }
        setLines(path, keys, all: all)
    }

    private func setLines(_ path: String, _ keys: Set<LineKey>, all: Set<LineKey>) {
        if keys.isEmpty { selection[path] = nil; excluded.insert(path) }
        else if keys.count >= all.count { selection[path] = .all; excluded.remove(path) }
        else { selection[path] = .lines(keys); excluded.remove(path) }
    }

    func isLineIncluded(_ path: String, _ key: LineKey) -> Bool {
        switch selection[path] { case .all: true; case .lines(let k): k.contains(key); case nil: false }
    }

    // MARK: commit message

    /// What a commit with no summary typed is called, like GitHub Desktop: "Create x", "Update x", "Delete x".
    var commitSummaryPlaceholder: String {
        let inc = changes.filter { selection[$0.path] != nil }
        guard inc.count == 1, let f = inc.first else { return inc.isEmpty ? "Update files" : "Update \(inc.count) files" }
        let name = (f.path as NSString).lastPathComponent
        if f.isUntracked || f.index == "A" { return "Create \(name)" }
        if f.index == "D" || f.worktree == "D" { return "Delete \(name)" }
        if f.index == "R" { return "Rename \(name)" }
        return "Update \(name)"
    }

    // MARK: discard, ignore, stash

    func discard(_ files: [FileChange]) async {
        guard let repo else { return }
        do { try await repo.discard(files) } catch { fail("Couldn't discard the changes", error) }
        toast(.success, files.count == 1 ? "Changes discarded" : "\(files.count) files discarded", files.count == 1 ? files[0].path : nil)
        await reload()
    }

    func ignore(_ pattern: String) async {
        guard let repo else { return }
        do { try repo.ignore(pattern) } catch { fail("Couldn't update .gitignore", error); return }
        toast(.success, "Added to .gitignore", pattern)
        await reload()
    }

    func stashAll() async {
        guard let repo else { return }
        do { try await repo.stashAll(message: "forkhand: changes on \(currentBranch ?? "HEAD")") } catch { fail("Couldn't stash the changes", error); return }
        toast(.success, "Changes stashed", "Restore them from Stashed Changes.")
        await reload(); await loadStashes()
    }

    func loadStashes() async { if let repo { stashList = await repo.stashes() } }

    func restoreStash(_ ref: String) async {
        guard let repo else { return }
        do { try await repo.stashPop(ref) } catch { fail("Couldn't restore the stash", error) }
        await reload(); await loadStashes()
    }

    func dropStash(_ ref: String) async {
        guard let repo else { return }
        do { try await repo.stashDrop(ref) } catch { fail("Couldn't discard the stash", error) }
        await loadStashes()
    }

    // MARK: author and branch rules

    func loadAuthor() async {
        guard let repo else { return }
        authorName = (try? await Shell.run("git", ["config", "user.name"], cwd: repo.url))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        authorEmail = (try? await Shell.run("git", ["config", "user.email"], cwd: repo.url))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// How many repository rules apply to the branch. GitHub can't say from here whether you may bypass them, so the warning only says they exist.
    func loadBranchRules() async {
        guard let repo, let slug = githubSlug, let b = currentBranch, branchRules[b] == nil, !Snapshot.active else { return }
        let out = await Shell.capture("gh", ["api", "repos/\(slug)/rules/branches/\(b)"], cwd: repo.url, timeout: 20)
        guard out.status == 0, let arr = try? JSONSerialization.jsonObject(with: Data(out.stdout.utf8)) as? [Any] else { return }
        branchRules[b] = arr.count
    }
}


/// Agent jobs: the built-in ones and the ones in `.factory/tasks/`, and starting, saving and removing them.
extension AppState {
    /// What can be run, built-in first. `pullRequest` true for jobs that take a PR, false for whole-repository jobs.
    func jobChoices(pullRequest: Bool) -> [JobChoice] {
        let builtin = JobKind.listed.map(JobChoice.builtin)
        let mine = customJobs.map(JobChoice.custom)
        return (builtin + mine).filter { $0.isPR == pullRequest }
    }

    @discardableResult
    func run(_ choice: JobChoice, pr: PullRequest?) -> String? {
        switch choice {
        case .builtin(let k): runJob(k, pr: pr)
        case .custom(let t): runJob(.custom, pr: pr, template: t)
        }
    }

    /// Starts the same job again with the same input.
    @discardableResult
    func rerun(_ r: JobRun, pr: PullRequest?, note: String? = nil, grants: JobGrants = .none, agent: AgentChoice? = nil) -> String? {
        let agent = agent ?? r.agent
        if r.kind == .custom {
            // A job from .factory/tasks/, a chat, or one with no file at all: a team agent's step or a goal's plan, rebuilt from the run itself.
            guard let t = customJobs.first(where: { $0.id == r.custom?.templateID }) ?? Self.chatTemplate(r) ?? goalTemplate(for: r) else {
                toast(.error, "That job no longer exists", "Its file in .factory/tasks/ was deleted."); return nil
            }
            let id = runJob(.custom, pr: pr, task: r.task ?? "", template: t, note: note ?? r.note, taskID: r.taskID, grants: grants, agent: agent, by: r.by)
            if r.taskID != nil { selectedJobID = id }
            return id
        }
        // The new attempt belongs to the same task, so a job that edits carries on in the worktree of the earlier one.
        let id = runJob(r.kind, pr: pr, task: r.task ?? "", note: note ?? r.note, taskID: r.taskID, grants: grants, agent: agent, by: r.by)
        if r.taskID != nil { selectedJobID = id }
        return id
    }

    /// The agent was refused commands that need approval, and a background run can't ask. This is the person's answer: allow just those
    /// (`yolo: false`), or run with every permission check off (`yolo: true`). Either way the job runs again as a new run, keeping this one.
    @discardableResult
    func resolveDenials(_ r: JobRun, pr: PullRequest?, yolo: Bool) -> String? {
        var grants = r.grants
        if yolo { grants.yolo = true }
        else { for d in r.denials where !grants.allow.contains(d.rule) { grants.allow.append(d.rule) } }
        let note = yolo ? "Every permission check is off for this run, so commands that were refused before will now run. Carry on from the start and finish the job."
                        : "These commands were refused last time and are now approved: " + r.denials.map { "`\($0.command)`" }.joined(separator: "; ") + ". Use them to finish the job."
        let id = rerun(r, pr: pr, note: [r.note, note].compactMap { $0 }.joined(separator: "\n\n"), grants: grants)
        if id != nil { updateRun(r.id) { $0.denials = [] } }
        return id
    }

    /// Leaves the refusals as they are: the person will do those steps themselves.
    func dismissDenials(_ id: String) { updateRun(id) { $0.denials = [] } }

    /// Saves a job where it says it lives: in this repository's `.factory/tasks/`, or on this Mac for every repository. `movedFrom` is
    /// where it was before an edit changed that, so the old file doesn't linger.
    func saveJob(_ t: JobTemplate, wasGlobal: Bool? = nil) {
        let text = JobTemplates.serialize(t)
        if t.isGlobal {
            let dir = JobTemplates.globalDirectory()
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try text.write(to: dir.appendingPathComponent("\(t.id).yml"), atomically: true, encoding: .utf8)
            } catch { toast(.error, "Couldn't save the job", error.localizedDescription); return }
            if wasGlobal == false, let root = factoryRoot { try? FileManager.default.removeItem(at: root.appendingPathComponent(t.path)) }
            loadFactory()
            toast(.success, "Job saved", "\(t.name) is kept on this Mac, for every repository.")
        } else {
            if wasGlobal == true { try? FileManager.default.removeItem(at: JobTemplates.globalDirectory().appendingPathComponent("\(t.id).yml")) }
            saveFactoryFile(t.path, text)
            toast(.success, "Job saved", "\(t.name) is in .factory/tasks/\(t.id).yml")
        }
    }

    func deleteJob(_ id: String) {
        let global = customJobs.first { $0.id == id }?.isGlobal ?? false
        if global { try? FileManager.default.removeItem(at: JobTemplates.globalDirectory().appendingPathComponent("\(id).yml")) }
        else if let root = factoryRoot { try? FileManager.default.removeItem(at: root.appendingPathComponent("tasks/\(id).yml")) }
        loadFactory()
        toast(.success, "Job deleted")
    }

    /// The newest run of a job on a pull request, for the status shown on its button.
    func latestRun(of choice: JobChoice, pr: Int) -> JobRun? {
        jobRuns.first { r in
            r.prNumber == pr && { switch choice { case .builtin(let k): r.kind == k; case .custom(let t): r.custom?.templateID == t.id } }()
        }
    }
}
