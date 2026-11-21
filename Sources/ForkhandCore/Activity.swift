import Foundation

// MARK: Raw per-commit stats

public struct CommitStat: Sendable, Hashable {
    public let hash: String
    public let name: String
    public let email: String
    public let date: Date
    /// Lines across every file in the commit.
    public let additions: Int, deletions: Int, files: Int
    /// The same, excluding lockfiles and generated files.
    public let keptAdditions: Int, keptDeletions: Int, keptFiles: Int
    /// First line of the message. Only filled when the log format asks for it (the pull preview does).
    public let subject: String
    public let attribution: Attribution

    public init(hash: String, name: String, email: String, date: Date,
                additions: Int, deletions: Int, files: Int,
                keptAdditions: Int, keptDeletions: Int, keptFiles: Int, subject: String = "",
                attribution: Attribution = .human) {
        self.subject = subject; self.attribution = attribution
        self.hash = hash; self.name = name; self.email = email; self.date = date
        self.additions = additions; self.deletions = deletions; self.files = files
        self.keptAdditions = keptAdditions; self.keptDeletions = keptDeletions; self.keptFiles = keptFiles
    }
}

public enum GeneratedFiles {
    static let lockNames: Set<String> = [
        "package-lock.json", "yarn.lock", "pnpm-lock.yaml", "npm-shrinkwrap.json", "cargo.lock", "go.sum",
        "gemfile.lock", "poetry.lock", "pipfile.lock", "podfile.lock", "composer.lock", "uv.lock",
        "bun.lockb", "flake.lock", "mix.lock", "packages.lock.json",
    ]

    /// Lockfiles, minified/compiled output, snapshots, protobuf output, and vendored or build directories.
    public static func isGenerated(_ path: String) -> Bool {
        let comps = path.lowercased().split(separator: "/").map(String.init)
        guard let name = comps.last else { return false }
        if lockNames.contains(name) || name.hasSuffix(".lock") { return true }
        if name.hasSuffix(".min.js") || name.hasSuffix(".min.css") || name.hasSuffix(".map") || name.hasSuffix(".snap") { return true }
        if name.hasSuffix(".pb.go") || name.hasSuffix("_pb2.py") || name.contains(".generated.") || name.hasSuffix("_generated.go") { return true }
        let dirs = Set(comps.dropLast())
        return !dirs.isDisjoint(with: ["node_modules", "vendor", "dist", ".next", "__snapshots__"])
    }
}

public enum ActivityParser {
    /// `%x1d` ends the header so a multi-line body can't be mistaken for numstat lines.
    public static let logFormat = "%x1e%H%x1f%aN%x1f%aE%x1f%at%x1f%s%x1f%b%x1d"

    /// Parses `git log --numstat --format=<logFormat>` (older 4/5-field headers without a body still parse).
    public static func parse(_ output: String) -> [CommitStat] {
        var result: [CommitStat] = []
        for record in output.split(separator: "\u{1e}", omittingEmptySubsequences: true) {
            let headerText: Substring, statsText: Substring
            if let end = record.firstIndex(of: "\u{1d}") {
                headerText = record[..<end]; statsText = record[record.index(after: end)...]
            } else {
                let lines = record.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true)
                guard let first = lines.first else { continue }
                headerText = first; statsText = lines.count > 1 ? lines[1] : ""
            }
            let f = headerText.split(separator: "\u{1f}", maxSplits: 5, omittingEmptySubsequences: false)
            guard f.count >= 4, let ts = TimeInterval(f[3].trimmingCharacters(in: .whitespacesAndNewlines)) else { continue }
            let hash = f[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let body = f.count == 6 ? String(f[5]) : ""

            var add = 0, del = 0, files = 0, kAdd = 0, kDel = 0, kFiles = 0
            for line in statsText.split(separator: "\n", omittingEmptySubsequences: true) {
                let p = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
                guard p.count == 3, let a = Int(p[0]), let d = Int(p[1]) else { continue }   // "-" = binary file
                add += a; del += d; files += 1
                if !GeneratedFiles.isGenerated(normalizedPath(String(p[2]))) { kAdd += a; kDel += d; kFiles += 1 }
            }
            let name = String(f[1]), email = String(f[2])
            result.append(CommitStat(hash: hash, name: name, email: email,
                                     date: Date(timeIntervalSince1970: ts),
                                     additions: add, deletions: del, files: files,
                                     keptAdditions: kAdd, keptDeletions: kDel, keptFiles: kFiles,
                                     subject: f.count >= 5 ? String(f[4]) : "",
                                     attribution: AgentDetector.attribution(name: name, email: email, body: body)))
        }
        return result
    }

