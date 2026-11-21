import Foundation

/// A piece of work on the board. A task is what a person asks for; a run is one attempt by an agent to do it. A task can wait for other tasks, be held
/// for a person's answer, and be tried again, and it keeps one thread with everything that was said about it.
public struct FactoryTask: Identifiable, Codable, Sendable, Hashable {
    public enum State: String, Codable, Sendable { case ready, claimed, blocked, done, failed, suspended }
    public enum Hold: String, Codable, Sendable { case needsInput = "needs_input", awaitingApproval = "awaiting_approval" }

    /// What a stranger needs to do the work: what to build, which files are theirs, what to leave alone, and the check that proves it is done.
    public struct Brief: Codable, Sendable, Hashable {
        public var what: String
        public var owns: [String]
        public var outOfScope: String
        public var doneWhen: String
        public init(what: String, owns: [String] = [], outOfScope: String = "", doneWhen: String = "") {
            self.what = what; self.owns = owns; self.outOfScope = outOfScope; self.doneWhen = doneWhen
        }
        /// The brief as the agent reads it.
        public var text: String {
            var out = [what.trimmingCharacters(in: .whitespacesAndNewlines)]
            if !owns.isEmpty { out.append("Files you own (change nothing outside them): " + owns.joined(separator: ", ")) }
            if !outOfScope.trimmingCharacters(in: .whitespaces).isEmpty { out.append("Out of scope: " + outOfScope) }
            if !doneWhen.trimmingCharacters(in: .whitespaces).isEmpty { out.append("Done when: " + doneWhen) }
            return out.joined(separator: "\n")
        }
    }

    public struct Note: Codable, Sendable, Hashable, Identifiable {
        public enum Kind: String, Codable, Sendable { case brief, started, question, answer, result, failed, followUp, suspended }
        public var id = UUID().uuidString
        public var kind: Kind
        public var author: String           // "You", "Agent" or "App"
        public var text: String
        public var at: Date = .now
        public init(_ kind: Kind, by author: String, _ text: String, at: Date = .now) { self.kind = kind; self.author = author; self.text = text; self.at = at }
    }

    /// Something the app does by itself later, such as checking CI a few minutes after a push.
    public struct FollowUp: Codable, Sendable, Hashable {
        public var action: String           // "check-ci"
        public var due: Date
        public var tries = 0
        public init(action: String, due: Date) { self.action = action; self.due = due }
    }

    public var id = UUID().uuidString
    public var title: String
    public var job: String                  // a JobChoice id ("reviewPR", "custom:x"), or "follow-up" for something the app does itself
    public var prNumber: Int?
    public var brief: Brief
    public var state: State = .ready
    public var needs: [String] = []         // ids of tasks that must be done first
    public var hold: Hold?
    public var question: String?            // what it is held for, in one line
    public var runIDs: [String] = []
    public var thread: [Note] = []
    public var followUp: FollowUp?
    public var boardID: String?             // this task on the Vercel Board, when the repository mirrors there
    public var goalID: String?              // the goal this is a step of, when the factory planned it
    public var step: Int?                   // which step of that goal's plan
    public var assignee: String?            // the agent of the team it was given to, when the job itself isn't an agent's
    public var createdAt: Date = .now
    public var settledAt: Date?

    public init(title: String, job: String, prNumber: Int? = nil, brief: Brief, needs: [String] = []) {
        self.title = title; self.job = job; self.prNumber = prNumber; self.brief = brief; self.needs = needs
        thread = [Note(.brief, by: "You", brief.text)]
    }

    public var isOpen: Bool { state != .done && state != .failed }
    public var lastRun: String? { runIDs.last }
    /// The question and the answer so far, for the agent that takes the task up again.
    public var answers: String {
        thread.filter { $0.kind == .question || $0.kind == .answer }.map { ($0.kind == .question ? "You asked: " : "The person answered: ") + $0.text }.joined(separator: "\n")
    }
}

/// The rules of the board. Pure, so they are tested without an app.
public enum TaskBoard {
    public enum Column: String, CaseIterable, Sendable, Identifiable {
        case waiting, ready, running, needsYou, suspended, done
        public var id: String { rawValue }
        public var title: String { switch self { case .waiting: "Waiting"; case .ready: "Ready"; case .running: "Running"; case .needsYou: "Needs you"; case .suspended: "Suspended"; case .done: "Done" } }
        public var hint: String {
            switch self { case .waiting: "On another task or a timer"; case .ready: "Next free agent"; case .running: "An agent has it"; case .needsYou: "A question or an approval"; case .suspended: "Cancelled while its agent is paused"; case .done: "Finished or failed" }
        }
    }

