//! Port of `Risk.swift`.

use std::collections::HashSet;

use serde::{Deserialize, Serialize};

use crate::activity::GeneratedFiles;
use crate::text::{deleting_path_extension, path_extension};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum RiskCategory {
    #[serde(rename = "Database")]
    Migration,
    #[serde(rename = "Auth and secrets")]
    Security,
    #[serde(rename = "Public API")]
    Api,
    #[serde(rename = "Infrastructure")]
    Infra,
    #[serde(rename = "Dependencies")]
    Dependency,
    #[serde(rename = "Code")]
    Core,
    Tests,
    Docs,
    Generated,
}

impl RiskCategory {
    pub const ALL: [RiskCategory; 9] = [
        RiskCategory::Migration,
        RiskCategory::Security,
        RiskCategory::Api,
        RiskCategory::Infra,
        RiskCategory::Dependency,
        RiskCategory::Core,
        RiskCategory::Tests,
        RiskCategory::Docs,
        RiskCategory::Generated,
    ];

    /// The Swift raw value.
    pub fn raw_value(self) -> &'static str {
        match self {
            RiskCategory::Migration => "Database",
            RiskCategory::Security => "Auth and secrets",
            RiskCategory::Api => "Public API",
            RiskCategory::Infra => "Infrastructure",
            RiskCategory::Dependency => "Dependencies",
            RiskCategory::Core => "Code",
            RiskCategory::Tests => "Tests",
            RiskCategory::Docs => "Docs",
            RiskCategory::Generated => "Generated",
        }
    }
}

/// One changed file, scored by how much a reviewer should care.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RiskFile {
    pub path: String,
    pub additions: i64,
    pub deletions: i64,
    pub category: RiskCategory,
    /// 0 to 100.
    pub score: i64,
    /// Short chips: "Migration", "Tests removed", "Large change".
    pub reasons: Vec<String>,
}

impl RiskFile {
    pub fn churn(&self) -> i64 {
        self.additions + self.deletions
    }
}

/// Orders a pull request's files into a reading order: what could hurt most comes first, generated noise last.
/// Judged from paths and line counts alone, so it needs no diff and works the same for agent and human PRs.
pub struct RiskRanker;

