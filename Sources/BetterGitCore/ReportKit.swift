import Foundation

// The building blocks of the generated reports: escaping, the stylesheet, a treemap and a layered flow diagram, both drawn as inline SVG.
// Reports are made from these, not written by an agent, so they look the same every time and need no network.

public enum ReportKit {
    public static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
         .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Cuts to `n` characters with an ellipsis in the middle of a path-like string, or at the end otherwise.
    public static func shorten(_ s: String, _ n: Int) -> String {
        guard s.count > n, n > 3 else { return s }
        if s.contains("/") {
            let tail = String(s.suffix(max(n - 2, 1)))
            return "…" + tail
        }
        return String(s.prefix(n - 1)) + "…"
    }

    public static func compact(_ n: Int) -> String { n >= 10_000 ? String(format: "%.1fk", Double(n) / 1000) : n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : "\(n)" }

    public static let css = """
    :root{--paper:#F2F4F7;--sheet:#FFFFFF;--ink:#172033;--ink2:#566074;--ink3:#8792A6;--rule:#D5DBE5;--wash:#E9EDF3;
      --add:#0E7C66;--del:#B3402F;--mod:#B7791F;--cobalt:#2749D8;--low:#C5D0E2;--mid:#E3BE72;--high:#D4624A}
    *{box-sizing:border-box;margin:0;padding:0}
    html{background:var(--paper)}
    body{font-family:"Avenir Next","Avenir","Helvetica Neue",system-ui,sans-serif;color:var(--ink);font-size:15px;line-height:1.55;
      -webkit-font-smoothing:antialiased;padding:56px 0 72px}
    .page{max-width:1040px;margin:0 auto;padding:0 40px}
    .display{font-family:"Avenir Next Condensed","Avenir Next","Helvetica Neue",system-ui,sans-serif}
    code,.path{font-family:ui-monospace,"SF Mono",Menlo,Consolas,monospace;font-size:.86em}
    h1{font-weight:700;font-size:44px;line-height:1.08;letter-spacing:-.012em;max-width:22em}
    h2{font-weight:700;font-size:25px;line-height:1.2;letter-spacing:-.005em;margin-bottom:14px}
    h3{font-weight:600;font-size:16px;line-height:1.3}
    p{max-width:44em}
    .num{color:var(--cobalt)}
    header .meta{display:flex;flex-wrap:wrap;gap:6px 22px;margin-top:16px;color:var(--ink2);font-size:14px;align-items:center}
    .meta .branch{display:inline-flex;gap:8px;align-items:center}
    .meta .plus{color:var(--add);font-weight:600}.meta .minus{color:var(--del);font-weight:600}
    .squares{display:inline-flex;gap:2px;vertical-align:-1px}.squares i{width:9px;height:9px;border-radius:2px;display:block}
    .verdict{font-size:23px;line-height:1.42;max-width:34em;margin-top:34px;font-weight:500}
    .purpose{color:var(--ink2);margin-top:12px;font-size:16px}
    section{margin-top:56px}
    section>.lede{color:var(--ink2);margin:-4px 0 20px;max-width:48em}
    .sheet{background:var(--sheet);border:1px solid var(--rule);border-radius:6px}
    .map{padding:14px}
    .legend{display:flex;gap:18px;flex-wrap:wrap;color:var(--ink2);font-size:12.5px;margin-top:12px}
    .legend span{display:inline-flex;gap:7px;align-items:center}.legend i{width:11px;height:11px;border-radius:2px;display:block}
    .decision{display:grid;grid-template-columns:1.1fr 1fr 1fr;gap:0;border-top:1px solid var(--rule);border-bottom:1px solid var(--rule)}
    .decision>div{padding:22px 26px 24px 0}
    .decision>div+div{padding-left:26px;border-left:1px solid var(--rule)}
    .tier{font-family:"Avenir Next Condensed","Avenir Next",sans-serif;font-size:46px;font-weight:700;line-height:1;margin-bottom:10px}
    .tier.low{color:var(--add)}.tier.medium{color:var(--mod)}.tier.high{color:var(--del)}
    .bars{display:grid;gap:9px;margin-top:12px}
    .bar{display:grid;grid-template-columns:1fr 36px;gap:10px;align-items:center;font-size:13px}
    .bar .t{display:block;color:var(--ink)}.bar .d{display:block;color:var(--ink3);font-size:12px}
    .bar .v{font-family:"Avenir Next Condensed",sans-serif;font-weight:700;text-align:right;font-size:15px}
    .bar .track{height:4px;background:var(--wash);border-radius:2px;margin-top:5px;overflow:hidden}.bar .track b{display:block;height:100%;border-radius:2px}
    .door{font-family:"Avenir Next Condensed","Avenir Next",sans-serif;font-size:30px;font-weight:700;line-height:1.1;margin-bottom:6px}
    .kv{display:grid;grid-template-columns:auto 1fr;gap:5px 14px;margin-top:12px;font-size:13.5px}.kv dt{color:var(--ink3)}.kv dd{color:var(--ink)}
    .muted{color:var(--ink2)}.small{font-size:13px}
    svg text{font-family:"Avenir Next","Helvetica Neue",system-ui,sans-serif}
    svg .mono{font-family:ui-monospace,"SF Mono",Menlo,monospace}
    table{border-collapse:collapse;width:100%}
    th{font-weight:600;text-align:left;font-size:14px;color:var(--ink2);padding:0 22px 10px 0;border-bottom:1px solid var(--rule)}
    td{vertical-align:top;padding:14px 22px 14px 0;border-bottom:1px solid var(--rule);font-size:14.5px}
    td:first-child{font-weight:600;width:19%}td:nth-child(2){width:40%;color:var(--ink2)}
    .after{color:var(--ink)}
    ol.steps,ul.check{list-style:none}
    ul.check li{display:grid;grid-template-columns:5px 1fr;gap:16px;padding:14px 0;border-bottom:1px solid var(--rule)}
    ul.check li:first-child{padding-top:0}
    ul.check .sev{border-radius:3px;background:var(--low)}
    ul.check .sev.high{background:var(--del)}ul.check .sev.medium{background:var(--mod)}
    ul.check p{margin-top:3px;color:var(--ink2);font-size:14.5px}
    ul.check .path{display:inline-block;margin-top:6px;color:var(--ink3)}
    ol.steps{position:relative;margin-left:13px;border-left:2px solid var(--rule)}
    ol.steps li{position:relative;padding:0 0 22px 28px}
    ol.steps li:last-child{padding-bottom:0}
    ol.steps li::before{content:"";position:absolute;left:-8px;top:5px;width:14px;height:14px;border-radius:50%;background:var(--sheet);border:2px solid var(--cobalt)}
    ol.steps .path{display:block;color:var(--ink);font-size:13.5px}
    ol.steps p{color:var(--ink2);margin-top:2px;font-size:14.5px}
    .clash li{padding:12px 0;border-bottom:1px solid var(--rule);list-style:none}
    .clash .path{color:var(--ink3);display:block;margin-top:3px}
    footer{margin-top:64px;padding-top:18px;border-top:1px solid var(--rule);color:var(--ink3);font-size:12.5px}
    .cards2{display:grid;grid-template-columns:1fr 1fr;gap:18px}
    .tag{display:inline-block;font-size:12.5px;font-weight:600;padding:3px 10px;border-radius:99px;border:1px solid var(--rule);color:var(--ink2);margin-right:8px}
    .tag.strong{background:#DDF0EA;border-color:#B7DDD1;color:#0B5B4B}.tag.worth{background:#F7EBCF;border-color:#EBD7A6;color:#7A5410}.tag.spec{background:var(--wash)}
    .cand{padding:34px 0;border-top:1px solid var(--rule)}
    .cand h3{font-size:24px;font-weight:700;margin-bottom:8px}
    .wins{display:flex;flex-wrap:wrap;gap:8px;margin-top:14px;list-style:none}.wins li{background:var(--wash);border-radius:4px;padding:3px 10px;font-size:13px;color:var(--ink2)}
    .diagram h4{font-size:13.5px;font-weight:600;color:var(--ink2);margin:18px 0 8px}
    .why .problem{font-size:21px;line-height:1.5;max-width:36em;font-weight:500}.why .why-now{color:var(--ink2);margin-top:12px;font-size:16px}
    .scns{display:grid;grid-template-columns:1fr 1fr;gap:16px}.scn{background:var(--sheet);border:1px solid var(--rule);border-radius:8px;padding:16px 18px}
    .scn h3{font-size:16px}.scn .trig{color:var(--ink2);font-size:13.5px;margin-top:4px}.pair{display:grid;grid-template-columns:1fr 22px 1fr;gap:6px;align-items:stretch;margin-top:14px}
    .pair .arrow{align-self:center;text-align:center;color:var(--ink3);font-size:18px}.side{border-radius:6px;padding:10px 12px;border:1px solid var(--rule)}
    .side.was{background:#FBF1EE;border-color:#EBCFC8}.side.is{background:#EAF5F0;border-color:#C5E2D6}.side .lab{font-size:11.5px;font-weight:700;color:var(--ink3);margin-bottom:6px}
    .side ol{list-style:none;display:grid;gap:5px}.side li{font-size:13px;background:#fff;border:1px solid var(--rule);border-radius:5px;padding:4px 8px;position:relative}
    .side li+li::before{content:"↓";position:absolute;left:10px;top:-13px;font-size:10px;color:var(--ink3)}.side li+li{margin-top:7px}
    .out{margin-top:10px;font-size:13px;font-weight:600;padding:5px 9px;border-radius:5px;background:var(--wash);color:var(--ink2)}.out.bad{background:#F6DDD8;color:var(--del)}.out.good{background:#DDF2EA;color:var(--add)}
    .two{display:grid;grid-template-columns:1fr 1fr;gap:24px}.sub{font-size:13px;color:var(--ink3);font-weight:600;margin-bottom:10px}
    .none{background:var(--sheet);border:1px dashed var(--rule);border-radius:6px;padding:14px 16px;color:var(--ink2);font-size:14px}
    .brk{background:var(--sheet);border:1px solid var(--rule);border-left:5px solid var(--high);border-radius:6px;padding:12px 16px;margin-bottom:10px}.brk.risky{border-left-color:var(--mid)}
    .brk .tag{font-size:11px;font-weight:700;color:#fff;background:var(--high);border-radius:4px;padding:1px 7px}.brk.risky .tag{background:var(--mod)}.brk h3{font-size:15px;margin-top:6px}.brk p{font-size:13.5px;margin-top:4px;color:var(--ink2)}.brk .who{color:var(--ink3);font-size:12.5px}
    table.api{width:100%;border-collapse:collapse;background:var(--sheet);border:1px solid var(--rule);border-radius:6px}table.api td{padding:10px 12px;border-bottom:1px solid var(--rule);vertical-align:top;font-size:13.5px}table.api tr:last-child td{border:0}
    .kind{font-size:11px;font-weight:700;padding:2px 7px;border-radius:4px;background:var(--wash);color:var(--ink2)}.kind.added{background:#DDF2EA;color:var(--add)}.kind.removed{background:#F6DDD8;color:var(--del)}.kind.changed{background:#F7EBCF;color:var(--mod)}
    .sig{margin-top:4px;font-size:12.5px;color:var(--ink2)}.sig span{display:inline-block;width:30px;color:var(--ink3)}.sig.old code{text-decoration:line-through;text-decoration-color:#C99}table.api p{margin-top:4px;color:var(--ink2);font-size:13px}
    .snips{display:grid;gap:18px}.snip{background:var(--sheet);border:1px solid var(--rule);border-radius:8px;overflow:hidden}.snip figcaption{padding:14px 18px;border-bottom:1px solid var(--rule)}
    .snip .ttl{font-weight:700;font-size:15px}.snip .path{color:var(--ink2);margin-top:2px}.snip figcaption p{color:var(--ink2);font-size:13.5px;margin-top:6px;max-width:48em}
    .codebox{font-family:ui-monospace,"SF Mono",Menlo,Consolas,monospace;font-size:12.5px;line-height:1.6;overflow-x:auto;background:#FBFCFD}
    .ln{display:flex;min-width:max-content}.ln code{white-space:pre;padding-right:18px;font-size:inherit}.ln .no{width:48px;text-align:right;padding-right:10px;color:var(--ink3);flex:none;user-select:none}.ln .sg{width:16px;flex:none;color:var(--ink3);text-align:center}
    .ln.add{background:#E6F4EE}.ln.add .sg{color:var(--add)}.ln.del{background:#FAEAE6}.ln.del .sg{color:var(--del)}
    .cm{display:flex;gap:10px;align-items:flex-start;margin:2px 14px 6px 64px;padding:8px 12px;background:#FFF8E1;border:1px solid #EBD9A0;border-radius:6px;font-family:"Avenir Next","Helvetica Neue",system-ui,sans-serif;font-size:13px;line-height:1.5;color:var(--ink);min-width:0;white-space:normal}
    .cm .bub{flex:none;font-size:10.5px;font-weight:700;color:#8A6A00;background:#F6E7A8;border-radius:3px;padding:1px 6px;margin-top:2px}.cm p{max-width:none;margin:0}
    .stackbar{position:sticky;top:0;z-index:5;display:flex;gap:18px;align-items:center;background:rgba(246,247,249,.94);backdrop-filter:blur(8px);border-bottom:1px solid var(--rule);padding:12px 40px;overflow-x:auto;margin-top:-56px;margin-bottom:40px}
    .stackbar .who{flex:none;line-height:1.25}.stackbar .who small{display:block;font-size:12px;font-weight:600;color:var(--ink3)}.stackbar .who b{font-size:15px}
    .stackbar .tabs{display:flex;gap:10px;flex:1;min-width:max-content}.stackbar .tab{flex:1;min-width:104px;text-align:center;background:var(--sheet);border:1px solid var(--rule);border-radius:8px;padding:6px 10px;font-size:14px;color:var(--ink2);line-height:1.25}
    .stackbar .tab small{display:block;font-size:12px;color:var(--ink3);font-weight:600}.stackbar .tab.on{background:var(--cobalt);border-color:var(--cobalt);color:#fff;font-weight:600}.stackbar .tab.on small{color:#D6DEFA}
    .hero-scn{margin-bottom:18px}.hero-scn h3{font-size:20px}.hero-scn .trig{color:var(--ink2);margin:3px 0 14px}.panels{display:grid;grid-template-columns:1fr 1fr;gap:18px}
    .side.big{background:var(--sheet);border:1px solid var(--rule);border-radius:12px;padding:18px 20px}.side.big.was,.side.big.is{background:var(--sheet);border-color:var(--rule)}
    .side .lab{display:flex;gap:10px;align-items:center;font-size:17px;font-weight:700;color:var(--ink);margin-bottom:12px}.side .lab .badge{font-size:12px;font-weight:700;letter-spacing:.04em;padding:3px 9px;border-radius:5px;background:var(--wash);color:var(--ink2)}
    .side.was .lab .badge{background:#FBE4DF;color:var(--del)}.side.is .lab .badge{background:#DDF2EA;color:var(--add)}.side:not(.big) .lab{font-size:11.5px}
    .side li{display:flex;gap:10px;justify-content:space-between;align-items:center}.side.big li{font-size:15.5px;padding:11px 14px;border-radius:9px;background:#FAFBFC;margin-top:0}.side.big li+li{margin-top:12px}
    .side li .v{font-family:ui-monospace,"SF Mono",Menlo,monospace;font-size:.92em;font-weight:700;color:var(--ink);flex:none}
    .side li.bad{background:#FDF1EF;border-color:#EBCFC8}.side li.bad .v{color:var(--del)}.side li.good{background:#EAF5F0;border-color:#C5E2D6}.side li.good .v{color:var(--add)}
    .side.big li{border:1px solid var(--rule)}.side.big li.bad{border-color:#EBCFC8}.side.big li.good{border-color:#C5E2D6}.side.big li::before{content:none}.side.big li+li::before{content:"▾";position:absolute;left:50%;top:-17px;font-size:11px;color:var(--ink3)}
    .side .note{color:var(--ink2);font-size:14px;margin-top:12px;max-width:none}
    .place{background:var(--sheet);border:1px solid var(--rule);border-radius:12px;padding:20px 24px}.place h3{font-size:18px;margin-bottom:8px}.place p{font-size:16px;max-width:52em}
    .scns{grid-template-columns:repeat(2,minmax(0,1fr))}.scn{min-width:0}.scn .pair{grid-template-columns:minmax(0,1fr);gap:4px}.scn .pair .arrow{transform:rotate(90deg);padding:0}
    .scn .side{min-width:0}.scn .side li+li::before{content:none}.scn .side li{gap:12px}
    .side li{flex-wrap:wrap;min-width:0}.side li .t{min-width:0;overflow-wrap:anywhere;flex:1 1 auto}.side li .v{max-width:100%;overflow-wrap:anywhere;text-align:right;flex:0 1 auto}
    .side .out{overflow-wrap:anywhere}.panels>.side{min-width:0}
    @media (max-width:760px){.scns{grid-template-columns:1fr}.panels{grid-template-columns:1fr}.stackbar{padding:10px 16px}}
    @media (max-width:760px){.scns,.two{grid-template-columns:1fr}.pair{grid-template-columns:1fr}.pair .arrow{transform:rotate(90deg)}}
    @media (max-width:760px){.decision{grid-template-columns:1fr}.decision>div+div{border-left:0;border-top:1px solid var(--rule);padding-left:0}.cards2{grid-template-columns:1fr}h1{font-size:34px}}
    @media print{body{padding:0}html{background:#fff}}
    """

