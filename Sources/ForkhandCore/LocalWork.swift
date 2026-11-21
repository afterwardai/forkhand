import Foundation

/// What this Mac has for a pull request's branch that GitHub doesn't: files changed but not committed, and commits not pushed.
public struct LocalWork: Sendable, Hashable {
    public var branch: String
    /// Where the branch is checked out, if it is. Only a checked-out branch can have uncommitted changes.
    public var path: String?
    public var uncommitted: Int
    public var unpushed: Int
    public init(branch: String, path: String? = nil, uncommitted: Int = 0, unpushed: Int = 0) {
        self.branch = branch; self.path = path; self.uncommitted = uncommitted; self.unpushed = unpushed
    }

    public var isClean: Bool { uncommitted == 0 && unpushed == 0 }
    public var uncommittedText: String? { uncommitted == 0 ? nil : "\(uncommitted) uncommitted file\(uncommitted == 1 ? "" : "s")" }
    public var unpushedText: String? { unpushed == 0 ? nil : "\(unpushed) commit\(unpushed == 1 ? "" : "s") not pushed" }
    /// "3 uncommitted files, 2 commits not pushed", or nil when GitHub has everything.
    public var summary: String? { isClean ? nil : [uncommittedText, unpushedText].compactMap { $0 }.joined(separator: ", ") }
}

public enum LocalWorkScan {
    /// The branches worth asking git about: pull request heads that exist here. `remote` holds the branches origin is known to have.
    public static func plan(heads: [String], local: Set<String>, remote: Set<String>, worktrees: [String: String]) -> [(branch: String, path: String?, compare: Bool)] {
        var seen = Set<String>()
        return heads.filter { seen.insert($0).inserted && (local.contains($0) || worktrees[$0] != nil) }
            .map { (branch: $0, path: worktrees[$0], compare: remote.contains($0)) }
    }

    /// Lines of `git status --porcelain`, one per changed file.
    public static func changedCount(_ porcelain: String) -> Int { porcelain.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count }

    /// Reads the local state of each pull request head. Branches that aren't here are left out.
    public static func scan(repo: URL, heads: [String]) async -> [String: LocalWork] {
        async let refsOut = Shell.capture("git", ["for-each-ref", "--format=%(refname)", "refs/heads", "refs/remotes/origin"], cwd: repo, timeout: 30)
        async let treesOut = Shell.capture("git", ["worktree", "list", "--porcelain"], cwd: repo, timeout: 30)
        var local = Set<String>(), remote = Set<String>()
        for line in await refsOut.stdout.split(separator: "\n") {
            if line.hasPrefix("refs/heads/") { local.insert(String(line.dropFirst(11))) }
            else if line.hasPrefix("refs/remotes/origin/") { remote.insert(String(line.dropFirst(20))) }
        }
        var trees = [String: String]()
        for w in GitRepository.parseWorktrees(await treesOut.stdout) where !w.isPrunable { if let b = w.branch { trees[b] = w.path } }
        var out = [String: LocalWork]()
        for item in plan(heads: heads, local: local, remote: remote, worktrees: trees) {
            var work = LocalWork(branch: item.branch, path: item.path)
            if item.compare {
                let n = await Shell.capture("git", ["rev-list", "--count", "refs/remotes/origin/\(item.branch)..refs/heads/\(item.branch)"], cwd: repo, timeout: 20).stdout
                work.unpushed = Int(n.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
            }
            if let p = item.path {
                work.uncommitted = changedCount(await Shell.capture("git", ["status", "--porcelain"], cwd: URL(fileURLWithPath: p), timeout: 20).stdout)
            }
            out[item.branch] = work
        }
        return out
    }
}
