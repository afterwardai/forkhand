import SwiftUI
import AppKit
import ForkhandCore

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
    init(_ c: RGBA) { self.init(hex: c.hex, opacity: c.alpha) }
}

/// The app's colours, from one of GitHub's themes (`AppTheme`, generated in ForkhandCore/Palette.swift). Blue is selection and links, the
/// theme's primary button colour is the button to press, orange is only ever an agent (`agent`), and each stream of work has a lane colour.
enum Theme {
    /// The colours in use. Set once at launch from the saved theme, and again when the theme is changed in Settings; every colour below
    /// reads from it, so a change reaches the whole app on the next redraw.
    nonisolated(unsafe) static var palette: Palette = current.palette
    nonisolated(unsafe) static var current: AppTheme = AppTheme(rawValue: UserDefaults.standard.string(forKey: "appTheme") ?? "") ?? .standard {
        didSet { palette = current.palette }
    }

    // surfaces: window, panel, raised, selected
    static var background: Color { Color(palette.background) }
    static var card: Color { Color(palette.card) }
    static var popover: Color { Color(palette.popover) }
    static var secondary: Color { Color(palette.secondary) }
    static var secondaryHover: Color { Color(palette.secondaryHover) }
    static var muted: Color { Color(palette.secondary) }
    static var accentFill: Color { Color(palette.hover) }            // hover and selected rows
    static var inset: Color { Color(palette.inset) }                 // wells: editors and code
    static var sidebar: Color { Color(palette.sidebar) }
    /// The window itself, behind the panels. A panel (`background`) floats on it, an island with a gap around it.
    static var canvas: Color { Color(palette.sidebar) }
    // text
    static var foreground: Color { Color(palette.foreground) }
    static var mutedForeground: Color { Color(palette.muted) }
    static var faint: Color { Color(palette.faint) }
    // lines
    static var border: Color { Color(palette.border) }
    static var borderMuted: Color { Color(palette.borderMuted) }
    static var borderStrong: Color { Color(palette.borderStrong) }
    static var input: Color { Color(palette.border) }
    static var ring: Color { Color(palette.accentEmphasis).opacity(0.5) }
    // roles
    static var primary: Color { Color(palette.accentEmphasis) }
    static var primaryForeground: Color { Color(palette.onEmphasis) }
    static var info: Color { Color(palette.accent) }
    static var agent: Color { Color(palette.agent) }
    static var agentForeground: Color { Color(palette.onEmphasis) }
    static var destructive: Color { Color(palette.dangerEmphasis) }
    // the button you are meant to press
    static var cta: Color { Color(palette.cta) }
    static var ctaHover: Color { Color(palette.ctaHover) }
    static var ctaPressed: Color { Color(palette.ctaPressed) }
    static var ctaText: Color { Color(palette.ctaText) }
    // status
    static var success: Color { Color(palette.success) }
    static var warning: Color { Color(palette.warning) }
    static var danger: Color { Color(palette.danger) }
    static var done: Color { Color(palette.done) }
    /// One hue per stream of work. The same key (a stack's root, a worktree, a lane's name) always gets the same hue.
    static var lanes: [Color] { palette.lanes.map { Color($0) } }
    static func lane(_ key: String) -> Color { lanes[Int(hue(key) * 360) % lanes.count] }
    static func lane(_ n: Int) -> Color { lanes[abs(n) % lanes.count] }
    /// Ordinary data in a chart: a run, a day, a share. Gray, so the colours left (orange for live, red for failed) mean something.
    static var bar: Color { Color(palette.muted).opacity(0.55) }

    // Names used across the app before the tokens were renamed. They point at the new tokens so nothing changes meaning.
    static var bg: Color { background }
    static var panel: Color { card }
    static var raised: Color { secondary }
    static var line: Color { border }
    static var lineMuted: Color { borderMuted }
    static var lineStrong: Color { borderStrong }
    static var text: Color { foreground }
    static var dim: Color { mutedForeground }
    static var accent: Color { info }
    static var accentEmphasis: Color { primary }
    static var goodEmphasis: Color { primary }
    static var good: Color { success }
    static var warn: Color { warning }
    static var bad: Color { danger }
    static var tab: Color { foreground }
    static var rowHover: Color { accentFill.opacity(0.7) }
    static var rowSelected: Color { accentFill }
    static var focus: Color { ring }