    // MARK: Treemap

    public struct Item: Sendable { public let id: String; public let value: Double; public init(id: String, value: Double) { self.id = id; self.value = value } }
    public struct Box: Sendable, Equatable { public var x: Double, y: Double, w: Double, h: Double
        public init(x: Double, y: Double, w: Double, h: Double) { self.x = x; self.y = y; self.w = w; self.h = h } }

    /// Squarified treemap: tiles with areas proportional to `value`, kept as close to square as possible so labels stay readable.
    public static func squarify(_ items: [Item], in box: Box) -> [String: Box] {
        let list = items.filter { $0.value > 0 }.sorted { ($0.value, $1.id) > ($1.value, $0.id) }
        let total = list.reduce(0) { $0 + $1.value }
        guard total > 0, box.w > 0, box.h > 0 else { return [:] }
        let scale = box.w * box.h / total
        var out: [String: Box] = [:]
        var free = box
        var row: [Item] = []

        func worst(_ r: [Item], _ side: Double) -> Double {
            let areas = r.map { $0.value * scale }
            let s = areas.reduce(0, +), mx = areas.max() ?? 0, mn = areas.min() ?? 0
            guard s > 0, mn > 0 else { return .infinity }
            return max(side * side * mx / (s * s), (s * s) / (side * side * mn))
        }
        func layout(_ r: [Item]) {
            let area = r.reduce(0) { $0 + $1.value * scale }
            if free.w >= free.h {                         // lay the row down the left edge
                let w = area / free.h; var y = free.y
                for it in r { let h = it.value * scale / w; out[it.id] = Box(x: free.x, y: y, w: w, h: h); y += h }
                free = Box(x: free.x + w, y: free.y, w: free.w - w, h: free.h)
            } else {                                      // or along the top edge
                let h = area / free.w; var x = free.x
                for it in r { let w = it.value * scale / h; out[it.id] = Box(x: x, y: free.y, w: w, h: h); x += w }
                free = Box(x: free.x, y: free.y + h, w: free.w, h: free.h - h)
            }
        }
        for it in list {
            let side = min(free.w, free.h)
            if row.isEmpty || worst(row + [it], side) <= worst(row, side) { row.append(it) }
            else { layout(row); row = [it] }
        }
        if !row.isEmpty { layout(row) }
        return out
    }

