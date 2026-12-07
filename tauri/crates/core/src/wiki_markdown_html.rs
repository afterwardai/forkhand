//! Port of `WikiMarkdownHTML.swift`. Markdown pages as HTML: headings, tables, lists, code, Mermaid diagrams, links between pages
//! and source citations. Everything an agent wrote is escaped before any markup is added, and only http(s) links and links to
//! other pages are made clickable.

use std::collections::{HashMap, HashSet};
use std::sync::LazyLock;

use regex::{Captures, Regex};

use crate::jobs_write::WikiPage;
use crate::report_kit::ReportKit;
use crate::text::{encode_path, plural};
use crate::wiki_site::{js_escape, WikiSite};

fn re(pattern: &str) -> Regex {
    Regex::new(pattern).expect("fixed pattern")
}

static INLINE_CODE: LazyLock<Regex> = LazyLock::new(|| re("`([^`\n]+)`"));
static INLINE_LINK: LazyLock<Regex> = LazyLock::new(|| re(r"\[([^\[\]]+)\]\(([^()\s]*)\)"));
static BOLD: LazyLock<Regex> = LazyLock::new(|| re(r"\*\*([^*]+)\*\*"));
static SOURCES_LINE: LazyLock<Regex> = LazyLock::new(|| re(r"^\**Sources?:?\**:?\s"));
static SOURCES_LABEL: LazyLock<Regex> = LazyLock::new(|| re(r"^\**Sources?:?\**:?\s*"));
static HEADING: LazyLock<Regex> = LazyLock::new(|| re(r"^(#{1,6})\s+"));
static CLOSING_HASHES: LazyLock<Regex> = LazyLock::new(|| re(r"\s*#+\s*$"));
static TABLE_RULE: LazyLock<Regex> = LazyLock::new(|| re(r"^\|?\s*:?-{2,}"));
static RULE: LazyLock<Regex> = LazyLock::new(|| re(r"^(-{3,}|\*{3,}|_{3,})$"));
static LIST_MARK: LazyLock<Regex> = LazyLock::new(|| re(r"^([-*+]|\d+[.)])\s+"));

/// A page's body and the headings to list beside it, as (anchor, title).
pub(crate) struct Rendered {
    pub html: String,
    pub toc: Vec<(String, String)>,
}

/// `*word*` as emphasis, only when the stars don't touch a word or another star on the outside.
fn emphasise(s: &str) -> String {
    let chars: Vec<char> = s.chars().collect();
    let joins = |c: Option<&char>| c.is_some_and(|c| c.is_alphanumeric() || *c == '_' || *c == '*');
    let mut out = String::with_capacity(s.len());
    let mut i = 0;
    while i < chars.len() {
        let opens = chars[i] == '*'
            && !joins(i.checked_sub(1).and_then(|j| chars.get(j)))
            && chars.get(i + 1).is_some_and(|c| *c != '*' && !c.is_whitespace());
        if opens {
            let close = chars.iter().skip(i + 2).position(|c| *c == '*').map(|p| p + i + 2);
            if let Some(end) = close.filter(|end| !joins(chars.get(end + 1))) {
                out.push_str("<em>");
                out.extend(&chars[i + 1..end]);
                out.push_str("</em>");
                i = end + 1;
                continue;
            }
        }
        out.push(chars[i]);
        i += 1;
    }
    out
}

fn cells(line: &str) -> Vec<String> {
    let mut t = line.trim();
    t = t.strip_prefix('|').unwrap_or(t);
    t = t.strip_suffix('|').unwrap_or(t);
    t.split('|').map(|c| c.trim().to_string()).collect()
}

struct Renderer<'a> {
    base: Option<&'a str>,
    pages: &'a HashMap<String, String>,
    out: String,
    paragraph: Vec<String>,
    /// Whether it is numbered, and its items.
    list: Option<(bool, Vec<String>)>,
}

