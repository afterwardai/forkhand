//! Port of `AgentDetector.swift`.

use serde::{Deserialize, Serialize};

use crate::pull_request::PullRequest;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum AgentKind {
    Claude,
    Codex,
    Cursor,
    Copilot,
    Devin,
    Aider,
    Gemini,
    #[serde(rename = "Agent")]
    Other,
}

impl AgentKind {
    pub const ALL: [AgentKind; 8] = [
        AgentKind::Claude,
        AgentKind::Codex,
        AgentKind::Cursor,
        AgentKind::Copilot,
        AgentKind::Devin,
        AgentKind::Aider,
        AgentKind::Gemini,
        AgentKind::Other,
    ];

    /// The Swift raw value.
    pub fn raw_value(self) -> &'static str {
        match self {
            AgentKind::Claude => "Claude",
            AgentKind::Codex => "Codex",
            AgentKind::Cursor => "Cursor",
            AgentKind::Copilot => "Copilot",
            AgentKind::Devin => "Devin",
            AgentKind::Aider => "Aider",
            AgentKind::Gemini => "Gemini",
            AgentKind::Other => "Agent",
        }
    }
}

/// `Attribution.Role`.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Role {
    /// No agent involvement we can see.
    #[default]
    Human,
    /// A person's commit with an agent as co-author ("Generated with Claude Code").
    Assisted,
    /// The commit's author identity is itself an agent.
    Agent,
    /// dependabot, github-actions, renovate: automation, not an agent.
    Bot,
}

/// Who or what is behind a commit.
#[derive(Debug, Clone, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Attribution {
    pub role: Role,
    pub agent: Option<AgentKind>,
    /// The model as the co-author trailer names it, e.g. "Claude Opus 5.5".
    pub model: Option<String>,
}

impl Attribution {
    /// `Attribution.human`.
    pub fn human() -> Self {
        Self::default()
    }
    pub fn is_agent_involved(&self) -> bool {
        matches!(self.role, Role::Assisted | Role::Agent)
    }
}

/// Reads agent involvement from what git already records: co-author trailers, "Generated with…" lines, agent identities, branch names
/// and worktree paths. No configuration or cooperation from the agent needed.
pub struct AgentDetector;

impl AgentDetector {
    pub fn attribution(name: &str, email: &str, body: &str) -> Attribution {
        let identity = Self::classify(name, email);
        let is_bot_name = name.to_lowercase().contains("[bot]") || email.to_lowercase().contains("[bot]");

        let mut found = None;
        let mut model = None;
        for raw in body.split(['\n', '\r', '\u{b}', '\u{c}', '\u{85}', '\u{2028}', '\u{2029}']) {
            let line = raw.trim();
            if let Some((n, e)) = Self::co_author(line) {
                if let Some(kind) = Self::classify(&n, &e) {
                    found = found.or(Some(kind));
                    if model.is_none() {
                        model = Self::normalized_model(&n, kind);
                    }
                }
            } else if let Some(kind) = Self::marker(line) {
                found = found.or(Some(kind));
            }
        }

        if let Some(kind) = identity {
            return Attribution { role: Role::Agent, agent: Some(kind), model };
        }
        if let Some(kind) = found {
            return Attribution { role: Role::Assisted, agent: Some(kind), model };
        }
        if is_bot_name {
            return Attribution { role: Role::Bot, agent: None, model: None };
        }
        Attribution::human()
    }

    /// `claude/fix-login` gives Claude. Only the part before the first slash counts.
    pub fn agent_for_branch(branch: &str) -> Option<AgentKind> {
        if !branch.contains('/') {
            return None;
        }
        let prefix = branch.split('/').find(|part| !part.is_empty())?;
        match prefix.to_lowercase().as_str() {
            "claude" => Some(AgentKind::Claude),
            "codex" => Some(AgentKind::Codex),
            "cursor" => Some(AgentKind::Cursor),
            "copilot" => Some(AgentKind::Copilot),
            "devin" => Some(AgentKind::Devin),
            "aider" => Some(AgentKind::Aider),
            "gemini" => Some(AgentKind::Gemini),
            "jules" => Some(AgentKind::Other),
            _ => None,
        }
    }

