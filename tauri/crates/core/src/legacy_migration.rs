//! Port of `LegacyMigration.swift`. The app used to be called Better Git. Its saved data lived in `Application Support/BetterGit` and
//! its settings under the bundle id `co.architect.bettergit`; both are carried over once, so a rename doesn't look like a wiped install.
//!
//! `UserDefaults` becomes a [`Settings`] map, with the same keys; the app decides where it is stored.

use std::path::{Path, PathBuf};

use serde_json::{Map, Value};

pub const OLD_FOLDER: &str = "BetterGit";
pub const NEW_FOLDER: &str = "forkhand";
pub const OLD_BUNDLE_ID: &str = "co.architect.bettergit";

pub type Settings = Map<String, Value>;

/// Where the app keeps its data: `Application Support/forkhand` on macOS (shared with the Swift app), `%APPDATA%\forkhand` on Windows,
/// `$XDG_DATA_HOME/forkhand` on Linux.
pub fn support_dir() -> Option<PathBuf> {
    dirs::data_dir().map(|d| d.join(NEW_FOLDER))
}

/// Moves `BetterGit` to `forkhand` inside `base` (Application Support). Does nothing when there is no old folder, or the new one already
/// exists, so it never overwrites anything the app has saved since. Returns whether it moved.
pub fn move_support_folder(base: &Path) -> bool {
    let (old, new) = (base.join(OLD_FOLDER), base.join(NEW_FOLDER));
    old.is_dir() && !new.exists() && std::fs::rename(old, new).is_ok()
}

/// Copies each setting from the old app's settings into `settings`, except the ones already set there. Returns how many it copied.
pub fn copy_settings(old: Option<&Settings>, settings: &mut Settings) -> usize {
    let mut n = 0;
    for (key, value) in old.into_iter().flatten() {
        if !settings.contains_key(key) {
            settings.insert(key.clone(), value.clone());
            n += 1;
        }
    }
    n
}

/// The forkhand look became the default theme. Someone still on the old default (GitHub Dark Default, or no choice saved) moves to it
/// once; anyone who picked another theme keeps it. Returns whether it changed the theme.
pub fn adopt_forkhand_theme(settings: &mut Settings) -> bool {
    let flag = "forkhandThemeAdopted";
    if settings.get(flag).and_then(Value::as_bool) == Some(true) {
        return false;
    }
    settings.insert(flag.into(), true.into());
    if !matches!(settings.get("appTheme").and_then(Value::as_str), None | Some("darkDefault")) {
        return false;
    }
    settings.insert("appTheme".into(), "forkhandDark".into());
    true
}

/// The default became white. Someone on the old dark default (or no choice saved) moves to it once; any other choice is kept.
pub fn adopt_light_theme(settings: &mut Settings) -> bool {
    let flag = "lightThemeAdopted";
    if settings.get(flag).and_then(Value::as_bool) == Some(true) {
        return false;
    }
    settings.insert(flag.into(), true.into());
    if !matches!(settings.get("appTheme").and_then(Value::as_str), None | Some("forkhandDark")) {
        return false;
    }
    settings.insert("appTheme".into(), "forkhandLight".into());
    true
}

/// Every step, once per launch. `base` is the platform data directory, `old` the old app's settings if they could be read.
/// Cheap when there is nothing to do.
pub fn run(base: Option<&Path>, old: Option<&Settings>, settings: &mut Settings) {
    if let Some(base) = base {
        move_support_folder(base);
    }
    let flag = "legacySettingsCopied";
    if settings.get(flag).and_then(Value::as_bool) != Some(true) {
        copy_settings(old, settings);
        settings.insert(flag.into(), true.into());
    }
    adopt_forkhand_theme(settings);
    adopt_light_theme(settings);
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    fn settings(value: Value) -> Settings {
        value.as_object().unwrap().clone()
    }

    #[test]
    fn moves_the_old_folder_once() {
        let base = tempfile::tempdir().unwrap();
        let old = base.path().join("BetterGit/chats");
        fs::create_dir_all(&old).unwrap();
        fs::write(old.join("a.json"), "kept").unwrap();

        assert!(move_support_folder(base.path()));
        assert_eq!(fs::read_to_string(base.path().join("forkhand/chats/a.json")).unwrap(), "kept");
        assert!(!base.path().join("BetterGit").exists());
        assert!(!move_support_folder(base.path()), "nothing left to move");
    }

    #[test]
    fn never_overwrites_the_new_folder() {
        let base = tempfile::tempdir().unwrap();
        fs::create_dir_all(base.path().join("BetterGit")).unwrap();
        fs::create_dir_all(base.path().join("forkhand")).unwrap();
        fs::write(base.path().join("forkhand/x.txt"), "new").unwrap();

        assert!(!move_support_folder(base.path()));
        assert!(base.path().join("BetterGit").exists(), "the old data is left where it is");
        assert_eq!(fs::read_to_string(base.path().join("forkhand/x.txt")).unwrap(), "new");
    }

    #[test]
    fn copies_settings_but_keeps_the_ones_already_set() {
        let mut defaults = settings(serde_json::json!({"appTheme": "dark"}));
        let old = settings(serde_json::json!({"appTheme": "light", "textScale": 1.2, "liveSync": false}));
        assert_eq!(copy_settings(Some(&old), &mut defaults), 2);
        assert_eq!(defaults["appTheme"], "dark");
        assert_eq!(defaults["textScale"], 1.2);
        assert_eq!(copy_settings(None, &mut defaults), 0);
    }

    #[test]
    fn white_replaces_only_the_dark_default_and_only_once() {
        let run = |saved: &str| {
            let mut d = settings(serde_json::json!({ "appTheme": saved }));
            let changed = adopt_light_theme(&mut d);
            assert!(!adopt_light_theme(&mut d), "only once");
            (changed, d["appTheme"].as_str().unwrap().to_string())
        };
        assert_eq!(run("forkhandDark").1, "forkhandLight");
        assert_eq!(run("darkDimmed").1, "darkDimmed");
    }

    #[test]
    fn the_forkhand_theme_replaces_only_the_old_default() {
        let run = |saved: Option<&str>| {
            let mut d = Settings::new();
            if let Some(saved) = saved {
                d.insert("appTheme".into(), saved.into());
            }
            let changed = adopt_forkhand_theme(&mut d);
            assert!(!adopt_forkhand_theme(&mut d), "only once");
            (changed, d.get("appTheme").and_then(Value::as_str).map(String::from))
        };
        assert_eq!(run(Some("darkDefault")).1.as_deref(), Some("forkhandDark"));
        assert_eq!(run(None).1.as_deref(), Some("forkhandDark"));
        assert_eq!(run(Some("darkDimmed")).1.as_deref(), Some("darkDimmed"), "an explicit choice is kept");
        assert!(!run(Some("lightDefault")).0);
    }
}
