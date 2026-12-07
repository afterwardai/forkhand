//! Port of `WikiDeep.swift`. The wiki is built the way deepwiki-open builds one: first decide the structure (sections and
//! pages, each with the files it must be written from), then write every page as Markdown that cites its sources by file and
//! line, with diagrams and tables, then check each citation against the repository. Where deepwiki retrieves code through an
//! embedding index, our agents read and search the checkout directly, which needs no index.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::Path;
use std::sync::LazyLock;

use regex::{Captures, Regex};
use serde::Serialize;
use serde_json::Value;

use crate::agent_scan::{AgentScanError, ScanProvider};
use crate::jobs::{EventSink, JobPrompts, Prompt};
use crate::jobs_write::{File, Source, WikiPage};
use crate::pr_report::JSONText;
use crate::process::CancelToken;
use crate::text::{fill, json_objects, json_strings, last_path_component, plural, Object};
use crate::wiki_build::{
    extension, language, side_by_side, unique, Built, Module, RepoInventory, WikiBuilder, WikiRun,
};
use crate::wiki_site::WikiSite;

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Page {
    pub id: String,
    pub title: String,
    pub about: String,
    /// high, medium or low
    pub importance: String,
    pub files: Vec<String>,
    /// Page ids.
    pub related: Vec<String>,
    /// Section title, "" for none.
    pub section: String,
    /// What sort of page it is, which decides how it is written: "project" for a page about the project as a whole (what it is
    /// for, its ideas and principles), "guide" for the briefing a coding agent or a new engineer works from, "technical" for how
    /// a part works.
    pub kind: String,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WikiStructure {
    pub title: String,
    pub description: String,
    /// Section titles, in order.
    pub sections: Vec<String>,
    pub pages: Vec<Page>,
}

/// A string field, trimmed and cut to `n` characters.
fn field(o: &Object, key: &str, n: usize) -> String {
    o.get(key).and_then(Value::as_str).unwrap_or("").trim().chars().take(n).collect()
}

/// `as? [String]` of the first key that holds one.
fn list_of(o: &Object, keys: [&str; 2]) -> Vec<String> {
    keys.iter()
        .find(|k| o.get(**k).and_then(Value::as_array).is_some_and(|a| a.iter().all(Value::is_string)))
        .map(|k| json_strings(o, k))
        .unwrap_or_default()
}

const SECTION_MORE: &str = "More packages";

impl WikiStructure {
    /// Reads the planner's answer. Pages with no title are dropped, ids are made unique, and nothing else is trusted yet: files
    /// are checked later.
    pub fn parse(text: &str) -> Result<WikiStructure, AgentScanError> {
        let invalid = || AgentScanError::BadOutput("the wiki structure wasn't valid JSON".into());
        let o = JSONText::object(text).ok_or_else(invalid)?;
        let is_pages = o.get("pages").and_then(Value::as_array).is_some_and(|a| a.iter().all(Value::is_object));
        if !is_pages {
            return Err(invalid());
        }
        let mut out = WikiStructure { title: field(&o, "title", 120), description: field(&o, "description", 400), ..Default::default() };
        let mut section_of = HashMap::new();
        for section in json_objects(&o, "sections") {
            let title = field(section, "title", 60);
            if title.is_empty() {
                continue;
            }
            if !out.sections.contains(&title) {
                out.sections.push(title.clone());
            }
            for id in json_strings(section, "pages") {
                section_of.insert(id, title.clone());
            }
        }
        let mut seen = HashSet::new();
        for (i, p) in json_objects(&o, "pages").into_iter().take(64).enumerate() {
            let title = field(p, "title", 90);
            if title.is_empty() {
                continue;
            }
            let mut id = field(p, "id", 40);
            if id.is_empty() {
                id = format!("page-{}", i + 1);
            }
            if !seen.insert(id.clone()) {
                continue;
            }
            let importance = field(p, "importance", 10).to_lowercase();
            let section = section_of.get(&id).cloned().unwrap_or_else(|| field(p, "section", 60));
            if !section.is_empty() && !out.sections.contains(&section) {
                out.sections.push(section.clone());
            }
            let kind = field(p, "kind", 12).to_lowercase();
            out.pages.push(Page {
                id,
                title,
                about: field(p, "description", 400),
                importance: if ["high", "medium", "low"].contains(&importance.as_str()) { importance } else { "medium".into() },
                files: list_of(p, ["relevant_files", "files"]).iter().take(24).map(|f| f.chars().take(240).collect()).collect(),
                related: list_of(p, ["related_pages", "related"]).into_iter().take(8).collect(),
                section,
                kind: if ["project", "guide", "technical"].contains(&kind.as_str()) { kind } else { "technical".into() },
            });
        }
        if out.pages.is_empty() {
            return Err(AgentScanError::BadOutput("the wiki structure had no pages".into()));
        }
        Ok(out)
    }

    /// Keeps only files that exist (an agent may drop a leading folder, so a unique suffix match counts), and returns how many
    /// were dropped.
    pub fn ground(&mut self, files: &[String]) -> usize {
        let known: HashSet<&str> = files.iter().map(String::as_str).collect();
        let mut dropped = 0;
        for page in &mut self.pages {
            let mut kept = Vec::new();
            for f in &page.files {
                let path = f.trim_matches(['.', '/', ' ']);
                if known.contains(path) {
                    kept.push(path.to_string());
                    continue;
                }
                let end = format!("/{path}");
                let mut hits = files.iter().filter(|x| x.ends_with(&end));
                match (hits.next(), hits.next()) {
                    (Some(only), None) => kept.push(only.clone()),
                    _ => dropped += 1,
                }
            }
            page.files = unique(kept);
        }
        dropped
    }

    /// The files that say what a project is and how to work in it: its README and docs, the rules written for agents, how it is
    /// built and checked. Swift's default limit is 16.
    pub fn project_files(files: &[String], limit: usize) -> Vec<String> {
        fn rank(f: &str) -> Option<u8> {
            let parts: Vec<&str> = f.split('/').filter(|s| !s.is_empty()).collect();
            let name = parts.last().copied().unwrap_or(f).to_lowercase();
            let (depth, low) = (parts.len(), f.to_lowercase());
            let name = name.as_str();
            if depth == 1 && name.starts_with("readme") {
                return Some(0);
            }
            if ["claude.md", "agents.md", "agent.md", ".cursorrules", "gemini.md"].contains(&name) {
                return Some(if depth == 1 { 1 } else { 3 });
            }
            let top = ["contributing.md", "architecture.md", "design.md", "roadmap.md", "vision.md", "security.md", "changelog.md"];
            if depth == 1 && top.contains(&name) {
                return Some(2);
            }
            if ["docs/adr", "docs/decisions", "adr/", "docs/plans", "docs/spec"].iter().any(|p| low.starts_with(p)) {
                return Some(if name.starts_with("readme") { 3 } else { 5 });
            }
            let build = [
                "makefile", "justfile", "package.json", "cargo.toml", "package.swift", "pyproject.toml", "go.mod", "taskfile.yml",
                "docker-compose.yml",
            ];
            if depth == 1 && build.contains(&name) {
                return Some(4);
            }
            if low.starts_with(".github/workflows/") {
                return Some(6);
            }
            (low.starts_with("docs/") && depth <= 2 && name.ends_with(".md")).then_some(4)
        }
        let mut ranked: Vec<(u8, &String)> = files.iter().filter_map(|f| rank(f).map(|r| (r, f))).collect();
        ranked.sort();
        ranked.into_iter().take(limit).map(|(_, f)| f.clone()).collect()
    }

    /// A wiki is also the project's own account of itself, for people and for the agents that will work in it. If the planner
    /// left out the pages that give that account, they are added: what the project is for and how it thinks, its terms, and the
    /// working guide. Returns the titles added.
    pub fn ensure_project(&mut self, files: &[String]) -> Vec<String> {
        let sources = Self::project_files(files, 16);
        if sources.is_empty() {
            return Vec::new();
        }
        let section = self.sections.first().cloned().unwrap_or_else(|| "Project".into());
        if self.sections.is_empty() {
            self.sections.push(section.clone());
        }
        let mut added: Vec<String> = Vec::new();
        // The overview is about the project.
        if let Some(first) = self.pages.first_mut().filter(|p| p.kind == "technical") {
            first.kind = "project".into();
        }
        let after = self.pages.iter().rposition(|p| p.section == section).unwrap_or(0) + 1;
        let has = |pages: &[Page], words: &[&str]| pages.iter().any(|p| words.iter().any(|w| p.title.to_lowercase().contains(w)));
        let page = |id: &str, title: &str, about: &str, kind: &str| Page {
            id: id.into(),
            title: title.into(),
            about: about.into(),
            importance: "high".into(),
            files: sources.clone(),
            related: Vec::new(),
            section: section.clone(),
            kind: kind.into(),
        };
        if !has(&self.pages, &["purpose", "principle", "philosophy", "goal", "vision", "product", "why "]) {
            let new = page(
                "project-purpose",
                "Purpose and Principles",
                "Why this project exists, who it is for, the ideas it is built on, what it deliberately does not do, and where it is heading, as its own documents and history say.",
                "project",
            );
            added.push(new.title.clone());
            self.pages.insert(self.pages.len().min(1), new);
        }
        if !has(&self.pages, &["concept", "terminology", "mental model"]) {
            let new = page(
                "project-concepts",
                "Core Concepts and Terminology",
                "The handful of ideas the rest of the code assumes you know, each tied to the type or module that implements it.",
                "project",
            );
            let at = (after + added.len()).min(self.pages.len());
            added.push(new.title.clone());
            self.pages.insert(at, new);
        }
        if !has(&self.pages, &["working in", "contribut", "development", "agent guide", "developer guide", "how to work"]) {
            let new = page(
                "project-guide",
                "Working in This Repository",
                "The briefing for an engineer or a coding agent about to change this code: how to build, test and run it, where things go, the rules and conventions, what must not be touched, and how to check a change.",
                "guide",
            );
            let at = (after + added.len()).min(self.pages.len());
            added.push(new.title.clone());
            self.pages.insert(at, new);
        }
        added
    }

    /// Packages no page was given any file from get pages of their own, so the plan covers the whole repository whatever the
    /// planner overlooked. Big ones get a page each (10 at most); the rest share pages, eight to a page.
    pub fn fill_gaps(&mut self, inv: &RepoInventory) -> Vec<String> {
        let planned: HashSet<&str> = self.pages.iter().flat_map(|p| &p.files).map(String::as_str).collect();
        let mut missing: Vec<&Module> = inv
            .modules
            .iter()
            .filter(|m| m.files.len() >= 2 && !m.files.iter().any(|f| planned.contains(f.as_str())))
            .collect();
        missing.sort_by_key(|m| std::cmp::Reverse(m.lines));
        if missing.is_empty() {
            return Vec::new();
        }
        // Entry points, then code. Swift also names each area's samples here, but type inference there drops them, so the plan
        // it makes is this one.
        fn key_files(m: &Module, n: usize) -> Vec<String> {
            let code = m.files.iter().filter(|f| language(&extension(f)).is_some());
            unique(m.entry.iter().chain(code).cloned()).into_iter().take(n).collect()
        }
        if !self.sections.iter().any(|s| s == SECTION_MORE) {
            self.sections.push(SECTION_MORE.into());
        }
        let mut added: Vec<String> = Vec::new();
        for m in missing.iter().take(10).filter(|m| m.lines >= 400) {
            let place = if m.path.is_empty() { "the root" } else { &m.path };
            self.pages.push(Page {
                id: format!("pkg-{}", WikiSite::slug(&m.name)),
                title: m.name.clone(),
                about: format!("The {} package at {place}: what it does, its interface and how it works.", m.name),
                importance: "medium".into(),
                files: key_files(m, 12),
                related: Vec::new(),
                section: SECTION_MORE.into(),
                kind: "technical".into(),
            });
            added.push(m.name.clone());
        }
        let rest: Vec<&Module> = missing.into_iter().filter(|m| !added.contains(&m.name)).collect();
        for (i, chunk) in rest.chunks(8).enumerate() {
            let names: Vec<&str> = chunk.iter().map(|m| m.name.as_str()).collect();
            self.pages.push(Page {
                id: format!("pkg-more-{}", i + 1),
                title: if rest.len() > 8 { format!("Smaller packages {}", i + 1) } else { "Smaller packages".into() },
                about: format!("Short entries for: {}. For each: its job, its entry point and who uses it.", names.join(", ")),
                importance: "low".into(),
                files: chunk.iter().flat_map(|m| key_files(m, 3)).collect(),
                related: Vec::new(),
                section: SECTION_MORE.into(),
                kind: "technical".into(),
            });
            added.extend(chunk.iter().map(|m| m.name.clone()));
        }
        added
    }
}

impl JobPrompts {
    /// A folder tree small enough to send: every folder to three levels with how many files it holds, and the top-level files.
    /// Swift's default limit is 9000 characters.
    pub fn tree(inv: &RepoInventory, limit: usize) -> String {
        let mut count: BTreeMap<String, usize> = BTreeMap::new();
        for f in &inv.all_files {
            let parts: Vec<&str> = f.split('/').filter(|s| !s.is_empty()).collect();
            for depth in (1..=3).filter(|d| parts.len() > *d) {
                *count.entry(parts[..depth].join("/")).or_default() += 1;
            }
        }
        let mut lines: Vec<String> = count
            .iter()
            .map(|(path, n)| {
                let depth = path.split('/').count() - 1;
                format!("{}{}/  ({n} files)", "  ".repeat(depth), path.rsplit('/').next().unwrap_or(path))
            })
            .collect();
        let top: Vec<&str> = inv.all_files.iter().filter(|f| !f.contains('/')).take(30).map(String::as_str).collect();
        if !top.is_empty() {
            lines.push(format!("(top level) {}", top.join(", ")));
        }
        let mut text = lines.join("\n");
        if text.chars().count() > limit {
            text = text.chars().take(limit).collect::<String>() + "\n[tree cut; list folders yourself for more]";
        }
        text
    }

    pub fn wiki_structure(repo_name: &str, inv: &RepoInventory, comprehensive: bool) -> Prompt {
        let n = inv.modules.len();
        // A wiki of this depth is many small pages under a few parents, not a few long ones.
        let range = if comprehensive {
            format!("{} to {}", (12 + n / 3).clamp(12, 28), (18 + n / 2).clamp(18, 40))
        } else {
            "5 to 8".into()
        };
        let depth = if comprehensive {
            include_str!("../assets/wiki-structure-deep.txt")
        } else {
            include_str!("../assets/wiki-structure-flat.txt")
        };
        let instructions = fill(
            include_str!("../assets/wiki-structure.txt"),
            &[repo_name, &Self::brief(inv, repo_name), &Self::tree(inv, 9000), depth, &range],
        );
        Prompt::new(instructions, "")
    }

    pub fn wiki_page(repo_name: &str, page: &Page, structure: &WikiStructure) -> Prompt {
        let others: Vec<String> =
            structure.pages.iter().filter(|p| p.id != page.id).map(|p| format!("- {}: {}", p.title, p.about)).collect();
        // The first page of a section introduces it; the pages after it in that section are its children.
        let siblings: Vec<&Page> =
            structure.pages.iter().filter(|p| !page.section.is_empty() && p.section == page.section).collect();
        let children = match siblings.split_first() {
            Some((first, rest)) if first.id == page.id => rest,
            _ => &[],
        };
        let shape = match page.kind.as_str() {
            "guide" => include_str!("../assets/wiki-page-guide.txt").to_string(),
            "project" => {
                let front = if structure.pages.first().is_some_and(|p| p.id == page.id) {
                    "- This is the wiki's front page. End with `## Key Subsystems`: one short paragraph for each section of the wiki, naming its parent page by exact title and saying what a reader will find there."
                } else {
                    ""
                };
                fill(include_str!("../assets/wiki-page-project.txt"), &[front])
            }
            _ => include_str!("../assets/wiki-page-technical.txt").to_string(),
        };
        let portal = if children.is_empty() {
            String::new()
        } else {
            let list: Vec<String> = children.iter().map(|c| format!("- {}: {}", c.title, c.about)).collect();
            fill(include_str!("../assets/wiki-page-portal.txt"), &[&list.join("\n")])
        };
        let about = if page.about.is_empty() { "what its title says" } else { &page.about };
        let files = if page.files.is_empty() {
            "(none were listed: find the files that implement this yourself)".to_string()
        } else {
            page.files.iter().map(|f| format!("- {f}")).collect::<Vec<_>>().join("\n")
        };
        let others = if others.is_empty() { "(none)".to_string() } else { others.join("\n") };
        let instructions = fill(
            include_str!("../assets/wiki-page.txt"),
            &[repo_name, &page.title, about, &files, &others, &shape, &portal, &page.title],
        );
        Prompt::new(instructions, "")
    }
}

static CITATION: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r"\[(?:Sources?:\s*)?([^\[\]\s()]+?\.[A-Za-z0-9_+-]+|[^\[\]\s()]*(?:Dockerfile|Makefile|Justfile)[^\[\]\s()]*)(?::(\d+)(?:-(\d+))?)?\]\(\)",
    )
    .expect("fixed pattern")
});

