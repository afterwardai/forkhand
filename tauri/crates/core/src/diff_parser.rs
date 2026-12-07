//! Port of `DiffParser.swift`.
//!
//! Character offsets (intraline ranges) count Unicode scalar values, which is what `Array.from(line)` indexes in TypeScript.

use std::collections::HashSet;
use std::ops::Range;

use serde::{Deserialize, Serialize};

use crate::text::{deleting_last_path_component, last_path_component};

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum DiffStatus {
    #[default]
    Modified,
    Added,
    Deleted,
    Renamed,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FileDiff {
    pub path: String,
    pub additions: usize,
    pub deletions: usize,
    pub text: String,
    pub status: DiffStatus,
    pub is_binary: bool,
}

impl FileDiff {
    pub fn id(&self) -> &str {
        &self.path
    }
    pub fn name(&self) -> &str {
        last_path_component(&self.path)
    }
    pub fn directory(&self) -> &str {
        deleting_last_path_component(&self.path)
    }
    pub fn hunks(&self) -> Vec<DiffHunk> {
        DiffParser::hunks(&self.text)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum DiffLineKind {
    Context,
    Add,
    Delete,
    NoNewline,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DiffLine {
    pub kind: DiffLineKind,
    pub old_number: Option<usize>,
    pub new_number: Option<usize>,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DiffHunk {
    /// "@@ -189,7 +189,6 @@ mod tests {"
    pub header: String,
    /// Text after the second @@ (usually the enclosing function).
    pub context: String,
    pub lines: Vec<DiffLine>,
}

pub struct DiffParser;

impl DiffParser {
    /// Splits a unified `git show`/`git diff` patch into per-file chunks.
    pub fn parse(patch: &str) -> Vec<FileDiff> {
        #[derive(Default)]
        struct Current<'a> {
            path: Option<String>,
            lines: Vec<&'a str>,
            additions: usize,
            deletions: usize,
            in_hunk: bool,
            status: DiffStatus,
            binary: bool,
        }
        fn flush(current: &mut Current<'_>, out: &mut Vec<FileDiff>) {
            let c = std::mem::take(current);
            if let Some(path) = c.path.clone() {
                out.push(FileDiff {
                    path,
                    additions: c.additions,
                    deletions: c.deletions,
                    text: c.lines.join("\n"),
                    status: c.status,
                    is_binary: c.binary,
                });
            }
            current.path = c.path;
        }

        let mut out = Vec::new();
        let mut current = Current::default();
        for line in patch.split('\n') {
            if let Some(rest) = line.strip_prefix("diff --git ") {
                flush(&mut current, &mut out);
                current.path = Some(rest.rfind(" b/").map_or(rest, |i| &rest[i + 3..]).to_string());
            }
            if line.starts_with("@@") {
                current.in_hunk = true;
            } else if current.in_hunk {
                if line.starts_with('+') {
                    current.additions += 1;
                } else if line.starts_with('-') {
                    current.deletions += 1;
                }
            } else if line.starts_with("new file mode") {
                current.status = DiffStatus::Added;
            } else if line.starts_with("deleted file mode") {
                current.status = DiffStatus::Deleted;
            } else if line.starts_with("rename from ") || line.starts_with("rename to ") {
                current.status = DiffStatus::Renamed;
            } else if line.starts_with("Binary files") || line.starts_with("GIT binary patch") {
                current.binary = true;
            }
            current.lines.push(line);
        }
        flush(&mut current, &mut out);
        out
    }

    /// Parses one file's patch text into hunks with old/new line numbers.
    /// File header lines (diff --git, index, ---, +++) before the first hunk are skipped.
    pub fn hunks(text: &str) -> Vec<DiffHunk> {
        let mut out: Vec<DiffHunk> = Vec::new();
        let (mut old_no, mut new_no) = (0usize, 0usize);
        let mut raw: Vec<&str> = text.split('\n').collect();
        if raw.last() == Some(&"") {
            raw.pop(); // the patch's trailing newline is not a line
        }

        for line in raw {
            if line.starts_with("@@") {
                let (old, new, context) = Self::parse_hunk_header(line);
                out.push(DiffHunk { header: line.to_string(), context, lines: Vec::new() });
                (old_no, new_no) = (old, new);
                continue;
            }
            let Some(hunk) = out.last_mut() else { continue };
            let mut chars = line.chars();
            let marker = chars.next();
            let body = chars.as_str().to_string();
            let entry = match marker {
                Some('+') => {
                    new_no += 1;
                    DiffLine { kind: DiffLineKind::Add, old_number: None, new_number: Some(new_no - 1), text: body }
                }
                Some('-') => {
                    old_no += 1;
                    DiffLine { kind: DiffLineKind::Delete, old_number: Some(old_no - 1), new_number: None, text: body }
                }
                Some('\\') => DiffLine {
                    kind: DiffLineKind::NoNewline,
                    old_number: None,
                    new_number: None,
                    text: "No newline at end of file".into(),
                },
                // " " prefix (or a stripped blank line)
                _ => {
                    old_no += 1;
                    new_no += 1;
                    DiffLine { kind: DiffLineKind::Context, old_number: Some(old_no - 1), new_number: Some(new_no - 1), text: body }
                }
            };
            hunk.lines.push(entry);
        }
        out
    }

    /// `@@ -a[,b] +c[,d] @@ context` gives (a, c, context).
    pub(crate) fn parse_hunk_header(line: &str) -> (usize, usize, String) {
        let body = line.get(2..).unwrap_or("");
        let context = body.find("@@").map(|i| body[i + 2..].trim().to_string()).unwrap_or_default();
        let ranges = body.split('@').next().unwrap_or("");
        let number = |marker: char| {
            ranges
                .split(' ')
                .find_map(|s| s.strip_prefix(marker))
                .and_then(|s| s.split(|c: char| !c.is_ascii_digit()).next())
                .and_then(|s| s.parse().ok())
                .unwrap_or(1)
        };
        (number('-'), number('+'), context)
    }

    /// A diff for a file git doesn't track yet (git diff prints nothing for untracked files): every line is an addition.
    pub fn addition(path: &str, contents: &str) -> FileDiff {
        let mut rows: Vec<&str> = contents.split('\n').collect();
        if rows.last() == Some(&"") {
            rows.pop();
        }
        let head = format!("diff --git a/{path} b/{path}\nnew file mode 100644\n--- /dev/null\n+++ b/{path}\n");
        let hunk = if rows.is_empty() {
            String::new()
        } else {
            format!("@@ -0,0 +1,{} @@\n+{}", rows.len(), rows.join("\n+"))
        };
        FileDiff {
            path: path.to_string(),
            additions: rows.len(),
            deletions: 0,
            text: head + &hunk,
            status: DiffStatus::Added,
            is_binary: false,
        }
    }
}

pub struct IntralineDiff;

struct Token {
    text: String,
    range: Range<usize>,
}

impl IntralineDiff {
    /// For each line, the character ranges that actually changed (possibly several). A run of deleted lines is paired index-by-index
    /// with the run of added lines right after it, and the pair is diffed word by word. Empty for unpaired lines, and for pairs that
    /// share too little for highlighting to help.
    pub fn annotate(lines: &[DiffLine]) -> Vec<Vec<Range<usize>>> {
        let mut result = vec![Vec::new(); lines.len()];
        let mut i = 0;
        while i < lines.len() {
            if lines[i].kind != DiffLineKind::Delete {
                i += 1;
                continue;
            }
            let mut d = i;
            while d < lines.len() && lines[d].kind == DiffLineKind::Delete {
                d += 1;
            }
            let mut a = d;
            while a < lines.len() && lines[a].kind == DiffLineKind::Add {
                a += 1;
            }
            for k in 0..(d - i).min(a - d) {
                let (old, new) = Self::changed(&lines[i + k].text, &lines[d + k].text);
                result[i + k] = old;
                result[d + k] = new;
            }
            i = a;
        }
        result
    }

    /// Splits into words, whitespace runs and single punctuation characters, with character offsets.
    fn tokens(s: &str) -> Vec<Token> {
        let c: Vec<char> = s.chars().collect();
        let word = |ch: char| ch.is_alphabetic() || ch.is_numeric() || ch == '_';
        let space = |ch: char| ch == ' ' || ch == '\t';
        let mut out = Vec::new();
        let mut i = 0;
        while i < c.len() {
            let mut e = i + 1;
            if word(c[i]) {
                while e < c.len() && word(c[e]) {
                    e += 1;
                }
            } else if space(c[i]) {
                while e < c.len() && space(c[e]) {
                    e += 1;
                }
            }
            out.push(Token { text: c[i..e].iter().collect(), range: i..e });
            i = e;
        }
        out
    }

    fn changed(old: &str, new: &str) -> (Vec<Range<usize>>, Vec<Range<usize>>) {
        let (a, b) = (Self::tokens(old), Self::tokens(new));
        if a.len() > 160 || b.len() > 160 || a.is_empty() || b.is_empty() {
            return (Vec::new(), Vec::new());
        }

        // Longest common subsequence of tokens.
        let mut dp = vec![vec![0usize; b.len() + 1]; a.len() + 1];
        for i in (0..a.len()).rev() {
            for j in (0..b.len()).rev() {
                dp[i][j] = if a[i].text == b[j].text { dp[i + 1][j + 1] + 1 } else { dp[i + 1][j].max(dp[i][j + 1]) };
            }
        }
        let (mut keep_a, mut keep_b) = (HashSet::new(), HashSet::new());
        let (mut i, mut j) = (0, 0);
        while i < a.len() && j < b.len() {
            if a[i].text == b[j].text {
                keep_a.insert(i);
                keep_b.insert(j);
                i += 1;
                j += 1;
            } else if dp[i + 1][j] >= dp[i][j + 1] {
                i += 1;
            } else {
                j += 1;
            }
        }

        let merged = |tokens: &[Token], keep: &HashSet<usize>| {
            let mut out: Vec<Range<usize>> = Vec::new();
            for (_, token) in tokens.iter().enumerate().filter(|(i, _)| !keep.contains(i)) {
                match out.last_mut() {
                    Some(last) if last.end == token.range.start => last.end = token.range.end,
                    _ => out.push(token.range.clone()),
                }
            }
            out
        };
        let (o, n) = (merged(&a, &keep_a), merged(&b, &keep_b));
        // If nearly the whole line changed, the line colour already says it; extra highlight is just noise.
        let coverage = |ranges: &[Range<usize>], text: &str| {
            let len = text.chars().count();
            if len == 0 {
                0.0
            } else {
                ranges.iter().map(ExactSizeIterator::len).sum::<usize>() as f64 / len as f64
            }
        };
        if coverage(&o, old) > 0.8 || coverage(&n, new) > 0.8 {
            return (Vec::new(), Vec::new());
        }
        (o, n)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const PATCH: &str = r"diff --git a/src/a.rs b/src/a.rs
index a3ddcf4..982bc6a 100644
--- a/src/a.rs
+++ b/src/a.rs
@@ -189,7 +189,6 @@ mod tests {
     max_input_tokens: window,
     max_tokens: 0,
-    legacy: vec![],
+    modern: vec![1],
     }
 }
@@ -300,2 +299,3 @@
 keep
+added
 tail
\ No newline at end of file
diff --git a/new.txt b/new.txt
new file mode 100644
--- /dev/null
+++ b/new.txt
@@ -0,0 +1 @@
+hello
diff --git a/old.txt b/old.txt
deleted file mode 100644
--- a/old.txt
+++ /dev/null
@@ -1 +0,0 @@
-bye
diff --git a/img.png b/img.png
Binary files a/img.png and b/img.png differ";

    #[test]
    fn splits_files_and_counts() {
        let patch = "diff --git a/src/a.swift b/src/a.swift\nindex 1..2 100644\n--- a/src/a.swift\n+++ b/src/a.swift\n@@ -1,2 +1,3 @@\n keep\n-old\n+new\n+extra\n\
                     diff --git a/b.txt b/b.txt\nnew file mode 100644\n--- /dev/null\n+++ b/b.txt\n@@ -0,0 +1 @@\n+hello";
        let f = DiffParser::parse(patch);
        assert_eq!(f.iter().map(|f| f.path.as_str()).collect::<Vec<_>>(), ["src/a.swift", "b.txt"]);
        assert_eq!(f[0].additions, 2);
        assert_eq!(f[0].deletions, 1);
        assert_eq!(f[1].additions, 1);
        assert_eq!(f[0].name(), "a.swift");
        assert_eq!(f[0].directory(), "src");
    }

    #[test]
    fn status_detection() {
        let f = DiffParser::parse(PATCH);
        assert_eq!(f.iter().map(|f| f.path.as_str()).collect::<Vec<_>>(), ["src/a.rs", "new.txt", "old.txt", "img.png"]);
        assert_eq!(
            f.iter().map(|f| f.status).collect::<Vec<_>>(),
            [DiffStatus::Modified, DiffStatus::Added, DiffStatus::Deleted, DiffStatus::Modified]
        );
        assert!(f[3].is_binary);
        assert!(!f[0].is_binary);
    }

    #[test]
    fn hunks_have_line_numbers() {
        let h = DiffParser::parse(PATCH)[0].hunks();
        assert_eq!(h.len(), 2);
        assert_eq!(h[0].context, "mod tests {");
        assert_eq!(h[0].lines.len(), 6);
        assert_eq!(h[0].lines[0].old_number, Some(189));
        assert_eq!(h[0].lines[0].new_number, Some(189));
        assert_eq!(h[0].lines[2].kind, DiffLineKind::Delete);
        assert_eq!(h[0].lines[2].old_number, Some(191));
        assert_eq!(h[0].lines[2].new_number, None);
        assert_eq!(h[0].lines[3].kind, DiffLineKind::Add);
        assert_eq!(h[0].lines[3].new_number, Some(191));
        assert_eq!(h[0].lines[4].old_number, Some(192)); // context after a 1:1 replacement stays aligned
        assert_eq!(h[0].lines[4].new_number, Some(192));
        assert_eq!(h[1].lines[0].old_number, Some(300));
        assert_eq!(h[1].lines[0].new_number, Some(299));
        assert_eq!(h[1].lines.last().unwrap().kind, DiffLineKind::NoNewline);
        assert_eq!(h[0].lines[0].text, "    max_input_tokens: window,"); // marker column removed, indentation kept
    }

    #[test]
    fn no_phantom_line_from_trailing_newline() {
        let f = DiffParser::parse("diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1 +1 @@\n-a\n+b\n");
        assert_eq!(f[0].hunks()[0].lines.len(), 2);
    }

    fn pieces(text: &str, ranges: &[Range<usize>]) -> Vec<String> {
        let c: Vec<char> = text.chars().collect();
        ranges.iter().map(|r| c[r.clone()].iter().collect()).collect()
    }

    fn line(kind: DiffLineKind, text: &str) -> DiffLine {
        DiffLine { kind, old_number: None, new_number: None, text: text.into() }
    }

    #[test]
    fn intraline_marks_the_changed_words_only() {
        let lines = DiffParser::parse(PATCH)[0].hunks()[0].lines.clone();
        let r = IntralineDiff::annotate(&lines);
        assert!(r[0].is_empty()); // context line: nothing
        assert_eq!(pieces(&lines[2].text, &r[2]), ["legacy"]);
        assert_eq!(pieces(&lines[3].text, &r[3]), ["modern", "1"]); // two separate changes in one line
    }

    #[test]
    fn intraline_skips_completely_different_lines() {
        let lines = [line(DiffLineKind::Delete, "aaaaaaaaaaaa"), line(DiffLineKind::Add, "zzzzzzzzzzzz")];
        assert!(IntralineDiff::annotate(&lines)[0].is_empty());
    }

    #[test]
    fn intraline_pairs_runs_by_index() {
        let lines = [
            line(DiffLineKind::Delete, "let a = 1"),
            line(DiffLineKind::Delete, "let b = 2"),
            line(DiffLineKind::Add, "let a = 10"),
            line(DiffLineKind::Add, "let bb = 2"),
        ];
        let r = IntralineDiff::annotate(&lines);
        assert_eq!(pieces(&lines[0].text, &r[0]), ["1"]);
        assert_eq!(pieces(&lines[2].text, &r[2]), ["10"]);
        assert_eq!(pieces(&lines[1].text, &r[1]), ["b"]);
        assert_eq!(pieces(&lines[3].text, &r[3]), ["bb"]);
    }

    #[test]
    fn untracked_file_becomes_all_additions() {
        let f = DiffParser::addition("notes/todo.md", "one\ntwo\n");
        assert_eq!(f.additions, 2);
        assert_eq!(f.status, DiffStatus::Added);
        let h = f.hunks();
        assert_eq!(h.len(), 1);
        assert_eq!(h[0].lines.iter().map(|l| l.text.as_str()).collect::<Vec<_>>(), ["one", "two"]);
        assert_eq!(h[0].lines[1].new_number, Some(2));
        assert!(DiffParser::addition("empty", "").hunks().is_empty());
    }
}
