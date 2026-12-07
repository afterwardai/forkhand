//! Port of `WikiSite.swift`. The wiki as one self-contained web page: a sidebar of pages, search, a diagram you can click through,
//! collapsible sections, copyable commands and a filterable glossary. Everything the agent wrote is escaped; the only script on
//! the page is the app's own.

use std::collections::{HashMap, HashSet};
use std::sync::LazyLock;

use chrono::{DateTime, Utc};
use regex::Regex;

use crate::jobs_write::WikiPage;
use crate::palette::{AppTheme, RGBA};
use crate::report_kit::{Graph, GraphLink, GraphNode, NodeKind, ReportKit};
use crate::text::medium_date;

pub struct WikiSite;

fn re(pattern: &str) -> Regex {
    Regex::new(pattern).expect("fixed pattern")
}

static CODE: LazyLock<Regex> = LazyLock::new(|| re("`([^`]+)`"));
static BOLD: LazyLock<Regex> = LazyLock::new(|| re(r"\*\*([^*]+)\*\*"));
static HEADING: LazyLock<Regex> = LazyLock::new(|| re(r"^#{1,6}\s+"));
static NUMBERED: LazyLock<Regex> = LazyLock::new(|| re(r"^\d+[.)]\s+"));

/// Text inside a JSON string in the page.
pub(crate) fn js_escape(s: &str) -> String {
    s.replace('\\', "\\\\").replace('"', "\\\"").replace('\n', " ")
}

/// Text inside a single-quoted attribute.
fn attribute(s: &str) -> String {
    s.replace('&', "&amp;").replace('\'', "&#39;").replace('<', "&lt;")
}

fn node_kind(raw: &str) -> NodeKind {
    match raw {
        "new" => NodeKind::New,
        "changed" => NodeKind::Changed,
        "removed" => NodeKind::Removed,
        _ => NodeKind::Existing,
    }
}

/// Names sort without their scope marks and case: `@inference/app` sits with the other inference packages, under "inference/app".
fn sort_key(title: &str) -> String {
    title.to_lowercase().trim_matches(['@', '_', '-', '.', ' ']).replace(['/', '_'], "-")
}

fn is_list_of_packages(group: &str) -> bool {
    ["packages", "more packages", "modules", "crates", "smaller packages"].contains(&group.to_lowercase().as_str())
}

impl WikiSite {
    pub fn slug(s: &str) -> String {
        let dashed: String = s.to_lowercase().chars().map(|c| if c.is_alphanumeric() { c } else { '-' }).collect();
        dashed.split('-').filter(|p| !p.is_empty()).collect::<Vec<_>>().join("-")
    }

    /// Paragraphs, bullets, numbered lists, small headings, fenced code, bold and inline code. Escaped first, so nothing the
    /// agent writes can become markup.
    pub fn markdown(text: &str) -> String {
        let e = ReportKit::esc;
        let inline = |s: &str| {
            let code = CODE.replace_all(&e(s), "<code>$1</code>").into_owned();
            BOLD.replace_all(&code, "<strong>$1</strong>").into_owned()
        };
        let flush_paragraph = |out: &mut String, paragraph: &mut Vec<String>| {
            if !paragraph.is_empty() {
                out.push_str(&format!("<p>{}</p>", inline(&paragraph.join(" "))));
                paragraph.clear();
            }
        };
        let flush_list = |out: &mut String, list: &mut Vec<String>, ordered: bool| {
            if !list.is_empty() {
                let tag = if ordered { "ol" } else { "ul" };
                let items: String = list.iter().map(|i| format!("<li>{}</li>", inline(i))).collect();
                out.push_str(&format!("<{tag}>{items}</{tag}>"));
                list.clear();
            }
        };
        let (mut out, mut paragraph, mut list) = (String::new(), Vec::new(), Vec::new());
        let mut ordered = false;
        let mut code: Option<Vec<&str>> = None;
        for raw in text.split('\n') {
            let line = raw.trim();
            if line.starts_with("```") {
                match code.take() {
                    Some(c) => out.push_str(&format!(
                        "<pre class=\"code\"><button class=\"copy\" type=\"button\">Copy</button><code>{}</code></pre>",
                        e(&c.join("\n"))
                    )),
                    None => {
                        flush_paragraph(&mut out, &mut paragraph);
                        flush_list(&mut out, &mut list, ordered);
                        code = Some(Vec::new());
                    }
                }
                continue;
            }
            if let Some(c) = &mut code {
                c.push(raw);
                continue;
            }
            if line.is_empty() {
                flush_paragraph(&mut out, &mut paragraph);
                flush_list(&mut out, &mut list, ordered);
                continue;
            }
            if let Some(m) = HEADING.find(line) {
                flush_paragraph(&mut out, &mut paragraph);
                flush_list(&mut out, &mut list, ordered);
                out.push_str(&format!("<h4>{}</h4>", inline(&line[m.end()..])));
                continue;
            }
            if let Some(item) = line.strip_prefix("- ").or_else(|| line.strip_prefix("* ")) {
                flush_paragraph(&mut out, &mut paragraph);
                if ordered {
                    flush_list(&mut out, &mut list, ordered);
                }
                ordered = false;
                list.push(item.to_string());
                continue;
            }
            if let Some(m) = NUMBERED.find(line) {
                flush_paragraph(&mut out, &mut paragraph);
                if !ordered {
                    flush_list(&mut out, &mut list, ordered);
                }
                ordered = true;
                list.push(line[m.end()..].to_string());
                continue;
            }
            flush_list(&mut out, &mut list, ordered);
            paragraph.push(line.to_string());
        }
        if let Some(c) = code {
            out.push_str(&format!("<pre class=\"code\"><code>{}</code></pre>", e(&c.join("\n"))));
        }
        flush_paragraph(&mut out, &mut paragraph);
        flush_list(&mut out, &mut list, ordered);
        out
    }

