import Foundation

// How the agents on a goal work as a team. Each step is one agent's run, so they cannot talk live; what they have instead is what a team
// that works by handing work over has: a shared channel attached to the goal, the right to ask a teammate for something, and a reviewer who
// can send work back. An agent says these things in a small block at the end of its report, the app carries them out, and every agent is
// briefed with what was said to it. All of it is bounded, so a team cannot keep itself busy for ever.

public struct TeamMessage: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable { case note, request, review, system }
    public var id = UUID().uuidString
    public var from: String             // an agent's id, "you", or "factory" for what the app did
    public var to: String               // an agent's id, "team" for everyone, or "you"
    public var kind: Kind
    public var text: String
    public var step: Int?               // the step it was said from
    public var at: Date = .now
    public init(from: String, to: String, kind: Kind = .note, text: String, step: Int? = nil, at: Date = .now) {
        self.from = from; self.to = to; self.kind = kind; self.text = text; self.step = step; self.at = at
    }
    public static func name(_ id: String) -> String {
        switch id { case "you": "You"; case "team": "the team"; case "factory": "Factory"; default: FactoryAgent.named(id)?.name ?? id }
    }
}

/// What an agent asked of the team at the end of a step.
public struct TeamSignal: Sendable, Equatable {
    public struct Note: Sendable, Equatable { public var to: String; public var text: String
        public init(to: String, text: String) { self.to = to; self.text = text } }
    /// Work for a teammate. `resume` brings the asker back afterwards to carry on with the answer.
    public struct Request: Sendable, Equatable { public var to: String; public var title: String; public var description: String; public var resume: Bool
        public init(to: String, title: String, description: String, resume: Bool) { self.to = to; self.title = title; self.description = description; self.resume = resume } }
    public struct Change: Sendable, Equatable { public var to: String; public var title: String; public var description: String
        public init(to: String, title: String, description: String) { self.to = to; self.title = title; self.description = description } }
    public var notes: [Note] = []
    public var requests: [Request] = []
    /// A reviewer's decision: nil when the step wasn't a review, true when the work passes.
    public var approved: Bool?
    public var changes: [Change] = []
    public init() {}
    public var isEmpty: Bool { notes.isEmpty && requests.isEmpty && changes.isEmpty && approved == nil }