    /// The tasks a task still waits on: the ones it needs that are not done.
    public static func waitingOn(_ t: FactoryTask, in all: [FactoryTask]) -> [FactoryTask] {
        t.needs.compactMap { id in all.first { $0.id == id } }.filter { $0.state != .done }
    }
    /// A needed task failed, so this one can't start until someone retries it or removes the link.
    public static func isStuck(_ t: FactoryTask, in all: [FactoryTask]) -> Bool { waitingOn(t, in: all).contains { $0.state == .failed } }

    /// Can an agent take it now: it is ready, everything it needs is done, and it is not something the app does on a timer.
    public static func canStart(_ t: FactoryTask, in all: [FactoryTask]) -> Bool {
        t.state == .ready && t.followUp == nil && waitingOn(t, in: all).isEmpty
    }
    /// The tasks to start next, oldest first.
    /// The steps of one goal share a worktree, so they run one at a time: a goal with a step under way starts no other.
    public static func next(_ all: [FactoryTask]) -> [FactoryTask] {
        let busy = Set(all.filter { $0.state == .claimed }.compactMap(\.goalID))
        var taken = Set<String>()
        return all.filter { canStart($0, in: all) }.sorted { $0.createdAt != $1.createdAt ? $0.createdAt < $1.createdAt : ($0.step ?? 0) < ($1.step ?? 0) }.filter { t in
            guard let g = t.goalID else { return true }
            return !busy.contains(g) && taken.insert(g).inserted
        }
    }

    public static func column(_ t: FactoryTask, in all: [FactoryTask]) -> Column {
        switch t.state {
        case .done, .failed: .done
        case .blocked: .needsYou
        case .suspended: .suspended
        case .claimed: .running
        case .ready: canStart(t, in: all) ? .ready : .waiting
        }
    }
    public static func columns(_ all: [FactoryTask]) -> [Column: [FactoryTask]] {
        var out = [Column: [FactoryTask]]()
        for t in all { out[column(t, in: all), default: []].append(t) }
        for c in Column.allCases { out[c] = (out[c] ?? []).sorted { c == .done ? ($0.settledAt ?? $0.createdAt) > ($1.settledAt ?? $1.createdAt) : $0.createdAt < $1.createdAt } }
        return out
    }

    /// Would making `task` wait for `need` create a loop (a task that, through others, waits for itself)?
    public static func wouldLoop(_ task: String, needing need: String, in all: [FactoryTask]) -> Bool {
        if task == need { return true }
        var seen = Set<String>(), stack = [need]
        while let id = stack.popLast() {
            guard seen.insert(id).inserted, let t = all.first(where: { $0.id == id }) else { continue }
            if t.needs.contains(task) { return true }
            stack += t.needs
        }
        return false
    }

    // MARK: changes

    public static func change(_ id: String, in all: inout [FactoryTask], _ f: (inout FactoryTask) -> Void) { if let i = all.firstIndex(where: { $0.id == id }) { f(&all[i]) } }

    public static func claim(_ id: String, run: String, in all: inout [FactoryTask], at: Date = .now) {
        change(id, in: &all) { t in
            t.state = .claimed; t.hold = nil; t.question = nil
            if !t.runIDs.contains(run) { t.runIDs.append(run); t.thread.append(.init(.started, by: "Agent", t.runIDs.count == 1 ? "Started." : "Started again (attempt \(t.runIDs.count)).", at: at)) }
        }
    }
    public static func complete(_ id: String, result: String, in all: inout [FactoryTask], at: Date = .now) {
        change(id, in: &all) { t in t.state = .done; t.hold = nil; t.question = nil; t.settledAt = at; t.thread.append(.init(.result, by: "Agent", result, at: at)) }
    }
    public static func fail(_ id: String, reason: String, in all: inout [FactoryTask], at: Date = .now) {
        change(id, in: &all) { t in t.state = .failed; t.hold = nil; t.settledAt = at; t.thread.append(.init(.failed, by: "App", reason, at: at)) }
    }
    /// Holds a task for a person. The agent's slot is free again; the task goes nowhere until it is answered.
    public static func block(_ id: String, _ hold: FactoryTask.Hold, question: String, in all: inout [FactoryTask], at: Date = .now) {
        change(id, in: &all) { t in t.state = .blocked; t.hold = hold; t.question = question; t.thread.append(.init(.question, by: "Agent", question, at: at)) }
    }
    /// Cancels what a task was waiting for, because nobody can act on it now (its agent is paused). The question stays on it, so resuming puts it back.
    public static func suspend(_ id: String, reason: String, in all: inout [FactoryTask], at: Date = .now) {
        change(id, in: &all) { t in
            guard t.state == .blocked || t.state == .claimed || t.state == .ready else { return }
            t.state = .suspended; t.thread.append(.init(.suspended, by: "App", reason, at: at))
        }
    }
    /// Takes a suspended task up again: back to the question it was held for, or back to the queue.
    public static func resume(_ id: String, in all: inout [FactoryTask]) {
        change(id, in: &all) { t in
            guard t.state == .suspended else { return }
            t.state = (t.hold != nil && t.question != nil) ? .blocked : .ready
        }
    }
    /// The person answered: the task goes back to the queue, and the next agent reads the question and the answer.
    public static func answer(_ id: String, _ text: String, in all: inout [FactoryTask], at: Date = .now) {
        change(id, in: &all) { t in
            guard t.state == .blocked else { return }
            t.thread.append(.init(.answer, by: "You", text, at: at)); t.state = .ready; t.hold = nil; t.question = nil
        }
    }
    public static func retry(_ id: String, in all: inout [FactoryTask]) {
        change(id, in: &all) { t in if t.state == .failed { t.state = .ready; t.settledAt = nil } }
    }