impl Renderer<'_> {
    fn inline(&self, s: &str) -> String {
        WikiSite::inline(s, self.base, self.pages)
    }

    fn flush_paragraph(&mut self) {
        if self.paragraph.is_empty() {
            return;
        }
        let text = std::mem::take(&mut self.paragraph).join(" ");
        let html = if SOURCES_LINE.is_match(&text) {
            let rest = SOURCES_LABEL.replace(&text, "");
            let links = self.inline(&rest).replace("</a>, ", "</a>").replace("</span>, ", "</span>");
            format!("<p class=\"src\"><span>Sources</span>{links}</p>")
        } else {
            format!("<p>{}</p>", self.inline(&text))
        };
        self.out.push_str(&html);
    }

    fn flush_list(&mut self) {
        let Some((ordered, items)) = self.list.take() else { return };
        let tag = if ordered { "ol" } else { "ul" };
        let items: String = items.iter().map(|i| format!("<li>{}</li>", self.inline(i))).collect();
        self.out.push_str(&format!("<{tag}>{items}</{tag}>"));
    }

    fn flush(&mut self) {
        self.flush_paragraph();
        self.flush_list();
    }
}

impl WikiSite {
    /// A citation as a link to the code at the commit the wiki was written from, or plain text when the repository has no web
    /// host.
    pub(crate) fn cite(path: &str, start: Option<i64>, end: Option<i64>, base: Option<&str>) -> String {
        let e = ReportKit::esc;
        let range = |first: &str, then: &str| {
            start.map_or(String::new(), |s| match end {
                Some(x) => format!("{first}{s}{then}{x}"),
                None => format!("{first}{s}"),
            })
        };
        let label = format!("{path}{}", range(":", "-"));
        let Some(base) = base else { return format!("<span class=\"cite\">{}</span>", e(&label)) };
        let parts: Vec<String> = path.split('/').filter(|p| !p.is_empty()).map(encode_path).collect();
        let url = format!("{base}{}{}", parts.join("/"), range("#L", "-L"));
        format!("<a class=\"cite\" href=\"{}\" target=\"_blank\" rel=\"noopener\">{}</a>", e(&url), e(&label))
    }

    /// Inline Markdown. Code spans are set aside first so nothing inside them is touched. `pages` maps a lowercased title to
    /// its page's anchor.
    pub(crate) fn inline(s: &str, base: Option<&str>, pages: &HashMap<String, String>) -> String {
        let e = ReportKit::esc;
        let mut codes: Vec<String> = Vec::new();
        let text = INLINE_CODE.replace_all(s, |m: &Captures| {
            codes.push(m[1].to_string());
            format!("\u{1}{}\u{2}", codes.len() - 1)
        });
        let escaped = e(&text);
        let linked = INLINE_LINK.replace_all(&escaped, |m: &Captures| {
            let (label, url) = (&m[1], &m[2]);
            if url.is_empty() && (label.contains('.') || label.contains('/')) {
                let parts: Vec<&str> = label.split(':').collect();
                let numbers: Vec<i64> = match parts.split_last() {
                    Some((last, rest)) if !rest.is_empty() => last.split('-').filter_map(|n| n.parse().ok()).collect(),
                    _ => Vec::new(),
                };
                let path = if numbers.is_empty() { label.to_string() } else { parts[..parts.len() - 1].join(":") };
                return Self::cite(&path, numbers.first().copied(), numbers.get(1).copied(), base);
            }
            if url.starts_with("http://") || url.starts_with("https://") {
                return format!("<a href=\"{url}\" target=\"_blank\" rel=\"noopener\">{label}</a>");
            }
            let anchor = url.replace('#', "").replace('-', " ").to_lowercase();
            match pages.get(&label.to_lowercase()).or_else(|| pages.get(&anchor)) {
                Some(go) => format!("<a href=\"#{go}\" data-go=\"{go}\">{label}</a>"),
                None => label.to_string(),
            }
        });
        let mut out = emphasise(&BOLD.replace_all(&linked, "<strong>$1</strong>"));
        for (i, code) in codes.iter().enumerate().rev() {
            out = out.replace(&format!("\u{1}{i}\u{2}"), &format!("<code>{}</code>", e(code)));
        }
        out
    }

