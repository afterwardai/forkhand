//! Port of `WikiVault.swift`. The wiki is kept as an Obsidian vault: a folder of Markdown notes that Obsidian opens as it is, and
//! that an agent can read with nothing but a file tool. It follows the conventions of a hand-kept vault: a numbered folder per
//! section (`10 - Core Architecture`), numbered notes inside it so the order is the reading order, YAML properties at the top of
//! each note, `[[wikilinks]]` between notes, and a README that indexes the lot. The vault is the source of truth: the app writes
//! it after a build and draws its Wiki page from what is in it, so a note edited or added in Obsidian shows up here.

use std::collections::{HashMap, HashSet};
use std::io;
use std::path::{Path, PathBuf};
use std::sync::LazyLock;

use chrono::{DateTime, Local, Utc};
use regex::{Captures, Regex};
use serde::{Deserialize, Serialize};

use crate::jobs_write::{File as PageFile, Source, WikiPage};
use crate::swift_json::write_atomic;
use crate::text::encode_path;

/// A note: its path relative to the vault, with forward slashes, and its text.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct File {
    pub path: String,
    pub text: String,
}

impl File {
    pub fn new(path: impl Into<String>, text: impl Into<String>) -> Self {
        Self { path: path.into(), text: text.into() }
    }
}

/// A note's properties, its list properties and the rest of it.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Note {
    pub props: HashMap<String, String>,
    pub lists: HashMap<String, Vec<String>>,
    pub body: String,
}

const RELATED_HEADING: &str = "## Related pages";

static CITE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"\[([^\[\]\s()]+(?::\d+(?:-\d+)?)?)\]\(\)").expect("fixed pattern"));
static LINKED: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"\[([^\[\]\s()]+(?::\d+(?:-\d+)?)?)\]\((https?://[^)\s]+)\)").expect("fixed pattern"));

fn quote(s: &str) -> String {
    format!("\"{}\"", s.replace('\\', "\\\\").replace('"', "\\\"").replace('\n', " "))
}

fn unquote(v: &str) -> String {
    let s = v.trim();
    if let Some(inside) = s.strip_prefix('"').and_then(|s| s.strip_suffix('"')) {
        return inside.replace("\\\"", "\"").replace("\\\\", "\\");
    }
    s.strip_prefix('\'').and_then(|s| s.strip_suffix('\'')).unwrap_or(s).to_string()
}

/// A citation's path and line part, when the label looks like a file.
fn cited(label: &str) -> Option<(&str, Option<&str>)> {
    let mut parts = label.splitn(2, ':').filter(|p| !p.is_empty());
    let path = parts.next().filter(|p| p.contains('.') || p.contains('/'))?;
    Some((path, parts.next()))
}

/// The citations a note carries. They were checked against the repository when the note was written, so here they are only read.
fn sources(markdown: &str) -> Vec<Source> {
    let mut seen = HashSet::new();
    let mut out = Vec::new();
    for m in CITE.captures_iter(markdown) {
        let Some((path, range)) = cited(&m[1]) else { continue };
        let lines: Vec<i64> = range.unwrap_or("").split('-').filter_map(|n| n.parse().ok()).collect();
        let source = Source {
            path: path.into(),
            start: lines.first().copied(),
            end: if lines.len() == 2 { Some(lines[1]) } else { None },
        };
        if seen.insert(format!("{path}:{}-{}", source.start.unwrap_or(0), source.end.unwrap_or(0))) {
            out.push(source);
        }
    }
    out
}

/// `[[folder/01 - Note|Shown]]` reads as "Shown" outside Obsidian, and `[[Note]]` as "Note".
fn wikilinks_to_text(s: &str) -> String {
    let mut out = String::new();
    let mut rest = s;
    while let Some((before, after)) = rest.split_once("[[") {
        let Some((inner, tail)) = after.split_once("]]") else { break };
        out.push_str(before);
        let shown: Vec<&str> = inner.splitn(2, '|').filter(|p| !p.is_empty()).collect();
        match shown.as_slice() {
            [_, text] => out.push_str(text),
            _ => out.push_str(&WikiVault::unnumbered(inner.rsplit('/').find(|p| !p.is_empty()).unwrap_or(inner))),
        }
        rest = tail;
    }
    out + rest
}

