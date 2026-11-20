import SwiftUI
import BetterGitCore

extension AppState {
    private func worktreeURL(_ run: JobRun) -> URL? { run.worktree.map { URL(fileURLWithPath: $0) } }

    /// Runs made before the starting commit was saved: it is the parent of the oldest commit the run's summary lists.
    private func recoverBase(_ run: JobRun, at url: URL) async -> String? {
        if let b = run.base { return b }
        let shas = (run.output ?? "").components(separatedBy: "\n").compactMap { line -> String? in
            guard line.hasPrefix("- `"), let end = line.dropFirst(3).firstIndex(of: "`") else { return nil }
            return String(line.dropFirst(3)[..<end])
        }
        guard let oldest = shas.last else { return nil }
        let out = await Shell.capture("git", ["rev-parse", oldest + "^"], cwd: url, timeout: 10)
        let base = out.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard out.status == 0, !base.isEmpty else { return nil }
        updateRun(run.id) { $0.base = base; if $0.pushTo == nil { $0.pushTo = $0.pr?.head } }
        return base
    }

    func refreshWorktree(_ run: JobRun) async {
        guard let url = worktreeURL(run), FileManager.default.fileExists(atPath: url.path) else { worktreeInfo[run.id] = JobWorktree.Info(); return }
        guard let base = await recoverBase(run, at: url) else { worktreeInfo[run.id] = JobWorktree.Info(); return }
        worktreeInfo[run.id] = await JobWorktree.info(at: url, base: base, pushTo: jobRun(run.id)?.pushTo ?? run.pushTo ?? run.branch)
    }

    func worktreeDiff(_ run: JobRun) async -> [FileDiff] {
        guard let url = worktreeURL(run), let base = await recoverBase(run, at: url) else { return [] }
        return DiffParser.parse(await JobWorktree.diff(at: url, base: base))
    }

    /// Commits what the agent left uncommitted in its worktree.
    func commitWorktree(_ run: JobRun, message: String) async -> String? {
        guard let url = worktreeURL(run), !worktreeBusy.contains(run.id) else { return nil }
        worktreeBusy.insert(run.id); defer { worktreeBusy.remove(run.id) }
        do {
            try await JobWorktree.commit(at: url, message: message)
            await refreshWorktree(run)
            toast(.success, "Committed", "In the worktree on \(run.branch ?? "its branch").")
            return nil
        } catch { return String(error.localizedDescription.split(separator: "\n").first ?? "Git refused the commit.") }
    }

    /// Pushes the job's commits to the pull request's branch (or, for a job with no PR, to a branch of the same name).
    func pushWorktree(_ run: JobRun) async -> String? {
        guard let url = worktreeURL(run), !worktreeBusy.contains(run.id) else { return nil }
        worktreeBusy.insert(run.id); defer { worktreeBusy.remove(run.id) }
        let target = run.pushTo ?? run.branch ?? ""
        do {
            _ = try await JobWorktree.push(at: url, to: target)
            record(run.id, .init(kind: "push", url: run.prNumber.flatMap { prURL($0)?.absoluteString }))
            toast(.success, "Pushed", run.prNumber.map { "To \(target). \(Theme.prNumber($0)) now has the changes." } ?? "To \(target) on origin.")
            await refreshWorktree(run)
            if let n = run.prNumber { scheduleCICheck(pr: n); prDetails[n] = nil; prPatches[n] = nil; prCommits[n] = nil; await loadPullRequests(); await loadFeedback(n, force: true) }
            return nil
        } catch {
            let msg = String(error.localizedDescription.split(separator: "\n").first ?? "Git refused the push.")
            return msg.contains("rejected") || msg.contains("non-fast-forward") ? "GitHub refused it: the pull request's branch has new commits. Run the job again on the latest branch." : msg
        }
    }

    func loadPRCommits(_ number: Int, force: Bool = false) async {
        guard let repo, !prCommitsLoading.contains(number), force || prCommits[number] == nil else { return }
        prCommitsLoading.insert(number); defer { prCommitsLoading.remove(number) }
        if let c = try? await GitHubClient(repoURL: repo.url).commits(number: number) { prCommits[number] = c }
    }

    func loadCommitDiff(_ sha: String) async {
        guard let repo, commitDiffs[sha] == nil else { return }
        if githubSlug == nil { githubSlug = await repo.remoteSlug().flatMap(GitHubClient.slug(fromRemote:)) }
        guard let slug = githubSlug, let text = try? await GitHubClient(repoURL: repo.url).commitDiff(sha: sha, slug: slug) else { return }
        commitDiffs[sha] = DiffParser.parse(text)
    }

    struct ThreadAction: Identifiable { let id: String; var resolve: Bool; var reply: String }

    /// Replies in and resolves review threads on GitHub, as the signed-in user. Each is done separately so one failing doesn't stop the rest.
    func actOnThreads(pr n: Int, actions: [ThreadAction]) async -> String? {
        guard let repo else { return nil }
        let gh = GitHubClient(repoURL: repo.url)
        var failed = 0, done = 0
        for a in actions {
            do {
                if !a.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { try await gh.replyToThread(id: a.id, body: a.reply) }
                if a.resolve { try await gh.resolveThread(id: a.id) }
                done += 1
            } catch { failed += 1 }
        }
        await loadFeedback(n, force: true)
        if done > 0 { toast(.success, "Feedback updated", "\(done) thread\(done == 1 ? "" : "s") on \(Theme.prNumber(n)).") }
        return failed > 0 ? "\(failed) thread\(failed == 1 ? "" : "s") couldn't be updated. GitHub may have refused it." : nil
    }
}
