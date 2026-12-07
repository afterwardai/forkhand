//! Port of `ArchitectureReport.swift`: the "Improve codebase architecture" report: candidates for deepening shallow modules, each
//! with a before and after diagram.

use chrono::{DateTime, Utc};

use crate::jobs::prefix;
use crate::pr_report::{JSONText, ParseError};
use crate::report_kit::{Graph, ReportKit as K};
use crate::text::{json_objects, json_str, json_strings, medium_date, plural, Object};

#[derive(Debug, Clone, PartialEq)]
pub struct Candidate {
    pub title: String,
    pub strength: String,
    pub category: String,
    pub files: Vec<String>,
    pub problem: String,
    pub solution: String,
    pub adr: String,
    pub wins: Vec<String>,
    pub before: Option<Graph>,
    pub after: Option<Graph>,
}

#[derive(Debug, Clone, Default, PartialEq)]
pub struct ArchitectureInsights {
    pub summary: String,
    pub candidates: Vec<Candidate>,
    pub top_title: String,
    pub top_why: String,
}

fn text(o: &Object, key: &str, n: usize) -> String {
    prefix(json_str(o, key).trim(), n).to_string()
}

fn list(o: &Object, key: &str, count: usize, length: usize) -> Vec<String> {
    json_strings(o, key).iter().take(count).map(|s| prefix(s, length).to_string()).collect()
}

impl ArchitectureInsights {
    pub fn parse(answer: &str) -> Result<ArchitectureInsights, ParseError> {
        let o = JSONText::object(answer).ok_or(ParseError::NoJson)?;
        let candidates: Vec<Candidate> = json_objects(&o, "candidates")
            .into_iter()
            .take(6)
            .filter_map(|c| {
                let title = text(c, "title", 90);
                if title.is_empty() {
                    return None;
                }
                let strength = text(c, "strength", 20).to_lowercase();
                let strength = if strength.contains("strong") {
                    "strong"
                } else if strength.contains("worth") {
                    "worth"
                } else {
                    "speculative"
                };
                let graph = |key: &str| c.get(key).and_then(|v| v.as_object()).and_then(JSONText::graph);
                Some(Candidate {
                    title,
                    strength: strength.into(),
                    category: text(c, "category", 30),
                    files: list(c, "files", 8, 160),
                    problem: text(c, "problem", 360),
                    solution: text(c, "solution", 360),
                    adr: text(c, "adr", 240),
                    wins: list(c, "wins", 5, 48),
                    before: graph("before"),
                    after: graph("after"),
                })
            })
            .collect();
        if candidates.is_empty() {
            return Err(ParseError::Empty);
        }
        let mut out = ArchitectureInsights { summary: text(&o, "summary", 320), candidates, ..Default::default() };
        if let Some(top) = o.get("top").and_then(|v| v.as_object()) {
            out.top_title = text(top, "title", 90);
            out.top_why = text(top, "why", 400);
        }
        Ok(out)
    }
}

pub struct ArchitectureReportRenderer;