    pub(crate) fn render(
        markdown: &str,
        page_id: &str,
        title: &str,
        base: Option<&str>,
        pages: &HashMap<String, String>,
    ) -> Rendered {
        let e = ReportKit::esc;
        let lines: Vec<&str> = markdown.split('\n').collect();
        let mut r = Renderer { base, pages, out: String::new(), paragraph: Vec::new(), list: None };
        let mut toc = Vec::new();
        let mut i = 0;
        while i < lines.len() {
            let raw = lines[i];
            let line = raw.trim();
            if let Some(fence) = line.strip_prefix("```") {
                r.flush();
                let lang = fence.trim().to_lowercase();
                let mut body = Vec::new();
                i += 1;
                while i < lines.len() && !lines[i].trim().starts_with("```") {
                    body.push(lines[i]);
                    i += 1;
                }
                i += 1;
                let code = e(&body.join("\n"));
                if lang == "mermaid" {
                    r.out.push_str(&format!("<figure class=\"mm\"><pre class=\"mermaid\">{code}</pre><details><summary>Diagram source</summary><pre class=\"code\"><button class=\"copy\" type=\"button\">Copy</button><code>{code}</code></pre></details></figure>"));
                } else {
                    let data = if lang.is_empty() { String::new() } else { format!(" data-lang=\"{}\"", e(&lang)) };
                    r.out.push_str(&format!(
                        "<pre class=\"code\"{data}><button class=\"copy\" type=\"button\">Copy</button><code>{code}</code></pre>"
                    ));
                }
                continue;
            }
            if line.is_empty() {
                r.flush();
                i += 1;
                continue;
            }
            if let Some(m) = HEADING.captures(line) {
                r.flush();
                let level = m[1].len();
                let text = CLOSING_HASHES.replace(&line[m[0].len()..], "");
                if level == 1 {
                    // The page already shows its title.
                    if text.to_lowercase() != title.to_lowercase() {
                        let html = format!("<h2>{}</h2>", r.inline(&text));
                        r.out.push_str(&html);
                    }
                } else if level == 2 {
                    let id = format!("{page_id}-h{}", toc.len() + 1);
                    let html = format!("<h2 class=\"block\" id=\"{id}\">{}</h2>", r.inline(&text));
                    r.out.push_str(&html);
                    toc.push((id, text.into_owned()));
                } else {
                    let h = level.min(4);
                    let html = format!("<h{h}>{}</h{h}>", r.inline(&text));
                    r.out.push_str(&html);
                }
                i += 1;
                continue;
            }
            if line.starts_with('|') && lines.get(i + 1).is_some_and(|next| TABLE_RULE.is_match(next.trim())) {
                r.flush();
                let head = cells(line);
                i += 2;
                let mut rows = Vec::new();
                while i < lines.len() && lines[i].trim().starts_with('|') {
                    rows.push(cells(lines[i]));
                    i += 1;
                }
                let headings: String = head.iter().map(|c| format!("<th>{}</th>", r.inline(c))).collect();
                let body: String = rows
                    .iter()
                    .map(|row| {
                        let tds: String = (0..head.len())
                            .map(|c| format!("<td>{}</td>", r.inline(row.get(c).map_or("", String::as_str))))
                            .collect();
                        format!("<tr>{tds}</tr>")
                    })
                    .collect();
                r.out.push_str(&format!(
                    "<div class=\"tbl\"><table><thead><tr>{headings}</tr></thead><tbody>{body}</tbody></table></div>"
                ));
                continue;
            }
            if RULE.is_match(line) {
                r.flush();
                r.out.push_str("<hr>");
                i += 1;
                continue;
            }
            if let Some(quote) = line.strip_prefix('>') {
                r.flush();
                let html = format!("<blockquote>{}</blockquote>", r.inline(quote.trim()));
                r.out.push_str(&html);
                i += 1;
                continue;
            }
            if let Some(m) = LIST_MARK.find(line) {
                r.flush_paragraph();
                let ordered = line.starts_with(char::is_numeric);
                if r.list.as_ref().is_some_and(|(o, _)| *o != ordered) {
                    r.flush_list();
                }
                r.list.get_or_insert_with(|| (ordered, Vec::new())).1.push(line[m.end()..].to_string());
                i += 1;
                continue;
            }
            // A line that continues a list item.
            if raw.starts_with("  ") {
                if let Some(last) = r.list.as_mut().and_then(|(_, items)| items.last_mut()) {
                    last.push(' ');
                    last.push_str(line);
                    i += 1;
                    continue;
                }
            }
            r.flush_list();
            r.paragraph.push(line.to_string());
            i += 1;
        }
        r.flush();
        Rendered { html: r.out, toc }
    }

