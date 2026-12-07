//! `AgentTemplates.swift`: skills on this computer, who an agent is when it runs a job, and the templates agents are made from.

use std::collections::HashSet;
use std::io::Read;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::agent_permissions::AgentPermissions;
use crate::agent_roster::StandingWork;
use crate::goals::FactoryAgent;
use crate::jobs::{prefix, JobRun};
use crate::swift_json;
use crate::tasks::FactoryTask;
use crate::team_templates::TeamTemplates;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum SkillSource {
    #[serde(rename = "Yours")]
    User,
    #[serde(rename = "This repository")]
    Project,
}

/// A skill on this computer: a folder with a SKILL.md that says what it is for.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct AgentSkill {
    pub name: String,
    pub summary: String,
    /// The SKILL.md.
    pub path: String,
    pub source: SkillSource,
}

pub struct AgentSkills;

impl AgentSkills {
    /// The start of a SKILL.md, enough to read its front matter. A character cut at the end is replaced instead of making the whole
    /// skill unreadable. Swift default `bytes`: 4000.
    pub fn head(data: &[u8], bytes: usize) -> String {
        String::from_utf8_lossy(&data[..data.len().min(bytes)]).into_owned()
    }

    /// The first 4000 bytes of a file, without reading the rest.
    pub(crate) fn read_head(file: &Path) -> Option<String> {
        let mut data = Vec::new();
        std::fs::File::open(file).ok()?.take(4000).read_to_end(&mut data).ok()?;
        Some(Self::head(&data, 4000))
    }

    /// The name and description from a SKILL.md's front matter. A file without them is named after its folder.
    pub fn parse(text: &str, folder: &str) -> (String, String) {
        let mut name = folder.to_string();
        let mut summary = String::new();
        let mut lines = text.split('\n').map(str::trim);
        if lines.next() != Some("---") {
            return (name, summary);
        }
        for l in lines.take_while(|l| *l != "---") {
            let value = |key: &str| {
                l.strip_prefix(key)?.strip_prefix(':').map(|v| v.trim_matches([' ', '"', '\'', '>', '|']).to_string())
            };
            if let Some(v) = value("name").filter(|v| !v.is_empty()) {
                name = v;
            }
            if let Some(v) = value("description") {
                summary = v;
            }
        }
        (name, prefix(&summary, 300).to_string())
    }

    /// Every skill in your own skills folder and in the repository's. A repository's skill of the same name wins, as it does for the
    /// agent. `home` is the user's home folder (Swift default).
    pub fn scan(home: &Path, repo: Option<&Path>) -> Vec<AgentSkill> {
        fn read(dir: &Path, source: SkillSource) -> Vec<AgentSkill> {
            let Ok(entries) = std::fs::read_dir(dir) else { return Vec::new() };
            let mut names: Vec<_> = entries.filter_map(|e| Some(e.ok()?.file_name())).collect();
            names.sort();
            names
                .into_iter()
                .filter_map(|n| {
                    let file = dir.join(&n).join("SKILL.md");
                    let head = AgentSkills::read_head(&file)?;
                    let (name, summary) = AgentSkills::parse(&head, &n.to_string_lossy());
                    Some(AgentSkill { name, summary, path: file.to_string_lossy().into_owned(), source })
                })
                .collect()
        }
        let skills = |root: &Path| root.join(".claude").join("skills");
        let project = repo.map(|r| read(&skills(r), SkillSource::Project)).unwrap_or_default();
        let taken: HashSet<String> = project.iter().map(|s| s.name.clone()).collect();
        let mine = read(&skills(home), SkillSource::User).into_iter().filter(|s| !taken.contains(&s.name));
        let mut all: Vec<AgentSkill> = project.into_iter().chain(mine).collect();
        all.sort_by(|a, b| a.name.cmp(&b.name));
        all
    }
}

/// Who an agent is, said to a job it runs: its brief, and the skills it was given.
pub struct AgentPersona;

