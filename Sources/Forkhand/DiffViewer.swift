import SwiftUI
import AppKit
import ForkhandCore

// MARK: Palette (GitHub dark diff + syntax colours)

enum DiffPalette {
    static var addRow: Color { Color(Theme.palette.addRow) }
    static var addGutter: Color { Color(Theme.palette.addGutter) }
    static var addWord: Color { Color(Theme.palette.addWord) }
    static var delRow: Color { Color(Theme.palette.delRow) }
    static var delGutter: Color { Color(Theme.palette.delGutter) }
    static var delWord: Color { Color(Theme.palette.delWord) }
    static var hunk: Color { Color(Theme.palette.hunk).opacity(0.35) }
    static var gutterText: Color { Theme.faint }

    static func syntax(_ k: SyntaxKind) -> Color {
        let p = Theme.palette
        switch k {
        case .keyword: return Color(p.synKeyword)
        case .string: return Color(p.synString)
        case .number: return Color(p.synConstant)
        case .comment: return Color(p.synComment)
        case .key: return Color(p.synConstant)
        case .type: return Color(p.synVariable)
        case .function: return Color(p.synEntity)
        case .heading: return Color(p.synConstant)
        }
    }
}

enum DiffMetrics {
    static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    static let charWidth: CGFloat = ("0" as NSString).size(withAttributes: [.font: font]).width
    static let gutter: CGFloat = 46
    static let marker: CGFloat = 20
    static let rowHeight: CGFloat = 20
    static let check: CGFloat = 26
}

// MARK: Rendered document (built off the main thread, once per file)

struct DiffRow: Identifiable, Sendable {
    enum Kind: Sendable { case hunk, add, delete, context, note }
    let id: Int
    let kind: Kind
    let old: String
    let new: String
    let marker: String
    let text: AttributedString
    var context: String = ""          // hunk rows: the enclosing function
    var hunk = 0
    var key: LineKey? = nil           // changed lines: which one, for choosing it
}

/// Lets the viewer show a checkbox beside each changed line and each hunk. The closures read app state, so rows redraw when the choice changes.
struct DiffSelector {
    let lineOn: (LineKey) -> Bool
    let toggleLine: (LineKey) -> Void
    let hunkState: (Int) -> AppState.Inclusion
    let toggleHunk: (Int) -> Void
}

struct DiffDocument: Sendable {
    var rows: [DiffRow] = []
    var maxChars = 0
    var truncated = 0

    /// Height of every row stacked, for views that should fit a short diff instead of filling a fixed box.
    var contentHeight: CGFloat {
        rows.reduce(0) { $0 + ($1.kind == .hunk ? 28 : DiffMetrics.rowHeight) } + (truncated > 0 ? 44 : 0)
    }

    static func build(_ file: FileDiff, maxLines: Int = 6000) -> DiffDocument {
        let lang = SyntaxHighlighter.language(forPath: file.path)
        var doc = DiffDocument()
        var shown = 0, id = 0
        for (hunkIndex, hunk) in file.hunks.enumerated() {
            // Tabs are expanded before diffing so highlight offsets match what is drawn.
            let lines = hunk.lines.map { DiffLine(kind: $0.kind, oldNumber: $0.oldNumber, newNumber: $0.newNumber,
                                                  text: $0.text.replacingOccurrences(of: "\t", with: "    ")) }
            doc.rows.append(DiffRow(id: id, kind: .hunk, old: "", new: "", marker: "",
                                    text: AttributedString(hunkRange(hunk.header)), context: hunk.context, hunk: hunkIndex)); id += 1
            let words = IntralineDiff.annotate(lines)
            for (i, l) in lines.enumerated() {
                guard shown < maxLines else { doc.truncated += 1; continue }
                shown += 1
                doc.maxChars = max(doc.maxChars, l.text.count)
                let kind: DiffRow.Kind = l.kind == .add ? .add : l.kind == .delete ? .delete : l.kind == .noNewline ? .note : .context
                doc.rows.append(DiffRow(
                    id: id, kind: kind,
                    old: l.oldNumber.map(String.init) ?? "", new: l.newNumber.map(String.init) ?? "",
                    marker: l.kind == .add ? "+" : l.kind == .delete ? "−" : "",
                    text: l.kind == .noNewline ? AttributedString(l.text)
                                                : render(l.text, lang: lang, changed: words[i], kind: l.kind),
                    hunk: hunkIndex, key: (l.kind == .add || l.kind == .delete) ? LineKey(hunk: hunkIndex, line: i) : nil))
                id += 1
            }
        }
        return doc
    }