    /// 6 for a chip, 7 for a control or a row, 10 for a card, 12 for an island (a panel on the canvas) or a sheet.
    enum Radius {
        // Nearly square, like the design system: 3 for controls and tags, 4 for cards and rows, 6 for windows and sheets.
        static let base: CGFloat = 6
        static let sm: CGFloat = 3, md: CGFloat = 4, lg: CGFloat = 4, xl: CGFloat = 6, xxl: CGFloat = 6
        static let control = md, row = md, chip = sm, card = lg, island = xxl
    }
    /// Control heights, and the gap between islands.
    enum Control { static let xs: CGFloat = 22, sm: CGFloat = 26, md: CGFloat = 30, lg: CGFloat = 36 }
    static let islandGap: CGFloat = 8
    /// Type scale.
    /// How big all text is. 1 is the design size; the Settings page changes it, and the whole window redraws.
    static let defaultTextScale = 0.96, minTextScale = 0.8, maxTextScale = 1.5
    nonisolated(unsafe) static var textScale: Double = {
        let v = UserDefaults.standard.double(forKey: "textScale"); return v == 0 ? defaultTextScale : min(max(v, minTextScale), maxTextScale)
    }()

    /// Computed, not stored, so a change of text size reaches every one of them at once.
    enum Font {
        static var display: SwiftUI.Font { SwiftUI.Font.scaled(size: 28, weight: .semibold).monospacedDigit() }
        static var title: SwiftUI.Font { SwiftUI.Font.scaled(size: 20, weight: .semibold) }
        static var headline: SwiftUI.Font { SwiftUI.Font.scaled(size: 14, weight: .semibold) }
        static var body: SwiftUI.Font { SwiftUI.Font.scaled(size: 13) }
        static var bodyStrong: SwiftUI.Font { SwiftUI.Font.scaled(size: 13, weight: .medium) }
        static var caption: SwiftUI.Font { SwiftUI.Font.scaled(size: 12) }
        static var micro: SwiftUI.Font { SwiftUI.Font.scaled(size: 11.5, weight: .medium) }
        static var mono: SwiftUI.Font { SwiftUI.Font.scaled(size: 12, design: .monospaced) }
        static var group: SwiftUI.Font { SwiftUI.Font.scaled(size: 11, weight: .medium, design: .monospaced) }
    }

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

// MARK: Status

/// Inline status: a dot and a word.
struct Pill: View {
    let text: String
    let color: Color
    var icon: String? = nil      // kept for call sites; the dot carries the colour
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(verbatim: text).lineLimit(1)
        }
        .font(Theme.Font.caption)
        .foregroundStyle(Theme.dim)
        .fixedSize()
    }
}

/// A state in a card or table: tinted fill, a border of the same colour, small medium-weight text.
struct Chip: View {
    enum Tone { case good, warn, bad, accent, agent, neutral, outline
        var color: Color { switch self { case .good: Theme.success; case .warn: Theme.warning; case .bad: Theme.danger; case .accent: Theme.info; case .agent: Theme.agent; case .neutral: Theme.mutedForeground; case .outline: Theme.foreground } }
    }
    let text: String
    var tone: Tone = .neutral
    var dot = false
    var icon: String? = nil
    var capsule = false          // fully rounded, for status you read as a label (visibility, plan)
    private var shape: AnyShape { capsule ? AnyShape(Capsule()) : AnyShape(RoundedRectangle(cornerRadius: Theme.Radius.chip)) }
    var body: some View {
        HStack(spacing: 5) {
            if dot { Circle().fill(tone.color).frame(width: 6, height: 6).accessibilityHidden(true) }
            if let icon { Image(systemName: icon).font(.scaled(size: capsule ? 11 : 9, weight: .semibold)).accessibilityHidden(true) }
            Text(verbatim: text).lineLimit(1)
        }
        .font(capsule ? .scaled(size: 13, weight: .medium) : Theme.Font.micro)
        .foregroundStyle(dot && tone == .neutral ? Theme.mutedForeground : tone.color)
        // With a dot it is a state: a dot and a word, no box. Without one it is a tag: a soft fill, no outline.
        .padding(.horizontal, dot ? 0 : capsule ? 10 : 7).padding(.vertical, dot ? 0 : capsule ? 4 : 2.5)
        .background(dot ? Color.clear : tone == .neutral ? Theme.accentFill : tone == .outline ? Color.clear : tone.color.opacity(0.15), in: shape)
        .overlay(shape.stroke(tone == .outline && !dot ? Theme.input : capsule && tone == .neutral && !dot ? Theme.line : Color.clear, lineWidth: 1).padding(0.5))
        .fixedSize()
    }
}

