import Foundation

/// Which account and model answers one run or one chat. Without a choice, the one in Settings is used.
public struct AgentChoice: Codable, Sendable, Hashable {
    public enum Source: String, Codable, Sendable, CaseIterable, Identifiable {
        case liquid, claude, opencode
        public var id: String { rawValue }
        public var title: String {
            switch self { case .liquid: "Liquid Inference"; case .claude: "Claude subscription"; case .opencode: "OpenCode Zen" }
        }
    }

    public var source: Source
    public var model: String
    public init(source: Source, model: String) { self.source = source; self.model = model }

    /// The model's name without the prefixes that only say how it is routed.
    public var short: String { Self.short(model) }
    public static func short(_ model: String) -> String {
        model.replacingOccurrences(of: "cc.anthropic/", with: "").replacingOccurrences(of: "claude-", with: "")
    }

    /// What the `claude` command accepts as `--model` when it is signed in to a Claude account.
    public static let claudeModels: [(id: String, name: String)] = [("sonnet", "Sonnet"), ("opus", "Opus"), ("haiku", "Haiku")]
    public static func isClaudeModel(_ m: String) -> Bool { claudeModels.contains { $0.id == m } || m.hasPrefix("claude-") }

    /// OpenCode Zen serves Anthropic-format requests at `/zen/v1/messages`, which is what the `claude` command sends.
    public static let openCodeOrigin = "https://opencode.ai/zen"
    /// Shown until the model list has been fetched with a key.
    public static let openCodeFallback = ["claude-sonnet-4-5", "claude-opus-4-5", "claude-haiku-4-5"]
    /// Only models served in the Anthropic message format can be driven by the `claude` command. On Zen those are the Claude models.
    public static func openCodeUsable(_ id: String) -> Bool { id.hasPrefix("claude-") }

    /// The provider for this choice. `base` is the endpoint set up in Settings: its address, model prefix and spending rules are kept.
    public func provider(base: ScanProvider, liquidKey: String, openCodeKey: String) -> ScanProvider {
        switch source {
        case .liquid:
            ScanProvider(kind: .endpoint, origin: base.origin, model: model, apiKey: liquidKey, modelPrefix: base.modelPrefix, capUSD: base.capUSD, retention: base.retention)
        case .claude:
            ScanProvider(kind: .claude, origin: base.origin, model: model, apiKey: "", modelPrefix: "", capUSD: nil, retention: .unset)
        case .opencode:
            ScanProvider(kind: .endpoint, origin: Self.openCodeOrigin, model: model, apiKey: openCodeKey, modelPrefix: "", capUSD: nil, retention: .unset)
        }
    }
}
