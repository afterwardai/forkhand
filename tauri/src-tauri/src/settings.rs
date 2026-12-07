//! The app's settings: `UserDefaults` as one JSON file with the same keys. Values Swift stored as encoded `Data` (model lists,
//! line notes, readiness history) are kept here as the JSON inside them, in the same shape.
//!
//! On the first launch on macOS the Swift app's settings are read with `defaults export`, which only reads.

use std::path::{Path, PathBuf};

use forkhand_core::legacy_migration::{self, Settings as Map};
use serde_json::Value;

pub const SWIFT_BUNDLE_ID: &str = "co.architect.forkhand";

#[derive(Debug, Default)]
pub struct Settings {
    pub map: Map,
    path: PathBuf,
}

impl Settings {
    pub fn load(path: PathBuf) -> Self {
        let map = std::fs::read(&path).ok().and_then(|d| serde_json::from_slice(&d).ok()).unwrap_or_default();
        Self { map, path }
    }

    pub fn save(&self) {
        if let Ok(data) = serde_json::to_vec_pretty(&self.map) {
            let _ = forkhand_core::swift_json::write_atomic(&self.path, &data);
        }
    }

    pub fn get(&self, key: &str) -> Option<&Value> {
        self.map.get(key)
    }
    pub fn str(&self, key: &str) -> Option<&str> {
        self.get(key).and_then(Value::as_str)
    }
    pub fn string(&self, key: &str, default: &str) -> String {
        self.str(key).unwrap_or(default).to_string()
    }
    pub fn bool(&self, key: &str, default: bool) -> bool {
        self.get(key).and_then(|v| v.as_bool().or_else(|| v.as_i64().map(|n| n != 0))).unwrap_or(default)
    }
    pub fn int(&self, key: &str, default: i64) -> i64 {
        self.get(key).and_then(|v| v.as_i64().or_else(|| v.as_f64().map(|f| f as i64))).unwrap_or(default)
    }
    pub fn float(&self, key: &str, default: f64) -> f64 {
        self.get(key).and_then(Value::as_f64).unwrap_or(default)
    }
    pub fn strings(&self, key: &str) -> Vec<String> {
        self.get(key)
            .and_then(Value::as_array)
            .map(|a| a.iter().filter_map(|v| v.as_str().map(str::to_string)).collect())
            .unwrap_or_default()
    }
    pub fn decode<T: serde::de::DeserializeOwned>(&self, key: &str) -> Option<T> {
        self.get(key).and_then(|v| serde_json::from_value(v.clone()).ok())
    }

    /// `null` removes the key.
    pub fn set(&mut self, key: &str, value: impl Into<Value>) {
        let value = value.into();
        if value.is_null() {
            self.map.remove(key);
        } else {
            self.map.insert(key.to_string(), value);
        }
        self.save();
    }

    /// Once per install: the Swift app's settings (and, behind them, Better Git's) are copied for every key not already set here.
    pub fn import_swift(&mut self, base: Option<&Path>, current: Option<Map>, legacy: Option<Map>) {
        const FLAG: &str = "swiftSettingsImported";
        if !self.bool(FLAG, false) {
            legacy_migration::copy_settings(current.as_ref(), &mut self.map);
            self.map.insert(FLAG.into(), true.into());
        }
        legacy_migration::run(base, legacy.as_ref(), &mut self.map);
        self.save();
    }
}

/// One of the Swift app's preference domains, or `None` when there is none (or this isn't macOS).
pub fn swift_defaults(domain: &str) -> Option<Map> {
    #[cfg(target_os = "macos")]
    {
        let out = std::process::Command::new("/usr/bin/defaults").args(["export", domain, "-"]).output().ok()?;
        if !out.status.success() {
            return None;
        }
        parse_plist(&out.stdout).filter(|m| !m.is_empty())
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = domain;
        None
    }
}

#[cfg(target_os = "macos")]
pub fn parse_plist(data: &[u8]) -> Option<Map> {
    let value = plist::Value::from_reader(std::io::Cursor::new(data)).ok()?;
    let dict = value.into_dictionary()?;
    Some(dict.into_iter().filter_map(|(k, v)| json_of(v).map(|v| (k, v))).collect())
}

#[cfg(target_os = "macos")]
fn json_of(value: plist::Value) -> Option<Value> {
    use plist::Value as P;
    Some(match value {
        P::Boolean(b) => b.into(),
        P::Integer(i) => i.as_signed().map(Value::from).or_else(|| i.as_unsigned().map(Value::from))?,
        P::Real(f) => f.into(),
        P::String(s) => s.into(),
        P::Array(a) => Value::Array(a.into_iter().filter_map(json_of).collect()),
        P::Dictionary(d) => Value::Object(d.into_iter().filter_map(|(k, v)| json_of(v).map(|v| (k, v))).collect()),
        // `Data` the Swift app wrote with `JSONEncoder`. Anything else (window frames, bookmarks) is of no use here.
        P::Data(d) => serde_json::from_slice(&d).ok()?,
        _ => return None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn imports_once_and_keeps_what_is_already_set() {
        let dir = tempfile::tempdir().unwrap();
        let mut s = Settings::load(dir.path().join("s.json"));
        s.set("textScale", 1.2);
        let current = json!({"textScale": 0.9, "appTheme": "forkhandLight", "agentYolo": true}).as_object().unwrap().clone();
        let old = json!({"appTheme": "darkDimmed", "scanModel": "x"}).as_object().unwrap().clone();
        s.import_swift(None, Some(current), Some(old));
        assert_eq!(s.float("textScale", 0.0), 1.2);
        assert_eq!(s.str("appTheme"), Some("forkhandLight"), "the current app wins over Better Git");
        assert!(s.bool("agentYolo", false));
        assert_eq!(s.str("scanModel"), Some("x"));

        let mut again = Settings::load(dir.path().join("s.json"));
        again.set("agentYolo", Value::Null);
        again.import_swift(None, Some(json!({"agentYolo": true}).as_object().unwrap().clone()), None);
        assert!(!again.bool("agentYolo", false), "a second launch does not import again");
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn reads_a_plist_with_json_data() {
        let xml = br#"<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>
            <key>liveSync</key><false/>
            <key>recentRepos</key><array><string>/a</string></array>
            <key>lineNotes.v1</key><data>W3sibGluZSI6M31d</data>
            <key>NSWindow Frame</key><data>AAEC</data>
        </dict></plist>"#;
        let m = parse_plist(xml).unwrap();
        assert_eq!(m["liveSync"], json!(false));
        assert_eq!(m["recentRepos"], json!(["/a"]));
        assert_eq!(m["lineNotes.v1"], json!([{"line": 3}]));
        assert!(!m.contains_key("NSWindow Frame"));
    }
}