    /// Resolves numstat rename syntax: `src/{old => new}/f.ts` and `old.ts => new.ts` both become the new path.
    static func normalizedPath(_ p: String) -> String {
        guard p.contains(" => ") else { return p }
        if let open = p.firstIndex(of: "{"), let close = p.firstIndex(of: "}"), open < close {
            let inner = p[p.index(after: open)..<close]
            let new = inner.components(separatedBy: " => ").last ?? ""
            let joined = String(p[..<open]) + new + String(p[p.index(after: close)...])
            return joined.replacingOccurrences(of: "//", with: "/")
        }
        return p.components(separatedBy: " => ").last ?? p
    }
}

extension GitRepository {
    /// Non-merge commits since `since` (all branches, or just the current one).
    public func activity(since: Date?, allBranches: Bool, maxCount: Int = 30_000) async throws -> [CommitStat] {
        var args = ["log", "--no-merges", "--use-mailmap", "--numstat", "-n", String(maxCount),
                    "--format=" + ActivityParser.logFormat]
        if allBranches { args.insert("--all", at: 1) }
        if let since {
            // Pad a day so author-date filtering in the analyzer (not git's committer-date filter) decides.
            let padded = since.addingTimeInterval(-86_400)
            args.append("--since=" + ISO8601DateFormatter().string(from: padded))
        }
        return ActivityParser.parse(try await git(args))
    }
}

// MARK: Aggregation

public struct DayStat: Sendable, Hashable {
    public var commits = 0, additions = 0, deletions = 0
    public init(commits: Int = 0, additions: Int = 0, deletions: Int = 0) {
        self.commits = commits; self.additions = additions; self.deletions = deletions
    }
}

public struct Bucket: Identifiable, Sendable, Hashable {
    public var id: Date { start }
    public let start: Date
    public var commits = 0, additions = 0, deletions = 0
}

public struct Contributor: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let email: String
    public let commits: Int
    public let additions: Int
    public let deletions: Int
    public let files: Int
    public let activeDays: Int
    public let first: Date
    public let last: Date
    public let daily: [Date: DayStat]
    /// Commits that had an agent involved (co-authored or authored by one).
    public let agentCommits: Int
    /// 0–100 blend of commits, lines changed (log-scaled) and consistency, relative to the busiest contributor.
    public let score: Double

    public var agentShare: Double { commits == 0 ? 0 : Double(agentCommits) / Double(commits) }
    public var net: Int { additions - deletions }
    public var churn: Int { additions + deletions }
    public var linesPerCommit: Double { commits == 0 ? 0 : Double(churn) / Double(commits) }
    public var commitsPerActiveDay: Double { activeDays == 0 ? 0 : Double(commits) / Double(activeDays) }
    public var linesPerActiveDay: Double { activeDays == 0 ? 0 : Double(churn) / Double(activeDays) }
}

public struct ModelCount: Sendable, Hashable {
    public let model: String
    public let commits: Int
}

public enum ActivityFilter: String, Sendable, CaseIterable {
    case all, humans, agents, bots

    public func matches(_ a: Attribution) -> Bool {
        switch self {
        case .all: true
        case .humans: a.role == .human
        case .agents: a.isAgentInvolved
        case .bots: a.role == .bot
        }
    }
}

public struct ActivitySummary: Sendable {
    public let start: Date
    public let end: Date
    public let contributors: [Contributor]      // best score first
    public let totalCommits: Int
    public let totalAdditions: Int
    public let totalDeletions: Int
    public let totalFiles: Int
    public let buckets: [Bucket]
    public let unit: Calendar.Component         // .day or .weekOfYear
    /// Commits by who wrote them, over the whole period and ignoring the filter, so the share stays visible while filtered.
    public let roleCounts: [Attribution.Role: Int]
    /// Agent models named in co-author trailers, most used first (also ignoring the filter).
    public let models: [ModelCount]
    let calendar: Calendar

    public var allCommits: Int { roleCounts.values.reduce(0, +) }
    public var agentInvolvedCommits: Int { (roleCounts[.assisted] ?? 0) + (roleCounts[.agent] ?? 0) }
    public var agentShare: Double { allCommits == 0 ? 0 : Double(agentInvolvedCommits) / Double(allCommits) }