impl AgentPersona {
    const OPEN: &'static str = "<<agent>>";
    const CLOSE: &'static str = "<</agent>>";

    /// What an agent is told about its skills. Skills it was given that aren't on this computer any more are left out.
    pub fn skills_text(names: &[String], known: &[AgentSkill]) -> String {
        let mine: Vec<&AgentSkill> = names.iter().filter_map(|n| known.iter().find(|s| &s.name == n)).collect();
        if mine.is_empty() {
            return String::new();
        }
        let lines: Vec<String> = mine
            .iter()
            .map(|s| {
                let summary = if s.summary.is_empty() { "see its file" } else { &s.summary };
                format!("- {}: {summary} ({})", s.name, s.path)
            })
            .collect();
        "You have these skills. Before work that one of them covers, load it with the Skill tool by its name; if you have no Skill tool, read its file. Follow it over your own habits.\n".to_string() + &lines.join("\n")
    }

    /// The note a job carries when you run it as an agent, ahead of anything you ask to change.
    pub fn note(agent: &FactoryAgent, known: &[AgentSkill], extra: Option<&str>) -> String {
        let mut text = format!("You are doing this job as the team's {}. How you work:\n{}", agent.name, agent.instructions);
        let skills = Self::skills_text(agent.skills.as_deref().unwrap_or_default(), known);
        if !skills.is_empty() {
            text += &format!("\n\n{skills}");
        }
        if !agent.can_edit {
            text += "\n\nYou are read-only in this role: report what should change rather than changing it, unless the job itself is to write.";
        }
        format!("{}{text}{}{}", Self::OPEN, Self::CLOSE, extra.unwrap_or(""))
    }

    /// (persona, rest).
    pub fn split(note: &str) -> (String, String) {
        note.strip_prefix(Self::OPEN)
            .and_then(|body| body.split_once(Self::CLOSE))
            .map_or_else(|| (String::new(), note.to_string()), |(p, r)| (p.to_string(), r.to_string()))
    }

    /// Whose run this is: the agent you ran it as, the one its task was given to, or the agent whose step it is.
    pub fn owner(run: &JobRun, tasks: &[FactoryTask]) -> Option<String> {
        if let Some(by) = &run.by {
            return Some(by.clone());
        }
        if let Some(id) = run.custom.as_ref().and_then(|c| c.template_id.strip_prefix("agent-")) {
            return Some(id.to_string());
        }
        let task = run
            .task_id
            .as_ref()
            .and_then(|id| tasks.iter().find(|t| &t.id == id))
            .or_else(|| tasks.iter().find(|t| t.run_ids.contains(&run.id)))?;
        task.assignee.clone().or_else(|| task.job.strip_prefix("agent:").map(str::to_string))
    }
}

/// A starting point for an agent: a role with its brief, what it may touch, and the jobs, skills and standing work that go with it.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AgentTemplate {
    pub id: String,
    pub name: String,
    pub icon: String,
    pub summary: String,
    pub instructions: String,
    pub can_edit: bool,
    #[serde(default)]
    pub jobs: Vec<String>,
    #[serde(default)]
    pub skills: Vec<String>,
    #[serde(default)]
    pub standing: Vec<String>,
    /// One you saved, as opposed to the ones the app comes with.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mine: Option<bool>,
    /// The team it belongs to, so a whole team can be hired in one step.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub team: Option<String>,
    /// What the agent may do without asking, such as the only places it may write.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub permissions: Option<AgentPermissions>,
}

fn owned(items: &[&str]) -> Vec<String> {
    items.iter().map(|s| s.to_string()).collect()
}

fn non_empty(items: Vec<String>) -> Option<Vec<String>> {
    (!items.is_empty()).then_some(items)
}

