//! Port of `ModelPricing.swift`. Prices for models, from the sources that publish them. Nothing here is a guess: a number is either on
//! the maker's page (dated below) or is the endpoint's own output price scaled by the maker's published ratios, and is then marked as
//! an estimate.

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum PriceBasis {
    /// Every number is a price the maker or the provider publishes.
    Published,
    /// The output price is real; the rest is worked out from it with the maker's published ratios, so it is shown with "≈".
    Estimated,
    /// Only the output price is known (the endpoint's catalog gives no more).
    OutputOnly,
    /// Paid for by a subscription, not per token.
    Included,
}

/// What a model costs, in USD per million tokens: what you send, what it writes, and what a cache hit and a cache write cost.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ModelPrice {
    pub input: Option<f64>,
    pub output: Option<f64>,
    pub cache_read: Option<f64>,
    pub cache_write: Option<f64>,
    pub basis: PriceBasis,
    /// The price above is for the shorter prompts; the same model costs more past a size limit (such as Haiku 5.5 past 100K tokens).
    pub tiered: bool,
}

impl ModelPrice {
    /// `ModelPrice.included`.
    pub const INCLUDED: ModelPrice =
        ModelPrice { input: None, output: None, cache_read: None, cache_write: None, basis: PriceBasis::Included, tiered: false };

    /// `$3`, `$0.30`, `$0.125`, `free`, or `—` when it is not known. Never more digits than a price has.
    pub fn format(value: Option<f64>) -> String {
        let Some(v) = value else { return "—".into() };
        if v == 0.0 {
            return "free".into();
        }
        let mut s = if v >= 1.0 { format!("{v:.2}") } else { format!("{v:.3}") };
        s.truncate(s.trim_end_matches('0').len());
        if s.ends_with('.') {
            s.pop();
        }
        // $0.1 -> $0.10
        if v < 1.0 && s.find('.').is_some_and(|dot| s.len() - dot < 3) {
            s.push('0');
        }
        format!("${s}")
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ClaudeFamily {
    Fable,
    Opus,
    Sonnet,
    Haiku,
}

impl ClaudeFamily {
    pub const ALL: [ClaudeFamily; 4] = [ClaudeFamily::Fable, ClaudeFamily::Opus, ClaudeFamily::Sonnet, ClaudeFamily::Haiku];

    pub fn raw_value(self) -> &'static str {
        match self {
            ClaudeFamily::Fable => "fable",
            ClaudeFamily::Opus => "opus",
            ClaudeFamily::Sonnet => "sonnet",
            ClaudeFamily::Haiku => "haiku",
        }
    }
}

/// The version of a Claude model read from its id: `claude-sonnet-5-5`, `claude-4-opus`, `cc.anthropic/claude-3.7-sonnet-latest`, or
/// the bare aliases `sonnet`, `opus` and `haiku`.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct ClaudeVersion {
    pub family: ClaudeFamily,
    pub version: Vec<u32>,
}

impl ClaudeVersion {
    pub fn new(id: &str) -> Option<ClaudeVersion> {
        let lower = id.to_lowercase();
        let tail = lower.split('/').rfind(|p| !p.is_empty()).unwrap_or(&lower);
        let tokens: Vec<&str> = tail.split(['-', '.']).filter(|t| !t.is_empty()).collect();
        let family = tokens.iter().find_map(|t| ClaudeFamily::ALL.into_iter().find(|f| f.raw_value() == *t))?;
        if !tail.contains("claude") && tokens.len() != 1 {
            return None;
        }
        // Numbers of one or two digits are the version; an eight-digit date is not.
        let version = tokens.iter().filter(|t| t.len() <= 2).filter_map(|t| t.parse().ok()).collect();
        Some(ClaudeVersion { family, version })
    }

    pub fn key(&self) -> String {
        std::iter::once(self.family.raw_value().to_string())
            .chain(self.version.iter().map(u32::to_string))
            .collect::<Vec<_>>()
            .join("-")
    }
}

pub struct ModelPricing;

/// Anthropic's published multipliers on the input price, used when a model is newer than the list: output is 5x, a cache hit 0.1x,
/// a 5-minute write 1.25x.
const OUTPUT_OVER_INPUT: f64 = 5.0;
const READ_OVER_INPUT: f64 = 0.1;
const WRITE_OVER_INPUT: f64 = 1.25;

/// Anthropic's price list, checked 21 Nov 2026 (https://platform.claude.com/docs/en/about-claude/pricing). OpenCode Zen charges the
/// same. Gives input, output, cache read, cache write (5 minutes).
fn claude_list(key: &str) -> Option<(f64, f64, f64, f64)> {
    Some(match key {
        "fable-5-2" => (8.0, 40.0, 0.20, 10.0),
        "fable-5-1" => (10.0, 50.0, 0.25, 12.5),
        "fable-5" => (10.0, 50.0, 1.0, 12.5),
        "opus-5-5" => (4.0, 20.0, 0.20, 5.0),
        "opus-5" | "opus-4-8" | "opus-4-7" | "opus-4-6" | "opus-4-5" => (5.0, 25.0, 0.50, 6.25),
        "opus-4-1" | "opus-4" => (15.0, 75.0, 1.50, 18.75),
        "sonnet-5-5" => (2.0, 10.0, 0.10, 2.5),
        "sonnet-5" => (2.0, 10.0, 0.20, 2.5),
        "sonnet-4-6" | "sonnet-4-5" | "sonnet-4" => (3.0, 15.0, 0.30, 3.75),
        "haiku-5-5" => (0.10, 0.50, 0.01, 0.125),
        "haiku-4-5" => (1.0, 5.0, 0.10, 1.25),
        _ => return None,
    })
}

