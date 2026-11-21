import Foundation

public struct FileDiff: Identifiable, Hashable, Sendable {
    public enum Status: Hashable, Sendable { case modified, added, deleted, renamed }

    public let path: String
    public let additions: Int
    public let deletions: Int
    public let text: String
    public let status: Status
    public let isBinary: Bool

    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }
    public var directory: String { (path as NSString).deletingLastPathComponent }
    public var hunks: [DiffHunk] { DiffParser.hunks(text) }

    public init(path: String, additions: Int, deletions: Int, text: String,
                status: Status = .modified, isBinary: Bool = false) {
        self.path = path; self.additions = additions; self.deletions = deletions
        self.text = text; self.status = status; self.isBinary = isBinary
    }
}

public struct DiffLine: Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case context, add, delete, noNewline }
    public let kind: Kind
    public let oldNumber: Int?
    public let newNumber: Int?
    public let text: String

    public init(kind: Kind, oldNumber: Int?, newNumber: Int?, text: String) {
        self.kind = kind; self.oldNumber = oldNumber; self.newNumber = newNumber; self.text = text
    }
}

public struct DiffHunk: Hashable, Sendable {
    public let header: String        // "@@ -189,7 +189,6 @@ mod tests {"
    public let context: String       // text after the second @@ (usually the enclosing function)
    public let lines: [DiffLine]

    public init(header: String, context: String, lines: [DiffLine]) {
        self.header = header; self.context = context; self.lines = lines
    }
}

public enum DiffParser {
    /// Splits a unified `git show`/`git diff` patch into per-file chunks.
    public static func parse(_ patch: String) -> [FileDiff] {
        var out: [FileDiff] = []
        var path: String?
        var lines: [Substring] = []
        var add = 0, del = 0, inHunk = false
        var status = FileDiff.Status.modified, binary = false

        func flush() {
            if let path {
                out.append(FileDiff(path: path, additions: add, deletions: del,
                                    text: lines.joined(separator: "\n"), status: status, isBinary: binary))
            }
            lines = []; add = 0; del = 0; inHunk = false; status = .modified; binary = false
        }
        for line in patch.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("diff --git ") {
                flush()
                let rest = String(line.dropFirst("diff --git ".count))
                if let r = rest.range(of: " b/", options: .backwards) { path = String(rest[r.upperBound...]) }
                else { path = rest }
            }
            if line.hasPrefix("@@") { inHunk = true }
            else if inHunk {
                if line.hasPrefix("+") { add += 1 } else if line.hasPrefix("-") { del += 1 }
            } else {
                if line.hasPrefix("new file mode") { status = .added }
                else if line.hasPrefix("deleted file mode") { status = .deleted }
                else if line.hasPrefix("rename from ") || line.hasPrefix("rename to ") { status = .renamed }
                else if line.hasPrefix("Binary files") || line.hasPrefix("GIT binary patch") { binary = true }
            }
            lines.append(line)
        }
        flush()
        return out
    }

    /// Parses one file's patch text into hunks with old/new line numbers.
    /// File header lines (diff --git, index, ---, +++) before the first hunk are skipped.
    public static func hunks(_ text: String) -> [DiffHunk] {
        var out: [DiffHunk] = []
        var header: String?, context = "", lines: [DiffLine] = []
        var oldNo = 0, newNo = 0

        func flush() {
            if let header { out.append(DiffHunk(header: header, context: context, lines: lines)) }
            header = nil; lines = []
        }
        var raw = text.split(separator: "\n", omittingEmptySubsequences: false)
        if raw.last?.isEmpty == true { raw.removeLast() }       // the patch's trailing newline is not a line

        for line in raw {
            if line.hasPrefix("@@") {
                flush()
                let (o, n, ctx) = parseHunkHeader(line)
                header = String(line); context = ctx; oldNo = o; newNo = n
                continue
            }
            guard header != nil else { continue }
            switch line.first {
            case "+": lines.append(DiffLine(kind: .add, oldNumber: nil, newNumber: newNo, text: String(line.dropFirst()))); newNo += 1
            case "-": lines.append(DiffLine(kind: .delete, oldNumber: oldNo, newNumber: nil, text: String(line.dropFirst()))); oldNo += 1
            case "\\": lines.append(DiffLine(kind: .noNewline, oldNumber: nil, newNumber: nil, text: "No newline at end of file"))
            default:
                let body = line.isEmpty ? "" : String(line.dropFirst())     // " " prefix (or a stripped blank line)
                lines.append(DiffLine(kind: .context, oldNumber: oldNo, newNumber: newNo, text: body)); oldNo += 1; newNo += 1
            }
        }
        flush()
        return out
    }

    /// `@@ -a[,b] +c[,d] @@ context` → (a, c, context)
    static func parseHunkHeader(_ line: Substring) -> (Int, Int, String) {
        func number(after marker: Character, in s: Substring) -> Int {
            guard let i = s.firstIndex(of: marker) else { return 1 }
            return Int(s[s.index(after: i)...].prefix { $0.isNumber }) ?? 1
        }
        let body = line.dropFirst(2)
        var ctx = ""
        if let end = body.range(of: "@@") { ctx = body[end.upperBound...].trimmingCharacters(in: .whitespaces) }
        let ranges = body.prefix { $0 != "@" || false }      // up to the closing @@
        let (minus, plus) = (ranges.split(separator: " ").first { $0.hasPrefix("-") }, ranges.split(separator: " ").first { $0.hasPrefix("+") })
        let a = minus.map { number(after: "-", in: $0) } ?? 1
        let c = plus.map { number(after: "+", in: $0) } ?? 1
        return (a, c, ctx)
    }

    /// A diff for a file git doesn't track yet (git diff prints nothing for untracked files): every line is an addition.
    public static func addition(path: String, contents: String) -> FileDiff {
        var rows = contents.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if rows.last?.isEmpty == true { rows.removeLast() }
        let head = "diff --git a/\(path) b/\(path)\nnew file mode 100644\n--- /dev/null\n+++ b/\(path)\n"
        let hunk = rows.isEmpty ? "" : "@@ -0,0 +1,\(rows.count) @@\n" + rows.map { "+" + $0 }.joined(separator: "\n")
        return FileDiff(path: path, additions: rows.count, deletions: 0, text: head + hunk, status: .added)
    }
}

