import Foundation

/// What happened lately, newest first: runs that finished or failed, what they posted to GitHub, questions agents asked and what you answered.
/// The Overview shows it so you can see the team's last actions without opening a run. Pure, so it is tested.
public enum ActivityFeed {
    public struct Event: Identifiable, Sendable, Equatable {
        public enum Kind: String, Sendable { case finished, failed, posted, asked, answered }
        public let id: String
        public let at: Date
        public let kind: Kind
        public var title: String
        public var detail: String
        public var agent: String?
        public var runID: String?
        public var pr: Int?
        public var taskID: String?
    }

    private static func about(_ r: JobRun) -> String { r.prNumber.map { " on #\($0)" } ?? "" }

    public static func build(runs: [JobRun], tasks: [FactoryTask], now: Date = .now, days: Double = 7, limit: Int = 10) -> [Event] {
        let since = now.addingTimeInterval(-days * 86_400)
        var out: [Event] = []
        for r in runs {
            guard r.status == .done || r.status == .failed, let end = r.finishedAt ?? Optional(r.startedAt), end >= since else { continue }
            let failed = r.status == .failed
            out.append(Event(id: "run:" + r.id, at: end, kind: failed ? .failed : .finished,
                             title: r.label + about(r) + (failed ? " failed" : " finished"),
                             detail: failed ? (r.error.map { String($0.split(separator: "\n").first ?? "") } ?? "") : (r.costUSD.map { String(format: "$%.2f", $0) } ?? ""),
                             agent: r.by, runID: r.id, pr: r.prNumber))
            for (i, p) in r.posts.enumerated() {
                let what = p.kind == "comment" ? "a comment" : "a \(p.kind)"
                out.append(Event(id: "post:\(r.id):\(i)", at: max(p.at, end), kind: .posted, title: "Posted \(what)" + about(r), detail: r.label, agent: r.by, runID: r.id, pr: r.prNumber))
            }
        }
        for t in tasks {
            for n in t.thread where n.at >= since && (n.kind == .question || n.kind == .answer) {
                let who = n.kind == .answer ? "You answered" : "Asked you"
                out.append(Event(id: "note:" + n.id, at: n.at, kind: n.kind == .answer ? .answered : .asked, title: who + ": " + t.title,
                                 detail: String(n.text.prefix(110)), agent: t.assignee, pr: t.prNumber, taskID: t.id))
            }
        }
        return Array(out.sorted { $0.at != $1.at ? $0.at > $1.at : $0.id < $1.id }.prefix(max(limit, 0)))
    }
}
