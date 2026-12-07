//! Port of `SyntaxHighlighter.swift`: a small tokenizer, enough colour to read a diff like code, line by line.
//!
//! Ranges are character offsets (Unicode scalar values, which is what `Array.from(line)` indexes in TypeScript).

use std::ops::Range;

use serde::{Deserialize, Serialize};

use crate::text::path_extension;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum SyntaxKind {
    Keyword,
    String,
    Number,
    Comment,
    Key,
    Type,
    Function,
    Heading,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SyntaxToken {
    /// Character offsets into the line.
    pub range: Range<usize>,
    pub kind: SyntaxKind,
}

#[derive(Debug, Clone, Copy)]
pub struct SyntaxLanguage {
    keywords: &'static [&'static str],
    line_comment: Option<&'static str>,
    block_comments: bool,
    backtick_strings: bool,
    single_quote_strings: bool,
    /// toml / yaml: `key = value`, `key: value`
    key_value: bool,
    json: bool,
    markdown: bool,
}

const PLAIN: SyntaxLanguage = SyntaxLanguage {
    keywords: &[],
    line_comment: None,
    block_comments: false,
    backtick_strings: false,
    single_quote_strings: true,
    key_value: false,
    json: false,
    markdown: false,
};

const RUST: &[&str] = &[
    "fn", "let", "mut", "pub", "use", "mod", "struct", "enum", "impl", "trait", "for", "in", "while", "loop", "if", "else", "match",
    "return", "self", "Self", "super", "crate", "as", "where", "const", "static", "type", "async", "await", "move", "ref", "unsafe",
    "dyn", "true", "false", "None", "Some", "Ok", "Err", "break", "continue",
];
const SWIFT: &[&str] = &[
    "func", "let", "var", "if", "else", "guard", "return", "struct", "class", "enum", "protocol", "extension", "import", "for", "in",
    "while", "switch", "case", "default", "self", "Self", "init", "nil", "true", "false", "private", "public", "internal",
    "fileprivate", "static", "final", "override", "async", "await", "throws", "throw", "try", "catch", "some", "any", "where", "as",
    "is", "break", "continue", "defer", "do", "typealias", "associatedtype",
];
const SCRIPT: &[&str] = &[
    "const", "let", "var", "function", "return", "if", "else", "for", "while", "switch", "case", "default", "break", "continue",
    "class", "extends", "new", "this", "import", "export", "from", "as", "async", "await", "try", "catch", "finally", "throw",
    "typeof", "instanceof", "interface", "type", "enum", "implements", "public", "private", "protected", "readonly", "null",
    "undefined", "true", "false", "void", "yield", "of", "in", "static", "super",
];
const PYTHON: &[&str] = &[
    "def", "class", "return", "if", "elif", "else", "for", "while", "in", "not", "and", "or", "import", "from", "as", "with", "try",
    "except", "finally", "raise", "lambda", "None", "True", "False", "pass", "break", "continue", "yield", "async", "await", "self",
    "is", "global", "nonlocal",
];
const GO: &[&str] = &[
    "func", "var", "const", "type", "struct", "interface", "map", "chan", "go", "defer", "return", "if", "else", "for", "range",
    "switch", "case", "default", "package", "import", "nil", "true", "false", "select", "break", "continue", "fallthrough",
];
const SHELL: &[&str] = &[
    "if", "then", "else", "elif", "fi", "for", "do", "done", "while", "case", "esac", "function", "export", "local", "return", "in",
    "set", "echo", "exit",
];
const JVM: &[&str] = &[
    "class", "interface", "public", "private", "protected", "static", "final", "void", "return", "if", "else", "for", "while",
    "switch", "case", "new", "this", "import", "package", "extends", "implements", "try", "catch", "throw", "null", "true", "false",
    "fun", "val", "var", "override", "abstract", "int", "long", "boolean", "string",
];

pub struct SyntaxHighlighter;