/// The titles listed under "Related pages", and the body without that list.
fn related_pages(body: &str) -> (Vec<String>, String) {
    let heading = format!("\n{RELATED_HEADING}");
    let Some(at) = body.rfind(&heading) else { return (Vec::new(), body.into()) };
    let tail = &body[at + heading.len()..];
    if tail.contains("\n## ") {
        return (Vec::new(), body.into());
    }
    let related = tail
        .split('\n')
        .filter_map(|line| line.split_once("[[")?.1.split_once("]]"))
        .map(|(inner, _)| match inner.splitn(2, '|').filter(|p| !p.is_empty()).last() {
            Some(shown) => WikiVault::unnumbered(shown.rsplit('/').find(|p| !p.is_empty()).unwrap_or(shown)),
            None => inner.into(),
        })
        .collect();
    (related, body[..at].trim().into())
}

/// Every `.md` file under `dir`, hidden entries and symlinked folders left out, and every folder seen.
fn walk(dir: &Path, notes: &mut Vec<PathBuf>, folders: &mut Vec<PathBuf>) {
    let Ok(entries) = std::fs::read_dir(dir) else { return };
    let mut entries: Vec<_> = entries.filter_map(Result::ok).collect();
    entries.sort_by_key(std::fs::DirEntry::file_name);
    for entry in entries {
        if entry.file_name().to_string_lossy().starts_with('.') {
            continue;
        }
        let path = entry.path();
        if entry.file_type().is_ok_and(|t| t.is_dir()) {
            folders.push(path.clone());
            walk(&path, notes, folders);
        } else if path.extension().is_some_and(|e| e == "md") {
            notes.push(path);
        }
    }
}

pub struct WikiVault;

impl WikiVault {
    pub const INDEX_NAME: &'static str = "README.md";

    /// A title made safe as a file or folder name: no characters a file system or a wikilink trips on.
    pub fn safe(title: &str) -> String {
        let mut s = title.replace(['/'], " - ").replace('\\', "").replace(':', " - ");
        s = s.replace(['|', '#', '^', '[', ']', '*', '?', '"', '<', '>'], "").replace('\n', " ");
        while s.contains("  ") {
            s = s.replace("  ", " ");
        }
        let s = s.trim_matches([' ', '.']);
        if s.is_empty() {
            "Untitled".into()
        } else {
            s.chars().take(90).collect()
        }
    }

    pub fn numbered(n: usize, title: &str) -> String {
        format!("{:02} - {}", n.min(99), Self::safe(title))
    }

    /// "10 - Core Architecture" → "Core Architecture". A name with no number is returned as it is.
    pub fn unnumbered(name: &str) -> String {
        let rest = name.trim_start_matches(char::is_numeric);
        let digits = name[..name.len() - rest.len()].chars().count();
        if digits == 0 || digits > 3 {
            return name.into();
        }
        [" - ", " – ", ". ", "-", "_", " "].iter().find_map(|sep| rest.strip_prefix(sep)).unwrap_or(name).into()
    }

    /// Where each page lives, in order: sections become numbered folders in the order they first appear, pages numbered notes
    /// inside them.
    pub fn paths(pages: &[WikiPage]) -> Vec<String> {
        let mut sections: Vec<&str> = Vec::new();
        for p in pages {
            if !p.group.is_empty() && !sections.contains(&p.group.as_str()) {
                sections.push(&p.group);
            }
        }
        // Folders are numbered in tens, as a hand-kept vault does, so one can be slotted in between later.
        let step = if sections.len() > 9 { (99 / sections.len()).max(1) } else { 10 };
        let mut counters: HashMap<&str, usize> = HashMap::new();
        pages
            .iter()
            .map(|p| {
                let n = counters.entry(&p.group).or_default();
                let note = format!("{}.md", Self::numbered(*n, &p.title));
                *n += 1;
                match sections.iter().position(|s| *s == p.group) {
                    Some(i) => format!("{}/{note}", Self::numbered(i * step, &p.group)),
                    None => note,
                }
            })
            .collect()
    }

