//! Crash reports that stay on this computer (`Diagnostics.swift`). Nothing is sent anywhere.
//!
//! The Swift app caught Objective-C exceptions and read MetricKit's reports. Here a panic is written the moment it happens; a hard
//! crash is left to the system's own reporter, whose folder "Show Crash Reports" opens when this one is empty.

use std::{
    path::{Path, PathBuf},
    time::SystemTime,
};

use chrono::{SecondsFormat, Utc};
use forkhand_core::app_info::{self, BundleInfo};

pub fn bundle_info() -> BundleInfo {
    BundleInfo {
        version: Some(env!("CARGO_PKG_VERSION").into()),
        build: None,
        identifier: Some("co.architect.forkhand.tauri".into()),
    }
}

pub fn install(folder: PathBuf) {
    let before = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |info| {
        let trace = std::backtrace::Backtrace::force_capture();
        let text = format!("{}\n{info}\n\n{trace}", app_info::title(Some(&bundle_info())));
        save(&folder, &text, "panic", "txt");
        before(info);
    }));
}

pub fn save(folder: &Path, text: &str, prefix: &str, ext: &str) {
    let _ = std::fs::create_dir_all(folder);
    let stamp = Utc::now().to_rfc3339_opts(SecondsFormat::Secs, true).replace(':', "-");
    let _ = std::fs::write(folder.join(format!("{prefix}-{stamp}.{ext}")), text);
    // The 20 newest files stay.
    for name in recent(folder, usize::MAX).into_iter().skip(20) {
        let _ = std::fs::remove_file(folder.join(name));
    }
}

/// The saved files, newest first.
pub fn recent(folder: &Path, limit: usize) -> Vec<String> {
    let mut dated: Vec<(SystemTime, String)> = std::fs::read_dir(folder)
        .map(|d| {
            d.flatten()
                .map(|e| {
                    let when = e.metadata().and_then(|m| m.modified()).unwrap_or(SystemTime::UNIX_EPOCH);
                    (when, e.file_name().to_string_lossy().into_owned())
                })
                .collect()
        })
        .unwrap_or_default();
    dated.sort_by(|a, b| b.cmp(a));
    dated.into_iter().take(limit).map(|(_, n)| n).collect()
}

pub fn text(folder: &Path) -> String {
    app_info::diagnostics(Some(&bundle_info()), &app_info::os_version(), &app_info::machine(), &recent(folder, 5))
}

/// This folder when it has something, else the system's own crash reports where there is such a folder.
pub fn reports_folder(folder: &Path, home: &Path) -> PathBuf {
    let _ = std::fs::create_dir_all(folder);
    let system = if cfg!(target_os = "macos") {
        Some(home.join("Library/Logs/DiagnosticReports"))
    } else if cfg!(windows) {
        dirs::data_local_dir().map(|d| d.join("CrashDumps"))
    } else {
        None
    };
    match system {
        Some(s) if recent(folder, 1).is_empty() && s.exists() => s,
        _ => folder.to_path_buf(),
    }
}
