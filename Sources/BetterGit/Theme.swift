import SwiftUI
import AppKit

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

/// Neutral graphite surfaces, hairline separators, three levels of label, and one blue accent used only for
/// selection and the main action. Status colours are the macOS system ones and appear as small dots and text,
/// never as filled badges. (Mac interfaces stay neutral and tint selectively: Apple HIG, "Color".)
enum Theme {
    // surfaces
    static let bg = Color(hex: 0x1E1E20)
    static let panel = Color(hex: 0x252527)
    static let raised = Color(hex: 0x323236)
    static let inset = Color(hex: 0x171719)
    // separators are translucent white so they sit on any surface
    static let line = Color.white.opacity(0.10)
    static let lineMuted = Color.white.opacity(0.055)
    // labels: primary / secondary / tertiary
    static let text = Color(hex: 0xF2F2F4)
    static let dim = Color(hex: 0xA0A0A8)
    static let faint = Color(hex: 0x74747C)
    // accent and status (system colours)
    static let accent = Color(hex: 0x4C9AFF)
    static let accentEmphasis = Color(hex: 0x0A7AFF)
    static let good = Color(hex: 0x32D74B)
    static let goodEmphasis = Color(hex: 0x0A7AFF)       // the main action is the accent, not a second brand colour
    static let warn = Color(hex: 0xFFB340)
    static let bad = Color(hex: 0xFF6961)
    static let done = Color(hex: 0xBF8CF2)
    static let tab = Color(hex: 0xF2F2F4)                // the selected tab is marked in the text colour
    // interaction
    static let rowHover = Color.white.opacity(0.045)
    static let rowSelected = Color(hex: 0x4C9AFF, opacity: 0.17)

    /// Deterministic hue. (`hashValue` is re-seeded every launch, which made avatars change colour.)
    static func hue(_ s: String) -> Double {
        var h: UInt64 = 5381
        for u in s.unicodeScalars { h = h &* 33 &+ UInt64(u.value) }
        return Double(h % 360) / 360
    }
    static func personColor(_ s: String) -> Color { Color(hue: hue(s), saturation: 0.5, brightness: 0.66) }

    static func initials(_ s: String) -> String {
        var name = s
        if name.hasPrefix("app/") { name.removeFirst(4) }
        if name.hasSuffix("[bot]") { name.removeLast(5) }
        let parts = name.split(whereSeparator: { " -_.".contains($0) }).prefix(2)
        return parts.compactMap { $0.first.map { String($0).uppercased() } }.joined()
    }

    /// PR and issue numbers must not be locale-grouped ("3.501"); always format them as plain digits.
    static func prNumber(_ n: Int) -> String { "#" + String(n) }
}

// MARK: Status text (a dot and a word; no outline, no fill)

struct Pill: View {
    let text: String
    let color: Color
    var icon: String? = nil      // kept for call sites; the dot carries the colour
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(verbatim: text).lineLimit(1)
        }
        .font(.system(size: 12))
        .foregroundStyle(Theme.dim)
        .fixedSize()
    }
}

/// A count, as plain secondary text.
struct Counter: View {
    let n: Int
    var body: some View {
        Text(verbatim: String(n))
            .font(.system(size: 12).monospacedDigit())
            .foregroundStyle(Theme.faint)
    }
}

/// Branch name: monospaced secondary text. It only needs a tint when it is the thing you are acting on.
struct BranchRef: View {
    let name: String
    var body: some View {
        Text(verbatim: name)
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(Theme.dim)
            .lineLimit(1).truncationMode(.middle)
    }
}

/// GitHub's five-square diffstat.
struct DiffStat: View {
    let add: Int
    let del: Int
    var body: some View {
        let total = add + del
        var green = total == 0 ? 0 : Int((Double(add) / Double(total) * 5).rounded())
        var red = total == 0 ? 0 : 5 - green
        if add > 0 && green == 0 { green = 1; red = 4 }
        if del > 0 && red == 0 { red = 1; green = 4 }
        return HStack(spacing: 1.5) {
            ForEach(0..<5, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(i < green ? Theme.good : (i < green + red ? Theme.bad : Color(hex: 0x6E7681, opacity: 0.4)))
                    .frame(width: 8, height: 8)
            }
        }
    }
}

// MARK: Link (opens in the default browser)

/// Text that behaves like a hyperlink: pointing-hand cursor, accent colour and underline on hover, opens `url` on click.
/// A Button handles the click, so it fires immediately and never competes with the row's own tap gesture.
struct HoverLink: View {
    let text: String
    let url: URL?
    var font: Font = .system(size: 13)
    var color: Color = Theme.text
    @State private var hover = false

    var body: some View {
        if let url {
            Button { NSWorkspace.shared.open(url) } label: {
                Text(verbatim: text).font(font).lineLimit(1)
                    .foregroundStyle(hover ? Theme.accent : color)
                    .underline(hover)
            }
            .buttonStyle(.plain)
            .help(url.absoluteString)
            .onHover { inside in
                if inside && !hover { NSCursor.pointingHand.push() }
                if !inside && hover { NSCursor.pop() }
                hover = inside
            }
            .onDisappear { if hover { NSCursor.pop(); hover = false } }
        } else {
            Text(verbatim: text).font(font).lineLimit(1).foregroundStyle(color)
        }
    }
}