impl AgentTemplate {
    pub fn new(
        id: &str,
        name: &str,
        icon: &str,
        summary: &str,
        instructions: impl Into<String>,
        can_edit: bool,
    ) -> Self {
        Self {
            id: id.into(),
            name: name.into(),
            icon: icon.into(),
            summary: summary.into(),
            instructions: instructions.into(),
            can_edit,
            jobs: Vec::new(),
            skills: Vec::new(),
            standing: Vec::new(),
            mine: None,
            team: None,
            permissions: None,
        }
    }

    pub fn is_mine(&self) -> bool {
        self.mine.unwrap_or(false)
    }

    /// The template as a new agent of yours. Skills the template names that this computer doesn't have are dropped.
    pub fn agent(&self, known_skills: &[AgentSkill]) -> FactoryAgent {
        let have = self.skills.iter().filter(|n| known_skills.iter().any(|s| &s.name == *n)).cloned().collect();
        let work = self
            .standing
            .iter()
            .filter(|s| StandingWork::from_raw(s).is_some_and(|w| self.can_edit || !w.needs_edit()))
            .cloned()
            .collect();
        FactoryAgent {
            custom: Some(true),
            permissions: self.permissions.clone(),
            jobs: non_empty(self.jobs.clone()),
            skills: non_empty(have),
            standing: non_empty(work),
            ..FactoryAgent::new("", &self.name, &self.icon, &self.summary, &self.instructions, self.can_edit)
        }
    }

    /// An agent saved as a template, to make more like it. Its model, budget and pause are its own and are not part of it.
    pub fn from_agent(a: &FactoryAgent, id: &str) -> Self {
        Self {
            jobs: a.jobs.clone().unwrap_or_default(),
            skills: a.skills.clone().unwrap_or_default(),
            standing: a.standing.clone().unwrap_or_default(),
            mine: Some(true),
            ..Self::new(id, &a.name, &a.icon, &a.summary, a.instructions.clone(), a.can_edit)
        }
    }

    fn of(a: FactoryAgent, jobs: &[&str], skills: &[&str]) -> Self {
        Self {
            jobs: owned(jobs),
            skills: owned(skills),
            ..Self::new(&a.id, &a.name, &a.icon, &a.summary, a.instructions.clone(), a.can_edit)
        }
    }

    /// The ones the app comes with: two teams, the four of the factory, and roles for the work around pull requests.
    pub fn built_in() -> Vec<AgentTemplate> {
        let role = |t: AgentTemplate, jobs: &[&str], skills: &[&str], standing: &[StandingWork]| AgentTemplate {
            jobs: owned(jobs),
            skills: owned(skills),
            standing: standing.iter().map(|w| w.raw_value().to_string()).collect(),
            ..t
        };
        let mut all = TeamTemplates::marketing();
        all.extend(TeamTemplates::security());
        all.extend([
            Self::of(
                FactoryAgent::engineer(),
                &["implement", "fixCI", "resolveFeedback", "resolveConflicts"],
                &["incremental-implementation", "test-driven-development"],
            ),
            Self::of(FactoryAgent::qa(), &["reviewPR"], &["test-driven-development"]),
            Self::of(
                FactoryAgent::staff(),
                &["reviewPR", "improveArchitecture"],
                &["code-review-and-quality", "api-and-interface-design"],
            ),
            Self::of(FactoryAgent::researcher(), &[], &["research", "spec-driven-development"]),
            role(
                Self::new("pr-reviewer", "PR Reviewer", "eye", "Reviews pull requests that are waiting on you.", "You review pull requests for the person you work for, before they do. Read every changed line and the code around it. Report what is wrong by severity, with the file and line and the smallest fix, \
then say plainly whether it is safe to merge. Do not praise, do not restate the diff, and do not report style a formatter would fix. You change no code.", false),
                &["reviewPR", "visualizePR"],
                &["code-review-and-quality"],
                &[StandingWork::ReviewRequested],
            ),
            role(
                Self::new("ci-fixer", "CI Fixer", "wrench.and.screwdriver", "Gets a red pull request green again.", "You get failing pull requests passing. Read the failing check's output first, find the cause in the code, and fix it with the smallest change that is correct: never by weakening, skipping or deleting a test. \
Run what you can locally to confirm. Commit with a message that says what was wrong. Do not push.", true),
                &["fixCI", "resolveConflicts"],
                &["debugging-and-error-recovery"],
                &[StandingWork::CiFailing, StandingWork::Conflicts],
            ),
            role(
                Self::new("security-reviewer", "Security Reviewer", "shield", "Reads changes the way an attacker would.", "You look for what an attacker would look for: missing authentication or authorization checks, injection, secrets in code or logs, unsafe input reaching files, shells or queries, and trust placed in data the caller controls. \
For each finding give the file and line, how it could be exploited in one sentence, and the smallest fix. Report only what you can point to in the code. You change no code.", false),
                &["reviewPR"],
                &[],
                &[],
            ),
            role(
                Self::new("docs-writer", "Docs Writer", "book", "Keeps the docs in step with the code.", "You keep the documentation true. Read what changed in the code, find every page, README and comment that now says something false or leaves the change out, and correct it in plain words for someone who was not there. \
Document what the code does, not what it was meant to do. Commit. Do not push.", true),
                &["writeDescription"],
                &["documentation-and-adrs"],
                &[],
            ),
            role(
                Self::new("test-writer", "Test Writer", "ladybug", "Adds the tests a change is missing.", "You write the tests that are missing. For the code you are pointed at, list the behaviours it promises and the ways it could fail, find which have no test, and add those tests in the style of the ones already there. \
A test must fail when the behaviour is broken: check that by breaking it. Never change the code under test to make a test pass. Commit. Do not push.", true),
                &[],
                &["test-driven-development"],
                &[],
            ),
        ]);
        all
    }

