//! Port of `SkillPacks.swift`.
//!
//! Links inside a pack are never followed: a pack is someone else's repository, and a link could point anywhere.

use std::collections::HashSet;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::agent_templates::AgentSkills;

/// A set of skills published in a git repository, which can be added to this computer's skills folder so agents can use
/// them.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SkillPack {
    pub id: &'static str,
    pub name: &'static str,
    pub summary: &'static str,
    /// The https address to clone.
    pub repo: &'static str,
    pub license: &'static str,
    /// Where the skills are inside the repository.
    pub folder: &'static str,
}

impl SkillPack {
    pub const MARKETING: SkillPack = SkillPack {
        id: "marketingskills",
        name: "Marketing skills",
        summary: "53 skills for conversion, copy, SEO, email, pricing, launches and growth, by Corey Haines.",
        repo: "https://github.com/coreyhaines31/marketingskills.git",
        license: "MIT",
        folder: "skills",
    };
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SkillItem {
    pub name: String,
    pub source: PathBuf,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Plan {
    pub install: Vec<SkillItem>,
    /// Already in your skills folder: left exactly as they are.
    pub present: Vec<String>,
    /// Folders that are not a skill of the shape agents expect (no SKILL.md, or a name that is not the folder's).
    pub ignored: Vec<String>,
}

pub struct SkillPacks;

fn file_type(path: &Path) -> Option<fs::FileType> {
    fs::symlink_metadata(path).ok().map(|m| m.file_type())
}

impl SkillPacks {
    /// Lower-case words joined by single hyphens, as skill folder names are. Anything else is refused, so a pack cannot
    /// write outside the skills folder.
    pub fn valid_name(name: &str) -> bool {
        name.len() <= 64
            && name.split('-').all(|word| !word.is_empty() && word.chars().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit()))
    }

    /// What adding a pack would do, from a copy of its repository.
    pub fn plan(repo_root: &Path, folder: &str, installed: &HashSet<String>) -> Plan {
        let mut plan = Plan::default();
        let dir = repo_root.join(folder);
        let mut names: Vec<String> = fs::read_dir(&dir)
            .into_iter()
            .flatten()
            .flatten()
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .collect();
        names.sort();
        for name in names {
            let skill = dir.join(&name);
            if !skill.is_dir() {
                continue;
            }
            let file = skill.join("SKILL.md");
            let is_plain = file_type(&skill).is_some_and(|t| t.is_dir()) && file_type(&file).is_some_and(|t| t.is_file());
            let named_right = is_plain
                && Self::valid_name(&name)
                && AgentSkills::read_head(&file).is_some_and(|text| AgentSkills::parse(&text, &name).0 == name);
            if !named_right {
                plan.ignored.push(name);
            } else if installed.contains(&name) {
                plan.present.push(name);
            } else {
                plan.install.push(SkillItem { name, source: skill });
            }
        }
        plan
    }

    /// Copies one skill: its SKILL.md and its `references` folder of notes. Scripts, assets and test files are left behind,
    /// because a skill is instructions and this does not bring anything an agent could run. Never replaces a skill that is
    /// already there.
    pub fn install(item: &SkillItem, skills_folder: &Path) -> io::Result<()> {
        if !Self::valid_name(&item.name) {
            return Ok(());
        }
        let target = skills_folder.join(&item.name);
        if fs::symlink_metadata(&target).is_ok() {
            return Ok(());
        }
        let instructions = item.source.join("SKILL.md");
        if !file_type(&instructions).is_some_and(|t| t.is_file()) {
            return Err(io::Error::new(io::ErrorKind::InvalidInput, "SKILL.md is not a plain file"));
        }
        fs::create_dir_all(&target)?;
        fs::copy(instructions, target.join("SKILL.md"))?;
        let notes = item.source.join("references");
        if file_type(&notes).is_some_and(|t| t.is_dir()) {
            Self::copy_notes(&notes, &target.join("references"))?;
        }
        Ok(())
    }

    /// Markdown and plain text only, no links followed.
    fn copy_notes(from: &Path, to: &Path) -> io::Result<()> {
        fs::create_dir_all(to)?;
        for entry in fs::read_dir(from)? {
            let entry = entry?;
            let (source, target) = (entry.path(), to.join(entry.file_name()));
            let kind = entry.file_type()?;
            if kind.is_symlink() {
                continue;
            }
            if kind.is_dir() {
                Self::copy_notes(&source, &target)?;
            } else if source.extension().is_some_and(|e| e.eq_ignore_ascii_case("md") || e.eq_ignore_ascii_case("txt")) {
                fs::copy(&source, &target)?;
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn skill(root: &Path, name: &str, front_name: &str, extras: &[(&str, &str)]) {
        let dir = root.join("skills").join(name);
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join("SKILL.md"), format!("---\nname: {front_name}\ndescription: x\n---\nDo it.\n")).unwrap();
        for (path, text) in extras {
            let file = dir.join(path);
            fs::create_dir_all(file.parent().unwrap()).unwrap();
            fs::write(file, text).unwrap();
        }
    }

    fn plan(root: &Path, installed: &[&str]) -> Plan {
        SkillPacks::plan(root, "skills", &installed.iter().map(|s| s.to_string()).collect())
    }

    fn names(plan: &Plan) -> Vec<&str> {
        plan.install.iter().map(|i| i.name.as_str()).collect()
    }

    #[test]
    fn a_pack_plan_separates_new_present_and_ignored() {
        let root = tempfile::tempdir().unwrap();
        let root = root.path();
        for (name, front) in [("cro", "cro"), ("emails", "emails"), ("Bad_Name", "Bad_Name"), ("wrong-name", "other")] {
            skill(root, name, front, &[]);
        }
        let p = plan(root, &["emails"]);
        assert_eq!(names(&p), ["cro"]);
        assert_eq!(p.present, ["emails"]);
        assert_eq!(p.ignored, ["Bad_Name", "wrong-name"]);
    }

    #[test]
    fn installing_copies_instructions_and_notes_but_nothing_runnable() {
        let (root, home) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
        skill(
            root.path(),
            "tracking",
            "tracking",
            &[
                ("references/google.md", "notes"),
                ("references/img.png", "x"),
                ("scripts/run.py", "print()"),
                ("assets/a.js", "1"),
                ("evals/e.json", "{}"),
            ],
        );
        let item = plan(root.path(), &[]).install.remove(0);
        SkillPacks::install(&item, home.path()).unwrap();
        let base = home.path().join("tracking");
        assert!(base.join("SKILL.md").exists());
        assert!(base.join("references/google.md").exists());
        for left_behind in ["references/img.png", "scripts", "assets", "evals"] {
            assert!(!base.join(left_behind).exists(), "{left_behind}");
        }
    }

    #[test]
    fn installing_never_replaces_a_skill_you_have() {
        let (root, home) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
        skill(root.path(), "cro", "cro", &[]);
        let mine = home.path().join("cro");
        fs::create_dir_all(&mine).unwrap();
        fs::write(mine.join("SKILL.md"), "mine").unwrap();
        let item = SkillItem { name: "cro".into(), source: root.path().join("skills/cro") };
        SkillPacks::install(&item, home.path()).unwrap();
        assert_eq!(fs::read_to_string(mine.join("SKILL.md")).unwrap(), "mine");
    }

    #[test]
    fn a_pack_cannot_name_a_folder_outside_the_skills_folder() {
        assert!(!SkillPacks::valid_name("../evil"));
        assert!(!SkillPacks::valid_name("a/b"));
        assert!(!SkillPacks::valid_name(""));
        assert!(SkillPacks::valid_name("ai-seo"));
    }

    #[test]
    fn a_skill_whose_first_bytes_end_mid_character_is_still_read() {
        let root = tempfile::tempdir().unwrap();
        let dir = root.path().join("skills/long-one");
        fs::create_dir_all(&dir).unwrap();
        // Front matter, then text that puts a three-byte character across the 4000th byte.
        let text = format!("---\nname: long-one\ndescription: x\n---\n{}\u{2014}\u{2014}\u{2014}\n", "a".repeat(4000 - 80));
        fs::write(dir.join("SKILL.md"), text).unwrap();
        assert_eq!(names(&plan(root.path(), &[])), ["long-one"]);
        assert_eq!(AgentSkills::scan(&root.path().join("none"), None).len(), 0);
    }
}
