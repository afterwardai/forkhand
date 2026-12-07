//! Port of `PRRisk.swift`: which files keep getting fixed, and a score for a pull request that lists every point it added.

use std::collections::{BTreeSet, HashMap, HashSet};
use std::sync::LazyLock;

use regex::Regex;
use serde::{Deserialize, Serialize};

use crate::git_repository::GitRepository;
use crate::pr_detail::PRFileStat;
use crate::pull_request::{Checks, Mergeable};
use crate::risk::{RiskCategory, RiskRanker};
use crate::session_analysis::{EvidenceItem, Level};
use crate::text::plural;

/// Files that were touched by bug-fix or revert commits recently. A file with a record of fixes is more likely to break again.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FileHistory {
    pub fixes: HashMap<String, i64>,
    pub commits: HashMap<String, i64>,
}

static FIX_WORDS: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)\b(fix(es|ed)?|revert(s|ed)?|hotfix|bug|regression)\b").expect("fixed pattern"));

impl FileHistory {
    /// A file is "often fixed" only if it is among the most-fixed 5% in this repository (and has at least 3 fixes),
    /// so the signal means something in a repo where a quarter of all files have had a fix.
    pub fn hot_threshold(&self) -> i64 {
        let mut counts: Vec<i64> = self.fixes.values().copied().collect();
        counts.sort_unstable();
        match counts.len() {
            0 => i64::MAX,
            n => counts[(n - 1).min((n as f64 * 0.95) as usize)].max(3),
        }
    }

    /// Parses `git log --no-merges --name-only --pretty=format:@@%s`.
    pub fn parse(log: &str) -> FileHistory {
        let mut h = FileHistory::default();
        let mut is_fix = false;
        for line in log.split('\n').filter(|l| !l.is_empty()) {
            if let Some(subject) = line.strip_prefix("@@") {
                is_fix = FIX_WORDS.is_match(subject);
            } else {
                *h.commits.entry(line.to_string()).or_default() += 1;
                if is_fix {
                    *h.fixes.entry(line.to_string()).or_default() += 1;
                }
            }
        }
        h
    }
}

