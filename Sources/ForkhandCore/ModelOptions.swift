import Foundation

/// One row of the model picker: a model, whose account serves it, what it costs, and whether forkhand recommends it.
public struct ModelOption: Identifiable, Hashable, Sendable {
    public enum Advice: String, Sendable {
        /// The newest Sonnet: the balance of speed, quality and price the jobs are written for.
        case recommended
        /// The newest Opus and Fable: for the hardest work.
        case mostCapable
        /// The newest Haiku: quick and cheap.
        case fast
        /// An id that picks a model for you.
        case router
        public var label: String {
            switch self { case .recommended: "Recommended"; case .mostCapable: "Most capable"; case .fast: "Fast and cheap"; case .router: "Picks for you" }
        }
        /// Shown first: recommended, then the rest of the advice, then everything else.
        var rank: Int { switch self { case .recommended: 0; case .router: 1; case .mostCapable: 2; case .fast: 3 } }
    }

    public var source: AgentChoice.Source
    public var model: String
    public var name: String
    public var maker: String?
    public var contextLength: Int?
    public var price: ModelPrice?
    public var supportsTools: Bool?
    public var advice: Advice?
    public var id: String { source.rawValue + "|" + model }
    public var choice: AgentChoice { AgentChoice(source: source, model: model) }

    public init(source: AgentChoice.Source, model: String, name: String, maker: String? = nil, contextLength: Int? = nil, price: ModelPrice? = nil,
                supportsTools: Bool? = nil, advice: Advice? = nil) {
        self.source = source; self.model = model; self.name = name; self.maker = maker; self.contextLength = contextLength; self.price = price
        self.supportsTools = supportsTools; self.advice = advice
    }
}

public enum ModelOptions {
    /// Every model the person can pick, from the three accounts. A source with no models listed yet shows its one known model.
    public static func make(liquid: [ModelInfo], liquidFallback: String, zen: [ModelInfo], zenFallback: [String] = AgentChoice.openCodeFallback) -> [ModelOption] {
        var out: [ModelOption] = []
        // Claude subscription: billed to the plan, so no price.
        for m in AgentChoice.claudeModels {
            out.append(ModelOption(source: .claude, model: m.id, name: "Claude " + m.name, maker: "Anthropic", price: .included, supportsTools: true))
        }
        let zenIDs = zen.map(\.id).filter(AgentChoice.openCodeUsable)
        for id in (zenIDs.isEmpty ? zenFallback : zenIDs) {
            let info = zen.first { $0.id == id }
            out.append(ModelOption(source: .opencode, model: id, name: displayName(id, info?.name), maker: "Anthropic", contextLength: info?.contextLength,
                                   price: ModelPricing.zen(id), supportsTools: true))
        }
        let text = liquid.filter { $0.isText }
        for m in (text.isEmpty ? [ModelInfo(id: liquidFallback)] : text) {
            out.append(ModelOption(source: .liquid, model: m.id, name: displayName(m.id, m.name), maker: m.creator, contextLength: m.contextLength,
                                   price: ModelPricing.exchange(m.id, output: m.outputPrice), supportsTools: m.supportsTools, advice: m.isRouter ? .router : nil))
        }
        return advise(out)
    }

    /// `claude-sonnet-5-5` -> `Claude Sonnet 5.5`. The name is made only from an id that is exactly that shape (`claude-sonnet-5-5`,
    /// `claude-4-sonnet`, or an alias like `sonnet`): `claude-sonnet-5:thinking` and `claude-sonnet-latest` are different models and keep their ids,
    /// so two rows never share a name. A name the catalog gives is always kept.
    public static func displayName(_ id: String, _ catalogName: String?) -> String {
        if let n = catalogName, !n.isEmpty { return n }
        guard let v = ClaudeVersion(id) else { return id }
        let bare = id.lowercased().split(separator: "/").last.map(String.init) ?? id.lowercased()
        let family = v.family.rawValue, nums = v.version.map(String.init)
        let shapes = nums.isEmpty ? [family] : ["claude-" + ([family] + nums).joined(separator: "-"), "claude-" + nums.joined(separator: "-") + "-" + family]
        guard shapes.contains(bare) else { return id }
        return "Claude " + family.capitalized + (nums.isEmpty ? "" : " " + nums.joined(separator: "."))
    }

    /// Marks, in each account, the newest Sonnet as recommended, the newest Opus and Fable as the most capable, the newest Haiku as fast.
    /// Advice is only given about Claude models: they are what the jobs are written and tested for.
    static func advise(_ options: [ModelOption]) -> [ModelOption] {
        var out = options
        for source in AgentChoice.Source.allCases {
            for family in ClaudeVersion.Family.allCases {
                let mine = out.indices.filter { out[$0].source == source && ClaudeVersion(out[$0].model)?.family == family }
                // The aliases have no version, so the account's only Sonnet is recommended as it is.
                guard let newest = mine.max(by: { a, b in
                    let va = ClaudeVersion(out[a].model)!, vb = ClaudeVersion(out[b].model)!
                    return va.version.lexicographicallyPrecedes(vb.version)
                }) else { continue }
                if out[newest].advice == nil {
                    out[newest].advice = family == .sonnet ? .recommended : family == .haiku ? .fast : .mostCapable
                }
            }
        }
        return out
    }

    /// The options a query matches, best first. Each word of the query must appear in the model's id, name, maker or advice, so
    /// "sonnet 5" and "anthropic fast" both work. A name that starts with the query beats one that merely contains it; advice, then price, break ties.
    public static func search(_ options: [ModelOption], query: String) -> [ModelOption] {
        let words = query.lowercased().split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        guard !words.isEmpty else { return options }
        func score(_ o: ModelOption) -> Int? {
            let id = o.model.lowercased(), name = o.name.lowercased()
            let hay = [id, name, (o.maker ?? "").lowercased(), (o.advice?.label ?? "").lowercased(), o.source.title.lowercased()].joined(separator: " ")
            var s = 0
            for w in words {
                guard hay.contains(w) else { return nil }
                s += name.hasPrefix(w) || id.hasPrefix(w) ? 3 : name.contains(w) || id.contains(w) ? 2 : 1
            }
            return s
        }
        return options.compactMap { o in score(o).map { (o, $0) } }
            .sorted { a, b in
                if a.1 != b.1 { return a.1 > b.1 }
                let ra = a.0.advice?.rank ?? 9, rb = b.0.advice?.rank ?? 9
                if ra != rb { return ra < rb }
                return a.0.name.localizedStandardCompare(b.0.name) == .orderedAscending
            }.map(\.0)
    }

    /// The recommended models, one per account, so the same recommendation can be compared across what each account charges.
    /// The other advice (most capable, fast and cheap) is a tag on the row in its own account, listed first there.
    public static func suggested(_ options: [ModelOption]) -> [ModelOption] {
        options.filter { $0.advice == .recommended }
    }

    /// An account's models, the advised ones first, the rest in the order given.
    public static func advisedFirst(_ options: [ModelOption]) -> [ModelOption] {
        options.enumerated().sorted { a, b in
            let ra = a.element.advice?.rank ?? 9, rb = b.element.advice?.rank ?? 9
            return ra != rb ? ra < rb : a.offset < b.offset
        }.map(\.element)
    }
}