impl SyntaxHighlighter {
    pub fn language(path: &str) -> SyntaxLanguage {
        let lower = path.to_lowercase();
        let c_like = |keywords| SyntaxLanguage { keywords, line_comment: Some("//"), block_comments: true, ..PLAIN };
        let hash = |keywords| SyntaxLanguage { keywords, line_comment: Some("#"), ..PLAIN };
        match path_extension(&lower) {
            "rs" => c_like(RUST),
            "swift" => SyntaxLanguage { single_quote_strings: false, ..c_like(SWIFT) },
            "ts" | "tsx" | "js" | "jsx" | "mjs" | "cjs" => SyntaxLanguage { backtick_strings: true, ..c_like(SCRIPT) },
            "py" => hash(PYTHON),
            "go" => SyntaxLanguage { backtick_strings: true, ..c_like(GO) },
            "java" | "kt" | "kts" | "c" | "h" | "cc" | "cpp" | "hpp" | "cs" => c_like(JVM),
            "sh" | "bash" | "zsh" => hash(SHELL),
            "json" | "jsonc" => SyntaxLanguage { keywords: &["true", "false", "null"], json: true, ..PLAIN },
            "toml" => SyntaxLanguage { key_value: true, ..hash(&["true", "false"]) },
            "yml" | "yaml" => SyntaxLanguage { key_value: true, ..hash(&["true", "false", "null"]) },
            "md" | "markdown" => SyntaxLanguage { markdown: true, ..PLAIN },
            "css" | "scss" => SyntaxLanguage { block_comments: true, ..PLAIN },
            _ => PLAIN,
        }
    }