    /// Reads the simple YAML this vault writes: `key: value`, quoted strings, and lists as `  - item` lines or `[a, b]`.
    pub fn split(text: &str) -> Note {
        let t = text.replace("\r\n", "\n");
        let parts = t.strip_prefix("---\n").and_then(|rest| rest.split_once("\n---"));
        let Some((head, body)) = parts else { return Note { body: text.into(), ..Note::default() } };
        let mut note = Note { body: body.strip_prefix('\n').unwrap_or(body).into(), ..Note::default() };
        let mut current: Option<String> = None;
        for line in head.split('\n').filter(|l| !l.is_empty()) {
            if let (Some(item), Some(key)) = (line.trim().strip_prefix("- "), &current) {
                note.lists.entry(key.clone()).or_default().push(unquote(item));
                continue;
            }
            let Some((key, value)) = line.split_once(':').filter(|_| !line.starts_with(' ')) else { continue };
            let (key, value) = (key.trim().to_string(), value.trim());
            current = Some(key.clone());
            if value.is_empty() {
                continue;
            }
            match value.strip_prefix('[').and_then(|v| v.strip_suffix(']')) {
                Some(list) => {
                    let items = list.split(',').filter(|i| !i.is_empty()).map(unquote).filter(|i| !i.is_empty()).collect();
                    note.lists.insert(key, items);
                }
                None => {
                    note.props.insert(key, unquote(value));
                }
            }
        }
        note
    }

    /// In the vault a citation is a real link to the lines on the web, so it can be followed from Obsidian. `[a/b.rs:3-9]()`
    /// becomes `[a/b.rs:3-9](https://…/a/b.rs#L3-L9)`. Without a web address for the repository it is left as it is.
    pub fn link_citations(markdown: &str, base: Option<&str>) -> String {
        let Some(base) = base.filter(|b| !b.is_empty()) else { return markdown.into() };
        CITE.replace_all(markdown, |m: &Captures| {
            let Some((path, range)) = cited(&m[1]) else { return m[0].to_string() };
            let mut url = format!("{base}{}", encode_path(path));
            let lines: Vec<&str> = range.unwrap_or("").split('-').filter(|n| !n.is_empty()).collect();
            if let Some(first) = lines.first() {
                url.push_str(&format!("#L{first}"));
                if let [_, last] = lines.as_slice() {
                    url.push_str(&format!("-L{last}"));
                }
            }
            format!("[{}]({url})", &m[1])
        })
        .into_owned()
    }

    /// The reverse: links that point into the repository's own files on the web go back to the empty form the app checks and
    /// draws as chips.
    pub fn unlink_citations(markdown: &str, base: Option<&str>) -> String {
        let Some(base) = base.filter(|b| !b.is_empty()) else { return markdown.into() };
        LINKED
            .replace_all(markdown, |m: &Captures| {
                if m[2].starts_with(base) {
                    format!("[{}]()", &m[1])
                } else {
                    m[0].to_string()
                }
            })
            .into_owned()
    }