/// A count: a small rounded badge next to a title.
struct Counter: View {
    let n: Int
    var body: some View {
        Text(verbatim: String(n))
            .font(.scaled(size: 11.5, weight: .medium).monospacedDigit())
            .foregroundStyle(Theme.dim)
            .padding(.horizontal, 6).frame(minWidth: 20, minHeight: 18)
            .background(Theme.accentFill, in: RoundedRectangle(cornerRadius: 4))
    }
}

/// A count on a navigation row: warning when it means "needs you", agent when it counts running work, otherwise neutral.
struct NavBadge: View {
    let n: Int
    var tone: Chip.Tone = .neutral
    var body: some View {
        let c = tone == .neutral ? Theme.mutedForeground : tone.color
        Text(verbatim: String(n)).font(.scaled(size: 11.5, weight: .medium, design: .monospaced)).foregroundStyle(c)
            .padding(.horizontal, 6).frame(minWidth: 20, minHeight: 18)
            .background(tone == .neutral ? Color.clear : c.opacity(0.15), in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
    }
}

/// The label over a group of navigation rows: small and quiet, in sentence case. Its size and colour already say it is a label.
struct GroupLabel: View {
    let text: String
    var body: some View {
        Text(verbatim: text.prefix(1).uppercased() + text.dropFirst().lowercased()).font(Theme.Font.micro).foregroundStyle(Theme.faint)
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 5).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A square bordered button that holds one symbol, for actions on a card.
struct IconButton: View {
    let symbol: String
    var help: String = ""
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.scaled(size: 11, weight: .medium)).foregroundStyle(hover ? Theme.text : Theme.dim).accessibilityLabel(help)
                .frame(width: 26, height: 26)
                .background(hover ? Theme.accentFill : Color.clear, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
        }.buttonStyle(.plain).onHover { hover = $0 }.help(help)
    }
}

/// A number with its label: the label small and dim, the number large with tabular figures, an optional note and trend line beneath.
struct KPITile<Extra: View>: View {
    let label: String
    let value: String
    var note: String? = nil
    var tone: Color = Theme.text
    var icon: String? = nil
    @ViewBuilder var extra: Extra
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).font(.scaled(size: 11)).foregroundStyle(Theme.faint).accessibilityHidden(true) }
                Text(label).font(Theme.Font.caption).foregroundStyle(Theme.dim).lineLimit(1)
            }
            Text(value).font(Theme.Font.display).tracking(-0.4).foregroundStyle(tone).lineLimit(1).minimumScaleFactor(0.6)
            if let note { Text(note).font(Theme.Font.caption).foregroundStyle(Theme.faint).lineLimit(1) }
            extra
        }
        .padding(13).frame(maxWidth: .infinity, minHeight: 101, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
    }
}
extension KPITile where Extra == EmptyView {
    init(label: String, value: String, note: String? = nil, tone: Color = Theme.text, icon: String? = nil) {
        self.init(label: label, value: value, note: note, tone: tone, icon: icon) { EmptyView() }
    }
}

/// How long ago, in the shortest honest form: "now", "5m", "3h", "2d".
enum Ago {
    static func short(_ d: Date, now: Date = .now) -> String {
        let s = Int(now.timeIntervalSince(d))
        if s < 45 { return "now" }
        if s < 3600 { return "\(max(1, s / 60))m" }
        if s < 86_400 { return "\(s / 3600)h" }
        return "\(s / 86_400)d"
    }
}

/// Measures the width a view is given, so a page can switch between a side-by-side and a stacked layout.
private struct WidthKey: PreferenceKey { static let defaultValue: CGFloat = 0; static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) } }
extension View {
    func measuredWidth(_ width: Binding<CGFloat>) -> some View {
        background(GeometryReader { g in Color.clear.preference(key: WidthKey.self, value: g.size.width) })
            .onPreferenceChange(WidthKey.self) { width.wrappedValue = $0 }
    }
}

