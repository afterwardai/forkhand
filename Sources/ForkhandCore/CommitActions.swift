import Foundation

/// What History shows: every branch, the branch you are on, or one other branch.
public enum HistoryScope: Equatable, Sendable {
    case all, current, branch(String)

    public var storage: String { switch self { case .all: ""; case .current: "@current"; case .branch(let b): b } }
    public init(storage: String) { self = storage.isEmpty ? .all : storage == "@current" ? .current : .branch(storage) }
    /// The ref `git log` starts from; nil means `--all`.
    public var ref: String? { switch self { case .all: nil; case .current: "HEAD"; case .branch(let b): b } }
}

public enum ResetMode: String, CaseIterable, Sendable {
    case soft, mixed, hard
    public var title: String { switch self { case .soft: "Soft"; case .mixed: "Mixed"; case .hard: "Hard" } }
    public var explanation: String {
        switch self {
        case .soft: "Moves the branch back. The undone commits' changes stay staged."
        case .mixed: "Moves the branch back. The undone commits' changes stay in your files, unstaged."
        case .hard: "Moves the branch back and throws the undone commits' changes away, along with any uncommitted changes."
        }
    }
}

/// Things you do to a commit from the History list, like GitHub Desktop's commit menu. Each one is a plain git command; the ones that
/// can stop halfway (revert, cherry-pick) are rolled back if they hit a conflict, so a failed attempt leaves the repository as it was.
extension GitRepository {
    public func headSHA() async -> String? {
        (try? await git(["rev-parse", "HEAD"]))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func isDirty() async -> Bool {
        ((try? await git(["status", "--porcelain", "--untracked-files=no"])) ?? "").contains { !$0.isWhitespace }
    }

    /// Is `sha` part of the current branch's history? Reset only makes sense for those.
    public func isAncestorOfHead(_ sha: String) async -> Bool {
        (try? await git(["merge-base", "--is-ancestor", sha, "HEAD"])) != nil
    }

    /// Has any remote branch got this commit? Rewriting it then needs a force push.
    public func isOnRemote(_ sha: String) async -> Bool {
        ((try? await git(["branch", "-r", "--contains", sha])) ?? "").contains { !$0.isWhitespace }
    }

    public func commitsAheadOfTarget(_ sha: String) async -> Int {
        Int(((try? await git(["rev-list", "--count", "\(sha)..HEAD"])) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    public func fullMessage(of sha: String) async -> String {
        ((try? await git(["log", "-1", "--format=%B", sha])) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func isValidBranchName(_ name: String) async -> Bool {
        guard !name.isEmpty else { return false }
        return (try? await git(["check-ref-format", "--branch", name])) != nil
    }

    public func isValidTagName(_ name: String) async -> Bool {
        guard !name.isEmpty else { return false }
        return (try? await git(["check-ref-format", "refs/tags/\(name)"])) != nil
    }

    /// Rewrites the message of the latest commit (anything staged goes into it too, as with `git commit --amend`).
    public func amend(message: String) async throws { _ = try await git(["commit", "--amend", "-m", message]) }

    public func reset(to sha: String, mode: ResetMode) async throws { _ = try await git(["reset", "--\(mode.rawValue)", sha]) }

    public func checkoutDetached(_ sha: String) async throws { _ = try await git(["checkout", "--detach", sha]) }

    public func createBranch(_ name: String, at sha: String, checkout: Bool) async throws {
        if checkout { _ = try await git(["checkout", "-b", name, sha]) } else { _ = try await git(["branch", name, sha]) }
    }

    public func createTag(_ name: String, at sha: String, message: String?) async throws {
        if let m = message, !m.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { _ = try await git(["tag", "-a", name, "-m", m, sha]) }
        else { _ = try await git(["tag", name, sha]) }
    }

    private func parentCount(_ sha: String) async -> Int {
        ((try? await git(["rev-list", "--parents", "-n", "1", sha])) ?? "").split(separator: " ").count - 1
    }

    /// A new commit that undoes `sha`. A merge commit is reverted against its first parent. On a conflict nothing is left half done.
    public func revert(_ sha: String) async throws {
        let merge = await parentCount(sha) > 1
        do { _ = try await git(["revert", "--no-edit"] + (merge ? ["-m", "1"] : []) + [sha]) }
        catch { try await abort("revert", error) }
    }

    /// Applies `sha` to the current branch as a new commit.
    public func cherryPick(_ sha: String) async throws {
        let merge = await parentCount(sha) > 1
        do { _ = try await git(["cherry-pick"] + (merge ? ["-m", "1"] : []) + [sha]) }
        catch { try await abort("cherry-pick", error) }
    }

    /// If the command stopped on a conflict, roll it back and say so; otherwise rethrow as it was.
    private func abort(_ op: String, _ error: Error) async throws -> Never {
        let marker = op == "revert" ? "REVERT_HEAD" : "CHERRY_PICK_HEAD"
        let inProgress = (try? await git(["rev-parse", "--verify", "--quiet", marker])) != nil
        if inProgress {
            _ = try? await git([op, "--abort"])
            throw CommandError(command: "git \(op)", status: 1, stderr: "It conflicts with the current branch, so nothing was changed. Resolve it by hand in a terminal with `git \(op)`.")
        }
        throw error
    }
}
