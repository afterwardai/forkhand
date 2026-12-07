//! Port of `ModelMaker.swift`: who makes a model, read from its id, so its mark can be shown beside its name.

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ModelMaker {
    Claude,
    Anthropic,
    OpenAI,
    Gemini,
    Meta,
    Mistral,
    DeepSeek,
    Qwen,
    Grok,
    Kimi,
    Zai,
    Zhipu,
    MiniMax,
    Cohere,
    Nvidia,
    Microsoft,
    Perplexity,
    Nova,
    Liquid,
    OpenCode,
}

/// Words that name a maker's models, most specific first: a model's own name wins over the company that serves it.
const RULES: &[(ModelMaker, &[&str])] = &[
    (ModelMaker::Claude, &["claude", "sonnet", "opus", "haiku", "fable"]),
    (ModelMaker::OpenAI, &["gpt", "openai", "codex", "chatgpt", "davinci"]),
    (ModelMaker::Gemini, &["gemini", "gemma", "google"]),
    (ModelMaker::Mistral, &["mistral", "mixtral", "codestral", "devstral", "magistral", "ministral", "pixtral"]),
    (ModelMaker::DeepSeek, &["deepseek"]),
    (ModelMaker::Qwen, &["qwen", "qwq"]),
    (ModelMaker::Grok, &["grok", "xai"]),
    (ModelMaker::Kimi, &["kimi", "moonshot"]),
    (ModelMaker::Zai, &["glm", "z-ai", "zai"]),
    (ModelMaker::Zhipu, &["zhipu"]),
    (ModelMaker::MiniMax, &["minimax", "abab"]),
    (ModelMaker::Cohere, &["cohere", "command-r", "command-a", "aya"]),
    (ModelMaker::Nvidia, &["nvidia", "nemotron"]),
    (ModelMaker::Perplexity, &["perplexity", "sonar"]),
    (ModelMaker::Nova, &["nova", "titan", "amazon"]),
    (ModelMaker::Meta, &["llama", "meta"]),
    (ModelMaker::Microsoft, &["phi-", "microsoft"]),
    (ModelMaker::OpenCode, &["opencode", "big-pickle"]),
    (ModelMaker::Liquid, &["liquid", "lfm"]),
    (ModelMaker::Anthropic, &["anthropic"]),
];

impl ModelMaker {
    pub fn title(self) -> &'static str {
        match self {
            ModelMaker::Claude => "Claude",
            ModelMaker::Anthropic => "Anthropic",
            ModelMaker::OpenAI => "OpenAI",
            ModelMaker::Gemini => "Gemini",
            ModelMaker::Meta => "Meta",
            ModelMaker::Mistral => "Mistral",
            ModelMaker::DeepSeek => "DeepSeek",
            ModelMaker::Qwen => "Qwen",
            ModelMaker::Grok => "Grok",
            ModelMaker::Kimi => "Kimi",
            ModelMaker::Zai => "Z.ai",
            ModelMaker::Zhipu => "Zhipu",
            ModelMaker::MiniMax => "MiniMax",
            ModelMaker::Cohere => "Cohere",
            ModelMaker::Nvidia => "NVIDIA",
            ModelMaker::Microsoft => "Microsoft",
            ModelMaker::Perplexity => "Perplexity",
            ModelMaker::Nova => "Amazon Nova",
            ModelMaker::Liquid => "Liquid",
            ModelMaker::OpenCode => "OpenCode",
        }
    }

    pub fn of(model: &str) -> Option<ModelMaker> {
        let lower = model.to_lowercase();
        // "cc.anthropic/" only says the request is in Anthropic's format; it is not the model's maker.
        let m = lower.strip_prefix("cc.anthropic/").unwrap_or(&lower);
        if m.is_empty() {
            return None;
        }
        // OpenAI's reasoning models are named o1, o3, o4-mini…
        let last = m.split('/').rfind(|p| !p.is_empty()).unwrap_or(m);
        let mut chars = last.chars();
        if chars.next() == Some('o') && chars.next().is_some_and(char::is_numeric) {
            return Some(ModelMaker::OpenAI);
        }
        RULES.iter().find(|(_, words)| words.iter().any(|w| m.contains(w))).map(|(maker, _)| *maker)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_model_is_matched_to_its_maker() {
        use ModelMaker as M;
        for (id, maker) in [
            ("claude-sonnet-4-5", M::Claude),
            ("sonnet-5-5", M::Claude),
            ("opus", M::Claude),
            ("gpt-5.1-codex", M::OpenAI),
            ("o3-mini", M::OpenAI),
            ("openai/o4-mini", M::OpenAI),
            ("gemini-2.5-pro", M::Gemini),
            ("meta-llama/llama-3.3-70b", M::Meta),
            ("deepseek-v3", M::DeepSeek),
            ("qwen3-coder", M::Qwen),
            ("moonshotai/kimi-k2", M::Kimi),
            ("glm-4.6", M::Zai),
            ("grok-code-fast-1", M::Grok),
            ("liquid.auto", M::Liquid),
        ] {
            assert_eq!(M::of(id), Some(maker), "{id}");
        }
    }

    #[test]
    fn the_routing_prefix_is_not_the_maker() {
        assert_eq!(ModelMaker::of("cc.anthropic/gpt-5"), Some(ModelMaker::OpenAI));
        assert_eq!(ModelMaker::of("cc.anthropic/liquid.auto"), Some(ModelMaker::Liquid));
        assert_eq!(ModelMaker::of("cc.anthropic/sonnet-5-5"), Some(ModelMaker::Claude));
        assert_eq!(ModelMaker::of("cc.anthropic/"), None);
        assert_eq!(ModelMaker::of("some-unknown-model"), None);
        assert_eq!(ModelMaker::of("oracle"), None);
    }
}
