import Foundation

public struct GitAdvice: Equatable, Sendable {
    /// Plain-language explanation of what happened and what to do.
    public let summary: String
    /// Commands to run, in order, when there is a concrete recovery.
    public let commands: [String]
    /// A worktree the user can open to resolve the problem.
    public let worktreePath: String?
}

/// Turns git's own error text into a plain explanation. Patterns come from real git 2.50 output.
public enum GitAdviser {
    public static func advise(_ output: String) -> GitAdvice? {
        // A fetch tried to write into a branch that is checked out. `git pull` would have moved the branch
        // and then failed; a plain fetch refuses up front and names the worktree.
        if let branch = group(#"refusing to fetch into branch '([^']+)'"#, output) {
            let name = branch.replacingOccurrences(of: "refs/heads/", with: "")
            let path = group(#"checked out at '([^']+)'"#, output)
            let where_ = path.map { " in the worktree “\(URL(fileURLWithPath: $0).lastPathComponent)”" } ?? ""
            return GitAdvice(
                summary: "Something is configured to fetch straight into \(name), which is checked out\(where_), so git won't update it. "
                    + "This is usually a refspec like +refs/heads/\(name):refs/heads/\(name) under remote.origin.fetch, or a script running "
                    + "`git fetch origin \(name):\(name)`. Pull only needs the default +refs/heads/*:refs/remotes/origin/* refspec. "
                    + "If your repository uses per-worktree config, check that as well.",
                commands: ["git config --show-origin --get-all remote.origin.fetch",
                           "git config --worktree --get-all remote.origin.fetch"],
                worktreePath: path)
        }

        // The failure that `git pull` produced: branch ref already moved, working tree could not follow.
        if output.contains("Cannot fast-forward your working tree") {
            let old = group(#"git diff ([0-9a-f]{7,40})"#, output) ?? "<old commit>"
            return GitAdvice(
                summary: "Git moved your branch to the new commit, but couldn't update your files because of local changes. "
                    + "Your files are now out of sync with the branch, so they can look reverted. "
                    + "Save your edits as a patch, reset, then re-apply them.",
                commands: ["git diff \(old) > ~/recover.patch", "git reset --hard", "git apply ~/recover.patch"],
                worktreePath: nil)
        }

        if let path = group(#"(?:already checked out at|already used by worktree at) '([^']+)'"#, output) {
            let name = URL(fileURLWithPath: path).lastPathComponent
            return GitAdvice(
                summary: "That branch is already checked out in the worktree “\(name)”. A branch can only be open in one worktree at a time. "
                    + "Open that worktree to work on the branch, or check out a different branch here.",
                commands: [], worktreePath: path)
        }

        if output.contains("would be overwritten by merge") || output.contains("would be overwritten by checkout") {
            return GitAdvice(
                summary: "You have local changes to files that this update also changes. Commit or stash them, then try again.",
                commands: ["git stash"], worktreePath: nil)
        }

        if output.contains("Not possible to fast-forward") {
            return GitAdvice(
                summary: "Your branch and its remote branch have diverged, so it can't simply move forward. "
                    + "This app only fast-forwards; combine the two histories with a rebase or a merge.",
                commands: ["git pull --rebase"], worktreePath: nil)
        }

        if output.contains("no upstream configured") || output.contains("no tracking information") {
            return GitAdvice(
                summary: "This branch isn't linked to a remote branch yet. Push it first to publish it, then pull and push will work.",
                commands: ["git push --set-upstream origin HEAD"], worktreePath: nil)
        }
        return nil
    }

    private static func group(_ pattern: String, _ text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }
}