    // MARK: Flow diagram

    public struct GraphNode: Sendable, Hashable { public enum Kind: String, Sendable { case new, changed, removed, existing }
        public let id: String; public let label: String; public let kind: Kind; public let note: String?
        public init(id: String, label: String, kind: Kind, note: String? = nil) { self.id = id; self.label = label; self.kind = kind; self.note = note } }
    public struct GraphLink: Sendable, Hashable { public let from: String; public let to: String; public let label: String?
        public init(from: String, to: String, label: String? = nil) { self.from = from; self.to = to; self.label = label } }
    public struct Graph: Sendable { public var nodes: [GraphNode]; public var links: [GraphLink]
        public init(nodes: [GraphNode], links: [GraphLink]) { self.nodes = nodes; self.links = links } }

    /// Layers: each node sits one step right of the furthest node that points at it (cycles are broken at the edge that closes them).
    public static func layers(_ g: Graph) -> [String: Int] {
        let ids = g.nodes.map(\.id)
        var out: [String: [String]] = [:]
        for l in g.links where l.from != l.to { out[l.from, default: []].append(l.to) }
        var state: [String: Int] = [:]                    // 1 visiting, 2 done
        var back = Set<String>()
        func dfs(_ n: String) {
            state[n] = 1
            for m in out[n] ?? [] {
                if state[m] == 1 { back.insert("\(n)>\(m)") } else if state[m] == nil { dfs(m) }
            }
            state[n] = 2
        }
        for n in ids where state[n] == nil { dfs(n) }
        var layer: [String: Int] = Dictionary(uniqueKeysWithValues: ids.map { ($0, 0) })
        var changed = true, guardRounds = 0
        while changed && guardRounds < ids.count + 2 {
            changed = false; guardRounds += 1
            for l in g.links where l.from != l.to && !back.contains("\(l.from)>\(l.to)") {
                if let a = layer[l.from], let b = layer[l.to], b < a + 1 { layer[l.to] = a + 1; changed = true }
            }
        }
        return layer
    }