/// Two panes side by side when there is room, stacked when there isn't. `side` is the fixed width of the second pane when side by side.
struct Adaptive<A: View, B: View>: View {
    let width: CGFloat
    var breakpoint: CGFloat = 860
    var side: CGFloat? = nil
    var spacing: CGFloat = 16
    @ViewBuilder let first: A
    @ViewBuilder let second: B
    private var wide: Bool { width == 0 || width >= breakpoint }
    var body: some View {
        if wide {
            HStack(alignment: .top, spacing: spacing) {
                first
                if let side { second.frame(width: side) } else { second }
            }
        } else {
            VStack(spacing: spacing) { first; second }
        }
    }
}

/// A thin horizontal meter, for budgets and progress.
struct ThinBar: View {
    let value: Double          // 0...1
    var tone: Color = Theme.accent
    var height: CGFloat = 4
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.raised)
                Capsule().fill(tone).frame(width: max(height, g.size.width * min(max(value, 0), 1)))
            }
        }.frame(height: height)
    }
}

/// Bars drawn as columns of dots: filled dots up to the value, faint dots above. Reads as a measurement rather than a decoration.
struct DotMatrix: View {
    let values: [Double]
    var tone: Color = Theme.accent
    var rows = 9
    var dot: CGFloat = 7
    var body: some View {
        Canvas { ctx, size in
            let peak = max(values.max() ?? 1, 0.0001)
            let n = max(values.count, 1)
            let colW = size.width / CGFloat(n), rowH = size.height / CGFloat(rows)
            let d = min(dot, colW * 0.62, rowH * 0.8)
            for (i, v) in values.enumerated() {
                let filled = v <= 0 ? 0 : max(1, Int((v / peak * Double(rows)).rounded()))
                for r in 0..<rows {
                    let on = r < filled
                    let rect = CGRect(x: CGFloat(i) * colW + (colW - d) / 2, y: size.height - CGFloat(r + 1) * rowH + (rowH - d) / 2, width: d, height: d)
                    ctx.fill(Path(roundedRect: rect, cornerRadius: d * 0.28), with: .color(on ? tone : Theme.accentFill))
                }
            }
        }
    }
}

