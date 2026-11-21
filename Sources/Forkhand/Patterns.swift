import SwiftUI
import ForkhandCore

// Patterns from the traces-style reference: an identity column beside a page of chart, filters and a roomy table. Documented in
// design-system/components/Patterns/README.md; tokens in design-system/tokens.json (radius-pill, radius-panel, series-*).

extension Theme {
    /// Categorical colours for charts that split a total by who or what did it. Ordered; pick by index, wrap after eleven.
    static let series: [Color] = [0xA855F7, 0xFF7A3D, 0x7C83FF, 0xB07CFF, 0x22C3EE, 0x3DD68C, 0xF5606A, 0xFF5A36, 0x4C8DFF, 0x5B9DFF, 0x8C8C97].map { Color(hex: $0) }
    static func series(_ i: Int) -> Color { series[((i % series.count) + series.count) % series.count] }

    /// A person's avatar fill: their colour shading toward a neighbouring hue, top-left to bottom-right.
    static func personGradient(_ s: String) -> [Color] {
        let h = hue(s)
        return [Color(hue: h, saturation: 0.55, brightness: 0.78), Color(hue: (h + 0.09).truncatingRemainder(dividingBy: 1), saturation: 0.65, brightness: 0.52)]
    }

    enum Space {
        /// A page's side padding, and the gap between its panels.
        static let page: CGFloat = 20, gap: CGFloat = 16
        /// Table rows: compact for dense lists, roomy for a list people read as a feed.
        static let rowCompact: CGFloat = 40, rowRoomy: CGFloat = 54
    }
    static let radiusPanel: CGFloat = Radius.base * 1.6      // 16: panels that hold a chart or a table
}

// MARK: Headline and legend

/// A sentence whose numbers stand out: `**362,269** messages across **9,148** traces`. Bold parts are foreground, the rest muted.
struct StatLine: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        let parts = text.components(separatedBy: "**")
        parts.enumerated().reduce(Text("")) { acc, p in
            acc + Text(verbatim: p.element).foregroundStyle(p.offset % 2 == 1 ? Theme.foreground : Theme.mutedForeground).fontWeight(p.offset % 2 == 1 ? .medium : .regular)
        }
        .font(.scaled(size: 14.5)).lineLimit(1)
    }
}

/// A row of dot-and-name keys for a chart.
struct ChartLegend: View {
    let items: [(name: String, color: Color)]
    var body: some View {
        FlowLayout(spacing: 16) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, it in
                HStack(spacing: 6) {
                    Circle().fill(it.color).frame(width: 7, height: 7).accessibilityHidden(true)
                    Text(verbatim: it.name).font(.scaled(size: 12.5)).foregroundStyle(Theme.mutedForeground)
                }
            }
        }
    }
}

/// One column per period, stacked by category. Bars sit 2pt apart with a 1.5pt corner on the top segment; a hairline and a small label
/// mark chosen periods (a month start, a release).
struct StackedBars: View {
    /// `values[period][category]`.
    let values: [[Double]]
    var colors: [Color] = Theme.series
    var markers: [(index: Int, label: String)] = []
    var height: CGFloat = 130

    var body: some View {
        Canvas { ctx, size in
            let n = max(values.count, 1)
            let gap: CGFloat = 2, labelBand: CGFloat = 16
            let w = max((size.width - gap * CGFloat(n - 1)) / CGFloat(n), 1)
            let top = values.map { $0.reduce(0, +) }.max() ?? 1
            let plot = size.height - labelBand
            for (i, row) in values.enumerated() {
                let x = CGFloat(i) * (w + gap)
                var y = size.height
                let segs = row.enumerated().filter { $0.element > 0 }
                for (k, s) in segs.enumerated() {
                    let h = CGFloat(s.element / max(top, 1)) * plot
                    let r = CGRect(x: x, y: y - h, width: w, height: max(h, 0.5))
                    let isTop = k == segs.count - 1
                    let path = isTop ? Path(roundedRect: r, cornerRadii: .init(topLeading: 1.5, bottomLeading: 0, bottomTrailing: 0, topTrailing: 1.5)) : Path(r)
                    ctx.fill(path, with: .color(colors[s.offset % colors.count]))
                    y -= h
                }
            }
            for m in markers where m.index < n {
                let x = CGFloat(m.index) * (w + gap)
                ctx.fill(Path(CGRect(x: x, y: 14, width: 1, height: size.height - 14)), with: .color(Theme.borderStrong))
                ctx.draw(Text(verbatim: m.label).font(.scaled(size: 11.5)).foregroundStyle(Theme.mutedForeground), at: CGPoint(x: x + 6, y: 6), anchor: .leading)
            }
        }
        .frame(height: height)
    }
}

// MARK: Pills

/// Who can open something. Public is tinted blue; direct and private are outlines. Always a capsule with its glyph.
struct VisibilityPill: View {
    enum Kind { case `public`, direct, `private`
        var title: String { switch self { case .public: "Public"; case .direct: "Direct"; case .private: "Private" } }
        var icon: String { switch self { case .public: "globe"; case .direct: "link"; case .private: "lock" } }
        var tone: Chip.Tone { self == .public ? .accent : .outline }
    }
    let kind: Kind
    var body: some View { Chip(text: kind.title, tone: kind.tone, icon: kind.icon, capsule: true) }
}

