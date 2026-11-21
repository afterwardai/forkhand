import Foundation

public enum SyntaxKind: Sendable { case keyword, string, number, comment, key, type, function, heading }

public struct SyntaxToken: Equatable, Sendable {
    public let range: Range<Int>        // character offsets into the line
    public let kind: SyntaxKind
}

public struct SyntaxLanguage: Sendable {
    var keywords: Set<String> = []
    var lineComment: String? = nil
    var blockComments = false
    var backtickStrings = false
    var singleQuoteStrings = true
    var keyValue = false                // toml / yaml: `key = value`, `key: value`
    var json = false
    var markdown = false
}

/// A small, dependency-free tokenizer: enough colour to read a diff like code, line by line.
public enum SyntaxHighlighter {
    static let rust: Set<String> = ["fn", "let", "mut", "pub", "use", "mod", "struct", "enum", "impl", "trait", "for", "in", "while", "loop", "if", "else", "match", "return", "self", "Self", "super", "crate", "as", "where", "const", "static", "type", "async", "await", "move", "ref", "unsafe", "dyn", "true", "false", "None", "Some", "Ok", "Err", "break", "continue"]
    static let swift: Set<String> = ["func", "let", "var", "if", "else", "guard", "return", "struct", "class", "enum", "protocol", "extension", "import", "for", "in", "while", "switch", "case", "default", "self", "Self", "init", "nil", "true", "false", "private", "public", "internal", "fileprivate", "static", "final", "override", "async", "await", "throws", "throw", "try", "catch", "some", "any", "where", "as", "is", "break", "continue", "defer", "do", "typealias", "associatedtype"]
    static let script: Set<String> = ["const", "let", "var", "function", "return", "if", "else", "for", "while", "switch", "case", "default", "break", "continue", "class", "extends", "new", "this", "import", "export", "from", "as", "async", "await", "try", "catch", "finally", "throw", "typeof", "instanceof", "interface", "type", "enum", "implements", "public", "private", "protected", "readonly", "null", "undefined", "true", "false", "void", "yield", "of", "in", "static", "super"]
    static let python: Set<String> = ["def", "class", "return", "if", "elif", "else", "for", "while", "in", "not", "and", "or", "import", "from", "as", "with", "try", "except", "finally", "raise", "lambda", "None", "True", "False", "pass", "break", "continue", "yield", "async", "await", "self", "is", "global", "nonlocal"]
    static let go: Set<String> = ["func", "var", "const", "type", "struct", "interface", "map", "chan", "go", "defer", "return", "if", "else", "for", "range", "switch", "case", "default", "package", "import", "nil", "true", "false", "select", "break", "continue", "fallthrough"]
    static let shell: Set<String> = ["if", "then", "else", "elif", "fi", "for", "do", "done", "while", "case", "esac", "function", "export", "local", "return", "in", "set", "echo", "exit"]
    static let jvm: Set<String> = ["class", "interface", "public", "private", "protected", "static", "final", "void", "return", "if", "else", "for", "while", "switch", "case", "new", "this", "import", "package", "extends", "implements", "try", "catch", "throw", "null", "true", "false", "fun", "val", "var", "override", "abstract", "int", "long", "boolean", "string"]

    public static func language(forPath path: String) -> SyntaxLanguage {
        let name = (path as NSString).lastPathComponent.lowercased()
        switch (name as NSString).pathExtension {
        case "rs": return SyntaxLanguage(keywords: rust, lineComment: "//", blockComments: true)
        case "swift": return SyntaxLanguage(keywords: swift, lineComment: "//", blockComments: true, singleQuoteStrings: false)
        case "ts", "tsx", "js", "jsx", "mjs", "cjs": return SyntaxLanguage(keywords: script, lineComment: "//", blockComments: true, backtickStrings: true)
        case "py": return SyntaxLanguage(keywords: python, lineComment: "#")
        case "go": return SyntaxLanguage(keywords: go, lineComment: "//", blockComments: true, backtickStrings: true)
        case "java", "kt", "kts", "c", "h", "cc", "cpp", "hpp", "cs": return SyntaxLanguage(keywords: jvm, lineComment: "//", blockComments: true)
        case "sh", "bash", "zsh": return SyntaxLanguage(keywords: shell, lineComment: "#")
        case "json", "jsonc": return SyntaxLanguage(keywords: ["true", "false", "null"], json: true)
        case "toml": return SyntaxLanguage(keywords: ["true", "false"], lineComment: "#", keyValue: true)
        case "yml", "yaml": return SyntaxLanguage(keywords: ["true", "false", "null"], lineComment: "#", keyValue: true)
        case "md", "markdown": return SyntaxLanguage(markdown: true)
        case "css", "scss": return SyntaxLanguage(lineComment: nil, blockComments: true)
        default: return SyntaxLanguage()
        }
    }

