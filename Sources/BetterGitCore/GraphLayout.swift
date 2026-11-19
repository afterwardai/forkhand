import Foundation

/// One row of the commit graph. Lane numbers are column indices.
public struct GraphRow: Identifiable, Sendable {
    public var id: String { commit.id }
    public let commit: Commit
    /// Column of this commit's node.
    public let lane: Int
    /// Lanes with a line arriving from above into this node (may include `lane`).
    public let incoming: [Int]
    /// Lanes whose line passes straight through this row untouched.
    public let passing: [Int]
    /// Lanes that receive a line leaving this node downward (one per parent).
    public let outgoing: [Int]
    public let laneCount: Int
}

public enum GraphLayout {
    /// Assigns lanes for commits in topological (children-before-parents) order,
    /// as produced by `git log --date-order`.
    public static func layout(_ commits: [Commit]) -> [GraphRow] {
        var lanes: [String?] = []
        var rows: [GraphRow] = []
        rows.reserveCapacity(commits.count)

        func freeLane() -> Int {
            if let i = lanes.firstIndex(where: { $0 == nil }) { return i }
            lanes.append(nil)
            return lanes.count - 1
        }

        for c in commits {
            let before = lanes
            let incoming = before.indices.filter { before[$0] == c.id }
            let lane = incoming.first ?? freeLane()
            for i in incoming { lanes[i] = nil }

            var outgoing: [Int] = []
            for (n, p) in c.parents.enumerated() {
                if let existing = lanes.firstIndex(of: p) {
                    outgoing.append(existing)
                } else {
                    let l = (n == 0) ? lane : freeLane()
                    lanes[l] = p
                    outgoing.append(l)
                }
            }

            let passing = before.indices.filter { before[$0] != nil && before[$0] != c.id }
            while lanes.last == .some(nil) { lanes.removeLast() }
            let width = ([lane] + incoming + passing + outgoing).max()! + 1
            rows.append(GraphRow(commit: c, lane: lane, incoming: incoming,
                                 passing: passing, outgoing: outgoing, laneCount: width))
        }
        return rows
    }
}
