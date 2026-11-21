import Foundation

/// Markdown pages as HTML: headings, tables, lists, code, Mermaid diagrams, links between pages and source citations. Everything an agent wrote
/// is escaped before any markup is added, and only http(s) links and links to other pages are made clickable.
extension WikiSite {
    struct Rendered { var html: String; var toc: [(id: String, title: String)] }

    /// A citation as a link to the code at the commit the wiki was written from, or plain text when the repository has no web host.
    static func cite(_ path: String, _ start: Int?, _ end: Int?, base: String?) -> String {
        let label = path + (start.map { ":\($0)" + (end.map { "-\($0)" } ?? "") } ?? "")
        guard let base else { return "<span class=\"cite\">\(e(label))</span>" }
        let url = base + path.split(separator: "/").map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }.joined(separator: "/")
            + (start.map { "#L\($0)" + (end.map { "-L\($0)" } ?? "") } ?? "")
        return "<a class=\"cite\" href=\"\(e(url))\" target=\"_blank\" rel=\"noopener\">\(e(label))</a>"
    }

    static let inlineCode = try! NSRegularExpression(pattern: "`([^`\n]+)`")
    static let inlineLink = try! NSRegularExpression(pattern: #"\[([^\[\]]+)\]\(([^()\s]*)\)"#)

    /// Inline Markdown. Code spans are set aside first so nothing inside them is touched.
    static func inline(_ s: String, base: String?, pages: [String: String]) -> String {
        var codes = [String]()
        var text = s as NSString
        for m in inlineCode.matches(in: s, range: NSRange(location: 0, length: text.length)).reversed() {
            codes.append(text.substring(with: m.range(at: 1)))
            text = text.replacingCharacters(in: m.range, with: "\u{1}\(codes.count - 1)\u{2}") as NSString
        }
        var o = e(text as String)
        let ns = o as NSString
        var out = "", last = 0
        for m in inlineLink.matches(in: o, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last)); last = m.range.location + m.range.length
            let label = ns.substring(with: m.range(at: 1)), url = ns.substring(with: m.range(at: 2))
            if url.isEmpty, let r = label.range(of: #"^(.+?)(?::(\d+)(?:-(\d+))?)?$"#, options: .regularExpression), label[r].contains(".") || label.contains("/") {
                let parts = label.components(separatedBy: ":")
                let nums = parts.count > 1 ? parts.last!.components(separatedBy: "-").compactMap { Int($0) } : []
                let path = nums.isEmpty ? label : parts.dropLast().joined(separator: ":")
                out += cite(path, nums.first, nums.count > 1 ? nums[1] : nil, base: base)
            } else if url.hasPrefix("http://") || url.hasPrefix("https://") {
                out += "<a href=\"\(url)\" target=\"_blank\" rel=\"noopener\">\(label)</a>"
            } else if let go = pages[label.lowercased()] ?? pages[url.replacingOccurrences(of: "#", with: "").replacingOccurrences(of: "-", with: " ").lowercased()] {
                out += "<a href=\"#\(go)\" data-go=\"\(go)\">\(label)</a>"
            } else { out += label }
        }
        out += ns.substring(from: last)
        o = out
        o = o.replacingOccurrences(of: #"\*\*([^*]+)\*\*"#, with: "<strong>$1</strong>", options: .regularExpression)
        o = o.replacingOccurrences(of: #"(?<![\w*])\*([^*\s][^*]*?)\*(?![\w*])"#, with: "<em>$1</em>", options: .regularExpression)
        for (i, c) in codes.reversed().enumerated() { o = o.replacingOccurrences(of: "\u{1}\(codes.count - 1 - i)\u{2}", with: "<code>\(e(c))</code>") }
        return o
    }

    static func cells(_ line: String) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") { t.removeLast() }
        return t.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    static func render(_ md: String, pageID: String, title: String, base: String?, pages: [String: String]) -> Rendered {
        let lines = md.components(separatedBy: "\n")
        var out = "", toc = [(id: String, title: String)](), para = [String](), i = 0, heads = 0
        var list: (ordered: Bool, items: [String])?
        func il(_ s: String) -> String { inline(s, base: base, pages: pages) }
        func flushPara() {
            guard !para.isEmpty else { return }
            let text = para.joined(separator: " "); para = []
            if text.range(of: #"^\**Sources?:?\**:?\s"#, options: .regularExpression) != nil {
                let rest = text.replacingOccurrences(of: #"^\**Sources?:?\**:?\s*"#, with: "", options: .regularExpression)
                out += "<p class=\"src\"><span>Sources</span>\(il(rest).replacingOccurrences(of: "</a>, ", with: "</a>").replacingOccurrences(of: "</span>, ", with: "</span>"))</p>"
            } else { out += "<p>\(il(text))</p>" }
        }
        func flushList() {
            guard let l = list else { return }
            let tag = l.ordered ? "ol" : "ul"
            out += "<\(tag)>" + l.items.map { "<li>\(il($0))</li>" }.joined() + "</\(tag)>"; list = nil
        }
        func flush() { flushPara(); flushList() }
        while i < lines.count {
            let raw = lines[i], line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                flush()
                let lang = line.dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased()
                var body = [String](); i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") { body.append(lines[i]); i += 1 }
                i += 1
                let code = e(body.joined(separator: "\n"))
                if lang == "mermaid" {
                    out += "<figure class=\"mm\"><pre class=\"mermaid\">\(code)</pre><details><summary>Diagram source</summary><pre class=\"code\"><button class=\"copy\" type=\"button\">Copy</button><code>\(code)</code></pre></details></figure>"
                } else {
                    out += "<pre class=\"code\"\(lang.isEmpty ? "" : " data-lang=\"\(e(lang))\"")><button class=\"copy\" type=\"button\">Copy</button><code>\(code)</code></pre>"
                }
                continue
            }
            if line.isEmpty { flush(); i += 1; continue }
            if let r = line.range(of: #"^(#{1,6})\s+"#, options: .regularExpression) {
                flush()
                let level = line[r].filter { $0 == "#" }.count
                let text = String(line[r.upperBound...]).replacingOccurrences(of: #"\s*#+\s*$"#, with: "", options: .regularExpression)
                if level == 1 { if text.caseInsensitiveCompare(title) != .orderedSame { out += "<h2>\(il(text))</h2>" } }           // the page already shows its title
                else if level == 2 { heads += 1; let id = "\(pageID)-h\(heads)"; toc.append((id, text)); out += "<h2 class=\"block\" id=\"\(id)\">\(il(text))</h2>" }
                else { out += "<h\(min(level, 4))>\(il(text))</h\(min(level, 4))>" }
                i += 1; continue
            }
            if line.hasPrefix("|"), i + 1 < lines.count, lines[i + 1].trimmingCharacters(in: .whitespaces).range(of: #"^\|?\s*:?-{2,}"#, options: .regularExpression) != nil {
                flush()
                let head = cells(line); i += 2
                var rows = [[String]]()
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") { rows.append(cells(lines[i])); i += 1 }
                out += "<div class=\"tbl\"><table><thead><tr>" + head.map { "<th>\(il($0))</th>" }.joined() + "</tr></thead><tbody>"
                    + rows.map { r in "<tr>" + (0..<head.count).map { "<td>\(il($0 < r.count ? r[$0] : ""))</td>" }.joined() + "</tr>" }.joined() + "</tbody></table></div>"
                continue
            }
            if line.range(of: #"^(-{3,}|\*{3,}|_{3,})$"#, options: .regularExpression) != nil { flush(); out += "<hr>"; i += 1; continue }
            if line.hasPrefix(">") { flush(); out += "<blockquote>\(il(String(line.dropFirst()).trimmingCharacters(in: .whitespaces)))</blockquote>"; i += 1; continue }
            if let r = line.range(of: #"^([-*+]|\d+[.)])\s+"#, options: .regularExpression) {
                flushPara()
                let ordered = line.first!.isNumber
                if list != nil && list!.ordered != ordered { flushList() }
                if list == nil { list = (ordered, []) }
                list!.items.append(String(line[r.upperBound...])); i += 1; continue
            }
            // A line that continues a list item.
            if list != nil, raw.hasPrefix("  ") { list!.items[list!.items.count - 1] += " " + line; i += 1; continue }
            flushList(); para.append(line); i += 1
        }
        flush()
        return Rendered(html: out, toc: toc)
    }

    /// A page that was written as cited Markdown.
    static func deepArticle(_ p: WikiPage, index: Int, pages: [WikiPage]) -> String {
        let id = slug(p.title)
        let known = Dictionary(pages.map { ($0.title.lowercased(), slug($0.title)) }, uniquingKeysWith: { a, _ in a })
        let body = render(p.markdown ?? "", pageID: id, title: p.title, base: p.sourceBase, pages: known)
        var h = "<article class=\"pg\" data-id=\"\(id)\" data-group=\"\(e(p.group))\" hidden><header class=\"hero\">"
        if !p.group.isEmpty { h += "<p class=\"crumb\">\(e(p.group))</p>" }
        h += "<h1>\(e(p.title))</h1>"
        if let about = p.about, !about.isEmpty { h += "<p class=\"lead\">\(e(about))</p>" }
        let cited = Set((p.sources ?? []).map(\.path)).count
        h += "<dl class=\"facts\"><div><dt>Sources checked</dt><dd>\(cited) file\(cited == 1 ? "" : "s")</dd></div><div><dt>Citations</dt><dd>\((p.sources ?? []).count)</dd></div>"
        if body.html.contains("class=\"mermaid\"") { h += "<div><dt>Diagrams</dt><dd>\(body.html.components(separatedBy: "class=\"mermaid\"").count - 1)</dd></div>" }
        h += "</dl></header><div class=\"prose deep\">\(body.html)</div>"
        var toc = body.toc
        if !p.files.isEmpty {
            h += "<section class=\"block\" id=\"\(id)-files\"><details><summary><h3>Relevant source files</h3></summary><ul class=\"files one\">"
                + p.files.map { "<li>\(cite($0.path, nil, nil, base: p.sourceBase))</li>" }.joined() + "</ul></details></section>"
            toc.append(("\(id)-files", "Relevant source files"))
        }
        let titles = Dictionary(pages.map { ($0.title.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        let rel = p.related.compactMap { titles[$0.lowercased()] }.filter { $0.title != p.title }
        if !rel.isEmpty {
            h += "<section class=\"block\"><h3>Read next</h3><div class=\"rel\">" + rel.map { "<a href=\"#\(slug($0.title))\" data-go=\"\(slug($0.title))\"><b>\(e($0.title))</b><span>\(e(String(($0.about ?? $0.summary).prefix(90))))</span></a>" }.joined() + "</div></section>"
        }
        let prev = index > 0 ? pages[index - 1] : nil, next = index + 1 < pages.count ? pages[index + 1] : nil
        h += "<nav class=\"pn\">" + (prev.map { "<a href=\"#\(slug($0.title))\" data-go=\"\(slug($0.title))\"><small>Previous</small>\(e($0.title))</a>" } ?? "<span></span>")
        h += (next.map { "<a class=\"nx\" href=\"#\(slug($0.title))\" data-go=\"\(slug($0.title))\"><small>Next</small>\(e($0.title))</a>" } ?? "<span></span>") + "</nav>"
        h += "<script type=\"application/json\" class=\"toc\">[" + toc.map { "[\"\($0.id)\",\"\(jsEsc($0.title))\"]" }.joined(separator: ",") + "]</script>"
        return h + "</article>"
    }

    static let deepCSS = """
    .prose.deep{margin-top:26px}
    .deep h2{font-size:24px;font-weight:700;letter-spacing:-.008em;margin:40px 0 12px;padding-top:6px}.deep h3{margin:26px 0 8px}.deep h4{margin:18px 0 6px}
    .deep p{margin:0 0 14px;max-width:48em}.deep ul,.deep ol{margin:0 0 14px 24px;max-width:48em}.deep li{margin:4px 0}.deep hr{border:0;border-top:1px solid var(--rule);margin:28px 0}
    .deep blockquote{border-left:3px solid var(--rule);padding:2px 14px;color:var(--ink2);margin:0 0 14px}
    .deep a{color:var(--cobalt);text-decoration:underline;text-decoration-color:#B9C6F3;text-underline-offset:2px}
    .tbl{overflow-x:auto;margin:0 0 16px;border:1px solid var(--rule);border-radius:8px;background:var(--sheet)}
    .tbl table{border-collapse:collapse;width:100%;font-size:14px}.tbl th{text-align:left;background:var(--wash);font-size:12.5px;color:var(--ink2);font-weight:700;padding:9px 12px;border-bottom:1px solid var(--rule)}
    .tbl td{padding:9px 12px;border-bottom:1px solid var(--rule);vertical-align:top}.tbl tr:last-child td{border-bottom:0}
    .src{display:flex;flex-wrap:wrap;gap:6px;align-items:center;margin:-4px 0 18px!important;font-size:12.5px;max-width:none!important}.src>span:first-child{color:var(--ink3);font-weight:700;margin-right:2px}
    .cite{font-family:ui-monospace,"SF Mono",Menlo,monospace;font-size:11.5px;background:var(--wash);border:1px solid var(--rule);border-radius:5px;padding:1px 7px;color:var(--ink2)!important;text-decoration:none!important;white-space:nowrap}
    a.cite:hover{border-color:var(--cobalt);color:var(--cobalt)!important}
    .mm{margin:0 0 16px;background:var(--sheet);border:1px solid var(--rule);border-radius:10px;padding:16px;overflow-x:auto}
    .mm pre.mermaid{font-family:ui-monospace,Menlo,monospace;font-size:12px;color:var(--ink2);white-space:pre;margin:0;text-align:center}
    .mm pre.mermaid[data-processed]{white-space:normal}.mm svg{max-width:100%;height:auto}
    .mm details{margin-top:10px;font-size:12.5px;color:var(--ink3)}.mm details summary{cursor:pointer}.mm details pre{margin-top:8px;text-align:left}
    .mm.bad pre.mermaid{text-align:left;color:var(--ink)}.mm .why{font-size:12.5px;color:var(--ink3);margin-top:8px}
    pre.code[data-lang]::before{content:attr(data-lang);position:absolute;left:14px;top:-9px;font-size:10.5px;background:#1D2740;color:#9FB0D6;border-radius:4px;padding:1px 7px}
    pre.code[data-lang]{margin-top:14px;overflow:visible}pre.code[data-lang] code{display:block;overflow-x:auto}
    .files.one li{grid-template-columns:1fr}
    """

    /// Draws the Mermaid diagrams of the page being shown. The library loads from a CDN; without a network the diagram's source is shown instead.
    static let mermaidJS = """
    window.__mm=function(page){
      if(!page)return;var nodes=Array.prototype.slice.call(page.querySelectorAll('pre.mermaid:not([data-processed])'));
      if(!nodes.length)return;
      if(!window.mermaid){nodes.forEach(function(n){var f=n.parentNode;if(!f.classList.contains('bad')&&window.__mmFailed){f.classList.add('bad');var w=document.createElement('p');w.className='why';w.textContent='The diagram library could not be loaded (no network), so this is the diagram as text.';f.appendChild(w)}});return}
      try{mermaid.initialize({startOnLoad:false,securityLevel:'strict',theme:'neutral',flowchart:{useMaxWidth:true}})}catch(e){}
      nodes.forEach(function(n,i){
        var src=n.textContent,id='mm'+Date.now()+'_'+i;
        mermaid.render(id,src).then(function(r){n.innerHTML=r.svg;n.setAttribute('data-processed','1')},function(){
          n.setAttribute('data-processed','1');var f=n.parentNode;f.classList.add('bad');var w=document.createElement('p');w.className='why';w.textContent='This diagram has a syntax error, so it is shown as text.';f.appendChild(w);
          var junk=document.getElementById('d'+id);if(junk)junk.remove()});
      });
    };
    """
}