    fn graph(p: &WikiPage, index: usize) -> String {
        if p.nodes.len() < 2 {
            return String::new();
        }
        let graph = Graph {
            nodes: p
                .nodes
                .iter()
                .map(|n| GraphNode { id: n.id.clone(), label: n.label.clone(), kind: node_kind(&n.kind), note: None })
                .collect(),
            links: p
                .links
                .iter()
                .map(|l| GraphLink {
                    from: l.from.clone(),
                    to: l.to.clone(),
                    label: Some(l.label.clone()).filter(|s| !s.is_empty()),
                })
                .collect(),
        };
        let svg = ReportKit::graph_svg(&graph, 780.0, true)
            .replace("\"ah\"", &format!("\"ah{index}\""))
            .replace("url(#ah)", &format!("url(#ah{index})"));
        let data: Vec<String> = p
            .nodes
            .iter()
            .map(|n| {
                format!("\"{}\":{{\"label\":\"{}\",\"note\":\"{}\"}}", js_escape(&n.id), js_escape(&n.label), js_escape(&n.note))
            })
            .collect();
        [
            format!("<section class=\"block map\" id=\"{}-map\"><h3>How the parts connect</h3>", Self::slug(&p.title)),
            "<p class=\"hint\">Click a part to trace what it calls and what calls it.</p>".into(),
            format!("<div class=\"mapwrap\"><div class=\"svgbox\" data-nodes='{{{}}}'>{svg}</div>", attribute(&data.join(","))),
            "<aside class=\"inspect\" aria-live=\"polite\"><p class=\"empty\">Pick a part of the diagram to read about it.</p></aside></div></section>".into(),
        ]
        .join("\n")
    }

    /// Links to the pages this one names as related; `blurb` is what is said under each.
    pub(crate) fn read_next(p: &WikiPage, pages: &[WikiPage], blurb: impl Fn(&WikiPage) -> &str) -> String {
        let e = ReportKit::esc;
        let mut known: HashMap<String, &WikiPage> = HashMap::new();
        for page in pages {
            known.entry(page.title.to_lowercase()).or_insert(page);
        }
        let links: String = p
            .related
            .iter()
            .filter_map(|t| known.get(&t.to_lowercase()))
            .filter(|q| q.title != p.title)
            .map(|q| {
                let slug = Self::slug(&q.title);
                let text: String = blurb(q).chars().take(90).collect();
                format!("<a href=\"#{slug}\" data-go=\"{slug}\"><b>{}</b><span>{}</span></a>", e(&q.title), e(&text))
            })
            .collect();
        if links.is_empty() {
            return links;
        }
        format!("<section class=\"block\"><h3>Read next</h3><div class=\"rel\">{links}</div></section>")
    }