    pub fn tokenize(line: &str, lang: SyntaxLanguage) -> Vec<SyntaxToken> {
        let c: Vec<char> = line.chars().collect();
        let n = c.len();
        let mut out = Vec::new();
        if n == 0 {
            return out;
        }
        let token = |range: Range<usize>, kind| SyntaxToken { range, kind };
        let word = |ch: char| ch.is_alphabetic() || ch.is_numeric() || ch == '_';
        let blank = |ch: char| ch == ' ' || ch == '\t';

        if lang.markdown {
            let t = line.trim();
            if t.starts_with('#') {
                return vec![token(0..n, SyntaxKind::Heading)];
            }
            if t.starts_with("```") {
                return vec![token(0..n, SyntaxKind::Comment)];
            }
            let mut i = 0;
            while i < n {
                // `inline code`
                let close = (c[i] == '`').then(|| c[i + 1..].iter().position(|&ch| ch == '`')).flatten();
                match close {
                    Some(offset) => {
                        let end = i + 1 + offset + 1;
                        out.push(token(i..end, SyntaxKind::String));
                        i = end;
                    }
                    None => i += 1,
                }
            }
            return out;
        }

        // Continuation of a /* block */ comment: " * text"
        if lang.block_comments {
            let lead = c.iter().position(|&ch| !blank(ch)).unwrap_or(n);
            if lead < n && c[lead] == '*' && (lead + 1 >= n || c[lead + 1] == ' ' || c[lead + 1] == '/') {
                return vec![token(lead..n, SyntaxKind::Comment)];
            }
        }

        let mut i = 0;
        if lang.key_value {
            // `key = value` / `key: value` / `[table]`
            let mut j = c.iter().position(|&ch| !blank(ch) && ch != '-').unwrap_or(n);
            if j < n && c[j] == '[' {
                if let Some(end) = c.iter().rposition(|&ch| ch == ']') {
                    out.push(token(j..end + 1, SyntaxKind::Type));
                    i = end + 1;
                }
            } else {
                let start = j;
                while j < n && (word(c[j]) || "_.-\"".contains(c[j])) {
                    j += 1;
                }
                let mut k = j;
                while k < n && blank(c[k]) {
                    k += 1; // `key = value` has a space before `=`
                }
                if j > start && k < n && (c[k] == '=' || c[k] == ':') {
                    out.push(token(start..j, SyntaxKind::Key));
                    i = k + 1;
                }
            }
        }

        let starts = |s: &str, k: usize| {
            let mut at = k;
            s.chars().all(|ch| {
                let same = c.get(at) == Some(&ch);
                at += 1;
                same
            })
        };

        while i < n {
            let ch = c[i];
            if lang.line_comment.is_some_and(|lc| starts(lc, i)) {
                out.push(token(i..n, SyntaxKind::Comment));
                break;
            }
            if lang.block_comments && starts("/*", i) {
                let mut e = i + 2;
                while e < n && !starts("*/", e) {
                    e += 1;
                }
                let end = (e + 2).min(n);
                out.push(token(i..end, SyntaxKind::Comment));
                i = end;
                continue;
            }
            if ch == '"' || (ch == '`' && lang.backtick_strings) || (ch == '\'' && lang.single_quote_strings) {
                let mut e = i + 1;
                let mut closed = false;
                while e < n {
                    if c[e] == '\\' {
                        e += 2;
                        continue;
                    }
                    if c[e] == ch {
                        closed = true;
                        break;
                    }
                    e += 1;
                }
                // A lone ' is usually a Rust lifetime or an apostrophe, not a string.
                if ch == '\'' && (!closed || e - i > 4) {
                    i += 1;
                    continue;
                }
                let end = if closed { e + 1 } else { n };
                let mut kind = SyntaxKind::String;
                if lang.json {
                    // "key": is a key
                    let mut k = end;
                    while k < n && c[k] == ' ' {
                        k += 1;
                    }
                    if k < n && c[k] == ':' {
                        kind = SyntaxKind::Key;
                    }
                }
                out.push(token(i..end, kind));
                i = end;
                continue;
            }
            if ch.is_numeric() && (i == 0 || !(c[i - 1].is_alphabetic() || c[i - 1] == '_')) {
                let mut e = i;
                while e < n && (word(c[e]) || c[e] == '.') {
                    e += 1;
                }
                out.push(token(i..e, SyntaxKind::Number));
                i = e;
                continue;
            }
            if ch.is_alphabetic() || ch == '_' || ch == '@' {
                let mut e = i + 1;
                while e < n && word(c[e]) {
                    e += 1;
                }
                let text: String = c[i..e].iter().collect();
                if lang.keywords.contains(&text.as_str()) {
                    out.push(token(i..e, SyntaxKind::Keyword));
                } else if e < n && c[e] == '(' {
                    out.push(token(i..e, SyntaxKind::Function));
                } else if ch.is_uppercase() && e - i > 1 && c[i..e].iter().any(|ch| ch.is_lowercase()) {
                    out.push(token(i..e, SyntaxKind::Type));
                }
                i = e;
                continue;
            }
            i += 1;
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn kinds(line: &str, path: &str) -> Vec<String> {
        let chars: Vec<char> = line.chars().collect();
        SyntaxHighlighter::tokenize(line, SyntaxHighlighter::language(path))
            .into_iter()
            .map(|t| {
                let kind = serde_json::to_value(t.kind).unwrap().as_str().unwrap().to_string();
                format!("{kind}:{}", chars[t.range].iter().collect::<String>())
            })
            .collect()
    }

    #[test]
    fn rust() {
        assert_eq!(kinds("let x: u32 = 42; // note", "a.rs"), ["keyword:let", "number:42", "comment:// note"]);
    }
    #[test]
    fn rust_lifetime_is_not_a_string() {
        assert!(!kinds("fn f<'a>(x: &'a str)", "a.rs").iter().any(|k| k.starts_with("string")));
    }
    #[test]
    fn functions_and_types() {
        assert_eq!(kinds("let v = Vec::new(1)", "a.rs"), ["keyword:let", "type:Vec", "function:new", "number:1"]);
    }
    #[test]
    fn json_keys_and_values() {
        assert_eq!(
            kinds("  \"name\": \"x\", \"n\": 3, \"ok\": true", "a.json"),
            ["key:\"name\"", "string:\"x\"", "key:\"n\"", "number:3", "key:\"ok\"", "keyword:true"]
        );
    }
    #[test]
    fn python_hash_comment() {
        assert_eq!(kinds("def f(): # hi", "a.py"), ["keyword:def", "function:f", "comment:# hi"]);
    }
    #[test]
    fn toml_key_and_table() {
        assert_eq!(kinds("name = \"pi\"", "pi.toml"), ["key:name", "string:\"pi\""]);
        assert_eq!(kinds("[tool.x]", "pi.toml"), ["type:[tool.x]"]);
    }
    #[test]
    fn markdown_heading() {
        assert_eq!(kinds("## Title", "a.md"), ["heading:## Title"]);
        assert_eq!(kinds("use `x` now `", "a.md"), ["string:`x`"]);
    }
    #[test]
    fn block_comment_continuation() {
        assert_eq!(kinds(" * docs here", "a.ts"), ["comment:* docs here"]);
    }
    #[test]
    fn unknown_extension_still_colours_strings_and_numbers() {
        assert_eq!(kinds("x = \"a\" 12", "file.xyz"), ["string:\"a\"", "number:12"]);
    }
    #[test]
    fn an_escape_at_the_end_of_a_line_does_not_overrun() {
        assert_eq!(kinds("\"a\\", "a.rs"), ["string:\"a\\"]);
    }
}
