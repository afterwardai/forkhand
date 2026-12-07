//! Checking for a newer forkhand (`Updates.swift`). The updater needs a feed and a public key under `plugins.updater` in the
//! configuration; without them there is nothing to check against, so it stays off and the menu item is hidden.

use serde::Serialize;
use tauri::{AppHandle, Runtime};
use tauri_plugin_updater::UpdaterExt;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Available {
    pub version: String,
    pub notes: String,
}

pub fn configured<R: Runtime>(app: &AppHandle<R>) -> bool {
    app.config().plugins.0.contains_key("updater")
}

pub async fn check<R: Runtime>(app: &AppHandle<R>) -> Result<Option<Available>, String> {
    if !configured(app) {
        return Ok(None);
    }
    let update = app.updater().map_err(|e| e.to_string())?.check().await.map_err(|e| e.to_string())?;
    Ok(update.map(|u| Available { version: u.version.clone(), notes: u.body.clone().unwrap_or_default() }))
}

pub async fn install<R: Runtime>(app: &AppHandle<R>) -> Result<(), String> {
    if !configured(app) {
        return Ok(());
    }
    let Some(update) = app.updater().map_err(|e| e.to_string())?.check().await.map_err(|e| e.to_string())? else { return Ok(()) };
    update.download_and_install(|_, _| {}, || {}).await.map_err(|e| e.to_string())?;
    app.restart()
}
