import Foundation

// MARK: Model

/// One worktree, inspected: what is in it, how it relates to the base branch, and which agent (if any) owns it.
public struct FleetEntry: Identifiable, Sendable, Hashable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let branch: String?
    public let head: String
    public let isMain: Bool
    public let isLocked: Bool
    public let isPrunable: Bool               // the directory is gone; `git worktree prune` clears it
    public let dirtyFiles: [String]           // uncommitted changes
    public let ahead: Int                     // commits the base doesn't have
    public let behind: Int                    // commits on the base this worktree lacks
    public let isMerged: Bool                 // every commit here is already in the base
    /// A merged pull request whose head is this worktree's HEAD or a descendant of it: the work landed, even if it was
    /// squashed (which leaves nothing in git's history to find).
    public let prLanded: Int?
    public let lastCommit: Date?
    public let lastSubject: String
    public let lastActivity: Date?            // newest of: last commit, newest edited dirty file
    public let changedFiles: [String]         // changed against the base, plus uncommitted paths
    /// Who owns the worktree: decided by its branch (`claude/…`) or its location (`.claude/worktrees`).
    public let agent: AgentKind?
    /// A weaker signal: the newest commit has an agent as co-author, whoever owns the worktree.
    public let assistedBy: AgentKind?
    public let model: String?
    /// Commits that exist only here. With no upstream, every commit ahead of the base counts.
    public let unpushed: Int
    /// The branch's remote was deleted, which after a squash-merge is the usual sign the work landed.
    public let upstreamGone: Bool

    public init(path: String, name: String, branch: String?, head: String, isMain: Bool, isLocked: Bool, isPrunable: Bool,
                dirtyFiles: [String], ahead: Int, behind: Int, isMerged: Bool, prLanded: Int?, lastCommit: Date?,
                lastSubject: String, lastActivity: Date?, changedFiles: [String], agent: AgentKind?, assistedBy: AgentKind?,
                model: String?, unpushed: Int, upstreamGone: Bool) {
        self.path = path; self.name = name; self.branch = branch; self.head = head; self.isMain = isMain
        self.isLocked = isLocked; self.isPrunable = isPrunable; self.dirtyFiles = dirtyFiles; self.ahead = ahead
        self.behind = behind; self.isMerged = isMerged; self.prLanded = prLanded; self.lastCommit = lastCommit
        self.lastSubject = lastSubject; self.lastActivity = lastActivity; self.changedFiles = changedFiles
        self.agent = agent; self.assistedBy = assistedBy; self.model = model; self.unpushed = unpushed
        self.upstreamGone = upstreamGone
    }
}

extension FleetEntry {
    /// The same entry, now known to have landed through pull request `number`.
    public func landed(by number: Int) -> FleetEntry {
        FleetEntry(path: path, name: name, branch: branch, head: head, isMain: isMain, isLocked: isLocked, isPrunable: isPrunable,
                   dirtyFiles: dirtyFiles, ahead: ahead, behind: behind, isMerged: isMerged, prLanded: number,
                   lastCommit: lastCommit, lastSubject: lastSubject, lastActivity: lastActivity, changedFiles: changedFiles,
                   agent: agent, assistedBy: assistedBy, model: model, unpushed: unpushed, upstreamGone: upstreamGone)
    }

    /// Remote branch deleted, merge unconfirmed: the cases worth asking GitHub about.
    public var needsPRLookup: Bool { upstreamGone && prLanded == nil && !isMerged && !isMain && branch != nil && ahead > 0 }
}

public enum FleetStatus: Int, Sendable, CaseIterable, Comparable {
    case running      // an agent process is working in it right now
    case active       // changed in the last 15 minutes
    case dirty        // uncommitted changes, nothing happening
    case inReview     // has an open pull request
    case merged       // its work landed (commits in the base, a merged PR, or its remote branch was deleted)
    case unpushed     // commits that exist nowhere else
    case stale        // pushed, no PR, untouched for two weeks
    case pushed       // pushed, no PR yet
    case clean

    public static func < (a: FleetStatus, b: FleetStatus) -> Bool { a.rawValue < b.rawValue }
}

public enum Fleet {
    public static let activeWindow: TimeInterval = 15 * 60
    public static let staleAfter: TimeInterval = 14 * 86_400