public enum IntralineDiff {
    /// For each line, the character ranges that actually changed (possibly several). A run of deleted lines is paired
    /// index-by-index with the run of added lines right after it, and the pair is diffed word by word. Empty for
    /// unpaired lines, and for pairs that share too little for highlighting to help.
    public static func annotate(_ lines: [DiffLine]) -> [[Range<Int>]] {
        var result = [[Range<Int>]](repeating: [], count: lines.count)
        var i = 0
        while i < lines.count {
            guard lines[i].kind == .delete else { i += 1; continue }
            var d = i
            while d < lines.count, lines[d].kind == .delete { d += 1 }
            var a = d
            while a < lines.count, lines[a].kind == .add { a += 1 }
            for k in 0..<min(d - i, a - d) {
                let (o, n) = changed(lines[i + k].text, lines[d + k].text)
                result[i + k] = o; result[d + k] = n
            }
            i = a
        }
        return result
    }

    /// Splits into words, whitespace runs and single punctuation characters, with character offsets.
    static func tokens(_ s: String) -> [(text: String, range: Range<Int>)] {
        let c = Array(s)
        var out: [(String, Range<Int>)] = []
        var i = 0
        while i < c.count {
            var e = i + 1
            if c[i].isLetter || c[i].isNumber || c[i] == "_" {
                while e < c.count, c[e].isLetter || c[e].isNumber || c[e] == "_" { e += 1 }
            } else if c[i] == " " || c[i] == "\t" {
                while e < c.count, c[e] == " " || c[e] == "\t" { e += 1 }
            }
            out.append((String(c[i..<e]), i..<e)); i = e
        }
        return out
    }

    static func changed(_ old: String, _ new: String) -> ([Range<Int>], [Range<Int>]) {
        let a = tokens(old), b = tokens(new)
        guard a.count <= 160, b.count <= 160, !a.isEmpty, !b.isEmpty else { return ([], []) }

        // Longest common subsequence of tokens.
        var dp = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                dp[i][j] = a[i].text == b[j].text ? dp[i + 1][j + 1] + 1 : max(dp[i + 1][j], dp[i][j + 1])
            }
        }
        var keepA = Set<Int>(), keepB = Set<Int>()
        var i = 0, j = 0
        while i < a.count, j < b.count {
            if a[i].text == b[j].text { keepA.insert(i); keepB.insert(j); i += 1; j += 1 }
            else if dp[i + 1][j] >= dp[i][j + 1] { i += 1 } else { j += 1 }
        }

        func merged(_ t: [(text: String, range: Range<Int>)], keep: Set<Int>) -> [Range<Int>] {
            var out: [Range<Int>] = []
            for (idx, tok) in t.enumerated() where !keep.contains(idx) {
                if let last = out.last, last.upperBound == tok.range.lowerBound { out[out.count - 1] = last.lowerBound..<tok.range.upperBound }
                else { out.append(tok.range) }
            }
            return out
        }
        let o = merged(a, keep: keepA), n = merged(b, keep: keepB)
        // If nearly the whole line changed, the line colour already says it; extra highlight is just noise.
        func coverage(_ r: [Range<Int>], _ len: Int) -> Double { len == 0 ? 0 : Double(r.reduce(0) { $0 + $1.count }) / Double(len) }
        if coverage(o, old.count) > 0.8 || coverage(n, new.count) > 0.8 { return ([], []) }
        return (o, n)
    }
}
