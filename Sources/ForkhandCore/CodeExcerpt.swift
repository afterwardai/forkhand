import Foundation

/// A few lines of a file's diff, taken from the diff itself so the code in a report is always the real code.
public enum CodeExcerpt {
    public struct Line: Sendable, Hashable {
        public enum Kind: Sendable { case add, delete, context }
        public let kind: Kind
        public let number: Int?        // the line number in the new file; for a deleted line, in the old file
        public let text: String
    }

    /// The diff lines whose new-file numbers fall in `start...end`, with any deleted lines between them or just before the first. Nil when none do.
    public static func lines(in file: FileDiff?, start: Int, end: Int, maxLines: Int = 14) -> [Line]? {
        guard let file else { return nil }
        var all: [DiffLine] = []
        for h in file.hunks { all += h.lines.filter { $0.kind != .noNewline } }
        let inRange = all.indices.filter { i in all[i].kind != .delete && (all[i].newNumber.map { $0 >= start && $0 <= end } ?? false) }
        guard var first = inRange.first, let last = inRange.last else { return nil }
        while first > 0, all[first - 1].kind == .delete { first -= 1 }          // a replaced line shows what it replaced
        var slice = Array(all[first...last])
        if slice.count > maxLines { slice = Array(slice.prefix(maxLines)) }
        return slice.map { l in
            switch l.kind {
            case .add: Line(kind: .add, number: l.newNumber, text: l.text)
            case .delete: Line(kind: .delete, number: l.oldNumber, text: l.text)
            default: Line(kind: .context, number: l.newNumber, text: l.text)
            }
        }
    }

    /// The line a note about `line` should sit under: that line if it is shown, else the nearest shown new-file line within three.
    public static func anchor(_ line: Int, in shown: [Line]) -> Int? {
        let nums = shown.filter { $0.kind != .delete }.compactMap(\.number)
        if nums.contains(line) { return line }
        return nums.min { abs($0 - line) < abs($1 - line) }.flatMap { abs($0 - line) <= 3 ? $0 : nil }
    }
}