    /// `trustRemoteGone`: treat a deleted remote branch as proof of merging. Only sensible when PR data couldn't be
    /// loaded, since new local commits made after the branch was deleted would otherwise look merged.
    public static func status(_ e: FleetEntry, running: Bool, hasOpenPR: Bool, trustRemoteGone: Bool = false,
                              now: Date = .now) -> FleetStatus {
        if running { return .running }
        if let t = e.lastActivity, now.timeIntervalSince(t) < activeWindow { return .active }
        if !e.dirtyFiles.isEmpty { return .dirty }
        if hasOpenPR { return .inReview }
        if !e.isMain && (e.isMerged || e.prLanded != nil || (trustRemoteGone && e.upstreamGone)) { return .merged }
        if e.unpushed > 0 { return .unpushed }              // the one state where removing the work's only copy matters
        let idle = e.lastActivity.map { now.timeIntervalSince($0) > staleAfter } ?? false
        if e.ahead > 0 { return idle ? .stale : .pushed }
        return idle && !e.isMain ? .stale : .clean
    }

    /// Removing is only offered when nothing could be lost: nothing uncommitted, nothing running, nothing unique.
    public static func isRemovable(_ e: FleetEntry, status: FleetStatus) -> Bool {
        status == .merged && !e.isMain && !e.isLocked && e.dirtyFiles.isEmpty
    }
}

/// Several worktrees changing the same file: a merge conflict waiting to happen.
public struct FleetOverlap: Identifiable, Sendable, Hashable {
    public var id: String { file }
    public let file: String
    public let worktrees: [String]            // names, sorted
    /// At least one of them is running, was just edited, or has uncommitted changes, so a clash is imminent.
    public let isHot: Bool

    /// Files changed in two or more *live* worktrees (running, active, dirty, in review or unpushed). Merged, stale and
    /// idle worktrees, the main checkout and generated files are ignored. Hot overlaps come first, then the widest.
    public static func find(_ entries: [FleetEntry], status: (FleetEntry) -> FleetStatus) -> [FleetOverlap] {
        var byFile: [String: [(name: String, hot: Bool)]] = [:]
        for e in entries where !e.isMain && !e.isPrunable {
            let st = status(e)
            guard st <= .inReview || st == .unpushed else { continue }
            let hot = st <= .dirty
            for f in Set(e.changedFiles) where !GeneratedFiles.isGenerated(f) { byFile[f, default: []].append((e.name, hot)) }
        }
        return byFile.filter { $0.value.count >= 2 }
            .map { FleetOverlap(file: $0.key, worktrees: $0.value.map(\.name).sorted(), isHot: $0.value.contains { $0.hot }) }
            .sorted { a, b in
                if a.isHot != b.isHot { return a.isHot }
                if a.worktrees.count != b.worktrees.count { return a.worktrees.count > b.worktrees.count }
                return a.file < b.file
            }
    }
}

// MARK: Running agents

public enum AgentProcesses {
    public struct Running: Sendable, Hashable {
        public let kind: AgentKind
        public let cwd: String
        public let pid: Int
    }

    /// Agent CLIs working in a directory right now, found from each process's working directory.
    public static func scan() async -> [Running] {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        async let lsof = try? Shell.run("lsof", ["-nP", "+c", "0", "-d", "cwd", "-Fpcn"], cwd: home)
        async let ps = try? Shell.run("ps", ["-axo", "pid=,command="], cwd: home)
        return parse(lsof: await lsof ?? "", ps: await ps ?? "")
    }

    static func kind(command: String, args: String) -> AgentKind? {
        switch command {
        case "claude": return .claude
        case "codex": return .codex
        case "aider": return .aider
        case "cursor-agent": return .cursor
        case "gemini": return .gemini
        case "node", "bun", "python", "python3":
            // npm installs run the CLI through an interpreter; the script path gives it away.
            let a = args.lowercased()
            if a.contains("claude-code") || a.contains("/bin/claude") { return .claude }
            if a.contains("/codex") || a.contains("openai/codex") { return .codex }
            if a.contains("aider") { return .aider }
            return nil
        default: return nil
        }
    }

