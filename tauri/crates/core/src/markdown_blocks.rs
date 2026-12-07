//! Port of `MarkdownBlocks.swift`: the block structure of GitHub-flavoured Markdown, as far as a pull request description or an agent's
//! reply needs it: headings to six levels, nested bullets, numbered and task lists, quotes, rules, tables, code, and Mermaid diagrams.
//! Inline formatting is left in the text.

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
pub enum MarkdownKind {
    Heading { level: usize },
    Bullet { level: usize },
    Numbered { level: usize, number: String },
    Task { level: usize, done: bool },
    Quote,
    Rule,
    Code { language: String },
    Mermaid,
    Table { header: Vec<String>, rows: Vec<Vec<String>> },
    Para,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MarkdownBlock {
    pub id: usize,
    pub kind: MarkdownKind,
    pub text: String,
}

#[derive(Default)]
struct Builder {
    out: Vec<MarkdownBlock>,
    para: Vec<String>,
}

impl Builder {
    fn add(&mut self, kind: MarkdownKind, text: impl Into<String>) {
        self.out.push(MarkdownBlock { id: self.out.len(), kind, text: text.into() });
    }
    fn flush(&mut self) {
        if !self.para.is_empty() {
            let text = std::mem::take(&mut self.para).join(" ");
            self.add(MarkdownKind::Para, text);
        }
    }
}

pub struct MarkdownBlocks;

impl MarkdownBlocks {
    pub fn parse(text: &str) -> Vec<MarkdownBlock> {
        let mut b = Builder::default();
        // Comments are instructions to whoever fills in a template, not content.
        let stripped = Self::strip(text).replace("\r\n", "\n");
        let lines: Vec<&str> = stripped.split('\n').collect();
        let mut i = 0;
        while i < lines.len() {
            let raw = lines[i];
            let t = raw.trim();
            if t.starts_with("```") || t.starts_with("~~~") {
                b.flush();
                let fence = &t[..3];
                let language = t[3..].trim().to_lowercase();
                let mut body = Vec::new();
                i += 1;
                while i < lines.len() && !lines[i].trim().starts_with(fence) {
                    body.push(lines[i]);
                    i += 1;
                }
                i += 1;
                let kind = if language == "mermaid" { MarkdownKind::Mermaid } else { MarkdownKind::Code { language } };
                b.add(kind, body.join("\n"));
                continue;
            }
            if t.is_empty() {
                b.flush();
            } else if let Some((level, heading)) = Self::heading(t) {
                b.flush();
                b.add(MarkdownKind::Heading { level }, heading);
            } else if Self::is_rule(t) {
                b.flush();
                b.add(MarkdownKind::Rule, "");
            } else if t.starts_with('>') {
                b.flush();
                let mut body = Vec::new();
                while let Some(rest) = lines.get(i).and_then(|l| l.trim().strip_prefix('>')) {
                    body.push(rest.trim());
                    i += 1;
                }
                b.add(MarkdownKind::Quote, body.join(" "));
                continue;
            } else if t.starts_with('|') && lines.get(i + 1).is_some_and(|l| Self::is_divider(l)) {
                b.flush();
                let header = Self::cells(t);
                i += 2;
                let mut rows = Vec::new();
                while i < lines.len() && lines[i].trim().starts_with('|') {
                    rows.push(Self::cells(lines[i]));
                    i += 1;
                }
                b.add(MarkdownKind::Table { header, rows }, "");
                continue;
            } else if let Some((kind, item)) = Self::list_item(raw) {
                b.flush();
                b.add(kind, item);
            } else {
                // A line indented under a list item carries that item on.
                match b.out.last_mut() {
                    Some(last) if b.para.is_empty() && raw.starts_with("  ") && Self::is_list(&last.kind) => {
                        last.text.push(' ');
                        last.text.push_str(t);
                    }
                    _ => b.para.push(t.to_string()),
                }
            }
            i += 1;
        }
        b.flush();
        b.out
    }

    fn strip(s: &str) -> String {
        let mut out = s.to_string();
        while let Some(a) = out.find("<!--") {
            let Some(b) = out[a + 4..].find("-->") else { break };
            out.replace_range(a..a + 4 + b + 3, "");
        }
        out
    }

    fn heading(t: &str) -> Option<(usize, &str)> {
        let hashes = t.chars().take_while(|&c| c == '#').count();
        if !(1..=6).contains(&hashes) {
            return None;
        }
        let rest = &t[hashes..];
        if !rest.starts_with(' ') {
            return None;
        }
        // "## Title ##"
        Some((hashes, rest.trim().trim_end_matches('#').trim()))
    }

    fn is_rule(t: &str) -> bool {
        let c: Vec<char> = t.chars().filter(|&c| c != ' ').collect();
        c.len() >= 3 && ['-', '*', '_'].iter().any(|mark| c.iter().all(|ch| ch == mark))
    }

