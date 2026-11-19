import Foundation

// MARK: Which PRs are likely to conflict with which

public struct SharedFile: Hashable, Sendable {
    public let path: String
    public let churnA: Int
    public let churnB: Int
    public let generated: Bool       // lockfiles and the like: they conflict on rebase, not in review
    public init(path: String, churnA: Int, churnB: Int, generated: Bool) { self.path = path; self.churnA = churnA; self.churnB = churnB; self.generated = generated }
    /// How much of the smaller change is at stake.
    public var weight: Int { min(churnA, churnB) }
}

public enum ConflictSeverity: Int, Sendable, Comparable {
    case low, medium, high
    public static func < (a: ConflictSeverity, b: ConflictSeverity) -> Bool { a.rawValue < b.rawValue }
    public var title: String { switch self { case .low: "Low"; case .medium: "Medium"; case .high: "High" } }
}

/// Two open pull requests that change some of the same files. This is a prediction from file lists, not a merge:
/// two PRs can touch one file in different places and merge cleanly. `ConflictCheck` runs the real merge.
public struct PRConflict: Identifiable, Hashable, Sendable {
    public var id: String { "\(a)-\(b)" }
    public let a: Int                   // the lower number
    public let b: Int
    public let files: [SharedFile]      // heaviest first
    public let severity: ConflictSeverity
    public init(a: Int, b: Int, files: [SharedFile], severity: ConflictSeverity) { self.a = a; self.b = b; self.files = files; self.severity = severity }
    public var realFiles: [SharedFile] { files.filter { !$0.generated } }
    public var weight: Int { realFiles.reduce(0) { $0 + $1.weight } }
    public func other(than n: Int) -> Int { n == a ? b : a }
    public func involves(_ n: Int) -> Bool { a == n || b == n }
}

public enum ConflictRadar {
    /// `files` maps a PR number to its changed files. PRs without a file list are skipped, never assumed clean.
    /// A PR and the PRs it is stacked on (directly or further down) overlap by design, so those pairs are left out.
    public static func compute(prs: [PullRequest], files: [Int: [PRFileStat]]) -> [PRConflict] {
        let known = prs.filter { files[$0.number] != nil }.sorted { $0.number < $1.number }
        let lineage = ancestors(of: prs)

        // path -> [(pr, churn)] so only PRs that share a file are ever compared.
        var byPath: [String: [(Int, Int)]] = [:]
        for pr in known {
            for f in files[pr.number] ?? [] { byPath[f.path, default: []].append((pr.number, f.additions + f.deletions)) }
        }
        var shared: [String: [SharedFile]] = [:]
        for (path, owners) in byPath where owners.count > 1 {
            let gen = GeneratedFiles.isGenerated(path)
            for i in 0..<owners.count {
                for j in (i + 1)..<owners.count {
                    let (x, y) = owners[i].0 < owners[j].0 ? (owners[i], owners[j]) : (owners[j], owners[i])
                    if lineage[x.0]?.contains(y.0) == true || lineage[y.0]?.contains(x.0) == true { continue }
                    shared["\(x.0)-\(y.0)", default: []].append(SharedFile(path: path, churnA: x.1, churnB: y.1, generated: gen))
                }
            }
        }
        return shared.compactMap { key, list -> PRConflict? in
            let parts = key.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 2 else { return nil }
            let sorted = list.sorted { ($0.generated ? 1 : 0, -$0.weight, $0.path) < ($1.generated ? 1 : 0, -$1.weight, $1.path) }
            return PRConflict(a: parts[0], b: parts[1], files: sorted, severity: severity(of: sorted))
        }.sorted { ($0.severity, $0.weight, $1.a) > ($1.severity, $1.weight, $0.a) }
    }

    static func severity(of files: [SharedFile]) -> ConflictSeverity {
        let real = files.filter { !$0.generated }
        guard !real.isEmpty else { return .low }                       // only lockfiles: annoying, not dangerous
        let weight = real.reduce(0) { $0 + $1.weight }
        let critical = real.contains { f in
            let r = RiskRanker.rank([(f.path, f.churnA, 0)]).first
            return r.map { [.migration, .security].contains($0.category) } ?? false
        }
        if critical || real.count >= 4 || weight >= 200 { return .high }
        if real.count >= 2 || weight >= 30 { return .medium }
        return .low
    }

    /// For each PR, the PRs it is stacked on, directly or not.
    static func ancestors(of prs: [PullRequest]) -> [Int: Set<Int>] {
        var byHead: [String: Int] = [:]
        for pr in prs.sorted(by: { $0.number < $1.number }) where byHead[pr.head] == nil { byHead[pr.head] = pr.number }
        var parent: [Int: Int] = [:]
        for pr in prs { if let p = byHead[pr.base], p != pr.number { parent[pr.number] = p } }
        var out: [Int: Set<Int>] = [:]
        for pr in prs {
            var seen = Set<Int>(); var cur = pr.number
            while let p = parent[cur], seen.insert(p).inserted { cur = p }
            out[pr.number] = seen
        }
        return out
    }
}

// MARK: Layout for the canvas

public struct Vec2: Hashable, Sendable { public var x: Double; public var y: Double; public init(_ x: Double, _ y: Double) { self.x = x; self.y = y } }

public struct GraphEdge: Hashable, Sendable {
    public enum Kind: Sendable { case stack, conflict }
    public let a: Int
    public let b: Int
    public let kind: Kind
    public let strength: Double       // 0...1
    public init(a: Int, b: Int, kind: Kind, strength: Double) { self.a = a; self.b = b; self.kind = kind; self.strength = strength }
}