    /// The vault's files for these pages: one note each, and the index. `date` is now in Swift unless the caller says otherwise.
    pub fn files(pages: &[WikiPage], repo: &str, model: Option<&str>, date: DateTime<Utc>) -> Vec<File> {
        let paths = Self::paths(pages);
        let stem = |path: &str| path.strip_suffix(".md").unwrap_or(path).to_string();
        let mut link: HashMap<&str, String> = HashMap::new();
        for (p, path) in pages.iter().zip(&paths) {
            link.entry(&p.title).or_insert_with(|| stem(path));
        }
        let day = date.with_timezone(&Local).format("%Y-%m-%d").to_string();
        let mut out = Vec::new();
        for (i, p) in pages.iter().enumerate() {
            let mut head = vec!["---".to_string(), format!("title: {}", quote(&p.title))];
            if let Some(kind) = &p.kind {
                head.push(format!("kind: {kind}"));
            }
            if let Some(importance) = &p.importance {
                head.push(format!("importance: {importance}"));
            }
            let about = p.about.as_deref().unwrap_or(&p.summary);
            if !about.is_empty() {
                head.push(format!("about: {}", quote(about)));
            }
            head.push(format!("order: {i}"));
            let tags: Vec<&str> = std::iter::once("wiki").chain(p.kind.as_deref()).collect();
            head.push(format!("tags: [{}]", tags.join(", ")));
            if let Some(base) = &p.source_base {
                head.push(format!("source_base: {}", quote(base)));
            }
            if !p.files.is_empty() {
                head.push("files:".into());
                head.extend(p.files.iter().take(40).map(|f| format!("  - {}", quote(&f.path))));
            }
            head.extend(["generated: true".into(), format!("updated: {day}"), "---".into(), String::new()]);
            let mut body = Self::link_citations(&p.body(), p.source_base.as_deref());
            if !body.starts_with("# ") {
                body = format!("# {}\n\n{body}", p.title);
            }
            let related: Vec<String> =
                p.related.iter().filter_map(|t| link.get(t.as_str()).map(|l| format!("- [[{l}|{t}]]"))).collect();
            if !related.is_empty() {
                body.push_str(&format!("\n\n{RELATED_HEADING}\n\n{}", related.join("\n")));
            }
            out.push(File::new(paths[i].clone(), format!("{}{}\n", head.join("\n"), body.trim())));
        }
        // The index: every section and its notes, as links, the way a vault's front page lists its topics.
        let by = model.map(|m| format!(" by {}", m.replace("cc.anthropic/", ""))).unwrap_or_default();
        let mut index = vec![
            "---".to_string(),
            format!("title: {}", quote(&format!("{repo} wiki"))),
            "tags: [wiki, index]".into(),
            "generated: true".into(),
            "index: true".into(),
            format!("updated: {day}"),
            "---".into(),
            String::new(),
            format!("# {repo} wiki"),
            String::new(),
            format!("Written from the code{by} on {day}. Open this folder in Obsidian as a vault, or read the notes as plain Markdown."),
            String::new(),
        ];
        let mut last: Option<&str> = None;
        for (i, p) in pages.iter().enumerate() {
            if last != Some(&p.group) {
                let heading = if p.group.is_empty() { "## Start here".into() } else { format!("## {}", p.group) };
                index.extend([String::new(), heading, String::new()]);
                last = Some(&p.group);
            }
            let about = p.about.as_deref().unwrap_or(&p.summary);
            let said = if about.is_empty() { String::new() } else { format!(": {about}") };
            index.push(format!("- [[{}|{}]]{said}", stem(&paths[i]), p.title));
        }
        out.push(File::new(Self::INDEX_NAME, index.join("\n") + "\n"));
        out
    }

    /// The pages in a vault, in path order, which is the order the numbers give. Notes someone added by hand are pages too.
    pub fn pages(files: &[File]) -> Vec<WikiPage> {
        fn key(path: &str) -> Vec<String> {
            path.to_lowercase().split('/').filter(|p| !p.is_empty()).map(String::from).collect()
        }
        let mut notes: Vec<&File> = files
            .iter()
            .filter(|f| f.path.ends_with(".md") && !f.path.split('/').any(|p| p.starts_with('.')))
            .collect();
        notes.sort_by_key(|f| key(&f.path));
        let mut out = Vec::new();
        for f in notes {
            let note = Self::split(&f.text);
            let is = |k: &str| note.props.get(k).is_some_and(|v| v == "true");
            if is("index") || (f.path == Self::INDEX_NAME && is("generated")) {
                continue;
            }
            let parts: Vec<&str> = f.path.split('/').filter(|p| !p.is_empty()).collect();
            let Some((file, folders)) = parts.split_last() else { continue };
            let name = file.strip_suffix(".md").unwrap_or(file);
            let folder: Vec<String> = folders.iter().map(|p| Self::unnumbered(p)).collect();
            let body = note.body.trim();
            // The note's own first heading is its title when the properties don't give one.
            let heading = body.strip_prefix("# ").map(|b| b.split('\n').next().unwrap_or("").trim().to_string());
            let title = note.props.get("title").cloned().or(heading).unwrap_or_else(|| Self::unnumbered(name));
            let (related, body) = related_pages(body);
            let mut page = WikiPage::new(folder.join(" / "), title);
            let base = note.props.get("source_base").cloned();
            let markdown = wikilinks_to_text(&Self::unlink_citations(&body, base.as_deref()));
            page.about = note.props.get("about").cloned();
            page.summary = page.about.clone().unwrap_or_default();
            page.kind = note.props.get("kind").cloned();
            page.importance = note.props.get("importance").cloned();
            page.source_base = base;
            let listed = note.lists.get("files").cloned().unwrap_or_default();
            page.files = listed.into_iter().map(|path| PageFile { path, role: String::new() }).collect();
            page.related = related;
            page.sources = Some(sources(&markdown));
            page.markdown = Some(markdown);
            out.push(page);
        }
        out
    }

