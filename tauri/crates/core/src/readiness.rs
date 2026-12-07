//! Port of `Readiness.swift`: how well a repository lets an agent work without a person: eight categories, each a handful of yes/no
//! checks read from the files.

use std::collections::{BTreeMap, HashSet};
use std::path::Path;

use serde::Serialize;

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Check {
    pub title: String,
    pub passed: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Category {
    pub title: String,
    pub checks: Vec<Check>,
}

impl Category {
    pub fn passed(&self) -> usize {
        self.checks.iter().filter(|c| c.passed).count()
    }
    /// 1 to 5: one level for being present at all, one more for each of four checks passed.
    pub fn level(&self) -> usize {
        (1 + self.passed()).min(5)
    }
    pub fn missing(&self) -> impl Iterator<Item = &Check> {
        self.checks.iter().filter(|c| !c.passed)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ReadinessReport {
    pub categories: Vec<Category>,
}

impl ReadinessReport {
    pub fn level(&self) -> usize {
        match self.categories.len() {
            0 => 1,
            n => (self.categories.iter().map(Category::level).sum::<usize>() / n).max(1),
        }
    }

    /// Progress to the next level: the share of the checks still needed that are already passed.
    pub fn progress(&self) -> f64 {
        let total: usize = self.categories.iter().map(|c| c.checks.len()).sum();
        let done: usize = self.categories.iter().map(Category::passed).sum();
        if total == 0 {
            0.0
        } else {
            done as f64 / total as f64
        }
    }

    /// What to do first: unmet checks from the weakest categories, as (category, check). The Swift default for `n` is 3.
    pub fn next_steps(&self, n: usize) -> Vec<(String, String)> {
        let mut weakest: Vec<&Category> = self.categories.iter().collect();
        weakest.sort_by_key(|c| c.level());
        weakest.iter().flat_map(|c| c.missing().map(|m| (c.title.clone(), m.title.clone()))).take(n).collect()
    }
}

const SKIP: [&str; 10] = [".git", "node_modules", ".build", "target", "dist", "build", "vendor", ".venv", "Pods", "DerivedData"];

const MANIFESTS: [&str; 9] = [
    "package.json", "Cargo.toml", "Package.swift", "pyproject.toml", "go.mod", "requirements.txt", "Gemfile", "build.gradle",
    "pom.xml",
];

pub struct Readiness;

impl Readiness {
    /// The Swift default for `max_files` is 20000.
    pub fn scan(root: &Path, max_files: usize) -> ReadinessReport {
        let mut files = Vec::new();
        let mut sizes = BTreeMap::new();
        let mut folders = vec![String::new()];
        while let Some(folder) = folders.pop() {
            let Ok(entries) = std::fs::read_dir(root.join(&folder)) else { continue };
            let mut entries: Vec<_> = entries.flatten().collect();
            entries.sort_by_key(|e| e.file_name());
            for entry in entries {
                let name = entry.file_name().to_string_lossy().into_owned();
                if SKIP.contains(&name.as_str()) {
                    continue;
                }
                // Always "/" between components, whatever the platform.
                let relative = if folder.is_empty() { name } else { format!("{folder}/{name}") };
                let Ok(meta) = entry.metadata() else { continue };
                if meta.is_dir() {
                    folders.push(relative);
                } else if meta.is_file() && files.len() < max_files {
                    sizes.insert(relative.clone(), meta.len());
                    files.push(relative);
                }
            }
        }
        files.sort();
        Self::evaluate(&files, &sizes, |relative| std::fs::read_to_string(root.join(relative)).ok())
    }

    /// Pure: the file list and a way to read a file. Split out so it can be tested without a disk.
    pub fn evaluate(
        files: &[String],
        sizes: &BTreeMap<String, u64>,
        read: impl Fn(&str) -> Option<String>,
    ) -> ReadinessReport {
        let lower: Vec<String> = files.iter().map(|f| f.to_lowercase()).collect();
        let has = |names: &[&str]| {
            names.iter().any(|n| {
                let n = n.to_lowercase();
                let tail = format!("/{n}");
                lower.iter().any(|f| *f == n || f.ends_with(&tail))
            })
        };
        let under = |prefixes: &[&str]| {
            prefixes.iter().any(|p| {
                let p = p.to_lowercase();
                let inside = format!("/{p}");
                lower.iter().any(|f| f.starts_with(&p) || f.contains(&inside))
            })
        };
        let any = |parts: &[&str]| lower.iter().any(|f| parts.iter().any(|p| f.contains(p)));
        let named = |name: &str| {
            let tail = format!("/{name}");
            files.iter().find(|f| *f == name || f.ends_with(&tail))
        };
        let joined = |paths: Vec<&String>| paths.iter().filter_map(|p| read(p)).collect::<Vec<_>>().join("\n");
        let workflows: Vec<&String> = files
            .iter()
            .filter(|f| f.starts_with(".github/workflows/") || *f == ".gitlab-ci.yml" || f.starts_with(".circleci/"))
            .collect();
        let has_ci = !workflows.is_empty();
        let ci = joined(workflows).to_lowercase();
        let ci_has = |parts: &[&str]| parts.iter().any(|p| ci.contains(p));
        // A manifest counts when one of that name exists anywhere; the one read is the one at the root, as in Swift.
        let manifests = MANIFESTS
            .iter()
            .filter(|m| named(m).is_some())
            .filter_map(|m| read(m))
            .collect::<Vec<_>>()
            .join("\n")
            .to_lowercase();
        let tests = lower.iter().filter(|f| f.contains("test") || f.contains("spec")).count();
        let big = sizes
            .iter()
            .filter(|(path, size)| {
                **size > 60_000 && !path.contains("lock") && !path.ends_with(".json") && !path.ends_with(".svg")
            })
            .count();
        let agent_doc = joined(["AGENTS.md", "CLAUDE.md"].iter().filter_map(|n| named(n)).collect());
        let folders: HashSet<&str> =
            files.iter().filter_map(|f| f.split_once('/').map(|(top, _)| top)).filter(|t| !t.is_empty()).collect();
        let category = |title: &str, checks: [(&str, bool); 4]| Category {
            title: title.into(),
            checks: checks.map(|(title, passed)| Check { title: title.into(), passed }).to_vec(),
        };
        const LOCKFILES: [&str; 8] = [
            "package-lock.json", "pnpm-lock.yaml", "yarn.lock", "cargo.lock", "package.resolved", "poetry.lock", "go.sum",
            "uv.lock",
        ];
        let categories = vec![
            category("Tests an agent can run", [
                ("A test folder or test files", tests > 0),
                ("A test command in the build file", manifests.contains("\"test\"") || manifests.contains("[dev-dependencies]") || has(&["Makefile", "justfile"]) || has(&["Package.swift"]) || manifests.contains("pytest")),
                ("Tests run in CI", ci_has(&["test"])),
                ("At least ten test files", tests >= 10),
            ]),
            category("Checks that run fast", [
                ("A CI workflow", has_ci),
                ("A task runner (Makefile, justfile or scripts)", has(&["Makefile", "justfile", "Taskfile.yml"]) || under(&["scripts/"])),
                ("Checks that run before a commit", has(&[".pre-commit-config.yaml", "lefthook.yml"]) || under(&[".husky/"])),
                ("CI caches dependencies", ci_has(&["cache"])),
            ]),
            category("Lint and types", [
                ("A linter configuration", any(&["eslint", "ruff", "clippy", "swiftlint", "golangci", "biome"])),
                ("A formatter configuration", has(&[".prettierrc", "rustfmt.toml", ".editorconfig", ".swift-format"]) || any(&["prettier"])),
                ("Type checking set up", has(&["tsconfig.json", "mypy.ini", "pyrightconfig.json"]) || has(&["Cargo.toml", "Package.swift", "go.mod"])),
                ("Lint runs in CI", ci_has(&["lint", "clippy", "eslint", "ruff"])),
            ]),
            category("Agent instructions", [
                ("AGENTS.md or CLAUDE.md", !agent_doc.is_empty()),
                ("Instructions longer than 20 lines", agent_doc.split('\n').filter(|l| !l.is_empty()).count() > 20),
                ("A README", has(&["README.md", "README"])),
                ("Agent settings or skills in the repo", under(&[".claude/", ".cursor/", ".agents/"])),
            ]),
            category("Setup that reproduces", [
                ("A lockfile", lower.iter().any(|f| LOCKFILES.iter().any(|l| f.ends_with(l)))),
                ("A dev container, Dockerfile or toolchain file", has(&["Dockerfile", ".tool-versions", "flake.nix", "rust-toolchain.toml", ".nvmrc", ".python-version", ".swift-version"]) || under(&[".devcontainer/"])),
                ("A setup or bootstrap script", any(&["setup", "bootstrap"])),
                ("An example environment file", has(&[".env.example", ".env.sample"])),
            ]),
            category("Modules with small interfaces", [
                ("Source split across folders", folders.len() >= 3),
                ("No source file over 60 KB", big == 0),
                ("Architecture notes", has(&["ARCHITECTURE.md"]) || under(&["docs/"])),
                ("Decision records", under(&["docs/adr", "adr/", "docs/decisions"])),
            ]),
            category("Security checks", [
                ("Dependency updates automated", has(&["dependabot.yml", "renovate.json", ".renovaterc"])),
                ("Owners or a security policy", has(&["CODEOWNERS", "SECURITY.md"])),
                ("Code or secret scanning", ci_has(&["codeql", "gitleaks", "audit", "trivy"]) || has(&[".gitleaks.toml"])),
                ("Secrets kept out of git", read(".gitignore").unwrap_or_default().contains(".env")),
            ]),
            category("Logs an agent can read", [
                ("A logging or tracing library", ["tracing", "winston", "pino", "logging", "structlog", "zap", "logrus", "oslog", "serilog"].iter().any(|l| manifests.contains(l))),
                ("A runbook or debugging doc", any(&["runbook", "debug", "troubleshoot"])),
                ("A place where logs are written or documented", under(&["logs/"]) || agent_doc.to_lowercase().contains("log")),
                ("Metrics or tracing configured", manifests.contains("opentelemetry") || manifests.contains("prometheus")),
            ]),
        ];
        ReadinessReport { categories }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn category<'a>(r: &'a ReadinessReport, title: &str) -> &'a Category {
        r.categories.iter().find(|c| c.title == title).unwrap()
    }

    #[test]
    fn readiness_empty_and_rich() {
        let empty = Readiness::evaluate(&[], &BTreeMap::new(), |_| None);
        assert_eq!(empty.level(), 1);
        assert_eq!(empty.categories.len(), 8);
        let files: Vec<String> = [
            "AGENTS.md", "README.md", "Package.swift", "Package.resolved", "Tests/A/ATests.swift", ".github/workflows/ci.yml",
            "Makefile", ".gitignore", "scripts/setup.sh", "docs/architecture.md", "CODEOWNERS",
        ]
        .map(String::from)
        .to_vec();
        let r = Readiness::evaluate(&files, &BTreeMap::new(), |f| match f {
            "AGENTS.md" => Some("line\n".repeat(30)),
            ".github/workflows/ci.yml" => Some("run: swift test\ncache".into()),
            ".gitignore" => Some(".env\n".into()),
            _ => None,
        });
        assert!(r.level() > empty.level());
        assert!(category(&r, "Agent instructions").checks[0].passed);
        assert!(!r.next_steps(3).is_empty());
    }

    #[test]
    fn readiness_scan_reads_disk() {
        let d = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(d.path().join("node_modules/x")).unwrap();
        std::fs::write(d.path().join("node_modules/x/test.js"), "x").unwrap();
        std::fs::write(d.path().join("CLAUDE.md"), "# hi\n").unwrap();
        let r = Readiness::scan(d.path(), 20_000);
        assert!(category(&r, "Agent instructions").checks[0].passed);
        assert!(!category(&r, "Tests an agent can run").checks[0].passed); // node_modules is skipped
    }
}
