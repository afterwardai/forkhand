//! Picking the account and model for one run or chat, and starting a free-form chat with an agent (`AgentChoiceState.swift`).

use forkhand_core::{
    agent_choice::{AgentChoice, Source},
    agent_scan::{Retention, ScanProvider, ScanProviderKind},
    job_templates::{JobTemplate, JobTemplateScope},
    jobs::{JobKind, JobRun},
    model_catalog::ModelCatalog,
};

use crate::{
    app::{App, Slice, State, ToastKind},
    keys,
    run_jobs::RunRequest,
};

pub const CHAT_TEMPLATE_ID: &str = "chat";

/// The key saved for an account, or the one in the launching environment.
fn stored_key(state: &State, account: &str, env: &[&str]) -> String {
    keys::get(&state.paths, account)
        .or_else(|| if state.paths.sandbox { None } else { env.iter().find_map(|k| std::env::var(k).ok()) })
        .unwrap_or_default()
}

pub fn chat_template(message: &str, on_pr: bool, worktree: bool) -> JobTemplate {
    let lead = if on_pr {
        "You are working with the person on this pull request."
    } else {
        "You are working with the person on this repository."
    };
    let how = if worktree {
        "Do what they ask. When you change code, keep the change small and say what you changed and why."
    } else {
        "Answer what they ask. Say exactly where in the code your answer comes from."
    };
    JobTemplate {
        id: CHAT_TEMPLATE_ID.into(),
        name: "Chat".into(),
        icon: "bubble.left.and.text.bubble.right".into(),
        summary: "A conversation with an agent".into(),
        scope: if on_pr { JobTemplateScope::PullRequest } else { JobTemplateScope::Repository },
        instructions: format!("{lead} {how}\n\nThey wrote:\n{message}"),
        can_edit: worktree,
        budget: None,
        is_global: false,
    }
}

impl State {
    pub fn scan_key(&mut self) -> String {
        if self.scan_key.is_none() {
            self.scan_key = Some(stored_key(self, keys::LIQUID, &["LIQUID_API_KEY", "ARCHITECT_API_KEY"]));
            // The window can say whether there is a key from now on.
            self.mark(Slice::Settings);
        }
        self.scan_key.clone().unwrap_or_default()
    }

    pub fn open_code_key(&mut self) -> String {
        if self.open_code_key.is_none() {
            self.open_code_key = Some(stored_key(self, keys::OPEN_CODE, &["OPENCODE_API_KEY"]));
            self.mark(Slice::Settings);
        }
        self.open_code_key.clone().unwrap_or_default()
    }

    pub fn set_key(&mut self, account: &str, value: &str) {
        keys::set(&self.paths, account, value);
        match account {
            keys::LIQUID => self.scan_key = Some(value.to_string()),
            keys::OPEN_CODE => self.open_code_key = Some(value.to_string()),
            _ => {}
        }
        self.mark(Slice::Settings);
    }

    pub fn scan_kind(&self) -> ScanProviderKind {
        match self.settings.str("scanKind") {
            Some(k) if k == ScanProviderKind::Claude.raw_value() => ScanProviderKind::Claude,
            _ => ScanProviderKind::Endpoint,
        }
    }

    pub fn scan_model(&self) -> String {
        // architect.auto isn't a model the router lists.
        match self.settings.str("scanModel") {
            Some(m) if m != "architect.auto" => m.to_string(),
            _ => ScanProvider::DEFAULT_MODEL.to_string(),
        }
    }

    fn base_provider(&self) -> ScanProvider {
        let retention = Retention::ALL
            .into_iter()
            .find(|r| Some(r.raw_value()) == self.settings.str("scanRetention"))
            .unwrap_or(Retention::Allowed);
        ScanProvider {
            kind: ScanProviderKind::Endpoint,
            origin: self.settings.string("scanOrigin", ScanProvider::DEFAULT_ORIGIN),
            model: self.scan_model(),
            api_key: String::new(),
            model_prefix: self.settings.string("scanModelPrefix", ScanProvider::DEFAULT_PREFIX),
            cap_usd: Some(self.settings.float("agentScanBudget", 0.75)),
            retention,
        }
    }

    /// What Settings says: the provider a run gets when you don't pick one.
    pub fn scan_provider(&mut self) -> ScanProvider {
        let mut provider = self.base_provider();
        provider.kind = self.scan_kind();
        if provider.kind == ScanProviderKind::Endpoint {
            provider.api_key = self.scan_key();
        }
        provider
    }

    pub fn default_agent(&self) -> AgentChoice {
        match self.scan_kind() {
            ScanProviderKind::Claude => AgentChoice::new(Source::Claude, "sonnet"),
            ScanProviderKind::Endpoint => AgentChoice::new(Source::Liquid, self.scan_model()),
        }
    }

    pub fn provider_for(&mut self, choice: Option<&AgentChoice>) -> ScanProvider {
        let Some(choice) = choice else { return self.scan_provider() };
        let (liquid, zen) = match choice.source {
            Source::Liquid => (self.scan_key(), String::new()),
            Source::OpenCode => (String::new(), self.open_code_key()),
            Source::Claude => (String::new(), String::new()),
        };
        choice.provider(&self.base_provider(), &liquid, &zen)
    }

    /// A chat is a job with no file behind it: what you wrote is the task.
    pub fn chat_template(&self, run: &JobRun) -> Option<JobTemplate> {
        let info = run.custom.as_ref().filter(|i| i.template_id == CHAT_TEMPLATE_ID)?;
        let on_pr = info.scope == JobTemplateScope::PullRequest.raw_value();
        Some(chat_template(run.task.as_deref().unwrap_or(""), on_pr, info.can_edit))
    }

    /// Starts a new chat with an agent. With a worktree it may edit, on its own branch; without one it only reads.
    pub fn start_chat(&mut self, message: &str, pr_number: Option<i64>, worktree: bool, agent: Option<AgentChoice>) -> Option<String> {
        let text = message.trim();
        if text.is_empty() {
            return None;
        }
        if !self.provider_for(agent.as_ref()).ready() {
            self.toast(ToastKind::Warning, "Add an API key first", "This model's account needs one in Settings.".to_string());
            return None;
        }
        let template = chat_template(text, pr_number.is_some(), worktree);
        let id = self.run_job(RunRequest {
            kind: Some(JobKind::Custom),
            pr_number,
            task: text.to_string(),
            template: Some(template),
            agent: agent.clone(),
            ..Default::default()
        });
        if let (Some(id), Some(agent)) = (&id, agent) {
            self.r.chat_agents.insert(format!("run:{id}"), agent);
        }
        id
    }
}

impl App {
    pub fn scan_key(&self) -> String {
        self.with(|s| s.scan_key())
    }

    pub fn scan_provider(&self) -> ScanProvider {
        self.with(|s| s.scan_provider())
    }

    pub fn provider_for(&self, choice: Option<&AgentChoice>) -> ScanProvider {
        self.with(|s| s.provider_for(choice))
    }

    pub async fn fetch_open_code_models(&self) {
        let key = self.with(|s| s.open_code_key());
        if key.is_empty() {
            return;
        }
        let Ok(list) = ModelCatalog::fetch(AgentChoice::OPEN_CODE_ORIGIN, &key).await else { return };
        self.with(|s| {
            s.settings.set("openCodeModelsCache", serde_json::to_value(&list).unwrap_or_default());
            s.open_code_models = list;
            s.mark(Slice::Models);
        });
    }
}
