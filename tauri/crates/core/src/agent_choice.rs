//! `AgentChoice.swift`.

use serde::{Deserialize, Serialize};

use crate::agent_scan::{Retention, ScanProvider, ScanProviderKind};

/// `AgentChoice.Source`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Source {
    Liquid,
    Claude,
    OpenCode,
}

impl Source {
    pub const ALL: [Source; 3] = [Source::Liquid, Source::Claude, Source::OpenCode];

    pub fn raw_value(self) -> &'static str {
        match self {
            Source::Liquid => "liquid",
            Source::Claude => "claude",
            Source::OpenCode => "opencode",
        }
    }

    pub fn title(self) -> &'static str {
        match self {
            Source::Liquid => "Liquid Inference",
            Source::Claude => "Claude subscription",
            Source::OpenCode => "OpenCode Zen",
        }
    }
}

/// Which account and model answers one run or one chat. Without a choice, the one in Settings is used.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AgentChoice {
    pub source: Source,
    pub model: String,
}

impl AgentChoice {
    /// What the `claude` command accepts as `--model` when it is signed in to a Claude account: (id, name).
    pub const CLAUDE_MODELS: [(&'static str, &'static str); 3] = [("sonnet", "Sonnet"), ("opus", "Opus"), ("haiku", "Haiku")];

    /// OpenCode Zen serves Anthropic-format requests at `/zen/v1/messages`, which is what the `claude` command sends.
    pub const OPEN_CODE_ORIGIN: &'static str = "https://opencode.ai/zen";
    /// Shown until the model list has been fetched with a key.
    pub const OPEN_CODE_FALLBACK: [&'static str; 3] = ["claude-sonnet-4-5", "claude-opus-4-5", "claude-haiku-4-5"];

    pub fn new(source: Source, model: impl Into<String>) -> Self {
        Self { source, model: model.into() }
    }

    /// The provider this choice means. `base` carries what the Settings say about the exchange (origin, prefix, cap, retention).
    pub fn provider(&self, base: &ScanProvider, liquid_key: &str, open_code_key: &str) -> ScanProvider {
        let model = self.model.clone();
        match self.source {
            Source::Liquid => ScanProvider { kind: ScanProviderKind::Endpoint, model, api_key: liquid_key.into(), ..base.clone() },
            Source::Claude => ScanProvider {
                kind: ScanProviderKind::Claude,
                origin: base.origin.clone(),
                model,
                api_key: String::new(),
                model_prefix: String::new(),
                cap_usd: None,
                retention: Retention::Unset,
            },
            Source::OpenCode => ScanProvider {
                kind: ScanProviderKind::Endpoint,
                origin: Self::OPEN_CODE_ORIGIN.into(),
                model,
                api_key: open_code_key.into(),
                model_prefix: String::new(),
                cap_usd: None,
                retention: Retention::Unset,
            },
        }
    }

    /// The model's name without the prefixes that only say how it is routed.
    pub fn short(&self) -> String {
        Self::short_name(&self.model)
    }

    /// The static `AgentChoice.short(_:)`.
    pub fn short_name(model: &str) -> String {
        model.replace("cc.anthropic/", "").replace("claude-", "")
    }

    pub fn is_claude_model(model: &str) -> bool {
        Self::CLAUDE_MODELS.iter().any(|(id, _)| *id == model) || model.starts_with("claude-")
    }

    /// Only models served in the Anthropic message format can be driven by the `claude` command. On Zen those are the Claude models.
    pub fn open_code_usable(id: &str) -> bool {
        id.starts_with("claude-")
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::jobs::{JobKind, JobRun};

    fn base() -> ScanProvider {
        ScanProvider {
            origin: "https://router.example".into(),
            cap_usd: Some(0.75),
            retention: Retention::None,
            ..Default::default()
        }
    }

    fn provider(source: Source, model: &str, open_code_key: &str) -> ScanProvider {
        AgentChoice::new(source, model).provider(&base(), "sk-l", open_code_key)
    }

    fn variable(p: &ScanProvider, name: &str) -> Option<String> {
        p.environment().into_iter().find(|(k, _)| k == name).map(|(_, v)| v)
    }

    #[test]
    fn liquid_keeps_the_endpoint_rules() {
        let p = provider(Source::Liquid, "claude-sonnet-4-5", "sk-o");
        assert_eq!(variable(&p, "ANTHROPIC_BASE_URL").as_deref(), Some("https://router.example"));
        assert_eq!(variable(&p, "ANTHROPIC_AUTH_TOKEN").as_deref(), Some("sk-l"));
        assert_eq!(p.model_flag(), "cc.anthropic/claude-sonnet-4-5");
        assert!(variable(&p, "ANTHROPIC_CUSTOM_HEADERS").is_some_and(|h| h.contains("x-architect-retention: none")));
        assert!(p.ready());
    }

    #[test]
    fn claude_account_sends_no_key_and_the_chosen_model() {
        let p = provider(Source::Claude, "opus", "sk-o");
        assert!(p.environment().is_empty());
        assert_eq!(p.model_flag(), "opus");
        assert!(p.ready());
        // A model the account can't name falls back, as before.
        assert_eq!(ScanProvider { model: "liquid.auto".into(), ..ScanProvider::claude() }.model_flag(), "sonnet");
    }

    #[test]
    fn open_code_uses_its_own_address_and_key_without_exchange_headers() {
        let p = provider(Source::OpenCode, "claude-opus-4-5", "sk-o");
        assert_eq!(variable(&p, "ANTHROPIC_BASE_URL").as_deref(), Some("https://opencode.ai/zen"));
        assert_eq!(variable(&p, "ANTHROPIC_AUTH_TOKEN").as_deref(), Some("sk-o"));
        assert_eq!(p.model_flag(), "claude-opus-4-5");
        assert_eq!(variable(&p, "ANTHROPIC_CUSTOM_HEADERS"), None);
        assert!(!provider(Source::OpenCode, "claude-opus-4-5", "").ready());
        assert!(AgentChoice::open_code_usable("claude-haiku-4-5"));
        assert!(!AgentChoice::open_code_usable("gpt-5"));
    }

    #[test]
    fn a_run_remembers_its_choice_and_old_runs_still_load() {
        let mut run = JobRun::new(JobKind::Custom, Some(4), "Chat");
        run.agent = Some(AgentChoice::new(Source::Claude, "haiku"));
        let mut value = serde_json::to_value(&run).unwrap();
        assert_eq!(serde_json::from_value::<JobRun>(value.clone()).unwrap().agent, run.agent);
        value.as_object_mut().unwrap().remove("agent");
        assert_eq!(serde_json::from_value::<JobRun>(value).unwrap().agent, None);
        assert_eq!(AgentChoice::short_name("cc.anthropic/claude-sonnet-4-5"), "sonnet-4-5");
    }
}