impl ArchitectureReportRenderer {
    pub fn html(repo: &str, i: &ArchitectureInsights, model: Option<&str>, date: DateTime<Utc>) -> String {
        let e = K::esc;
        let mut h = format!("<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><title>Architecture review of {}</title><style>{}</style></head><body><div class=\"page\">", e(repo), K::CSS);
        h += &format!("<header><h1 class=\"display\">Where {} can get deeper</h1>", e(repo));
        if !i.summary.is_empty() {
            h += &format!("<p class=\"verdict\">{}</p>", e(&i.summary));
        }
        h += &format!(
            "<div class=\"meta\"><span>{} candidate{}</span><span>{}</span></div></header>",
            i.candidates.len(),
            plural(i.candidates.len()),
            e(&medium_date(date))
        );
        h += "<section style=\"margin-top:40px\">";
        for c in &i.candidates {
            let (label, class) = match c.strength.as_str() {
                "strong" => ("Strong", "strong"),
                "worth" => ("Worth exploring", "worth"),
                _ => ("Speculative", "spec"),
            };
            h += &format!(
                "<article class=\"cand\"><h3 class=\"display\">{}</h3><div><span class=\"tag {class}\">{label}</span>",
                e(&c.title)
            );
            if !c.category.is_empty() {
                h += &format!("<span class=\"tag\">{}</span>", e(&c.category));
            }
            h += "</div>";
            if !c.files.is_empty() {
                let files: Vec<String> = c.files.iter().map(|f| format!("<code>{}</code>", e(f))).collect();
                h += &format!("<p class=\"small muted\" style=\"margin-top:14px\">{}</p>", files.join("<br>"));
            }
            h += &format!(
                "<div class=\"cards2\" style=\"margin-top:18px\"><p><strong>The problem.</strong> {}</p><p><strong>The change.</strong> {}</p></div>",
                e(&c.problem),
                e(&c.solution)
            );
            if c.before.is_some() || c.after.is_some() {
                h += "<div class=\"diagram\">";
                for (name, graph) in [("Today", &c.before), ("After", &c.after)] {
                    if let Some(g) = graph {
                        h += &format!(
                            "<h4>{name}</h4><div class=\"sheet\" style=\"padding:14px 14px 6px\">{}</div>",
                            K::graph_svg(g, 960.0, false)
                        );
                    }
                }
                h += K::LEGEND;
                h += "</div>";
            }
            if !c.wins.is_empty() {
                let wins: String = c.wins.iter().map(|w| format!("<li>{}</li>", e(w))).collect();
                h += &format!("<ul class=\"wins\">{wins}</ul>");
            }
            if !c.adr.is_empty() {
                h += &format!("<p class=\"small muted\" style=\"margin-top:14px;padding-left:14px;border-left:3px solid var(--mod)\">{}</p>", e(&c.adr));
            }
            h += "</article>";
        }
        h += "</section>";
        if !i.top_title.is_empty() {
            h += &format!(
                "<section><h2>Where to start</h2><h3 style=\"font-size:19px\">{}</h3><p style=\"margin-top:6px\">{}</p></section>",
                e(&i.top_title),
                e(&i.top_why)
            );
        }
        let model = model.unwrap_or("an agent").replace("cc.anthropic/", "");
        h + &format!("<footer>Made by {} from recent history and the code. It can be wrong: check each candidate against the code before acting.</footer></div></body></html>", e(&model))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn architecture_report() {
        let json = r#"{"summary":"Order intake is spread thin.","candidates":[{"title":"Collapse the intake pipeline","strength":"Strong","category":"in-process","files":["rs/a.rs"],"problem":"Six modules.","solution":"One.","wins":["Tests hit one interface"],"before":{"nodes":[{"id":"a","label":"Handler"},{"id":"b","label":"Validator"}],"edges":[{"from":"a","to":"b"}]},"after":{"nodes":[{"id":"x","label":"Intake","kind":"new"},{"id":"y","label":"Repo"}],"edges":[{"from":"x","to":"y"}]}},{"title":"","strength":"x"}],"top":{"title":"Collapse the intake pipeline","why":"Most churn."}}"#;
        let i = ArchitectureInsights::parse(&format!("```json\n{json}\n```")).unwrap();
        assert_eq!(i.candidates.len(), 1); // a candidate with no title is dropped
        assert_eq!(i.candidates[0].strength, "strong");
        let date = DateTime::from_timestamp(0, 0).unwrap();
        let html = ArchitectureReportRenderer::html("acme", &i, Some("cc.anthropic/sonnet-5-5"), date);
        for part in ["Where acme can get deeper", "Collapse the intake pipeline", "Today", "Where to start"] {
            assert!(html.contains(part), "{part}");
        }
        assert!(!html.contains("<script"));
        assert_eq!(html.matches("<svg").count(), 2);
        assert!(ArchitectureInsights::parse(r#"{"candidates":[]}"#).is_err());
    }
}