    static let fence = try! NSRegularExpression(pattern: #"```team\s*\n([\s\S]*?)```"#)

    /// Finds the team block in a report, and gives the report back without it. A report with no block, or a block that isn't valid, is
    /// left as it is: an agent that says nothing to the team has simply finished its step.
    public static func extract(_ text: String) -> (signal: TeamSignal, rest: String)? {
        let ns = text as NSString
        guard let m = fence.matches(in: text, range: NSRange(location: 0, length: ns.length)).last,
              let o = JSONText.object(in: ns.substring(with: m.range(at: 1))) else { return nil }
        func s(_ v: Any?, _ n: Int) -> String { String(((v as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(n)) }
        func who(_ v: Any?) -> String {
            let raw = s(v, 40).lowercased()
            if raw.isEmpty || raw == "team" || raw == "all" || raw == "everyone" { return "team" }
            if raw == "you" || raw == "human" || raw == "user" || raw == "person" { return "you" }
            return FactoryAgent.resolve(raw).id
        }
        var out = TeamSignal()
        for n in ((o["notes"] as? [[String: Any]]) ?? []).prefix(6) {
            let t = s(n["text"] ?? n["message"], 700); if !t.isEmpty { out.notes.append(Note(to: who(n["to"]), text: t)) }
        }
        for r in ((o["requests"] as? [[String: Any]]) ?? []).prefix(4) {
            let title = s(r["title"], 120); guard !title.isEmpty else { continue }
            let to = who(r["to"]); guard to != "team", to != "you" else { continue }                 // work goes to one teammate; a person is asked with NEEDS_INPUT
            out.requests.append(Request(to: to, title: title, description: s(r["description"], 1200), resume: (r["resume"] as? Bool) ?? false))
        }
        let verdict = s(o["verdict"], 20).lowercased()
        if ["approve", "approved", "pass", "passes", "ok"].contains(verdict) { out.approved = true }
        if ["changes", "changes_requested", "request_changes", "reject", "fail", "fails"].contains(verdict) { out.approved = false }
        for c in ((o["changes"] as? [[String: Any]]) ?? []).prefix(5) {
            let title = s(c["title"], 120); guard !title.isEmpty else { continue }
            let to = who(c["to"])
            out.changes.append(Change(to: to == "team" || to == "you" ? FactoryAgent.engineer.id : to, title: title, description: s(c["description"], 1200)))
        }
        if !out.changes.isEmpty, out.approved == nil { out.approved = false }
        guard !out.isEmpty else { return nil }
        let rest = (ns.substring(to: m.range.location) + ns.substring(from: m.range.location + m.range.length)).trimmingCharacters(in: .whitespacesAndNewlines)
        return (out, rest)
    }
}

public enum Team {
    /// How many steps a team may add to a goal, and how many times one piece of work may be sent back. Past either, a person decides.
    public static let maxAdded = 8
    public static let maxRounds = 2

    /// The part of every agent's brief that says who is on the team and how to reach them.
    public static func protocolText(me: FactoryAgent) -> String {
        let others = FactoryAgent.team.filter { $0.id != me.id }.map { "- \($0.id): \($0.name). \($0.summary)" }.joined(separator: "\n")
        return """
        You are one of a team. Your teammates:
        \(others)
        You cannot talk to them while you work, but you can leave them word and ask them for work. If, and only if, you have something for the team, end your report with one block like this:
        ```team
        {"notes":[{"to":"qa","text":"what they need to know to do their part, such as a decision you made or where the tricky case is"}],
         "requests":[{"to":"staff","title":"short title of the work","description":"exactly what you need from them","resume":true}],
         "verdict":"approve",
         "changes":[{"to":"engineer","title":"what must change","description":"where, why, and what done looks like"}]}
        ```
        - notes: a message for one teammate (by id) or for "team". Use it to pass on what the next person would otherwise have to rediscover. To tell the person running this something, use "you".
        - requests: work you need from a teammate before the goal can go on, which is not already a step in the plan. Set "resume" true if you must carry on yourself once they have done it. Do not ask for work that is already planned.
        - verdict and changes: only if your step is a review or a check. "approve" if the work meets its criteria; otherwise "changes" with each thing that must be fixed, addressed to who should fix it. Be specific enough that they can do it without asking you.
        Leave out any key you have nothing for, and leave the block out entirely when you have nothing to say. Never use it to hand off your own step.
        """
    }

    /// The messages an agent should be told when it takes a step: what was addressed to it or to the whole team, newest last.
    public static func inbox(for agent: String, in messages: [TeamMessage], limit: Int = 12) -> [TeamMessage] {
        Array(messages.filter { ($0.to == agent || $0.to == "team") && $0.from != agent && $0.kind != .system }.suffix(limit))
    }

    public struct Outcome: Sendable, Equatable {
        public var added: [Int] = []            // the numbers of the steps added to the plan
        public var messages: [TeamMessage] = []
    }

    /// Carries out what an agent asked for at the end of step `n`: posts its notes, adds the work it asked teammates for, and, for a
    /// review that didn't pass, adds the fixes and a re-check. Steps that waited on step `n` now also wait on what was added, so nothing
    /// built on the old work goes ahead before it is put right. Returns what changed; the caller makes tasks for the new steps.
    public static func apply(_ signal: TeamSignal, fromStep n: Int, to goal: inout FactoryGoal, asking: Bool = false, now: Date = .now) -> Outcome {
        guard var plan = goal.plan, let origin = plan.steps.first(where: { $0.n == n }) else { return Outcome() }
        var out = Outcome()
        let me = origin.agent
        func say(_ to: String, _ kind: TeamMessage.Kind, _ text: String, from: String? = nil) { out.messages.append(TeamMessage(from: from ?? me, to: to, kind: kind, text: text, step: n, at: now)) }
        for note in signal.notes { say(note.to, .note, note.text) }

        var next = (plan.steps.map(\.n).max() ?? 0) + 1
        var budget = maxAdded - plan.steps.filter { $0.addedBy != nil }.count
        var tails = [Int]()                     // what the steps after `n` must now also wait for
        func add(_ agent: String, _ title: String, _ description: String, after: [Int], round: Int? = nil, acceptance: [String] = [], verification: String = "") -> Int? {
            guard budget > 0 else { return nil }
            budget -= 1
            let step = GoalPlan.Step(n: next, title: title, agent: agent, description: description, acceptance: acceptance, verification: verification, dependsOn: after, files: [], size: "S", addedBy: me, round: round)
            plan.steps.append(step); out.added.append(next); next += 1
            return step.n
        }

        // When step `n` also stopped to ask the person, it is not finished: what it asked teammates for cannot wait for it, so it starts now,
        // and step `n`, picked up again after the answer, waits for it instead.
        var mustWait = [Int]()
        for r in signal.requests where r.to != me {
            guard let asked = add(r.to, r.title, r.description.isEmpty ? r.title : r.description, after: asking ? [] : [n]) else { break }
            if asking { mustWait.append(asked) }
            say(r.to, .request, "Asked for: \(r.title)" + (r.description.isEmpty ? "" : ". \(r.description)"))
            if r.resume, !asking, let back = add(me, "Continue: \(origin.title)", "Carry on with your step now that \(TeamMessage.name(r.to)) has done what you asked (\"\(r.title)\"). Their result is in what came before. The step was:\n\(origin.description)",
                                        after: [asked], acceptance: origin.acceptance, verification: origin.verification) { tails.append(back) }
            else { tails.append(asked) }
        }

        if signal.approved == false, !signal.changes.isEmpty {
            let round = (origin.round ?? 0) + 1
            if round > maxRounds {
                say("you", .system, "This has been sent back \(maxRounds) times and still doesn't pass: \(signal.changes.map(\.title).joined(separator: "; ")). It needs your decision.", from: "factory")
            } else {
                var fixes = [Int]()
                for c in signal.changes {
                    guard let f = add(c.to, "Fix: \(c.title)", c.description.isEmpty ? c.title : c.description, after: [n]) else { break }
                    fixes.append(f)
                    say(c.to, .review, "Sent back: \(c.title)" + (c.description.isEmpty ? "" : ". \(c.description)"))
                }
                if !fixes.isEmpty, let again = add(me, "Re-check: \(origin.title.replacingOccurrences(of: "Re-check: ", with: ""))",
                                                  "The fixes you asked for have been made. Check again, against the same criteria and against each thing you sent back. The step was:\n\(origin.description)",
                                                  after: fixes, round: round, acceptance: origin.acceptance, verification: origin.verification) { tails.append(again) }
                else { tails += fixes }
            }
        } else if signal.approved == true {
            say("team", .review, "Approved: \(origin.title)")
        }

        if budget == 0, out.added.count < signal.requests.count + signal.changes.count {
            say("you", .system, "The team has added \(maxAdded) steps to this goal, which is the limit. More was asked for and not added; look at the channel and decide.", from: "factory")
        }
        if !mustWait.isEmpty, let i = plan.steps.firstIndex(where: { $0.n == n }) { plan.steps[i].dependsOn = Array(Set(plan.steps[i].dependsOn + mustWait)).sorted() }
        // Whatever waited on this step now waits on what it led to as well.
        if !tails.isEmpty {
            let fresh = Set(out.added)
            for i in plan.steps.indices where plan.steps[i].dependsOn.contains(n) && !fresh.contains(plan.steps[i].n) {
                plan.steps[i].dependsOn = Array(Set(plan.steps[i].dependsOn + tails)).sorted()
            }
        }
        goal.plan = plan
        goal.channel = goal.messages + out.messages
        return out
    }
}