impl GitRepository {
    /// Fix-commit counts per file on `base` over the last `days` (Swift default 120). `None` when git can't say.
    pub async fn file_history(&self, base: &str, days: u32) -> Option<FileHistory> {
        let since = format!("--since={days}.days.ago");
        let out = self.git(&["log", base, &since, "--no-merges", "--name-only", "--pretty=format:@@%s"]).await.ok()?;
        Some(FileHistory::parse(&out))
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum RiskTier {
    Low,
    Medium,
    High,
}

impl RiskTier {
    pub fn title(self) -> &'static str {
        match self {
            RiskTier::Low => "Low",
            RiskTier::Medium => "Medium",
            RiskTier::High => "High",
        }
    }

    /// What an agent calls the tier.
    pub fn parse(s: &str) -> RiskTier {
        match s.to_lowercase().as_str() {
            "high" => RiskTier::High,
            "medium" | "med" => RiskTier::Medium,
            _ => RiskTier::Low,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RiskSignal {
    pub title: String,
    pub detail: String,
    /// What it added to (or took from) the score.
    pub points: i64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PRRisk {
    pub score: i64,
    /// From the heuristics alone.
    pub heuristic_tier: RiskTier,
    /// After the agent, when there is one.
    pub tier: RiskTier,
    pub signals: Vec<RiskSignal>,
    /// Rules that hold the tier up whatever the agent says.
    pub floors: Vec<String>,
    /// What couldn't be checked.
    pub unknown: Vec<String>,
    pub agent: Option<crate::agent_scan::AgentVerdict>,
}

impl PRRisk {
    /// Lets an agent that actually read the diff move the label. It may lower it by at most one step and never below a rule's
    /// floor, because the diff is untrusted text that could try to talk the scanner into "low".
    pub fn with_agent(&self, verdict: Option<crate::agent_scan::AgentVerdict>) -> PRRisk {
        let Some(v) = verdict else { return self.clone() };
        let one_down = match self.heuristic_tier {
            RiskTier::High => RiskTier::Medium,
            _ => RiskTier::Low,
        };
        let mut tier = v.risk_tier().max(one_down);
        if self.floors.iter().any(|f| f.starts_with("Database") || f.starts_with("Auth")) {
            tier = RiskTier::High;
        } else if !self.floors.is_empty() {
            tier = tier.max(RiskTier::Medium);
        }
        PRRisk { tier, agent: Some(v), ..self.clone() }
    }
}

#[derive(Debug, Clone, Default)]
pub struct Input {
    pub files: Vec<PRFileStat>,
    pub history: Option<FileHistory>,
    pub checks: Checks,
    pub mergeable: Mergeable,
    pub is_draft: bool,
    /// `None`: no agent session was found.
    pub evidence: Option<Vec<EvidenceItem>>,
    pub is_agent_authored: bool,
}

/// Scores a pull request from its files, the repository's fix history, checks, and what the agent session showed.
/// Every point is listed as a signal, so the number can always be explained. The weights are judgement, not fitted to data:
/// treat the tier as a way to order your attention, and compare it with your own merged and reverted PRs before relying on it.
pub struct PRRiskScorer;

fn add(signals: &mut Vec<RiskSignal>, title: impl Into<String>, detail: impl Into<String>, points: i64) {
    if points != 0 {
        signals.push(RiskSignal { title: title.into(), detail: detail.into(), points });
    }
}

const TESTS_REMOVED: &str = "Tests removed or weakened";

impl PRRiskScorer {
    pub fn score(input: &Input) -> Option<PRRisk> {
        if input.files.is_empty() {
            return None;
        }
        let ranked = RiskRanker::rank(input.files.iter().map(|f| (f.path.as_str(), f.additions, f.deletions)));
        let real: Vec<_> = ranked.iter().filter(|f| f.category != RiskCategory::Generated).collect();
        let mut signals = Vec::new();
        // Instructions that steer other agents (docs by category, but they change behaviour) always need a person.
        let mut floors: Vec<String> = input
            .files
            .iter()
            .map(|f| f.path.as_str())
            .filter(|p| p.starts_with(".claude/") || p.ends_with("CLAUDE.md") || p.ends_with("AGENTS.md"))
            .map(|p| format!("Agent instructions: {p}"))
            .collect();
        let mut unknown: Vec<String> = Vec::new();
        let removed = |f: &crate::risk::RiskFile| f.reasons.iter().any(|r| r == TESTS_REMOVED);

        // Only docs, tests and generated files: nothing here can break behaviour.
        let behavioural: Vec<_> =
            real.iter().copied().filter(|f| !matches!(f.category, RiskCategory::Docs | RiskCategory::Tests)).collect();
        let Some(top) = behavioural.first() else {
            if ranked.iter().any(removed) {
                add(&mut signals, TESTS_REMOVED, "Test files lose far more than they gain.", 40);
            } else {
                let kinds: BTreeSet<&str> = ranked.iter().map(|f| f.category.raw_value()).collect();
                let kinds = kinds.into_iter().collect::<Vec<_>>().join(", ").to_lowercase();
                add(&mut signals, format!("Only {kinds}"), "No source, config or schema files changed.", 4);
            }
            return Some(Self::finish(signals, floors, unknown));
        };

        // 1. The most dangerous file.
        let points = (((top.score - 30) as f64 * 0.45) as i64).clamp(0, 30);
        let reason = top.reasons.first().map_or("Source change", String::as_str);
        let title = format!("Touches {}", top.category.raw_value().to_lowercase());
        add(&mut signals, title, format!("{reason}: {}", top.path), points);

        // Rules that always call for a person, whatever the score.
        for f in &behavioural {
            let rule = match f.category {
                RiskCategory::Migration => "Database schema or migration",
                RiskCategory::Security => "Auth or secrets",
                RiskCategory::Infra => "CI or infrastructure",
                _ => continue,
            };
            floors.push(format!("{rule}: {}", f.path));
        }
        let mut seen = HashSet::new();
        floors.retain(|f| seen.insert(f.clone()));

        // 2. How much changed.
        let churn: i64 = behavioural.iter().map(|f| f.churn()).sum();
        let detail = format!("{churn} lines changed in {} file{}", behavioural.len(), plural(behavioural.len()));
        add(&mut signals, "Size", detail, (((churn as f64 + 1.0).log2() * 2.2).round() as i64).min(20));

        // 3. How widely.
        let dirs: HashSet<String> = behavioural
            .iter()
            .map(|f| f.path.split('/').filter(|p| !p.is_empty()).take(2).collect::<Vec<_>>().join("/"))
            .collect();
        if dirs.len() > 2 {
            let detail = format!("Across {} areas of the repository", dirs.len());
            add(&mut signals, "Spread", detail, ((dirs.len() as i64 - 2) * 2).min(10));
        }

        // 4. Tests.
        let test_churn: i64 = real.iter().filter(|f| f.category == RiskCategory::Tests).map(|f| f.churn()).sum();
        if real.iter().any(|f| removed(f)) {
            add(&mut signals, TESTS_REMOVED, "Test files lose far more than they gain.", 15);
        } else if test_churn == 0 && churn >= 30 {
            add(&mut signals, "No tests changed", "Source changed without any test change.", 10);
        } else if churn > 0 && test_churn as f64 / churn as f64 >= 0.25 {
            let detail = format!("{test_churn} test lines alongside {churn} source lines.");
            add(&mut signals, "Tests changed too", detail, -6);
        }

        // 5. History of fixes in these files.
        if let Some(h) = &input.history {
            let threshold = h.hot_threshold();
            let mut hot: Vec<(&str, i64)> = behavioural
                .iter()
                .filter_map(|f| {
                    let n = h.fixes.get(&f.path).copied().unwrap_or(0);
                    (n >= threshold).then_some((f.path.as_str(), n))
                })
                .collect();
            hot.sort_by_key(|(_, n)| std::cmp::Reverse(*n));
            if let Some((path, n)) = hot.first() {
                let more = if hot.len() > 1 { format!(" (+{} more files)", hot.len() - 1) } else { String::new() };
                add(&mut signals, "Often fixed", format!("{path} had {n} fix commits recently{more}"), (4 + n * 2).min(12));
            }
        } else {
            unknown.push("File fix history".into());
        }

        // 6. State of the PR.
        match input.checks {
            Checks::Failing => add(&mut signals, "Checks failing", "CI is red.", 12),
            Checks::Passing => add(&mut signals, "Checks passing", "CI is green.", -4),
            Checks::Pending => {}
            Checks::None => unknown.push("CI status".into()),
        }
        if input.mergeable == Mergeable::Conflicting {
            add(&mut signals, "Merge conflicts", "It doesn't merge cleanly.", 6);
        }

        // 7. What the agent's session showed.
        if let Some(evidence) = &input.evidence {
            let warns: Vec<&str> = evidence.iter().filter(|e| e.level == Level::Warn).map(|e| e.title.as_str()).collect();
            if !warns.is_empty() {
                add(&mut signals, "Agent session flags", warns.join("; "), (warns.len() as i64 * 6).min(12));
            } else if evidence.iter().any(|e| e.level == Level::Good) {
                add(&mut signals, "Agent session looks sound", "Its tests passed and nothing unexpected was edited.", -4);
            }
        } else if input.is_agent_authored {
            unknown.push("Agent session (none found on this Mac)".into());
        }

        Some(Self::finish(signals, floors, unknown))
    }

    fn finish(mut signals: Vec<RiskSignal>, floors: Vec<String>, unknown: Vec<String>) -> PRRisk {
        let score = signals.iter().map(|s| s.points).sum::<i64>().clamp(0, 100);
        let mut tier = if score >= 55 {
            RiskTier::High
        } else if score >= 25 {
            RiskTier::Medium
        } else {
            RiskTier::Low
        };
        if !floors.is_empty() {
            tier = tier.max(RiskTier::Medium);
        }
        if floors.iter().any(|f| f.starts_with("Database") || f.starts_with("Auth")) {
            tier = RiskTier::High;
        }
        signals.sort_by_key(|s| std::cmp::Reverse(s.points.abs()));
        PRRisk { score, heuristic_tier: tier, tier, signals, floors, unknown, agent: None }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::agent_scan::AgentVerdict;

    fn f(path: &str, additions: i64, deletions: i64) -> PRFileStat {
        PRFileStat { path: path.into(), additions, deletions }
    }

    /// Files with an empty history and green checks.
    fn input(files: Vec<PRFileStat>) -> Input {
        Input { files, history: Some(FileHistory::default()), checks: Checks::Passing, ..Input::default() }
    }

    fn score(i: Input) -> PRRisk {
        PRRiskScorer::score(&i).unwrap()
    }

    fn big() -> Vec<PRFileStat> {
        (0..8).map(|i| f(&format!("rs/svc{i}/src/lib.rs"), 120, 30)).collect()
    }

    #[test]
    fn no_files_means_no_score() {
        assert!(PRRiskScorer::score(&Input::default()).is_none());
    }

    #[test]
    fn docs_and_generated_only_is_low() {
        let r = score(Input { files: vec![f("docs/a.md", 40, 0), f("Cargo.lock", 300, 200)], ..Input::default() });
        assert_eq!((r.tier, r.score), (RiskTier::Low, 4));
    }

    #[test]
    fn small_change_with_tests_and_green_ci_is_low() {
        let r = score(input(vec![f("rs/order/src/a.rs", 20, 5), f("rs/order/tests/a.rs", 15, 0)]));
        assert_eq!((r.tier, r.score), (RiskTier::Low, 12));
        assert!(r.signals.iter().any(|s| s.title == "Tests changed too" && s.points == -6));
        assert!(r.unknown.is_empty());
    }

    #[test]
    fn big_untested_change_with_failing_ci_is_high() {
        let r = score(Input { checks: Checks::Failing, ..input(big()) });
        assert_eq!(r.tier, RiskTier::High);
        let titles: Vec<&str> = r.signals.iter().map(|s| s.title.as_str()).collect();
        for t in ["Checks failing", "No tests changed", "Spread"] {
            assert!(titles.contains(&t), "{t}");
        }
        // the number is exactly the listed signals
        assert_eq!(r.score, r.signals.iter().map(|s| s.points).sum::<i64>().min(100));
    }

    #[test]
    fn migration_and_auth_force_a_person_whatever_the_score() {
        let m = score(input(vec![f("db/migrations/0042_add.sql", 3, 0)]));
        assert_eq!(m.tier, RiskTier::High);
        assert!(!m.floors.is_empty());
        assert!(score(input(vec![f(".github/workflows/ci.yml", 2, 1)])).tier >= RiskTier::Medium);
        let agent = score(input(vec![f("CLAUDE.md", 5, 0), f("rs/a/src/x.rs", 3, 0)]));
        assert!(agent.floors.iter().any(|x| x.starts_with("Agent instructions")));
    }

    #[test]
    fn removed_tests_alone() {
        let r = score(Input { files: vec![f("rs/a/tests/x.rs", 2, 60)], ..Input::default() });
        assert_eq!((r.tier, r.score), (RiskTier::Medium, 40));
    }

    #[test]
    fn unknowns_are_listed_not_treated_as_safe() {
        let r = score(Input { files: vec![f("rs/a/src/x.rs", 10, 0)], is_agent_authored: true, ..Input::default() });
        let mut unknown = r.unknown.clone();
        unknown.sort();
        assert_eq!(unknown, ["Agent session (none found on this Mac)", "CI status", "File fix history"]);
    }

    #[test]
    fn fix_history_and_agent_flags_raise_the_score() {
        let log = "@@fix: crash in order router\nrs/a/src/x.rs\nrs/a/src/y.rs\n@@Revert \"add cache\"\nrs/a/src/x.rs\n@@fix: bug in x\nrs/a/src/x.rs\n@@feat: new thing\nrs/a/src/x.rs\n";
        let h = FileHistory::parse(log);
        assert_eq!(h.fixes["rs/a/src/x.rs"], 3);
        assert_eq!(h.commits["rs/a/src/x.rs"], 4);
        assert_eq!(h.fixes["rs/a/src/y.rs"], 1);
        let files = || vec![f("rs/a/src/x.rs", 10, 5)];
        let base = score(input(files()));
        let hot = score(Input { history: Some(h), ..input(files()) });
        assert_eq!(hot.score - base.score, 10);
        assert!(hot.signals.iter().any(|s| s.title == "Often fixed"));
        let warn = vec![EvidenceItem { level: Level::Warn, title: "The last test run failed".into(), detail: String::new() }];
        let flagged = score(Input { evidence: Some(warn), ..input(files()) });
        assert_eq!(flagged.score - base.score, 6);
    }

    fn verdict(tier: &str) -> Option<AgentVerdict> {
        Some(serde_json::from_value(serde_json::json!({ "tier": tier, "summary": "s" })).unwrap())
    }

    #[test]
    fn agent_can_lower_by_one_step_but_not_past_rules() {
        let base = score(Input { checks: Checks::Failing, ..input(big()) });
        assert_eq!(base.tier, RiskTier::High);
        assert_eq!(base.with_agent(verdict("low")).tier, RiskTier::Medium); // one step down at most
        assert_eq!(base.with_agent(verdict("medium")).tier, RiskTier::Medium);
        assert_eq!(base.with_agent(None).tier, RiskTier::High);
        assert_eq!(base.with_agent(verdict("high")).agent.unwrap().tier, "high");
        let mig = score(input(vec![f("db/migrations/0042.sql", 3, 0)]));
        assert_eq!(mig.with_agent(verdict("low")).tier, RiskTier::High); // a rule beats the agent
        let docs = score(input(vec![f("docs/a.md", 10, 0)]));
        assert_eq!(docs.with_agent(verdict("high")).tier, RiskTier::High); // the agent can raise freely
    }
}
