//! Port of `ModelOptions.swift`.

use serde::{Deserialize, Serialize};

use crate::agent_choice::{AgentChoice, Source};
use crate::model_catalog::ModelInfo;
use crate::model_pricing::{ClaudeFamily, ClaudeVersion, ModelPrice, ModelPricing};
use crate::text::localized_standard_compare;

/// `ModelOption.Advice`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Advice {
    /// The newest Sonnet: the balance of speed, quality and price the jobs are written for.
    Recommended,
    /// The newest Opus and Fable: for the hardest work.
    MostCapable,
    /// The newest Haiku: quick and cheap.
    Fast,
    /// An id that picks a model for you.
    Router,
}

impl Advice {
    pub fn label(self) -> &'static str {
        match self {
            Advice::Recommended => "Recommended",
            Advice::MostCapable => "Most capable",
            Advice::Fast => "Fast and cheap",
            Advice::Router => "Picks for you",
        }
    }
    /// Shown first: recommended, then the rest of the advice, then everything else.
    fn rank(advice: Option<Advice>) -> u8 {
        match advice {
            Some(Advice::Recommended) => 0,
            Some(Advice::Router) => 1,
            Some(Advice::MostCapable) => 2,
            Some(Advice::Fast) => 3,
            None => 9,
        }
    }
}

/// One row of the model picker: a model, whose account serves it, what it costs, and whether forkhand recommends it.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ModelOption {
    pub source: Source,
    pub model: String,
    pub name: String,
    pub maker: Option<String>,
    pub context_length: Option<i64>,
    pub price: Option<ModelPrice>,
    pub supports_tools: Option<bool>,
    pub advice: Option<Advice>,
}

impl ModelOption {
    pub fn id(&self) -> String {
        format!("{}|{}", self.source.raw_value(), self.model)
    }
    pub fn choice(&self) -> AgentChoice {
        AgentChoice::new(self.source, self.model.clone())
    }
}

pub struct ModelOptions;

impl ModelOptions {
    /// Every model the person can pick, from the three accounts. A source with no models listed yet shows its one known model.
    /// The Swift default for `zen_fallback` is `AgentChoice::OPEN_CODE_FALLBACK`.
    pub fn make(liquid: &[ModelInfo], liquid_fallback: &str, zen: &[ModelInfo], zen_fallback: &[&str]) -> Vec<ModelOption> {
        let mut out = Vec::new();
        // Claude subscription: billed to the plan, so no price.
        for (id, name) in AgentChoice::CLAUDE_MODELS {
            out.push(ModelOption {
                source: Source::Claude,
                model: id.into(),
                name: format!("Claude {name}"),
                maker: Some("Anthropic".into()),
                context_length: None,
                price: Some(ModelPrice::INCLUDED),
                supports_tools: Some(true),
                advice: None,
            });
        }
        let mut zen_ids: Vec<&str> = zen.iter().map(|m| m.id.as_str()).filter(|id| AgentChoice::open_code_usable(id)).collect();
        if zen_ids.is_empty() {
            zen_ids = zen_fallback.to_vec();
        }
        for id in zen_ids {
            let info = zen.iter().find(|m| m.id == id);
            out.push(ModelOption {
                source: Source::OpenCode,
                model: id.into(),
                name: Self::display_name(id, info.and_then(|i| i.name.as_deref())),
                maker: Some("Anthropic".into()),
                context_length: info.and_then(|i| i.context_length),
                price: ModelPricing::zen(id),
                supports_tools: Some(true),
                advice: None,
            });
        }
        let fallback = [ModelInfo::new(liquid_fallback)];
        let mut text: Vec<&ModelInfo> = liquid.iter().filter(|m| m.is_text()).collect();
        if text.is_empty() {
            text = fallback.iter().collect();
        }
        for m in text {
            out.push(ModelOption {
                source: Source::Liquid,
                model: m.id.clone(),
                name: Self::display_name(&m.id, m.name.as_deref()),
                maker: m.creator.clone(),
                context_length: m.context_length,
                price: ModelPricing::exchange(&m.id, m.output_price),
                supports_tools: m.supports_tools,
                advice: m.is_router.then_some(Advice::Router),
            });
        }
        Self::advise(out)
    }

