//! What agents may do without asking: the app's rules and YOLO switch, an agent's, and what a run ends up with
//! (`PermissionsState.swift`, and the refused-command parts of `ChangesState.swift`).

use forkhand_core::{
    agent_permissions::AgentPermissions,
    goals::FactoryAgent,
    jobs::{JobGrants, JobRun},
};

use crate::app::{Slice, State};

impl State {
    pub fn global_permissions(&self) -> AgentPermissions {
        AgentPermissions { allow: self.settings.strings("agentAllow"), yolo: self.settings.bool("agentYolo", false), edit_paths: None }
    }

    fn allow_globally(&mut self, rules: &[String]) {
        let mut allow = self.settings.strings("agentAllow");
        for r in rules {
            if !allow.contains(r) {
                allow.push(r.clone());
            }
        }
        self.settings.set("agentAllow", serde_json::json!(allow));
        self.mark(Slice::Settings);
    }

    /// What a run is allowed. Computed when the run is made and kept on it, so its page shows what it really had.
    pub fn effective_grants(&self, run: &JobGrants, by: Option<&str>) -> JobGrants {
        let agent = by.and_then(FactoryAgent::named);
        AgentPermissions::effective(&self.global_permissions(), agent.as_ref().and_then(|a| a.permissions.as_ref()), run)
    }

    /// Approves the commands a run was refused for good, then runs the job again with them. `for_agent` keeps the rules to the
    /// agent that was refused; otherwise they go to the app's list, for every agent.
    pub fn always_allow(&mut self, run_id: &str, for_agent: bool) -> Option<String> {
        let run = self.r.job_run(run_id)?.clone();
        let rules = refused_rules(&run);
        match run.by.as_deref().and_then(FactoryAgent::named).filter(|_| for_agent) {
            Some(mut agent) => {
                let mut p = agent.permissions.clone().unwrap_or_default();
                for r in &rules {
                    if !p.allow.contains(r) {
                        p.allow.push(r.clone());
                    }
                }
                agent.permissions = Some(p);
                self.save_agent(agent);
            }
            None => self.allow_globally(&rules),
        }
        self.resolve_denials(run_id, false)
    }

    /// Allows exactly these rules for every agent, then runs each refused run again.
    pub fn allow_rules(&mut self, rules: &[String], run_ids: &[String]) {
        self.allow_globally(rules);
        for id in run_ids {
            self.resolve_denials(id, false);
        }
    }
}

pub fn refused_rules(run: &JobRun) -> Vec<String> {
    let mut rules: Vec<String> = Vec::new();
    for rule in run.denials.iter().map(|d| d.rule()) {
        if !rules.contains(&rule) {
            rules.push(rule);
        }
    }
    rules
}
