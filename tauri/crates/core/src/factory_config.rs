//! Port of `FactoryConfig.swift`.

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Gate {
    pub name: String,
    pub paths: Vec<String>,
    pub note: String,
}

impl Gate {
    /// With the usual note, "needs a person".
    pub fn new(name: impl Into<String>, paths: &[&str]) -> Self {
        Self { name: name.into(), paths: paths.iter().map(|p| p.to_string()).collect(), note: "needs a person".into() }
    }
}

/// The factory's rules, kept in the repository under `.factory/` so changing them is a reviewed change. Gates are read from
/// the base branch, never from the PR they judge.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FactoryConfig {
    pub slots: i64,
    #[serde(rename = "dailyUSD")]
    pub daily_usd: f64,
    #[serde(rename = "perRunUSD")]
    pub per_run_usd: f64,
    pub max_tries: i64,
    pub gates: Vec<Gate>,
}

impl Default for FactoryConfig {
    fn default() -> Self {
        Self { slots: 4, daily_usd: 40.0, per_run_usd: 1.50, max_tries: 3, gates: Self::builtin_gates() }
    }
}

struct Line<'a> {
    number: usize,
    /// With the comment removed and the indent kept.
    raw: &'a str,
    text: &'a str,
}

impl FactoryConfig {
    pub const DIR: &'static str = ".factory";
    pub const FILES: [&'static str; 8] = [
        "tasks/review-pr.yml",
        "tasks/visualize-pr.yml",
        "tasks/implement.yml",
        "tasks/fix-ci.yml",
        "tasks/architecture.yml",
        "gates.yml",
        "triggers.yml",
        "budgets.yml",
    ];

    /// Paths an agent may never change without a person: the rules themselves, and the usual risky places.
    pub fn builtin_gates() -> Vec<Gate> {
        vec![
            Gate::new("Changes to .factory/ itself", &[".factory/"]),
            Gate::new("Database migration", &["migrations/", "db/migrate/", "/migrations/"]),
            Gate::new("CI and release workflows", &[".github/workflows/"]),
        ]
    }

    pub fn parse_budgets(text: &str) -> (FactoryConfig, Vec<String>) {
        let mut c = FactoryConfig::default();
        let mut problems = Vec::new();
        for line in Self::clean(text) {
            let Some((key, value)) = Self::key_value(line.text) else { continue };
            let n = line.number;
            let whole = value.parse::<i64>().ok().filter(|v| *v > 0);
            let number = value.parse::<f64>().ok().filter(|v| *v > 0.0);
            let problem = match key {
                "slots" => whole.map(|v| c.slots = v).is_none().then_some("slots must be a whole number above 0"),
                "daily_usd" => number.map(|v| c.daily_usd = v).is_none().then_some("daily_usd must be a number above 0"),
                "per_run_usd" => number.map(|v| c.per_run_usd = v).is_none().then_some("per_run_usd must be a number above 0"),
                "max_tries" => whole.map(|v| c.max_tries = v).is_none().then_some("max_tries must be a whole number above 0"),
                _ => {
                    problems.push(format!("Line {n}: unknown setting \"{key}\""));
                    None
                }
            };
            problems.extend(problem.map(|p| format!("Line {n}: {p}")));
        }
        (c, problems)
    }

    /// `gates:` then `- name: X` with `paths: [a, b]` under it.
    pub fn parse_gates(text: &str) -> (Vec<Gate>, Vec<String>) {
        let (mut gates, mut problems) = (Vec::new(), Vec::new());
        let mut current: Option<Gate> = None;
        let flush = |current: &mut Option<Gate>, gates: &mut Vec<Gate>, problems: &mut Vec<String>| {
            if let Some(g) = current.take() {
                if g.paths.is_empty() {
                    problems.push(format!("Gate \"{}\" has no paths", g.name));
                } else {
                    gates.push(g);
                }
            }
        };
        for line in Self::clean(text) {
            let t = line.text;
            if t == "gates:" {
                continue;
            }
            if let Some(name) = t.strip_prefix("- name:") {
                flush(&mut current, &mut gates, &mut problems);
                current = Some(Gate::new(Self::unquote(name.trim()), &[]));
            } else if let (Some(value), Some(g)) = (t.strip_prefix("paths:"), current.as_mut()) {
                g.paths = Self::list(value);
            } else if let (Some(value), Some(g)) = (t.strip_prefix("note:"), current.as_mut()) {
                g.note = Self::unquote(value.trim()).to_string();
            } else {
                problems.push(format!("Line {}: can't read \"{t}\"", line.number));
            }
        }
        flush(&mut current, &mut gates, &mut problems);
        (gates, problems)
    }

    /// Problems with a task file: it needs a name and a scope, and tabs aren't allowed.
    pub fn validate_task(text: &str) -> Vec<String> {
        let mut problems = Vec::new();
        let lines = Self::clean(text);
        let mut keys = Vec::new();
        for line in &lines {
            if line.raw.contains('\t') {
                problems.push(format!("Line {}: use spaces, not tabs", line.number));
            }
            if !line.raw.starts_with(' ') {
                keys.extend(Self::key_value(line.text).map(|(k, _)| k));
            }
        }
        for key in ["name", "scope"].into_iter().filter(|k| !keys.contains(k)) {
            problems.push(format!("Missing \"{key}:\""));
        }
        let scope = lines.iter().find(|l| l.text.starts_with("scope:")).and_then(|l| Self::key_value(l.text));
        if scope.is_some_and(|(_, s)| !["pull_request", "repository"].contains(&s)) {
            problems.push("scope must be pull_request or repository".into());
        }
        problems
    }