    /// `claude-sonnet-5-5` gives `Claude Sonnet 5.5`. The name is made only from an id that is exactly that shape
    /// (`claude-sonnet-5-5`, `claude-4-sonnet`, or an alias like `sonnet`): `claude-sonnet-5:thinking` and `claude-sonnet-latest` are
    /// different models and keep their ids, so two rows never share a name. A name the catalog gives is always kept.
    pub fn display_name(id: &str, catalog_name: Option<&str>) -> String {
        if let Some(name) = catalog_name.filter(|n| !n.is_empty()) {
            return name.into();
        }
        let Some(v) = ClaudeVersion::new(id) else { return id.into() };
        let lower = id.to_lowercase();
        let bare = lower.split('/').rfind(|p| !p.is_empty()).unwrap_or(&lower);
        let family = v.family.raw_value();
        let nums: Vec<String> = v.version.iter().map(u32::to_string).collect();
        let exact = if nums.is_empty() {
            bare == family
        } else {
            bare == format!("claude-{family}-{}", nums.join("-")) || bare == format!("claude-{}-{family}", nums.join("-"))
        };
        if !exact {
            return id.into();
        }
        let mut name = format!("Claude {}{}", family[..1].to_uppercase(), &family[1..]);
        if !nums.is_empty() {
            name = format!("{name} {}", nums.join("."));
        }
        name
    }

    /// Marks, in each account, the newest Sonnet as recommended, the newest Opus and Fable as the most capable, the newest Haiku as
    /// fast. Advice is only given about Claude models: they are what the jobs are written and tested for.
    fn advise(mut options: Vec<ModelOption>) -> Vec<ModelOption> {
        for source in Source::ALL {
            for family in ClaudeFamily::ALL {
                // The first of the newest. The aliases have no version, so the account's only Sonnet is recommended as it is.
                let mut newest: Option<(usize, Vec<u32>)> = None;
                for (i, o) in options.iter().enumerate().filter(|(_, o)| o.source == source) {
                    let Some(v) = ClaudeVersion::new(&o.model).filter(|v| v.family == family) else { continue };
                    if newest.as_ref().is_none_or(|(_, best)| v.version > *best) {
                        newest = Some((i, v.version));
                    }
                }
                let Some((i, _)) = newest else { continue };
                if options[i].advice.is_none() {
                    options[i].advice = Some(match family {
                        ClaudeFamily::Sonnet => Advice::Recommended,
                        ClaudeFamily::Haiku => Advice::Fast,
                        _ => Advice::MostCapable,
                    });
                }
            }
        }
        options
    }

    /// The options a query matches, best first. Each word of the query must appear in the model's id, name, maker or advice, so
    /// "sonnet 5" and "anthropic fast" both work. A name that starts with the query beats one that merely contains it; advice, then
    /// name, break ties.
    pub fn search(options: &[ModelOption], query: &str) -> Vec<ModelOption> {
        let lower = query.to_lowercase();
        let words: Vec<&str> = lower.split([' ', ',']).filter(|w| !w.is_empty()).collect();
        if words.is_empty() {
            return options.to_vec();
        }
        let score = |o: &ModelOption| -> Option<u32> {
            let (id, name) = (o.model.to_lowercase(), o.name.to_lowercase());
            let hay = [
                id.as_str(),
                &name,
                &o.maker.as_deref().unwrap_or("").to_lowercase(),
                &o.advice.map_or("", Advice::label).to_lowercase(),
                &o.source.title().to_lowercase(),
            ]
            .join(" ");
            let mut total = 0;
            for w in &words {
                if !hay.contains(w) {
                    return None;
                }
                total += if name.starts_with(w) || id.starts_with(w) {
                    3
                } else if name.contains(w) || id.contains(w) {
                    2
                } else {
                    1
                };
            }
            Some(total)
        };
        let mut scored: Vec<(&ModelOption, u32)> = options.iter().filter_map(|o| score(o).map(|s| (o, s))).collect();
        scored.sort_by(|a, b| {
            b.1.cmp(&a.1)
                .then_with(|| Advice::rank(a.0.advice).cmp(&Advice::rank(b.0.advice)))
                .then_with(|| localized_standard_compare(&a.0.name, &b.0.name))
        });
        scored.into_iter().map(|(o, _)| o.clone()).collect()
    }

    /// The recommended models, one per account, so the same recommendation can be compared across what each account charges.
    /// The other advice (most capable, fast and cheap) is a tag on the row in its own account, listed first there.
    pub fn suggested(options: &[ModelOption]) -> Vec<ModelOption> {
        options.iter().filter(|o| o.advice == Some(Advice::Recommended)).cloned().collect()
    }

