import SwiftUI
import WebKit
import ForkhandCore

/// GitHub-flavoured Markdown as native text: headings, nested and numbered and task lists, quotes, rules, tables, code, and Mermaid diagrams
/// drawn as diagrams. Used for pull request descriptions and for what agents write.
struct MarkdownView: View {
    let text: String

    private func inline(_ s: String) -> Text {
        if let a = try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) { return Text(a) }
        return Text(verbatim: s)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(MarkdownBlocks.parse(text)) { b in block(b) }
        }.textSelection(.enabled)
    }

    @ViewBuilder private func block(_ b: MarkdownBlock) -> some View {
        switch b.kind {
        case .heading(let n):
            let size: CGFloat = [20, 17, 14.5, 13.5, 13, 12.5][min(n, 6) - 1]
            VStack(alignment: .leading, spacing: 6) {
                inline(b.text).font(.scaled(size: size, weight: .semibold)).foregroundStyle(n >= 5 ? Theme.mutedForeground : Theme.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                if n <= 2 { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
            }.padding(.top, n <= 2 ? 10 : 6)
        case .bullet(let level):
            item(level: level) { Text("•").foregroundStyle(Theme.faint) } text: { inline(b.text) }
        case .numbered(let level, let number):
            item(level: level) { Text(verbatim: number + ".").foregroundStyle(Theme.mutedForeground).monospacedDigit() } text: { inline(b.text) }
        case .task(let level, let done):
            item(level: level) { Image(systemName: done ? "checkmark.square.fill" : "square").foregroundStyle(done ? Theme.success : Theme.faint).accessibilityLabel(done ? "Completed" : "Not completed") } text: {
                inline(b.text).foregroundStyle(done ? Theme.mutedForeground : Theme.foreground)
            }
        case .quote:
            inline(b.text).font(.scaled(size: 13)).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 12).overlay(alignment: .leading) { Rectangle().fill(Theme.lineStrong).frame(width: 3) }
        case .rule:
            Rectangle().fill(Theme.lineMuted).frame(height: 1).padding(.vertical, 4)
        case .code:
            Text(verbatim: b.text).font(.scaled(size: 12, design: .monospaced)).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.inset, in: RoundedRectangle(cornerRadius: 6))
        case .mermaid:
            MermaidBlock(source: b.text)
        case .table(let header, let rows):
            table(header, rows)
        case .para:
            inline(b.text).font(.scaled(size: 13)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func item<M: View>(level: Int, @ViewBuilder mark: () -> M, text: () -> Text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            mark().font(.scaled(size: 13)).frame(minWidth: 12, alignment: .trailing)
            text().font(.scaled(size: 13)).fixedSize(horizontal: false, vertical: true)
        }.padding(.leading, CGFloat(min(level, 5)) * 18)
    }

    private func table(_ header: [String], _ rows: [[String]]) -> some View {
        let columns = max(header.count, rows.map(\.count).max() ?? 0)
        return Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow { ForEach(0..<columns, id: \.self) { c in cell(c < header.count ? header[c] : "", head: true) } }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                GridRow { ForEach(0..<columns, id: \.self) { c in cell(c < r.count ? r[c] : "", head: false) } }
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func cell(_ s: String, head: Bool) -> some View {
        inline(s).font(.scaled(size: 12.5, weight: head ? .semibold : .regular)).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10).padding(.vertical, 5).frame(maxWidth: .infinity, alignment: .leading)
            .background(head ? Theme.card : Color.clear)
            .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: head ? 0 : 1) }
    }
}

/// A Mermaid diagram, drawn. Mermaid is loaded from a CDN, so this needs the network; without it, or if the diagram doesn't parse, the
/// source is shown instead, as it was written.
struct MermaidBlock: View {
    let source: String
    @State private var height: CGFloat = 0
    @State private var failed: String?
    @State private var showSource = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if Snapshot.active || failed != nil || showSource {
                Text(verbatim: source).font(.scaled(size: 12, design: .monospaced)).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.inset, in: RoundedRectangle(cornerRadius: 6))
            }
            if !Snapshot.active, failed == nil {
                MermaidWeb(source: source, height: $height, failed: $failed)
                    .frame(height: max(height, 60)).frame(maxWidth: .infinity)
                    .background(Theme.inset, in: RoundedRectangle(cornerRadius: 6))
                    .overlay { if height == 0 { ProgressView().controlSize(.small) } }
            }
            HStack(spacing: 10) {
                if let failed { Text(verbatim: "The diagram couldn't be drawn: \(failed)").font(Theme.Font.caption).foregroundStyle(Theme.faint).lineLimit(2) }
                else if !Snapshot.active {
                    Button(showSource ? "Hide the source" : "Show the source") { showSource.toggle() }.buttonStyle(.plain).font(Theme.Font.caption).foregroundStyle(Theme.faint)
                }
            }
        }
    }
}