    pub(crate) fn previous_and_next(index: usize, pages: &[WikiPage]) -> String {
        let link = |page: Option<&WikiPage>, class: &str, word: &str| match page {
            Some(p) => {
                let slug = Self::slug(&p.title);
                format!("<a{class} href=\"#{slug}\" data-go=\"{slug}\"><small>{word}</small>{}</a>", ReportKit::esc(&p.title))
            }
            None => "<span></span>".into(),
        };
        format!(
            "<nav class=\"pn\">{}{}</nav>",
            link(index.checked_sub(1).and_then(|i| pages.get(i)), "", "Previous"),
            link(pages.get(index + 1), " class=\"nx\"", "Next")
        )
    }

    fn article(p: &WikiPage, index: usize, pages: &[WikiPage]) -> String {
        if p.markdown.is_some() {
            return Self::deep_article(p, index, pages);
        }
        let e = ReportKit::esc;
        let id = Self::slug(&p.title);
        let mut h = format!("<article class=\"pg\" data-id=\"{id}\" data-group=\"{}\" hidden><header class=\"hero\">", e(&p.group));
        if !p.group.is_empty() {
            h.push_str(&format!("<p class=\"crumb\">{}</p>", e(&p.group)));
        }
        h.push_str(&format!("<h1>{}</h1>", e(&p.title)));
        if !p.summary.is_empty() {
            h.push_str(&format!("<p class=\"lead\">{}</p>", e(&p.summary)));
        }
        if !p.facts.is_empty() {
            let facts: String =
                p.facts.iter().map(|f| format!("<div><dt>{}</dt><dd>{}</dd></div>", e(&f.label), e(&f.value))).collect();
            h.push_str(&format!("<dl class=\"facts\">{facts}</dl>"));
        }
        h.push_str("</header>");
        let mut toc: Vec<(String, String)> = Vec::new();
        let graph = Self::graph(p, index);
        if !graph.is_empty() {
            h.push_str(&graph);
            toc.push((format!("{id}-map"), "How the parts connect".into()));
        }
        for (i, s) in p.sections.iter().enumerate() {
            let section = format!("{id}-s{i}");
            if s.title.is_empty() {
                h.push_str(&format!("<section class=\"block prose\">{}</section>", Self::markdown(&s.body)));
            } else {
                h.push_str(&format!(
                    "<section class=\"block\" id=\"{section}\"><details open><summary><h3>{}</h3></summary><div class=\"prose\">{}</div></details></section>",
                    e(&s.title),
                    Self::markdown(&s.body)
                ));
                toc.push((section, s.title.clone()));
            }
        }
        if !p.commands.is_empty() {
            h.push_str(&format!("<section class=\"block\" id=\"{id}-cmd\"><h3>Commands</h3><ul class=\"cmds\">"));
            for c in &p.commands {
                let note = if c.note.is_empty() { String::new() } else { format!("<span>{}</span>", e(&c.note)) };
                let command = e(&c.command);
                h.push_str(&format!("<li><div><strong>{}</strong>{note}</div><div class=\"cmd\"><code>{command}</code><button class=\"copy\" type=\"button\" data-copy=\"{command}\">Copy</button></div></li>", e(&c.label)));
            }
            h.push_str("</ul></section>");
            toc.push((format!("{id}-cmd"), "Commands".into()));
        }
        let filter = |what: &str, count: usize| {
            if count <= 6 {
                return String::new();
            }
            format!("<input class=\"filter\" type=\"search\" placeholder=\"Filter {what}\" aria-label=\"Filter {what}\" data-filter=\"{what}\">")
        };
        if !p.files.is_empty() {
            let items: String = p
                .files
                .iter()
                .map(|f| {
                    let search = format!("{} {}", f.path, f.role).to_lowercase();
                    format!("<li data-t=\"{}\"><code>{}</code><span>{}</span></li>", e(&search), e(&f.path), e(&f.role))
                })
                .collect();
            h.push_str(&format!(
                "<section class=\"block\" id=\"{id}-files\"><h3>Key files</h3>{}<ul class=\"files\">{items}</ul></section>",
                filter("files", p.files.len())
            ));
            toc.push((format!("{id}-files"), "Key files".into()));
        }
        if !p.terms.is_empty() {
            let items: String = p
                .terms
                .iter()
                .map(|t| {
                    let search = format!("{} {}", t.term, t.meaning).to_lowercase();
                    format!("<div data-t=\"{}\"><dt>{}</dt><dd>{}</dd></div>", e(&search), e(&t.term), e(&t.meaning))
                })
                .collect();
            h.push_str(&format!(
                "<section class=\"block\" id=\"{id}-terms\"><h3>Terms</h3>{}<dl class=\"terms\">{items}</dl></section>",
                filter("terms", p.terms.len())
            ));
            toc.push((format!("{id}-terms"), "Terms".into()));
        }
        h.push_str(&Self::read_next(p, pages, |q| &q.summary));
        h.push_str(&Self::previous_and_next(index, pages));
        let toc: Vec<String> = toc.iter().map(|(a, t)| format!("[\"{a}\",\"{}\"]", js_escape(t))).collect();
        h.push_str(&format!("<script type=\"application/json\" class=\"toc\">[{}]</script>", toc.join(",")));
        h + "</article>"
    }