    public static func tokenize(_ line: String, _ lang: SyntaxLanguage) -> [SyntaxToken] {
        let c = Array(line)
        guard !c.isEmpty else { return [] }
        var out: [SyntaxToken] = []

        if lang.markdown {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("#") { return [SyntaxToken(range: 0..<c.count, kind: .heading)] }
            if t.hasPrefix("```") { return [SyntaxToken(range: 0..<c.count, kind: .comment)] }
            var i = 0
            while i < c.count {                                  // `inline code`
                if c[i] == "`", let j = c[(i + 1)...].firstIndex(of: "`") { out.append(SyntaxToken(range: i..<(j + 1), kind: .string)); i = j + 1 }
                else { i += 1 }
            }
            return out
        }

        // Continuation of a /* block */ comment: " * text"
        if lang.blockComments {
            let lead = c.firstIndex { $0 != " " && $0 != "\t" } ?? c.count
            if lead < c.count, c[lead] == "*", lead + 1 >= c.count || c[lead + 1] == " " || c[lead + 1] == "/" {
                return [SyntaxToken(range: lead..<c.count, kind: .comment)]
            }
        }

        var i = 0
        if lang.keyValue {                                       // `key = value` / `key: value` / `[table]`
            var j = c.firstIndex { $0 != " " && $0 != "\t" && $0 != "-" } ?? c.count
            if j < c.count, c[j] == "[" {
                if let e = c.lastIndex(of: "]") { out.append(SyntaxToken(range: j..<(e + 1), kind: .type)); i = e + 1 }
            } else {
                let start = j
                while j < c.count, c[j].isLetter || c[j].isNumber || "_.-\"".contains(c[j]) { j += 1 }
                var k = j
                while k < c.count, c[k] == " " || c[k] == "\t" { k += 1 }       // `key = value` has a space before `=`
                if j > start, k < c.count, c[k] == "=" || c[k] == ":" {
                    out.append(SyntaxToken(range: start..<j, kind: .key)); i = k + 1
                }
            }
        }

        func starts(_ s: String, at k: Int) -> Bool {
            let u = Array(s)
            return k + u.count <= c.count && Array(c[k..<(k + u.count)]) == u
        }

        while i < c.count {
            let ch = c[i]
            if let lc = lang.lineComment, starts(lc, at: i) {
                out.append(SyntaxToken(range: i..<c.count, kind: .comment)); break
            }
            if lang.blockComments, starts("/*", at: i) {
                var e = i + 2
                while e < c.count, !starts("*/", at: e) { e += 1 }
                let end = min(e + 2, c.count)
                out.append(SyntaxToken(range: i..<end, kind: .comment)); i = end; continue
            }
            if ch == "\"" || ch == "`" && lang.backtickStrings || ch == "'" && lang.singleQuoteStrings {
                var e = i + 1
                var closed = false
                while e < c.count {
                    if c[e] == "\\" { e += 2; continue }
                    if c[e] == ch { closed = true; break }
                    e += 1
                }
                // A lone ' is usually a Rust lifetime or an apostrophe, not a string.
                if ch == "'", !closed || e - i > 4 { i += 1; continue }
                let end = closed ? e + 1 : c.count
                var kind = SyntaxKind.string
                if lang.json {                                    // "key": → key
                    var k = end
                    while k < c.count, c[k] == " " { k += 1 }
                    if k < c.count, c[k] == ":" { kind = .key }
                }
                out.append(SyntaxToken(range: i..<min(end, c.count), kind: kind)); i = min(end, c.count); continue
            }
            if ch.isNumber, i == 0 || !(c[i - 1].isLetter || c[i - 1] == "_") {
                var e = i
                while e < c.count, c[e].isNumber || c[e].isLetter || c[e] == "_" || c[e] == "." { e += 1 }
                out.append(SyntaxToken(range: i..<e, kind: .number)); i = e; continue
            }
            if ch.isLetter || ch == "_" || ch == "@" {
                var e = i + 1
                while e < c.count, c[e].isLetter || c[e].isNumber || c[e] == "_" { e += 1 }
                let word = String(c[i..<e])
                if lang.keywords.contains(word) { out.append(SyntaxToken(range: i..<e, kind: .keyword)) }
                else if e < c.count, c[e] == "(" { out.append(SyntaxToken(range: i..<e, kind: .function)) }
                else if ch.isUppercase, word.count > 1, word.contains(where: \.isLowercase) { out.append(SyntaxToken(range: i..<e, kind: .type)) }
                i = e; continue
            }
            i += 1
        }
        return out
    }
}
