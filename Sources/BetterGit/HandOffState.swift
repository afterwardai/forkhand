import SwiftUI
import AppKit
import UserNotifications
import BetterGitCore

// Handing a task to an agent tool that is already installed, and hearing back. The tool does the work in its own window; this app opens it in
// the right folder, then watches that folder for commits and, for a terminal tool, for the moment it exits.

extension AppState {
    static let handOffTemplateID = "handoff"

    private static var handOffDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("BetterGit/handoff", isDirectory: true)
    }

    /// Looks once per launch for the tools we know how to open.
    func detectHarnesses() async {
        guard !harnessesChecked, !Snapshot.active else { return }
        harnessesChecked = true
        let names = Harness.known.compactMap(\.command)
        // One login shell, so tools installed through nvm or Homebrew are found the way a terminal finds them.
        let out = await Shell.capture("/bin/zsh", ["-lc", names.map { "command -v \($0) >/dev/null 2>&1 && echo \($0)" }.joined(separator: "; ")], cwd: FileManager.default.homeDirectoryForCurrentUser, timeout: 15)
        let found = Set(out.stdout.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) })
        let fm = FileManager.default
        let appDirs = ["/Applications", fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path]
        harnesses = Harness.detect(hasCommand: { found.contains($0) }, hasApp: { app in appDirs.contains { fm.fileExists(atPath: "\($0)/\(app).app") } })
    }

    /// Opens `tool` on the task. With a worktree the tool gets its own branch from the pull request's head; without one it opens the checkout.
    @discardableResult
    func handOff(_ message: String, pr: PullRequest?, worktree: Bool, to tool: Harness) async -> String? {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let repo, !text.isEmpty else { return nil }
        var run = JobRun(kind: .custom, prNumber: pr?.number, title: String(text.split(separator: "\n").first?.prefix(60) ?? "Hand-off"))
        run.custom = CustomJobInfo(JobTemplate(id: Self.handOffTemplateID, name: tool.name, icon: "arrow.up.forward.app", summary: "Handed to \(tool.name)",
                                               scope: pr != nil ? .pullRequest : .repository, instructions: text, canEdit: true))
        run.task = text; run.pr = pr.map(PRSummary.init)
        do {
            var dir = repo.url
            if worktree {
                let (wt, sha, _) = try await worktreeForRun(run.id, name: "\(tool.id)-\(run.id.prefix(6))", pr: pr?.number)
                dir = wt.path; run.branch = wt.branch; run.worktree = wt.path.path; run.base = sha; run.pushTo = pr?.head
            } else {
                run.worktree = repo.url.path
                run.base = try await Shell.run("git", ["rev-parse", "HEAD"], cwd: repo.url).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let prompt = HandOff.prompt(task: text, pr: run.pr, worktree: worktree)
            let done = try launch(tool, dir: dir, prompt: prompt, id: run.id)
            run.external = ExternalRun(tool: tool.id, dir: dir.path, style: tool.style, doneFile: done)
            run.events = [JobEvent(kind: .started, lane: nil, title: tool.name, text: tool.style == .terminal
                                   ? "Opened in a terminal window with the task. This page updates when it commits and when it exits."
                                   : "Opened on the folder. The task is on your clipboard: paste it into \(tool.name). This page updates when it commits.")]
            insertRun(run); selectedJobID = run.id
            watchExternal(run.id)
            return run.id
        } catch {
            let msg = (error as? CommandError)?.stderr ?? (error as? AgentScanError)?.errorDescription ?? error.localizedDescription
            toast(.error, "Couldn't open \(tool.name)", String(msg.prefix(200)))
            return nil
        }
    }

    /// Starts the tool. Returns the file a terminal tool writes when it exits.
    private func launch(_ tool: Harness, dir: URL, prompt: String, id: String) throws -> String? {
        let pb = NSPasteboard.general
        pb.clearContents(); pb.setString(prompt, forType: .string)       // always: a paste is the one thing every tool accepts
        switch tool.style {
        case .terminal:
            let base = Self.handOffDir
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            let promptFile = base.appendingPathComponent("\(id).txt"), doneFile = base.appendingPathComponent("\(id).done"), script = base.appendingPathComponent("\(id).command")
            try prompt.write(to: promptFile, atomically: true, encoding: .utf8)
            try? FileManager.default.removeItem(at: doneFile)
            guard let text = tool.script(dir: dir.path, promptFile: promptFile.path, doneFile: doneFile.path) else { throw AgentScanError.failed("\(tool.name) has no command to run.") }
            try text.write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            guard NSWorkspace.shared.open(script) else { throw AgentScanError.failed("No terminal app would open the script.") }
            return doneFile.path
        case .app:
            guard let app = tool.app, let appURL = ["/Applications", FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path]
                .map({ URL(fileURLWithPath: "\($0)/\(app).app") }).first(where: { FileManager.default.fileExists(atPath: $0.path) }) else { throw AgentScanError.failed("\(tool.name) isn't installed.") }
            NSWorkspace.shared.open([dir], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
            return nil
        }
    }

    /// Opens a run's folder in a tool, to carry on there by hand. Nothing is tracked beyond what the run already tracks.
    func open(_ run: JobRun, in tool: Harness) {
        guard let path = run.worktree ?? repo?.url.path else { return }
        let prompt = HandOff.prompt(task: run.task ?? run.title, pr: run.pr, worktree: run.branch != nil)
        do { _ = try launch(tool, dir: URL(fileURLWithPath: path), prompt: prompt, id: run.id + "-" + tool.id); toast(.info, "Opened in \(tool.name)", "The task is on your clipboard.") }
        catch { toast(.error, "Couldn't open \(tool.name)", (error as? AgentScanError)?.errorDescription ?? error.localizedDescription) }
    }

    /// Looks at the folder every few seconds while the run is open: new commits are reported as they land, and a terminal tool's exit ends the run.
    func watchExternal(_ id: String) {
        guard externalWatch[id] == nil, let ext = jobRun(id)?.external else { return }
        externalWatch[id] = Task {
            defer { externalWatch[id] = nil }
            while !Task.isCancelled, let run = jobRun(id), run.status == .running, let base = run.base {
                let info = await JobWorktree.info(at: URL(fileURLWithPath: ext.dir), base: base, pushTo: run.pushTo ?? run.branch)
                worktreeInfo[id] = info
                let seen = jobRun(id)?.external?.seen ?? 0
                let news = HandOff.news(commits: info.commits, seen: seen)
                if !news.isEmpty {
                    for line in news.reversed() { appendJobEvent(id, JobEvent(kind: .tool, lane: nil, title: "Commit", text: line)) }
                    updateRun(id) { $0.external?.seen = info.commits.count }
                    notify("\(Harness.named(ext.tool)?.name ?? "The tool") committed", news.count == 1 ? String(news[0].dropFirst(8).prefix(120)) : "\(news.count) commits on \(run.title)")
                }
                if let done = ext.doneFile, FileManager.default.fileExists(atPath: done) { finishExternal(id, exited: true); return }
                try? await Task.sleep(for: .seconds(8))
            }
        }
    }

    /// Ends a handed-off run: by the tool exiting, or by you saying it is done.
    func finishExternal(_ id: String, exited: Bool = false) {
        guard let run = jobRun(id), let ext = run.external, run.status == .running else { return }
        let name = Harness.named(ext.tool)?.name ?? "The tool"
        Task {
            let info = run.base != nil ? await JobWorktree.info(at: URL(fileURLWithPath: ext.dir), base: run.base!, pushTo: run.pushTo ?? run.branch) : JobWorktree.Info()
            worktreeInfo[id] = info
            let what = info.commits.isEmpty ? (info.dirty.isEmpty ? "It left no changes." : "It left \(info.dirty.count) uncommitted file\(info.dirty.count == 1 ? "" : "s").")
                                            : "It made \(info.commits.count) commit\(info.commits.count == 1 ? "" : "s")." + (info.dirty.isEmpty ? "" : " \(info.dirty.count) file\(info.dirty.count == 1 ? " is" : "s are") uncommitted.")
            let body = "\(exited ? "\(name) exited." : "You marked this done.") \(what)"
            updateRun(id) {
                $0.status = .done; $0.finishedAt = .now; $0.external?.seen = info.commits.count
                $0.output = run.branch != nil ? Self.writeSummary(body, run.branch ?? "", info.commits, info.stat, run.pushTo) : body
            }
            externalWatch[id]?.cancel()
            if exited { notify("\(name) finished", "\(run.title). \(what)"); toast(.success, "\(name) finished", what) }
        }
    }

    /// Watches again, after a restart, whatever was still out with another tool.
    func resumeExternalWatches() { for r in jobRuns where r.status == .running && r.external != nil { watchExternal(r.id) } }

    /// A system notification, so you hear about it while you are in the other tool. Asking for permission happens the first time.
    func notify(_ title: String, _ body: String) {
        guard !Snapshot.active, Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
            let c = UNMutableNotificationContent(); c.title = title; c.body = body; c.sound = .default
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        }
    }
}