    /// The gates a PR trips, judged from its changed files.
    pub fn hits(&self, files: &[String]) -> Vec<Gate> {
        let trips = |file: &str, path: &str| {
            let inside = if path.starts_with('/') { path.to_string() } else { format!("/{path}") };
            file.starts_with(path) || file.contains(&inside)
        };
        self.gates.iter().filter(|g| files.iter().any(|f| g.paths.iter().any(|p| trips(f, p)))).cloned().collect()
    }

    // MARK: helpers

    fn clean(text: &str) -> Vec<Line<'_>> {
        text.split('\n')
            .enumerate()
            .filter_map(|(i, line)| {
                let line = line.strip_suffix('\r').unwrap_or(line);
                let raw = match line.find(" #") {
                    Some(at) => &line[..at],
                    None if line.starts_with('#') => "",
                    None => line,
                };
                let text = raw.trim();
                (!text.is_empty()).then_some(Line { number: i + 1, raw, text })
            })
            .collect()
    }

    fn key_value(s: &str) -> Option<(&str, &str)> {
        let (key, value) = s.split_once(':')?;
        Some((key.trim(), Self::unquote(value.trim())))
    }

    fn unquote(s: &str) -> &str {
        s.strip_prefix('"').and_then(|rest| rest.strip_suffix('"')).unwrap_or(s)
    }

    fn list(s: &str) -> Vec<String> {
        s.trim()
            .trim_matches(['[', ']'])
            .split(',')
            .map(|item| Self::unquote(item.trim()).to_string())
            .filter(|item| !item.is_empty())
            .collect()
    }

    // MARK: starting files

    pub fn starter(path: &str) -> String {
        match path {
            "budgets.yml" => "# How much the factory may run and spend.\nslots: 4              # agents at once\ndaily_usd: 40          # stop starting runs after this\nper_run_usd: 1.50      # one run's budget\nmax_tries: 3\n",
            "gates.yml" => "# Changes that always need a person. Read from the base branch, so a PR can't loosen its own rules.\ngates:\n  - name: Changes to .factory/ itself\n    paths: [.factory/]\n  - name: Database migration\n    paths: [migrations/, db/migrate/]\n  - name: CI and release workflows\n    paths: [.github/workflows/]\n",
            "triggers.yml" => "# When tasks start by themselves. Start slow.\non:\n  pr_opened: review-pr\n",
            "tasks/review-pr.yml" => "# Review every pull request that is not a draft.\nname: Review PR\nscope: pull_request\nagents: [standards, spec]\ntools: [Read, Grep, Glob]\nbudget: 1.50\n",
            "tasks/visualize-pr.yml" => "name: Visualize PR\nscope: pull_request\ntools: [Read, Grep, Glob]\nbudget: 1.00\n",
            "tasks/implement.yml" => "name: Implement\nscope: repository\ntools: [Read, Grep, Glob, Edit, Write, Bash]\nbudget: 3.00\nneeds_plan_approval: true\n",
            "tasks/fix-ci.yml" => "name: Fix CI\nscope: pull_request\ntools: [Read, Grep, Glob, Edit, Write, Bash]\nbudget: 2.00\n",
            "tasks/architecture.yml" => "name: Improve architecture\nscope: repository\ntools: [Read, Grep, Glob]\nbudget: 1.50\n",
            _ => "",
        }
        .to_string()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn files(list: &[&str]) -> Vec<String> {
        list.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn budgets_parse_and_problems() {
        let (c, p) = FactoryConfig::parse_budgets("slots: 2  # two\ndaily_usd: 25\nper_run_usd: 0.75\nmax_tries: 5\n");
        assert_eq!((c.slots, c.daily_usd, c.per_run_usd, c.max_tries), (2, 25.0, 0.75, 5));
        assert!(p.is_empty());
        assert_eq!(FactoryConfig::parse_budgets("slots: many\nfoo: 1\n").1.len(), 2);
    }

    #[test]
    fn gates_parse_and_hits() {
        let (gates, problems) = FactoryConfig::parse_gates(&FactoryConfig::starter("gates.yml"));
        assert!(problems.is_empty());
        assert_eq!(gates.len(), 3);
        let c = FactoryConfig { gates, ..Default::default() };
        let names: Vec<_> = c.hits(&files(&["src/a.rs", "db/migrate/001.sql"])).into_iter().map(|g| g.name).collect();
        assert_eq!(names, ["Database migration"]);
        assert_eq!(c.hits(&files(&[".factory/gates.yml"])).len(), 1);
        assert!(c.hits(&files(&["src/a.rs"])).is_empty());
        assert!(!FactoryConfig::parse_gates("gates:\n  - name: X\n").1.is_empty());
    }

    #[test]
    fn task_validation() {
        assert!(FactoryConfig::validate_task(&FactoryConfig::starter("tasks/review-pr.yml")).is_empty());
        assert!(FactoryConfig::validate_task("name: X\n").iter().any(|p| p.contains("scope")));
        assert!(FactoryConfig::validate_task("name: X\nscope: nowhere\n").iter().any(|p| p.contains("scope must")));
        for file in FactoryConfig::FILES.into_iter().filter(|f| f.starts_with("tasks/")) {
            assert!(FactoryConfig::validate_task(&FactoryConfig::starter(file)).is_empty(), "{file}");
        }
    }
}