    /// "@@ -189,7 +189,6 @@ mod tests {" → "-189,7 +189,6"
    static func hunkRange(_ header: String) -> String {
        let parts = header.split(separator: " ")
        guard parts.count >= 3 else { return header }
        return "\(parts[1]) \(parts[2])"
    }

    static func render(_ text: String, lang: SyntaxLanguage, changed: [Range<Int>], kind: DiffLine.Kind) -> AttributedString {
        var a = AttributedString(text.isEmpty ? " " : text)
        let n = a.characters.count
        func paint(_ r: Range<Int>, fg: Color? = nil, bg: Color? = nil) {
            let lo = min(r.lowerBound, n), hi = min(r.upperBound, n)
            guard lo < hi else { return }
            let s = a.index(a.startIndex, offsetByCharacters: lo), e = a.index(a.startIndex, offsetByCharacters: hi)
            if let fg { a[s..<e].foregroundColor = fg }
            if let bg { a[s..<e].backgroundColor = bg }
        }
        if n <= 600 {                                   // very long (minified) lines stay plain: cheap and readable
            for t in SyntaxHighlighter.tokenize(text, lang) { paint(t.range, fg: DiffPalette.syntax(t.kind)) }
            for r in changed { paint(r, bg: kind == .add ? DiffPalette.addWord : DiffPalette.delWord) }
        }
        return a
    }
}

// MARK: Viewer

struct StatusBadge: View {
    let status: FileDiff.Status
    var body: some View {
        let (letter, color): (String, Color) = switch status {
        case .added: ("A", Theme.good)
        case .deleted: ("D", Theme.bad)
        case .renamed: ("R", Theme.accent)
        case .modified: ("M", Theme.warn)
        }
        Text(letter).font(.scaled(size: 10, weight: .bold, design: .monospaced))
            .foregroundStyle(color).frame(width: 18, height: 18)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(color.opacity(0.45)))
    }
}