    static func parse(lsof: String, ps: String) -> [Running] {
        var args: [Int: String] = [:]
        for line in ps.split(separator: "\n") {
            let t = line.drop(while: { $0 == " " })
            guard let space = t.firstIndex(of: " "), let pid = Int(t[..<space]) else { continue }
            args[pid] = String(t[t.index(after: space)...])
        }
        var out: [Running] = []
        var pid = 0, command = ""
        for line in lsof.split(separator: "\n") {
            guard let tag = line.first else { continue }
            let value = String(line.dropFirst())
            switch tag {
            case "p": pid = Int(value) ?? 0; command = ""
            case "c": command = value
            case "n":
                if let k = kind(command: command, args: args[pid] ?? "") { out.append(Running(kind: k, cwd: value, pid: pid)) }
            default: break
            }
        }
        return out
    }

    /// The agent working in `worktree`, matching the process's directory or any directory below it.
    public static func match(_ running: [Running], worktree path: String) -> Running? {
        running.first { $0.cwd == path || $0.cwd.hasPrefix(path + "/") }
    }
}

// MARK: Scanning

public enum FleetScanner {
    /// `origin/main`, or whatever `origin/HEAD` points at.
    public static func defaultBase(of repo: GitRepository) async -> String {
        if let out = try? await repo.git(["symbolic-ref", "--short", "refs/remotes/origin/HEAD"]) {
            let t = out.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { return t }
        }
        for candidate in ["origin/main", "origin/master", "main", "master"] {
            if (try? await repo.git(["rev-parse", "--verify", "--quiet", candidate])) != nil { return candidate }
        }
        return "origin/main"
    }

    /// Inspects every worktree, a handful at a time, calling `onBatch` with the entries finished so far.
    public static func scan(repo: GitRepository, base: String, mergedPRs: [String: GitHubClient.MergedPR] = [:],
                            maxConcurrent: Int = 8,
                            onEntry: @Sendable (FleetEntry, Int, Int) -> Void = { _, _, _ in }) async -> [FleetEntry] {
        let worktrees = await repo.worktrees()
        var results: [FleetEntry] = []
        results.reserveCapacity(worktrees.count)
        await withTaskGroup(of: FleetEntry.self) { group in
            var next = 0
            func enqueue() {
                guard next < worktrees.count else { return }
                let w = worktrees[next]; next += 1
                group.addTask { await inspect(w, base: base, mergedPRs: mergedPRs) }
            }
            for _ in 0..<min(maxConcurrent, worktrees.count) { enqueue() }
            for await entry in group {
                results.append(entry)
                onEntry(entry, results.count, worktrees.count)
                enqueue()
            }
        }
        return results
    }