    /// `…/.claude/worktrees/<name>` gives Claude.
    pub fn agent_for_path(path: &str) -> Option<AgentKind> {
        let path = path.replace('\\', "/");
        if path.contains("/.claude/worktrees/") {
            Some(AgentKind::Claude)
        } else if path.contains("/.codex/") {
            Some(AgentKind::Codex)
        } else if path.contains("/.cursor/worktrees/") {
            Some(AgentKind::Cursor)
        } else {
            None
        }
    }

    // MARK: pieces

    /// An agent identity from a name and email, or `None` if it looks like a person.
    pub(crate) fn classify(name: &str, email: &str) -> Option<AgentKind> {
        let (n, e) = (name.to_lowercase(), email.to_lowercase());
        if e.contains("anthropic.com") || n == "claude" || n.starts_with("claude ") {
            Some(AgentKind::Claude)
        } else if n.contains("copilot") || e.contains("copilot") {
            Some(AgentKind::Copilot)
        } else if e.contains("cursoragent") || (n.contains("cursor") && n.contains("agent")) {
            Some(AgentKind::Cursor)
        } else if n.contains("codex") || e.contains("codex") || e.contains("openai.com") {
            Some(AgentKind::Codex)
        } else if n.contains("devin") || e.contains("devin") {
            Some(AgentKind::Devin)
        } else if n.contains("aider") {
            Some(AgentKind::Aider)
        } else if n.contains("gemini") {
            Some(AgentKind::Gemini)
        } else {
            None
        }
    }

    /// "Claude Opus 5.5 (1M context)" gives "Claude Opus 5.5". A bare product name ("Claude", "Claude Code") says an agent was involved
    /// but not which model, so it gives `None`.
    fn normalized_model(name: &str, agent: AgentKind) -> Option<String> {
        let n = name.split('(').next().unwrap_or(name).trim();
        let lower = n.to_lowercase();
        let bare = lower == agent.raw_value().to_lowercase() || ["claude code", "codex cli", "cursor agent", "agent"].contains(&lower.as_str());
        (!bare && !n.is_empty()).then(|| n.to_string())
    }

    fn co_author(line: &str) -> Option<(String, String)> {
        const KEY: &str = "co-authored-by:";
        if !line.get(..KEY.len())?.eq_ignore_ascii_case(KEY) {
            return None;
        }
        let rest = line[KEY.len()..].trim();
        match (rest.rfind('<'), rest.rfind('>')) {
            (Some(open), Some(close)) if open < close => Some((rest[..open].trim().to_string(), rest[open + 1..close].to_string())),
            _ => Some((rest.to_string(), String::new())),
        }
    }

    /// Footer lines agents add to commit messages.
    fn marker(line: &str) -> Option<AgentKind> {
        let l = line.to_lowercase();
        let has = |s: &str| l.contains(s);
        if has("generated with [claude code]") || has("generated with claude code") {
            Some(AgentKind::Claude)
        } else if has("generated by codex") || has("generated with codex") {
            Some(AgentKind::Codex)
        } else if has("generated with cursor") || has("generated by cursor") {
            Some(AgentKind::Cursor)
        } else if has("generated with aider") {
            Some(AgentKind::Aider)
        } else {
            None
        }
    }
}

