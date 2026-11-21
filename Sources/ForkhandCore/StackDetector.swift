import Foundation

public enum StackDetector {
    /// Groups PRs into stacks. PR B is stacked on A when B's base branch equals A's
    /// head branch. A stack is rooted at a PR whose base is not the head of any other
    /// PR in the set (typically the trunk). Standalone PRs become single-entry stacks.
    /// Branching stacks (two PRs on one parent) are kept in one stack, depth-first.
    public static func stacks(from prs: [PullRequest]) -> [PRStack] {
        // head branch -> PR. If several PRs share a head, prefer the lowest number.
        var byHead: [String: PullRequest] = [:]
        for pr in prs.sorted(by: { $0.number < $1.number }) where byHead[pr.head] == nil {
            byHead[pr.head] = pr
        }
        func parent(of pr: PullRequest) -> PullRequest? {
            guard let p = byHead[pr.base], p.number != pr.number else { return nil }
            return p
        }
        var children: [Int: [PullRequest]] = [:]
        var roots: [PullRequest] = []
        for pr in prs {
            if let p = parent(of: pr) { children[p.number, default: []].append(pr) } else { roots.append(pr) }
        }

        var visited = Set<Int>()
        func walk(_ pr: PullRequest, depth: Int, into out: inout [StackEntry]) {
            guard visited.insert(pr.number).inserted else { return } // cycle guard
            out.append(StackEntry(pr: pr, depth: depth))
            for c in (children[pr.number] ?? []).sorted(by: { $0.number < $1.number }) {
                walk(c, depth: depth + 1, into: &out)
            }
        }

        var result: [PRStack] = []
        for r in roots.sorted(by: { $0.number < $1.number }) {
            var entries: [StackEntry] = []
            walk(r, depth: 0, into: &entries)
            result.append(PRStack(entries: entries))
        }
        // PRs only reachable through a cycle never become roots; surface them standalone.
        for pr in prs.sorted(by: { $0.number < $1.number }) where !visited.contains(pr.number) {
            var entries: [StackEntry] = []
            walk(pr, depth: 0, into: &entries)
            if !entries.isEmpty { result.append(PRStack(entries: entries)) }
        }
        // Stacked ones first, then biggest, then most recent root.
        return result.sorted {
            if $0.isStacked != $1.isStacked { return $0.isStacked }
            if $0.entries.count != $1.entries.count { return $0.entries.count > $1.entries.count }
            return $0.root.number > $1.root.number
        }
    }
}
