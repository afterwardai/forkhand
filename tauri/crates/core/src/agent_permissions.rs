//! `AgentPermissions.swift`: what an agent may do without asking, set ahead of time: extra commands and tools it is allowed
//! (Claude Code's `--allowedTools` rules), and "YOLO", which switches every permission check off.

use std::collections::HashSet;

use serde::{Deserialize, Serialize};

use crate::jobs::JobGrants;

#[derive(Debug, Clone, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AgentPermissions {
    /// `Bash(git fetch:*)`, `Edit`, `WebFetch(domain:example.com)`: one rule each, in the order they were added.
    #[serde(default)]
    pub allow: Vec<String>,
    /// Skips every permission check: the agent runs any command and edits any file without asking.
    #[serde(default)]
    pub yolo: bool,
    /// The only files this agent may edit or write, as patterns relative to its worktree. Empty or `None`: any file.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub edit_paths: Option<Vec<String>>,
}

/// Commands agents most often ask for, offered as one-click additions: (title, rule). Pushing is left out: that stays your call.
pub const SUGGESTIONS: [(&str, &str); 11] = [
    ("git fetch", "Bash(git fetch:*)"),
    ("git merge", "Bash(git merge:*)"),
    ("git rebase", "Bash(git rebase:*)"),
    ("git pull", "Bash(git pull:*)"),
    ("git checkout", "Bash(git checkout:*)"),
    ("git stash", "Bash(git stash:*)"),
    ("swift build", "Bash(swift build:*)"),
    ("swift test", "Bash(swift test:*)"),
    ("npm install", "Bash(npm install:*)"),
    ("cargo build", "Bash(cargo build:*)"),
    ("cargo test", "Bash(cargo test:*)"),
];

impl AgentPermissions {
    pub fn is_empty(&self) -> bool {
        self.allow.is_empty() && !self.yolo && self.edit_paths.as_ref().is_none_or(Vec::is_empty)
    }

    /// What a run gets: the app's rules, then the agent's, then what was approved for the run, each rule once. YOLO if any of the
    /// three says so.
    pub fn effective(global: &AgentPermissions, agent: Option<&AgentPermissions>, run: &JobGrants) -> JobGrants {
        let mut seen = HashSet::new();
        let rules: Vec<String> = global
            .allow
            .iter()
            .chain(agent.map(|a| a.allow.as_slice()).unwrap_or_default())
            .chain(&run.allow)
            .filter(|r| seen.insert(r.as_str()))
            .cloned()
            .collect();
        // Only an agent's own paths narrow what a run may edit; the app's list and an approval only ever add commands.
        let paths = agent.and_then(|a| a.edit_paths.clone()).or_else(|| run.edit_paths.clone()).filter(|p| !p.is_empty());
        JobGrants { allow: rules, yolo: global.yolo || agent.is_some_and(|a| a.yolo) || run.yolo, edit_paths: paths }
    }

    /// The Edit and Write rules for a run: both tools anywhere, or only on the files it is limited to.
    pub fn edit_rules(grants: &JobGrants) -> Vec<String> {
        match &grants.edit_paths {
            Some(paths) if !paths.is_empty() && !grants.yolo => {
                paths.iter().flat_map(|p| [format!("Edit({p})"), format!("Write({p})")]).collect()
            }
            _ => vec!["Edit".into(), "Write".into()],
        }
    }

    /// A path pattern as typed, made safe to use in a rule: no parentheses or newlines, no leading slash (patterns are relative
    /// to the worktree).
    pub fn clean_path(text: &str) -> Option<String> {
        let mut t = text.trim();
        while let Some(rest) = t.strip_prefix("./") {
            t = rest;
        }
        let bad = t.is_empty()
            || t.chars().count() > 200
            || t.contains(['(', ')', '\n', ','])
            || t.starts_with('/')
            || t.starts_with('~')
            || t.contains("..");
        (!bad).then(|| t.to_string())
    }

    /// A rule as Claude Code reads it, from what a person typed. `git fetch` becomes `Bash(git fetch:*)`; a rule already in tool
    /// form is kept. `None` for nothing, or for something that cannot be a rule.
    pub fn rule(text: &str) -> Option<String> {
        let t = text.trim();
        if t.is_empty() || t.contains('\n') || t.chars().count() > 300 {
            return None;
        }
        if Self::is_tool_rule(t) {
            return Some(t.to_string());
        }
        // A bare command. Anything that chains or redirects is not one command, so it is not turned into a rule.
        (!t.contains([';', '&', '|', '<', '>', '`', '$'])).then(|| format!("Bash({t}:*)"))
    }

    /// `Edit`, `Bash(git fetch:*)`, `mcp__server__tool`: a tool name, then optionally a specifier in parentheses.
    pub(crate) fn is_tool_rule(t: &str) -> bool {
        let pattern = if t.starts_with("mcp__") {
            r"^mcp__[A-Za-z0-9_\-]+(__[A-Za-z0-9_\-\*]+)?$"
        } else {
            r"^[A-Z][A-Za-z]*(\(.+\))?$"
        };
        regex::Regex::new(pattern).expect("fixed pattern").is_match(t)
    }

    /// Rules from a block of text, one per line or separated by commas that are outside parentheses. Order kept, repeats and
    /// non-rules dropped.
    pub fn rules(text: &str) -> Vec<String> {
        let mut seen = HashSet::new();
        Self::split(text).iter().filter_map(|p| Self::rule(p)).filter(|r| seen.insert(r.clone())).collect()
    }

