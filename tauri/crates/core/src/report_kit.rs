//! Port of `ReportKit.swift`: the building blocks of the generated reports: escaping, the stylesheet, a treemap and a layered flow
//! diagram, both drawn as inline SVG. Reports are made from these, not written by an agent, so they look the same every time and
//! need no network.

use std::collections::{HashMap, HashSet};

#[derive(Debug, Clone, PartialEq)]
pub struct Item {
    pub id: String,
    pub value: f64,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Area {
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum NodeKind {
    New,
    Changed,
    Removed,
    Existing,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct GraphNode {
    pub id: String,
    pub label: String,
    pub kind: NodeKind,
    pub note: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct GraphLink {
    pub from: String,
    pub to: String,
    pub label: Option<String>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Graph {
    pub nodes: Vec<GraphNode>,
    pub links: Vec<GraphLink>,
}

/// One decimal place, as the drawings use.
pub(crate) fn r(v: f64) -> String {
    format!("{v:.1}")
}

pub struct ReportKit;

impl ReportKit {
    pub const CSS: &'static str = include_str!("../assets/report.css");

    pub fn esc(s: &str) -> String {
        s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('"', "&quot;")
    }

    /// Cuts to `n` characters with an ellipsis at the start of a path-like string, or at the end otherwise.
    pub fn shorten(s: &str, n: usize) -> String {
        let count = s.chars().count();
        if count <= n || n <= 3 {
            return s.to_string();
        }
        if s.contains('/') {
            let tail: String = s.chars().skip(count - (n - 2).max(1)).collect();
            return format!("…{tail}");
        }
        s.chars().take(n - 1).chain(['…']).collect()
    }

    pub fn compact(n: i64) -> String {
        if n >= 1000 {
            format!("{:.1}k", n as f64 / 1000.0)
        } else {
            n.to_string()
        }
    }

    // Treemap

    /// Squarified treemap: tiles with areas proportional to `value`, kept as close to square as possible so labels stay readable.
    pub fn squarify(items: &[Item], area: Area) -> HashMap<String, Area> {
        let mut list: Vec<&Item> = items.iter().filter(|i| i.value > 0.0).collect();
        list.sort_by(|a, b| b.value.total_cmp(&a.value).then_with(|| a.id.cmp(&b.id)));
        let total: f64 = list.iter().map(|i| i.value).sum();
        let mut out = HashMap::new();
        if total <= 0.0 || area.w <= 0.0 || area.h <= 0.0 {
            return out;
        }
        let scale = area.w * area.h / total;
        let mut free = area;
        let mut row: Vec<&Item> = Vec::new();

        let worst = |row: &[&Item], side: f64| {
            let areas = row.iter().map(|i| i.value * scale);
            let sum: f64 = areas.clone().sum();
            let max = areas.clone().fold(0.0, f64::max);
            let min = areas.fold(f64::INFINITY, f64::min);
            if sum <= 0.0 || min <= 0.0 || !min.is_finite() {
                return f64::INFINITY;
            }
            (side * side * max / (sum * sum)).max((sum * sum) / (side * side * min))
        };
        let mut layout = |row: &[&Item], free: &mut Area| {
            let size: f64 = row.iter().map(|i| i.value * scale).sum();
            if free.w >= free.h {
                // lay the row down the left edge
                let w = size / free.h;
                let mut y = free.y;
                for item in row {
                    let h = item.value * scale / w;
                    out.insert(item.id.clone(), Area { x: free.x, y, w, h });
                    y += h;
                }
                *free = Area { x: free.x + w, y: free.y, w: free.w - w, h: free.h };
            } else {
                // or along the top edge
                let h = size / free.w;
                let mut x = free.x;
                for item in row {
                    let w = item.value * scale / h;
                    out.insert(item.id.clone(), Area { x, y: free.y, w, h });
                    x += w;
                }
                *free = Area { x: free.x, y: free.y + h, w: free.w, h: free.h - h };
            }
        };
        for item in list {
            let side = free.w.min(free.h);
            let with: Vec<&Item> = row.iter().copied().chain([item]).collect();
            if row.is_empty() || worst(&with, side) <= worst(&row, side) {
                row = with;
            } else {
                layout(&row, &mut free);
                row = vec![item];
            }
        }
        if !row.is_empty() {
            layout(&row, &mut free);
        }
        out
    }

    // Flow diagram

    /// Layers: each node sits one step right of the furthest node that points at it (cycles are broken at the edge that closes
    /// them).
    pub fn layers(g: &Graph) -> HashMap<String, usize> {
        let mut out: HashMap<&str, Vec<&str>> = HashMap::new();
        for l in g.links.iter().filter(|l| l.from != l.to) {
            out.entry(&l.from).or_default().push(&l.to);
        }
        // false while visiting, true when done
        let mut state: HashMap<&str, bool> = HashMap::new();
        let mut back: HashSet<(&str, &str)> = HashSet::new();
        fn visit<'a>(
            n: &'a str,
            out: &HashMap<&'a str, Vec<&'a str>>,
            state: &mut HashMap<&'a str, bool>,
            back: &mut HashSet<(&'a str, &'a str)>,
        ) {
            state.insert(n, false);
            for &m in out.get(n).into_iter().flatten() {
                match state.get(m) {
                    Some(false) => {
                        back.insert((n, m));
                    }
                    None => visit(m, out, state, back),
                    Some(true) => {}
                }
            }
            state.insert(n, true);
        }
        for n in &g.nodes {
            if !state.contains_key(n.id.as_str()) {
                visit(&n.id, &out, &mut state, &mut back);
            }
        }
        let mut layer: HashMap<String, usize> = g.nodes.iter().map(|n| (n.id.clone(), 0)).collect();
        for _ in 0..g.nodes.len() + 2 {
            let mut changed = false;
            for l in g.links.iter().filter(|l| l.from != l.to && !back.contains(&(l.from.as_str(), l.to.as_str()))) {
                if let (Some(&a), Some(&b)) = (layer.get(&l.from), layer.get(&l.to)) {
                    if b < a + 1 {
                        layer.insert(l.to.clone(), a + 1);
                        changed = true;
                    }
                }
            }
            if !changed {
                break;
            }
        }
        layer
    }

    /// An inline SVG of the graph, left to right. The Swift defaults are a width of 960 and not interactive.
    pub fn graph_svg(g: &Graph, width: f64, interactive: bool) -> String {
        if g.nodes.is_empty() {
            return String::new();
        }
        let layer = Self::layers(g);
        let count = layer.values().max().copied().unwrap_or(0) + 1;
        let mut columns: Vec<Vec<&GraphNode>> = vec![Vec::new(); count];
        for n in &g.nodes {
            columns[layer.get(&n.id).copied().unwrap_or(0)].push(n);
        }
        // Order each column by the average row of what points into it, so lines cross less.
        let mut row: HashMap<&str, f64> =
            columns[0].iter().enumerate().map(|(i, n)| (n.id.as_str(), i as f64)).collect();
        for column in columns.iter_mut().skip(1) {
            let barycenter = |n: &GraphNode| {
                let sources: Vec<f64> =
                    g.links.iter().filter(|l| l.to == n.id).filter_map(|l| row.get(l.from.as_str()).copied()).collect();
                if sources.is_empty() {
                    99.0
                } else {
                    sources.iter().sum::<f64>() / sources.len() as f64
                }
            };
            column.sort_by(|a, b| barycenter(a).total_cmp(&barycenter(b)).then_with(|| a.id.cmp(&b.id)));
            for (i, n) in column.iter().enumerate() {
                row.insert(&n.id, i as f64);
            }
        }
        let node_w = f64::min(176.0, (width - 40.0) / count as f64 - 44.0);
        let (node_h, gap_y, pad) = (52.0, 22.0, 20.0);
        let max_rows = columns.iter().map(Vec::len).max().unwrap_or(1);
        let height = max_rows as f64 * (node_h + gap_y) - gap_y + pad * 2.0;
        let gap_x = if count > 1 { (width - pad * 2.0 - node_w) / (count - 1) as f64 } else { 0.0 };
        let mut pos: HashMap<&str, (f64, f64)> = HashMap::new();
        for (c, column) in columns.iter().enumerate() {
            let column_h = column.len() as f64 * (node_h + gap_y) - gap_y;
            for (i, n) in column.iter().enumerate() {
                pos.insert(&n.id, (pad + c as f64 * gap_x, (height - column_h) / 2.0 + i as f64 * (node_h + gap_y)));
            }
        }
        let style = |kind| match kind {
            NodeKind::New => ("#E5EBFC", "#2749D8", "", true),
            NodeKind::Changed => ("#FBF1DC", "#B7791F", "", true),
            NodeKind::Removed => ("#F8E4E0", "#B3402F", "5 4", false),
            NodeKind::Existing => ("#FFFFFF", "#AEB8CA", "", false),
        };
        let mut svg = format!("<svg viewBox=\"0 0 {} {}\" width=\"100%\" role=\"img\">", width as i64, height as i64);
        svg += "<defs><marker id=\"ah\" viewBox=\"0 0 10 10\" refX=\"9\" refY=\"5\" markerWidth=\"7\" markerHeight=\"7\" orient=\"auto-start-reverse\"><path d=\"M0 1L9 5L0 9z\" fill=\"#7C879B\"/></marker></defs>";
        let mut labels = String::new();
        for l in &g.links {
            let (Some(&a), Some(&b)) = (pos.get(l.from.as_str()), pos.get(l.to.as_str())) else { continue };
            if l.from == l.to {
                continue;
            }
            let forward = b.0 > a.0;
            let (x1, y1) = (if forward { a.0 + node_w } else { a.0 }, a.1 + node_h / 2.0);
            let (x2, y2) = (if forward { b.0 } else { b.0 + node_w }, b.1 + node_h / 2.0);
            let dx = f64::max((x2 - x1).abs() * 0.5, 30.0) * if forward { 1.0 } else { -1.0 };
            let attrs = if interactive {
                format!(" class=\"ge\" data-from=\"{}\" data-to=\"{}\"", Self::esc(&l.from), Self::esc(&l.to))
            } else {
                String::new()
            };
            svg += &format!(
                "<path{attrs} d=\"M{} {} C{} {} {} {} {} {}\" fill=\"none\" stroke=\"#7C879B\" stroke-width=\"1.4\" marker-end=\"url(#ah)\"/>",
                r(x1), r(y1), r(x1 + dx), r(y1), r(x2 - dx), r(y2), r(x2), r(y2)
            );
            let spans_one = layer.get(&l.to).copied().unwrap_or(0).abs_diff(layer.get(&l.from).copied().unwrap_or(0)) == 1;
            if let Some(t) = l.label.as_deref().filter(|t| !t.is_empty()) {
                // a label that doesn't fit would sit on a node
                if spans_one && (x2 - x1).abs() >= t.chars().count().min(22) as f64 * 6.0 + 18.0 {
                    let (mx, my) = ((x1 + x2) / 2.0, (y1 + y2) / 2.0);
                    labels += &format!(
                        "<text x=\"{}\" y=\"{}\" font-size=\"11\" fill=\"#566074\" text-anchor=\"middle\" paint-order=\"stroke\" stroke=\"#fff\" stroke-width=\"4\">{}</text>",
                        r(mx), r(my - 6.0), Self::esc(&Self::shorten(t, 22))
                    );
                }
            }
        }
        for n in &g.nodes {
            let Some(&(x, y)) = pos.get(n.id.as_str()) else { continue };
            let (fill, stroke, dash, bold) = style(n.kind);
            if interactive {
                svg += &format!("<g class=\"gn\" data-id=\"{}\" tabindex=\"0\" role=\"button\">", Self::esc(&n.id));
            }
            let dash = if dash.is_empty() { String::new() } else { format!(" stroke-dasharray=\"{dash}\"") };
            svg += &format!(
                "<rect x=\"{}\" y=\"{}\" width=\"{}\" height=\"{}\" rx=\"5\" fill=\"{fill}\" stroke=\"{stroke}\" stroke-width=\"{}\"{dash}/>",
                r(x), r(y), r(node_w), r(node_h), if bold { "1.8" } else { "1.2" }
            );
            let per_line = ((node_w / 7.2) as usize).max(8);
            let lines = Self::wrap(&n.label, per_line, 2);
            let show_note = n.note.is_some() && lines.len() == 1;
            let start_y = y + if show_note { 21.0 } else { (node_h - lines.len() as f64 * 15.0) / 2.0 + 11.0 };
            for (i, line) in lines.iter().enumerate() {
                svg += &format!(
                    "<text x=\"{}\" y=\"{}\" font-size=\"13\" font-weight=\"{}\" fill=\"#172033\" text-anchor=\"middle\">{}</text>",
                    r(x + node_w / 2.0), r(start_y + i as f64 * 15.0), if bold { 600 } else { 500 }, Self::esc(line)
                );
            }
            if let Some(note) = n.note.as_deref().filter(|n| show_note && !n.is_empty()) {
                svg += &format!(
                    "<text x=\"{}\" y=\"{}\" font-size=\"11\" fill=\"#566074\" text-anchor=\"middle\">{}</text>",
                    r(x + node_w / 2.0), r(y + 39.0), Self::esc(&Self::shorten(note, per_line + 4))
                );
            }
            if interactive {
                svg += "</g>";
            }
        }
        svg + &labels + "</svg>" // labels last, so a node never hides one
    }

    /// Greedy word wrap, with the last line cut if there are too many.
    pub fn wrap(text: &str, width: usize, max_lines: usize) -> Vec<String> {
        let mut lines: Vec<String> = Vec::new();
        let mut current = String::new();
        for word in text.split(' ').filter(|w| !w.is_empty()) {
            if current.is_empty() {
                current = word.to_string();
            } else if current.chars().count() + 1 + word.chars().count() <= width {
                current = format!("{current} {word}");
            } else {
                lines.push(std::mem::replace(&mut current, word.to_string()));
            }
        }
        if !current.is_empty() {
            lines.push(current);
        }
        if lines.len() > max_lines {
            lines.truncate(max_lines);
            lines[max_lines - 1] = Self::shorten(&format!("{}…", lines[max_lines - 1]), width);
        }
        lines.iter().map(|l| Self::shorten(l, width)).collect()
    }

    pub const LEGEND: &'static str = "<div class=\"legend\"><span><i style=\"background:#E5EBFC;border:1.8px solid #2749D8\"></i>New</span><span><i style=\"background:#FBF1DC;border:1.8px solid #B7791F\"></i>Changed</span><span><i style=\"background:#F8E4E0;border:1.2px dashed #B3402F\"></i>Removed</span><span><i style=\"background:#fff;border:1.2px solid #AEB8CA\"></i>Already there</span></div>";

    /// The five-square diffstat GitHub uses.
    pub fn squares(add: i64, del: i64) -> String {
        let total = add + del;
        let mut green = if total == 0 { 0 } else { (add as f64 / total as f64 * 5.0).round() as i64 };
        let mut red = if total == 0 { 0 } else { 5 - green };
        if add > 0 && green == 0 {
            (green, red) = (1, 4);
        }
        if del > 0 && red == 0 {
            (red, green) = (1, 4);
        }
        let squares: String = (0..5)
            .map(|i| {
                let color = if i < green {
                    "#0E7C66"
                } else if i < green + red {
                    "#B3402F"
                } else {
                    "#D5DBE5"
                };
                format!("<i style=\"background:{color}\"></i>")
            })
            .collect();
        format!("<span class=\"squares\">{squares}</span>")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SIZES: [(&str, f64); 4] = [("a", 60.0), ("b", 25.0), ("c", 10.0), ("d", 5.0)];

    #[test]
    fn treemap_tiles_fill_the_box_in_proportion_without_overlap() {
        let items: Vec<Item> = SIZES.iter().map(|(id, v)| Item { id: id.to_string(), value: *v }).collect();
        let area = Area { x: 0.0, y: 0.0, w: 400.0, h: 200.0 };
        let tiles = ReportKit::squarify(&items, area);
        assert_eq!(tiles.len(), 4);
        let total: f64 = tiles.values().map(|t| t.w * t.h).sum();
        assert!((total - 80_000.0).abs() < 0.5); // the tiles use all of the space
        for (id, v) in SIZES {
            assert!((tiles[id].w * tiles[id].h - v / 100.0 * 80_000.0).abs() < 0.5);
        }
        let list: Vec<&Area> = tiles.values().collect();
        for (i, a) in list.iter().enumerate() {
            for b in &list[i + 1..] {
                let overlap = (a.x + a.w).min(b.x + b.w) - a.x.max(b.x) > 0.01
                    && (a.y + a.h).min(b.y + b.h) - a.y.max(b.y) > 0.01;
                assert!(!overlap);
            }
            assert!(a.x >= -0.01 && a.y >= -0.01 && a.x + a.w <= 400.01 && a.y + a.h <= 200.01);
        }
        assert!(ReportKit::squarify(&[], area).is_empty());
        assert!(ReportKit::squarify(&[Item { id: "z".into(), value: 0.0 }], area).is_empty());
    }

    fn graph(nodes: &[&str], links: &[(&str, &str)]) -> Graph {
        Graph {
            nodes: nodes
                .iter()
                .map(|id| GraphNode { id: id.to_string(), label: id.to_string(), kind: NodeKind::Existing, note: None })
                .collect(),
            links: links.iter().map(|(f, t)| GraphLink { from: f.to_string(), to: t.to_string(), label: None }).collect(),
        }
    }

    #[test]
    fn flow_layers_follow_the_direction_of_the_arrows() {
        let g = graph(&["a", "b", "c", "d"], &[("a", "b"), ("b", "c"), ("a", "c"), ("c", "d")]);
        let l = ReportKit::layers(&g);
        assert_eq!([l["a"], l["b"], l["c"], l["d"]], [0, 1, 2, 3]); // c sits after b, not beside it
        let cycle = graph(&["x", "y"], &[("x", "y"), ("y", "x")]);
        assert_eq!(ReportKit::layers(&cycle).values().max(), Some(&1)); // a cycle doesn't loop forever
        let svg = ReportKit::graph_svg(&g, 960.0, false);
        assert!(svg.starts_with("<svg") && svg.contains("marker-end") && svg.ends_with("</svg>"));
        assert_eq!(svg.matches("<rect").count(), 4);
        assert_eq!(ReportKit::graph_svg(&Graph::default(), 960.0, false), "");
    }

    #[test]
    fn text_helpers() {
        assert_eq!(ReportKit::esc("<b>\"a\" & b</b>"), "&lt;b&gt;&quot;a&quot; &amp; b&lt;/b&gt;");
        let short = ReportKit::shorten("rs/router-gateway/src/mcp/mod.rs", 14);
        assert!(short.starts_with('…') && short.ends_with("mod.rs"));
        assert_eq!(ReportKit::shorten("short", 20), "short");
        assert_eq!(ReportKit::wrap("one two three four five six", 9, 2), ["one two", "three…"]);
        assert_eq!(ReportKit::compact(1234), "1.2k");
        assert!(ReportKit::squares(90, 10).matches("#0E7C66").count() >= 4);
    }
}