    static func inspect(_ w: Worktree, base: String, mergedPRs: [String: GitHubClient.MergedPR]) async -> FleetEntry {
        let owner = w.branch.flatMap(AgentDetector.agent(forBranch:)) ?? AgentDetector.agent(forPath: w.path)
        func entry(dirty: [String] = [], ahead: Int = 0, behind: Int = 0, merged: Bool = false, last: Date? = nil, subject: String = "",
                   activity: Date? = nil, changed: [String] = [], assisted: AgentKind? = nil, model: String? = nil,
                   unpushed: Int = 0, gone: Bool = false, landed: Int? = nil) -> FleetEntry {
            FleetEntry(path: w.path, name: w.name, branch: w.branch, head: w.head, isMain: w.isMain, isLocked: w.isLocked,
                       isPrunable: w.isPrunable, dirtyFiles: dirty, ahead: ahead, behind: behind, isMerged: merged, prLanded: landed,
                       lastCommit: last, lastSubject: subject, lastActivity: activity, changedFiles: changed,
                       agent: owner, assistedBy: assisted, model: model, unpushed: unpushed, upstreamGone: gone)
        }
        guard !w.isPrunable, FileManager.default.fileExists(atPath: w.path) else { return entry() }

        let g = GitRepository(url: URL(fileURLWithPath: w.path))
        async let statusOut = try? await g.status()
        async let lastOut = try? await g.git(["log", "-1", "--format=%ct%x1f%s%x1f%aN%x1f%aE%x1f%b"])
        async let countOut = try? await g.git(["rev-list", "--left-right", "--count", "HEAD...\(base)"])
        async let diffOut = try? await g.git(["diff", "--name-only", "\(base)...HEAD"])
        async let mergedOut = g.isAncestor("HEAD", of: base)
        async let unpushedOut = try? await g.git(["rev-list", "--count", "@{u}..HEAD"])      // fails when there is no upstream
        async let trackOut = try? await g.git(["for-each-ref", "--format=%(upstream:track)", "refs/heads/\(w.branch ?? "")"])

        let dirty = ((await statusOut) ?? []).map(\.path)
        var last: Date?, subject = "", model: String?, assisted: AgentKind?
        if let l = await lastOut {
            let f = l.split(separator: "\u{1f}", maxSplits: 4, omittingEmptySubsequences: false)
            if f.count >= 4 {
                last = TimeInterval(f[0].trimmingCharacters(in: .whitespacesAndNewlines)).map { Date(timeIntervalSince1970: $0) }
                subject = String(f[1])
                let a = AgentDetector.attribution(name: String(f[2]), email: String(f[3]), body: f.count == 5 ? String(f[4]) : "")
                if a.isAgentInvolved { assisted = a.agent; model = a.model }
            }
        }
        let counts = ((await countOut) ?? "").split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        let committed = ((await diffOut) ?? "").split(separator: "\n").map(String.init)

        // The newest edit to an uncommitted file shows an agent is still busy even before it commits.
        var activity = last
        for p in dirty.prefix(40) {
            let url = URL(fileURLWithPath: w.path).appendingPathComponent(p)
            if let m = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date {
                activity = max(activity ?? m, m)
            }
        }
        let ahead = counts.count == 2 ? counts[0] : 0
        let unpushed = (await unpushedOut).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? ahead   // no upstream: all of it
        let gone = ((await trackOut) ?? "").contains("gone")
        // Landed by PR only if HEAD is the merged tip or behind it. Commits made after the merge are new work.
        var landed: Int?
        if let pr = w.branch.flatMap({ mergedPRs[$0] }), await g.isAncestor("HEAD", of: pr.headOid) { landed = pr.number }
        return entry(dirty: dirty, ahead: ahead, behind: counts.count == 2 ? counts[1] : 0,
                     merged: await mergedOut, last: last, subject: subject, activity: activity,
                     changed: Array(Set(committed + dirty)), assisted: assisted, model: model, unpushed: unpushed, gone: gone,
                     landed: landed)
    }
}

extension FleetScanner {
    /// For worktrees whose remote branch is gone but whose merge isn't confirmed, ask GitHub for the PRs on exactly that
    /// branch and accept a merged one only if its tip contains this worktree's HEAD. Anything else stays unconfirmed.
    public static func settleDeletedBranches(_ entries: [FleetEntry], gh: GitHubClient, maxConcurrent: Int = 6) async -> [FleetEntry] {
        let candidates = entries.filter(\.needsPRLookup)
        guard !candidates.isEmpty else { return entries }
        var landed: [String: Int] = [:]
        await withTaskGroup(of: (String, Int?).self) { group in
            var next = 0
            func enqueue() {
                guard next < candidates.count else { return }
                let e = candidates[next]; next += 1
                group.addTask {
                    guard let branch = e.branch, let prs = try? await gh.pullRequests(forHead: branch) else { return (e.path, nil) }
                    let g = GitRepository(url: URL(fileURLWithPath: e.path))
                    for pr in prs where pr.state == "MERGED" {
                        if await g.isAncestor("HEAD", of: pr.headOid) { return (e.path, pr.number) }
                    }
                    return (e.path, nil)
                }
            }
            for _ in 0..<min(maxConcurrent, candidates.count) { enqueue() }
            for await (path, number) in group {
                if let number { landed[path] = number }
                enqueue()
            }
        }
        return entries.map { e in landed[e.path].map { e.landed(by: $0) } ?? e }
    }
}

extension GitRepository {
    /// True when `rev` is already part of `base` (exit status 0 from `merge-base --is-ancestor`).
    func isAncestor(_ rev: String, of base: String) async -> Bool {
        do { _ = try await git(["merge-base", "--is-ancestor", rev, base]); return true } catch { return false }
    }

    /// Removes a worktree. Git itself refuses if it has uncommitted changes or is locked, which is the safety net.
    public func removeWorktree(path: String) async throws { try await git(["worktree", "remove", "--", path]) }

    /// Clears records of worktrees whose directories no longer exist.
    public func pruneWorktrees() async throws { try await git(["worktree", "prune"]) }
}