/// One file's changes, drawn like a code editor: line-number gutters, hunk headers, syntax colours,
/// word-level highlights, and horizontal scrolling (or wrapping, if you prefer).
struct DiffViewer: View {
    let file: FileDiff
    /// When set, the viewer is only as tall as its content, up to this height (used where it sits inside a scrolling page).
    var fitUpTo: CGFloat? = nil
    /// When set, each changed line and hunk gets a checkbox.
    var selector: DiffSelector? = nil
    /// Comments already on this file from the pull request on GitHub, shown under their lines.
    var remote: [InlineComment] = []
    @AppStorage("diffWrap") private var wrap = false
    @State private var built: DiffDocument?
    /// The row whose comment box is open.
    @State private var composing: Int?

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.line).frame(height: 1)
            content
        }
        .frame(height: fitHeight)
        .background(Theme.bg)
        .task(id: "\(file.id)|\(file.text.utf8.count)") {
            guard !Snapshot.active else { return }
            built = nil
            let f = file
            built = await Task.detached(priority: .userInitiated) { DiffDocument.build(f) }.value
        }
    }

    private var doc: DiffDocument? { Snapshot.active ? DiffDocument.build(file) : built }

    /// 38pt header + 1pt rule + the rows, capped; nil means "fill whatever space the parent gives".
    private var fitHeight: CGFloat? {
        guard let cap = fitUpTo else { return nil }
        guard let doc else { return min(cap, 140) }
        let rows = doc.rows.isEmpty ? 120 : doc.contentHeight + 14      // + room for the horizontal scroll bar
        return min(cap, 39 + max(rows, 80))
    }

    // MARK: header

    private var header: some View {
        HStack(spacing: 8) {
            StatusBadge(status: file.status)
            (Text(verbatim: file.directory.isEmpty ? "" : file.directory + "/").foregroundStyle(Theme.dim)
             + Text(verbatim: file.name).foregroundStyle(Theme.text).fontWeight(.semibold))
                .font(.scaled(size: 13)).lineLimit(1).truncationMode(.head)
            Spacer(minLength: 8)
            Text(verbatim: "+\(file.additions)").foregroundStyle(Theme.good)
            Text(verbatim: "−\(file.deletions)").foregroundStyle(Theme.bad)
            iconButton(wrap ? "text.alignleft" : "arrow.left.and.right", help: wrap ? "Stop wrapping long lines" : "Wrap long lines") { wrap.toggle() }
            iconButton("doc.on.doc", help: "Copy file path") {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(file.path, forType: .string)
            }
        }
        .font(.scaled(size: 12).monospacedDigit())
        .padding(.horizontal, 12).frame(height: 34)
        .background(Theme.panel)
    }

    private func iconButton(_ icon: String, help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.scaled(size: 12)).foregroundStyle(Theme.dim).frame(width: 24, height: 24).accessibilityLabel(help)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(help)
    }

    // MARK: content

    @ViewBuilder private var content: some View {
        if file.isBinary {
            note("Binary file", "This file can't be shown as text.", icon: "doc.zipper")
        } else if let doc {
            if doc.rows.isEmpty { note("No textual changes", "The file was created empty, or only its mode changed.", icon: "doc") }
            else { GeometryReader { geo in viewport(doc, width: geo.size.width) } }
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func note(_ title: String, _ detail: String, icon: String) -> some View {
        ContentUnavailableView(title, systemImage: icon, description: Text(detail)).frame(maxHeight: .infinity)
    }

    private func viewport(_ doc: DiffDocument, width: CGFloat) -> some View {
        let codeW = CGFloat(doc.maxChars) * DiffMetrics.charWidth + 40
        let rowW = max(width, DiffMetrics.gutter * 2 + DiffMetrics.marker + codeW + (selector == nil ? 0 : DiffMetrics.check))
        let lead = selector == nil ? 0 : DiffMetrics.check
        let rows = ForEach(doc.rows) { r in
            VStack(alignment: .leading, spacing: 0) {
                DiffRowView(row: r, wrap: wrap, minWidth: wrap ? width : rowW, selector: selector,
                            comment: Self.anchor(r) == nil ? nil : { composing = composing == r.id ? nil : r.id }, path: file.path)
                if let a = Self.anchor(r) {
                    LineNotesBlock(path: file.path, side: a.side, line: a.line,
                                   remote: a.side == "R" ? remote.filter { $0.path == file.path && $0.line == a.line } : [],
                                   composing: composing == r.id, lead: lead + DiffMetrics.gutter * 2, close: { composing = nil })
                }
            }
        }
        return Group {
            if Snapshot.active {
                VStack(alignment: .leading, spacing: 0) { rows; footer(doc) }.frame(maxHeight: .infinity, alignment: .top).clipped()
            } else if wrap {
                ScrollView(.vertical) { LazyVStack(alignment: .leading, spacing: 0) { rows; footer(doc) } }
                    .defaultScrollAnchor(.topLeading)
            } else {
                // A two-axis ScrollView centres content that is smaller than the viewport, which left a blank band
                // above short diffs. Anchor to the top-left, and align the content frame the same way.
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 0) { rows; footer(doc) }
                        .frame(minWidth: rowW, alignment: .topLeading)
                }
                .defaultScrollAnchor(.topLeading)
            }
        }
    }

    /// Which line of the file a row is, for attaching a comment to it. Hunk headers and "no newline" notes have none.
    static func anchor(_ r: DiffRow) -> (side: String, line: Int)? {
        switch r.kind {
        case .delete: return Int(r.old).map { ("L", $0) }
        case .add, .context: return Int(r.new).map { ("R", $0) }
        default: return nil
        }
    }

    @ViewBuilder private func footer(_ doc: DiffDocument) -> some View {
        if doc.truncated > 0 {
            Text(verbatim: "\(doc.truncated) more changed lines not shown. Open the file in your editor to see everything.")
                .font(.scaled(size: 12)).foregroundStyle(Theme.dim).padding(10)
        }
    }
}

private struct DiffRowView: View {
    let row: DiffRow
    let wrap: Bool
    let minWidth: CGFloat
    var selector: DiffSelector? = nil
    /// Opens the comment box for this line; nil for rows that are not a line of the file.
    var comment: (() -> Void)? = nil
    var path = ""
    @State private var hover = false
    private var lead: CGFloat { selector == nil ? 0 : DiffMetrics.check }

