import Foundation

/// The wiki as one self-contained web page: a sidebar of pages, search, a diagram you can click through, collapsible sections, copyable commands and a filterable
/// glossary. Everything the agent wrote is escaped; the only script on the page is the app's own.
public enum WikiSite {
    typealias K = ReportKit
    static func e(_ s: String) -> String { K.esc(s) }

    public static func slug(_ s: String) -> String {
        let t = String(s.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" })
        return t.split(separator: "-").joined(separator: "-")
    }

    // MARK: Markdown

    /// Paragraphs, bullets, numbered lists, small headings, fenced code, bold and inline code. Escaped first, so nothing the agent writes can become markup.
    public static func markdown(_ text: String) -> String {
        func inline(_ s: String) -> String {
            var o = e(s)
            o = o.replacingOccurrences(of: "`([^`]+)`", with: "<code>$1</code>", options: .regularExpression)
            o = o.replacingOccurrences(of: "\\*\\*([^*]+)\\*\\*", with: "<strong>$1</strong>", options: .regularExpression)
            return o
        }
        var out = "", para = [String](), list = [String](), ordered = false, code: [String]?
        func flushPara() { if !para.isEmpty { out += "<p>\(inline(para.joined(separator: " ")))</p>"; para = [] } }
        func flushList() { if !list.isEmpty { let t = ordered ? "ol" : "ul"; out += "<\(t)>" + list.map { "<li>\(inline($0))</li>" }.joined() + "</\(t)>"; list = [] } }
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                if let c = code { out += "<pre class=\"code\"><button class=\"copy\" type=\"button\">Copy</button><code>\(e(c.joined(separator: "\n")))</code></pre>"; code = nil }
                else { flushPara(); flushList(); code = [] }
                continue
            }
            if code != nil { code?.append(raw); continue }
            if line.isEmpty { flushPara(); flushList(); continue }
            if let r = line.range(of: "^#{1,6}\\s+", options: .regularExpression) { flushPara(); flushList(); out += "<h4>\(inline(String(line[r.upperBound...])))</h4>"; continue }
            if line.hasPrefix("- ") || line.hasPrefix("* ") {
                flushPara(); if ordered { flushList() }; ordered = false; list.append(String(line.dropFirst(2))); continue
            }
            if let r = line.range(of: "^\\d+[.)]\\s+", options: .regularExpression) {
                flushPara(); if !ordered { flushList() }; ordered = true; list.append(String(line[r.upperBound...])); continue
            }
            flushList(); para.append(line)
        }
        if let c = code { out += "<pre class=\"code\"><code>\(e(c.joined(separator: "\n")))</code></pre>" }
        flushPara(); flushList()
        return out
    }

    // MARK: Page

    static func graph(_ p: WikiPage, index: Int) -> String {
        guard p.nodes.count >= 2 else { return "" }
        let g = K.Graph(nodes: p.nodes.map { K.GraphNode(id: $0.id, label: $0.label, kind: K.GraphNode.Kind(rawValue: $0.kind) ?? .existing, note: nil) },
                        links: p.links.map { K.GraphLink(from: $0.from, to: $0.to, label: $0.label.isEmpty ? nil : $0.label) })
        let svg = K.graphSVG(g, width: 780, interactive: true).replacingOccurrences(of: "\"ah\"", with: "\"ah\(index)\"").replacingOccurrences(of: "url(#ah)", with: "url(#ah\(index))")
        let data = p.nodes.map { n in "\"\(jsEsc(n.id))\":{\"label\":\"\(jsEsc(n.label))\",\"note\":\"\(jsEsc(n.note))\"}" }.joined(separator: ",")
        return """
        <section class="block map" id="\(slug(p.title))-map"><h3>How the parts connect</h3>
        <p class="hint">Click a part to trace what it calls and what calls it.</p>
        <div class="mapwrap"><div class="svgbox" data-nodes='{\(attr(data))}'>\(svg)</div>
        <aside class="inspect" aria-live="polite"><p class="empty">Pick a part of the diagram to read about it.</p></aside></div></section>
        """
    }

    static func jsEsc(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: " ")
    }
    static func attr(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "'", with: "&#39;").replacingOccurrences(of: "<", with: "&lt;") }

    static func article(_ p: WikiPage, index: Int, pages: [WikiPage]) -> String {
        if p.markdown != nil { return deepArticle(p, index: index, pages: pages) }
        let id = slug(p.title)
        var h = "<article class=\"pg\" data-id=\"\(id)\" data-group=\"\(e(p.group))\" hidden><header class=\"hero\">"
        if !p.group.isEmpty { h += "<p class=\"crumb\">\(e(p.group))</p>" }
        h += "<h1>\(e(p.title))</h1>"
        if !p.summary.isEmpty { h += "<p class=\"lead\">\(e(p.summary))</p>" }
        if !p.facts.isEmpty { h += "<dl class=\"facts\">" + p.facts.map { "<div><dt>\(e($0.label))</dt><dd>\(e($0.value))</dd></div>" }.joined() + "</dl>" }
        h += "</header>"
        var toc = [(String, String)]()
        let g = graph(p, index: index)
        if !g.isEmpty { h += g; toc.append(("\(id)-map", "How the parts connect")) }
        for (i, s) in p.sections.enumerated() {
            let sid = "\(id)-s\(i)"
            if s.title.isEmpty { h += "<section class=\"block prose\">\(markdown(s.body))</section>" }
            else {
                h += "<section class=\"block\" id=\"\(sid)\"><details open><summary><h3>\(e(s.title))</h3></summary><div class=\"prose\">\(markdown(s.body))</div></details></section>"
                toc.append((sid, s.title))
            }
        }
        if !p.commands.isEmpty {
            h += "<section class=\"block\" id=\"\(id)-cmd\"><h3>Commands</h3><ul class=\"cmds\">"
            for c in p.commands {
                h += "<li><div><strong>\(e(c.label))</strong>\(c.note.isEmpty ? "" : "<span>\(e(c.note))</span>")</div><div class=\"cmd\"><code>\(e(c.command))</code><button class=\"copy\" type=\"button\" data-copy=\"\(e(c.command))\">Copy</button></div></li>"
            }
            h += "</ul></section>"; toc.append(("\(id)-cmd", "Commands"))
        }
        if !p.files.isEmpty {
            h += "<section class=\"block\" id=\"\(id)-files\"><h3>Key files</h3>"
            if p.files.count > 6 { h += "<input class=\"filter\" type=\"search\" placeholder=\"Filter files\" aria-label=\"Filter files\" data-filter=\"files\">" }
            h += "<ul class=\"files\">" + p.files.map { "<li data-t=\"\(e(($0.path + " " + $0.role).lowercased()))\"><code>\(e($0.path))</code><span>\(e($0.role))</span></li>" }.joined() + "</ul></section>"
            toc.append(("\(id)-files", "Key files"))
        }
        if !p.terms.isEmpty {
            h += "<section class=\"block\" id=\"\(id)-terms\"><h3>Terms</h3>"
            if p.terms.count > 6 { h += "<input class=\"filter\" type=\"search\" placeholder=\"Filter terms\" aria-label=\"Filter terms\" data-filter=\"terms\">" }
            h += "<dl class=\"terms\">" + p.terms.map { "<div data-t=\"\(e(($0.term + " " + $0.meaning).lowercased()))\"><dt>\(e($0.term))</dt><dd>\(e($0.meaning))</dd></div>" }.joined() + "</dl></section>"
            toc.append(("\(id)-terms", "Terms"))
        }
        let known = Dictionary(pages.map { ($0.title.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        let rel = p.related.compactMap { known[$0.lowercased()] }.filter { $0.title != p.title }
        if !rel.isEmpty {
            h += "<section class=\"block\"><h3>Read next</h3><div class=\"rel\">" + rel.map { "<a href=\"#\(slug($0.title))\" data-go=\"\(slug($0.title))\"><b>\(e($0.title))</b><span>\(e(String($0.summary.prefix(90))))</span></a>" }.joined() + "</div></section>"
        }
        let prev = index > 0 ? pages[index - 1] : nil, next = index + 1 < pages.count ? pages[index + 1] : nil
        h += "<nav class=\"pn\">" + (prev.map { "<a href=\"#\(slug($0.title))\" data-go=\"\(slug($0.title))\"><small>Previous</small>\(e($0.title))</a>" } ?? "<span></span>")
        h += (next.map { "<a class=\"nx\" href=\"#\(slug($0.title))\" data-go=\"\(slug($0.title))\"><small>Next</small>\(e($0.title))</a>" } ?? "<span></span>") + "</nav>"
        h += "<script type=\"application/json\" class=\"toc\">[" + toc.map { "[\"\($0.0)\",\"\(jsEsc($0.1))\"]" }.joined(separator: ",") + "]</script>"
        return h + "</article>"
    }

    /// The wiki in the app's own colours. Without a theme it is the standalone light page, which is what "Save HTML" and "Open in browser" share with others.
    public static func html(repo: String, pages: [WikiPage], model: String?, date: Date = .now, theme: AppTheme?) -> String {
        let page = html(repo: repo, pages: pages, model: model, date: date)
        guard let theme else { return page }
        return themed(page, theme)
    }

    /// Lays a theme over the page: the same roles (page, sheet, text, rule, accent) filled from the palette, the app's system font, and
    /// diagrams drawn in the same colours. It is added after the page's own style, so the layout is untouched.
    static func themed(_ page: String, _ theme: AppTheme) -> String {
        let p = theme.palette
        func rgba(_ c: RGBA, _ a: Double) -> String { "rgba(\(Int(c.red * 255)),\(Int(c.green * 255)),\(Int(c.blue * 255)),\(a))" }
        let css = """
        <style>
        :root{--paper:\(p.background.css);--sheet:\(p.card.css);--ink:\(p.foreground.css);--ink2:\(p.muted.css);--ink3:\(p.faint.css);--rule:\(p.border.css);--wash:\(p.secondary.css);\
        --cobalt:\(p.accent.css);--cobalt-soft:\(rgba(p.accent, 0.15));--add:\(p.success.css);color-scheme:\(theme.isDark ? "dark" : "light")}
        html{background:var(--paper)}
        body{font-family:-apple-system,BlinkMacSystemFont,"SF Pro Text","Helvetica Neue",system-ui,sans-serif;font-size:14px}
        h1{font-family:inherit;font-size:28px;line-height:1.2;letter-spacing:-.01em;font-weight:600}
        h2,h3,h4{font-family:inherit}
        .deep a{text-decoration-color:\(rgba(p.accent, 0.45))}
        pre.code,.cmd{background:\(p.inset.css);color:\(p.foreground.css);border:1px solid \(p.border.css)}
        pre.code[data-lang]::before{background:\(p.secondary.css);color:\(p.muted.css);border:1px solid \(p.border.css)}
        pre.code .copy{background:\(p.secondary.css);border-color:\(p.border.css);color:\(p.muted.css)}
        .cmd code{color:\(p.foreground.css)}
        #results mark{background:\(rgba(p.warning, 0.35));color:inherit}
        ::selection{background:\(rgba(p.accent, 0.35))}
        </style>
        """
        let vars = "{darkMode:\(theme.isDark),background:'\(p.card.css)',primaryColor:'\(p.secondary.css)',primaryTextColor:'\(p.foreground.css)',primaryBorderColor:'\(p.borderStrong.css)',"
            + "lineColor:'\(p.muted.css)',secondaryColor:'\(p.card.css)',tertiaryColor:'\(p.background.css)',textColor:'\(p.foreground.css)',mainBkg:'\(p.secondary.css)',nodeBorder:'\(p.borderStrong.css)',"
            + "clusterBkg:'\(p.background.css)',clusterBorder:'\(p.borderStrong.css)',edgeLabelBackground:'\(p.card.css)',actorBkg:'\(p.secondary.css)',actorBorder:'\(p.borderStrong.css)',actorTextColor:'\(p.foreground.css)',"
            + "signalColor:'\(p.muted.css)',signalTextColor:'\(p.foreground.css)',labelBoxBkgColor:'\(p.secondary.css)',labelBoxBorderColor:'\(p.borderStrong.css)',labelTextColor:'\(p.foreground.css)',"
            + "noteBkgColor:'\(p.card.css)',noteTextColor:'\(p.foreground.css)',noteBorderColor:'\(p.borderStrong.css)',activationBkgColor:'\(p.card.css)',sequenceNumberColor:'\(p.background.css)'}"
        var out = page.replacingOccurrences(of: "theme:'neutral'", with: "theme:'base',themeVariables:\(vars)")
        if let head = out.range(of: "</head>") { out.insert(contentsOf: css, at: head.lowerBound) } else { out = css + out }
        return out
    }

    public static func html(repo: String, pages: [WikiPage], model: String?, date: Date = .now) -> String {
        var seen = Set<String>()
        let pages = pages.filter { seen.insert(slug($0.title)).inserted }
        let nav = tree(pages)
        let when = date.formatted(.dateTime.day().month(.abbreviated).year())
        var h = "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><title>\(e(repo)) wiki</title><style>\(css)\(deepCSS)</style></head><body>"
        h += "<div class=\"shell\"><aside class=\"side\"><div class=\"brand\"><b>\(e(repo))</b><span>Wiki · \(pages.count) pages</span></div>"
        h += "<div class=\"search\"><input id=\"q\" type=\"search\" placeholder=\"Search the wiki\" autocomplete=\"off\" aria-label=\"Search the wiki\"><kbd>/</kbd></div>"
        h += "<nav id=\"nav\">\(nav)</nav><p class=\"made\">Written from the code on \(e(when))\(model.map { " by \(e($0.replacingOccurrences(of: "cc.anthropic/", with: "")))" } ?? "").</p></aside>"
        h += "<main class=\"main\"><div id=\"results\" hidden></div><div id=\"pages\">"
        for (i, p) in pages.enumerated() { h += article(p, index: i, pages: pages) }
        h += "</div></main><aside class=\"rail\" id=\"rail\" aria-label=\"On this page\"></aside></div><script>\(mermaidJS)\(js)\(treeJS)</script>\(pages.contains { ($0.markdown ?? "").contains("```mermaid") } ? "<script src=\"https://cdn.jsdelivr.net/npm/mermaid@10.9.1/dist/mermaid.min.js\" onload=\"window.__mm(document.querySelector('.pg:not([hidden])'))\" onerror=\"window.__mmFailed=1;window.__mm(document.querySelector('.pg:not([hidden])'))\"></script>" : "")</body></html>"
        return h
    }

    /// The navigation as a file tree, the way a vault's explorer shows it: each section a folder that opens and closes, its pages inside it
    /// in reading order. A folder that is only a list of packages is sorted by name, since no order was meant.
    static func tree(_ pages: [WikiPage]) -> String {
        func link(_ p: WikiPage) -> String {
            "<a href=\"#\(slug(p.title))\" data-go=\"\(slug(p.title))\" data-title=\"\(e(p.title.lowercased()))\">\(e(p.title))</a>"
        }
        var order = [String](), by = [String: [WikiPage]]()
        for p in pages { if by[p.group] == nil { order.append(p.group) }; by[p.group, default: []].append(p) }
        let folders = order.filter { !$0.isEmpty }
        var out = (by[""] ?? []).map(link).joined()
        for (i, g) in folders.enumerated() {
            var items = by[g] ?? []
            if isListOfPackages(g) { items.sort { sortKey($0.title) < sortKey($1.title) } }
            // A few folders all start open; many start closed but the first, and the one you are in opens itself.
            let open = folders.count <= 5 || i == 0
            out += "<details class=\"fold\" data-f=\"\(e(g))\"\(open ? " open" : "")><summary><span>\(e(g))</span><em>\(items.count)</em></summary><div class=\"kids\">"
            out += items.map(link).joined() + "</div></details>"
        }
        return out
    }

    static func isListOfPackages(_ group: String) -> Bool {
        let g = group.lowercased()
        return g == "packages" || g == "more packages" || g == "modules" || g == "crates" || g == "smaller packages"
    }

    /// Names sort without their scope marks and case: `@inference/app` sits with the other inference packages, under "inference/app".
    static func sortKey(_ title: String) -> String {
        title.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "@_-. ")).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "_", with: "-")
    }

    // MARK: Style and behaviour

    /// The folder you are reading in opens by itself, and which folders you left open is remembered.
    static let treeJS = """
    (function(){var nav=document.getElementById('nav');if(!nav)return;var k='wiki-folds',saved={};
    try{saved=JSON.parse(localStorage.getItem(k)||'{}')}catch(e){}
    nav.querySelectorAll('details.fold').forEach(function(d){var n=d.dataset.f;if(n in saved)d.open=!!saved[n];
      d.addEventListener('toggle',function(){saved[n]=d.open;try{localStorage.setItem(k,JSON.stringify(saved))}catch(e){}})});
    function sync(){var on=nav.querySelector('a.on');if(on){var d=on.closest('details');if(d&&!d.open)d.open=true}}
    new MutationObserver(sync).observe(nav,{subtree:true,attributes:true,attributeFilter:['class']});sync()})();
    """

    static let css = """
    :root{--paper:#F2F4F7;--sheet:#FFFFFF;--ink:#172033;--ink2:#566074;--ink3:#8792A6;--rule:#D5DBE5;--wash:#E9EDF3;--cobalt:#2749D8;--cobalt-soft:#E5EBFC;--add:#0E7C66}
    *{box-sizing:border-box;margin:0;padding:0}html{background:var(--paper);scroll-behavior:smooth}
    body{font-family:"Avenir Next","Avenir","Helvetica Neue",system-ui,sans-serif;color:var(--ink);font-size:15px;line-height:1.6;-webkit-font-smoothing:antialiased}
    code,.path,pre{font-family:ui-monospace,"SF Mono",Menlo,Consolas,monospace;font-size:.86em}
    a{color:inherit;text-decoration:none}
    :focus-visible{outline:2px solid var(--cobalt);outline-offset:2px;border-radius:4px}
    .shell{display:grid;grid-template-columns:268px minmax(0,1fr) 208px;min-height:100vh}
    .side{position:sticky;top:0;height:100vh;overflow:auto;background:var(--sheet);border-right:1px solid var(--rule);padding:22px 14px 18px;display:flex;flex-direction:column}
    .brand{padding:0 8px 16px}.brand b{display:block;font-size:19px;font-weight:700;letter-spacing:-.01em}.brand span{color:var(--ink3);font-size:12.5px}
    .search{position:relative;margin:0 4px 14px}.search input{width:100%;font:inherit;font-size:13.5px;padding:8px 30px 8px 11px;border:1px solid var(--rule);border-radius:7px;background:var(--paper);color:var(--ink)}
    .search kbd{position:absolute;right:9px;top:7px;font:11.5px ui-monospace,Menlo,monospace;color:var(--ink3);border:1px solid var(--rule);border-radius:4px;padding:0 5px;background:var(--sheet)}
    #nav{flex:1}.grp{font-size:12px;font-weight:700;color:var(--ink3);padding:16px 10px 5px}
    .fold{margin-top:2px}.fold>summary{list-style:none;display:flex;align-items:center;gap:6px;padding:5px 8px;border-radius:6px;cursor:pointer;font-size:13px;font-weight:600;color:var(--ink);user-select:none}
    .fold>summary::-webkit-details-marker{display:none}.fold>summary:hover{background:var(--wash)}
    .fold>summary span{flex:1;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}.fold>summary em{font-style:normal;font-size:11px;font-weight:500;color:var(--ink3)}
    .fold>summary::before{flex:none;margin:0 3px 0 2px;width:6px;height:6px}
    .kids{margin-left:14px;padding-left:6px;border-left:1px solid var(--rule)}
    #nav .kids a{font-size:13px;padding:4px 8px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
    @media (prefers-reduced-motion:reduce){details>summary::before{transition:none}}
    #nav a{display:block;padding:6px 10px;border-radius:6px;color:var(--ink2);font-size:14px;border-left:2px solid transparent}
    #nav a:hover{background:var(--wash);color:var(--ink)}#nav a.on{background:var(--cobalt-soft);color:var(--cobalt);font-weight:600;border-left-color:var(--cobalt)}
    .made{color:var(--ink3);font-size:12px;padding:16px 10px 0}
    .main{padding:48px 48px 80px;min-width:0}.pg{max-width:820px;margin:0 auto}
    .crumb{color:var(--cobalt);font-weight:600;font-size:13.5px;margin-bottom:8px}
    h1{font-size:42px;line-height:1.08;font-weight:700;letter-spacing:-.015em;font-family:"Avenir Next Condensed","Avenir Next","Helvetica Neue",sans-serif}
    .lead{font-size:19px;line-height:1.5;color:var(--ink2);margin-top:14px;max-width:38em}
    .facts{display:flex;flex-wrap:wrap;gap:10px;margin-top:22px}
    .facts div{background:var(--sheet);border:1px solid var(--rule);border-radius:8px;padding:8px 14px;min-width:120px}
    .facts dt{font-size:12px;color:var(--ink3)}.facts dd{font-weight:600;font-size:15px}
    .block{margin-top:38px}h3{font-size:19px;font-weight:700;letter-spacing:-.005em}h4{font-size:15px;font-weight:700;margin:16px 0 4px}
    .hint{color:var(--ink2);font-size:13.5px;margin:2px 0 12px}
    details>summary{cursor:pointer;list-style:none;display:flex;align-items:center;gap:8px}details>summary::-webkit-details-marker{display:none}
    details>summary::before{content:"";width:7px;height:7px;border-right:2px solid var(--ink3);border-bottom:2px solid var(--ink3);transform:rotate(-45deg);transition:transform .15s}
    details[open]>summary::before{transform:rotate(45deg)}details>.prose{margin-top:10px}
    .prose p{margin:0 0 12px;max-width:44em}.prose ul,.prose ol{margin:0 0 12px 22px;max-width:44em}.prose li{margin:3px 0}
    .prose code{background:var(--wash);border-radius:4px;padding:1px 5px}
    pre.code{position:relative;background:#101828;color:#E6EBF5;border-radius:8px;padding:14px 16px;overflow:auto;margin:0 0 14px;line-height:1.55}pre.code code{background:none;padding:0;color:inherit}
    .copy{font:inherit;font-size:12px;font-weight:600;border:1px solid var(--rule);background:var(--sheet);color:var(--ink2);border-radius:6px;padding:3px 10px;cursor:pointer}
    .copy:hover{border-color:var(--cobalt);color:var(--cobalt)}pre.code .copy{position:absolute;right:8px;top:8px;background:#1D2740;border-color:#34415F;color:#C9D3EA}
    .mapwrap{display:grid;grid-template-columns:minmax(0,1fr);gap:12px}
    .svgbox{background:var(--sheet);border:1px solid var(--rule);border-radius:10px;padding:12px;overflow:auto}
    .svgbox .gn{cursor:pointer;transition:opacity .15s}.svgbox .ge{transition:opacity .15s,stroke .15s}
    .svgbox.tracing .gn,.svgbox.tracing .ge{opacity:.16}.svgbox.tracing .gn.hit,.svgbox.tracing .ge.hit{opacity:1}.svgbox .ge.hit{stroke:var(--cobalt);stroke-width:2.2}
    .svgbox .gn.sel rect{stroke:var(--cobalt);stroke-width:2.6}
    .inspect{background:var(--sheet);border:1px solid var(--rule);border-radius:10px;padding:14px 16px;font-size:13.5px;min-height:64px}
    .inspect .empty{color:var(--ink3)}.inspect h4{margin:0 0 4px;font-size:16px}.inspect p{color:var(--ink2);margin:0 0 10px}
    .inspect .lab{font-size:12px;font-weight:700;color:var(--ink3);margin-top:8px}.inspect ul{list-style:none}.inspect li a,.inspect li button{font:inherit;color:var(--cobalt);background:none;border:0;cursor:pointer;padding:2px 0;text-align:left}
    .inspect .open{display:inline-block;margin-top:10px;font-weight:600;color:var(--cobalt)}
    .cmds{list-style:none;display:grid;gap:10px}.cmds li{background:var(--sheet);border:1px solid var(--rule);border-radius:8px;padding:12px 14px;display:grid;gap:8px}
    .cmds li>div:first-child{display:flex;flex-wrap:wrap;gap:4px 12px;align-items:baseline}.cmds span{color:var(--ink2);font-size:13.5px}
    .cmd{display:flex;gap:10px;align-items:center;background:#101828;border-radius:6px;padding:8px 10px}.cmd code{flex:1;color:#E6EBF5;overflow-x:auto;white-space:pre}
    .filter{width:100%;max-width:320px;font:inherit;font-size:13.5px;padding:7px 11px;border:1px solid var(--rule);border-radius:7px;background:var(--sheet);margin:8px 0 10px}
    .files{list-style:none;background:var(--sheet);border:1px solid var(--rule);border-radius:10px;overflow:hidden}
    .files li{display:grid;grid-template-columns:minmax(0,5fr) minmax(0,4fr);gap:16px;padding:10px 14px;border-bottom:1px solid var(--rule);align-items:baseline}.files li:last-child{border-bottom:0}
    .files code{overflow-wrap:anywhere}.files span{color:var(--ink2);font-size:14px}
    .terms{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:10px}.terms div{background:var(--sheet);border:1px solid var(--rule);border-radius:8px;padding:11px 14px}
    .terms dt{font-weight:700}.terms dd{color:var(--ink2);font-size:14px}
    .rel{display:grid;grid-template-columns:repeat(auto-fill,minmax(210px,1fr));gap:10px}.rel a{background:var(--sheet);border:1px solid var(--rule);border-radius:8px;padding:12px 14px;display:grid;gap:2px}
    .rel a:hover,.pn a:hover{border-color:var(--cobalt)}.rel span{color:var(--ink2);font-size:13px}
    .pn{display:flex;justify-content:space-between;gap:12px;margin-top:56px;padding-top:20px;border-top:1px solid var(--rule)}
    .pn a{border:1px solid var(--rule);background:var(--sheet);border-radius:8px;padding:10px 16px;font-weight:600;min-width:160px}.pn small{display:block;color:var(--ink3);font-weight:500;font-size:12px}.pn .nx{text-align:right;margin-left:auto}
    .rail{position:sticky;top:0;height:100vh;overflow:auto;padding:52px 18px 20px 0;font-size:13px}.rail p{font-weight:700;color:var(--ink3);font-size:12px;margin-bottom:8px}
    .rail a{display:block;padding:4px 0 4px 12px;color:var(--ink2);border-left:2px solid var(--rule)}.rail a.on{color:var(--cobalt);border-left-color:var(--cobalt);font-weight:600}
    #results{max-width:820px;margin:0 auto}#results h2{font-size:24px;margin-bottom:4px}#results .sub{color:var(--ink2);margin-bottom:18px}
    #results a{display:block;background:var(--sheet);border:1px solid var(--rule);border-radius:8px;padding:12px 16px;margin-bottom:10px}#results a:hover{border-color:var(--cobalt)}
    #results b{display:block}#results small{color:var(--ink3)}#results p{color:var(--ink2);font-size:14px}#results mark{background:#FBE9A8;border-radius:2px}
    @media (max-width:1180px){.shell{grid-template-columns:250px minmax(0,1fr)}.rail{display:none}}
    @media (max-width:820px){.shell{display:block}.side{position:static;height:auto;border-right:0;border-bottom:1px solid var(--rule)}#nav{display:flex;flex-wrap:wrap;gap:4px}.grp,.fold{width:100%}
      .main{padding:28px 16px 56px}h1{font-size:32px}.terms{grid-template-columns:1fr}.files li{grid-template-columns:1fr;gap:2px}}
    @media (prefers-reduced-motion:reduce){*{transition:none!important;scroll-behavior:auto!important}}
    @media print{.side,.rail,.pn,.search,.copy{display:none}.shell{display:block}.pg[hidden]{display:block}html{background:#fff}}
    """

    static let js = """
    (function(){
    var $=function(s,r){return (r||document).querySelector(s)},$$=function(s,r){return Array.prototype.slice.call((r||document).querySelectorAll(s))};
    var pages=$$('.pg'),links=$$('#nav a'),current=null,results=$('#results'),holder=$('#pages'),q=$('#q'),rail=$('#rail');
    var titleToId={};links.forEach(function(a){titleToId[a.textContent.trim().toLowerCase()]=a.getAttribute('data-go')});
    function show(id,quiet){
      if(!pages.some(function(p){return p.getAttribute('data-id')===id}))id=pages[0].getAttribute('data-id');
      current=id;results.hidden=true;holder.hidden=false;
      pages.forEach(function(p){p.hidden=p.getAttribute('data-id')!==id});
      links.forEach(function(a){a.classList.toggle('on',a.getAttribute('data-go')===id)});
      if(!quiet){try{history.replaceState(null,'','#'+id)}catch(e){}}
      window.scrollTo(0,0);var shown=pages.filter(function(p){return p.getAttribute('data-id')===id})[0];buildRail(shown);if(window.__mm)window.__mm(shown);
    }
    function buildRail(p){
      var t=$('.toc',p),items=[];try{items=JSON.parse(t.textContent)}catch(e){}
      rail.innerHTML=items.length?'<p>On this page</p>'+items.map(function(i){return '<a href="#'+i[0]+'" data-sec="'+i[0]+'">'+i[1].replace(/</g,'&lt;')+'</a>'}).join(''):'';
      $$('a',rail).forEach(function(a){a.addEventListener('click',function(ev){ev.preventDefault();var el=document.getElementById(a.getAttribute('data-sec'));if(el)el.scrollIntoView({behavior:'smooth',block:'start'})})});
    }
    window.addEventListener('scroll',function(){
      var secs=$$('.block[id]',$('.pg:not([hidden])')||document),best=null;
      secs.forEach(function(s){if(s.getBoundingClientRect().top<140)best=s.id});
      $$('a',rail).forEach(function(a){a.classList.toggle('on',a.getAttribute('data-sec')===best)});
    },{passive:true});
    document.addEventListener('click',function(ev){
      var a=ev.target.closest&&ev.target.closest('[data-go]');
      if(a){ev.preventDefault();q.value='';show(a.getAttribute('data-go'))}
      var c=ev.target.closest&&ev.target.closest('.copy');
      if(c){var text=c.getAttribute('data-copy');if(text===null){var code=c.parentNode.querySelector('code');text=code?code.textContent:''}
        var done=function(){var o=c.textContent;c.textContent='Copied';setTimeout(function(){c.textContent=o},1400)};
        if(navigator.clipboard&&navigator.clipboard.writeText){navigator.clipboard.writeText(text).then(done,function(){fallback(text);done()})}else{fallback(text);done()}}
    });
    function fallback(t){var x=document.createElement('textarea');x.value=t;document.body.appendChild(x);x.select();try{document.execCommand('copy')}catch(e){}document.body.removeChild(x)}
    // Search across every page.
    var index=pages.map(function(p){return {id:p.getAttribute('data-id'),title:$('h1',p).textContent,group:p.getAttribute('data-group'),text:p.textContent.replace(/\\s+/g,' ')}});
    function esc(s){return s.replace(/[&<>]/g,function(c){return {'&':'&amp;','<':'&lt;','>':'&gt;'}[c]})}
    function search(){
      var v=q.value.trim().toLowerCase();
      links.forEach(function(a){a.style.display=!v||a.getAttribute('data-title').indexOf(v)>-1?'':'none'});
      if(!v){results.hidden=true;holder.hidden=false;return}
      var hits=index.map(function(p){var i=p.text.toLowerCase().indexOf(v);var t=p.title.toLowerCase().indexOf(v)>-1;return i<0&&!t?null:{p:p,i:i,t:t}}).filter(Boolean).sort(function(a,b){return (b.t?1:0)-(a.t?1:0)});
      holder.hidden=true;results.hidden=false;rail.innerHTML='';
      var re=new RegExp(v.replace(/[.*+?^${}()|[\\]\\\\]/g,'\\\\$&'),'ig');
      results.innerHTML='<h2>'+hits.length+(hits.length===1?' page matches':' pages match')+'</h2><p class="sub">for "'+esc(q.value.trim())+'"</p>'+(hits.length?hits.map(function(h){
        var s=Math.max(0,h.i-60),snip=h.i<0?'':(s>0?'…':'')+h.p.text.substr(s,190)+'…';
        return '<a href="#'+h.p.id+'" data-go="'+h.p.id+'"><b>'+esc(h.p.title)+'</b>'+(h.p.group?'<small>'+esc(h.p.group)+'</small>':'')+(snip?'<p>'+esc(snip).replace(re,function(m){return '<mark>'+m+'</mark>'})+'</p>':'')+'</a>'}).join(''):'<p class="sub">Nothing in the wiki mentions that. Try a shorter word.</p>');
    }
    q.addEventListener('input',search);
    document.addEventListener('keydown',function(ev){
      var tag=(ev.target.tagName||'').toLowerCase();
      if(ev.key==='/'&&tag!=='input'&&tag!=='textarea'){ev.preventDefault();q.focus();q.select()}
      if(ev.key==='Escape'&&document.activeElement===q){q.value='';search();q.blur()}
    });
    // Filters for files and terms.
    $$('.filter').forEach(function(f){f.addEventListener('input',function(){var v=f.value.trim().toLowerCase();
      $$('[data-t]',f.parentNode).forEach(function(r){r.style.display=!v||r.getAttribute('data-t').indexOf(v)>-1?'':'none'})})});
    // The diagram: click a part to trace what it calls and what calls it.
    $$('.svgbox').forEach(function(box){
      var data={};try{data=JSON.parse(box.getAttribute('data-nodes'))}catch(e){}
      var panel=box.parentNode.querySelector('.inspect'),nodes=$$('.gn',box),edges=$$('.ge',box);
      function name(id){return data[id]?data[id].label:id}
      function pick(id){
        box.classList.add('tracing');var out=[],inn=[];
        nodes.forEach(function(n){n.classList.remove('hit','sel')});edges.forEach(function(e){e.classList.remove('hit')});
        edges.forEach(function(e){var f=e.getAttribute('data-from'),t=e.getAttribute('data-to');
          if(f===id){e.classList.add('hit');out.push(t)}if(t===id){e.classList.add('hit');inn.push(f)}});
        nodes.forEach(function(n){var nid=n.getAttribute('data-id');if(nid===id){n.classList.add('hit','sel')}else if(out.indexOf(nid)>-1||inn.indexOf(nid)>-1)n.classList.add('hit')});
        var d=data[id]||{label:id,note:''},page=titleToId[d.label.toLowerCase()];
        function list(ids){return ids.length?'<ul>'+ids.map(function(i){return '<li><button type="button" data-pick="'+esc(i)+'">'+esc(name(i))+'</button></li>'}).join('')+'</ul>':'<p>Nothing.</p>'}
        panel.innerHTML='<h4>'+esc(d.label)+'</h4>'+(d.note?'<p>'+esc(d.note)+'</p>':'')+'<div class="lab">Calls</div>'+list(out)+'<div class="lab">Called by</div>'+list(inn)+(page&&page!==current?'<a class="open" href="#'+page+'" data-go="'+page+'">Open the '+esc(d.label)+' page</a>':'');
        $$('[data-pick]',panel).forEach(function(b){b.addEventListener('click',function(){pick(b.getAttribute('data-pick'))})});
      }
      nodes.forEach(function(n){n.addEventListener('click',function(ev){ev.stopPropagation();pick(n.getAttribute('data-id'))});
        n.addEventListener('keydown',function(ev){if(ev.key==='Enter'||ev.key===' '){ev.preventDefault();pick(n.getAttribute('data-id'))}})});
      box.addEventListener('click',function(){box.classList.remove('tracing');nodes.forEach(function(n){n.classList.remove('hit','sel')});edges.forEach(function(e){e.classList.remove('hit')});
        panel.innerHTML='<p class="empty">Pick a part of the diagram to read about it.</p>'});
    });
    var start=(location.hash||'').slice(1);show(titleToId[start]||start||pages[0].getAttribute('data-id'),true);
    })();
    """
}