    /// An account's models, the advised ones first, the rest in the order given.
    pub fn advised_first(options: &[ModelOption]) -> Vec<ModelOption> {
        let mut out = options.to_vec();
        out.sort_by_key(|o| Advice::rank(o.advice)); // stable
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample() -> Vec<ModelOption> {
        let model = |id: &str, creator: &str, price: f64, tools: Option<bool>| ModelInfo {
            creator: Some(creator.into()),
            output_price: Some(price),
            supports_tools: tools,
            ..ModelInfo::new(id)
        };
        let liquid = [
            ModelInfo { is_router: true, ..ModelInfo::new("liquid.auto") },
            model("claude-sonnet-4-5", "Anthropic", 30.0, Some(true)),
            model("claude-sonnet-5-5", "Anthropic", 12.0, Some(true)),
            model("claude-haiku-4-5", "Anthropic", 6.0, None),
            model("aion-3.0", "Aion", 2.5, Some(false)),
            ModelInfo { modality: Some("image".into()), ..ModelInfo::new("flux-pro") },
        ];
        let zen = ["claude-opus-4-5", "claude-opus-5-5", "gpt-5.5"].map(ModelInfo::new);
        ModelOptions::make(&liquid, "x", &zen, &AgentChoice::OPEN_CODE_FALLBACK)
    }

    #[test]
    fn the_newest_of_each_claude_family_is_advised_and_only_that() {
        let o = sample();
        let advice = |s: Source, m: &str| o.iter().find(|o| o.source == s && o.model == m).and_then(|o| o.advice);
        assert_eq!(advice(Source::Liquid, "claude-sonnet-5-5"), Some(Advice::Recommended));
        assert_eq!(advice(Source::Liquid, "claude-sonnet-4-5"), None, "an older Sonnet is not recommended");
        assert_eq!(advice(Source::Liquid, "claude-haiku-4-5"), Some(Advice::Fast));
        assert_eq!(advice(Source::OpenCode, "claude-opus-5-5"), Some(Advice::MostCapable));
        assert_eq!(advice(Source::OpenCode, "claude-opus-4-5"), None);
        assert_eq!(advice(Source::Liquid, "liquid.auto"), Some(Advice::Router));
        assert_eq!(advice(Source::Claude, "sonnet"), Some(Advice::Recommended));
        assert_eq!(advice(Source::Liquid, "aion-3.0"), None, "no advice about models the jobs were not tested with");
    }

    #[test]
    fn lists_hold_only_what_an_agent_can_use() {
        let o = sample();
        assert!(!o.iter().any(|o| o.model == "flux-pro"), "an image model is not a text model");
        assert!(
            !o.iter().any(|o| o.source == Source::OpenCode && o.model == "gpt-5.5"),
            "Zen models the claude command cannot drive are left out"
        );
        let first = o.iter().find(|o| o.source == Source::Claude).unwrap();
        assert_eq!(first.price, Some(ModelPrice::INCLUDED));
        assert_eq!(first.id(), "claude|sonnet");
    }

    #[test]
    fn search_needs_every_word_and_puts_name_matches_first() {
        let o = sample();
        assert_eq!(ModelOptions::search(&o, "sonnet 5")[0].model, "claude-sonnet-5-5");
        assert!(ModelOptions::search(&o, "aion").iter().all(|o| o.model == "aion-3.0"));
        assert!(!ModelOptions::search(&o, "anthropic fast").is_empty(), "maker and advice are searchable");
        assert!(ModelOptions::search(&o, "nonexistent").is_empty());
        assert_eq!(ModelOptions::search(&o, "  ").len(), o.len(), "an empty query is everything");
        assert_eq!(ModelOptions::search(&o, "recommended")[0].advice, Some(Advice::Recommended));
    }

    #[test]
    fn only_an_exact_claude_id_gets_a_friendly_name() {
        let name = |id| ModelOptions::display_name(id, None);
        assert_eq!(name("claude-sonnet-5-5"), "Claude Sonnet 5.5");
        assert_eq!(name("cc.anthropic/claude-opus-5-5"), "Claude Opus 5.5");
        assert_eq!(name("claude-4-sonnet"), "Claude Sonnet 4");
        assert_eq!(name("sonnet"), "Claude Sonnet");
        assert_eq!(name("claude-sonnet-5:thinking"), "claude-sonnet-5:thinking", "a variant keeps its id");
        assert_eq!(name("claude-sonnet-latest"), "claude-sonnet-latest");
        assert_eq!(name("claude-sonnet-4-5-20250929"), "claude-sonnet-4-5-20250929");
        assert_eq!(name("aion-3.0"), "aion-3.0");
        assert_eq!(ModelOptions::display_name("x", Some("Given Name")), "Given Name");
    }

    #[test]
    fn suggested_is_the_recommended_model_of_each_account() {
        let s = ModelOptions::suggested(&sample());
        assert!(s.iter().all(|o| o.advice == Some(Advice::Recommended)));
        let sources: std::collections::HashSet<Source> = s.iter().map(|o| o.source).collect();
        assert_eq!(sources, [Source::Claude, Source::Liquid].into(), "one per account that has a Sonnet");
        let liquid: Vec<ModelOption> = sample().into_iter().filter(|o| o.source == Source::Liquid).collect();
        let first = ModelOptions::advised_first(&liquid);
        assert_eq!(first[0].advice, Some(Advice::Recommended), "advised models lead their account");
        assert_eq!(first.iter().filter(|o| o.model.starts_with("claude")).count(), 3);
    }
}