/// Places nodes with a small force simulation: every pair repels, every edge pulls (stack edges harder), and a weak pull to the
/// middle keeps components together. It is deterministic (no randomness), so the same PRs always land in the same places.
public enum ConflictLayout {
    public static func layout(nodes: [Int], edges: [GraphEdge], iterations: Int = 320) -> [Int: Vec2] {
        let ids = nodes.sorted()
        let n = ids.count
        guard n > 0 else { return [:] }
        if n == 1 { return [ids[0]: Vec2(0.5, 0.5)] }
        let index = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
        // Start on a spiral so no two nodes begin on top of each other.
        var pos = ids.enumerated().map { i, _ -> Vec2 in
            let a = Double(i) * 2.39996, r = 0.08 + 0.4 * (Double(i) / Double(n)).squareRoot()
            return Vec2(0.5 + r * cos(a), 0.5 + r * sin(a))
        }
        let k = (1.0 / Double(n)).squareRoot() * 0.9                        // ideal distance
        var temp = 0.12
        for _ in 0..<iterations {
            var disp = [Vec2](repeating: Vec2(0, 0), count: n)
            for i in 0..<n {
                for j in (i + 1)..<n {
                    var dx = pos[i].x - pos[j].x, dy = pos[i].y - pos[j].y
                    var d = (dx * dx + dy * dy).squareRoot()
                    if d < 1e-4 { dx = 1e-3 * Double(i - j); dy = 1e-3; d = 1e-3 }
                    let f = (k * k) / d
                    disp[i].x += dx / d * f; disp[i].y += dy / d * f
                    disp[j].x -= dx / d * f; disp[j].y -= dy / d * f
                }
            }
            for e in edges {
                guard let i = index[e.a], let j = index[e.b] else { continue }
                let dx = pos[i].x - pos[j].x, dy = pos[i].y - pos[j].y
                let d = max((dx * dx + dy * dy).squareRoot(), 1e-4)
                let pull = e.kind == .stack ? 2.2 : (0.6 + 1.6 * e.strength)
                let f = (d * d) / k * pull
                disp[i].x -= dx / d * f; disp[i].y -= dy / d * f
                disp[j].x += dx / d * f; disp[j].y += dy / d * f
            }
            for i in 0..<n {
                disp[i].x += (0.5 - pos[i].x) * 0.35 * k; disp[i].y += (0.5 - pos[i].y) * 0.35 * k
                let d = max((disp[i].x * disp[i].x + disp[i].y * disp[i].y).squareRoot(), 1e-9)
                let step = min(d, temp)
                pos[i].x += disp[i].x / d * step; pos[i].y += disp[i].y / d * step
            }
            temp = max(temp * 0.985, 0.002)
        }
        // Scale into the unit square, keeping the aspect ratio.
        let xs = pos.map(\.x), ys = pos.map(\.y)
        let minX = xs.min()!, maxX = xs.max()!, minY = ys.min()!, maxY = ys.max()!
        let span = max(maxX - minX, maxY - minY, 1e-6)
        let offX = (1 - (maxX - minX) / span) / 2, offY = (1 - (maxY - minY) / span) / 2
        var out: [Int: Vec2] = [:]
        for (id, i) in index { out[id] = Vec2((pos[i].x - minX) / span + offX, (pos[i].y - minY) / span + offY) }
        return out
    }
}

// MARK: The real merge

public struct ConflictCheck: Sendable, Equatable {
    public enum Outcome: Sendable, Equatable { case clean, conflicts([String]), couldNotCheck(String) }
    public let outcome: Outcome
    public let checkedAt: Date
    public init(outcome: Outcome, checkedAt: Date = .now) { self.outcome = outcome; self.checkedAt = checkedAt }
}

extension GitRepository {
    /// Merges two refs in memory with `git merge-tree` (nothing is checked out or changed) and reports the conflicted paths.
    public func mergeConflicts(_ a: String, _ b: String) async -> ConflictCheck.Outcome {
        // Exit 0 is a clean merge and exit 1 is a conflict (the paths are on stdout), so the output is needed either way.
        let out = await Shell.capture("git", ["merge-tree", "--write-tree", "--name-only", "--no-messages", a, b], cwd: url, timeout: 60)
        if out.timedOut { return .couldNotCheck("git took too long") }
        switch out.status {
        case 0: return .clean
        case 1:
            // A real conflict starts with the result tree's id; a bad ref also exits 1, with its complaint on stderr.
            let first = out.stdout.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
            let isTreeID = first.count >= 40 && first.allSatisfy(\.isHexDigit)
            return isTreeID ? .conflicts(Self.parseConflictedPaths(out.stdout))
                            : .couldNotCheck(String((out.stderr.isEmpty ? out.stdout : out.stderr).trimmingCharacters(in: .whitespacesAndNewlines).prefix(160)))
        default: return .couldNotCheck(String(out.stderr.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160)))
        }
    }

    /// `--name-only` prints the result tree id, then one conflicted path per line, then a blank line and messages.
    static func parseConflictedPaths(_ text: String) -> [String] {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if !lines.isEmpty { lines.removeFirst() }               // the tree id
        var paths: [String] = []
        for l in lines { if l.isEmpty { break }; paths.append(l) }
        return Array(NSOrderedSet(array: paths)) as? [String] ?? paths
    }

    /// A ref for a PR's head: the remote-tracking branch when there is one, otherwise the PR ref fetched into `refs/better-git/pr/N`.
    public func ensurePRRef(number: Int, head: String) async -> String? {
        if (try? await git(["rev-parse", "--verify", "--quiet", "refs/remotes/origin/\(head)"])) != nil { return "refs/remotes/origin/\(head)" }
        let local = "refs/better-git/pr/\(number)"
        if (try? await git(["fetch", "--quiet", "origin", "+pull/\(number)/head:\(local)"])) != nil { return local }
        return nil
    }
}
