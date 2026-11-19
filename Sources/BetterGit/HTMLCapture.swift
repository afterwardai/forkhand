import AppKit
import WebKit

/// Renders an HTML page in an off-screen web view and returns it as a PNG: the "auto capture" behind posting a preview.
/// It waits for Tailwind and Mermaid (loaded from CDNs by the page) to finish before it takes the picture, and captures the full height.
@MainActor
final class HTMLCapture: NSObject, WKNavigationDelegate {
    enum Failure: LocalizedError {
        case loadFailed(String), snapshotFailed, tooTall
        var errorDescription: String? {
            switch self {
            case .loadFailed(let m): "The page didn't load: \(m)"
            case .snapshotFailed: "The page couldn't be captured."
            case .tooTall: "The page is too tall to capture."
            }
        }
    }

    private var continuation: CheckedContinuation<Void, Error>?

    /// `width` is the page width in points; the image is 1.5x that, so text stays sharp without a huge file.
    static func png(html: String, width: CGFloat = 1200, maxHeight: CGFloat = 14000) async throws -> Data {
        let capture = HTMLCapture()
        return try await capture.run(html: html, width: width, maxHeight: maxHeight)
    }

    private func run(html: String, width: CGFloat, maxHeight: CGFloat) async throws -> Data {
        let config = WKWebViewConfiguration()
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: 900), configuration: config)
        web.navigationDelegate = self
        web.setValue(false, forKey: "drawsBackground")
        // A web view only paints when it is in a window, so it sits in one that is far off-screen.
        let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: width, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = web
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            continuation = c
            web.loadHTMLString(html, baseURL: nil)
        }

        // Wait for the page's scripts: Mermaid diagrams drawn, Tailwind's styles in.
        let ready = """
        (function(){
          const pending = [...document.querySelectorAll('pre.mermaid, .mermaid')].filter(e => !e.querySelector('svg')).length;
          return document.readyState === 'complete' && pending === 0;
        })()
        """
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if (try? await web.evaluateJavaScript(ready)) as? Bool == true { break }
            try? await Task.sleep(for: .milliseconds(300))
        }
        try? await Task.sleep(for: .milliseconds(900))

        // The content's own height: scrollHeight never goes below the window, which would leave empty space under short pages.
        let heightJS = "(function(){ const b = document.body; if (!b) return 0; const r = b.getBoundingClientRect(); const cs = getComputedStyle(b); return Math.ceil(r.bottom + window.scrollY + parseFloat(cs.marginBottom || 0)); })()"
        let raw = (try? await web.evaluateJavaScript(heightJS)) as? Double ?? 900
        let height = min(max(raw, 300), maxHeight)
        if raw > maxHeight + 1 { throw Failure.tooTall }
        window.setContentSize(NSSize(width: width, height: height))
        web.frame = NSRect(x: 0, y: 0, width: width, height: height)
        try? await Task.sleep(for: .milliseconds(400))

        let snap = WKSnapshotConfiguration()
        snap.rect = NSRect(x: 0, y: 0, width: width, height: height)
        snap.snapshotWidth = NSNumber(value: Double(width) * 0.75)       // the snapshot is rendered at the screen's 2x, so this gives 1.5x
        let image: NSImage = try await withCheckedThrowingContinuation { c in
            web.takeSnapshot(with: snap) { img, err in
                if let img { c.resume(returning: img) } else { c.resume(throwing: err ?? Failure.snapshotFailed) }
            }
        }
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) else { throw Failure.snapshotFailed }
        return png
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated { continuation?.resume(); continuation = nil }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated { continuation?.resume(throwing: Failure.loadFailed(error.localizedDescription)); continuation = nil }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated { continuation?.resume(throwing: Failure.loadFailed(error.localizedDescription)); continuation = nil }
    }
}