    /// The contributor's activity folded into the team's bucket grid (zero-filled), for sparklines and charts.
    public func series(for c: Contributor) -> [Bucket] {
        var out = buckets.map { Bucket(start: $0.start) }
        let index = Dictionary(uniqueKeysWithValues: out.enumerated().map { ($1.start, $0) })
        for (day, s) in c.daily {
            let key = ActivityAnalyzer.bucketStart(day, unit: unit, calendar: calendar)
            if let i = index[key] {
                out[i].commits += s.commits; out[i].additions += s.additions; out[i].deletions += s.deletions
            }
        }
        return out
    }

    /// Commits per weekday, Monday first.
    public func weekdayCommits(for c: Contributor) -> [Int] {
        var counts = [Int](repeating: 0, count: 7)
        for (day, s) in c.daily {
            let wd = calendar.component(.weekday, from: day)         // 1 = Sunday
            counts[(wd + 5) % 7] += s.commits
        }
        return counts
    }
}

/// Union-find over names and emails.
struct IdentityResolver {
    private var parent: [String: String] = [:]

    private func nameKey(_ name: String) -> String? { name.isEmpty ? nil : "n:" + name.lowercased() }
    /// Shared or placeholder addresses ("git@…", "dev@…", "x@x") stand for many people or none, so they never
    /// link identities. Only an address that looks personal does.
    static let genericLocalParts: Set<String> = ["git", "dev", "team", "info", "admin", "root", "ci", "bot", "hello", "support",
                                                 "unknown", "none", "user", "me", "noreply", "no-reply", "nobody", "test"]
    private func emailKey(_ email: String) -> String? {
        let e = email.lowercased()
        guard let at = e.firstIndex(of: "@") else { return nil }
        let local = String(e[..<at]), domain = String(e[e.index(after: at)...])
        guard domain.contains("."), !e.contains("noreply"), !Self.genericLocalParts.contains(local),
              domain != "localhost" else { return nil }
        return "e:" + e
    }

    private mutating func find(_ k: String) -> String {
        var root = k
        while let p = parent[root], p != root { root = p }
        var cur = k
        while let p = parent[cur], p != root { parent[cur] = root; cur = p }      // path compression
        return root
    }
    private mutating func union(_ a: String, _ b: String) {
        parent[a] = parent[a] ?? a; parent[b] = parent[b] ?? b
        let (ra, rb) = (find(a), find(b))
        // Names make better ids than emails, so a name key always wins; ties go to the smaller key.
        func rank(_ k: String) -> (Int, String) { (k.hasPrefix("n:") ? 0 : 1, k) }
        if ra != rb { if rank(ra) < rank(rb) { parent[rb] = ra } else { parent[ra] = rb } }
    }

    mutating func link(name: String, email: String) {
        let n = nameKey(name), e = emailKey(email)
        if let n { parent[n] = parent[n] ?? n }
        if let e { parent[e] = parent[e] ?? e }
        if let n, let e { union(n, e) }
    }

    /// The person's id: their lowest-sorting name (without the prefix), falling back to the email.
    mutating func id(name: String, email: String) -> String {
        guard let k = nameKey(name) ?? emailKey(email) else { return "unknown" }
        let root = find(k)
        return String(root.dropFirst(2))
    }
}

public enum ActivityAnalyzer {
    public static func bucketStart(_ date: Date, unit: Calendar.Component, calendar: Calendar) -> Date {
        unit == .day ? calendar.startOfDay(for: date)
                     : (calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? calendar.startOfDay(for: date))
    }

