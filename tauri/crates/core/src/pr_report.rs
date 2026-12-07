//! Port of `PRReport.swift`: the "Visualize PR" page. The numbers come from the app (sizes, file areas, risk, conflicts); the
//! explanations come from an agent as JSON; the layout is fixed. The page is one self-contained HTML file with inline CSS and SVG:
//! nothing to load, nothing that can break.

use std::collections::{BTreeMap, HashSet};
use std::sync::LazyLock;

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};

use crate::code_excerpt::{CodeExcerpt, ExcerptKind};
use crate::diff_parser::FileDiff;
use crate::pr_risk::{PRRisk, RiskTier};
use crate::report_kit::{r, Area, Graph, GraphLink, GraphNode, Item, NodeKind, ReportKit as K};
use crate::risk::RiskCategory;
use crate::jobs::prefix;
use crate::text::{json_int, json_objects, json_str, last_path_component, medium_date, plural, Object};

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct File {
    pub path: String,
    pub additions: i64,
    pub deletions: i64,
    pub category: RiskCategory,
    pub score: i64,
}

impl File {
    pub fn churn(&self) -> i64 {
        self.additions + self.deletions
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Clash {
    pub number: i64,
    pub title: String,
    pub files: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StackPeer {
    pub number: i64,
    pub title: String,
    pub current: bool,
}

impl StackPeer {
    /// A short name for a tab: the title without its `type(scope):` prefix, first words.
    pub fn label(&self) -> String {
        let prefix = regex::Regex::new(r"^[A-Za-z]+(\([^)]*\))?!?:\s*").expect("fixed pattern");
        let title = prefix.replace(&self.title, "");
        let mut parts: Vec<&str> = title.split(' ').filter(|p| !p.is_empty()).take(2).collect();
        const SMALL: [&str; 10] = ["for", "of", "the", "a", "an", "to", "and", "in", "on", "with"];
        while parts.len() > 1 && SMALL.contains(&parts[parts.len() - 1].to_lowercase().as_str()) {
            parts.pop();
        }
        let words = parts.join(" ");
        let mut chars = words.chars();
        match chars.next() {
            Some(first) => first.to_uppercase().chain(chars).collect(),
            None => format!("#{}", self.number),
        }
    }
}

#[derive(Debug, Clone)]
pub struct PRReportFacts {
    pub number: i64,
    pub title: String,
    pub author: String,
    pub base: String,
    pub head: String,
    pub additions: i64,
    pub deletions: i64,
    pub commits: i64,
    pub checks: Option<String>,
    pub review: Option<String>,
    pub is_draft: bool,
    pub files: Vec<File>,
    pub risk: Option<PRRisk>,
    pub clashes: Vec<Clash>,
    /// The PRs of the stack this one belongs to, bottom first. Empty when the PR stands alone.
    pub stack: Vec<StackPeer>,
    /// The PR's diff by file. Code shown in the report is taken from here, never from the agent.
    pub diffs: Vec<FileDiff>,
    pub model: Option<String>,
    pub date: DateTime<Utc>,
}

impl PRReportFacts {
    #[allow(clippy::too_many_arguments)]
    pub fn new(
        number: i64,
        title: impl Into<String>,
        author: impl Into<String>,
        base: impl Into<String>,
        head: impl Into<String>,
        additions: i64,
        deletions: i64,
        commits: i64,
    ) -> Self {
        Self {
            number,
            title: title.into(),
            author: author.into(),
            base: base.into(),
            head: head.into(),
            additions,
            deletions,
            commits,
            checks: None,
            review: None,
            is_draft: false,
            files: Vec::new(),
            risk: None,
            clashes: Vec::new(),
            stack: Vec::new(),
            diffs: Vec::new(),
            model: None,
            date: Utc::now(),
        }
    }

    /// The scope most of the stack's titles share, as the stack's name. A tie goes to the first name in order.
    pub fn stack_name(&self) -> String {
        let scope = regex::Regex::new(r"\(([^)]+)\)").expect("fixed pattern");
        let mut count: BTreeMap<String, usize> = BTreeMap::new();
        for peer in &self.stack {
            if let Some(c) = scope.captures(&peer.title) {
                *count.entry(c[1].to_lowercase()).or_default() += 1;
            }
        }
        let most = count.into_iter().rev().max_by_key(|(_, n)| *n);
        most.map(|(name, _)| format!("{name} stack")).unwrap_or_else(|| "Stack".into())
    }

    pub fn stack_position(&self) -> Option<usize> {
        self.stack.iter().position(|p| p.current).map(|i| i + 1)
    }

    /// The folder a file belongs to for grouping: its first two path components, or the first if the second is the file name.
    pub fn area(path: &str) -> String {
        let p: Vec<&str> = path.split('/').filter(|s| !s.is_empty()).collect();
        match p.len() {
            0 | 1 => "Repository root".into(),
            2 => p[0].into(),
            _ => format!("{}/{}", p[0], p[1]),
        }
    }

    /// What the facts say about where the weight of the change sits, in plain sentences.
    pub fn findings(&self) -> Vec<String> {
        let real: Vec<&File> = self.files.iter().filter(|f| f.category != RiskCategory::Generated).collect();
        let total = real.iter().map(|f| f.churn()).sum::<i64>().max(1);
        let mut out = Vec::new();
        let mut by_area: BTreeMap<String, i64> = BTreeMap::new();
        for f in &real {
            *by_area.entry(Self::area(&f.path)).or_default() += f.churn();
        }
        // The largest area; a tie goes to the first name in order.
        let top = by_area.iter().rev().max_by_key(|(_, n)| **n);
        if let Some((name, n)) = top {
            if by_area.len() > 1 {
                out.push(format!("{}% of the change is in {name}.", (*n as f64 / total as f64 * 100.0).round() as i64));
            } else {
                out.push(format!("All of the change is in {name}."));
            }
        }
        let tests: i64 = real.iter().filter(|f| f.category == RiskCategory::Tests).map(|f| f.churn()).sum();
        if tests == 0 && total >= 30 {
            out.push("None of it is tests.".into());
        } else if tests > 0 {
            out.push(format!("{tests} of {total} changed lines are tests."));
        }
        let generated = self.files.iter().filter(|f| f.category == RiskCategory::Generated).count();
        if generated > 0 {
            let are = if generated == 1 { " is" } else { "s are" };
            out.push(format!("{generated} generated file{are} shown muted and left out of the percentages."));
        }
        out
    }

    /// The changed file an agent meant by `path`.
    pub fn known(&self, path: &str) -> Option<&str> {
        self.files
            .iter()
            .find(|f| f.path == path)
            .or_else(|| {
                self.files
                    .iter()
                    .find(|f| f.path.ends_with(&format!("/{path}")) || path.ends_with(&format!("/{}", f.path)))
            })
            .map(|f| f.path.as_str())
    }
}

/// Pulls a JSON object out of an agent's answer, whether or not it is fenced or surrounded by talk.
pub struct JSONText;

impl JSONText {
    pub fn object(text: &str) -> Option<serde_json::Map<String, serde_json::Value>> {
        let a = text.find('{')?;
        let b = text.rfind('}')?;
        if a >= b {
            return None;
        }
        serde_json::from_str(&text[a..=b]).ok()
    }
}

impl JSONText {
    /// A flow diagram from `{"nodes": [...], "edges": [...]}`. `None` with fewer than two usable nodes.
    pub fn graph(f: &Object) -> Option<Graph> {
        let mut seen = HashSet::new();
        let nodes: Vec<GraphNode> = json_objects(f, "nodes")
            .into_iter()
            .take(12)
            .filter_map(|n| {
                let id = n.get("id")?.as_str()?;
                let label = n.get("label")?.as_str()?;
                if label.is_empty() || !seen.insert(id.to_string()) {
                    return None;
                }
                let kind = match json_str(n, "kind").to_lowercase().as_str() {
                    "new" => NodeKind::New,
                    "changed" => NodeKind::Changed,
                    "removed" => NodeKind::Removed,
                    _ => NodeKind::Existing,
                };
                let note = Some(json_str(n, "note")).filter(|n| !n.is_empty()).map(|n| prefix(n, 40).to_string());
                Some(GraphNode { id: id.to_string(), label: prefix(label, 48).to_string(), kind, note })
            })
            .collect();
        let links: Vec<GraphLink> = json_objects(f, "edges")
            .into_iter()
            .take(24)
            .filter_map(|e| {
                let from = e.get("from")?.as_str()?;
                let to = e.get("to")?.as_str()?;
                if !seen.contains(from) || !seen.contains(to) || from == to {
                    return None;
                }
                let label = e.get("label").and_then(|l| l.as_str()).map(|l| prefix(l, 30).to_string());
                Some(GraphLink { from: from.to_string(), to: to.to_string(), label })
            })
            .collect();
        (nodes.len() >= 2).then_some(Graph { nodes, links })
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct Row {
    pub aspect: String,
    pub before: String,
    pub after: String,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Watch {
    pub title: String,
    pub detail: String,
    pub file: Option<String>,
    pub severity: String,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Step {
    pub file: String,
    pub why: String,
}

/// One step of a scenario: what happens, and optionally the concrete value it shows (a price, an error code) with how it went.
#[derive(Debug, Clone, PartialEq)]
pub struct Beat {
    pub text: String,
    pub value: String,
    pub tone: String,
}

/// One side of a scenario. `rule` is the formula or rule in force on this side; `note` is the result, in a sentence.
#[derive(Debug, Clone, PartialEq)]
pub struct Side {
    pub rule: String,
    pub steps: Vec<Beat>,
    pub outcome: String,
    pub note: String,
    pub tone: String,
}

/// Why the PR sits where it does: in its stack, or in the order the work was done.
#[derive(Debug, Clone, PartialEq)]
pub struct Placement {
    pub title: String,
    pub body: String,
}

/// One concrete situation, told before the PR and after it.
#[derive(Debug, Clone, PartialEq)]
pub struct Scenario {
    pub title: String,
    pub trigger: String,
    pub before: Side,
    pub after: Side,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Breaking {
    pub title: String,
    pub detail: String,
    pub who: String,
    pub severity: String,
}

#[derive(Debug, Clone, PartialEq)]
pub struct ApiChange {
    pub symbol: String,
    pub kind: String,
    pub before: String,
    pub after: String,
    pub note: String,
    pub file: Option<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Note {
    pub line: usize,
    pub text: String,
}

/// A few core lines of the change: where they are, why they matter, and the agent's notes on particular lines.
#[derive(Debug, Clone, PartialEq)]
pub struct Snippet {
    pub file: String,
    pub start: usize,
    pub end: usize,
    pub title: String,
    pub why: String,
    pub notes: Vec<Note>,
}

#[derive(Debug, Clone, Default, PartialEq)]
pub struct PRInsights {
    pub headline: String,
    pub purpose: String,
    pub problem: String,
    pub placement: Option<Placement>,
    pub scenarios: Vec<Scenario>,
    pub breaking: Vec<Breaking>,
    pub breaking_note: String,
    pub api: Vec<ApiChange>,
    pub snippets: Vec<Snippet>,
    pub flow: Option<Graph>,
    pub rows: Vec<Row>,
    pub door: String,
    pub door_why: String,
    pub blast_radius: String,
    pub ramifications: String,
    pub watch: Vec<Watch>,
    pub order: Vec<Step>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, thiserror::Error)]
pub enum ParseError {
    #[error("The agent's answer wasn't the expected data.")]
    NoJson,
    #[error("The agent's answer had nothing usable in it.")]
    Empty,
}

static TRIMMED: LazyLock<regex::Regex> =
    LazyLock::new(|| regex::Regex::new(r"^[\p{P}\p{Zs}\t]+|[\p{P}\p{Zs}\t]+$").expect("fixed pattern"));

/// The excerpt a report shows, with the Swift default length.
fn excerpt(f: &PRReportFacts, file: &str, start: usize, end: usize) -> Option<Vec<crate::code_excerpt::ExcerptLine>> {
    CodeExcerpt::lines(f.diffs.iter().find(|d| d.path == file), start, end, 14)
}

/// The trimmed string at `key`, cut to `n` characters at a word boundary.
fn text(o: &Object, key: &str, n: usize) -> String {
    PRInsights::clip(json_str(o, key).trim(), n)
}

impl PRInsights {
    /// Cuts to at most `n` characters at a word boundary and says so, so a long answer never ends mid-word.
    pub(crate) fn clip(s: &str, n: usize) -> String {
        if s.chars().count() <= n || n <= 1 {
            return s.to_string();
        }
        let cut = prefix(s, n - 1);
        let base = cut.rfind(' ').map_or(cut, |i| &cut[..i]);
        let kept = if base.chars().count() >= n / 2 { base } else { cut };
        format!("{}…", TRIMMED.replace_all(kept, ""))
    }

    /// Reads the agent's JSON, drops what can't be shown honestly (a flow edge to a node that doesn't exist, a file the PR
    /// doesn't change), and caps lengths.
    pub fn parse(answer: &str, facts: &PRReportFacts) -> Result<PRInsights, ParseError> {
        let o = JSONText::object(answer).ok_or(ParseError::NoJson)?;
        let known = |o: &Object, key: &str| facts.known(&text(o, key, 200)).map(String::from);
        let object = |key: &str| o.get(key).and_then(|v| v.as_object());
        let first = |key: &str, n: usize| json_objects(&o, key).into_iter().take(n);
        let mut out = PRInsights {
            headline: text(&o, "headline", 260),
            purpose: text(&o, "purpose", 400),
            problem: text(&o, "problem", 600),
            ..PRInsights::default()
        };

        let tone = |o: &Object| {
            let t = text(o, "tone", 10).to_lowercase();
            if t == "bad" || t == "good" {
                t
            } else {
                "neutral".to_string()
            }
        };
        let side = |scenario: &Object, key: &str| -> Option<Side> {
            let d = scenario.get(key)?.as_object()?;
            let steps: Vec<Beat> = d
                .get("steps")
                .and_then(|v| v.as_array())
                .into_iter()
                .flatten()
                .filter_map(|raw| {
                    if let Some(s) = raw.as_str() {
                        let s = s.trim();
                        let beat = || Beat { text: Self::clip(s, 80), value: String::new(), tone: "neutral".into() };
                        return (!s.is_empty()).then(beat);
                    }
                    let b = raw.as_object()?;
                    let t = text(b, "text", 80);
                    (!t.is_empty()).then(|| Beat { text: t, value: text(b, "value", 40), tone: tone(b) })
                })
                .take(5)
                .collect();
            let (outcome, note, rule) = (text(d, "outcome", 140), text(d, "note", 260), text(d, "rule", 70));
            (!steps.is_empty() || !outcome.is_empty()).then(|| Side { rule, steps, outcome, note, tone: tone(d) })
        };
        if let Some(p) = object("placement") {
            let body = text(p, "body", 600);
            if !body.is_empty() {
                out.placement = Some(Placement { title: text(p, "title", 90), body });
            }
        }
        out.scenarios = first("scenarios", 4)
            .filter_map(|d| {
                let (before, after) = (side(d, "before")?, side(d, "after")?);
                let title = text(d, "title", 70);
                (!title.is_empty()).then(|| Scenario { title, trigger: text(d, "trigger", 140), before, after })
            })
            .collect();
        out.breaking = first("breaking", 6)
            .filter_map(|d| {
                let title = text(d, "title", 100);
                let severity = if text(d, "severity", 10).to_lowercase() == "risky" { "risky" } else { "breaking" };
                (!title.is_empty()).then(|| Breaking {
                    title,
                    detail: text(d, "detail", 320),
                    who: text(d, "who", 120),
                    severity: severity.into(),
                })
            })
            .collect();
        out.breaking_note = text(&o, "breakingNote", 240);
        out.api = first("api", 10)
            .filter_map(|d| {
                let symbol = text(d, "symbol", 120);
                let kind = text(d, "kind", 12).to_lowercase();
                let known_kind = ["added", "changed", "removed", "deprecated"].contains(&kind.as_str());
                (!symbol.is_empty()).then(|| ApiChange {
                    symbol,
                    kind: if known_kind { kind } else { "changed".into() },
                    before: text(d, "before", 200),
                    after: text(d, "after", 200),
                    note: text(d, "note", 200),
                    file: known(d, "file"),
                })
            })
            .collect();
        // Code excerpts: the agent picks where to look and what to say; the lines themselves come from the diff. A span that
        // isn't in the diff is dropped.
        out.snippets = first("snippets", 5)
            .filter_map(|d| {
                let file = known(d, "file")?;
                let start = json_int(d, "start").unwrap_or(0);
                let end = json_int(d, "end").unwrap_or(start);
                if start <= 0 || end < start {
                    return None;
                }
                let (start, end) = (start as usize, (end as usize).min(start as usize + 40));
                if !facts.diffs.is_empty() && excerpt(facts, &file, start, end).is_none() {
                    return None;
                }
                let notes = json_objects(d, "notes")
                    .into_iter()
                    .take(3)
                    .filter_map(|n| {
                        let line = json_int(n, "line").unwrap_or(0);
                        let t = text(n, "text", 220);
                        (line > 0 && !t.is_empty()).then_some(Note { line: line as usize, text: t })
                    })
                    .collect();
                Some(Snippet { file, start, end, title: text(d, "title", 90), why: text(d, "why", 260), notes })
            })
            .collect();
        out.flow = object("flow").and_then(JSONText::graph);
        out.rows = first("beforeAfter", 6)
            .filter_map(|row| {
                let (aspect, before, after) = (text(row, "aspect", 60), text(row, "before", 220), text(row, "after", 220));
                let empty = aspect.is_empty() || (before.is_empty() && after.is_empty());
                (!empty).then_some(Row { aspect, before, after })
            })
            .collect();
        if let Some(m) = object("mergeDanger") {
            let door = text(m, "door", 20).to_lowercase();
            out.door = if door.contains("one") {
                "One-way".into()
            } else if door.contains("two") {
                "Two-way".into()
            } else {
                String::new()
            };
            out.door_why = text(m, "why", 300);
            out.blast_radius = text(m, "blastRadius", 40);
            out.ramifications = text(m, "ramifications", 300);
        }
        out.watch = first("watchFor", 6)
            .filter_map(|w| {
                let title = text(w, "title", 90);
                let severity = text(w, "severity", 10).to_lowercase();
                let severity = if severity == "high" || severity == "medium" { severity } else { "low".into() };
                (!title.is_empty())
                    .then(|| Watch { title, detail: text(w, "detail", 340), file: known(w, "file"), severity })
            })
            .collect();
        out.order = json_objects(&o, "readingOrder")
            .into_iter()
            .filter_map(|step| Some(Step { file: known(step, "file")?, why: text(step, "why", 240) }))
            .take(6)
            .collect();
        if out.headline.is_empty()
            && out.rows.is_empty()
            && out.watch.is_empty()
            && out.scenarios.is_empty()
            && out.problem.is_empty()
        {
            return Err(ParseError::Empty);
        }
        Ok(out)
    }
}

fn e(s: &str) -> String {
    K::esc(s)
}

/// `open` + the escaped text + `close`, or nothing for empty text.
fn wrapped(s: &str, open: &str, close: &str) -> String {
    if s.is_empty() {
        String::new()
    } else {
        format!("{open}{}{close}", e(s))
    }
}

pub struct PRReportRenderer;

impl PRReportRenderer {
    pub fn html(f: &PRReportFacts, insights: Option<&PRInsights>) -> String {
        let mut h = String::from("<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">");
        h += &format!(
            "<title>#{} {}</title><style>{}</style></head><body>{}<div class=\"page\">",
            f.number,
            e(&f.title),
            K::CSS,
            stack_strip(f)
        );
        h += &header(f, insights);
        if let Some(ins) = insights {
            h += &why(ins);
            h += &behaviour(&ins.scenarios);
            h += &placement(ins);
            h += &breaking_and_api(ins);
            h += &code(&ins.snippets, f);
        }
        h += &change_map(f);
        h += &decision(f, insights);
        if let Some(g) = insights.and_then(|i| i.flow.as_ref()) {
            h += &format!(
                "<section><h2>How the change fits together</h2><div class=\"sheet diagram\" style=\"padding:18px 18px 8px\">{}</div>{}</section>",
                K::graph_svg(g, 960.0, false),
                K::LEGEND
            );
        }
        if let Some(ins) = insights {
            if !ins.rows.is_empty() {
                h += &before_after(&ins.rows);
            }
            if !ins.watch.is_empty() {
                h += &watch_for(&ins.watch);
            }
            if !ins.order.is_empty() {
                h += &reading_order(&ins.order);
            }
        }
        if !f.clashes.is_empty() {
            h += &clashes(f);
        }
        let by = f.model.as_ref().map(|m| format!(" by {}", e(&m.replace("cc.anthropic/", "")))).unwrap_or_default();
        h += &format!(
            "<footer>Made on {}{by}. The numbers come from GitHub and git; the explanations come from an agent that read the diff and the repository, and can be wrong.</footer>",
            e(&medium_date(f.date))
        );
        h + "</div></body></html>"
    }
}

fn header(f: &PRReportFacts, ins: Option<&PRInsights>) -> String {
    let mut h =
        format!("<header><h1 class=\"display\"><span class=\"num\">#{}</span> {}</h1><div class=\"meta\">", f.number, e(&f.title));
    h += &format!("<span class=\"branch\"><code>{}</code> into <code>{}</code></span>", e(&f.head), e(&f.base));
    h += &format!("<span>{}</span>", e(&f.author));
    h += &format!(
        "<span><span class=\"plus\">+{}</span> <span class=\"minus\">−{}</span> {}</span>",
        f.additions,
        f.deletions,
        K::squares(f.additions, f.deletions)
    );
    h += &format!(
        "<span>{} file{}, {} commit{}</span>",
        f.files.len(),
        plural(f.files.len()),
        f.commits,
        if f.commits == 1 { "" } else { "s" }
    );
    if f.is_draft {
        h += "<span>Draft</span>";
    }
    h += "</div>";
    if let Some(ins) = ins {
        h += &wrapped(&ins.headline, "<p class=\"verdict\">", "</p>");
        // With a problem statement, the purpose is shown under it.
        if ins.problem.is_empty() {
            h += &wrapped(&ins.purpose, "<p class=\"purpose\">", "</p>");
        }
    }
    h + "</header>"
}

// Motivation, behaviour, breaking changes, code

fn why(ins: &PRInsights) -> String {
    if ins.problem.is_empty() {
        return String::new();
    }
    format!("<section class=\"why\"><h2>Why this PR exists</h2><p class=\"problem\">{}</p>", e(&ins.problem))
        + &wrapped(&ins.purpose, "<p class=\"why-now\">", "</p>")
        + "</section>"
}

/// One side of a before-and-after panel: the steps a situation goes through, and how it ends.
fn side(s: &Side, label: &str, class: &str, big: bool) -> String {
    let big = if big { " big" } else { "" };
    let mut h = format!("<div class=\"side {class}{big}\"><div class=\"lab\"><span class=\"badge\">{label}</span>")
        + &wrapped(&s.rule, "<b>", "</b>")
        + "</div><ol>";
    for x in &s.steps {
        h += &format!("<li class=\"{}\"><span class=\"t\">{}</span>", x.tone, e(&x.text));
        h += &wrapped(&x.value, "<code class=\"v\">", "</code>");
        h += "</li>";
    }
    h += "</ol>";
    h += &wrapped(&s.outcome, &format!("<div class=\"out {}\">", s.tone), "</div>");
    h += &wrapped(&s.note, "<p class=\"note\">", "</p>");
    h + "</div>"
}

/// The first scenario is the headline of the PR and gets two large panels; the rest are smaller cards in a grid.
fn behaviour(scenarios: &[Scenario]) -> String {
    let Some((hero, rest)) = scenarios.split_first() else { return String::new() };
    let mut h = String::from("<section><h2>Behaviour, before and after</h2><p class=\"lede\">The situations this PR changes, each as it went before and as it goes now.</p>");
    h += &format!("<article class=\"hero-scn\"><h3>{}</h3>", e(&hero.title));
    h += &wrapped(&hero.trigger, "<p class=\"trig\">", "</p>");
    h += &format!(
        "<div class=\"panels\">{}{}</div></article>",
        side(&hero.before, "Before", "was", true),
        side(&hero.after, "After", "is", true)
    );
    if !rest.is_empty() {
        h += "<div class=\"scns\">";
        for x in rest {
            h += &format!("<article class=\"scn\"><h3>{}</h3>", e(&x.title));
            h += &wrapped(&x.trigger, "<p class=\"trig\">", "</p>");
            h += &format!(
                "<div class=\"pair\">{}<div class=\"arrow\" aria-hidden=\"true\">→</div>{}</div></article>",
                side(&x.before, "Before", "was", false),
                side(&x.after, "After", "is", false)
            );
        }
        h += "</div>";
    }
    h + "</section>"
}

fn placement(ins: &PRInsights) -> String {
    let Some(p) = &ins.placement else { return String::new() };
    let title = if p.title.is_empty() { "Why it sits here" } else { &p.title };
    format!("<section><div class=\"place\"><h3>{}</h3><p>{}</p></div></section>", e(title), e(&p.body))
}

/// The stack this PR belongs to, as a strip of tabs at the top of the page.
fn stack_strip(f: &PRReportFacts) -> String {
    let Some(position) = f.stack_position().filter(|_| f.stack.len() > 1) else { return String::new() };
    let tabs: String = f
        .stack
        .iter()
        .map(|p| {
            let (on, current) = if p.current { (" on", " aria-current=\"true\"") } else { ("", "") };
            format!("<span class=\"tab{on}\"{current}><small>#{}</small>{}</span>", p.number, e(&p.label()))
        })
        .collect();
    format!(
        "<div class=\"stackbar\"><div class=\"who\"><small>{}</small><b>PR {position} of {}</b></div><div class=\"tabs\">{tabs}</div></div>",
        e(&f.stack_name()),
        f.stack.len()
    )
}

fn breaking_and_api(ins: &PRInsights) -> String {
    let mut h = String::from("<section><h2>Breaking changes and API surface</h2><div class=\"two\">");
    h += "<div><h3 class=\"sub\">Breaking changes</h3>";
    if ins.breaking.is_empty() {
        let note = if ins.breaking_note.is_empty() { String::new() } else { format!(" {}", e(&ins.breaking_note)) };
        h += &format!("<div class=\"none\">None found.{note}</div>");
    } else {
        for b in &ins.breaking {
            let tag = if b.severity == "risky" { "Risky" } else { "Breaking" };
            h += &format!("<div class=\"brk {}\"><span class=\"tag\">{tag}</span><h3>{}</h3>", b.severity, e(&b.title));
            h += &wrapped(&b.detail, "<p>", "</p>");
            h += &wrapped(&b.who, "<p class=\"who\">Affects: ", "</p>");
            h += "</div>";
        }
    }
    h += "</div><div><h3 class=\"sub\">API surface</h3>";
    if ins.api.is_empty() {
        h += "<div class=\"none\">No change to the API surface.</div>";
    } else {
        h += "<table class=\"api\"><tbody>";
        for a in &ins.api {
            h += &format!("<tr><td><span class=\"kind {0}\">{0}</span></td><td><code>{1}</code>", a.kind, e(&a.symbol));
            h += &wrapped(&a.before, "<div class=\"sig old\"><span>was</span> <code>", "</code></div>");
            h += &wrapped(&a.after, "<div class=\"sig new\"><span>now</span> <code>", "</code></div>");
            h += &wrapped(&a.note, "<p>", "</p>");
            h += "</td></tr>";
        }
        h += "</tbody></table>";
    }
    h + "</div></div></section>"
}

/// The core lines, as real diff lines with the agent's notes under the lines they are about.
fn code(snippets: &[Snippet], f: &PRReportFacts) -> String {
    let blocks: String = snippets
        .iter()
        .filter_map(|snippet| {
            let lines = excerpt(f, &snippet.file, snippet.start, snippet.end)?;
            let mut notes_at: BTreeMap<usize, Vec<&str>> = BTreeMap::new();
            for n in &snippet.notes {
                if let Some(at) = CodeExcerpt::anchor(n.line, &lines) {
                    notes_at.entry(at).or_default().push(&n.text);
                }
            }
            let mut rows = String::new();
            for l in &lines {
                let (sign, class) = match l.kind {
                    ExcerptKind::Add => ("+", "add"),
                    ExcerptKind::Delete => ("−", "del"),
                    ExcerptKind::Context => (" ", "ctx"),
                };
                let deleted = l.kind == ExcerptKind::Delete;
                let number = l.number.filter(|_| !deleted);
                let shown = number.map(|n| n.to_string()).unwrap_or_default();
                let text = if l.text.is_empty() { " " } else { &l.text };
                rows += &format!(
                    "<div class=\"ln {class}\"><span class=\"no\">{shown}</span><span class=\"sg\">{sign}</span><code>{}</code></div>",
                    e(text)
                );
                for note in number.and_then(|n| notes_at.get(&n)).into_iter().flatten() {
                    rows += &format!("<div class=\"cm\"><span class=\"bub\">Note</span><p>{}</p></div>", e(note));
                }
            }
            let title = if snippet.title.is_empty() { last_path_component(&snippet.file) } else { &snippet.title };
            let to = if snippet.end > snippet.start { format!("–{}", snippet.end) } else { String::new() };
            Some(
                format!(
                    "<figure class=\"snip\"><figcaption><div class=\"ttl\">{}</div><div class=\"path\">{}:{}{to}</div>",
                    e(title),
                    e(&snippet.file),
                    snippet.start
                ) + &wrapped(&snippet.why, "<p>", "</p>")
                    + &format!("</figcaption><div class=\"codebox\">{rows}</div></figure>"),
            )
        })
        .collect();
    if blocks.is_empty() {
        return blocks;
    }
    format!("<section><h2>The core of the change</h2><p class=\"lede\">The lines that carry it, taken from the diff, with notes on what to understand about them. Not the whole diff.</p><div class=\"snips\">{blocks}</div></section>")
}

// The change map

fn tile_color(file: &File) -> (&'static str, &'static str) {
    if file.category == RiskCategory::Generated {
        ("#E4E8EF", "#7C879B")
    } else if file.category == RiskCategory::Tests {
        ("#BFDDD3", "#0B4A3D")
    } else if file.score >= 75 {
        ("#D9715A", "#3A0F08")
    } else if file.score >= 45 {
        ("#E8C77F", "#4A3207")
    } else {
        ("#C9D4E6", "#1D2B45")
    }
}

fn change_map(f: &PRReportFacts) -> String {
    if f.files.is_empty() {
        return String::new();
    }
    let (width, height) = (960.0, 380.0);
    let floor = f.files.iter().map(File::churn).sum::<i64>().max(1) as f64 * 0.004;
    let weight = |file: &File| (file.churn() as f64).max(floor);
    let mut groups: BTreeMap<String, Vec<&File>> = BTreeMap::new();
    for file in &f.files {
        groups.entry(PRReportFacts::area(&file.path)).or_default().push(file);
    }
    let items: Vec<Item> = groups
        .iter()
        .map(|(id, files)| Item { id: id.clone(), value: files.iter().map(|f| weight(f)).sum() })
        .collect();
    let group_boxes = K::squarify(&items, Area { x: 0.0, y: 0.0, w: width, h: height });
    let mut svg = format!(
        "<svg viewBox=\"0 0 {} {}\" width=\"100%\" role=\"img\" aria-label=\"Changed files sized by lines changed\">",
        width as i64, height as i64
    );
    svg += "<defs><pattern id=\"hatch\" width=\"6\" height=\"6\" patternUnits=\"userSpaceOnUse\" patternTransform=\"rotate(45)\"><rect width=\"6\" height=\"6\" fill=\"#E4E8EF\"/><line x1=\"0\" y1=\"0\" x2=\"0\" y2=\"6\" stroke=\"#D2D8E2\" stroke-width=\"2\"/></pattern></defs>";
    for (name, files) in &groups {
        let Some(b) = group_boxes.get(name) else { continue };
        svg += &format!(
            "<rect x=\"{}\" y=\"{}\" width=\"{}\" height=\"{}\" rx=\"4\" fill=\"#fff\" stroke=\"#D5DBE5\"/>",
            r(b.x + 1.0),
            r(b.y + 1.0),
            r((b.w - 2.0).max(0.0)),
            r((b.h - 2.0).max(0.0))
        );
        let label_h = if b.h > 60.0 && b.w > 90.0 { 20.0 } else { 0.0 };
        if label_h > 0.0 {
            svg += &format!(
                "<text x=\"{}\" y=\"{}\" font-size=\"11.5\" font-weight=\"600\" fill=\"#566074\">{}</text>",
                r(b.x + 9.0),
                r(b.y + 15.0),
                e(&K::shorten(name, (b.w / 6.6) as usize))
            );
        }
        let inner = Area { x: b.x + 4.0, y: b.y + 4.0 + label_h, w: b.w - 8.0, h: b.h - 8.0 - label_h };
        let items: Vec<Item> = files.iter().map(|f| Item { id: f.path.clone(), value: weight(f) }).collect();
        let tiles = K::squarify(&items, inner);
        for file in files {
            let Some(t) = tiles.get(&file.path) else { continue };
            let (color, ink) = tile_color(file);
            let fill = if file.category == RiskCategory::Generated { "url(#hatch)" } else { color };
            svg += &format!(
                "<rect x=\"{}\" y=\"{}\" width=\"{}\" height=\"{}\" rx=\"3\" fill=\"{fill}\"><title>{}: +{} −{}</title></rect>",
                r(t.x + 1.0),
                r(t.y + 1.0),
                r((t.w - 2.0).max(0.0)),
                r((t.h - 2.0).max(0.0)),
                e(&file.path),
                file.additions,
                file.deletions
            );
            if t.w > 64.0 && t.h > 26.0 {
                let name = K::shorten(last_path_component(&file.path), ((t.w - 14.0) / 6.8) as usize);
                svg += &format!(
                    "<text x=\"{}\" y=\"{}\" font-size=\"12\" font-weight=\"600\" fill=\"{ink}\">{}</text>",
                    r(t.x + 8.0),
                    r(t.y + 18.0),
                    e(&name)
                );
                if t.h > 42.0 {
                    svg += &format!(
                        "<text x=\"{}\" y=\"{}\" font-size=\"11\" fill=\"{ink}\" opacity=\".75\">+{} −{}</text>",
                        r(t.x + 8.0),
                        r(t.y + 33.0),
                        file.additions,
                        file.deletions
                    );
                }
            }
        }
    }
    svg += "</svg>";
    let legend = "<div class=\"legend\"><span><i style=\"background:#D9715A\"></i>Higher risk files</span><span><i style=\"background:#E8C77F\"></i>Medium</span><span><i style=\"background:#C9D4E6\"></i>Lower</span><span><i style=\"background:#BFDDD3\"></i>Tests</span><span><i style=\"background:#E4E8EF\"></i>Generated</span></div>";
    let notes = f.findings().iter().map(|n| e(n)).collect::<Vec<_>>().join(" ");
    format!("<section><h2>Where the change lives</h2><p class=\"lede\">Each tile is a file, sized by lines changed and grouped by folder. {notes}</p><div class=\"sheet map\">{svg}</div>{legend}</section>")
}

// Risk, merge danger, status

fn decision(f: &PRReportFacts, ins: Option<&PRInsights>) -> String {
    let mut h = String::from("<section><div class=\"decision\">");
    // Risk
    h += "<div>";
    if let Some(risk) = &f.risk {
        h += &format!(
            "<div class=\"tier {}\">{} risk</div><div class=\"muted small\">Score {} from file signals",
            risk.tier.title().to_lowercase(),
            e(risk.tier.title()),
            risk.score
        );
        // A rule can hold the tier above what the score alone says; say so, or the two look contradictory.
        let by_score = if risk.score >= 55 {
            RiskTier::High
        } else if risk.score >= 25 {
            RiskTier::Medium
        } else {
            RiskTier::Low
        };
        if let Some(why) = risk.floors.first().filter(|_| risk.tier > by_score) {
            h += &format!(". A rule raises it: {}", e(&K::shorten(why, 64)));
        }
        h += "</div><div class=\"bars\">";
        let top: Vec<_> = risk.signals.iter().filter(|s| s.points != 0).take(4).collect();
        let max = top.iter().map(|s| s.points.abs()).max().unwrap_or(1).max(10) as f64;
        for s in top {
            let color = if s.points <= 0 {
                "var(--add)"
            } else if s.points >= 20 {
                "var(--del)"
            } else {
                "var(--mod)"
            };
            h += &format!(
                "<div class=\"bar\"><div><span class=\"t\">{}</span><span class=\"d\">{}</span><span class=\"track\"><b style=\"width:{}%;background:{color}\"></b></span></div><span class=\"v\">{}{}</span></div>",
                e(&s.title),
                e(&K::shorten(&s.detail, 64)),
                (s.points.abs() as f64 / max * 100.0) as i64,
                if s.points > 0 { "+" } else { "−" },
                s.points.abs()
            );
        }
        h += "</div>";
    } else {
        h += "<div class=\"tier\">Not scored</div><div class=\"muted small\">The files haven't been read yet.</div>";
    }
    h += "</div>";
    // Merge danger
    let door = match ins.map(|i| i.door.as_str()).filter(|d| !d.is_empty()) {
        Some(d) => format!("{d} door"),
        None => "Merge danger".into(),
    };
    h += &format!("<div><div class=\"door\">{}</div>", e(&door));
    if let Some(ins) = ins {
        h += &wrapped(&ins.door_why, "<p class=\"small muted\">", "</p>");
    }
    h += "<dl class=\"kv\">";
    if let Some(ins) = ins {
        h += &wrapped(&ins.blast_radius, "<dt>Blast radius</dt><dd>", "</dd>");
        h += &wrapped(&ins.ramifications, "<dt>After merging</dt><dd>", "</dd>");
    }
    h += "</dl></div>";
    // Status
    h += "<div><div class=\"door\">Status</div><dl class=\"kv\">";
    let review = if f.is_draft { "Draft" } else { f.review.as_deref().unwrap_or("Unknown") };
    h += &format!(
        "<dt>Checks</dt><dd>{}</dd><dt>Review</dt><dd>{}</dd>",
        e(f.checks.as_deref().unwrap_or("Unknown")),
        e(review)
    );
    match f.risk.as_ref().filter(|r| !r.floors.is_empty()) {
        Some(risk) => {
            let rules: Vec<String> = risk.floors.iter().take(3).map(|x| e(&K::shorten(x, 70))).collect();
            h += &format!("<dt>Needs a person</dt><dd>{}</dd>", rules.join("<br>"));
        }
        None => h += "<dt>Needs a person</dt><dd>No rule requires one.</dd>",
    }
    h + "</dl></div></div></section>"
}

// Prose sections

fn before_after(rows: &[Row]) -> String {
    let body: String = rows
        .iter()
        .map(|x| format!("<tr><td>{}</td><td>{}</td><td class=\"after\">{}</td></tr>", e(&x.aspect), e(&x.before), e(&x.after)))
        .collect();
    format!("<section><h2>Before and after</h2><table><thead><tr><th></th><th>Before</th><th>After</th></tr></thead><tbody>{body}</tbody></table></section>")
}

fn watch_for(watch: &[Watch]) -> String {
    let items: String = watch
        .iter()
        .map(|x| {
            let file = x.file.as_ref().map(|f| format!("<span class=\"path\">{}</span>", e(f))).unwrap_or_default();
            format!(
                "<li><span class=\"sev {}\"></span><div><h3>{}</h3>{}{file}</div></li>",
                x.severity,
                e(&x.title),
                wrapped(&x.detail, "<p>", "</p>")
            )
        })
        .collect();
    format!("<section><h2>What to check</h2><ul class=\"check\">{items}</ul></section>")
}

fn reading_order(order: &[Step]) -> String {
    let items: String = order
        .iter()
        .map(|s| format!("<li><span class=\"path\">{}</span>{}</li>", e(&s.file), wrapped(&s.why, "<p>", "</p>")))
        .collect();
    format!("<section><h2>Read in this order</h2><ol class=\"steps\">{items}</ol></section>")
}

fn clashes(f: &PRReportFacts) -> String {
    let items: String = f
        .clashes
        .iter()
        .take(6)
        .map(|c| {
            let files = c.files.iter().take(3).map(|x| e(x)).collect::<Vec<_>>().join(", ");
            let more = if c.files.len() > 3 { format!(" and {} more", c.files.len() - 3) } else { String::new() };
            format!("<li><h3>#{} {}</h3><span class=\"path\">{files}{more}</span></li>", c.number, e(&c.title))
        })
        .collect();
    format!("<section><h2>Other open PRs that change the same files</h2><ul class=\"clash\">{items}</ul></section>")
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::diff_parser::DiffParser;
    use crate::jobs::{JobContext, JobPrompts};
    use crate::pr_detail::PRFileStat;
    use crate::pr_risk::{FileHistory, Input, PRRiskScorer};
    use crate::pull_request::Checks;

    fn file(path: &str, additions: i64, deletions: i64, category: RiskCategory, score: i64) -> File {
        File { path: path.into(), additions, deletions, category, score }
    }

    #[test]
    fn visualize_stack_and_rich_scenario() {
        let mut f = PRReportFacts::new(3557, "feat(x402): price floor", "a", "main", "h", 1, 1, 1);
        f.stack = vec![
            StackPeer { number: 3557, title: "feat(x402): price floor".into(), current: true },
            StackPeer { number: 3575, title: "docs(x402): spec for credit".into(), current: false },
        ];
        assert_eq!(f.stack_position(), Some(1));
        assert_eq!(f.stack_name(), "x402 stack");
        assert_eq!(f.stack[1].label(), "Spec");
        let json = r#"
        {"headline":"Prices never go under the minimum.","problem":"Cheap calls were refused.",
         "scenarios":[{"title":"Short call","trigger":"A cheap model is called","before":{"rule":"price = cap x markup","steps":[{"text":"Price of a short call","value":"$0.000043","tone":"bad"},"Facilitator verify"],"outcome":"Refused","note":"3 of 3 refused.","tone":"bad"},
           "after":{"rule":"price = max(cap x markup, $0.001)","steps":[{"text":"Floor","value":">= $0.001","tone":"good"}],"outcome":"Settles","tone":"good"}}],
         "placement":{"title":"Why this is the bottom of the stack","body":"Everything above prices on top of it."}}
        "#;
        let insights = PRInsights::parse(json, &f).unwrap();
        let steps = &insights.scenarios[0].before.steps;
        assert_eq!(steps[0].value, "$0.000043");
        assert_eq!(steps[1].tone, "neutral");
        let html = PRReportRenderer::html(&f, Some(&insights));
        assert!(html.contains("PR 1 of 2") && html.contains("x402 stack") && html.contains("class=\"panels\""));
        assert!(html.contains("price = cap x markup") && html.contains("$0.000043"));
        assert!(html.contains("Why this is the bottom of the stack"));
        f.stack = Vec::new();
        assert!(!PRReportRenderer::html(&f, Some(&insights)).contains("class=\"stackbar\""));
    }

    fn facts() -> PRReportFacts {
        let mut f = PRReportFacts::new(7, "Add <cap> & more", "sam", "main", "sam/cap", 300, 20, 3);
        f.files = vec![
            file("rs/order/src/a.rs", 200, 10, RiskCategory::Core, 60),
            file("rs/order/tests/a.rs", 80, 0, RiskCategory::Tests, 30),
            file("Cargo.lock", 20, 10, RiskCategory::Generated, 4),
            file("db/migrations/1.sql", 5, 0, RiskCategory::Migration, 95),
        ];
        f.checks = Some("Passing".into());
        f.review = Some("Review required".into());
        let files = f
            .files
            .iter()
            .map(|x| PRFileStat { path: x.path.clone(), additions: x.additions, deletions: x.deletions })
            .collect();
        f.risk = PRRiskScorer::score(&Input {
            files,
            history: Some(FileHistory::default()),
            checks: Checks::Passing,
            ..Input::default()
        });
        f
    }

    #[test]
    fn insights_are_checked_against_what_the_pr_really_changes() {
        let json = r#"{"headline":"It caps spend.","flow":{"nodes":[{"id":"a","label":"Handler","kind":"changed"},{"id":"b","label":"Cap","kind":"new"},{"id":"a","label":"dup"}],"edges":[{"from":"a","to":"b"},{"from":"a","to":"ghost"},{"from":"b","to":"b"}]},"beforeAfter":[{"aspect":"x","before":"","after":""},{"aspect":"Spend","before":"Unbounded","after":"Capped"}],"mergeDanger":{"door":"Two-Way door","why":"y","blastRadius":"router"},"watchFor":[{"title":"Check it","detail":"d","file":"order/src/a.rs","severity":"HIGH"},{"title":"Odd","detail":"","file":"does/not/exist.rs","severity":"weird"}],"readingOrder":[{"file":"rs/order/src/a.rs","why":"start"},{"file":"nope.rs","why":"x"}]}"#;
        let i = PRInsights::parse(&format!("Sure!\n```json\n{json}\n```"), &facts()).unwrap();
        let flow = i.flow.unwrap();
        assert_eq!(flow.nodes.len(), 2); // the duplicate id is dropped
        assert_eq!(flow.links.len(), 1); // the edge to a missing node and the self loop are dropped
        assert_eq!(i.rows.len(), 1); // an empty row is dropped
        assert_eq!(i.door, "Two-way");
        assert_eq!(i.watch[0].file.as_deref(), Some("rs/order/src/a.rs")); // a partial path resolves to the real one
        assert_eq!(i.watch[0].severity, "high");
        assert_eq!(i.watch[1].file, None); // a file the PR doesn't change is never shown as one
        assert_eq!(i.watch[1].severity, "low");
        assert_eq!(i.order.iter().map(|s| s.file.as_str()).collect::<Vec<_>>(), ["rs/order/src/a.rs"]);
        assert_eq!(PRInsights::parse("no json at all", &facts()), Err(ParseError::NoJson));
        assert_eq!(PRInsights::parse("{}", &facts()), Err(ParseError::Empty));
    }

    #[test]
    fn the_page_is_self_contained_and_escaped() {
        let f = facts();
        let ins = PRInsights::parse(r#"{"headline":"Caps <b>spend</b>.","beforeAfter":[{"aspect":"Spend","before":"a","after":"b"}],"watchFor":[{"title":"T","detail":"d","file":"rs/order/src/a.rs","severity":"high"}],"readingOrder":[{"file":"rs/order/src/a.rs","why":"w"}],"mergeDanger":{"door":"one-way","why":"y","blastRadius":"r"}}"#, &f).unwrap();
        let html = PRReportRenderer::html(&f, Some(&ins));
        assert!(html.starts_with("<!doctype html>"));
        assert!(!html.contains("<script")); // nothing to load or run
        assert!(!html.contains("http://") && !html.contains("https://cdn"));
        assert!(html.contains("Add &lt;cap&gt; &amp; more")); // the title is escaped
        assert!(html.contains("Caps &lt;b&gt;spend&lt;/b&gt;.")); // so is what the agent wrote
        for part in ["Where the change lives", "Before and after", "What to check", "Read in this order", "One-way door", "<svg"] {
            assert!(html.contains(part), "{part}");
        }
        assert!(html.contains("class=\"steps\""));
        assert!(html.contains("A rule raises it")); // a migration holds the tier above the score
        assert!(!html.contains("How the change fits together")); // no flow given, no empty diagram
        let bare = PRReportRenderer::html(&f, None);
        // the facts alone still make a page
        assert!(bare.contains("Where the change lives") && !bare.contains("What to check"));
        assert!(f.findings().iter().any(|x| x.contains("% of the change is in")));
        assert!(f.findings().contains(&"80 of 295 changed lines are tests.".to_string()));
        assert!(f.findings().iter().any(|x| x.contains("1 generated file is shown muted")));
    }

    pub(crate) const PATCH: &str = "diff --git a/src/pay.rs b/src/pay.rs
--- a/src/pay.rs
+++ b/src/pay.rs
@@ -10,7 +10,9 @@ impl Pay {
 fn charge(&self, amount: Money) -> Result<Receipt> {
-    let fee = amount * 0.03;
+    let fee = amount.max(MIN_FEE) * RATE;
+    if fee > amount { return Err(Error::FeeTooHigh); }
     let total = amount + fee;
     self.gateway.send(total)
 }";

    fn pay_facts() -> PRReportFacts {
        let mut f = PRReportFacts::new(9, "Floor the fee", "ann", "main", "fee-floor", 2, 1, 1);
        f.files = vec![file("src/pay.rs", 2, 1, RiskCategory::Core, 60)];
        f.diffs = DiffParser::parse(PATCH);
        f
    }

    #[test]
    fn excerpt_takes_real_lines_including_replaced_ones() {
        let f = pay_facts();
        let lines = CodeExcerpt::lines(f.diffs.first(), 11, 12, 14).unwrap();
        // the deleted line it replaced is shown first
        let kinds: Vec<ExcerptKind> = lines.iter().map(|l| l.kind).collect();
        assert_eq!(kinds, [ExcerptKind::Delete, ExcerptKind::Add, ExcerptKind::Add]);
        assert_eq!(lines.iter().map(|l| l.number).collect::<Vec<_>>(), [Some(11), Some(11), Some(12)]);
        assert!(lines[1].text.contains("MIN_FEE"));
        assert!(CodeExcerpt::lines(f.diffs.first(), 500, 510, 14).is_none());
        assert_eq!(CodeExcerpt::anchor(13, &lines), Some(12));
        assert_eq!(CodeExcerpt::anchor(40, &lines), None);
    }

    const V2: &str = r#"
    {"headline":"Fees now have a floor.","problem":"Small payments paid a fee smaller than the gateway charges, so each one lost money.","purpose":"Stops the loss.",
     "scenarios":[{"title":"A $1 payment","trigger":"A buyer pays $1.","before":{"steps":["Charge $1","Fee 3 cents"],"outcome":"Gateway takes 30 cents","tone":"bad"},"after":{"steps":["Charge $1","Fee 30 cents"],"outcome":"Break even","tone":"good"}},
                 {"title":"No steps","trigger":"x","before":{"steps":[],"outcome":""},"after":{"steps":[],"outcome":""}}],
     "breaking":[{"title":"Fee is never below MIN_FEE","detail":"Callers that show the fee up front will be wrong for small amounts.","who":"The checkout page","severity":"risky"}],
     "api":[{"symbol":"Pay::charge","kind":"CHANGED","before":"-> Result<Receipt>","after":"-> Result<Receipt, FeeTooHigh>","note":"Handle the new error.","file":"src/pay.rs"}],
     "snippets":[{"file":"src/pay.rs","start":11,"end":12,"title":"The fee floor","why":"This is the whole fix.","notes":[{"line":11,"text":"The floor applies before the rate, so a $1 payment is priced as $MIN."},{"line":99,"text":"dropped"}]},
                 {"file":"src/pay.rs","start":400,"end":410,"title":"Not in the diff","why":"","notes":[]},
                 {"file":"src/other.rs","start":1,"end":2,"title":"Not changed","why":"","notes":[]}]}
    "#;

    #[test]
    fn parses_new_fields_and_drops_what_cannot_be_shown_honestly() {
        let ins = PRInsights::parse(V2, &pay_facts()).unwrap();
        assert!(ins.problem.starts_with("Small payme"));
        assert_eq!(ins.scenarios.len(), 1);
        assert_eq!(ins.scenarios[0].after.tone, "good");
        assert_eq!(ins.scenarios[0].before.steps.len(), 2);
        assert_eq!(ins.breaking.len(), 1);
        assert_eq!(ins.breaking[0].severity, "risky");
        assert_eq!(ins.api[0].kind, "changed");
        assert_eq!(ins.api[0].file.as_deref(), Some("src/pay.rs"));
        assert_eq!(ins.snippets.len(), 1);
        assert_eq!(ins.snippets[0].start, 11);
        assert_eq!(ins.snippets[0].notes.len(), 2); // both kept; the far one is placed or dropped when drawn
    }

    #[test]
    fn html_has_the_new_sections_in_order_and_escapes() {
        let mut f = pay_facts();
        f.title = "Floor <the> fee".into();
        let ins = PRInsights::parse(V2, &f).unwrap();
        let h = PRReportRenderer::html(&f, Some(&ins));
        let order: Vec<usize> = [
            "Why this PR exists",
            "Behaviour, before and after",
            "Breaking changes and API surface",
            "The core of the change",
            "Where the change lives",
        ]
        .iter()
        .map(|s| h.find(s).unwrap())
        .collect();
        assert!(order.is_sorted());
        assert!(h.contains("amount.max(MIN_FEE) * RATE"));
        assert!(h.contains("class=\"cm\""));
        assert!(!h.contains("dropped")); // the note on line 99 is too far away to place
        assert!(h.contains("Floor &lt;the&gt; fee"));
        assert!(!h.contains("<the>"));
        assert!(h.contains("Handle the new error."));
    }

    #[test]
    fn no_breaking_changes_is_stated_not_omitted() {
        let json = r#"{"headline":"h","problem":"p","breaking":[],"breakingNote":"Searched all callers of charge.","api":[]}"#;
        let ins = PRInsights::parse(json, &pay_facts()).unwrap();
        let h = PRReportRenderer::html(&pay_facts(), Some(&ins));
        for part in ["None found.", "Searched all callers of charge.", "No change to the API surface."] {
            assert!(h.contains(part), "{part}");
        }
    }

    #[test]
    fn the_prompt_asks_for_the_new_shape() {
        let c = JobContext { number: Some(1), title: "T".into(), ..JobContext::default() };
        let p = JobPrompts::visualize(&c).instructions;
        for k in ["\"problem\"", "\"scenarios\"", "\"breaking\"", "\"api\"", "\"snippets\"", "NEW version of the file"] {
            assert!(p.contains(k), "{k}");
        }
    }
}
