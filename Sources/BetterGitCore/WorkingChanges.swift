import Foundation

/// One changed line of a file's diff: which hunk, and which line within it.
public struct LineKey: Hashable, Sendable {
    public let hunk: Int
    public let line: Int
    public init(hunk: Int, line: Int) { self.hunk = hunk; self.line = line }
}

/// What is included in the next commit for one file: all of it, or only the chosen lines.
public enum FileSelection: Equatable, Sendable {
    case all
    case lines(Set<LineKey>)
}

public enum PatchBuilder {
    /// Every added or deleted line of the file, in order.
    public static func changedKeys(_ file: FileDiff) -> [LineKey] {
        file.hunks.enumerated().flatMap { h, hunk in
            hunk.lines.enumerated().compactMap { l, line in (line.kind == .add || line.kind == .delete) ? LineKey(hunk: h, line: l) : nil }
        }
    }

    /// A patch that applies only the chosen lines to the file as it is now in the index. A chosen addition is added, a chosen deletion is removed.
    /// An addition that wasn't chosen is left out; a deletion that wasn't chosen becomes an ordinary unchanged line. Hunks left with no change are dropped.
    public static func patch(for file: FileDiff, selected: Set<LineKey>) -> String? {
        let raw = file.text.split(separator: "\n", omittingEmptySubsequences: false)
        var header: [Substring] = []
        for line in raw { if line.hasPrefix("@@") { break }; header.append(line) }
        var out: [String] = header.map(String.init)
        var delta = 0, wrote = false
        for (hi, hunk) in file.hunks.enumerated() {
            let (oldStart, _, ctx) = DiffParser.parseHunkHeader(Substring(hunk.header))
            var lines: [String] = []
            var oldN = 0, newN = 0, changed = false, lastKept = false
            for (li, l) in hunk.lines.enumerated() {
                switch l.kind {
                case .context: lines.append(" " + l.text); oldN += 1; newN += 1; lastKept = true
                case .add:
                    if selected.contains(LineKey(hunk: hi, line: li)) { lines.append("+" + l.text); newN += 1; changed = true; lastKept = true } else { lastKept = false }
                case .delete:
                    if selected.contains(LineKey(hunk: hi, line: li)) { lines.append("-" + l.text); oldN += 1; changed = true } else { lines.append(" " + l.text); oldN += 1; newN += 1 }
                    lastKept = true
                case .noNewline: if lastKept { lines.append("\\ No newline at end of file") }
                }
            }
            guard changed else { continue }
            out.append("@@ -\(oldStart),\(oldN) +\(oldStart == 0 ? 1 : oldStart + delta),\(newN) @@" + (ctx.isEmpty ? "" : " " + ctx))
            out += lines
            delta += newN - oldN; wrote = true
        }
        return wrote ? out.joined(separator: "\n") + "\n" : nil
    }
}

public struct StashEntry: Identifiable, Sendable, Hashable {
    public let ref: String          // stash@{0}
    public let message: String
    public let when: String         // "2 hours ago"
    public var id: String { ref }
}

public extension FileChange {
    var isUntracked: Bool { index == "?" && worktree == "?" }
}

public extension GitRepository {
    private func hasHead() async -> Bool { (try? await git(["rev-parse", "--verify", "-q", "HEAD"])) != nil }

    /// The change of one file against the last commit: what a commit of it would contain.
    func headDiff(path: String) async -> String {
        guard await hasHead() else { return (try? await git(["diff", "--cached", "--", path])) ?? "" }
        return (try? await git(["diff", "HEAD", "--", path])) ?? ""
    }

    private func applyToIndex(_ patch: String) async throws {
        let out = await Shell.capture("git", ["apply", "--cached", "--recount", "--whitespace=nowarn", "-"], cwd: url, stdin: patch, timeout: 30)
        if out.status != 0 { throw CommandError(command: "git apply --cached", status: out.status, stderr: out.stderr) }
    }

    /// Commits exactly what is selected. The index is rebuilt from the selection first, so anything staged by hand but not selected stays out.
    /// `files` are every changed file; a path not in `selection` is left out.
    func commit(message: String, files: [FileChange], selection: [String: FileSelection]) async throws {
        let everything = !files.isEmpty && files.allSatisfy { selection[$0.path] == .all }
        if await hasHead() { try await git(["reset", "-q"]) } else { _ = try? await git(["rm", "-r", "--cached", "-q", "--ignore-unmatch", "."]) }
        if everything {
            try await git(["add", "-A"])
        } else {
            for f in files {
                guard let sel = selection[f.path] else { continue }
                switch sel {
                case .all: try await git(["add", "-A", "--", f.path])
                case .lines(let keys):
                    var diff: FileDiff
                    if f.isUntracked {
                        let text = (try? String(contentsOf: url.appendingPathComponent(f.path), encoding: .utf8)) ?? ""
                        diff = DiffParser.addition(path: f.path, contents: text)
                    } else {
                        diff = DiffParser.parse(await headDiff(path: f.path)).first ?? FileDiff(path: f.path, additions: 0, deletions: 0, text: "")
                    }
                    if let p = PatchBuilder.patch(for: diff, selected: keys) { try await applyToIndex(p) }
                }
            }
        }
        try await git(["commit", "-m", message])
    }

    // MARK: discard, ignore

    /// Throws away local changes to these files. Tracked files go back to the last commit; untracked files are deleted.
    func discard(_ files: [FileChange]) async throws {
        let head = await hasHead()
        for f in files {
            if f.isUntracked { try await git(["clean", "-fd", "--", f.path]) }
            else if head { try await git(["restore", "--source=HEAD", "--staged", "--worktree", "--", f.path]) }
            else { try await git(["rm", "-f", "--cached", "-q", "--", f.path]); try? FileManager.default.removeItem(at: url.appendingPathComponent(f.path)) }
        }
    }

    /// Adds a line to .gitignore, creating the file if needed.
    func ignore(_ pattern: String) throws {
        let file = url.appendingPathComponent(".gitignore")
        var text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        if text.split(separator: "\n").contains(where: { $0 == Substring(pattern) }) { return }
        if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
        try (text + pattern + "\n").write(to: file, atomically: true, encoding: .utf8)
    }

    // MARK: stash

    func stashes() async -> [StashEntry] {
        guard let out = try? await git(["stash", "list", "--format=%gd%x1f%s%x1f%cr"]) else { return [] }
        return out.split(separator: "\n").compactMap { line in
            let f = line.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            return f.count == 3 ? StashEntry(ref: f[0], message: f[1], when: f[2]) : nil
        }
    }
    func stashAll(message: String) async throws { try await git(["stash", "push", "--include-untracked", "-m", message]) }
    func stashFiles(_ ref: String) async -> [String] {
        var out = (try? await git(["stash", "show", "--include-untracked", "--name-only", ref])) ?? ""
        if out.isEmpty { out = (try? await git(["stash", "show", "--name-only", ref])) ?? "" }
        return out.split(separator: "\n").map(String.init)
    }
    func stashPop(_ ref: String) async throws { try await git(["stash", "pop", ref]) }
    func stashDrop(_ ref: String) async throws { try await git(["stash", "drop", ref]) }
}
