import Foundation

// Handing work to an agent tool that is already on this Mac. The tool runs in its own window, under its own account and settings; this app
// only opens it in the right folder with the task, and then watches that folder for what the tool does.

public struct Harness: Identifiable, Sendable, Hashable {
    /// How the tool is opened. A terminal tool takes the task as its first prompt and tells us when it exits. An app is opened on the folder
    /// with the task on the clipboard, and only its commits tell us anything.
    public enum Style: String, Codable, Sendable { case terminal, app }

    public let id: String
    public let name: String
    public let style: Style
    public let command: String?         // the binary, for a terminal tool
    public let app: String?             // the bundle's name in /Applications, for an app
    /// What comes between the command and the task. The task itself is passed as one quoted argument.
    public let promptFlag: [String]

    public static let known: [Harness] = [
        Harness(id: "claude", name: "Claude Code", style: .terminal, command: "claude", app: nil, promptFlag: []),
        Harness(id: "codex", name: "Codex", style: .terminal, command: "codex", app: nil, promptFlag: []),
        Harness(id: "opencode", name: "OpenCode", style: .terminal, command: "opencode", app: nil, promptFlag: ["--prompt"]),
        Harness(id: "cursor", name: "Cursor", style: .app, command: nil, app: "Cursor", promptFlag: []),
        Harness(id: "conductor", name: "Conductor", style: .app, command: nil, app: "Conductor", promptFlag: []),
        Harness(id: "zed", name: "Zed", style: .app, command: nil, app: "Zed", promptFlag: []),
        Harness(id: "vscode", name: "VS Code", style: .app, command: nil, app: "Visual Studio Code", promptFlag: []),
    ]
    public static func named(_ id: String) -> Harness? { known.first { $0.id == id } }

    /// The known tools that are installed. `hasCommand` says whether a binary is on the login shell's path; `hasApp` whether a bundle exists.
    public static func detect(hasCommand: (String) -> Bool, hasApp: (String) -> Bool) -> [Harness] {
        known.filter { h in h.command.map(hasCommand) ?? false || h.app.map(hasApp) ?? false }
    }

    /// Quotes a string for a POSIX shell: wrapped in single quotes, with any single quote inside closed, escaped and reopened.
    public static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// The script a terminal window runs: go to the folder, start the tool with the task, and when the tool exits write its status to
    /// `done` so the app knows. The task is read from a file, so nothing in it is ever parsed by the shell.
    public func script(dir: String, promptFile: String, doneFile: String) -> String? {
        guard style == .terminal, let command else { return nil }
        let call = ([command] + promptFlag + ["\"$TASK\""]).joined(separator: " ")
        return """
        #!/bin/zsh -l
        cd \(Self.quote(dir)) || exit 1
        TASK="$(cat \(Self.quote(promptFile)))"
        \(call)
        echo $? > \(Self.quote(doneFile))
        echo
        echo "\(name) has exited. Better Git has been told. You can close this window."

        """
    }
}

/// A run that happens in another tool. Kept on the run so it can be watched again after the app restarts.
public struct ExternalRun: Codable, Sendable, Hashable {
    public var tool: String             // Harness.id
    public var dir: String
    public var style: Harness.Style
    public var doneFile: String?
    public var seen: Int                // commits already reported
    public init(tool: String, dir: String, style: Harness.Style, doneFile: String?, seen: Int = 0) {
        self.tool = tool; self.dir = dir; self.style = style; self.doneFile = doneFile; self.seen = seen
    }
}

public enum HandOff {
    /// What the other tool is told: the task, where it is, and the two house rules that keep its work reviewable from here.
    public static func prompt(task: String, pr: PRSummary?, worktree: Bool) -> String {
        var out = [task.trimmingCharacters(in: .whitespacesAndNewlines)]
        if let pr { out.append("Context: this folder is checked out at pull request #\(pr.number), \"\(pr.title)\" (\(pr.head) into \(pr.base)).") }
        out.append(worktree ? "You are in a git worktree on its own branch. Commit your work here when it is done. Do not push."
                            : "This is the main checkout. Read and answer; do not change files unless asked to above.")
        return out.joined(separator: "\n\n")
    }

    /// What changed since the last look, as the lines to report. `commits` is newest first.
    public static func news(commits: [String], seen: Int) -> [String] { commits.count > seen ? Array(commits.prefix(commits.count - seen)) : [] }
}
