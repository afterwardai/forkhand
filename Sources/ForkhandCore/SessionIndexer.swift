import Foundation

public enum SessionIndexer {
    /// Where Claude Code keeps transcripts: one folder per working directory.
    public static var defaultRoot: URL { URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/projects") }

    /// How Claude Code names the folder for a working directory: every character that isn't a letter or digit becomes `-`.
    public static func encode(_ path: String) -> String { String(path.map { $0.isLetter || $0.isNumber ? $0 : "-" }) }

    /// Transcript folders for a repository: its own, every folder that starts with it (which covers `.claude/worktrees/*`),
    /// and the exact folders of any other worktree paths.
    public static func transcriptDirs(forRepoRoot root: String, extraPaths: [String] = [], in base: URL = defaultRoot) -> [URL] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: base.path) else { return [] }
        let rootKey = encode(root)
        let extra = Set(extraPaths.map(encode))
        return names.filter { $0 == rootKey || $0.hasPrefix(rootKey + "-") || extra.contains($0) }
            .sorted().map { base.appendingPathComponent($0, isDirectory: true) }
    }

    public struct CacheEntry: Codable, Sendable {
        public var size: Int64
        public var modified: Double
        public var session: AgentSession
    }

    public struct Result: Sendable {
        public var sessions: [AgentSession]
        public var cache: [String: CacheEntry]
        public var scanned = 0          // read from disk (new or changed)
        public var resumed = 0          // changed files continued from their saved offset
        public var reused = 0           // unchanged, served from the cache
    }

    /// Reads every transcript, in parallel, skipping the ones that haven't changed since `cache` was written.
    public static func refreshBlocking(dirs: [URL], cache: [String: CacheEntry], progress: (@Sendable (Int, Int) -> Void)? = nil) -> Result {
        let fm = FileManager.default
        var files: [(url: URL, size: Int64, modified: Double)] = []
        for d in dirs {
            for name in (try? fm.contentsOfDirectory(atPath: d.path)) ?? [] where name.hasSuffix(".jsonl") {
                let url = d.appendingPathComponent(name)
                let attrs = try? fm.attributesOfItem(atPath: url.path)
                let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                guard size > 0 else { continue }
                files.append((url, size, ((attrs?[.modificationDate] as? Date) ?? .distantPast).timeIntervalSince1970))
            }
        }

        let lock = NSLock()
        var out = Result(sessions: [], cache: [:])
        var done = 0
        DispatchQueue.concurrentPerform(iterations: files.count) { i in
            let f = files[i]
            var entry: CacheEntry?
            var kind = 0                                   // 0 scanned, 1 resumed, 2 reused
            if let c = cache[f.url.path], c.size == f.size, c.modified == f.modified {
                entry = c; kind = 2
            } else {
                let previous = cache[f.url.path].flatMap { $0.size <= f.size ? $0.session : nil }
                if let s = try? SessionScanner.scan(url: f.url, continuing: previous) {
                    entry = CacheEntry(size: f.size, modified: f.modified, session: s)
                    kind = previous != nil ? 1 : 0
                }
            }
            lock.lock()
            if let entry { out.sessions.append(entry.session); out.cache[f.url.path] = entry }
            switch kind { case 0: out.scanned += 1; case 1: out.resumed += 1; default: out.reused += 1 }
            done += 1
            let d = done
            lock.unlock()
            progress?(d, files.count)
        }
        out.sessions.sort { $0.end > $1.end }
        return out
    }

    public static func refresh(dirs: [URL], cache: [String: CacheEntry], progress: (@Sendable (Int, Int) -> Void)? = nil) async -> Result {
        await Task.detached(priority: .utility) { refreshBlocking(dirs: dirs, cache: cache, progress: progress) }.value
    }

    // MARK: cache file

    public static func loadCache(from url: URL) -> [String: CacheEntry] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: CacheEntry].self, from: data)) ?? [:]
    }

    public static func saveCache(_ cache: [String: CacheEntry], to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(cache) { try? data.write(to: url, options: .atomic) }
    }
}