    fn split(text: &str) -> Vec<String> {
        let mut parts = Vec::new();
        let mut current = String::new();
        let mut depth = 0usize;
        for c in text.replace("\r\n", "\n").chars() {
            if c == '(' {
                depth += 1;
            } else if c == ')' {
                depth = depth.saturating_sub(1);
            }
            if c == '\n' || (c == ',' && depth == 0) {
                parts.push(std::mem::take(&mut current));
            } else {
                current.push(c);
            }
        }
        parts.push(current);
        parts
    }

    /// A rule that allows more than a person probably means: every command, or a shell. Shown with a warning, not refused.
    pub fn is_broad(rule: &str) -> bool {
        if matches!(rule, "Bash" | "Bash(*)" | "Bash(:*)") {
            return true;
        }
        let Some(command) = rule.strip_prefix("Bash(").and_then(|r| r.strip_suffix(":*)")) else { return false };
        [
            "sh", "bash", "zsh", "sudo", "env", "xargs", "eval", "exec", "rm", "curl", "wget", "ssh", "python", "python3", "node",
            "perl", "ruby",
        ]
        .contains(&command.trim())
    }

    /// A rule that can change something outside this computer, or lose work.
    pub fn reaches_out(rule: &str) -> bool {
        let r = rule.to_lowercase();
        r.starts_with("bash(git push")
            || r.contains("--force")
            || r.starts_with("bash(gh pr merge")
            || r.starts_with("bash(gh api")
            || r.starts_with("bash(git reset")
    }

    /// Why a rule deserves a second look, in a few words, or `None`.
    pub fn caution(rule: &str) -> Option<&'static str> {
        if Self::is_broad(rule) {
            return Some("allows any command");
        }
        Self::reaches_out(rule).then_some("can change things outside this checkout")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn allow(rules: &[&str]) -> AgentPermissions {
        AgentPermissions { allow: rules.iter().map(|s| s.to_string()).collect(), ..Default::default() }
    }

    #[test]
    fn a_command_becomes_a_bash_rule_that_allows_its_arguments() {
        let rule = AgentPermissions::rule;
        assert_eq!(rule("git fetch").as_deref(), Some("Bash(git fetch:*)"));
        assert_eq!(rule("  swift build  ").as_deref(), Some("Bash(swift build:*)"));
        assert_eq!(rule("Bash(git merge:*)").as_deref(), Some("Bash(git merge:*)"), "a rule already in tool form is kept");
        assert_eq!(rule("Edit").as_deref(), Some("Edit"));
        assert_eq!(rule("WebFetch(domain:docs.swift.org)").as_deref(), Some("WebFetch(domain:docs.swift.org)"));
        assert_eq!(rule("mcp__docs__search").as_deref(), Some("mcp__docs__search"));
    }

    #[test]
    fn things_that_are_not_one_command_are_not_rules() {
        assert_eq!(AgentPermissions::rule(""), None);
        assert_eq!(AgentPermissions::rule("   "), None);
        assert_eq!(AgentPermissions::rule("git fetch && git merge"), None, "a chain is two commands");
        assert_eq!(AgentPermissions::rule("cat a | sh"), None);
        assert_eq!(AgentPermissions::rule("echo $(whoami)"), None);
        assert_eq!(AgentPermissions::rule("a\nb"), None);
    }

    #[test]
    fn rules_are_read_from_a_pasted_block() {
        let text = "git fetch\nBash(git merge:*), Edit\n\n git fetch \nBash(npm run test:unit, lint)";
        assert_eq!(
            AgentPermissions::rules(text),
            ["Bash(git fetch:*)", "Bash(git merge:*)", "Edit", "Bash(npm run test:unit, lint)"],
            "commas inside parentheses stay, repeats go"
        );
    }

    #[test]
    fn broad_and_outward_rules_are_flagged() {
        for rule in ["Bash", "Bash(sudo:*)", "Bash(rm:*)", "Bash(git push:*)", "Bash(git reset:*)"] {
            assert!(AgentPermissions::caution(rule).is_some(), "{rule}");
        }
        assert!(AgentPermissions::caution("Bash(git fetch:*)").is_none());
        assert!(AgentPermissions::caution("Edit").is_none());
        assert!(
            !SUGGESTIONS.iter().any(|(_, r)| AgentPermissions::caution(r).is_some()),
            "nothing offered by default needs a warning"
        );
    }

    #[test]
    fn a_run_gets_the_apps_rules_then_the_agents_then_its_own_without_repeats() {
        let g = allow(&["Bash(git fetch:*)", "Edit"]);
        let a = allow(&["Bash(git merge:*)", "Edit"]);
        let run = JobGrants { allow: vec!["Bash(git merge:*)".into(), "Bash(swift build:*)".into()], ..Default::default() };
        let r = AgentPermissions::effective(&g, Some(&a), &run);
        assert_eq!(r.allow, ["Bash(git fetch:*)", "Edit", "Bash(git merge:*)", "Bash(swift build:*)"]);
        assert!(!r.yolo);
        let yolo = AgentPermissions { yolo: true, ..Default::default() };
        let none = JobGrants::default();
        assert!(AgentPermissions::effective(&yolo, None, &none).yolo, "the app's YOLO reaches every run");
        assert!(AgentPermissions::effective(&g, Some(&yolo), &none).yolo, "an agent's own YOLO reaches its runs");
        assert!(!AgentPermissions::effective(&g, Some(&AgentPermissions::default()), &none).yolo);
        let approved = JobGrants { yolo: true, ..Default::default() };
        assert!(
            AgentPermissions::effective(&AgentPermissions::default(), None, &approved).yolo,
            "an approval for one run still holds"
        );
    }
}