    /// A page that was written as cited Markdown.
    pub(crate) fn deep_article(p: &WikiPage, index: usize, pages: &[WikiPage]) -> String {
        let e = ReportKit::esc;
        let id = Self::slug(&p.title);
        let mut known = HashMap::new();
        for page in pages {
            known.entry(page.title.to_lowercase()).or_insert_with(|| Self::slug(&page.title));
        }
        let base = p.source_base.as_deref();
        let body = Self::render(p.markdown.as_deref().unwrap_or(""), &id, &p.title, base, &known);
        let mut h = format!("<article class=\"pg\" data-id=\"{id}\" data-group=\"{}\" hidden><header class=\"hero\">", e(&p.group));
        if !p.group.is_empty() {
            h.push_str(&format!("<p class=\"crumb\">{}</p>", e(&p.group)));
        }
        h.push_str(&format!("<h1>{}</h1>", e(&p.title)));
        if let Some(about) = p.about.as_deref().filter(|a| !a.is_empty()) {
            h.push_str(&format!("<p class=\"lead\">{}</p>", e(about)));
        }
        let sources = p.sources.as_deref().unwrap_or_default();
        let cited = sources.iter().map(|s| &s.path).collect::<HashSet<_>>().len();
        h.push_str(&format!(
            "<dl class=\"facts\"><div><dt>Sources checked</dt><dd>{cited} file{}</dd></div><div><dt>Citations</dt><dd>{}</dd></div>",
            plural(cited),
            sources.len()
        ));
        let diagrams = body.html.matches("class=\"mermaid\"").count();
        if diagrams > 0 {
            h.push_str(&format!("<div><dt>Diagrams</dt><dd>{diagrams}</dd></div>"));
        }
        h.push_str(&format!("</dl></header><div class=\"prose deep\">{}</div>", body.html));
        let mut toc = body.toc;
        if !p.files.is_empty() {
            let items: String = p.files.iter().map(|f| format!("<li>{}</li>", Self::cite(&f.path, None, None, base))).collect();
            h.push_str(&format!("<section class=\"block\" id=\"{id}-files\"><details><summary><h3>Relevant source files</h3></summary><ul class=\"files one\">{items}</ul></details></section>"));
            toc.push((format!("{id}-files"), "Relevant source files".into()));
        }
        h.push_str(&Self::read_next(p, pages, |q| q.about.as_deref().unwrap_or(&q.summary)));
        h.push_str(&Self::previous_and_next(index, pages));
        let toc: Vec<String> = toc.iter().map(|(a, t)| format!("[\"{a}\",\"{}\"]", js_escape(t))).collect();
        h.push_str(&format!("<script type=\"application/json\" class=\"toc\">[{}]</script>", toc.join(",")));
        h + "</article>"
    }
}