    /// The wiki in the app's own colours. Without a theme it is the standalone light page, which is what "Save HTML" and "Open
    /// in browser" share with others.
    pub fn html_themed(
        repo: &str,
        pages: &[WikiPage],
        model: Option<&str>,
        date: DateTime<Utc>,
        theme: Option<AppTheme>,
    ) -> String {
        let page = Self::html(repo, pages, model, date);
        match theme {
            Some(theme) => Self::themed(page, theme),
            None => page,
        }
    }

    /// Lays a theme over the page: the same roles (page, sheet, text, rule, accent) filled from the palette, the app's system
    /// font, and diagrams drawn in the same colours. It is added after the page's own style, so the layout is untouched.
    fn themed(page: String, theme: AppTheme) -> String {
        let p = theme.palette();
        let rgba = |c: RGBA, a: f64| {
            format!("rgba({},{},{},{a})", (c.red() * 255.0) as i64, (c.green() * 255.0) as i64, (c.blue() * 255.0) as i64)
        };
        let (foreground, muted, border, secondary) = (p.foreground.css(), p.muted.css(), p.border.css(), p.secondary.css());
        let (card, background, strong) = (p.card.css(), p.background.css(), p.border_strong.css());
        let scheme = if theme.is_dark() { "dark" } else { "light" };
        let css = [
            "<style>".to_string(),
            format!(
                ":root{{--paper:{background};--sheet:{card};--ink:{foreground};--ink2:{muted};--ink3:{};--rule:{border};--wash:{secondary};--cobalt:{};--cobalt-soft:{};--add:{};color-scheme:{scheme}}}",
                p.faint.css(),
                p.accent.css(),
                rgba(p.accent, 0.15),
                p.success.css()
            ),
            "html{background:var(--paper)}".into(),
            "body{font-family:-apple-system,BlinkMacSystemFont,\"SF Pro Text\",\"Helvetica Neue\",system-ui,sans-serif;font-size:14px}".into(),
            "h1{font-family:inherit;font-size:28px;line-height:1.2;letter-spacing:-.01em;font-weight:600}".into(),
            "h2,h3,h4{font-family:inherit}".into(),
            format!(".deep a{{text-decoration-color:{}}}", rgba(p.accent, 0.45)),
            format!("pre.code,.cmd{{background:{};color:{foreground};border:1px solid {border}}}", p.inset.css()),
            format!("pre.code[data-lang]::before{{background:{secondary};color:{muted};border:1px solid {border}}}"),
            format!("pre.code .copy{{background:{secondary};border-color:{border};color:{muted}}}"),
            format!(".cmd code{{color:{foreground}}}"),
            format!("#results mark{{background:{};color:inherit}}", rgba(p.warning, 0.35)),
            format!("::selection{{background:{}}}", rgba(p.accent, 0.35)),
            "</style>".into(),
        ]
        .join("\n");
        let colours = [
            ("background", &card),
            ("primaryColor", &secondary),
            ("primaryTextColor", &foreground),
            ("primaryBorderColor", &strong),
            ("lineColor", &muted),
            ("secondaryColor", &card),
            ("tertiaryColor", &background),
            ("textColor", &foreground),
            ("mainBkg", &secondary),
            ("nodeBorder", &strong),
            ("clusterBkg", &background),
            ("clusterBorder", &strong),
            ("edgeLabelBackground", &card),
            ("actorBkg", &secondary),
            ("actorBorder", &strong),
            ("actorTextColor", &foreground),
            ("signalColor", &muted),
            ("signalTextColor", &foreground),
            ("labelBoxBkgColor", &secondary),
            ("labelBoxBorderColor", &strong),
            ("labelTextColor", &foreground),
            ("noteBkgColor", &card),
            ("noteTextColor", &foreground),
            ("noteBorderColor", &strong),
            ("activationBkgColor", &card),
            ("sequenceNumberColor", &background),
        ];
        let colours: Vec<String> = colours.iter().map(|(name, value)| format!("{name}:'{value}'")).collect();
        let vars = format!("{{darkMode:{},{}}}", theme.is_dark(), colours.join(","));
        let mut out = page.replace("theme:'neutral'", &format!("theme:'base',themeVariables:{vars}"));
        match out.find("</head>") {
            Some(head) => out.insert_str(head, &css),
            None => out = css + &out,
        }
        out
    }

