import Foundation

/// One line of a file tree: a folder (possibly several folders joined into one line) or a file.
public struct FileTreeRow: Identifiable, Hashable, Sendable {
    public let path: String            // the folder's path, or the file's
    public let name: String            // what to show: "src", or "rs/sdk-internal/matching" when a chain of lone folders is joined
    public let depth: Int
    public let isFolder: Bool
    public let additions: Int
    public let deletions: Int
    public let fileCount: Int          // files at or below this row
    public let score: Int              // the riskiest file at or below this row
    public var id: String { (isFolder ? "d:" : "f:") + path }
}

public enum FileTree {
    private final class Node {
        let name: String; let path: String
        var children: [String: Node] = [:]
        var file: RiskFile?
        init(name: String, path: String) { self.name = name; self.path = path }
        var isFolder: Bool { file == nil }
    }

    /// The tree of changed files as rows in display order: folders first, then files, each alphabetical. A folder that holds only one folder is
    /// joined with it ("rs/sdk-internal/matching/src" is one row), so a deep path doesn't take a row per level. Rows under a collapsed folder are left out.
    public static func rows(_ files: [RiskFile], collapsed: Set<String> = []) -> [FileTreeRow] {
        let root = Node(name: "", path: "")
        for f in files {
            var cur = root
            let parts = f.path.split(separator: "/").map(String.init)
            for (i, part) in parts.enumerated() {
                let path = parts[...i].joined(separator: "/")
                if i == parts.count - 1 { let n = Node(name: part, path: path); n.file = f; cur.children[part] = n }
                else if let next = cur.children[part] { cur = next }
                else { let n = Node(name: part, path: path); cur.children[part] = n; cur = n }
            }
        }
        var out: [FileTreeRow] = []
        func totals(_ n: Node) -> (add: Int, del: Int, files: Int, score: Int) {
            if let f = n.file { return (f.additions, f.deletions, 1, f.score) }
            return n.children.values.reduce((0, 0, 0, 0)) { let t = totals($1); return ($0.0 + t.add, $0.1 + t.del, $0.2 + t.files, max($0.3, t.score)) }
        }
        func walk(_ n: Node, depth: Int) {
            let kids = n.children.values.sorted { a, b in a.isFolder != b.isFolder ? a.isFolder : a.name.localizedStandardCompare(b.name) == .orderedAscending }
            for k in kids {
                if k.isFolder {
                    // Join a chain of folders that each hold exactly one folder.
                    var node = k, name = k.name
                    while node.children.count == 1, let only = node.children.values.first, only.isFolder { node = only; name += "/" + only.name }
                    let t = totals(node)
                    out.append(FileTreeRow(path: node.path, name: name, depth: depth, isFolder: true, additions: t.add, deletions: t.del, fileCount: t.files, score: t.score))
                    if !collapsed.contains(node.path) { walk(node, depth: depth + 1) }
                } else if let f = k.file {
                    out.append(FileTreeRow(path: f.path, name: k.name, depth: depth, isFolder: false, additions: f.additions, deletions: f.deletions, fileCount: 1, score: f.score))
                }
            }
        }
        walk(root, depth: 0)
        return out
    }

    /// Every folder row's path, for "collapse all".
    public static func folderPaths(_ files: [RiskFile]) -> Set<String> { Set(rows(files).filter(\.isFolder).map(\.path)) }

    /// The folders above a file, so a chosen file can be made visible by expanding them.
    public static func ancestors(of path: String, in files: [RiskFile]) -> Set<String> {
        Set(rows(files).filter { $0.isFolder && path.hasPrefix($0.path + "/") }.map(\.path))
    }
}
