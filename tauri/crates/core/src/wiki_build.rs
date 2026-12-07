//! Port of `WikiBuild.swift`: what is in a repository, which pages to write for it, and writing them package by package.

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::future::Future;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use regex::Regex;
use serde::Serialize;
use tokio::task::JoinSet;

use crate::agent_scan::{AgentScanError, ScanProvider};
use crate::jobs::{EventSink, JobEvent, JobEventKind, JobKind, JobPrompts, JobRunner, Prompt, RunOptions, RunResult};
use crate::jobs_write::{Fact, File, Section, WikiPage, WikiPages};
use crate::process::{CancelToken, CaptureOptions, Shell};
use crate::text::{fill, grouped, last_path_component, deleting_last_path_component, path_extension, plural};

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Area {
    pub path: String,
    pub files: usize,
    pub sample: Vec<String>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Hash, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Module {
    pub name: String,
    pub path: String,
    pub kind: String,
    pub files: Vec<String>,
    pub lines: usize,
    pub deps: Vec<String>,
    pub entry: Vec<String>,
    pub tests: Vec<String>,
    pub areas: Vec<Area>,
}

impl Module {
    /// How a plan names a module: its path and name.
    pub(crate) fn key(&self) -> String {
        format!("{}|{}", self.path, self.name)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Language {
    pub name: String,
    pub files: usize,
    pub lines: usize,
}

/// What is in the repository, worked out by the app from its tracked files before any agent runs. The wiki is planned from this,
/// so every package is covered whether or not an agent would have thought to look at it.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RepoInventory {
    pub modules: Vec<Module>,
    pub all_files: Vec<String>,
    pub unassigned: Vec<String>,
    pub docs: Vec<String>,
    pub manifests: Vec<String>,
    pub languages: Vec<Language>,
    pub total_lines: usize,
}

const SKIP_DIRS: &[&str] = &[
    "node_modules", "vendor", "target", "build", "dist", ".build", "Pods", "third_party", "__pycache__", ".git", ".github",
    ".idea", ".vscode",
];
const BINARY: &[&str] = &[
    "png", "jpg", "jpeg", "gif", "ico", "icns", "webp", "svg", "pdf", "zip", "gz", "woff", "woff2", "ttf", "otf", "mp3", "mp4",
    "mov", "wasm", "lock", "bin", "dmg", "sum",
];
const ENTRY_NAMES: &[&str] = &[
    "main.rs", "lib.rs", "main.swift", "index.ts", "index.js", "main.go", "main.py", "app.py", "__init__.py", "server.ts",
    "server.js", "mod.rs", "App.swift",
];
const MANIFESTS: &[&str] = &[
    "Cargo.toml", "package.json", "go.mod", "pyproject.toml", "setup.py", "pom.xml", "build.gradle", "build.gradle.kts",
    "Package.swift",
];

/// The language a file is written in, by its extension (lowercased).
pub(crate) fn language(ext: &str) -> Option<&'static str> {
    Some(match ext {
        "rs" => "Rust",
        "swift" => "Swift",
        "ts" | "tsx" => "TypeScript",
        "js" | "jsx" | "mjs" => "JavaScript",
        "py" => "Python",
        "go" => "Go",
        "java" => "Java",
        "kt" => "Kotlin",
        "rb" => "Ruby",
        "c" | "h" => "C",
        "cc" | "cpp" | "hpp" => "C++",
        "cs" => "C#",
        "sql" => "SQL",
        "sh" => "Shell",
        "php" => "PHP",
        "scala" => "Scala",
        "ex" | "exs" => "Elixir",
        "zig" => "Zig",
        "css" => "CSS",
        "html" => "HTML",
        "vue" => "Vue",
        "svelte" => "Svelte",
        "proto" => "Protobuf",
        "tf" => "Terraform",
        _ => return None,
    })
}

pub(crate) fn extension(path: &str) -> String {
    path_extension(path).to_lowercase()
}

fn dir(path: &str) -> String {
    let d = deleting_last_path_component(path).to_string();
    if d == "." {
        String::new()
    } else {
        d
    }
}

fn segments(path: &str) -> Vec<&str> {
    path.split('/').filter(|s| !s.is_empty()).collect()
}

/// Every double-quoted string in a text.
fn quoted(text: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut current: Option<String> = None;
    for c in text.chars() {
        if c == '"' {
            match current.take() {
                Some(done) => out.push(done),
                None => current = Some(String::new()),
            }
        } else if let Some(s) = &mut current {
            s.push(c);
        }
    }
    out
}

fn first_group(pattern: &str, text: &str) -> Option<String> {
    let re = Regex::new(pattern).ok()?;
    re.captures(text).and_then(|c| c.get(1)).map(|m| m.as_str().to_string())
}

/// The items once each, in the order first seen.
pub(crate) fn unique(items: impl IntoIterator<Item = String>) -> Vec<String> {
    let mut seen = HashSet::new();
    items.into_iter().filter(|s| seen.insert(s.clone())).collect()
}

struct Seed {
    name: String,
    path: String,
    kind: &'static str,
    deps: Vec<String>,
    tests: Vec<String>,
}

impl Seed {
    fn new(name: impl Into<String>, path: impl Into<String>, kind: &'static str, deps: Vec<String>) -> Self {
        Self { name: name.into(), path: path.into(), kind, deps, tests: Vec::new() }
    }
}

/// The packages the manifests describe.
fn seeds_from_manifests(
    manifests: &[String],
    files: &[String],
    repo_name: &str,
    read: &impl Fn(&str) -> Option<String>,
) -> Vec<Seed> {
    let mut seeds = Vec::new();
    for m in manifests {
        let (d, b) = (dir(m), last_path_component(m));
        let text = read(m).unwrap_or_default();
        let folder_name = || if d.is_empty() { repo_name.to_string() } else { last_path_component(&d).to_string() };
        match b {
            "Cargo.toml" => {
                if d.is_empty() && text.contains("[workspace]") && !text.contains("[package]") {
                    continue;
                }
                let name = first_group(r#"(?m)^name\s*=\s*"([^"]+)""#, &text).unwrap_or_else(folder_name);
                let deps = text
                    .split('\n')
                    .filter(|l| l.contains("path") && l.contains('=') && !l.starts_with('['))
                    .filter_map(|l| l.split('=').find(|p| !p.is_empty()))
                    .map(|p| p.trim().to_string())
                    .collect();
                seeds.push(Seed::new(name, d.clone(), "Rust crate", deps));
            }
            "package.json" => {
                if d.is_empty() && text.contains("\"workspaces\"") {
                    continue;
                }
                let name = first_group(r#""name"\s*:\s*"([^"]+)""#, &text).unwrap_or_else(folder_name);
                seeds.push(Seed::new(name, d.clone(), "npm package", quoted(&text)));
            }
            "go.mod" => {
                let name = text
                    .split('\n')
                    .find(|l| !l.is_empty())
                    .map(|l| l.replace("module ", "").trim().to_string())
                    .unwrap_or_else(|| last_path_component(&d).to_string());
                seeds.push(Seed::new(name, d.clone(), "Go module", Vec::new()));
            }
            "pyproject.toml" | "setup.py" => seeds.push(Seed::new(folder_name(), d.clone(), "Python package", Vec::new())),
            "pom.xml" | "build.gradle" | "build.gradle.kts" => {
                seeds.push(Seed::new(folder_name(), d.clone(), "Java/Kotlin module", Vec::new()))
            }
            "Package.swift" => {
                let under = |top: &str| if d.is_empty() { format!("{top}/") } else { format!("{d}/{top}/") };
                let (sources, tests) = (under("Sources"), under("Tests"));
                let names: BTreeSet<&str> = files
                    .iter()
                    .filter_map(|f| f.strip_prefix(&sources))
                    .filter(|rest| rest.contains('/'))
                    .filter_map(|rest| rest.split('/').find(|s| !s.is_empty()))
                    .collect();
                let test_dirs: BTreeSet<&str> = files
                    .iter()
                    .filter_map(|f| f.strip_prefix(&tests))
                    .filter_map(|rest| rest.split('/').find(|s| !s.is_empty()))
                    .collect();
                for n in names {
                    let pattern = format!(r#"name:\s*"{}"[^\]]*?dependencies:\s*\[([^\]]*)\]"#, regex::escape(n));
                    let deps = first_group(&pattern, &text).map(|list| quoted(&list)).unwrap_or_default();
                    let mut seed = Seed::new(n, format!("{sources}{n}"), "Swift target", deps);
                    seed.tests = test_dirs.iter().filter(|t| t.starts_with(n)).map(|t| format!("{tests}{t}")).collect();
                    seeds.push(seed);
                }
            }
            _ => {}
        }
    }
    seeds
}

/// No manifests: the top-level folders are the modules, and a very big one is split into its children.
fn seeds_from_folders(files: &[String]) -> Vec<Seed> {
    let mut top: BTreeMap<&str, Vec<&str>> = BTreeMap::new();
    for f in files {
        let parts = segments(f);
        if parts.len() > 1 {
            top.entry(parts[0]).or_default().push(f);
        }
    }
    let mut seeds = Vec::new();
    for (name, inside) in top.into_iter().filter(|(n, _)| !n.starts_with('.')) {
        if inside.len() > 150 {
            let kids: BTreeSet<String> = inside
                .iter()
                .map(|f| segments(f))
                .filter(|p| p.len() > 2)
                .map(|p| format!("{}/{}", p[0], p[1]))
                .collect();
            if kids.len() > 1 {
                seeds.extend(kids.into_iter().map(|k| Seed::new(k.clone(), k, "Directory", Vec::new())));
                continue;
            }
        }
        seeds.push(Seed::new(name, name, "Directory", Vec::new()));
    }
    seeds
}

fn is_test(path: &str) -> bool {
    path.contains("/tests/")
        || path.contains("/test/")
        || path.contains("__tests__")
        || path.ends_with("_test.go")
        || path.contains(".test.")
        || path.contains(".spec.")
        || path.starts_with("tests/")
}

impl RepoInventory {
    /// Builds the inventory from a file list. `read` returns a file's text (for manifests); `line_count` its number of lines.
    pub fn build(
        all: &[String],
        repo_name: &str,
        read: impl Fn(&str) -> Option<String>,
        line_count: impl Fn(&str) -> usize,
    ) -> RepoInventory {
        let mut inv = RepoInventory::default();
        let files: Vec<String> = all
            .iter()
            .filter(|p| !p.split('/').any(|s| SKIP_DIRS.contains(&s)) && !BINARY.contains(&extension(p).as_str()))
            .cloned()
            .collect();
        inv.docs = files.iter().filter(|f| matches!(extension(f).as_str(), "md" | "mdx" | "rst")).cloned().collect();
        inv.docs.sort_by(|a, b| (segments(a).len(), a).cmp(&(segments(b).len(), b)));

        let mut lines: HashMap<&str, usize> = HashMap::new();
        let mut languages: BTreeMap<&str, (usize, usize)> = BTreeMap::new();
        for f in &files {
            if let Some(name) = language(&extension(f)) {
                let n = line_count(f);
                lines.insert(f, n);
                let entry = languages.entry(name).or_default();
                entry.0 += 1;
                entry.1 += n;
            }
        }
        inv.total_lines = lines.values().sum();
        inv.languages = languages.into_iter().map(|(n, (files, lines))| Language { name: n.into(), files, lines }).collect();
        inv.languages.sort_by_key(|l| std::cmp::Reverse(l.lines));

        inv.manifests = files.iter().filter(|f| MANIFESTS.contains(&last_path_component(f))).cloned().collect();
        inv.manifests.sort();
        let mut seeds = seeds_from_manifests(&inv.manifests, &files, repo_name, &read);
        // A package.json or pyproject at the very top of a repo that has real packages is tooling, not a package: its files stay
        // with the overview.
        if seeds.len() > 1 {
            seeds.retain(|s| !(s.path.is_empty() && matches!(s.kind, "npm package" | "Python package" | "Java/Kotlin module")));
        }
        if seeds.is_empty() {
            seeds = seeds_from_folders(&files);
        }

        // Each file belongs to the deepest module that contains it.
        let mut deepest: Vec<&Seed> = seeds.iter().collect();
        deepest.sort_by_key(|s| std::cmp::Reverse(s.path.chars().count()));
        let test_owned: BTreeSet<&str> = seeds
            .iter()
            .flat_map(|s| &s.tests)
            .flat_map(|t| files.iter().filter(move |f| f.starts_with(&format!("{t}/"))))
            .map(String::as_str)
            .collect();
        let mut owned: HashMap<String, Vec<&String>> = HashMap::new();
        let mut unassigned = Vec::new();
        for f in files.iter().filter(|f| !test_owned.contains(f.as_str())) {
            match deepest.iter().find(|s| s.path.is_empty() || f.starts_with(&format!("{}/", s.path))) {
                Some(s) => owned.entry(format!("{}|{}", s.path, s.name)).or_default().push(f),
                None => unassigned.push(f.clone()),
            }
        }

        let names: HashSet<&str> = seeds.iter().map(|s| s.name.as_str()).collect();
        for s in &seeds {
            let mut inside: Vec<String> =
                owned.get(&format!("{}|{}", s.path, s.name)).map(|v| v.iter().map(|f| f.to_string()).collect()).unwrap_or_default();
            inside.sort();
            if inside.is_empty() {
                continue;
            }
            let mut groups: BTreeMap<String, Vec<String>> = BTreeMap::new();
            for f in &inside {
                let relative = if s.path.is_empty() { f.as_str() } else { f.get(s.path.len() + 1..).unwrap_or("") };
                let parts = segments(relative);
                let first = if parts.len() > 1 { parts[0] } else { "" };
                groups.entry(first.to_string()).or_default().push(f.clone());
            }
            let mut groups: Vec<(String, Vec<String>)> = groups.into_iter().collect();
            groups.sort_by_key(|g| std::cmp::Reverse(g.1.len()));
            let areas = groups
                .into_iter()
                .take(12)
                .map(|(path, found)| Area {
                    path: if path.is_empty() { "(top level)".into() } else { path },
                    files: found.len(),
                    sample: found.into_iter().take(5).collect(),
                })
                .collect();
            let separate = test_owned.iter().filter(|f| s.tests.iter().any(|t| f.starts_with(&format!("{t}/"))));
            let tests = inside.iter().filter(|f| is_test(f)).cloned().chain(separate.map(|f| f.to_string())).take(8).collect();
            let deps: BTreeSet<&String> = s.deps.iter().filter(|d| names.contains(d.as_str()) && **d != s.name).collect();
            let depth = segments(&s.path).len();
            let entry = inside
                .iter()
                .filter(|f| ENTRY_NAMES.contains(&last_path_component(f)) && segments(f).len().saturating_sub(depth) <= 3)
                .take(4)
                .cloned()
                .collect();
            inv.modules.push(Module {
                name: s.name.clone(),
                path: s.path.clone(),
                kind: s.kind.into(),
                lines: inside.iter().map(|f| lines.get(f.as_str()).copied().unwrap_or(0)).sum(),
                deps: deps.into_iter().cloned().collect(),
                entry,
                tests,
                areas,
                files: inside,
            });
        }
        inv.unassigned = unassigned;
        inv.all_files = files;
        inv
    }

    /// The inventory of a checkout: tracked files, with manifests and line counts read from disk.
    pub async fn scan(repo: &Path, repo_name: &str) -> RepoInventory {
        let listing = Shell::capture("git", &["ls-files"], repo, CaptureOptions::timeout(60)).await;
        let files: Vec<String> = listing.stdout.split('\n').filter(|l| !l.is_empty()).take(80_000).map(String::from).collect();
        let (root, name): (PathBuf, String) = (repo.to_path_buf(), repo_name.to_string());
        let task = tokio::task::spawn_blocking(move || {
            Self::build(
                &files,
                &name,
                |p| std::fs::read_to_string(root.join(p)).ok(),
                |p| {
                    let mut head = Vec::new();
                    let Ok(file) = std::fs::File::open(root.join(p)) else { return 0 };
                    if file.take(600_000).read_to_end(&mut head).is_err() {
                        return 0;
                    }
                    head.iter().filter(|b| **b == b'\n').count() + usize::from(!head.is_empty())
                },
            )
        });
        task.await.unwrap_or_default()
    }
}

/// A page to write and the modules it covers.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WikiPlanItem {
    pub group: String,
    pub title: String,
    pub modules: Vec<String>,
}

/// The pages to write for a repository: one per package that has enough in it, with the small ones grouped, so nothing is left
/// out.
pub struct WikiPlan;

impl WikiPlan {
    /// `max_pages` is 22 in Swift unless the caller says otherwise.
    pub fn items(inv: &RepoInventory, max_pages: usize) -> Vec<WikiPlanItem> {
        let mut ranked: Vec<&Module> = inv.modules.iter().collect();
        ranked.sort_by(|a, b| (b.lines, b.files.len()).cmp(&(a.lines, a.files.len())));
        let own: Vec<&Module> = ranked.iter().filter(|m| m.files.len() >= 3 && m.lines >= 150).take(max_pages).copied().collect();
        let own_keys: HashSet<String> = own.iter().map(|m| m.key()).collect();
        let mut rest: Vec<&Module> = ranked.into_iter().filter(|m| !own_keys.contains(&m.key())).collect();
        rest.sort_by(|a, b| a.path.cmp(&b.path));
        let mut items = Vec::new();
        let mut used = HashSet::new();
        for m in own {
            let mut title = m.name.clone();
            if !used.insert(title.to_lowercase()) {
                title = format!("{} ({})", m.name, m.path);
                used.insert(title.to_lowercase());
            }
            items.push(WikiPlanItem { group: "Packages".into(), title, modules: vec![m.key()] });
        }
        for (i, chunk) in rest.chunks(8).enumerate() {
            let title = if rest.len() > 8 { format!("Smaller packages {}", i + 1) } else { "Smaller packages".into() };
            items.push(WikiPlanItem { group: "Packages".into(), title, modules: chunk.iter().map(|m| m.key()).collect() });
        }
        items
    }
}

impl JobPrompts {
    /// What the app measured about a repository, in a few lines.
    pub fn brief(inv: &RepoInventory, repo_name: &str) -> String {
        let mut l = vec![format!(
            "Repository \"{repo_name}\": {} files, about {} lines of code.",
            inv.all_files.len(),
            inv.total_lines
        )];
        let languages: Vec<String> =
            inv.languages.iter().take(6).map(|g| format!("{} ({} files, {} lines)", g.name, g.files, g.lines)).collect();
        l.push(format!("Languages: {}", languages.join("; ")));
        let first = |list: &[String], n: usize| list.iter().take(n).cloned().collect::<Vec<_>>().join(", ");
        if !inv.docs.is_empty() {
            l.push(format!("Docs: {}", first(&inv.docs, 12)));
        }
        l.push(format!("Build and manifest files: {}", first(&inv.manifests, 14)));
        l.push("Packages (name, path, kind, files, lines, depends on):".into());
        let mut modules: Vec<&Module> = inv.modules.iter().collect();
        modules.sort_by_key(|m| std::cmp::Reverse(m.lines));
        for m in modules.into_iter().take(60) {
            let path = if m.path.is_empty() { "." } else { &m.path };
            let uses = if m.deps.is_empty() { String::new() } else { format!(", uses {}", m.deps.join(", ")) };
            l.push(format!("- {} at {path}: {}, {} files, {} lines{uses}", m.name, m.kind, m.files.len(), m.lines));
        }
        if inv.modules.len() > 60 {
            l.push(format!("- and {} smaller ones", inv.modules.len() - 60));
        }
        l.join("\n")
    }

    pub fn wiki_schema() -> &'static str {
        include_str!("../assets/wiki-schema.txt")
    }

    pub fn wiki_module(repo_name: &str, item: &WikiPlanItem, modules: &[Module], inv: &RepoInventory) -> Prompt {
        let mut l = Vec::new();
        for m in modules {
            let path = if m.path.is_empty() { "." } else { &m.path };
            l.push(format!("Package {} at {path} ({}): {} files, {} lines.", m.name, m.kind, m.files.len(), m.lines));
            if !m.deps.is_empty() {
                l.push(format!("  Depends on: {}", m.deps.join(", ")));
            }
            if !m.entry.is_empty() {
                l.push(format!("  Entry points: {}", m.entry.join(", ")));
            }
            if !m.tests.is_empty() {
                l.push(format!("  Tests: {}", m.tests.iter().take(5).cloned().collect::<Vec<_>>().join(", ")));
            }
            l.push("  Areas, every one of which the page must account for:".into());
            for a in &m.areas {
                let sample: Vec<&str> = a.sample.iter().take(3).map(|s| last_path_component(s)).collect();
                l.push(format!("   - {}: {} files, e.g. {}", a.path, a.files, sample.join(", ")));
            }
        }
        let others: Vec<String> = inv
            .modules
            .iter()
            .filter(|m| !modules.iter().any(|x| x.path == m.path && x.name == m.name))
            .take(40)
            .map(|m| format!("{} ({})", m.name, m.path))
            .collect();
        let others = if others.is_empty() { "none".into() } else { others.join(", ") };
        let instructions = fill(
            include_str!("../assets/wiki-module.txt"),
            &[repo_name, &item.title, &l.join("\n"), &others, Self::wiki_schema(), &item.title],
        );
        Prompt::new(instructions, "")
    }

    pub fn wiki_overview(repo_name: &str, inv: &RepoInventory, summaries: &[String]) -> Prompt {
        let instructions = fill(
            include_str!("../assets/wiki-overview.txt"),
            &[repo_name, &Self::brief(inv, repo_name), &summaries.join("\n"), Self::wiki_schema()],
        );
        Prompt::new(instructions, "")
    }
}

/// What a wiki build produced.
#[derive(Debug, Clone, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Built {
    pub pages: Vec<WikiPage>,
    pub model: Option<String>,
    pub cost: f64,
    pub failures: Vec<String>,
}

/// What every agent run of one build shares.
#[derive(Clone)]
pub(crate) struct WikiRun {
    pub repo: PathBuf,
    pub provider: ScanProvider,
    pub budget_usd: f64,
    pub cancel: Option<CancelToken>,
    pub on_event: EventSink,
}

impl WikiRun {
    pub async fn ask(&self, prompt: &Prompt, lane: &str) -> Result<RunResult, AgentScanError> {
        let mut options = RunOptions::new(self.budget_usd);
        options.lane = Some(lane.to_string());
        options.cancel = self.cancel.clone();
        let sink = Arc::clone(&self.on_event);
        JobRunner::run(prompt, JobKind::Wiki, &self.repo, &self.provider, options, move |e| sink(e)).await
    }

    pub fn say(&self, text: String) {
        (self.on_event)(JobEvent::new(JobEventKind::Said, None, "Wiki", text));
    }

    pub fn check_cancelled(&self) -> Result<(), AgentScanError> {
        match &self.cancel {
            Some(c) if c.is_cancelled() => Err(AgentScanError::Failed("Cancelled.".into())),
            _ => Ok(()),
        }
    }
}

/// Runs `work` on every item, `width` at a time, and hands each answer to `done` as it arrives with the count so far.
pub(crate) async fn side_by_side<T, O, Fut>(
    items: Vec<T>,
    width: usize,
    work: impl Fn(T) -> Fut,
    mut done: impl FnMut(&O, usize),
) -> Result<Vec<O>, AgentScanError>
where
    O: Send + 'static,
    Fut: Future<Output = O> + Send + 'static,
{
    let mut waiting = items.into_iter();
    let mut running = JoinSet::new();
    for item in waiting.by_ref().take(width) {
        running.spawn(work(item));
    }
    let mut out = Vec::new();
    while let Some(finished) = running.join_next().await {
        let answer = finished.map_err(|e| AgentScanError::Failed(e.to_string()))?;
        out.push(answer);
        done(&out[out.len() - 1], out.len());
        if let Some(item) = waiting.next() {
            running.spawn(work(item));
        }
    }
    Ok(out)
}

struct Written {
    item: WikiPlanItem,
    page: Option<WikiPage>,
    model: Option<String>,
    cost: f64,
}

/// Two tries at one package page.
async fn write_package(run: WikiRun, item: WikiPlanItem, prompt: Prompt) -> Written {
    let (mut cost, mut model) = (0.0, None);
    for _ in 0..2 {
        match run.ask(&prompt, &item.title).await {
            Ok(r) => {
                cost += r.cost.unwrap_or(0.0);
                model = r.model;
                if let Some(found) = WikiPages::parse(&r.text).ok().and_then(|p| p.into_iter().next()) {
                    // The plan says where the page goes and what it is called, whatever the agent answered.
                    let page = WikiPage {
                        group: item.group.clone(),
                        title: item.title.clone(),
                        markdown: None,
                        about: None,
                        importance: None,
                        kind: None,
                        sources: None,
                        source_base: None,
                        ..found
                    };
                    return Written { item, page: Some(page), model, cost };
                }
            }
            Err(AgentScanError::NoKey) => break,
            Err(_) => {}
        }
        if run.check_cancelled().is_err() {
            break;
        }
    }
    Written { item, page: None, model, cost }
}

pub struct WikiBuilder;

const FRONT: [&str; 4] = ["Overview", "Architecture", "Getting started", "Glossary"];

impl WikiBuilder {
    /// A page made only from the inventory, for a package whose agent didn't answer. It says so.
    pub(crate) fn stub(item: &WikiPlanItem, modules: &[Module]) -> WikiPage {
        let mut p = WikiPage::new(item.group.clone(), item.title.clone());
        p.summary = "An agent did not write this page, so it lists only what the app found. Refresh the wiki to try again.".into();
        p.facts = vec![
            Fact { label: "Files".into(), value: modules.iter().map(|m| m.files.len()).sum::<usize>().to_string() },
            Fact { label: "Lines".into(), value: modules.iter().map(|m| m.lines).sum::<usize>().to_string() },
        ];
        p.files = modules
            .iter()
            .flat_map(|m| &m.areas)
            .flat_map(|a| {
                let role = if a.path == "(top level)" { String::new() } else { a.path.clone() };
                a.sample.iter().take(2).map(move |path| File { path: path.clone(), role: role.clone() })
            })
            .take(14)
            .collect();
        p
    }

    /// Keeps only the file paths that exist, and says how many were dropped. Folders count when any tracked file is inside them.
    pub(crate) fn verify(pages: Vec<WikiPage>, files: &HashSet<String>) -> (Vec<WikiPage>, usize) {
        let mut folders = HashSet::new();
        for f in files {
            let mut parts = segments(f);
            parts.pop();
            while !parts.is_empty() {
                folders.insert(parts.join("/"));
                parts.pop();
            }
        }
        let mut dropped = 0;
        let mut out = pages;
        for page in &mut out {
            page.files.retain(|f| {
                let path = f.path.trim_matches('/').replace("./", "");
                let known = files.contains(&path) || folders.contains(&path);
                dropped += usize::from(!known);
                known
            });
        }
        (out, dropped)
    }

    /// The page that says what the wiki covers and what it doesn't. Made by the app, not an agent. `titles` maps a module's
    /// "path|name" to the page that covers it.
    pub(crate) fn coverage(
        inv: &RepoInventory,
        pages: &[WikiPage],
        titles: &HashMap<String, String>,
        dropped: usize,
        failures: &[String],
    ) -> WikiPage {
        let mut p = WikiPage::new("Reference", "Coverage");
        let covered: Vec<&Module> = inv.modules.iter().filter(|m| titles.contains_key(&m.key())).collect();
        let covered_files: usize = covered.iter().map(|m| m.files.len()).sum();
        let all = inv.modules.iter().map(|m| m.files.len()).sum::<usize>().max(1);
        p.summary = "What this wiki covers, worked out from the repository's files rather than from what an agent said.".into();
        let fact = |label: &str, value: String| Fact { label: label.into(), value };
        p.facts = vec![
            fact("Packages", format!("{} of {}", covered.len(), inv.modules.len())),
            fact("Files covered", format!("{}%", covered_files * 100 / all)),
            fact("Pages", pages.len().to_string()),
            fact("Code", format!("{} lines", grouped(inv.total_lines as i64))),
        ];
        let mut modules: Vec<&Module> = inv.modules.iter().collect();
        modules.sort_by_key(|m| std::cmp::Reverse(m.lines));
        p.files = modules
            .into_iter()
            .map(|m| {
                let page = titles.get(&m.key()).map_or("No page".into(), |t| format!("Page: {t}"));
                File {
                    path: if m.path.is_empty() { ".".into() } else { m.path.clone() },
                    role: format!("{}: {} files, {} lines. {page}", m.name, m.files.len(), grouped(m.lines as i64)),
                }
            })
            .collect();
        let mut notes = Vec::new();
        if !failures.is_empty() {
            notes.push(format!(
                "These pages could not be written by an agent and show only a file list: {}.",
                failures.join(", ")
            ));
        }
        if dropped > 0 {
            let was = if dropped == 1 { "was" } else { "were" };
            notes.push(format!(
                "{dropped} file reference{} written by agents pointed at files that do not exist and {was} removed.",
                plural(dropped)
            ));
        }
        if !inv.unassigned.is_empty() {
            notes.push(format!(
                "{} files sit outside every package (scripts, configuration, docs at the top level). The Overview and Getting started pages cover them.",
                inv.unassigned.len()
            ));
        }
        if notes.is_empty() {
            notes.push("Every package has a page and every file reference was checked against the repository.".into());
        }
        let body = notes.iter().map(|n| format!("- {n}")).collect::<Vec<_>>().join("\n");
        p.sections = vec![Section { title: "Checks".into(), body }];
        p
    }

    /// Plans from the inventory, writes a page per package side by side (a few at a time), then the overview pages from their
    /// summaries.
    pub async fn build(
        repo: &Path,
        repo_name: &str,
        provider: &ScanProvider,
        budget_usd: f64,
        cancel: Option<CancelToken>,
        on_event: EventSink,
    ) -> Result<Built, AgentScanError> {
        let run = WikiRun { repo: repo.into(), provider: provider.clone(), budget_usd, cancel, on_event };
        let inv = RepoInventory::scan(repo, repo_name).await;
        if inv.all_files.is_empty() {
            return Err(AgentScanError::Failed("No tracked files were found in this repository.".into()));
        }
        let plan = WikiPlan::items(&inv, 22);
        run.say(format!(
            "Found {} packages in {} files. Writing {} package pages, then the overview.",
            inv.modules.len(),
            inv.all_files.len(),
            plan.len()
        ));
        let mut by_key: HashMap<String, &Module> = HashMap::new();
        for m in &inv.modules {
            by_key.entry(m.key()).or_insert(m);
        }
        let modules_of = |item: &WikiPlanItem| -> Vec<Module> {
            item.modules.iter().filter_map(|k| by_key.get(k).map(|m| (*m).clone())).collect()
        };

        let total = plan.len();
        let mut outs = side_by_side(
            plan.clone(),
            4,
            |item| {
                let prompt = JobPrompts::wiki_module(repo_name, &item, &modules_of(&item), &inv);
                write_package(run.clone(), item, prompt)
            },
            |o: &Written, n| {
                let wrote = if o.page.is_none() { "Could not write" } else { "Wrote" };
                run.say(format!("{wrote} {} ({n} of {total}).", o.item.title));
            },
        )
        .await?;
        run.check_cancelled()?;
        if !outs.iter().any(|o| o.page.is_some()) {
            return Err(AgentScanError::Failed(
                "No agent could write a package page. Check the model and key in Settings.".into(),
            ));
        }

        let mut pages = Vec::new();
        let mut failures = Vec::new();
        let mut titles = HashMap::new();
        let mut model = outs.iter().find_map(|o| o.model.clone());
        let mut cost: f64 = outs.iter().map(|o| o.cost).sum();
        let lines_of = |o: &Written| o.item.modules.first().and_then(|k| by_key.get(k)).map_or(0, |m| m.lines);
        outs.sort_by_key(|o| std::cmp::Reverse(lines_of(o)));
        for o in outs {
            match o.page {
                Some(page) => pages.push(page),
                None => {
                    pages.push(Self::stub(&o.item, &modules_of(&o.item)));
                    failures.push(o.item.title.clone());
                }
            }
            for k in &o.item.modules {
                titles.insert(k.clone(), o.item.title.clone());
            }
        }
        // Modules that depend on each other link to each other's pages.
        let mut title_of_name: HashMap<&str, &String> = HashMap::new();
        for m in &inv.modules {
            if let Some(t) = titles.get(&m.key()) {
                title_of_name.entry(&m.name).or_insert(t);
            }
        }
        for page in &mut pages {
            let mods = plan.iter().find(|i| i.title == page.title).map(&modules_of).unwrap_or_default();
            let linked = mods
                .iter()
                .flat_map(|m| &m.deps)
                .filter_map(|d| title_of_name.get(d.as_str()).map(|t| (*t).clone()))
                .filter(|t| *t != page.title);
            let related = std::mem::take(&mut page.related);
            page.related = unique(related.into_iter().chain(linked)).into_iter().take(6).collect();
        }

        run.say("Writing the overview, architecture and guides from the package pages.".into());
        let summaries: Vec<String> = pages
            .iter()
            .map(|p| {
                let files: Vec<&str> = p.files.iter().take(3).map(|f| f.path.as_str()).collect();
                let key = if files.is_empty() { String::new() } else { format!(" Key files: {}", files.join(", ")) };
                format!("- {}: {}{key}", p.title, p.summary)
            })
            .collect();
        let mut top = Vec::new();
        match run.ask(&JobPrompts::wiki_overview(repo_name, &inv, &summaries), "Overview").await {
            Ok(r) => {
                cost += r.cost.unwrap_or(0.0);
                model = model.or(r.model);
                match WikiPages::parse(&r.text) {
                    Ok(parsed) => top = parsed,
                    Err(_) => failures.push("Overview and guides".into()),
                }
            }
            Err(_) => failures.push("Overview and guides".into()),
        }
        run.check_cancelled()?;
        // The glossary also gets every term the package pages defined.
        let mut seen = HashSet::new();
        let glossary = top.iter().find(|p| p.title == "Glossary").map(|p| p.terms.clone()).unwrap_or_default();
        let terms: Vec<_> = glossary
            .into_iter()
            .chain(pages.iter().flat_map(|p| p.terms.clone()))
            .filter(|t| seen.insert(t.term.to_lowercase()))
            .take(80)
            .collect();
        if let Some(g) = top.iter_mut().find(|p| p.title == "Glossary") {
            g.terms = terms;
        }
        let order = |title: &str| FRONT.iter().position(|t| *t == title).unwrap_or(9);
        top.sort_by(|a, b| (order(&a.title), &a.title).cmp(&(order(&b.title), &b.title)));
        let (front, back): (Vec<WikiPage>, Vec<WikiPage>) = top.into_iter().partition(|p| FRONT.contains(&p.title.as_str()));

        let all: Vec<WikiPage> = front.into_iter().chain(pages).chain(back).collect();
        let (mut all, dropped) = Self::verify(all, &inv.all_files.iter().cloned().collect());
        let coverage = Self::coverage(&inv, &all, &titles, dropped, &failures);
        all.push(coverage);
        Ok(Built { pages: all, model, cost, failures })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn strings(list: &[&str]) -> Vec<String> {
        list.iter().map(|s| s.to_string()).collect()
    }

    fn names(inv: &RepoInventory) -> BTreeSet<&str> {
        inv.modules.iter().map(|m| m.name.as_str()).collect()
    }

    fn module<'a>(inv: &'a RepoInventory, name: &str) -> &'a Module {
        inv.modules.iter().find(|m| m.name == name).unwrap()
    }

    #[test]
    fn inventory_finds_every_package() {
        let cargo: HashMap<&str, &str> = [
            ("Cargo.toml", "[workspace]\nmembers=[\"rs/*\"]"),
            ("rs/router/Cargo.toml", "[package]\nname = \"router\"\n[dependencies]\nbook = { path = \"../book\" }\n"),
            ("rs/book/Cargo.toml", "[package]\nname = \"book\"\n"),
        ]
        .into();
        let mut files: Vec<String> = cargo.keys().map(|k| k.to_string()).collect();
        files.extend(strings(&[
            "rs/router/src/main.rs",
            "rs/router/src/routes/a.rs",
            "rs/router/tests/t.rs",
            "rs/book/src/lib.rs",
            "README.md",
            "scripts/x.sh",
            "node_modules/x/y.js",
            "logo.png",
        ]));
        let inv = RepoInventory::build(&files, "demo", |p| cargo.get(p).map(|s| s.to_string()), |_| 100);
        assert_eq!(names(&inv), BTreeSet::from(["router", "book"]));
        let router = module(&inv, "router");
        assert_eq!(router.deps, ["book"]);
        assert_eq!(router.kind, "Rust crate");
        assert!(router.entry.contains(&"rs/router/src/main.rs".to_string()));
        assert_eq!(router.tests, ["rs/router/tests/t.rs"]);
        assert!(router.areas.iter().any(|a| a.path == "src"));
        assert!(inv.unassigned.contains(&"scripts/x.sh".to_string()));
        assert!(!inv.all_files.contains(&"node_modules/x/y.js".to_string()));
        assert!(!inv.all_files.contains(&"logo.png".to_string()));
        assert_eq!(inv.docs, ["README.md"]);
        // No manifests: top-level folders are the modules.
        let files = strings(&["a/x.py", "a/y.py", "b/z.py", "top.py"]);
        assert_eq!(names(&RepoInventory::build(&files, "d", |_| None, |_| 10)), BTreeSet::from(["a", "b"]));
    }

    #[test]
    fn inventory_reads_swift_targets_and_plans_them() {
        let package = "let p = Package(targets: [.target(name: \"Core\"), .executableTarget(name: \"App\", dependencies: [\"Core\"], path: \"Sources/App\"), .testTarget(name: \"CoreTests\", dependencies: [\"Core\"])])";
        let files = strings(&[
            "Package.swift",
            "Sources/Core/A.swift",
            "Sources/Core/B.swift",
            "Sources/Core/C.swift",
            "Sources/App/main.swift",
            "Tests/CoreTests/T.swift",
        ]);
        let inv = RepoInventory::build(&files, "d", |p| (p == "Package.swift").then(|| package.to_string()), |_| 80);
        assert_eq!(names(&inv), BTreeSet::from(["Core", "App"]));
        assert_eq!(module(&inv, "App").deps, ["Core"]);
        assert_eq!(module(&inv, "Core").tests, ["Tests/CoreTests/T.swift"]);
        // Core has 3 files and 240 lines so it gets a page; App is small, so it is grouped, not dropped.
        let plan = WikiPlan::items(&inv, 22);
        assert_eq!(plan.len(), 2);
        assert_eq!(plan.iter().flat_map(|i| &i.modules).count(), 2);
    }

    #[test]
    fn plan_covers_everything_and_verify_drops_invented_paths() {
        let modules: Vec<Module> = (0..40)
            .map(|i| Module {
                name: format!("m{i}"),
                path: format!("p/m{i}"),
                kind: "Directory".into(),
                files: ["a", "b", "c"].map(|f| format!("p/m{i}/{f}")).to_vec(),
                lines: 1000 - i,
                ..Module::default()
            })
            .collect();
        let inv = RepoInventory { modules: modules.clone(), ..RepoInventory::default() };
        let plan = WikiPlan::items(&inv, 10);
        assert_eq!(plan.iter().flat_map(|i| &i.modules).collect::<HashSet<_>>().len(), 40);
        assert!(plan.iter().filter(|i| i.title.starts_with("Smaller")).all(|i| i.modules.len() <= 8));
        let mut page = WikiPage::new("Packages", "m0");
        page.files = ["p/m0/a", "p/m0/ghost.rs", "p/m0"].map(|p| File { path: p.into(), role: String::new() }).to_vec();
        let known = modules.iter().flat_map(|m| m.files.clone()).collect();
        let (pages, dropped) = WikiBuilder::verify(vec![page], &known);
        assert_eq!(dropped, 1);
        assert_eq!(pages[0].files.len(), 2);
        let titles = HashMap::from([("p/m0|m0".to_string(), "m0".to_string())]);
        let cov = WikiBuilder::coverage(&inv, &pages, &titles, 1, &["m1".to_string()]);
        assert_eq!(cov.facts[0].value, "1 of 40");
        assert!(cov.sections[0].body.contains("m1"));
        assert_eq!(cov.files.len(), 40);
    }

    #[test]
    fn module_prompt_names_every_area() {
        let m = Module {
            name: "book".into(),
            path: "rs/book".into(),
            kind: "Rust crate".into(),
            files: strings(&["rs/book/src/a.rs"]),
            lines: 10,
            deps: strings(&["util"]),
            entry: strings(&["rs/book/src/lib.rs"]),
            tests: Vec::new(),
            areas: vec![
                Area { path: "src".into(), files: 3, sample: strings(&["rs/book/src/a.rs"]) },
                Area { path: "benches".into(), files: 1, sample: strings(&["rs/book/benches/b.rs"]) },
            ],
        };
        let item = WikiPlanItem { group: "Packages".into(), title: "book".into(), modules: strings(&["rs/book|book"]) };
        let p = JobPrompts::wiki_module("r", &item, &[m], &RepoInventory::default()).instructions;
        assert!(p.contains("- src: 3 files") && p.contains("- benches: 1 files"));
        assert!(p.contains("Depends on: util") && p.contains("Who uses it"));
    }
}