static OPENING_FENCE: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^```(?:markdown|md)?\s*\n").expect("fixed pattern"));
static OWN_FILE_LIST: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)<details>\s*<summary>\s*Relevant source files\s*</summary>[\s\S]*?</details>").expect("fixed pattern")
});
/// What a dropped citation leaves behind on its line: doubled or trailing commas, then a "Sources:" line with nothing left.
static TIDY: LazyLock<[(Regex, &str); 4]> = LazyLock::new(|| {
    [
        (r"(\]\(\))[ \t]*,(?:[ \t]*,)+", "$1,"),
        (r"(?m)^([ \t]*Sources?:)[ \t]*,[ \t]*", "$1 "),
        (r"(?m)(\]\(\))[ \t]*,[ \t]*$", "$1"),
        (r"(?m)^[ \t]*Sources?:[ \t,]*$\n?", ""),
    ]
    .map(|(pattern, with)| (Regex::new(pattern).expect("fixed pattern"), with))
});

/// A page's Markdown once its citations have been checked.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Checked {
    pub markdown: String,
    pub sources: Vec<Source>,
    pub dropped: usize,
}

/// Checks what a page says about its sources. A citation is kept only when its file exists and its lines are inside the file.
pub struct WikiMarkdown;

impl WikiMarkdown {
    /// Strips what the model wraps a page in, drops its own list of files (the app shows the checked one), and keeps only
    /// citations that are real. `line_count` returns how many lines a file has, or `None` when it doesn't exist.
    pub fn process(raw: &str, files: &[String], mut line_count: impl FnMut(&str) -> Option<usize>) -> Checked {
        let mut text = raw.trim().to_string();
        if text.starts_with("```") {
            text = OPENING_FENCE.replace(&text, "").into_owned();
            if let Some(inside) = text.strip_suffix("```") {
                text = inside.to_string();
            }
        }
        let text = OWN_FILE_LIST.replace_all(&text, "");
        let known: HashSet<&str> = files.iter().map(String::as_str).collect();
        let mut by_name: HashMap<&str, &str> = HashMap::new();
        for f in files {
            by_name.entry(last_path_component(f)).or_insert(f);
        }
        let mut sources: Vec<Source> = Vec::new();
        let mut seen = HashSet::new();
        let mut dropped = 0;
        let mut out = CITATION
            .replace_all(&text, |m: &Captures| {
                let token = m[1].trim_matches(['.', '/']);
                let number = |i: usize| m.get(i).and_then(|g| g.as_str().parse::<i64>().ok());
                let (first, mut last) = (number(2), number(3));
                // The full path, or a bare file name that names exactly one file we know.
                let path = if known.contains(token) {
                    Some(token)
                } else if token.contains('/') {
                    line_count(token).map(|_| token)
                } else {
                    by_name.get(token).copied()
                };
                let found = path.and_then(|p| line_count(p).map(|n| (p, n as i64)));
                let Some((path, lines)) = found else {
                    dropped += 1;
                    return String::new();
                };
                let mut start = first;
                // A line that isn't there: keep the file, lose the lines.
                if start.is_some_and(|s| s < 1 || s > lines) {
                    (start, last) = (None, None);
                    dropped += 1;
                }
                if let (Some(e), Some(s)) = (last, start) {
                    last = Some(e.max(s).min(lines));
                }
                let end = if start.is_none() || last == start { None } else { last };
                if seen.insert(format!("{path}:{}-{}", start.unwrap_or(0), end.unwrap_or(0))) {
                    sources.push(Source { path: path.into(), start, end });
                }
                let range = start.map_or(String::new(), |s| match end {
                    Some(e) => format!(":{s}-{e}"),
                    None => format!(":{s}"),
                });
                format!("[{path}{range}]()")
            })
            .into_owned();
        for (pattern, with) in TIDY.iter() {
            out = pattern.replace_all(&out, *with).into_owned();
        }
        Checked { markdown: out.trim().to_string(), sources, dropped }
    }
}

