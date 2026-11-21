import Foundation

/// What a model costs, in USD per million tokens: what you send, what it writes, and what a cache hit and a cache write cost.
public struct ModelPrice: Hashable, Sendable {
    public enum Basis: String, Sendable {
        /// Every number is a price the maker or the provider publishes.
        case published
        /// The output price is real; the rest is worked out from it with the maker's published ratios, so it is shown with "≈".
        case estimated
        /// Only the output price is known (the endpoint's catalog gives no more).
        case outputOnly
        /// Paid for by a subscription, not per token.
        case included
    }
    public var input: Double?, output: Double?, cacheRead: Double?, cacheWrite: Double?
    public var basis: Basis
    /// The price above is for the shorter prompts; the same model costs more past a size limit (such as Haiku 5.5 past 100K tokens).
    public var tiered = false
    public init(input: Double? = nil, output: Double? = nil, cacheRead: Double? = nil, cacheWrite: Double? = nil, basis: Basis, tiered: Bool = false) {
        self.input = input; self.output = output; self.cacheRead = cacheRead; self.cacheWrite = cacheWrite; self.basis = basis; self.tiered = tiered
    }

    public static let included = ModelPrice(basis: .included)

    /// `$3`, `$0.30`, `$0.125`, `free`, or `—` when it is not known. Never more digits than a price has.
    public static func format(_ v: Double?) -> String {
        guard let v else { return "—" }
        if v == 0 { return "free" }
        var s = String(format: v >= 1 ? "%.2f" : "%.3f", v)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        if v < 1, let dot = s.firstIndex(of: "."), s.distance(from: dot, to: s.endIndex) < 3 { s += "0" }      // $0.1 -> $0.10
        return "$" + s
    }
}

/// The version of a Claude model read from its id: `claude-sonnet-5-5`, `claude-4-opus`, `cc.anthropic/claude-3.7-sonnet-latest`, or the bare
/// aliases `sonnet`, `opus` and `haiku`.
public struct ClaudeVersion: Hashable, Sendable {
    public enum Family: String, Sendable, CaseIterable { case fable, opus, sonnet, haiku }
    public var family: Family
    public var version: [Int]
    public var key: String { ([family.rawValue] + version.map(String.init)).joined(separator: "-") }

    public init?(_ id: String) {
        let tail = id.lowercased().split(separator: "/").last.map(String.init) ?? id.lowercased()
        let tokens = tail.split(whereSeparator: { $0 == "-" || $0 == "." }).map(String.init)
        guard let fam = tokens.compactMap({ Family(rawValue: $0) }).first else { return nil }
        guard tail.contains("claude") || tokens.count == 1 else { return nil }
        // Numbers of one or two digits are the version; an eight-digit date is not.
        let nums = tokens.compactMap { t -> Int? in t.count <= 2 ? Int(t) : nil }
        family = fam; version = nums
    }
}

/// Prices for models, from the sources that publish them. Nothing here is a guess: a number is either on the maker's page (dated below) or
/// is the endpoint's own output price scaled by the maker's published ratios, and is then marked as an estimate.
public enum ModelPricing {
    /// Anthropic's price list, checked 21 Nov 2026 (https://platform.claude.com/docs/en/about-claude/pricing). OpenCode Zen charges the same.
    /// key: family-version, then input, output, cache read, cache write (5 minutes).
    private static let claudeList: [String: (input: Double, output: Double, read: Double, write: Double)] = [
        "fable-5-2": (8, 40, 0.20, 10), "fable-5-1": (10, 50, 0.25, 12.5), "fable-5": (10, 50, 1, 12.5),
        "opus-5-5": (4, 20, 0.20, 5), "opus-5": (5, 25, 0.50, 6.25), "opus-4-8": (5, 25, 0.50, 6.25), "opus-4-7": (5, 25, 0.50, 6.25),
        "opus-4-6": (5, 25, 0.50, 6.25), "opus-4-5": (5, 25, 0.50, 6.25), "opus-4-1": (15, 75, 1.50, 18.75), "opus-4": (15, 75, 1.50, 18.75),
        "sonnet-5-5": (2, 10, 0.10, 2.5), "sonnet-5": (2, 10, 0.20, 2.5), "sonnet-4-6": (3, 15, 0.30, 3.75), "sonnet-4-5": (3, 15, 0.30, 3.75),
        "sonnet-4": (3, 15, 0.30, 3.75),
        "haiku-5-5": (0.10, 0.50, 0.01, 0.125), "haiku-4-5": (1, 5, 0.10, 1.25),
    ]
    /// Haiku 5.5 costs more for prompts past 100K tokens; the list shows the shorter-prompt price.
    private static let tiered: Set<String> = ["haiku-5-5"]
    /// Anthropic's published multipliers on the input price, used when a model is newer than the list: output is 5x, a cache hit 0.1x, a 5-minute write 1.25x.
    private static let outputOverInput = 5.0, readOverInput = 0.1, writeOverInput = 1.25

    /// The price Anthropic lists, if this id is on the list.
    public static func claudeListed(_ id: String) -> ModelPrice? {
        guard let v = ClaudeVersion(id), let p = claudeList[v.key] else { return nil }
        return ModelPrice(input: p.input, output: p.output, cacheRead: p.read, cacheWrite: p.write, basis: .published, tiered: tiered.contains(v.key))
    }

    /// The price of a model served by Zen: the list price for a Claude model, nothing for the rest (Zen's other models are not driven here).
    public static func zen(_ id: String) -> ModelPrice? { claudeListed(id) }

    /// The price of a model served by a catalog that gives only an output price (Liquid Inference's exchange).
    /// A Claude model on the list keeps its list proportions, scaled to the exchange's output price; a Claude model off the list uses
    /// Anthropic's multipliers; any other model shows the output price alone.
    public static func exchange(_ id: String, output: Double?) -> ModelPrice? {
        guard let out = output else { return nil }
        guard ClaudeVersion(id) != nil else { return ModelPrice(output: out, basis: .outputOnly) }
        if let listed = claudeListed(id), let lo = listed.output, lo > 0 {
            let k = out / lo
            return ModelPrice(input: listed.input.map { $0 * k }, output: out, cacheRead: listed.cacheRead.map { $0 * k }, cacheWrite: listed.cacheWrite.map { $0 * k },
                              basis: .estimated, tiered: listed.tiered)
        }
        let input = out / outputOverInput
        return ModelPrice(input: input, output: out, cacheRead: input * readOverInput, cacheWrite: input * writeOverInput, basis: .estimated)
    }
}