    public static func summarize(_ commits: [CommitStat], since: Date?, until: Date = .now,
                                 ignoreGenerated: Bool = true, filter: ActivityFilter = .all,
                                 calendar: Calendar = .current) -> ActivitySummary {
        let upper = until.addingTimeInterval(86_400)
        var inRange = commits.filter { $0.date <= upper }
        let start = calendar.startOfDay(for: since ?? inRange.map(\.date).min() ?? until)
        inRange = inRange.filter { $0.date >= start }

        // Counted before filtering, so "84% agent-assisted" stays true while you look at one slice.
        var roleCounts: [Attribution.Role: Int] = [:]
        var modelTally: [String: Int] = [:]
        for c in inRange {
            roleCounts[c.attribution.role, default: 0] += 1
            if c.attribution.isAgentInvolved, let m = c.attribution.model { modelTally[m, default: 0] += 1 }
        }
        let models = modelTally.map { ModelCount(model: $0.key, commits: $0.value) }
            .sorted { ($0.commits, $1.model) > ($1.commits, $0.model) }
        inRange = inRange.filter { filter.matches($0.attribution) }

        struct Acc {
            var names: [String: Int] = [:], emails: [String: Int] = [:]
            var commits = 0, add = 0, del = 0, files = 0, agent = 0
            var daily: [Date: DayStat] = [:]
            var first = Date.distantFuture, last = Date.distantPast
        }
        // One person shows up as several identities ("Kevin Jasieniecki" and "kevin-jasieniecki-architect", or one
        // name with two emails). Identities that share a name or a real email are the same person.
        var resolver = IdentityResolver()
        for c in inRange { resolver.link(name: c.name, email: c.email) }

        var accs: [String: Acc] = [:]
        for c in inRange {
            let key = resolver.id(name: c.name, email: c.email)
            let add = ignoreGenerated ? c.keptAdditions : c.additions
            let del = ignoreGenerated ? c.keptDeletions : c.deletions
            let files = ignoreGenerated ? c.keptFiles : c.files
            var a = accs[key, default: Acc()]
            a.names[c.name, default: 0] += 1
            a.emails[c.email, default: 0] += 1
            a.commits += 1; a.add += add; a.del += del; a.files += files
            if c.attribution.isAgentInvolved { a.agent += 1 }
            a.first = min(a.first, c.date); a.last = max(a.last, c.date)
            let day = calendar.startOfDay(for: c.date)
            var d = a.daily[day, default: DayStat()]
            d.commits += 1; d.additions += add; d.deletions += del
            a.daily[day] = d
            accs[key] = a
        }

        let maxCommits = Double(accs.values.map(\.commits).max() ?? 1)
        let maxLines = Double(accs.values.map { $0.add + $0.del }.max() ?? 1)
        let maxActive = Double(accs.values.map { $0.daily.count }.max() ?? 1)
        func score(_ a: Acc) -> Double {
            let c = Double(a.commits) / max(maxCommits, 1)
            let l = log1p(Double(a.add + a.del)) / max(log1p(maxLines), 0.0001)
            let d = Double(a.daily.count) / max(maxActive, 1)
            return 100 * (0.4 * c + 0.4 * l + 0.2 * d)
        }

        let contributors: [Contributor] = accs.map { key, a in
            Contributor(id: key,
                        name: a.names.max { $0.value < $1.value }?.key ?? key,
                        email: a.emails.max { $0.value < $1.value }?.key ?? "",
                        commits: a.commits, additions: a.add, deletions: a.del, files: a.files,
                        activeDays: a.daily.count, first: a.first, last: a.last, daily: a.daily,
                        agentCommits: a.agent, score: score(a))
        }
        .sorted { ($0.score, $0.commits, $1.id) > ($1.score, $1.commits, $0.id) }

        // Team time series, zero-filled so charts show quiet days.
        let spanDays = calendar.dateComponents([.day], from: start, to: until).day ?? 0
        let unit: Calendar.Component = spanDays <= 45 ? .day : .weekOfYear
        var buckets: [Bucket] = []
        var cursor = bucketStart(start, unit: unit, calendar: calendar)
        while cursor <= until {
            buckets.append(Bucket(start: cursor))
            guard let next = calendar.date(byAdding: unit, value: 1, to: cursor) else { break }
            cursor = next
        }
        let index = Dictionary(uniqueKeysWithValues: buckets.enumerated().map { ($1.start, $0) })
        for c in contributors {
            for (day, s) in c.daily {
                if let i = index[bucketStart(day, unit: unit, calendar: calendar)] {
                    buckets[i].commits += s.commits; buckets[i].additions += s.additions; buckets[i].deletions += s.deletions
                }
            }
        }

        return ActivitySummary(
            start: start, end: until, contributors: contributors,
            totalCommits: contributors.reduce(0) { $0 + $1.commits },
            totalAdditions: contributors.reduce(0) { $0 + $1.additions },
            totalDeletions: contributors.reduce(0) { $0 + $1.deletions },
            totalFiles: contributors.reduce(0) { $0 + $1.files },
            buckets: buckets, unit: unit, roleCounts: roleCounts, models: models, calendar: calendar)
    }
}
