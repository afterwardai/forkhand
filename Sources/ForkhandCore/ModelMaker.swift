import Foundation

/// Who makes a model, read from its id, so its mark can be shown beside its name.
public enum ModelMaker: String, Sendable, CaseIterable {
    case claude, anthropic, openai, gemini, meta, mistral, deepseek, qwen, grok, kimi, zai, zhipu, minimax, cohere, nvidia, microsoft, perplexity, nova, liquid, opencode

    public var title: String {
        switch self {
        case .claude: "Claude"; case .anthropic: "Anthropic"; case .openai: "OpenAI"; case .gemini: "Gemini"; case .meta: "Meta"; case .mistral: "Mistral"
        case .deepseek: "DeepSeek"; case .qwen: "Qwen"; case .grok: "Grok"; case .kimi: "Kimi"; case .zai: "Z.ai"; case .zhipu: "Zhipu"; case .minimax: "MiniMax"
        case .cohere: "Cohere"; case .nvidia: "NVIDIA"; case .microsoft: "Microsoft"; case .perplexity: "Perplexity"; case .nova: "Amazon Nova"
        case .liquid: "Liquid"; case .opencode: "OpenCode"
        }
    }

    /// Words that name a maker's models, most specific first: a model's own name wins over the company that serves it.
    private static let rules: [(ModelMaker, [String])] = [
        (.claude, ["claude", "sonnet", "opus", "haiku", "fable"]),
        (.openai, ["gpt", "openai", "codex", "chatgpt", "davinci"]),
        (.gemini, ["gemini", "gemma", "google"]),
        (.mistral, ["mistral", "mixtral", "codestral", "devstral", "magistral", "ministral", "pixtral"]),
        (.deepseek, ["deepseek"]),
        (.qwen, ["qwen", "qwq"]),
        (.grok, ["grok", "xai"]),
        (.kimi, ["kimi", "moonshot"]),
        (.zai, ["glm", "z-ai", "zai"]),
        (.zhipu, ["zhipu"]),
        (.minimax, ["minimax", "abab"]),
        (.cohere, ["cohere", "command-r", "command-a", "aya"]),
        (.nvidia, ["nvidia", "nemotron"]),
        (.perplexity, ["perplexity", "sonar"]),
        (.nova, ["nova", "titan", "amazon"]),
        (.meta, ["llama", "meta"]),
        (.microsoft, ["phi-", "microsoft"]),
        (.opencode, ["opencode", "big-pickle"]),
        (.liquid, ["liquid", "lfm"]),
        (.anthropic, ["anthropic"]),
    ]

    public static func of(_ model: String) -> ModelMaker? {
        // "cc.anthropic/" only says the request is in Anthropic's format; it is not the model's maker.
        var m = model.lowercased()
        if m.hasPrefix("cc.anthropic/") { m.removeFirst("cc.anthropic/".count) }
        guard !m.isEmpty else { return nil }
        // OpenAI's reasoning models are named o1, o3, o4-mini…
        let last = m.split(separator: "/").last.map(String.init) ?? m
        if last.count >= 2, last.hasPrefix("o"), last.dropFirst().first?.isNumber == true { return .openai }
        return rules.first { $0.1.contains { m.contains($0) } }?.0
    }
}