    fn is_divider(line: &str) -> bool {
        let t = line.trim();
        t.starts_with('|') && t.contains('-') && t.chars().all(|c| "|-: ".contains(c))
    }

    fn cells(line: &str) -> Vec<String> {
        let t = line.trim();
        let t = t.strip_prefix('|').unwrap_or(t);
        let t = t.strip_suffix('|').unwrap_or(t);
        t.split('|').map(|c| c.trim().to_string()).collect()
    }

    fn is_list(kind: &MarkdownKind) -> bool {
        matches!(kind, MarkdownKind::Bullet { .. } | MarkdownKind::Numbered { .. } | MarkdownKind::Task { .. })
    }

    /// "- x", "* x", "+ x", "1. x", "- [ ] x". Two spaces of indent is one level.
    fn list_item(raw: &str) -> Option<(MarkdownKind, &str)> {
        let indent: usize = raw.chars().take_while(|&c| c == ' ' || c == '\t').map(|c| if c == '\t' { 2 } else { 1 }).sum();
        let level = indent / 2;
        let t = raw.trim();
        if let Some(rest) = ["- ", "* ", "+ "].iter().find_map(|mark| t.strip_prefix(mark)) {
            for (mark, done) in [("[ ] ", false), ("[x] ", true), ("[X] ", true)] {
                if let Some(task) = rest.strip_prefix(mark) {
                    return Some((MarkdownKind::Task { level, done }, task));
                }
            }
            return Some((MarkdownKind::Bullet { level }, rest));
        }
        let after = t.trim_start_matches(char::is_numeric);
        let digits = &t[..t.len() - after.len()];
        if (1..=3).contains(&digits.chars().count()) {
            let item = after.strip_prefix(". ").or_else(|| after.strip_prefix(") "))?;
            return Some((MarkdownKind::Numbered { level, number: digits.to_string() }, item));
        }
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use MarkdownKind as K;

    fn kinds(s: &str) -> Vec<K> {
        MarkdownBlocks::parse(s).into_iter().map(|b| b.kind).collect()
    }

    #[test]
    fn headings_go_six_deep_and_a_hash_without_a_space_is_text() {
        let b = MarkdownBlocks::parse("# A\n#### architecture\n###### deep ##\n#3557 floor\n####### seven");
        assert_eq!(
            b.iter().map(|b| b.kind.clone()).collect::<Vec<_>>(),
            [K::Heading { level: 1 }, K::Heading { level: 4 }, K::Heading { level: 6 }, K::Para]
        );
        assert_eq!(b[1].text, "architecture");
        assert_eq!(b[2].text, "deep");
        assert_eq!(b[3].text, "#3557 floor ####### seven");
    }

    #[test]
    fn a_mermaid_fence_is_a_diagram_and_other_fences_are_code() {
        let b = MarkdownBlocks::parse("```mermaid\nflowchart LR\n  A --> B\n```\n```rust\nfn a() {}\n```\n~~~\nplain\n~~~");
        assert_eq!(
            b.iter().map(|b| b.kind.clone()).collect::<Vec<_>>(),
            [K::Mermaid, K::Code { language: "rust".into() }, K::Code { language: String::new() }]
        );
        assert_eq!(b[0].text, "flowchart LR\n  A --> B");
        assert_eq!(kinds("```mermaid\ngraph TD"), [K::Mermaid]);
    }

    #[test]
    fn lists_nest_number_and_tick() {
        let b = MarkdownBlocks::parse("- one\n  - two\n    continued\n1. first\n2) second\n- [ ] todo\n- [x] done");
        assert_eq!(
            b.iter().map(|b| b.kind.clone()).collect::<Vec<_>>(),
            [
                K::Bullet { level: 0 },
                K::Bullet { level: 1 },
                K::Numbered { level: 0, number: "1".into() },
                K::Numbered { level: 0, number: "2".into() },
                K::Task { level: 0, done: false },
                K::Task { level: 0, done: true },
            ]
        );
        assert_eq!(b[1].text, "two continued");
    }

    #[test]
    fn tables_quotes_rules_and_comments() {
        let b = MarkdownBlocks::parse(
            "<!-- fill this in\nplease -->\n| a | b |\n|---|:-:|\n| 1 | 2 |\n\n> quoted\n> more\n\n---\nline one\nline two",
        );
        let table = K::Table { header: vec!["a".into(), "b".into()], rows: vec![vec!["1".into(), "2".into()]] };
        assert_eq!(b.iter().map(|b| b.kind.clone()).collect::<Vec<_>>(), [table, K::Quote, K::Rule, K::Para]);
        assert_eq!(b[1].text, "quoted more");
        assert_eq!(b[3].text, "line one line two");
        assert_eq!(kinds("| not a table |"), [K::Para]);
    }
}