// MARK: Buttons

struct PrimerButtonStyle: ButtonStyle {
    var primary = false     // green, for the main action
    var accent = false      // blue, for confirmations
    var danger = false      // red, for destructive actions
    func makeBody(configuration: Configuration) -> some View {
        PrimerButtonBody(configuration: configuration, primary: primary, accent: accent, danger: danger)
    }
}

private struct PrimerButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let primary: Bool
    let accent: Bool
    let danger: Bool
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let pressed = configuration.isPressed
        let filled = primary || accent || danger
        let fill: Color = danger ? (pressed ? Color(hex: 0xF85149) : Color(hex: 0xDA3633)) : primary ? (pressed ? Color(hex: 0x2F8CFF) : Theme.goodEmphasis)
            : accent ? (pressed ? Color(hex: 0x388BFD) : Theme.accentEmphasis)
            : (pressed ? Color(hex: 0x3D3D42) : Theme.raised)
        configuration.label
            .font(.system(size: 13))
            .foregroundStyle(filled ? Color.white : Theme.text)
            .padding(.horizontal, 12).frame(height: 28)
            .background(fill, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.white.opacity(filled ? 0.0 : 0.10)))
            .opacity(enabled ? 1 : 0.5)
    }
}

/// GitHub's pull-request glyph (two nodes joined by a line, a third node feeding an arrow).
struct PRIcon: View {
    var color: Color = Theme.good
    var size: CGFloat = 16

    var body: some View {
        Canvas { ctx, sz in
            let k = sz.width / 16
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
            let line = StrokeStyle(lineWidth: 1.5 * k, lineCap: .round, lineJoin: .round)
            func node(_ x: CGFloat, _ y: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: (x - 2.1) * k, y: (y - 2.1) * k, width: 4.2 * k, height: 4.2 * k))
            }
            var rail = Path(); rail.move(to: pt(3.5, 5.6)); rail.addLine(to: pt(3.5, 10.4))
            var feed = Path()
            feed.move(to: pt(12.5, 10.4)); feed.addLine(to: pt(12.5, 6.5))
            feed.addQuadCurve(to: pt(10.5, 4.5), control: pt(12.5, 4.5))
            feed.addLine(to: pt(8.5, 4.5))
            var head = Path()
            head.move(to: pt(10, 2.9)); head.addLine(to: pt(8.4, 4.5)); head.addLine(to: pt(10, 6.1))
            for p in [node(3.5, 3.5), node(3.5, 12.5), node(12.5, 12.5)] { ctx.stroke(p, with: .color(color), style: line) }
            for p in [rail, feed, head] { ctx.stroke(p, with: .color(color), style: line) }
        }
        .frame(width: size, height: size)
    }
}

// MARK: Underline navigation (Primer "UnderlineNav")

struct UnderlineTabs<T: Hashable>: View {
    let items: [(value: T, title: String, count: Int?)]
    @Binding var selection: T

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                let selected = item.value == selection
                Button { selection = item.value } label: {
                    HStack(spacing: 6) {
                        Text(item.title).fontWeight(selected ? .semibold : .regular)
                            .foregroundStyle(selected ? Theme.text : Theme.dim)
                        if let n = item.count { Counter(n: n) }
                    }
                    .font(.system(size: 13))
                    .padding(.horizontal, 10).padding(.vertical, 9)
                    .overlay(alignment: .bottom) {
                        if selected { Rectangle().fill(Theme.tab).frame(height: 1.5) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

// MARK: ActionList row (hover + selected indicator)

struct ActionRowStyle: ViewModifier {
    var selected = false
    var radius: CGFloat = 7
    @State private var hover = false

    func body(content: Content) -> some View {
        content
            .background(selected ? Theme.rowSelected : (hover ? Theme.rowHover : .clear),
                        in: RoundedRectangle(cornerRadius: radius))
            .onHover { hover = $0 }
    }
}

extension View {
    func actionRow(selected: Bool = false, radius: CGFloat = 7) -> some View {
        modifier(ActionRowStyle(selected: selected, radius: radius))
    }
}

/// Draggable divider between panes. `direction` is -1 for a pane on the right (dragging left grows it)
/// and +1 for a pane on the left. Double-click resets to `reset`.
struct ResizeHandle: View {
    @Binding var width: Double
    let range: ClosedRange<Double>
    var direction: Double = -1
    var reset: Double = 400
    @State private var start: Double?

    var body: some View {
        Rectangle().fill(Theme.line).frame(width: 1)
            .overlay {
                Color.clear.frame(width: 9).contentShape(Rectangle())
                    .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                    .onTapGesture(count: 2) { width = reset }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { v in
                                if start == nil { start = width }
                                width = min(max((start ?? width) + direction * v.translation.width, range.lowerBound), range.upperBound)
                            }
                            .onEnded { _ in start = nil }
                    )
            }
    }
}