struct Written {
    page: Page,
    text: Option<String>,
    model: Option<String>,
    cost: f64,
}

/// Two tries at one page.
async fn write_page(run: WikiRun, page: Page, prompt: Prompt) -> Written {
    let (mut cost, mut model) = (0.0, None);
    for _ in 0..2 {
        match run.ask(&prompt, &page.title).await {
            Ok(r) => {
                cost += r.cost.unwrap_or(0.0);
                model = r.model;
                if r.text.contains('#') && r.text.chars().count() > 300 {
                    return Written { page, text: Some(r.text), model, cost };
                }
            }
            Err(AgentScanError::NoKey) => break,
            Err(_) => {}
        }
        if run.check_cancelled().is_err() {
            break;
        }
    }
    Written { page, text: None, model, cost }
}

impl WikiBuilder {
    /// Plans the structure, grounds it in the files that exist, fills what it missed, writes each page side by side, and checks
    /// every citation. `comprehensive` is true in Swift unless the caller says otherwise.
    #[allow(clippy::too_many_arguments)]
    pub async fn build_deep(
        repo: &Path,
        repo_name: &str,
        provider: &ScanProvider,
        budget_usd: f64,
        source_base: Option<&str>,
        comprehensive: bool,
        cancel: Option<CancelToken>,
        on_event: EventSink,
    ) -> Result<Built, AgentScanError> {
        let run = WikiRun { repo: repo.into(), provider: provider.clone(), budget_usd, cancel, on_event };
        let inv = RepoInventory::scan(repo, repo_name).await;
        if inv.all_files.is_empty() {
            return Err(AgentScanError::Failed("No tracked files were found in this repository.".into()));
        }
        run.say(format!(
            "Read {} files in {} packages. Deciding the wiki's structure.",
            inv.all_files.len(),
            inv.modules.len()
        ));
        let (mut cost, mut model) = (0.0, None);
        let prompt = JobPrompts::wiki_structure(repo_name, &inv, comprehensive);
        let mut attempt = 0;
        let mut plan = loop {
            let result = match run.ask(&prompt, "Structure").await {
                Ok(r) => {
                    cost += r.cost.unwrap_or(0.0);
                    model = r.model;
                    WikiStructure::parse(&r.text)
                }
                Err(e) => Err(e),
            };
            attempt += 1;
            match result {
                Ok(plan) => break plan,
                Err(AgentScanError::NoKey) => return Err(AgentScanError::NoKey),
                Err(e) if attempt == 2 => return Err(e),
                Err(_) => run.check_cancelled()?,
            }
        };
        let dropped_files = plan.ground(&inv.all_files);
        let filled = plan.fill_gaps(&inv);
        plan.ensure_project(&inv.all_files);
        let added = if filled.is_empty() {
            String::new()
        } else {
            format!(" Added pages for {} package{} the plan had left out.", filled.len(), plural(filled.len()))
        };
        run.say(format!(
            "{} pages in {} section{}.{added}",
            plan.pages.len(),
            plan.sections.len().max(1),
            plural(plan.sections.len())
        ));

        let total = plan.pages.len();
        let outs = side_by_side(
            plan.pages.clone(),
            4,
            |page| {
                let prompt = JobPrompts::wiki_page(repo_name, &page, &plan);
                write_page(run.clone(), page, prompt)
            },
            |o: &Written, n| {
                let wrote = if o.text.is_none() { "Could not write" } else { "Wrote" };
                run.say(format!("{wrote} {} ({n} of {total}).", o.page.title));
            },
        )
        .await?;
        run.check_cancelled()?;
        if !outs.iter().any(|o| o.text.is_some()) {
            return Err(AgentScanError::Failed("No agent could write a page. Check the model and key in Settings.".into()));
        }
        cost += outs.iter().map(|o| o.cost).sum::<f64>();
        model = model.or_else(|| outs.iter().find_map(|o| o.model.clone()));

        // Check every citation against the files on disk.
        let mut cache: HashMap<String, Option<usize>> = HashMap::new();
        let mut lines = |path: &str| {
            *cache.entry(path.to_string()).or_insert_with(|| {
                let text = std::fs::read_to_string(run.repo.join(path)).ok()?;
                Some(if text.is_empty() { 0 } else { text.split('\n').count() })
            })
        };
        let mut title_of: HashMap<&str, &str> = HashMap::new();
        for p in &plan.pages {
            title_of.entry(&p.id).or_insert(&p.title);
        }
        let mut pages = Vec::new();
        let mut failures = Vec::new();
        let mut dropped_citations = 0;
        // The planner's order, not the order they finished in.
        for p in &plan.pages {
            let Some(o) = outs.iter().find(|o| o.page.id == p.id) else { continue };
            let mut page = WikiPage::new(p.section.clone(), p.title.clone());
            page.about = Some(p.about.clone());
            page.importance = Some(p.importance.clone());
            page.source_base = source_base.map(String::from);
            page.kind = Some(p.kind.clone());
            page.related = p.related.iter().filter_map(|id| title_of.get(id.as_str()).map(|t| t.to_string())).collect();
            let plain = |path: &String| File { path: path.clone(), role: String::new() };
            match &o.text {
                Some(text) => {
                    let checked = WikiMarkdown::process(text, &inv.all_files, &mut lines);
                    dropped_citations += checked.dropped;
                    let cited = checked.sources.iter().map(|s| s.path.clone()).chain(p.files.clone());
                    page.files = unique(cited).iter().map(plain).collect();
                    page.markdown = Some(checked.markdown);
                    page.sources = Some(checked.sources);
                    page.summary = p.about.clone();
                }
                None => {
                    failures.push(p.title.clone());
                    page.summary =
                        "An agent did not write this page, so it lists only the files it was planned from. Refresh the wiki to try again."
                            .into();
                    page.files = p.files.iter().map(plain).collect();
                }
            }
            pages.push(page);
        }
        // Coverage: a package is covered when some page was written from, or cites, a file inside it.
        let mut titles = HashMap::new();
        for m in &inv.modules {
            let inside: HashSet<&str> = m.files.iter().map(String::as_str).collect();
            if let Some(hit) = pages.iter().find(|pg| pg.files.iter().any(|f| inside.contains(f.path.as_str()))) {
                titles.insert(m.key(), hit.title.clone());
            }
        }
        let mut coverage = Self::coverage(&inv, &pages, &titles, dropped_citations + dropped_files, &failures);
        coverage.source_base = source_base.map(String::from);
        pages.push(coverage);
        Ok(Built { pages, model, cost, failures })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn strings(list: &[&str]) -> Vec<String> {
        list.iter().map(|s| s.to_string()).collect()
    }

    fn titles(s: &WikiStructure) -> Vec<&str> {
        s.pages.iter().map(|p| p.title.as_str()).collect()
    }

    fn kinds(s: &WikiStructure) -> Vec<&str> {
        s.pages.iter().map(|p| p.kind.as_str()).collect()
    }

    fn module(name: &str, files: &[&str], lines: usize, entry: &[&str]) -> Module {
        Module {
            name: name.into(),
            path: format!("rs/{name}"),
            kind: "Rust crate".into(),
            files: strings(files),
            lines,
            entry: strings(entry),
            ..Module::default()
        }
    }

    #[test]
    fn structure_is_read_grounded_and_gap_filled() {
        let json = r#"
        {"title":"Demo","description":"A router.","sections":[{"title":"Architecture","pages":["p1"]}],
         "pages":[{"id":"p1","title":"Overview","description":"What it is.","importance":"HIGH","relevant_files":["rs/router/src/main.rs","src/lib.rs","ghost.rs","./README.md"],"related_pages":["p2"]},
                  {"id":"p2","title":"Order flow","description":"A request end to end.","section":"Core","files":["rs/router/src/main.rs"]},
                  {"id":"p1","title":"Duplicate id"},{"title":""}]}
        "#;
        let mut s = WikiStructure::parse(&format!("```json\n{json}\n```")).unwrap();
        assert_eq!(titles(&s), ["Overview", "Order flow"]);
        assert_eq!(s.sections, ["Architecture", "Core"]);
        assert_eq!(s.pages[0].section, "Architecture");
        assert_eq!(s.pages[0].importance, "high");
        assert_eq!(s.pages[1].importance, "medium");
        let files = strings(&[
            "rs/router/src/main.rs",
            "rs/book/src/lib.rs",
            "rs/book/src/book.rs",
            "rs/book/src/x.rs",
            "README.md",
            "rs/tiny/a.rs",
            "rs/tiny/b.rs",
        ]);
        assert_eq!(s.ground(&files), 1); // ghost.rs doesn't exist
        assert_eq!(s.pages[0].files, ["rs/router/src/main.rs", "rs/book/src/lib.rs", "README.md"]);
        let inv = RepoInventory {
            all_files: files,
            modules: vec![
                module("router", &["rs/router/src/main.rs"], 900, &[]),
                module("ledger", &["rs/ledger/a.rs", "rs/ledger/b.rs"], 800, &["rs/ledger/a.rs"]),
                module("tiny", &["rs/tiny/a.rs", "rs/tiny/b.rs"], 40, &[]),
            ],
            ..RepoInventory::default()
        };
        assert_eq!(s.fill_gaps(&inv), ["ledger", "tiny"]); // the plan used nothing from these two
        assert_eq!(&titles(&s)[2..], ["ledger", "Smaller packages"]);
        assert_eq!(s.sections.last().unwrap(), "More packages");
        assert_eq!(s.pages[2].files[0], "rs/ledger/a.rs");
        assert!(s.fill_gaps(&inv).is_empty()); // nothing left to fill
        assert!(WikiStructure::parse("no json").is_err());
        assert!(WikiStructure::parse(r#"{"pages":[]}"#).is_err());
    }

    #[test]
    fn citations_are_checked_against_the_repository() {
        let md = "```markdown\n<details>\n<summary>Relevant source files</summary>\n- a\n</details>\n\n# Order flow\n\nThe router quotes.\n\nSources: [rs/router/src/main.rs:10-20](), [main.rs:5](), [ghost.rs:1-2](), [rs/router/src/main.rs:900-950]()\n\nNothing real.\n\nSources: [nope.rs]()\n```";
        let files = strings(&["rs/router/src/main.rs", "rs/book/src/lib.rs"]);
        let count = |p: &str| files.iter().any(|f| f == p).then_some(100);
        let r = WikiMarkdown::process(md, &files, count);
        assert!(!r.markdown.contains("<details>") && r.markdown.starts_with("# Order flow"));
        let main = |start, end| Source { path: "rs/router/src/main.rs".into(), start, end };
        assert_eq!(r.sources, [main(Some(10), Some(20)), main(Some(5), None), main(None, None)]);
        assert_eq!(r.dropped, 3); // the missing file twice, and the lines past the end
        assert!(r.markdown.contains("[rs/router/src/main.rs:10-20](), [rs/router/src/main.rs:5]()"));
        assert!(!r.markdown.contains("ghost") && !r.markdown.contains("nope") && !r.markdown.contains("Sources: \n"));
        let tidy = WikiMarkdown::process("Sources: [ghost.rs:1](), [rs/book/src/lib.rs:2](), [ghost.rs:3]()", &files, count);
        assert_eq!(tidy.markdown, "Sources: [rs/book/src/lib.rs:2]()");
    }

    #[test]
    fn prompts_ask_for_structure_then_cited_pages() {
        let inv = RepoInventory { all_files: strings(&["a/b/c.rs", "a/d.rs", "README.md"]), ..RepoInventory::default() };
        let sp = JobPrompts::wiki_structure("demo", &inv, true).instructions;
        assert!(sp.contains("relevant_files") && sp.contains("a/  (2 files)") && sp.contains("12 to 18 pages"));
        assert!(sp.contains("Core Architecture") && sp.contains("kind \"guide\""));
        assert!(JobPrompts::wiki_structure("demo", &inv, false).instructions.contains("5 to 8 pages"));
        let page = Page {
            id: "p1".into(),
            title: "Order flow".into(),
            about: "End to end.".into(),
            importance: "high".into(),
            files: strings(&["a/d.rs"]),
            kind: "technical".into(),
            ..Page::default()
        };
        let other = Page { id: "p2".into(), title: "Glossary".into(), about: "Words.".into(), ..Page::default() };
        let structure = WikiStructure { pages: vec![page.clone(), other], ..WikiStructure::default() };
        let pp = JobPrompts::wiki_page("demo", &page, &structure).instructions;
        assert!(pp.contains("# Order flow") && pp.contains("- a/d.rs") && pp.contains("Sources: ["));
        assert!(pp.contains("flowchart TD") && pp.contains("- Glossary: Words.") && pp.contains("at least 5"));
    }

    const PROJECT: [&str; 9] = [
        "README.md",
        "CLAUDE.md",
        "Makefile",
        "docs/architecture.md",
        "docs/adr/0001-queue.md",
        ".github/workflows/ci.yml",
        "src/main.rs",
        "src/lib/README.md",
        "src/a.rs",
    ];

    #[test]
    fn the_files_that_describe_a_project_are_found_in_order() {
        let out = WikiStructure::project_files(&strings(&PROJECT), 16);
        let has = |p: &str| out.iter().any(|f| f == p);
        assert_eq!(out[0], "README.md");
        assert_eq!(out[1], "CLAUDE.md");
        assert!(has("Makefile") && has("docs/adr/0001-queue.md") && has(".github/workflows/ci.yml"));
        assert!(!has("src/main.rs") && !has("src/lib/README.md"));
        assert!(WikiStructure::project_files(&strings(&["src/a.rs"]), 16).is_empty());
    }

    #[test]
    fn a_plan_gets_its_project_pages_when_the_planner_left_them_out() {
        let files = strings(&PROJECT);
        let mut plan = WikiStructure::parse(
            r#"{"title":"T","sections":[{"title":"Overview","pages":["p1"]},{"title":"Engine","pages":["p2"]}],"pages":[{"id":"p1","title":"Overview"},{"id":"p2","title":"Order engine","kind":"technical"}]}"#,
        )
        .unwrap();
        let added = plan.ensure_project(&files);
        assert_eq!(added, ["Purpose and Principles", "Core Concepts and Terminology", "Working in This Repository"]);
        assert_eq!(
            titles(&plan),
            ["Overview", "Purpose and Principles", "Core Concepts and Terminology", "Working in This Repository", "Order engine"]
        );
        assert_eq!(kinds(&plan), ["project", "project", "project", "guide", "technical"]);
        assert_eq!(plan.pages[3].section, "Overview");
        assert_eq!(plan.pages[3].files[0], "README.md");
        assert!(plan.ensure_project(&files).is_empty()); // nothing is added twice
    }

    #[test]
    fn a_plan_that_already_has_them_is_left_alone_and_kinds_are_read() {
        let mut plan = WikiStructure::parse(
            r#"{"pages":[{"id":"a","title":"Overview","kind":"project"},{"id":"b","title":"Goals and Philosophy","kind":"project"},{"id":"c","title":"Core Concepts","kind":"PROJECT"},{"id":"d","title":"Developer Guide","kind":"guide"},{"id":"e","title":"X","kind":"weird"}]}"#,
        )
        .unwrap();
        assert_eq!(kinds(&plan), ["project", "project", "project", "guide", "technical"]);
        assert!(plan.ensure_project(&strings(&PROJECT)).is_empty());
        let mut none = WikiStructure::parse(r#"{"pages":[{"id":"a","title":"Overview"}]}"#).unwrap();
        assert!(none.ensure_project(&strings(&["src/a.rs"])).is_empty()); // nothing to write them from
    }

    #[test]
    fn each_kind_of_page_is_briefed_differently() {
        let mut plan = WikiStructure::parse(
            r#"{"sections":[{"title":"Core","pages":["p2","p3"]}],"pages":[{"id":"p1","title":"Overview","kind":"project"},{"id":"p2","title":"Engines","description":"all engines"},{"id":"p3","title":"Order engine","description":"orders"},{"id":"g","title":"Working here","kind":"guide"}]}"#,
        )
        .unwrap();
        plan.pages[0].section = String::new();
        let prompt = |i: usize| JobPrompts::wiki_page("r", &plan.pages[i], &plan).instructions;
        let (overview, parent, child, guide) = (prompt(0), prompt(1), prompt(2), prompt(3));
        assert!(overview.contains("about the PROJECT") && overview.contains("## Key Subsystems"));
        assert!(parent.contains("PARENT of a section") && parent.contains("- Order engine: orders"));
        assert!(!child.contains("PARENT of a section") && child.contains("## Purpose and Scope"));
        assert!(guide.contains("This page is a BRIEFING") && guide.contains("Never invent a command"));
        for p in [overview, parent, child, guide] {
            assert!(p.contains("Directly under each `##` heading"));
        }
    }
}