    /// Follow-ups whose time has come.
    public static func due(_ all: [FactoryTask], now: Date = .now) -> [FactoryTask] { all.filter { $0.state == .ready && ($0.followUp.map { $0.due <= now } ?? false) } }
}

/// How an agent says "I need a person to decide this" and stops, instead of guessing.
public enum JobQuestion {
    public static let marker = "NEEDS_INPUT:"
    public static let instruction = """
    If you reach a decision that is a person's to make (a trade-off the task doesn't settle, something that can't be undone, a requirement you would have to guess), do not guess. \
    Stop, leave your work in the worktree as it is (unfinished work may stay uncommitted), and end your answer with one line that starts with `\(marker)` followed by the question and your recommendation. \
    A person answers and the task is picked up again with the answer. Use it only when you are truly blocked, never for something you can find out by reading the code.
    """

    /// The question an answer ends with, and the answer without it.
    public static func extract(_ text: String) -> (question: String, rest: String)? {
        let lines = text.components(separatedBy: "\n")
        guard let i = lines.lastIndex(where: { $0.trimmingCharacters(in: CharacterSet(charactersIn: " *_`>-")).hasPrefix(marker) }) else { return nil }
        let first = lines[i].trimmingCharacters(in: CharacterSet(charactersIn: " *_`>-")).dropFirst(marker.count)
        // The question may run on for a line or two; it ends at the first blank line or rule (a write job's summary follows it).
        let more = lines[(i + 1)...].prefix { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.hasPrefix("---") }.prefix(4)
        let q = ([String(first)] + more).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " *_`\n"))
        guard !q.isEmpty else { return nil }
        return (String(q.prefix(600)), lines[..<i].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

public extension JobKind {
    /// Jobs whose answer is prose or code, so a question at the end of it can be read. Reports and scans answer in a fixed shape and can't ask.
    var canAsk: Bool { [.implement, .fixCI, .resolveFeedback, .resolveConflicts, .custom, .writeDescription].contains(self) }
}

public extension JobPrompts.Prompt {
    func asking() -> JobPrompts.Prompt { JobPrompts.Prompt(instructions: instructions + "\n\n" + JobQuestion.instruction, stdin: stdin) }
    /// The same prompt for a task that was held for a person and has now been answered. `resumed` says the earlier attempt's work is still in the worktree.
    func answered(_ qa: String, resumed: Bool = false) -> JobPrompts.Prompt {
        var extra = [String]()
        if !qa.isEmpty { extra.append("This task was started before and stopped for a decision. Continue from the answer:\n" + qa) }
        if resumed { extra.append("You are in the same worktree as the earlier attempt. Its work is still here, committed or not: run `git status` and `git log --oneline -5` first, and carry on from it instead of starting over.") }
        return extra.isEmpty ? self : JobPrompts.Prompt(instructions: instructions + "\n\n" + extra.joined(separator: "\n\n"), stdin: stdin)
    }
}

/// Tasks are kept as one JSON file per repository, beside the runs.
public enum TaskStore {
    public static let keep = 200
    public static func fileURL(forRepoRoot root: String, base: URL? = nil) -> URL {
        let dir = base ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("forkhand/tasks", isDirectory: true)
        let safe = root.replacingOccurrences(of: "/", with: "_")
        return dir.appendingPathComponent(safe + ".json")
    }
    public static func load(from url: URL) -> [FactoryTask] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode([FactoryTask].self, from: data)) ?? []
    }
    public static func save(_ tasks: [FactoryTask], to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Open tasks are always kept; finished ones are trimmed, oldest first.
        let open = tasks.filter(\.isOpen), closed = tasks.filter { !$0.isOpen }.sorted { ($0.settledAt ?? $0.createdAt) > ($1.settledAt ?? $1.createdAt) }
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(open + closed.prefix(max(0, keep - open.count))) { try? data.write(to: url, options: .atomic) }
    }
}
