import SwiftUI
import ForkhandCore

/// The model picker: search, a short list of suggestions, then every account's models with what each costs per million tokens.
/// It is a popover with a search field, not a long menu, because one account lists hundreds of models.
struct ModelPickerPanel: View {
    let options: [ModelOption]
    @Binding var selection: AgentChoice
    let state: PickerAccounts
    let addKey: () -> Void
    let dismiss: () -> Void

    /// What the panel needs to know about the accounts, so it can say "no key" and offer to add one.
    struct PickerAccounts {
        var liquidTitle: String
        var liquidHasKey: Bool
        var openCodeHasKey: Bool
    }

    init(options: [ModelOption], selection: Binding<AgentChoice>, state: PickerAccounts, query: String = "", addKey: @escaping () -> Void, dismiss: @escaping () -> Void) {
        self.options = options; self._selection = selection; self.state = state; self.addKey = addKey; self.dismiss = dismiss
        self._query = State(initialValue: query)
    }

    private enum Row: Identifiable {
        case header(id: String, title: String, count: Int, note: String?)
        case option(ModelOption, showSource: Bool)
        var id: String {
            switch self { case .header(let id, _, _, _): "h-" + id; case .option(let o, let s): (s ? "s-" : "m-") + o.id }
        }
    }

    @State private var query: String
    @State private var filter: AgentChoice.Source?
    @State private var highlight: String?
    /// Set only when the arrow keys move the highlight, so the list scrolls to it. Hovering also moves the highlight; scrolling for that
    /// would shift the rows under the pointer, which moves the highlight again, and the list would never keep still.
    @State private var scrollTarget: String?
    /// How many models are drawn. The list is long (one account has hundreds), so it fills in as you scroll to the end.
    @State private var limit = Self.page
    private static let page = 40
    @FocusState private var searchFocused: Bool

    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty || filter != nil }

    private var rows: [Row] {
        if searching {
            let pool = filter.map { f in options.filter { $0.source == f } } ?? options
            let hits = ModelOptions.search(pool, query: query)
            guard !hits.isEmpty else { return [] }
            return [.header(id: "results", title: "Results", count: hits.count, note: nil)] + hits.map { .option($0, showSource: filter == nil) }
        }
        var out: [Row] = []
        let suggested = ModelOptions.suggested(options)
        if !suggested.isEmpty {
            out.append(.header(id: "suggested", title: "Recommended", count: suggested.count, note: "what the jobs are written for"))
            out += suggested.map { .option($0, showSource: true) }
        }
        let skip = Set(suggested.map(\.id))
        for source in [AgentChoice.Source.claude, .opencode, .liquid] {
            let mine = ModelOptions.advisedFirst(options.filter { $0.source == source && !skip.contains($0.id) })
            guard !mine.isEmpty else { continue }
            out.append(.header(id: source.rawValue, title: title(source), count: mine.count, note: note(source)))
            out += mine.map { .option($0, showSource: false) }
        }
        return out
    }

    private func title(_ s: AgentChoice.Source) -> String { s == .liquid ? state.liquidTitle : s.title }
    private func note(_ s: AgentChoice.Source) -> String? {
        switch s {
        case .liquid: state.liquidHasKey ? nil : "no key"
        case .opencode: state.openCodeHasKey ? nil : "no key"
        case .claude: "billed to your plan"
        }
    }

    /// The rows a person can pick, with the id each carries, computed once per call.
    private func optionRows() -> [(id: String, option: ModelOption)] {
        rows.compactMap { r in if case .option(let o, _) = r { (id: r.id, option: o) } else { nil } }
    }

    /// The rows up to `limit` models, and whether more follow.
    private func paged(_ all: [Row]) -> (rows: [Row], more: Bool) {
        var n = 0, out: [Row] = []
        for r in all {
            if case .option = r { if n == limit { return (out, true) }; n += 1 }
            out.append(r)
        }
        return (out, false)
    }

    var body: some View {
        let (all, more) = paged(rows)
        VStack(spacing: 0) {
            searchField
            HStack(spacing: 8) {
                SegmentedTabs(items: [(AgentChoice.Source?.none, "All"), (.some(.claude), "Claude plan"), (.some(.opencode), "OpenCode"), (.some(.liquid), "Liquid")],
                              selection: $filter)
                Spacer(minLength: 0)
            }.padding(.horizontal, 12).padding(.bottom, 8)
            columnHeader
            Rectangle().fill(Theme.line).frame(height: 1)
            ScrollViewReader { proxy in
                // ImageRenderer (snapshot mode) can't draw a scroll view, so a snapshot gets a plain stack, clipped to the list's height.
                Group {
                    if Snapshot.active { VStack(spacing: 0) { content(Array(all.prefix(9))) }.padding(.vertical, 4).frame(maxHeight: .infinity, alignment: .top).clipped() }
                    else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                content(all)
                                if more {
                                    // The end of what is drawn: reaching it draws the next page.
                                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Loading more…").font(.scaled(size: 11.5)).foregroundStyle(Theme.faint) }
                                        .frame(maxWidth: .infinity).frame(height: 36).onAppear { limit += Self.page }
                                }
                            }.padding(.vertical, 4)
                        }
                    }
                }
                .onChange(of: scrollTarget) { _, h in if let h { proxy.scrollTo(h, anchor: .center) } }
            }
            Rectangle().fill(Theme.line).frame(height: 1)
            footer
        }
        .frame(width: 580, height: 520)
        .background(Theme.popover)
        .onAppear {
            searchFocused = true
            let r = optionRows()
            let at = r.firstIndex { $0.option.choice == selection }
            highlight = (at.map { r[$0] } ?? r.first)?.id
            // Open on the chosen model, however far down it is.
            if let at { limit = max(Self.page, at + 10); DispatchQueue.main.async { scrollTarget = r[at].id } }
        }
        .onChange(of: query) { _, _ in limit = Self.page; highlight = optionRows().first?.id; scrollTarget = highlight }
        .onChange(of: filter) { _, _ in limit = Self.page; highlight = optionRows().first?.id; scrollTarget = highlight }
    }

    @ViewBuilder private func content(_ all: [Row]) -> some View {
        if all.isEmpty { empty }
        ForEach(all) { row in
            switch row {
            case .header(_, let title, let count, let note): header(title, count, note)
            case .option(let o, let showSource): optionRow(o, showSource: showSource).id(row.id)
            }
        }
    }

    // MARK: pieces

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.scaled(size: 12)).foregroundStyle(Theme.faint).accessibilityHidden(true)
            TextField("Search models, makers, “fast”, “recommended”", text: $query)
                .textFieldStyle(.plain).font(.scaled(size: 13)).focused($searchFocused)
                .onKeyPress(.downArrow) { move(1); return .handled }
                .onKeyPress(.upArrow) { move(-1); return .handled }
                .onSubmit { pickHighlighted() }
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").accessibilityLabel("Clear search") }.buttonStyle(.plain).foregroundStyle(Theme.faint)
            }
        }
        .padding(.horizontal, 10).frame(height: Theme.Control.md)
        .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(searchFocused ? Theme.accentEmphasis : Theme.borderStrong, lineWidth: searchFocused ? 1.5 : 1))
        .padding(12)
    }

    private var columnHeader: some View {
        HStack(spacing: 0) {
            Text("MODEL").frame(maxWidth: .infinity, alignment: .leading)
            Text("IN").frame(width: Self.col, alignment: .trailing)
            Text("OUT").frame(width: Self.col, alignment: .trailing)
            Text("CACHE").frame(width: Self.col, alignment: .trailing)
        }
        .font(.scaled(size: 10.5, weight: .medium)).tracking(0.8).foregroundStyle(Theme.faint)
        .padding(.leading, 66).padding(.trailing, 14).padding(.bottom, 6)
        .accessibilityHidden(true)
    }

    private func header(_ title: String, _ count: Int, _ note: String?) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.scaled(size: 12, weight: .semibold)).foregroundStyle(Theme.mutedForeground)
            Text(verbatim: String(count)).font(.scaled(size: 11.5).monospacedDigit()).foregroundStyle(Theme.faint)
            if let note { Text(note).font(.scaled(size: 11.5)).foregroundStyle(note == "no key" ? Theme.warning : Theme.faint) }
            Spacer(minLength: 0)
        }.padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 4)
    }

    private static let col: CGFloat = 64

    private func optionRow(_ o: ModelOption, showSource: Bool) -> some View {
        let on = o.choice == selection
        let hot = highlight == Row.option(o, showSource: showSource).id
        return Button { pick(o) } label: {
            HStack(spacing: 10) {
                ZStack {
                    if on { Image(systemName: "checkmark").font(.scaled(size: 11, weight: .bold)).foregroundStyle(Theme.accent).accessibilityHidden(true) }
                }.frame(width: 14)
                ModelIcon(model: o.model, size: 18).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(verbatim: o.name).font(.scaled(size: 13, weight: on ? .semibold : .medium)).foregroundStyle(Theme.foreground).lineLimit(1).truncationMode(.middle)
                        if let a = o.advice { tag(a.label, tone: a == .recommended ? Theme.accent : Theme.mutedForeground) }
                        if o.supportsTools == false { tag("no tools", tone: Theme.warning) }
                    }
                    Text(verbatim: subtitle(o, showSource: showSource)).font(.scaled(size: 11.5)).foregroundStyle(Theme.faint).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 6)
                prices(o)
            }
            .padding(.horizontal, 14).frame(height: 44)
            .background(hot ? Theme.rowSelected : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { highlight = Row.option(o, showSource: showSource).id } }
        .help(priceHelp(o))
        .accessibilityLabel(accessibilityText(o)).accessibilityAddTraits(on ? .isSelected : [])
    }

    private func subtitle(_ o: ModelOption, showSource: Bool) -> String {
        var parts: [String] = []
        if showSource { parts.append(title(o.source)) }
        if o.name != o.model { parts.append(o.model) }
        // The maker is left out when the name already says it ("Claude Sonnet" is Anthropic's).
        if let m = o.maker, !o.name.localizedCaseInsensitiveContains(m), !(m == "Anthropic" && o.name.hasPrefix("Claude")) { parts.append(m) }
        if let c = o.contextLength { parts.append(Self.tokens(c) + " context") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func prices(_ o: ModelOption) -> some View {
        if let p = o.price {
            if p.basis == .included {
                Text("in your plan").font(.scaled(size: 12)).foregroundStyle(Theme.faint)
            } else {
                let guess = p.basis == .estimated ? "≈" : ""
                HStack(spacing: 0) {
                    cell(p.input, prefix: guess)
                    cell(p.output)
                    cell(p.cacheRead, prefix: guess)
                }
            }
        } else if o.source != .claude {
            Text("price not listed").font(.scaled(size: 12)).foregroundStyle(Theme.faint)
        }
    }

    private func cell(_ v: Double?, prefix: String = "") -> some View {
        Text(verbatim: v == nil ? "—" : prefix + ModelPrice.format(v)).font(.scaled(size: 12).monospacedDigit())
            .foregroundStyle(v == nil ? Theme.faint : Theme.mutedForeground).frame(width: Self.col, alignment: .trailing)
    }

    private func tag(_ text: String, tone: Color) -> some View {
        Text(text).font(.scaled(size: 11, weight: .medium)).foregroundStyle(tone)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(tone.opacity(0.13), in: RoundedRectangle(cornerRadius: Theme.Radius.chip))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.chip).strokeBorder(tone.opacity(0.35)))
    }

    private var empty: some View {
        VStack(spacing: 4) {
            Text("No model matches “\(query)”").font(.scaled(size: 13, weight: .medium))
            Text("Try a maker (anthropic), a size (mini) or a word like fast.").font(.scaled(size: 12)).foregroundStyle(Theme.faint)
        }.frame(maxWidth: .infinity).padding(.top, 60)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text("USD per million tokens. ≈ worked out from the output price with the maker's published ratios.")
                .font(.scaled(size: 11.5)).foregroundStyle(Theme.faint).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(state.openCodeHasKey ? "OpenCode key…" : "Add OpenCode key…") { addKey() }
                .buttonStyle(PrimerButtonStyle(variant: .ghost, size: .xs))
        }.padding(.horizontal, 14).padding(.vertical, 8)
    }

    // MARK: actions

    private func pick(_ o: ModelOption) { selection = o.choice; dismiss() }

    private func pickHighlighted() {
        let r = optionRows()
        guard let o = (r.first { $0.id == highlight } ?? r.first)?.option else { return }
        pick(o)
    }

    private func move(_ d: Int) {
        let ids = optionRows().map(\.id)
        guard !ids.isEmpty else { return }
        let i = highlight.flatMap { ids.firstIndex(of: $0) } ?? (d > 0 ? -1 : ids.count)
        let to = min(max(i + d, 0), ids.count - 1)
        if to >= limit { limit = to + Self.page }
        highlight = ids[to]; scrollTarget = ids[to]
    }

    // MARK: words

    private func priceHelp(_ o: ModelOption) -> String {
        guard let p = o.price else { return o.source == .claude ? "Billed to your Claude plan" : "This account's catalog gives no price for this model" }
        if p.basis == .included { return "Billed to your Claude plan, not per token" }
        var parts = ["Input \(ModelPrice.format(p.input))", "Output \(ModelPrice.format(p.output))", "Cache hit \(ModelPrice.format(p.cacheRead))", "Cache write \(ModelPrice.format(p.cacheWrite))"]
        parts[parts.count - 1] += " per million tokens"
        var s = parts.joined(separator: " · ")
        if p.basis == .estimated { s += ". Output is the account's price; the rest follows the maker's list ratios." }
        if p.basis == .outputOnly { s += ". This account publishes only the output price." }
        if p.tiered { s += " Higher for long prompts." }
        return s
    }

    private func accessibilityText(_ o: ModelOption) -> String {
        var s = o.name + (o.advice.map { ", " + $0.label } ?? "")
        if let p = o.price, p.basis != .included { s += ", input \(ModelPrice.format(p.input)), output \(ModelPrice.format(p.output)), cache \(ModelPrice.format(p.cacheRead)) per million tokens" }
        return s
    }

    static func tokens(_ n: Int) -> String { n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1e6).replacingOccurrences(of: ".0M", with: "M") : "\(n / 1000)K" }
}