    /// `date` is now in Swift unless the caller says otherwise.
    pub fn html(repo: &str, pages: &[WikiPage], model: Option<&str>, date: DateTime<Utc>) -> String {
        let e = ReportKit::esc;
        let mut seen = HashSet::new();
        let pages: Vec<WikiPage> = pages.iter().filter(|p| seen.insert(Self::slug(&p.title))).cloned().collect();
        let nav = Self::tree(&pages);
        let by = model.map(|m| format!(" by {}", e(&m.replace("cc.anthropic/", "")))).unwrap_or_default();
        let mut h = format!(
            "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><title>{} wiki</title><style>{}{}</style></head><body>",
            e(repo),
            include_str!("../assets/wiki.css"),
            include_str!("../assets/wiki-deep.css")
        );
        h.push_str(&format!(
            "<div class=\"shell\"><aside class=\"side\"><div class=\"brand\"><b>{}</b><span>Wiki · {} pages</span></div>",
            e(repo),
            pages.len()
        ));
        h.push_str("<div class=\"search\"><input id=\"q\" type=\"search\" placeholder=\"Search the wiki\" autocomplete=\"off\" aria-label=\"Search the wiki\"><kbd>/</kbd></div>");
        h.push_str(&format!(
            "<nav id=\"nav\">{nav}</nav><p class=\"made\">Written from the code on {}{by}.</p></aside>",
            e(&medium_date(date))
        ));
        h.push_str("<main class=\"main\"><div id=\"results\" hidden></div><div id=\"pages\">");
        for (i, p) in pages.iter().enumerate() {
            h.push_str(&Self::article(p, i, &pages));
        }
        let diagrams = if pages.iter().any(|p| p.markdown.as_deref().unwrap_or("").contains("```mermaid")) {
            "<script src=\"https://cdn.jsdelivr.net/npm/mermaid@10.9.1/dist/mermaid.min.js\" onload=\"window.__mm(document.querySelector('.pg:not([hidden])'))\" onerror=\"window.__mmFailed=1;window.__mm(document.querySelector('.pg:not([hidden])'))\"></script>"
        } else {
            ""
        };
        h.push_str(&format!(
            "</div></main><aside class=\"rail\" id=\"rail\" aria-label=\"On this page\"></aside></div><script>{}{}{}</script>{diagrams}</body></html>",
            include_str!("../assets/wiki-mermaid.js"),
            include_str!("../assets/wiki.js"),
            include_str!("../assets/wiki-tree.js")
        ));
        h
    }

