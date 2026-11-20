import SwiftUI
import BetterGitCore

/// What the app knows about its connection to a Vercel Board. Kept apart from AppState's stored properties so the mirror can be removed in one piece.
@MainActor @Observable final class BoardLink {
    var config = BoardConfig()
    var problems: [String] = []
    var fileExists = false
    var identity: String?           // "Board General, writing as better-git", once checked
    var lastError: String?
    var checking = false
    var sent = 0
    var queue: Task<Void, Never>?
    var lastRenew: [String: Date] = [:]
}

extension AppState {
    /// One link per app. Stored on the type because AppState's own stored properties live in its class body.
    var board: BoardLink { BoardLinkStore.shared }

    var boardMirrors: Bool { board.config.enabled && repo != nil && !Snapshot.active }

    func loadBoardConfig() {
        guard let root = factoryRoot, !Snapshot.active else { return }
        if let text = try? String(contentsOf: root.appendingPathComponent(BoardConfig.path), encoding: .utf8) {
            let parsed = BoardConfig.parse(text)
            board.config = parsed.config; board.problems = parsed.problems; board.fileExists = true
        } else { board.config = BoardConfig(); board.problems = []; board.fileExists = false }
    }

    func saveBoardConfig(_ text: String) {
        saveFactoryFile(BoardConfig.path, text)
        loadBoardConfig()
        if board.config.enabled { Task { await checkBoard() } } else { board.identity = nil; board.lastError = nil }
    }

    /// Asks the board who we are. Nothing is written.
    func checkBoard() async {
        guard let repo else { return }
        board.checking = true; defer { board.checking = false }
        if let missing = await BoardClient.cliStatus(cwd: repo.url) { board.identity = nil; board.lastError = missing; return }
        switch await BoardClient(repo: repo.url, config: board.config).run(.whoami) {
        case .success(let out): board.identity = BoardCommand.identity(fromWhoami: out) ?? "Connected"; board.lastError = nil
        case .failure(let f): board.identity = nil; board.lastError = f.message
        }
    }

    enum BoardEvent { case created(claimed: Bool), claimed, blocked(String, FactoryTask.Hold), answered(String), completed(String), failed(String), reopened, cancelled(boardID: String) }

    /// Tells the board what happened to a task. Sent one at a time, in order, and never in the way of local work: a failure is shown, not thrown.
    func mirror(_ event: BoardEvent, task id: String) {
        guard boardMirrors, let repo else { return }
        if let t = task(id), t.job == "follow-up" { return }               // the app's own timers aren't team business
        let config = board.config, link = board, repoName = repoDisplayName
        let previous = link.queue
        link.queue = Task { @MainActor [weak self] in
            await previous?.value
            guard let self else { return }
            let client = BoardClient(repo: repo.url, config: config)
            @MainActor func send(_ op: BoardOp) async -> String? {
                switch await client.run(op) {
                case .success(let out): link.sent += 1; link.lastError = nil; return out
                case .failure(let f): link.lastError = f.message; return nil
                }
            }
            switch event {
            case .created(let claimed):
                guard let t = self.task(id), t.boardID == nil else { return }
                let needs = t.needs.compactMap { self.task($0)?.boardID }
                if let out = await send(.create(key: t.id, text: BoardCommand.text(for: t), labels: BoardCommand.labels(for: t, repo: repoName), needs: needs, claim: claimed)),
                   let remote = BoardCommand.taskID(fromOutput: out) {
                    TaskBoard.change(id, in: &self.tasks) { $0.boardID = remote }; self.saveTasks()
                    if claimed { link.lastRenew[id] = .now }
                }
            case .cancelled(let remote): _ = await send(.cancel(remote, reason: "Removed in Better Git."))
            default:
                guard let remote = self.task(id)?.boardID else { return }
                switch event {
                case .claimed: if await send(.claim(remote)) != nil { link.lastRenew[id] = .now }
                case .blocked(let q, let hold):
                    _ = await send(.reply(remote, text: q))                                   // the question, where people read
                    _ = await send(.block(remote, question: q, kind: hold.rawValue))          // the hold, so the board lists it as waiting
                    link.lastRenew[id] = nil
                case .answered(let text): _ = await send(.reply(remote, text: text)); _ = await send(.unblock(remote))
                case .completed(let result): _ = await send(.complete(remote, result: result)); link.lastRenew[id] = nil
                case .failed(let reason): _ = await send(.fail(remote, reason: reason)); link.lastRenew[id] = nil
                case .reopened: _ = await send(.reopen(remote))
                default: break
                }
            }
        }
    }

    /// A claim on the board is a lease of a few minutes. While a task runs here, keep its lease, or the board hands it to someone else.
    func renewBoardLeases() {
        guard boardMirrors, let repo else { return }
        let config = board.config, link = board
        for t in tasks where t.state == .claimed {
            guard let remote = t.boardID, Date.now.timeIntervalSince(link.lastRenew[t.id] ?? .distantPast) > 150 else { continue }
            link.lastRenew[t.id] = .now
            let previous = link.queue
            link.queue = Task { @MainActor in
                await previous?.value
                if case .failure(let f) = await BoardClient(repo: repo.url, config: config).run(.renew(remote)) { link.lastError = f.message }
            }
        }
    }
}

@MainActor enum BoardLinkStore { static let shared = BoardLink() }