/// Branch name: monospaced secondary text. It only needs a tint when it is the thing you are acting on.
struct BranchRef: View {
    let name: String
    var body: some View {
        Text(verbatim: name)
            .font(.scaled(size: 12, design: .monospaced))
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
                    .fill(i < green ? Theme.good : (i < green + red ? Theme.bad : Theme.faint.opacity(0.4)))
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
    var font: Font = .scaled(size: 13)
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

/// Buttons (Factory UI "Button"): seven variants, five sizes. `primary`, `accent` and `danger` are the older spellings of default and destructive.
struct PrimerButtonStyle: ButtonStyle {
    enum Variant { case secondary, `default`, outline, ghost, destructive, agent, link }
    enum Size { case xs, sm, md, lg, icon }
    var variant: Variant = .secondary
    var size: Size = .md
    init(primary: Bool = false, accent: Bool = false, danger: Bool = false, variant: Variant? = nil, size: Size = .md) {
        self.variant = variant ?? (danger ? .destructive : (primary || accent) ? .default : .secondary)
        self.size = size
    }
    func makeBody(configuration: Configuration) -> some View { FButtonBody(configuration: configuration, variant: variant, size: size) }
}

private struct FButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let variant: PrimerButtonStyle.Variant
    let size: PrimerButtonStyle.Size
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @State private var hover = false

    private var height: CGFloat { switch size { case .xs: Theme.Control.xs; case .sm: Theme.Control.sm; case .md, .icon: Theme.Control.md; case .lg: Theme.Control.lg } }
    private var radius: CGFloat { size == .xs ? Theme.Radius.sm : Theme.Radius.md }

    var body: some View {
        let pressed = configuration.isPressed
        let (fill, fg, stroke) = colors(pressed: pressed)
        configuration.label
            .font(.scaled(size: size == .xs || size == .sm ? 12 : 13, weight: variant == .link ? .regular : .medium))
            .foregroundStyle(fg)
            .padding(.horizontal, variant == .link ? 0 : size == .icon ? 0 : size == .xs ? 8 : size == .sm ? 10 : size == .lg ? 16 : 12)
            .frame(width: size == .icon ? height : nil, height: variant == .link ? nil : height)
            .background(fill, in: RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(stroke))
            .overlay(RoundedRectangle(cornerRadius: radius + 3).strokeBorder(focused ? Theme.ring : .clear, lineWidth: 3).padding(-3))
            .underline(variant == .link && hover)
            .opacity(enabled ? 1 : 0.45)
            .onHover { hover = $0 }
    }

    private func colors(pressed: Bool) -> (Color, Color, Color) {
        switch variant {
        // The button you are meant to press takes the theme's primary button colour (forkhand's lead blue; green in the GitHub themes).
        case .default: (pressed ? Theme.ctaPressed : hover ? Theme.ctaHover : Theme.cta, Theme.ctaText, Color.clear)
        // Outlined, never filled: a red slab is the loudest thing on a page, and deleting should not be.
        case .destructive: (Theme.danger.opacity(pressed ? 0.2 : hover ? 0.12 : 0), Theme.danger, Theme.danger.opacity(0.45))
        // An agent's action is tinted, not solid: orange marks whose it is without shouting over what you can press.
        case .agent: (Theme.agent.opacity(pressed ? 0.26 : hover ? 0.22 : 0.15), Theme.agent, Color.clear)
        // Outline before fill: only `.default` is filled (the one button to press); the rest are outlined or ghost.
        case .secondary: (pressed ? Theme.accentFill : hover ? Theme.accentFill.opacity(0.6) : .clear, Theme.foreground, Theme.borderStrong)
        case .outline: (pressed || hover ? Theme.accentFill : .clear, Theme.foreground, Theme.input)
        case .ghost: (pressed || hover ? Theme.accentFill : .clear, Theme.foreground, .clear)
        case .link: (.clear, Theme.info, .clear)
        }
    }
}

extension ButtonStyle where Self == PrimerButtonStyle {
    static func factory(_ variant: PrimerButtonStyle.Variant, size: PrimerButtonStyle.Size = .md) -> PrimerButtonStyle { PrimerButtonStyle(variant: variant, size: size) }
}

/// A keyboard shortcut: 11px mono in a small bordered cap.
struct Kbd: View {
    let keys: String
    var body: some View {
        Text(verbatim: keys).font(.scaled(size: 11, weight: .medium, design: .monospaced)).foregroundStyle(Theme.mutedForeground)
            .padding(.horizontal, 5).padding(.vertical, 3)
            .background(Theme.accentFill, in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
    }
}

/// Segmented tabs (shadcn Tabs default): a muted track with a raised pill under the active option.
struct SegmentedTabs<T: Hashable>: View {
    let items: [(value: T, title: String)]
    @Binding var selection: T
    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                let on = item.value == selection
                Button { selection = item.value } label: {
                    Text(item.title).font(.scaled(size: 12.5, weight: .medium)).foregroundStyle(on ? Theme.foreground : Theme.mutedForeground)
                        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 12).frame(height: 24)
                        .background(on ? Theme.accentFill : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.md - 2))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        .padding(3).background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.line))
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
                            .foregroundStyle(selected ? Theme.text : Theme.dim).lineLimit(1).fixedSize()
                        if let n = item.count { Counter(n: n) }
                    }
                    .font(.scaled(size: 13))
                    .padding(.horizontal, 10).padding(.vertical, 7)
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
    var radius: CGFloat = Theme.Radius.row
    @State private var hover = false

    func body(content: Content) -> some View {
        content
            .background(selected ? Theme.rowSelected : (hover ? Theme.rowHover : .clear),
                        in: RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(selected ? Theme.line : .clear))
            .onHover { hover = $0 }
    }
}

extension View {
    func actionRow(selected: Bool = false, radius: CGFloat = Theme.Radius.row) -> some View {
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
    /// Between two islands the handle has no line of its own: it is the gap.
    var gap: CGFloat = 0
    @State private var start: Double?

    var body: some View {
        Rectangle().fill(gap > 0 ? Color.clear : Theme.line).frame(width: gap > 0 ? gap : 1)
            .overlay {
                Color.clear.frame(width: max(9, gap)).contentShape(Rectangle())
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

extension SwiftUI.Font {
    /// A system font at the design size times the user's text size. Every fixed size in the app goes through here.
    static func scaled(size: CGFloat, weight: Weight = .regular, design: Design = .default) -> SwiftUI.Font {
        .system(size: (size * Theme.textScale * 2).rounded() / 2, weight: weight, design: design)
    }
}