    /// The navigation as a file tree, the way a vault's explorer shows it: each section a folder that opens and closes, its pages
    /// inside it in reading order. A folder that is only a list of packages is sorted by name, since no order was meant.
    pub fn tree(pages: &[WikiPage]) -> String {
        let e = ReportKit::esc;
        let link = |p: &&WikiPage| {
            let slug = Self::slug(&p.title);
            format!("<a href=\"#{slug}\" data-go=\"{slug}\" data-title=\"{}\">{}</a>", e(&p.title.to_lowercase()), e(&p.title))
        };
        let mut order: Vec<&str> = Vec::new();
        let mut by: HashMap<&str, Vec<&WikiPage>> = HashMap::new();
        for p in pages {
            if !by.contains_key(p.group.as_str()) {
                order.push(&p.group);
            }
            by.entry(&p.group).or_default().push(p);
        }
        let folders: Vec<&str> = order.into_iter().filter(|g| !g.is_empty()).collect();
        let mut out: String = by.get("").map(|v| v.iter().map(link).collect()).unwrap_or_default();
        for (i, group) in folders.iter().enumerate() {
            let mut items = by.get(group).cloned().unwrap_or_default();
            if is_list_of_packages(group) {
                items.sort_by_key(|p| sort_key(&p.title));
            }
            // A few folders all start open; many start closed but the first, and the one you are in opens itself.
            let open = if folders.len() <= 5 || i == 0 { " open" } else { "" };
            out.push_str(&format!(
                "<details class=\"fold\" data-f=\"{}\"{open}><summary><span>{}</span><em>{}</em></summary><div class=\"kids\">",
                e(group),
                e(group),
                items.len()
            ));
            out.push_str(&items.iter().map(link).collect::<String>());
            out.push_str("</div></details>");
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::jobs_write::{File, Source, WikiPages};

    fn site(pages: &[WikiPage]) -> String {
        WikiSite::html("demo", pages, None, Utc::now())
    }

    #[test]
    fn structured_pages_and_site() {
        let json = r#"
        {"pages":[{"group":"","title":"Overview","summary":"A git client.","facts":[{"label":"Language","value":"Swift"}],
         "diagram":{"nodes":[{"id":"app","label":"App","note":"The UI"},{"id":"core","label":"Core","note":"Logic <b>"},{"id":"x","label":"","note":""}],"edges":[{"from":"app","to":"core","label":"calls"},{"from":"app","to":"zzz"}]},
         "sections":[{"title":"Flow","body":"The **app** calls `core`.\n\n- one\n- two\n\n```\nswift test\n```"}],
         "files":[{"path":"Sources/App.swift","role":"entry"}],"commands":[{"label":"Test","command":"swift test"}],
         "terms":[{"term":"Job","meaning":"a run"}],"related":["Core","Missing"]},
         {"group":"Packages","title":"Core","summary":"The logic.","sections":[{"title":"","body":"Pure functions."}]},
         {"title":"Empty"}]}
        "#;
        let pages = WikiPages::parse(json).unwrap();
        assert_eq!(pages.len(), 2);
        assert_eq!(pages[0].nodes.len(), 2); // the nameless node is dropped
        assert_eq!(pages[0].links.len(), 1); // the edge to an unknown node is dropped
        assert!(pages[0].body().contains("App → Core"));
        assert_eq!(WikiPages::decode(&WikiPages::encode(&pages)), pages);
        let html = site(&pages);
        assert!(html.contains("data-id=\"overview\"") && html.contains("data-id=\"core\""));
        assert!(html.contains("class=\"gn\"")); // the diagram is clickable
        assert!(html.contains("<strong>app</strong>") && html.contains("<code>core</code>") && html.contains("class=\"code\""));
        assert!(!(html.contains("<b>\"") && html.contains("Logic <b>"))); // agent text is escaped
        assert!(html.contains("Read next") && html.contains("data-copy=\"swift test\""));
    }

    #[test]
    fn legacy_body_pages() {
        let pages = WikiPages::decode("<!--page:Packages|book-->\nOrder book.");
        assert_eq!(pages[0].body(), "Order book.");
        assert!(site(&pages).contains("Order book."));
    }

    #[test]
    fn markdown_pages_render_with_diagrams_tables_and_citations() {
        let mut p = WikiPage::new("Architecture", "Order flow");
        p.about = Some("A request end to end.".into());
        p.source_base = Some("https://github.com/o/r/blob/abc/".into());
        p.markdown = Some("# Order flow\n\nThe **router** calls `match()`. See [Glossary](#glossary).\n\n## Steps\n\n```mermaid\nflowchart TD\n  A[\"Buyer <b>\"] --> B[Router]\n```\n\nSources: [rs/router/src/main.rs:10-20](), [rs/book/src/lib.rs]()\n\n| Part | Job |\n| --- | --- |\n| `router` | quotes <script> |\n\n- one\n- two\n\n```rust\nfn main() {}\n```\n\n[bad](javascript:alert(1)) and [site](https://example.com).".into());
        p.sources = Some(vec![
            Source { path: "rs/router/src/main.rs".into(), start: Some(10), end: Some(20) },
            Source { path: "rs/book/src/lib.rs".into(), start: None, end: None },
        ]);
        p.files = vec![File { path: "rs/router/src/main.rs".into(), role: String::new() }];
        let mut g = WikiPage::new("", "Glossary");
        g.summary = "Words.".into();
        let html = site(&[p.clone(), g.clone()]);
        assert!(html.contains("<pre class=\"mermaid\">flowchart TD") && html.contains("mermaid.min.js"));
        assert!(html.contains("href=\"https://github.com/o/r/blob/abc/rs/router/src/main.rs#L10-L20\""));
        assert!(html.contains("class=\"src\"") && html.contains("<th>Part</th>"));
        assert!(html.contains("<td><code>router</code></td>") && html.contains("data-lang=\"rust\""));
        assert!(html.contains("data-go=\"glossary\">Glossary</a>") && html.contains("<strong>router</strong>"));
        assert!(html.contains("<code>match()</code>"));
        // What an agent wrote is never markup.
        assert!(!html.contains("<script> |") && !html.contains("Buyer <b>") && !html.contains("href=\"javascript"));
        assert!(html.contains("href=\"https://example.com\"") && html.contains("id=\"order-flow-h1\""));
        assert_eq!(html.matches(">Order flow</h1>").count(), 1); // the title is shown once
        // It survives being saved, and pages saved before this still load.
        assert_eq!(WikiPages::decode(&WikiPages::encode(&[p.clone(), g.clone()])), [p.clone(), g.clone()]);
        assert_eq!(Some(p.body()), p.markdown);
        assert!(!site(&[g]).contains("mermaid.min.js"));
    }

    #[test]
    fn emphasis_leaves_stars_inside_words_alone() {
        let none = HashMap::new();
        let inline = |s| WikiSite::inline(s, None, &none);
        assert_eq!(inline("an *odd* one"), "an <em>odd</em> one");
        assert_eq!(inline("2*3*4 and a * b *"), "2*3*4 and a * b *");
        assert_eq!(inline("`*not*`"), "<code>*not*</code>");
    }

    #[test]
    fn the_wiki_takes_the_apps_theme() {
        let mut page = WikiPage::new("", "Overview");
        page.markdown = Some("# Overview\n\n```mermaid\nflowchart TD\n A-->B\n```".into());
        let pages = [page];
        let when = Utc::now();
        let themed = |theme| WikiSite::html_themed("r", &pages, None, when, theme);
        let plain = WikiSite::html("r", &pages, None, when);
        let dark = themed(Some(AppTheme::DarkDefault));
        assert!(!plain.contains("#0d1117"));
        assert!(dark.contains("--paper:#0d1117") && dark.contains("color-scheme:dark"));
        assert!(dark.contains("theme:'base',themeVariables:") && !dark.contains("theme:'neutral'"));
        assert!(themed(Some(AppTheme::LightDefault)).contains("color-scheme:light"));
        assert_eq!(themed(None), plain);
    }

    #[test]
    fn sections_are_folders_and_a_package_list_is_sorted_by_name() {
        let mut pages = vec![WikiPage::new("", "Overview")];
        for n in ["inference-chat", "inference-db", "@inference/app", "arc-cli", "@inference/auth", "canary-runner"] {
            pages.push(WikiPage::new("Packages", n));
        }
        pages.push(WikiPage::new("Core flows", "Settlement"));
        pages.push(WikiPage::new("Core flows", "Order lifecycle"));
        let nav = WikiSite::tree(&pages);
        let order = [
            "Overview", "arc-cli", "canary-runner", "@inference/app", "@inference/auth", "inference-chat", "inference-db",
            "Settlement", "Order lifecycle",
        ];
        // Packages by name; a section that has an order keeps it.
        let at: Vec<usize> = order.iter().map(|t| nav.find(&format!(">{t}</a>")).unwrap()).collect();
        assert!(at.windows(2).all(|w| w[0] < w[1]));
        assert!(nav.contains("<details class=\"fold\" data-f=\"Packages\" open><summary><span>Packages</span><em>6</em></summary>"));
        assert!(nav.starts_with("<a href=\"#overview\"")); // a page in no section sits above the folders
        let many: Vec<WikiPage> = (0..8).map(|i| WikiPage::new(format!("S{i}"), format!("P{i}"))).collect();
        let folded = WikiSite::tree(&many);
        assert!(folded.contains("data-f=\"S0\" open>") && folded.contains("data-f=\"S3\">"));
        assert!(site(&pages).contains("wiki-folds"));
    }
}