impl PullRequest {
    /// An agent PR is recognisable from its branch (`claude/…`) or from an App author (`app/copilot-swe-agent`).
    pub fn agent(&self) -> Option<AgentKind> {
        AgentDetector::agent_for_branch(&self.head)
            .or_else(|| self.author.strip_prefix("app/").and_then(|app| AgentDetector::classify(app, "")))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    // Real shapes from the acme history.
    const CLAUDE_BODY: &str = "Show the CLI commands in two columns with tabbed code windows\n\n\
        🤖 Generated with [Claude Code](https://claude.com/claude-code)\n\n\
        Co-authored-by: Claude Opus 5.5 <noreply@anthropic.com>";

    fn read(name: &str, email: &str, body: &str) -> Attribution {
        AgentDetector::attribution(name, email, body)
    }

    #[test]
    fn claude_code_commit_is_assisted_with_model() {
        let a = read("sam-rivera-architect", "sam@example.com", CLAUDE_BODY);
        assert_eq!(a.role, Role::Assisted);
        assert_eq!(a.agent, Some(AgentKind::Claude));
        assert_eq!(a.model.as_deref(), Some("Claude Opus 5.5"));
        assert!(a.is_agent_involved());
    }

    #[test]
    fn trailer_alone_and_marker_alone() {
        let t = read("A", "a@x", "Fix\n\nCo-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>");
        assert_eq!(t.role, Role::Assisted);
        assert_eq!(t.model.as_deref(), Some("Claude Sonnet 5.5"));
        let m = read("A", "a@x", "Fix\n\n🤖 Generated with [Claude Code](https://claude.com/claude-code)");
        assert_eq!(m.role, Role::Assisted);
        assert_eq!(m.model, None);
    }

    #[test]
    fn human_co_author_and_mere_mentions_are_not_agents() {
        assert_eq!(read("A", "a@x", "Pair\n\nCo-authored-by: Lee Park <lee@example.com>").role, Role::Human);
        assert_eq!(read("A", "a@x", "Claude Code relies on this. A reasoning model can").role, Role::Human);
        assert_eq!(read("A", "a@x", "").role, Role::Human);
    }

    #[test]
    fn agent_and_bot_identities() {
        assert_eq!(read("Claude", "noreply@anthropic.com", "x").role, Role::Agent);
        let cop = read("copilot-swe-agent[bot]", "198982749+Copilot@users.noreply.github.com", "");
        assert_eq!(cop.role, Role::Agent);
        assert_eq!(cop.agent, Some(AgentKind::Copilot));
        assert_eq!(read("dependabot[bot]", "49699333+dependabot[bot]@users.noreply.github.com", "").role, Role::Bot);
        assert_eq!(read("github-actions[bot]", "x@users.noreply.github.com", "").role, Role::Bot);
        assert_eq!(read("dependabot[bot]", "d@x", "").agent, None);
    }

    #[test]
    fn other_agent_markers() {
        assert_eq!(read("A", "a@x", "x\n\nCo-authored-by: Cursor Agent <cursoragent@cursor.com>").agent, Some(AgentKind::Cursor));
        assert_eq!(read("A", "a@x", "x\n\nGenerated by Codex").agent, Some(AgentKind::Codex));
    }

    #[test]
    fn branch_and_path_detection() {
        let branch = AgentDetector::agent_for_branch;
        assert_eq!(branch("claude/architect-mcp-cli-redesign-c97d62"), Some(AgentKind::Claude));
        assert_eq!(branch("codex/fix"), Some(AgentKind::Codex));
        assert_eq!(branch("sam/book-events"), None);
        assert_eq!(branch("claude"), None);
        assert_eq!(
            AgentDetector::agent_for_path("/Users/t/Developer/acme/.claude/worktrees/brave-williams-b8bc2e"),
            Some(AgentKind::Claude)
        );
        assert_eq!(AgentDetector::agent_for_path("/Users/t/Developer/acme"), None);
        assert_eq!(AgentDetector::agent_for_path(r"C:\r\.claude\worktrees\x"), Some(AgentKind::Claude));
    }

    #[test]
    fn pull_request_agent() {
        let pr = |head: &str, author: &str| PullRequest::new(1, "t", head, "main", author);
        assert_eq!(pr("claude/x", "sam").agent(), Some(AgentKind::Claude));
        assert_eq!(pr("fix", "app/copilot-swe-agent").agent(), Some(AgentKind::Copilot));
        assert_eq!(pr("sam/x", "sam").agent(), None);
    }

    #[test]
    fn model_names_are_normalized() {
        let model = |body: String| AgentDetector::attribution("A", "a@x", &body).model;
        let co = |who: &str| format!("x\n\nCo-authored-by: {who} <noreply@anthropic.com>");
        assert_eq!(model(co("Claude Opus 5.5 (1M context)")).as_deref(), Some("Claude Opus 5.5"));
        assert_eq!(model(co("Claude Code")), None);
        assert_eq!(model(co("Claude")), None);
        assert_eq!(model(co("Claude Fable 5.2")).as_deref(), Some("Claude Fable 5.2"));
    }
}