// MARK: Filters and tables

/// A bordered dropdown for narrowing a list: its current choice, then a chevron.
struct FilterMenu<T: Hashable>: View {
    let options: [(value: T, title: String)]
    @Binding var selection: T
    var body: some View {
        Menu {
            ForEach(Array(options.enumerated()), id: \.offset) { _, o in
                Button { selection = o.value } label: { if o.value == selection { Label(o.title, systemImage: "checkmark") } else { Text(o.title) } }
            }
        } label: {
            HStack(spacing: 8) {
                Text(verbatim: options.first { $0.value == selection }?.title ?? "").font(.scaled(size: 13.5, weight: .medium)).foregroundStyle(Theme.foreground)
                Image(systemName: "chevron.down").font(.scaled(size: 9, weight: .semibold)).foregroundStyle(Theme.mutedForeground).accessibilityHidden(true)
            }
            .padding(.horizontal, 12).frame(height: Theme.Control.lg)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.border))
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }
}

/// A column title that sorts. Sentence case, muted; the sorted column is foreground with a small filled caret.
struct SortHeader: View {
    let title: String
    var sorted: Bool = false
    var ascending: Bool = false
    var action: () -> Void = {}
    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(verbatim: title).font(.scaled(size: 13.5, weight: .regular))
                Image(systemName: ascending && sorted ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill").font(.scaled(size: 6.5)).accessibilityLabel(ascending ? "Sorted ascending" : "Sorted descending").accessibilityHidden(!sorted)
                    .opacity(sorted ? 1 : 0.7)
            }
            .foregroundStyle(sorted ? Theme.foreground : Theme.mutedForeground).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

/// The row that names a group of table rows: "Today", "Yesterday". Muted text on the page background, no fill.
struct GroupRow: View {
    let title: String
    var body: some View {
        Text(verbatim: title).font(.scaled(size: 13.5)).foregroundStyle(Theme.mutedForeground)
            .padding(.horizontal, Theme.Space.page).frame(height: 44, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { Rectangle().fill(Theme.borderMuted).frame(height: 1) }
    }
}

// MARK: Navigation and identity

/// Page-level tabs with a glyph: 2pt foreground underline on the active one, a hairline under the bar.
struct IconTabs<T: Hashable>: View {
    let items: [(value: T, title: String, icon: String)]
    @Binding var selection: T
    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, it in
                let on = it.value == selection
                Button { selection = it.value } label: {
                    HStack(spacing: 8) {
                        Image(systemName: it.icon).font(.scaled(size: 13)).accessibilityHidden(true)
                        Text(verbatim: it.title).font(.scaled(size: 15, weight: .medium))
                    }
                    .foregroundStyle(on ? Theme.foreground : Theme.mutedForeground)
                    .padding(.horizontal, 12).frame(height: 40)
                    .overlay(alignment: .bottom) { if on { Rectangle().fill(Theme.foreground).frame(height: 2) } }
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8).overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }
}

/// Who or what a page is about: a large bordered tile, a big name, a quiet handle line and a short description.
struct IdentityHeader<Tile: View>: View {
    let name: String
    var handle: String? = nil
    var kind: String? = nil
    var kindIcon: String = "building.2"
    var blurb: String? = nil
    @ViewBuilder var tile: Tile
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            tile.frame(width: 96, height: 96).background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.xl).strokeBorder(Theme.border))
            Text(verbatim: name).font(.scaled(size: 36, weight: .medium)).tracking(-0.8).lineLimit(2).padding(.top, 6)
            if handle != nil || kind != nil {
                HStack(spacing: 8) {
                    if let handle { Text(verbatim: handle) }
                    if let kind { Text("·"); Image(systemName: kindIcon).font(.scaled(size: 12)).accessibilityHidden(true); Text(verbatim: kind) }
                }.font(.scaled(size: 14.5)).foregroundStyle(Theme.mutedForeground)
            }
            if let blurb { Text(verbatim: blurb).font(.scaled(size: 14.5)).foregroundStyle(Theme.mutedForeground).lineSpacing(4).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

// MARK: Surfaces

extension View {
    /// A rounded, bordered surface for a chart or table: `card` fill, hairline border, 16pt corners.
    func panel(padding: CGFloat = 0) -> some View {
        self.padding(padding).background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radiusPanel))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusPanel).strokeBorder(Theme.border))
            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusPanel))
    }

    /// Lets a long list fade into the background at its bottom edge instead of stopping at a hard line.
    func fadeBottom(_ length: CGFloat = 70) -> some View {
        mask(VStack(spacing: 0) { Rectangle(); LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: length) })
    }

    /// A faint grid of dots behind a page, for depth without colour.
    func dotGrid(spacing: CGFloat = 14) -> some View {
        background(Canvas { ctx, size in
            var y: CGFloat = 4
            while y < size.height { var x: CGFloat = 4
                while x < size.width { ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.2, height: 1.2)), with: .color(.white.opacity(0.07))); x += spacing }
                y += spacing }
        }.allowsHitTesting(false))
    }
}