    /// An inline SVG of the graph, left to right.
    public static func graphSVG(_ g: Graph, width: Double = 960, interactive: Bool = false) -> String {
        guard !g.nodes.isEmpty else { return "" }
        let layer = layers(g)
        let count = (layer.values.max() ?? 0) + 1
        var columns = Array(repeating: [GraphNode](), count: count)
        for n in g.nodes { columns[layer[n.id] ?? 0].append(n) }
        // Order each column by the average row of what points into it, so lines cross less.
        var row: [String: Double] = [:]
        for (i, n) in columns[0].enumerated() { row[n.id] = Double(i) }
        for c in 1..<max(count, 1) where c < count {
            columns[c].sort { a, b in
                func bary(_ n: GraphNode) -> Double {
                    let src = g.links.filter { $0.to == n.id }.compactMap { row[$0.from] }
                    return src.isEmpty ? 99 : src.reduce(0, +) / Double(src.count)
                }
                return (bary(a), a.id) < (bary(b), b.id)
            }
            for (i, n) in columns[c].enumerated() { row[n.id] = Double(i) }
        }
        let nodeW = min(176.0, (width - 40) / Double(count) - 44), nodeH = 52.0, gapY = 22.0, pad = 20.0
        let maxRows = columns.map(\.count).max() ?? 1
        let height = Double(maxRows) * (nodeH + gapY) - gapY + pad * 2
        let gapX = count > 1 ? (width - pad * 2 - nodeW) / Double(count - 1) : 0
        var pos: [String: (x: Double, y: Double)] = [:]
        for (c, col) in columns.enumerated() {
            let colH = Double(col.count) * (nodeH + gapY) - gapY
            for (r, n) in col.enumerated() { pos[n.id] = (pad + Double(c) * gapX, (height - colH) / 2 + Double(r) * (nodeH + gapY)) }
        }
        func style(_ k: GraphNode.Kind) -> (fill: String, stroke: String, dash: String, bold: Bool) {
            switch k {
            case .new: ("#E5EBFC", "#2749D8", "", true)
            case .changed: ("#FBF1DC", "#B7791F", "", true)
            case .removed: ("#F8E4E0", "#B3402F", "5 4", false)
            case .existing: ("#FFFFFF", "#AEB8CA", "", false)
            }
        }
        var svg = "<svg viewBox=\"0 0 \(Int(width)) \(Int(height))\" width=\"100%\" role=\"img\">"
        svg += "<defs><marker id=\"ah\" viewBox=\"0 0 10 10\" refX=\"9\" refY=\"5\" markerWidth=\"7\" markerHeight=\"7\" orient=\"auto-start-reverse\"><path d=\"M0 1L9 5L0 9z\" fill=\"#7C879B\"/></marker></defs>"
        var labels = ""
        for l in g.links {
            guard let a = pos[l.from], let b = pos[l.to], l.from != l.to else { continue }
            let forward = b.x > a.x
            let x1 = forward ? a.x + nodeW : a.x, y1 = a.y + nodeH / 2
            let x2 = forward ? b.x : b.x + nodeW, y2 = b.y + nodeH / 2
            let dx = max(abs(x2 - x1) * 0.5, 30) * (forward ? 1 : -1)
            let edgeAttrs = interactive ? " class=\"ge\" data-from=\"\(esc(l.from))\" data-to=\"\(esc(l.to))\"" : ""
            svg += "<path\(edgeAttrs) d=\"M\(r(x1)) \(r(y1)) C\(r(x1 + dx)) \(r(y1)) \(r(x2 - dx)) \(r(y2)) \(r(x2)) \(r(y2))\" fill=\"none\" stroke=\"#7C879B\" stroke-width=\"1.4\" marker-end=\"url(#ah)\"/>"
            let spansOne = abs((layer[l.to] ?? 0) - (layer[l.from] ?? 0)) == 1
            if let t = l.label, !t.isEmpty, spansOne, abs(x2 - x1) >= Double(min(t.count, 22)) * 6.0 + 18 {      // a label that doesn't fit would sit on a node
                let mx = (x1 + x2) / 2, my = (y1 + y2) / 2
                labels += "<text x=\"\(r(mx))\" y=\"\(r(my - 6))\" font-size=\"11\" fill=\"#566074\" text-anchor=\"middle\" paint-order=\"stroke\" stroke=\"#fff\" stroke-width=\"4\">\(esc(shorten(t, 22)))</text>"
            }
        }
        for n in g.nodes {
            guard let p = pos[n.id] else { continue }
            let s = style(n.kind)
            if interactive { svg += "<g class=\"gn\" data-id=\"\(esc(n.id))\" tabindex=\"0\" role=\"button\">" }
            svg += "<rect x=\"\(r(p.x))\" y=\"\(r(p.y))\" width=\"\(r(nodeW))\" height=\"\(r(nodeH))\" rx=\"5\" fill=\"\(s.fill)\" stroke=\"\(s.stroke)\" stroke-width=\"\(s.bold ? 1.8 : 1.2)\"\(s.dash.isEmpty ? "" : " stroke-dasharray=\"\(s.dash)\"")/>"
            let perLine = max(8, Int(nodeW / 7.2))
            let lines = wrap(n.label, perLine, maxLines: 2)
            let showNote = n.note != nil && lines.count == 1
            let startY = p.y + (showNote ? 21 : (nodeH - Double(lines.count) * 15) / 2 + 11)
            for (i, line) in lines.enumerated() {
                svg += "<text x=\"\(r(p.x + nodeW / 2))\" y=\"\(r(startY + Double(i) * 15))\" font-size=\"13\" font-weight=\"\(s.bold ? 600 : 500)\" fill=\"#172033\" text-anchor=\"middle\">\(esc(line))</text>"
            }
            if showNote, let note = n.note, !note.isEmpty {
                svg += "<text x=\"\(r(p.x + nodeW / 2))\" y=\"\(r(p.y + 39))\" font-size=\"11\" fill=\"#566074\" text-anchor=\"middle\">\(esc(shorten(note, perLine + 4)))</text>"
            }
            if interactive { svg += "</g>" }
        }
        return svg + labels + "</svg>"          // labels last, so a node never hides one
    }

    static func r(_ v: Double) -> String { String(format: "%.1f", v) }

    /// Greedy word wrap, with the last line cut if there are too many.
    public static func wrap(_ text: String, _ width: Int, maxLines: Int) -> [String] {
        var lines: [String] = [], cur = ""
        for w in text.split(separator: " ").map(String.init) {
            if cur.isEmpty { cur = w } else if cur.count + 1 + w.count <= width { cur += " " + w } else { lines.append(cur); cur = w }
        }
        if !cur.isEmpty { lines.append(cur) }
        if lines.count > maxLines { lines = Array(lines.prefix(maxLines)); lines[maxLines - 1] = shorten(lines[maxLines - 1] + "…", width) }
        return lines.map { shorten($0, width) }
    }

    public static var legend: String {
        "<div class=\"legend\"><span><i style=\"background:#E5EBFC;border:1.8px solid #2749D8\"></i>New</span><span><i style=\"background:#FBF1DC;border:1.8px solid #B7791F\"></i>Changed</span><span><i style=\"background:#F8E4E0;border:1.2px dashed #B3402F\"></i>Removed</span><span><i style=\"background:#fff;border:1.2px solid #AEB8CA\"></i>Already there</span></div>"
    }

    /// The five-square diffstat GitHub uses.
    public static func squares(add: Int, del: Int) -> String {
        let total = add + del
        var g = total == 0 ? 0 : Int((Double(add) / Double(total) * 5).rounded()); var rd = total == 0 ? 0 : 5 - g
        if add > 0 && g == 0 { g = 1; rd = 4 }; if del > 0 && rd == 0 { rd = 1; g = 4 }
        return "<span class=\"squares\">" + (0..<5).map { i in "<i style=\"background:\(i < g ? "#0E7C66" : i < g + rd ? "#B3402F" : "#D5DBE5")\"></i>" }.joined() + "</span>"
    }
}