    var body: some View {
        switch row.kind {
        case .hunk:
            HStack(spacing: 10) {
                if let sel = selector { LineCheck(state: sel.hunkState(row.hunk)) { sel.toggleHunk(row.hunk) }.frame(width: DiffMetrics.check - 10) }
                Text(verbatim: String(row.text.characters)).foregroundStyle(Theme.accent)
                if !row.context.isEmpty { Text(verbatim: row.context).foregroundStyle(Theme.dim).lineLimit(1) }
                Spacer(minLength: 0)
            }
            .font(.scaled(size: 12, design: .monospaced))
            .padding(.leading, selector == nil ? DiffMetrics.gutter * 2 + 8 : 8).frame(minWidth: minWidth, minHeight: 25, alignment: .leading)
            .background(DiffPalette.hunk)
        case .note:
            Text(verbatim: String(row.text.characters)).font(.scaled(size: 11, design: .monospaced).italic())
                .foregroundStyle(Theme.faint)
                .padding(.leading, DiffMetrics.gutter * 2 + DiffMetrics.marker + 4 + lead)
                .frame(minWidth: minWidth, minHeight: DiffMetrics.rowHeight, alignment: .leading)
        default:
            let add = row.kind == .add, del = row.kind == .delete
            let tint: Color = add ? DiffPalette.addGutter : del ? DiffPalette.delGutter : .clear
            HStack(alignment: .top, spacing: 0) {
                if let sel = selector {
                    Group { if let k = row.key { LineCheck(state: sel.lineOn(k) ? .all : .none) { sel.toggleLine(k) } } else { Color.clear } }
                        .frame(width: DiffMetrics.check, height: DiffMetrics.rowHeight)
                }
                gutter(row.old, changed: add || del)
                gutter(row.new, changed: add || del)
                Text(verbatim: row.marker).foregroundStyle(add ? Theme.good : Theme.bad)
                    .frame(width: DiffMetrics.marker, height: DiffMetrics.rowHeight)
                if wrap {
                    Text(row.text).foregroundStyle(Theme.text).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 2).padding(.trailing, 12)
                } else {
                    Text(row.text).foregroundStyle(Theme.text).fixedSize(horizontal: true, vertical: false)
                        .frame(height: DiffMetrics.rowHeight)
                    Spacer(minLength: 24)
                }
            }
            .font(.scaled(size: 12, design: .monospaced))
            .frame(minWidth: minWidth, minHeight: DiffMetrics.rowHeight, alignment: .leading)
            // Gutter tint is a background so it follows the row's height (wrapped rows grow) without forcing it.
            .background(alignment: .leading) {
                HStack(spacing: 0) {
                    Color.clear.frame(width: lead)
                    Rectangle().fill(tint).frame(width: DiffMetrics.gutter)
                    Rectangle().fill(tint).frame(width: DiffMetrics.gutter)
                }
            }
            .background(add ? DiffPalette.addRow : del ? DiffPalette.delRow : .clear)
            .overlay { if hover { Rectangle().fill(Color.white.opacity(0.04)).allowsHitTesting(false) } }
            .overlay(alignment: .leading) {
                if hover, let comment {
                    Button(action: comment) {
                        Image(systemName: "plus").font(.scaled(size: 10, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 18, height: 18).background(Theme.primary, in: RoundedRectangle(cornerRadius: 4)).accessibilityHidden(true)
                    }
                    .buttonStyle(.plain).padding(.leading, lead + DiffMetrics.gutter * 2 - 20).help("Comment on this line").accessibilityLabel("Comment on this line")
                }
            }
            .onHover { hover = $0 }
            .contextMenu {
                if let comment { Button("Comment on this line", action: comment) }
                Button("Copy line") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(String(row.text.characters), forType: .string) }
                Button("Copy path and line") {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString("\(path):\(row.new.isEmpty ? row.old : row.new)", forType: .string)
                }
            }
        }
    }

    private func gutter(_ n: String, changed: Bool) -> some View {
        Text(verbatim: n).foregroundStyle(changed ? Theme.text.opacity(0.75) : DiffPalette.gutterText)
            .monospacedDigit().padding(.trailing, 8)
            .frame(width: DiffMetrics.gutter, height: DiffMetrics.rowHeight, alignment: .trailing)
    }
}


/// A small checkbox for the diff: empty, filled with a tick, or a dash when only some of a hunk is chosen.
struct LineCheck: View {
    let state: AppState.Inclusion
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 3.5).fill(state == .none ? Color.clear : Theme.primary)
                RoundedRectangle(cornerRadius: 3.5).strokeBorder(state == .none ? Theme.input : Theme.primary, lineWidth: 1)
                if state == .all { Image(systemName: "checkmark").font(.scaled(size: 8, weight: .bold)).foregroundStyle(.white).accessibilityHidden(true) }
                if state == .some { Image(systemName: "minus").font(.scaled(size: 8, weight: .bold)).foregroundStyle(.white).accessibilityHidden(true) }
            }
            .frame(width: 14, height: 14).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
        }.buttonStyle(.plain).help(state == .none ? "Include this in the commit" : "Leave this out of the commit").accessibilityLabel("Include this in the commit").accessibilityValue(state == .all ? "Included" : state == .some ? "Partly included" : "Not included")
    }
}
