import Foundation

public struct CommandError: Error, LocalizedError {
    public let command: String
    public let status: Int32
    public let stderr: String
    public var errorDescription: String? {
        "\(command) failed (\(status)): \(stderr.trimmingCharacters(in: .whitespacesAndNewlines))"
    }
}

public enum Shell {
    /// Runs an executable found on PATH. GUI apps get a minimal PATH, so common
    /// Homebrew locations are appended.
    public static func run(_ exe: String, _ args: [String], cwd: URL) async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                p.arguments = [exe] + args
                p.currentDirectoryURL = cwd
                var env = ProcessInfo.processInfo.environment
                env["PATH"] = (env["PATH"] ?? "/usr/bin:/bin") + ":/opt/homebrew/bin:/usr/local/bin"
                env["GIT_TERMINAL_PROMPT"] = "0"
                // Never take git's optional locks (e.g. the index refresh `git status` does). This app inspects
                // repositories that agents are actively writing to, and must not make their git commands fail.
                env["GIT_OPTIONAL_LOCKS"] = "0"
                env["LC_ALL"] = "C.UTF-8"
                p.environment = env
                let out = Pipe(), err = Pipe()
                p.standardOutput = out
                p.standardError = err
                do { try p.run() } catch { cont.resume(throwing: error); return }
                // Drain stderr concurrently to avoid pipe-buffer deadlock.
                var errData = Data()
                let errQueue = DispatchQueue(label: "stderr")
                let group = DispatchGroup()
                group.enter()
                errQueue.async { errData = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
                let outData = out.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                p.waitUntilExit()
                if p.terminationStatus == 0 {
                    cont.resume(returning: String(decoding: outData, as: UTF8.self))
                } else {
                    cont.resume(throwing: CommandError(
                        command: ([exe] + args).prefix(3).joined(separator: " "),
                        status: p.terminationStatus,
                        stderr: String(decoding: errData, as: UTF8.self)))
                }
            }
        }
    }

    public struct Output: Sendable { public let status: Int32; public let stdout: String; public let stderr: String; public let timedOut: Bool }

    /// Runs a command with optional stdin and a time limit, and returns whatever it printed even when it fails.
    /// `claude` reports errors as JSON on stdout with a non-zero exit, so a thrown error would lose the reason.
    public static func capture(_ exe: String, _ args: [String], cwd: URL, stdin: String? = nil, timeout: TimeInterval = 300, env extra: [String: String] = [:]) async -> Output {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                p.arguments = [exe] + args
                p.currentDirectoryURL = cwd
                var env = ProcessInfo.processInfo.environment
                let home = NSHomeDirectory()
                env["PATH"] = (env["PATH"] ?? "/usr/bin:/bin") + ":/opt/homebrew/bin:/usr/local/bin:\(home)/.local/bin:\(home)/.claude/local"
                env["GIT_OPTIONAL_LOCKS"] = "0"
                for (k, v) in extra { env[k] = v }
                p.environment = env
                let inp = Pipe(), out = Pipe(), err = Pipe()
                p.standardInput = inp; p.standardOutput = out; p.standardError = err
                do { try p.run() } catch { cont.resume(returning: Output(status: 127, stdout: "", stderr: "\(error.localizedDescription)", timedOut: false)); return }
                var timedOut = false
                let killer = DispatchWorkItem { timedOut = true; p.terminate() }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
                let group = DispatchGroup()
                var outData = Data(), errData = Data()
                group.enter(); DispatchQueue.global().async { outData = out.fileHandleForReading.readDataToEndOfFile(); group.leave() }
                group.enter(); DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
                if let stdin { try? inp.fileHandleForWriting.write(contentsOf: Data(stdin.utf8)) }
                try? inp.fileHandleForWriting.close()
                group.wait(); p.waitUntilExit(); killer.cancel()
                cont.resume(returning: Output(status: p.terminationStatus, stdout: String(decoding: outData, as: UTF8.self),
                                              stderr: String(decoding: errData, as: UTF8.self), timedOut: timedOut))
            }
        }
    }

    /// Like `capture`, but hands each line of stdout to `onLine` as it arrives, so a long run can be followed while it happens.
    /// The returned output still holds everything that was printed.
    public static func stream(_ exe: String, _ args: [String], cwd: URL, stdin: String? = nil, timeout: TimeInterval = 300,
                              env extra: [String: String] = [:], onLine: @escaping @Sendable (String) -> Void) async -> Output {
        // Cancelling the task that waits on this ends the process, so a run can be stopped.
        let box = ProcessBox()
        return await withTaskCancellationHandler { await streamUncancelled(exe, args, cwd: cwd, stdin: stdin, timeout: timeout, env: extra, box: box, onLine: onLine) } onCancel: { box.cancel() }
    }

    private static func streamUncancelled(_ exe: String, _ args: [String], cwd: URL, stdin: String?, timeout: TimeInterval,
                                          env extra: [String: String], box: ProcessBox, onLine: @escaping @Sendable (String) -> Void) async -> Output {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                p.arguments = [exe] + args
                p.currentDirectoryURL = cwd
                var env = ProcessInfo.processInfo.environment
                let home = NSHomeDirectory()
                env["PATH"] = (env["PATH"] ?? "/usr/bin:/bin") + ":/opt/homebrew/bin:/usr/local/bin:\(home)/.local/bin:\(home)/.claude/local"
                env["GIT_OPTIONAL_LOCKS"] = "0"
                for (k, v) in extra { env[k] = v }
                p.environment = env
                let inp = Pipe(), out = Pipe(), err = Pipe()
                p.standardInput = inp; p.standardOutput = out; p.standardError = err
                do { try p.run() } catch { cont.resume(returning: Output(status: 127, stdout: "", stderr: "\(error.localizedDescription)", timedOut: false)); return }
                box.set(p)
                var timedOut = false
                let killer = DispatchWorkItem { timedOut = true; p.terminate() }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
                let group = DispatchGroup()
                var errData = Data()
                group.enter(); DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
                var all = Data(), pending = Data()
                group.enter()
                DispatchQueue.global().async {
                    let handle = out.fileHandleForReading
                    while true {
                        let chunk = handle.availableData
                        if chunk.isEmpty { break }
                        all.append(chunk); pending.append(chunk)
                        while let nl = pending.firstIndex(of: 10) {
                            let line = pending[pending.startIndex..<nl]
                            pending.removeSubrange(pending.startIndex...nl)
                            if !line.isEmpty { onLine(String(decoding: line, as: UTF8.self)) }
                        }
                    }
                    if !pending.isEmpty { onLine(String(decoding: pending, as: UTF8.self)) }
                    group.leave()
                }
                if let stdin { try? inp.fileHandleForWriting.write(contentsOf: Data(stdin.utf8)) }
                try? inp.fileHandleForWriting.close()
                group.wait(); p.waitUntilExit(); killer.cancel()
                cont.resume(returning: Output(status: p.terminationStatus, stdout: String(decoding: all, as: UTF8.self),
                                              stderr: String(decoding: errData, as: UTF8.self), timedOut: timedOut))
            }
        }
    }
}

/// Holds a running process so that cancelling can end it, whichever happens first: the process starting or the cancel arriving.
final class ProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false
    func set(_ p: Process) { lock.lock(); process = p; let c = cancelled; lock.unlock(); if c { p.terminate() } }
    func cancel() { lock.lock(); cancelled = true; let p = process; lock.unlock(); p?.terminate() }
}