private struct MermaidWeb: NSViewRepresentable {
    let source: String
    @Binding var height: CGFloat
    @Binding var failed: String?

    static let script = "https://cdn.jsdelivr.net/npm/mermaid@10.9.1/dist/mermaid.min.js"

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.add(context.coordinator, name: "mm")
        let w = PassthroughWebView(frame: .zero, configuration: config)
        w.setValue(false, forKey: "drawsBackground")
        w.loadHTMLString(Self.page(source), baseURL: nil)
        context.coordinator.loaded = source
        return w
    }

    func updateNSView(_ w: WKWebView, context: Context) {
        guard context.coordinator.loaded != source else { return }
        context.coordinator.loaded = source
        w.loadHTMLString(Self.page(source), baseURL: nil)
    }

    static func dismantleNSView(_ w: WKWebView, coordinator: Coordinator) { w.configuration.userContentController.removeScriptMessageHandler(forName: "mm") }

    /// The diagram's source goes in as text content, escaped, so nothing in a pull request description can run as script in the page.
    static func page(_ source: String) -> String {
        let esc = source.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        let p = Theme.palette
        // Mermaid's own names for the parts of a diagram, filled from the theme in use.
        let vars = "{ darkMode: \(Theme.current.isDark), background: '\(p.inset.css)', primaryColor: '\(p.secondary.css)', primaryTextColor: '\(p.foreground.css)', primaryBorderColor: '\(p.borderStrong.css)', "
            + "lineColor: '\(p.muted.css)', secondaryColor: '\(p.card.css)', tertiaryColor: '\(p.background.css)', textColor: '\(p.foreground.css)', mainBkg: '\(p.secondary.css)', nodeBorder: '\(p.borderStrong.css)', "
            + "clusterBkg: '\(p.background.css)', clusterBorder: '\(p.borderStrong.css)', edgeLabelBackground: '\(p.inset.css)', actorBkg: '\(p.secondary.css)', actorBorder: '\(p.borderStrong.css)', "
            + "actorTextColor: '\(p.foreground.css)', signalColor: '\(p.muted.css)', signalTextColor: '\(p.foreground.css)', labelBoxBkgColor: '\(p.secondary.css)', labelBoxBorderColor: '\(p.borderStrong.css)', "
            + "labelTextColor: '\(p.foreground.css)', noteBkgColor: '\(p.card.css)', noteTextColor: '\(p.foreground.css)', noteBorderColor: '\(p.borderStrong.css)', activationBkgColor: '\(p.card.css)', "
            + "sequenceNumberColor: '\(p.background.css)', fontSize: '13px' }"
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src https://cdn.jsdelivr.net 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; font-src data:">
        <style>html,body{margin:0;background:transparent;overflow:hidden}body{padding:14px;font:13px -apple-system,system-ui,sans-serif;color:\(p.foreground.css)}
        #d{display:flex;justify-content:center}#d svg{max-width:100%;height:auto}</style></head>
        <body><pre id="src" hidden>\(esc)</pre><div id="d"></div>
        <script>
        function tell(m){ window.webkit.messageHandlers.mm.postMessage(m); }
        window.addEventListener('error', function(){ tell({error: 'Mermaid could not be loaded. Check the network.'}); }, true);
        </script>
        <script src="\(script)"></script>
        <script>
        (async function(){
          if (!window.mermaid) { tell({error: 'Mermaid could not be loaded. Check the network.'}); return; }
          try {
            mermaid.initialize({ startOnLoad: false, securityLevel: 'strict', theme: 'base', fontFamily: '-apple-system, system-ui, sans-serif',
              themeVariables: \(vars) });
            var out = await mermaid.render('g', document.getElementById('src').textContent);
            document.getElementById('d').innerHTML = out.svg;
            requestAnimationFrame(function(){ tell({height: Math.ceil(document.body.scrollHeight)}); });
          } catch (e) { tell({error: String(e && e.message || e).split('\\n')[0]}); }
        })();
        </script></body></html>
        """
    }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        var parent: MermaidWeb
        var loaded = ""
        init(_ p: MermaidWeb) { parent = p }
        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let d = message.body as? [String: Any] else { return }
            if let h = d["height"] as? Double { parent.height = min(max(CGFloat(h), 60), 1400) }
            if let e = d["error"] as? String { parent.failed = e }
        }
    }
}

/// A web view that lets the page behind it scroll: a diagram inside a long description shouldn't swallow the scroll wheel.
private final class PassthroughWebView: WKWebView {
    override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }
}