impl ModelPricing {
    /// The price Anthropic lists, if this id is on the list.
    pub fn claude_listed(id: &str) -> Option<ModelPrice> {
        let key = ClaudeVersion::new(id)?.key();
        let (input, output, read, write) = claude_list(&key)?;
        Some(ModelPrice {
            input: Some(input),
            output: Some(output),
            cache_read: Some(read),
            cache_write: Some(write),
            basis: PriceBasis::Published,
            // Haiku 5.5 costs more for prompts past 100K tokens; the list shows the shorter-prompt price.
            tiered: key == "haiku-5-5",
        })
    }

    /// The price of a model served by Zen: the list price for a Claude model, nothing for the rest (Zen's other models are not driven
    /// here).
    pub fn zen(id: &str) -> Option<ModelPrice> {
        Self::claude_listed(id)
    }

    /// The price of a model served by a catalog that gives only an output price (Liquid Inference's exchange). A Claude model on the
    /// list keeps its list proportions, scaled to the exchange's output price; a Claude model off the list uses Anthropic's
    /// multipliers; any other model shows the output price alone.
    pub fn exchange(id: &str, output: Option<f64>) -> Option<ModelPrice> {
        let out = output?;
        if ClaudeVersion::new(id).is_none() {
            return Some(ModelPrice {
                input: None,
                output: Some(out),
                cache_read: None,
                cache_write: None,
                basis: PriceBasis::OutputOnly,
                tiered: false,
            });
        }
        if let Some(listed) = Self::claude_listed(id) {
            if let Some(list_output) = listed.output.filter(|o| *o > 0.0) {
                let k = out / list_output;
                return Some(ModelPrice {
                    input: listed.input.map(|v| v * k),
                    output: Some(out),
                    cache_read: listed.cache_read.map(|v| v * k),
                    cache_write: listed.cache_write.map(|v| v * k),
                    basis: PriceBasis::Estimated,
                    tiered: listed.tiered,
                });
            }
        }
        let input = out / OUTPUT_OVER_INPUT;
        Some(ModelPrice {
            input: Some(input),
            output: Some(out),
            cache_read: Some(input * READ_OVER_INPUT),
            cache_write: Some(input * WRITE_OVER_INPUT),
            basis: PriceBasis::Estimated,
            tiered: false,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn claude_ids_are_read_whatever_their_spelling() {
        let key = |id: &str| ClaudeVersion::new(id).map(|v| v.key());
        assert_eq!(key("claude-sonnet-5-5").as_deref(), Some("sonnet-5-5"));
        assert_eq!(key("cc.anthropic/claude-sonnet-5-5").as_deref(), Some("sonnet-5-5"));
        assert_eq!(key("claude-4-opus").as_deref(), Some("opus-4"));
        assert_eq!(key("claude-3.7-sonnet-latest").as_deref(), Some("sonnet-3-7"));
        assert_eq!(key("claude-sonnet-4-5-20250929").as_deref(), Some("sonnet-4-5"), "a date is not a version");
        assert_eq!(key("sonnet").as_deref(), Some("sonnet"));
        assert_eq!(key("opus-mt-en-de"), None, "not Claude");
        assert_eq!(key("gpt-5.5"), None);
    }

    #[test]
    fn prices_are_formatted_without_noise() {
        let f = |v| ModelPrice::format(Some(v));
        assert_eq!(f(3.0), "$3");
        assert_eq!(f(0.3), "$0.30");
        assert_eq!(f(0.125), "$0.125");
        assert_eq!(f(16.462387), "$16.46");
        assert_eq!(f(0.01), "$0.01");
        assert_eq!(f(0.0), "free");
        assert_eq!(ModelPrice::format(None), "—");
    }

    #[test]
    fn listed_claude_prices_are_anthropics_own() {
        let p = ModelPricing::zen("claude-sonnet-5-5").unwrap();
        assert_eq!((p.input, p.output, p.cache_read, p.cache_write), (Some(2.0), Some(10.0), Some(0.10), Some(2.5)));
        assert_eq!(p.basis, PriceBasis::Published);
        assert!(ModelPricing::zen("claude-haiku-5-5").unwrap().tiered);
        assert_eq!(ModelPricing::zen("gpt-5.5"), None);
    }

    fn close(a: Option<f64>, b: f64) {
        assert!((a.unwrap() - b).abs() < 1e-9, "{a:?} != {b}");
    }

    #[test]
    fn an_exchange_price_keeps_the_list_proportions_and_says_it_is_an_estimate() {
        // The exchange charges 2x the list output price for sonnet-4-5 ($15 -> $30): everything else doubles with it.
        let p = ModelPricing::exchange("claude-sonnet-4-5", Some(30.0)).unwrap();
        assert_eq!((p.input, p.output), (Some(6.0), Some(30.0)));
        close(p.cache_read, 0.6);
        assert_eq!(p.basis, PriceBasis::Estimated);
        // A Claude model off the list uses Anthropic's multipliers: input is a fifth of output, a cache hit a tenth of input.
        let q = ModelPricing::exchange("claude-3.7-sonnet-latest", Some(15.0)).unwrap();
        close(q.input, 3.0);
        close(q.cache_read, 0.3);
        close(q.cache_write, 3.75);
        // Any other model: only the output price is known, and it says so.
        let r = ModelPricing::exchange("aion-3.0", Some(2.5)).unwrap();
        assert_eq!((r.input, r.output, r.basis), (None, Some(2.5), PriceBasis::OutputOnly));
        assert_eq!(ModelPricing::exchange("aion-3.0", None), None);
    }
}
