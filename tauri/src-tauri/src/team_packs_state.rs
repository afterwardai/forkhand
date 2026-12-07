//! Hiring a whole team of agent templates, and downloading skill packs (`TeamPacksState.swift`).

use std::collections::HashSet;

use forkhand_core::{
    agent_roster::AgentRoster,
    agent_templates::{AgentSkills, AgentTemplate},
    process::{CaptureOptions, Shell},
    skill_packs::{SkillPack, SkillPacks},
};

use crate::app::{App, Slice, State, ToastKind};

impl State {
    /// Adds every agent of the team that is not on yours yet. What you already have, even changed, is left alone.
    pub fn hire_team(&mut self, team: &str) -> usize {
        let have: HashSet<String> = self.team.iter().map(|a| a.name.clone()).collect();
        let templates: Vec<AgentTemplate> = AgentTemplate::all(&self.templates)
            .into_iter()
            .filter(|t| t.team.as_deref() == Some(team) && !have.contains(&t.name))
            .collect();
        for t in &templates {
            let agent = t.agent(&self.r.agent_skills);
            self.add_agent(agent);
        }
        let made = templates.len();
        if made > 0 {
            let plural = if made == 1 { "" } else { "s" };
            self.toast(ToastKind::Success, format!("{team} team hired"), format!("{made} agent{plural} added. They are on the Team tab now."));
        }
        made
    }

    fn set_skill_pack_busy(&mut self, id: Option<String>) {
        self.skill_pack_busy = id;
        self.mark(Slice::Team);
    }
}

impl App {
    pub async fn rescan_skills(&self) {
        let (home, repo) = self.read(|s| (s.paths.home.clone(), s.r.url()));
        let found = tokio::task::spawn_blocking(move || AgentSkills::scan(&home, repo.as_deref())).await.unwrap_or_default();
        self.with(|s| {
            AgentRoster::set_skills(found.clone());
            s.r.agent_skills = found;
            s.mark(Slice::Team);
        });
    }

    /// Downloads a pack from its repository and adds the skills you don't have to `~/.claude/skills`. Instructions and notes only.
    pub async fn install_skill_pack(&self, id: &str) {
        let Some(pack) = [SkillPack::MARKETING].into_iter().find(|p| p.id == id) else { return };
        let go = self.with(|s| {
            if s.skill_pack_busy.is_some() {
                return false;
            }
            s.set_skill_pack_busy(Some(pack.id.to_string()));
            true
        });
        if !go {
            return;
        }
        let temp = std::env::temp_dir().join(format!("forkhand-pack-{}", uuid::Uuid::new_v4()));
        let target = temp.display().to_string();
        let clone = Shell::capture(
            "git",
            &["clone", "--depth", "1", "--quiet", pack.repo, &target],
            &std::env::temp_dir(),
            CaptureOptions::timeout(240),
        )
        .await;
        if clone.status != 0 {
            let why = if clone.stderr.is_empty() { "git clone failed".to_string() } else { clone.stderr.chars().take(160).collect() };
            self.with(|s| s.toast(ToastKind::Error, format!("Couldn't download {}", pack.name), why));
        } else {
            let (skills, have) = self.read(|s| {
                (s.paths.home.join(".claude/skills"), s.r.agent_skills.iter().map(|k| k.name.clone()).collect::<HashSet<_>>())
            });
            let plan = SkillPacks::plan(&temp, pack.folder, &have);
            let added = plan.install.iter().filter(|item| SkillPacks::install(item, &skills).is_ok()).count();
            let failed = plan.install.len() - added;
            self.rescan_skills().await;
            let mut detail = format!("{added} new skill{} in ~/.claude/skills", if added == 1 { "" } else { "s" });
            if !plan.present.is_empty() {
                detail += &format!(", {} you already had left alone", plan.present.len());
            }
            if failed > 0 {
                detail += &format!(", {failed} failed");
            }
            let kind = if failed == 0 { ToastKind::Success } else { ToastKind::Warning };
            self.with(|s| s.toast(kind, format!("{} added", pack.name), detail + "."));
        }
        let _ = std::fs::remove_dir_all(&temp);
        self.with(|s| s.set_skill_pack_busy(None));
    }
}