impl RiskRanker {
    /// `files` are (path, additions, deletions).
    pub fn rank<'a>(files: impl IntoIterator<Item = (&'a str, i64, i64)>) -> Vec<RiskFile> {
        let mut out: Vec<RiskFile> = files.into_iter().map(|(p, a, d)| Self::score(p, a, d)).collect();
        out.sort_by(|a, b| b.score.cmp(&a.score).then_with(|| b.churn().cmp(&a.churn())).then_with(|| a.path.cmp(&b.path)));
        out
    }

    fn score(path: &str, additions: i64, deletions: i64) -> RiskFile {
        let lower = path.to_lowercase();
        let comps: Vec<&str> = lower.split('/').filter(|c| !c.is_empty()).collect();
        let name = comps.last().copied().unwrap_or(&lower);
        let ext = path_extension(name);
        let churn = additions + deletions;
        // Whole words only: "sdk-internal" is not "sdk", "authors.md" is not "auth", a `db` crate is not a migration.
        let words: HashSet<&str> = lower.split(|c: char| !c.is_alphabetic() && !c.is_numeric()).filter(|w| !w.is_empty()).collect();
        let has_word = |list: &[&str]| list.iter().any(|w| words.contains(w));
        let has_comp = |list: &[&str]| comps.iter().any(|c| list.contains(c));

        let mut category = RiskCategory::Core;
        let mut base = 50;
        let mut reasons: Vec<&str> = Vec::new();

        let is_test = has_comp(&["test", "tests", "__tests__", "spec", "specs", "e2e"])
            || ["_test.", ".test.", ".spec."].iter().any(|s| name.contains(s));
        let manifests = [
            "package.json", "cargo.toml", "go.mod", "pyproject.toml", "requirements.txt", "gemfile", "pom.xml", "build.gradle",
            "package.swift",
        ];

        if GeneratedFiles::is_generated(path) {
            (category, base, reasons) = (RiskCategory::Generated, 4, vec!["Generated"]);
        } else if has_word(&["migration", "migrations", "migrate"]) || ext == "sql" || name.starts_with("schema.") {
            (category, base, reasons) = (RiskCategory::Migration, 92, vec!["Database schema or migration"]);
        } else if is_test {
            (category, base) = (RiskCategory::Tests, 30);
            if deletions >= 10 && deletions > additions * 2 {
                (base, reasons) = (82, vec!["Tests removed or weakened"]);
            }
        } else if manifests.contains(&name) {
            (category, base, reasons) = (RiskCategory::Dependency, 62, vec!["Dependency change"]);
        } else if has_word(&[
            "auth", "oauth", "secret", "secrets", "token", "tokens", "credential", "credentials", "crypto", "password", "passwords",
            "permission", "permissions", "rbac", "jwt", "acl",
        ]) {
            (category, base, reasons) = (RiskCategory::Security, 88, vec!["Touches auth or secrets"]);
        } else if lower.contains(".github/workflows")
            || name.starts_with("dockerfile")
            || name.starts_with("docker-compose")
            || name.starts_with("compose.y")
            || name == ".env"
            || name.starts_with(".env.")
            || ext == "tf"
            || has_word(&["terraform", "helm", "kubernetes", "k8s", "nginx"])
        {
            (category, base, reasons) = (RiskCategory::Infra, 80, vec!["Infrastructure or CI config"]);
        } else if has_comp(&["api", "sdk", "protocol", "proto", "openapi", "swagger", "public"])
            || ["api", "sdk", "openapi", "swagger"].contains(&deleting_path_extension(name))
            || ext == "proto"
        {
            (category, base, reasons) = (RiskCategory::Api, 74, vec!["Public API or protocol"]);
        } else if ["md", "mdx", "txt", "rst"].contains(&ext) || comps.contains(&"docs") {
            (category, base) = (RiskCategory::Docs, 10);
        }

        // Size matters, up to a point.
        let mut score = base;
        if category != RiskCategory::Generated {
            score += (((churn as f64 + 1.0).log2() * 1.6).round() as i64).min(14);
            if churn >= 400 {
                reasons.push("Large change");
            }
        }
        RiskFile {
            path: path.to_string(),
            additions,
            deletions,
            category,
            score: score.min(100),
            reasons: reasons.into_iter().map(String::from).collect(),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rank(f: &[(&str, i64, i64)]) -> Vec<RiskFile> {
        RiskRanker::rank(f.iter().copied())
    }

    fn category(path: &str) -> RiskCategory {
        rank(&[(path, 3, 1)])[0].category
    }

    #[test]
    fn reading_order_puts_risk_first_and_noise_last() {
        let r = rank(&[
            ("docs/guide.md", 40, 2),
            ("package-lock.json", 3000, 2900),
            ("src/service/handler.rs", 60, 20),
            ("db/migrations/0042_add_index.sql", 12, 0),
            ("src/auth/token.rs", 8, 3),
            ("web/app.test.ts", 30, 0),
        ]);
        assert_eq!(
            r.iter().map(|f| f.path.as_str()).collect::<Vec<_>>(),
            ["db/migrations/0042_add_index.sql", "src/auth/token.rs", "src/service/handler.rs", "web/app.test.ts", "docs/guide.md", "package-lock.json"]
        );
        assert_eq!(r[0].category, RiskCategory::Migration);
        assert_eq!(r.last().unwrap().category, RiskCategory::Generated);
    }

    #[test]
    fn removed_tests_are_flagged_and_outrank_code() {
        let r = rank(&[("src/core.rs", 20, 5), ("tests/it/orders.rs", 2, 90)]);
        assert_eq!(r[0].path, "tests/it/orders.rs");
        assert!(r[0].reasons.contains(&"Tests removed or weakened".to_string()));
        assert_eq!(rank(&[("tests/it/orders.rs", 40, 5)])[0].category, RiskCategory::Tests);
        assert!(rank(&[("tests/it/orders.rs", 40, 5)])[0].reasons.is_empty());
    }

    #[test]
    fn infra_api_and_dependencies_are_recognised() {
        assert_eq!(category(".github/workflows/ci.yml"), RiskCategory::Infra);
        assert_eq!(category("docs/openapi.json"), RiskCategory::Api);
        assert_eq!(category("rs/sdk/src/lib.rs"), RiskCategory::Api);
        assert_eq!(category("web/package.json"), RiskCategory::Dependency);
        assert_eq!(category("Cargo.toml"), RiskCategory::Dependency);
    }

    // Found on real data: these were misread by substring matching.
    #[test]
    fn whole_words_not_substrings() {
        assert_eq!(category("rs/sdk-internal/db/tests/it/buyer_reports.rs"), RiskCategory::Tests); // a test in a `db` crate
        assert_eq!(category("rs/sdk-internal/db/src/access/workspaces.rs"), RiskCategory::Core); // `db` is not a migration
        assert_eq!(category("rs/sdk-internal/clickhouse/Cargo.toml"), RiskCategory::Dependency); // manifest wins over a path word
        assert_eq!(category("rs/sdk-internal/clickhouse/src/lib.rs"), RiskCategory::Core); // `sdk-internal` is not `sdk`
        assert_eq!(category("docs/authors.md"), RiskCategory::Docs); // `authors` is not `auth`
        assert_eq!(category("rs/api-gateway/src/routes/admin.rs"), RiskCategory::Core);
        assert_eq!(category("rs/sdk/src/lib.rs"), RiskCategory::Api); // a real `sdk` directory still counts
        assert_eq!(category("src/auth/session.rs"), RiskCategory::Security);
        assert_eq!(category("db/migrations/0042_add_index.sql"), RiskCategory::Migration);
        assert_eq!(category("sql/report.sql"), RiskCategory::Migration);
    }

    #[test]
    fn large_changes_are_called_out() {
        let large = "Large change".to_string();
        assert!(rank(&[("src/engine.rs", 500, 120)])[0].reasons.contains(&large));
        assert!(!rank(&[("src/engine.rs", 5, 1)])[0].reasons.contains(&large));
    }

    #[test]
    fn score_stays_in_range() {
        for r in rank(&[("db/migrations/1.sql", 100_000, 100_000), ("a.md", 0, 0)]) {
            assert!((0..=100).contains(&r.score));
        }
    }
}