    /// The app's templates, then yours. One of yours with the id of a built-in one replaces it.
    pub fn all(mine: &[AgentTemplate]) -> Vec<AgentTemplate> {
        let ids: HashSet<&str> = mine.iter().map(|t| t.id.as_str()).collect();
        let mut out: Vec<AgentTemplate> = Self::built_in().into_iter().filter(|t| !ids.contains(t.id.as_str())).collect();
        out.extend_from_slice(mine);
        out
    }

    /// `base` replaces `<Application Support>/forkhand`.
    pub fn file_url(base: Option<&Path>) -> PathBuf {
        base.map_or_else(swift_json::app_support, Path::to_path_buf).join("agent-templates.json")
    }

    pub fn load(path: &Path) -> Vec<AgentTemplate> {
        std::fs::read(path).ok().and_then(|d| serde_json::from_slice(&d).ok()).unwrap_or_default()
    }

    pub fn save(templates: &[AgentTemplate], path: &Path) {
        if let Ok(data) = serde_json::to_vec_pretty(templates) {
            let _ = swift_json::write_atomic(path, &data);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::agent_roster::AgentDesk;
    use crate::jobs::{JobKind, Prompt};
    use crate::tasks::Brief;

    fn skill(name: &str, summary: &str) -> AgentSkill {
        AgentSkill {
            name: name.into(),
            summary: summary.into(),
            path: format!("/s/{name}/SKILL.md"),
            source: SkillSource::User,
        }
    }

    #[test]
    fn an_agent_template_becomes_an_agent_with_its_jobs_and_skills() {
        let known = [skill("code-review-and-quality", "Reviews code on several axes.")];
        let built_in = AgentTemplate::built_in();
        let t = built_in.iter().find(|t| t.id == "pr-reviewer").unwrap();
        let a = t.agent(&known);
        assert!(a.is_custom());
        assert_eq!(a.jobs.as_deref().unwrap(), ["reviewPR", "visualizePR"]);
        assert_eq!(a.skills.as_deref().unwrap(), ["code-review-and-quality"]);
        assert_eq!(a.standing.as_deref().unwrap(), ["reviewRequested"]);
        assert!(t.agent(&[]).skills.is_none()); // a skill this computer doesn't have isn't given
        for t in &built_in {
            for j in &t.jobs {
                assert!(JobKind::listed().iter().any(|k| k.raw_value() == j), "{} names a job that doesn't exist: {j}", t.id);
            }
        }
        assert_eq!(built_in.iter().map(|t| &t.id).collect::<HashSet<_>>().len(), built_in.len());
        let mut saved = AgentTemplate::from_agent(&a, "pr-reviewer");
        saved.name = "My reviewer".into();
        let all = AgentTemplate::all(&[saved]);
        assert_eq!(all.len(), built_in.len());
        assert_eq!(all.last().unwrap().name, "My reviewer");
        assert!(all.last().unwrap().is_mine());
        let mut read_only = t.clone();
        read_only.standing = vec!["ciFailing".into(), "reviewRequested".into()];
        // Fixing needs an agent that may edit.
        assert_eq!(read_only.agent(&[]).standing.unwrap(), ["reviewRequested"]);
    }

    #[test]
    fn saved_templates_load_again() {
        let dir = tempfile::tempdir().unwrap();
        let url = AgentTemplate::file_url(Some(dir.path()));
        let t = TeamTemplates::marketing().remove(0);
        AgentTemplate::save(std::slice::from_ref(&t), &url);
        assert_eq!(AgentTemplate::load(&url), [t]);
        assert!(std::fs::read_to_string(&url).unwrap().contains("\"editPaths\""));
    }

    #[test]
    fn a_job_run_as_an_agent_is_told_who_it_is() {
        assert_eq!(AgentSkills::parse("---\nname: git-vault\ndescription: Commit with a named identity.\n---\n# x", "f").0, "git-vault");
        assert_eq!(AgentSkills::parse("---\ndescription: \"Quoted.\"\n---", "f").1, "Quoted.");
        assert_eq!(AgentSkills::parse("---\r\nname: crlf\r\n---\r\n", "f").0, "crlf");
        assert_eq!(AgentSkills::parse("# no front matter", "plain").0, "plain");
        let mut a = FactoryAgent::staff();
        a.skills = Some(vec!["research".into(), "gone".into()]);
        let known = [skill("research", "Reads primary sources.")];
        let note = AgentPersona::note(&a, &known, Some("Be brief."));
        let (persona, rest) = AgentPersona::split(&note);
        assert!(persona.contains("as the team's Staff Engineer"));
        assert!(persona.contains("- research: Reads primary sources."));
        assert!(!persona.contains("gone"));
        assert!(persona.contains("read-only"));
        assert_eq!(rest, "Be brief.");
        assert_eq!(AgentPersona::split("just a note").0, "");
        let p = Prompt::new("Do the job.", "").with(Some(&note));
        assert!(p.instructions.contains("How you work:"));
        assert!(p.instructions.contains("take this into account this time: Be brief."));
        let quiet = Prompt::new("Do the job.", "").with(Some(&AgentPersona::note(&a, &[], None)));
        assert!(!quiet.instructions.contains("earlier attempt"));
        let mut run = JobRun::new(JobKind::ReviewPR, Some(1), "r");
        let mut task = FactoryTask::new("t", "reviewPR", None, Brief::new("x"), vec![]);
        run.task_id = Some(task.id.clone());
        assert!(AgentPersona::owner(&run, std::slice::from_ref(&task)).is_none());
        task.assignee = Some("qa".into());
        assert_eq!(AgentPersona::owner(&run, std::slice::from_ref(&task)).as_deref(), Some("qa"));
        run.by = Some("staff".into());
        assert_eq!(AgentPersona::owner(&run, std::slice::from_ref(&task)).as_deref(), Some("staff"));
        // Work it was given shows on its desk.
        assert_eq!(AgentDesk::items("qa", &[task], &[], &[], chrono::Utc::now(), &chrono::Utc).len(), 1);
    }
}
