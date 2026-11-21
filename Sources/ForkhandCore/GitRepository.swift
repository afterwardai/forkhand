import Foundation

public struct GitRepository: Sendable {
    public let url: URL
    public init(url: URL) { self.url = url }

    @discardableResult
    func git(_ args: [String]) async throws -> String {
        try await Shell.run("git", args, cwd: url)
    }

    public static func root(of url: URL) async throws -> GitRepository {
        let out = try await Shell.run("git", ["rev-parse", "--show-toplevel"], cwd: url)
        return GitRepository(url: URL(fileURLWithPath: out.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    // MARK: History

    /// `ref` nil is every branch; otherwise only the commits reachable from that ref ("HEAD" for the current branch).
    public func log(limit: Int = 1000, ref: String? = nil) async throws -> [Commit] {
        let fmt = "%H%x1f%P%x1f%an%x1f%ae%x1f%at%x1f%D%x1f%s%x1f%b%x1e"   // body last: it can contain newlines
        let out = try await git(["log", ref ?? "--all", "--date-order", "--decorate=full",
                                 "-n", String(limit), "--format=\(fmt)"])
        return Self.parseLog(out)
    }

    static func parseLog(_ out: String) -> [Commit] {
        out.split(separator: "\u{1e}", omittingEmptySubsequences: true).compactMap { rec in
            let f = rec.split(separator: "\u{1f}", maxSplits: 7, omittingEmptySubsequences: false)
                .map { String($0) }
            guard f.count == 7 || f.count == 8 else { return nil }
            let hash = f[0].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !hash.isEmpty else { return nil }
            return Commit(
                hash: hash,
                parents: f[1].split(separator: " ").map(String.init),
                author: f[2], email: f[3],
                date: Date(timeIntervalSince1970: TimeInterval(f[4]) ?? 0),
                subject: f[6],
                refs: parseRefs(f[5]),
                attribution: AgentDetector.attribution(name: f[2], email: f[3], body: f.count == 8 ? f[7] : ""))
        }
    }

    static func parseRefs(_ s: String) -> [Ref] {
        s.split(separator: ",").compactMap { raw in
            var t = raw.trimmingCharacters(in: .whitespaces)
            var current = false
            if t.hasPrefix("HEAD -> ") { current = true; t.removeFirst("HEAD -> ".count) }
            if t == "HEAD" { return Ref(name: "HEAD", kind: .head, isCurrent: true) }
            if t.hasPrefix("tag: refs/tags/") { return Ref(name: String(t.dropFirst(15)), kind: .tag, isCurrent: false) }
            if t.hasPrefix("refs/heads/") { return Ref(name: String(t.dropFirst(11)), kind: .local, isCurrent: current) }
            if t.hasPrefix("refs/remotes/") {
                let n = String(t.dropFirst(13))
                if n.hasSuffix("/HEAD") { return nil }
                return Ref(name: n, kind: .remote, isCurrent: false)
            }
            return nil
        }
    }

    // MARK: Branches

    public func branches() async throws -> [Branch] {
        let out = try await git(["for-each-ref", "--format=%(refname)%1f%(HEAD)%1f%(upstream:short)",
                                 "refs/heads", "refs/remotes"])
        return out.split(separator: "\n").compactMap { line in
            let f = line.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            guard f.count == 3 else { return nil }
            let isRemote = f[0].hasPrefix("refs/remotes/")
            let name = f[0].replacingOccurrences(of: isRemote ? "refs/remotes/" : "refs/heads/", with: "")
            if name.hasSuffix("/HEAD") { return nil }
            return Branch(name: name, isRemote: isRemote, isCurrent: f[1] == "*",
                          upstream: f[2].isEmpty ? nil : f[2])
        }
    }

    // MARK: Working tree

    public func status() async throws -> [FileChange] {
        let out = try await git(["status", "--porcelain=v1", "-z", "--untracked-files=all"])
        var changes: [FileChange] = []
        var parts = out.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)[...]
        while let e = parts.popFirst() {
            guard e.count > 3 else { continue }
            let chars = Array(e)
            let (x, y) = (chars[0], chars[1])
            let path = String(e.dropFirst(3))
            if x == "R" || x == "C" { _ = parts.popFirst() } // skip original path
            changes.append(FileChange(path: path, index: x, worktree: y))
        }
        return changes
    }

    public func stage(_ path: String) async throws { try await git(["add", "--", path]) }
    public func unstage(_ path: String) async throws { try await git(["restore", "--staged", "--", path]) }
    public func commit(message: String) async throws { try await git(["commit", "-m", message]) }
    public func fetch() async throws { try await git(["fetch", "--all", "--prune"]) }
    /// Fetch, then fast-forward. Deliberately not `git pull`: pull fetches with --update-head-ok, so if any
    /// refspec writes into the checked-out branch, git moves the branch ref first and then dies with
    /// "Cannot fast-forward your working tree" when you have local edits, leaving files out of sync.
    /// A plain fetch refuses that case up front, and `merge --ff-only` never half-applies.
    public func pull() async throws {
        try await git(["fetch"])
        try await git(["merge", "--ff-only", "@{u}"])
    }
    public func push() async throws { try await git(["push"]) }
    public func createBranch(_ name: String) async throws { try await git(["checkout", "-b", name]) }

    /// Commits the current branch is ahead of / behind its upstream. Nil without an upstream.
    public func aheadBehind() async -> (ahead: Int, behind: Int)? {
        guard let out = try? await git(["rev-list", "--left-right", "--count", "HEAD...@{u}"]) else { return nil }
        let n = out.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        return n.count == 2 ? (n[0], n[1]) : nil
    }

    public func checkout(_ branch: String) async throws { try await git(["checkout", branch]) }

    public func diff(path: String, staged: Bool) async throws -> String {
        try await git(["diff"] + (staged ? ["--cached"] : []) + ["--", path])
    }

    public func show(_ hash: String) async throws -> String {
        try await git(["show", "--patch", "-M", "--format=", hash])
    }

    // MARK: Worktrees & fetch state

    public func worktrees() async -> [Worktree] {
        guard let out = try? await git(["worktree", "list", "--porcelain"]) else { return [] }
        return Self.parseWorktrees(out)
    }

    static func parseWorktrees(_ out: String) -> [Worktree] {
        var result: [Worktree] = []
        for block in out.components(separatedBy: "\n\n") {
            var path: String?, head = "", branch: String?, locked = false, prunable = false
            for line in block.split(separator: "\n") {
                if line.hasPrefix("worktree ") { path = String(line.dropFirst(9)) }
                else if line.hasPrefix("HEAD ") { head = String(line.dropFirst(5)) }
                else if line.hasPrefix("branch ") {
                    let b = String(line.dropFirst(7))
                    branch = b.hasPrefix("refs/heads/") ? String(b.dropFirst(11)) : b
                }
                else if line.hasPrefix("locked") { locked = true }
                else if line.hasPrefix("prunable") { prunable = true }
            }
            if let path { result.append(Worktree(path: path, head: head, branch: branch,
                                                 isMain: result.isEmpty, isLocked: locked, isPrunable: prunable)) }
        }
        return result
    }

    /// When `git fetch` last updated this repository (FETCH_HEAD's modification time).
    public func lastFetch() async -> Date? {
        guard let out = try? await git(["rev-parse", "--git-common-dir"]) else { return nil }
        let dir = URL(fileURLWithPath: out.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: url)
        let attrs = try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("FETCH_HEAD").path)
        return attrs?[.modificationDate] as? Date
    }

    public func remoteSlug() async -> String? {
        guard let out = try? await git(["remote", "get-url", "origin"]) else { return nil }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