    pub fn read(dir: &Path) -> Vec<File> {
        let (mut notes, mut folders) = (Vec::new(), Vec::new());
        walk(dir, &mut notes, &mut folders);
        notes
            .into_iter()
            .filter_map(|path| {
                let relative: Vec<String> =
                    path.strip_prefix(dir).ok()?.components().map(|c| c.as_os_str().to_string_lossy().into_owned()).collect();
                Some(File::new(relative.join("/"), std::fs::read_to_string(&path).ok()?))
            })
            .collect()
    }

    /// Writes the vault. Notes this app generated before and no longer has are removed, so a renamed page doesn't linger; notes
    /// without the `generated: true` property are someone's own and are never touched.
    pub fn write(files: &[File], dir: &Path) -> io::Result<()> {
        std::fs::create_dir_all(dir)?;
        let keep: HashSet<&str> = files.iter().map(|f| f.path.as_str()).collect();
        for old in Self::read(dir) {
            if !keep.contains(old.path.as_str()) && Self::split(&old.text).props.get("generated").is_some_and(|v| v == "true") {
                let _ = std::fs::remove_file(dir.join(&old.path));
            }
        }
        for f in files {
            let path = dir.join(&f.path);
            if let Some(parent) = path.parent() {
                std::fs::create_dir_all(parent)?;
            }
            write_atomic(&path, f.text.as_bytes())?;
        }
        // Folders left with nothing in them go too; `remove_dir` refuses one that still holds something.
        let (mut notes, mut folders) = (Vec::new(), Vec::new());
        walk(dir, &mut notes, &mut folders);
        folders.sort_by_key(|f| std::cmp::Reverse(f.as_os_str().len()));
        for folder in folders {
            let _ = std::fs::remove_dir(folder);
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use chrono::TimeZone;

    use super::*;

    fn page(group: &str, title: &str, markdown: &str, kind: &str) -> WikiPage {
        let mut p = WikiPage::new(group, title);
        p.markdown = Some(markdown.into());
        p.kind = Some(kind.into());
        p
    }

    fn sample() -> Vec<WikiPage> {
        let mut a = page("Project", "Overview", "# Overview\n\nWhat it is.\nSources: [README.md:1-9]()", "project");
        a.about = Some("The front page.".into());
        a.source_base = Some("https://github.com/o/r/blob/abc/".into());
        a.related = vec!["Order engine: matching".into()];
        a.files = vec![PageFile { path: "README.md".into(), role: String::new() }];
        let b = page("Project", "Working in This Repository", "# Working in This Repository\n\nRun `make test`.", "guide");
        let mut c = page(
            "Core Architecture",
            "Order engine: matching",
            "# Order engine: matching\n\n```mermaid\nflowchart TD\n A-->B\n```",
            "technical",
        );
        c.importance = Some("high".into());
        vec![a, b, c]
    }

    fn titles(pages: &[WikiPage]) -> Vec<&str> {
        pages.iter().map(|p| p.title.as_str()).collect()
    }

    #[test]
    fn pages_become_numbered_notes_in_numbered_folders() {
        let when = Utc.timestamp_opt(1_800_000_000, 0).unwrap();
        let files = WikiVault::files(&sample(), "acme", Some("cc.anthropic/sonnet-5-5"), when);
        assert_eq!(
            files.iter().map(|f| f.path.as_str()).collect::<Vec<_>>(),
            [
                "00 - Project/00 - Overview.md",
                "00 - Project/01 - Working in This Repository.md",
                "10 - Core Architecture/00 - Order engine - matching.md",
                "README.md"
            ]
        );
        let first = &files[0].text;
        assert!(first.starts_with("---\ntitle: \"Overview\"\nkind: project\n"));
        assert!(first.contains("tags: [wiki, project]") && first.contains("generated: true"));
        assert!(first.contains("files:\n  - \"README.md\""));
        // A citation is a real link in the vault.
        assert!(first.contains("[README.md:1-9](https://github.com/o/r/blob/abc/README.md#L1-L9)"));
        assert!(first.contains("## Related pages\n\n- [[10 - Core Architecture/00 - Order engine - matching|Order engine: matching]]"));
        let index = &files[3].text;
        assert!(index.contains("index: true"));
        assert!(index.contains("## Project\n\n- [[00 - Project/00 - Overview|Overview]]: The front page."));
        assert!(index.contains("by sonnet-5-5"));
    }

    #[test]
    fn a_vault_reads_back_as_the_same_pages() {
        let pages = sample();
        let mut files = WikiVault::files(&pages, "acme", None, Utc::now());
        files.reverse();
        let back = WikiVault::pages(&files);
        assert_eq!(titles(&back), ["Overview", "Working in This Repository", "Order engine: matching"]);
        assert_eq!(back.iter().map(|p| p.group.as_str()).collect::<Vec<_>>(), ["Project", "Project", "Core Architecture"]);
        assert_eq!(back.iter().map(|p| p.kind.as_deref().unwrap()).collect::<Vec<_>>(), ["project", "guide", "technical"]);
        assert_eq!(back[0].markdown, pages[0].markdown); // the link is taken back out
        assert_eq!(back[0].related, ["Order engine: matching"]);
        assert_eq!(back[0].files[0].path, "README.md");
        assert_eq!(back[0].sources.as_ref().unwrap()[0].path, "README.md");
        assert_eq!(back[0].about.as_deref(), Some("The front page."));
        assert_eq!(back[2].importance.as_deref(), Some("high"));
        assert!(back[2].markdown.as_ref().unwrap().contains("```mermaid"));
    }

    #[test]
    fn notes_written_by_hand_are_pages_too() {
        let files = [
            File::new("20 - Notes/05 - My own note.md", "Some thoughts on [[10 - Core/00 - Engine|the engine]] and [[Glossary]]."),
            File::new("20 - Notes/01 - Titled.md", "---\ntitle: 'A title'\ntags:\n  - x\n  - y\n---\n# Heading\n\nText."),
            File::new(".obsidian/notes.md", "hidden"),
            File::new("README.md", "---\nindex: true\n---\nindex"),
        ];
        let pages = WikiVault::pages(&files);
        assert_eq!(titles(&pages), ["A title", "My own note"]);
        assert_eq!(pages[1].group, "Notes");
        assert_eq!(pages[1].markdown.as_deref(), Some("Some thoughts on the engine and Glossary."));
        assert!(pages[1].kind.is_none());
        let note = WikiVault::split(&files[1].text);
        assert_eq!(note.props["title"], "A title");
        assert_eq!(note.lists["tags"], ["x", "y"]);
        assert_eq!(note.body, "# Heading\n\nText.");
        assert_eq!(WikiVault::split("no properties").body, "no properties");
    }

    #[test]
    fn names_are_safe_and_numbers_come_off() {
        assert_eq!(WikiVault::safe("A/B: what? [x]"), "A - B - what x");
        assert_eq!(WikiVault::safe("  "), "Untitled");
        assert_eq!(WikiVault::unnumbered("10 - Core Architecture"), "Core Architecture");
        assert_eq!(WikiVault::unnumbered("99 - Glossary"), "Glossary");
        assert_eq!(WikiVault::unnumbered("Plain"), "Plain");
        assert_eq!(WikiVault::unnumbered("2024 review"), "2024 review");
        assert_eq!(WikiVault::link_citations("[a.rs:3]()", None), "[a.rs:3]()");
        assert_eq!(
            WikiVault::unlink_citations("[a.rs:3](https://x/a.rs#L3) and [docs](https://other.com/a.md)", Some("https://x/")),
            "[a.rs:3]() and [docs](https://other.com/a.md)"
        );
    }

    #[test]
    fn writing_replaces_generated_notes_and_leaves_yours() {
        let dir = tempfile::tempdir().unwrap();
        let vault = dir.path();
        WikiVault::write(&WikiVault::files(&sample(), "r", None, Utc::now()), vault).unwrap();
        std::fs::write(vault.join("00 - Project/50 - Mine.md"), "my note").unwrap();
        let mut fewer = sample();
        fewer.pop();
        WikiVault::write(&WikiVault::files(&fewer, "r", None, Utc::now()), vault).unwrap();
        let mut paths: Vec<String> = WikiVault::read(vault).into_iter().map(|f| f.path).collect();
        paths.sort();
        assert_eq!(
            paths,
            ["00 - Project/00 - Overview.md", "00 - Project/01 - Working in This Repository.md", "00 - Project/50 - Mine.md", "README.md"]
        );
        assert!(!vault.join("10 - Core Architecture").exists()); // the emptied folder is gone
        assert_eq!(titles(&WikiVault::pages(&WikiVault::read(vault))), ["Overview", "Working in This Repository", "Mine"]);
    }
}
