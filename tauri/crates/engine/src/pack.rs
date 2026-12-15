//! A pack: the part that changes per use case.

use std::collections::BTreeSet;

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Pack {
    pub name: String,
    pub title: String,
    /// What one unit of work is called: "Change", "Bet".
    pub noun: String,
    pub sources: Vec<String>,
    /// Fields an item must have before it can be created.
    #[serde(default)]
    pub requires: Vec<String>,
    /// An item older than this can no longer spend.
    pub expires_after_days: Option<u32>,
    pub budget: Budget,
    pub stages: Vec<Stage>,
    #[serde(default)]
    pub gates: Vec<Gate>,
}

#[derive(Debug, Clone, Copy, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Budget {
    pub per_day_cents: u64,
    pub per_item_cents: u64,
    pub per_step_cents: u64,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Stage {
    pub name: String,
    pub run: Run,
    pub check: Check,
    /// Entering this stage asks a person for this first.
    pub wants: Option<Action>,
    /// Failed checks allowed before the engine stops and asks.
    #[serde(default = "three")]
    pub tries: u8,
}

fn three() -> u8 {
    3
}

/// Who does the work of a stage.
#[derive(Debug, Clone, Deserialize)]
#[serde(tag = "by", rename_all = "snake_case", deny_unknown_fields)]
pub enum Run {
    Agent { role: String, prompt: String },
    Command { command: String },
    Person { ask: String },
}

/// The proof that lets an item leave a stage. The engine measures it; an agent's report is never one.
#[derive(Debug, Clone, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
pub enum Check {
    /// A command the engine runs itself exits 0.
    ExitZero { command: String },
    /// A number read from an outside tool reaches a threshold.
    Count {
        source: String,
        metric: String,
        at_least: u64,
    },
    /// A person says yes.
    Approval,
}

/// Changing a matching path needs a person.
#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Gate {
    pub paths: Vec<String>,
    pub reason: String,
}

/// Things that always need a person. Packs cannot remove or relax these.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Action {
    Spend,
    PublicPost,
    Legal,
    Identity,
    Irreversible,
}

#[derive(Debug, thiserror::Error)]
pub enum PackError {
    #[error("pack file: {0}")]
    Read(#[from] toml::de::Error),
    #[error("pack: {0}")]
    Invalid(String),
}

impl Pack {
    pub fn parse(text: &str) -> Result<Pack, PackError> {
        let pack: Pack = toml::from_str(text)?;
        pack.validate()?;
        Ok(pack)
    }

    fn validate(&self) -> Result<(), PackError> {
        let invalid = |why: String| Err(PackError::Invalid(why));
        if self.name.trim().is_empty() {
            return invalid("name is empty".into());
        }
        if self.stages.is_empty() {
            return invalid("needs at least one stage".into());
        }
        let mut seen = BTreeSet::new();
        for stage in &self.stages {
            if !seen.insert(stage.name.as_str()) {
                return invalid(format!("stage \"{}\" appears twice", stage.name));
            }
            if stage.tries == 0 {
                return invalid(format!("stage \"{}\" needs at least one try", stage.name));
            }
        }
        let b = self.budget;
        if b.per_step_cents == 0
            || b.per_step_cents > b.per_item_cents
            || b.per_step_cents > b.per_day_cents
        {
            return invalid(
                "per_step_cents must be above 0 and within the item and day limits".into(),
            );
        }
        if self.gates.iter().any(|g| g.paths.is_empty()) {
            return invalid("a gate has no paths".into());
        }
        Ok(())
    }

    /// The reason of the first gate that any of these paths trips.
    pub fn gate_for<'a>(&'a self, changed: &[String]) -> Vec<&'a str> {
        self.gates
            .iter()
            .filter(|g| {
                g.paths
                    .iter()
                    .any(|p| changed.iter().any(|f| matches(p, f)))
            })
            .map(|g| g.reason.as_str())
            .collect()
    }
}

/// `*` matches within one path segment, `**` any number of segments. Case is ignored,
/// because the default macOS file system ignores it too.
fn matches(pattern: &str, path: &str) -> bool {
    fn segments(pattern: &[&str], path: &[&str]) -> bool {
        match pattern.split_first() {
            None => path.is_empty(),
            Some((&"**", rest)) => (0..=path.len()).any(|i| segments(rest, &path[i..])),
            Some((head, rest)) => path.split_first().is_some_and(|(name, more)| {
                segment(head.as_bytes(), name.as_bytes()) && segments(rest, more)
            }),
        }
    }
    fn segment(pattern: &[u8], name: &[u8]) -> bool {
        match pattern.split_first() {
            None => name.is_empty(),
            Some((b'*', rest)) => (0..=name.len()).any(|i| segment(rest, &name[i..])),
            Some((c, rest)) => name
                .split_first()
                .is_some_and(|(n, more)| c.eq_ignore_ascii_case(n) && segment(rest, more)),
        }
    }
    let split = |s| {
        str::split(s, '/')
            .filter(|part| !part.is_empty() && *part != ".")
            .collect::<Vec<_>>()
    };
    segments(&split(pattern), &split(path))
}

#[cfg(test)]
mod tests {
    use super::matches;

    #[test]
    fn paths() {
        assert!(matches("billing/**", "billing/webhook.ts"));
        assert!(matches("billing/**", "./Billing/a/b.ts"));
        assert!(matches("**/package.json", "package.json"));
        assert!(matches("**/package.json", "apps/web/package.json"));
        assert!(matches(".env*", ".env.local"));
        assert!(!matches("billing/**", "docs/billing.md"));
        assert!(!matches(".env*", "src/env.ts"));
    }
}
