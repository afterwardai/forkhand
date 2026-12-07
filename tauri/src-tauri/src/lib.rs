//! The desktop app: the state of the Swift app's `Forkhand` target, behind Tauri commands and events.

pub mod agent_choice_state;
pub mod agent_team_state;
pub mod app;
pub mod app_state;
pub mod board_state;
pub mod capture;
pub mod changes_state;
pub mod chat_state;
pub mod commands;
pub mod diagnostics;
pub mod goal_state;
pub mod hand_off_state;
pub mod host;
pub mod keys;
pub mod line_notes;
pub mod listener_state;
pub mod live_sync_state;
pub mod local_work_state;
#[cfg(target_os = "macos")]
mod menu;
pub mod paths;
pub mod permissions_state;
pub mod pr_actions;
pub mod pure;
pub mod report;
pub mod run_jobs;
pub mod settings;
pub mod snapshot;
pub mod task_state;
pub mod team_packs_state;
pub mod updates;
pub mod wiki_vault_state;
pub mod worktree_state;

#[cfg(test)]
mod tests;

use std::{path::Path, sync::Arc};

use serde_json::Value;
use tauri::{AppHandle, Emitter, Manager, RunEvent, WindowEvent};
use tauri_plugin_clipboard_manager::ClipboardExt;
use tauri_plugin_notification::NotificationExt;
use tauri_plugin_opener::OpenerExt;

use crate::{app::App, host::Host, paths::Paths, settings::Settings};

struct Desktop {
    handle: AppHandle,
    #[cfg(target_os = "macos")]
    menu: std::sync::Mutex<menu::MenuState>,
}

impl Host for Desktop {
    fn emit(&self, event: &str, payload: Value) {
        #[cfg(target_os = "macos")]
        self.refresh_menu(event, &payload);
        let _ = self.handle.emit(event, payload);
    }

    fn notify(&self, title: &str, body: &str) {
        let front = self.handle.get_webview_window("main").is_some_and(|w| w.is_focused().unwrap_or(false));
        if !front {
            let _ = self.handle.notification().builder().title(title).body(body).show();
        }
    }

    fn copy_text(&self, text: &str) {
        let _ = self.handle.clipboard().write_text(text);
    }

    fn open_url(&self, url: &str) {
        let _ = self.handle.opener().open_url(url, None::<&str>);
    }

    fn open_path(&self, path: &Path) {
        let _ = self.handle.opener().open_path(path.display().to_string(), None::<&str>);
    }

    fn reveal(&self, path: &Path) {
        let _ = self.handle.opener().reveal_item_in_dir(path);
    }
}

#[cfg(target_os = "macos")]
impl Desktop {
    /// "Open Recent" and the Gravatar tick follow the settings.
    fn refresh_menu(&self, event: &str, payload: &Value) {
        if event != "state" || payload["slice"] != "settings" {
            return;
        }
        let next = menu::MenuState {
            recents: serde_json::from_value(payload["data"]["recents"].clone()).unwrap_or_default(),
            gravatar: payload["data"]["values"]["useGravatar"].as_bool().unwrap_or(false),
        };
        {
            let Ok(mut shown) = self.menu.lock() else { return };
            if *shown == next {
                return;
            }
            shown.clone_from(&next);
        }
        let handle = self.handle.clone();
        // Menus are built on the main thread.
        let _ = self.handle.run_on_main_thread(move || set_menu(&handle, &next));
    }
}

#[cfg(target_os = "macos")]
fn set_menu(handle: &AppHandle, state: &menu::MenuState) {
    let about = forkhand_core::app_info::diagnostics(
        Some(&diagnostics::bundle_info()),
        &forkhand_core::app_info::os_version(),
        &forkhand_core::app_info::machine(),
        &[],
    );
    if let Ok(menu) = menu::build(handle, state, updates::configured(handle), &about) {
        let _ = handle.set_menu(menu);
    }
}

/// Reads the settings, bringing over the Swift app's the first time.
fn load_settings(paths: &Paths) -> Settings {
    let mut settings = Settings::load(paths.settings_file());
    // A sandbox (FORKHAND_HOME) is for trying things out: it reads and moves nothing of the real app's.
    if !paths.sandbox {
        settings.import_swift(
            dirs::data_dir().as_deref(),
            settings::swift_defaults(settings::SWIFT_BUNDLE_ID),
            settings::swift_defaults("co.architect.bettergit"),
        );
    }
    settings
}

/// `forkhand <folder>` opens that repository; with none, the last one.
fn requested_repository() -> Option<String> {
    let arg = std::env::args().nth(1).filter(|a| !a.starts_with('-'))?;
    let path = std::path::absolute(&arg).ok()?;
    Some(path.display().to_string())
}

/// `--capture page.html out.png`: render a page the way "post preview" does, for checking pages by hand.
fn requested_capture() -> Option<(String, String)> {
    let args: Vec<String> = std::env::args().collect();
    let i = args.iter().position(|a| a == "--capture")?;
    Some((args.get(i + 1)?.clone(), args.get(i + 2)?.clone()))
}

fn capture_and_exit(handle: AppHandle, page: String, out: String) {
    tauri::async_runtime::spawn(async move {
        let result = match std::fs::read_to_string(&page) {
            Ok(html) => capture::png(&handle, &html).await,
            Err(e) => Err(e.to_string()),
        };
        let code = match result.and_then(|png| std::fs::write(&out, &png).map(|_| png.len()).map_err(|e| e.to_string())) {
            Ok(bytes) => {
                println!("wrote {out} ({} KB)", bytes / 1024);
                0
            }
            Err(e) => {
                println!("capture failed: {e}");
                1
            }
        };
        handle.exit(code);
    });
}

fn setup(handle: AppHandle) {
    let paths = Paths::system();
    diagnostics::install(paths.crashes());
    let capture = requested_capture();
    if let Some((page, out)) = capture {
        return capture_and_exit(handle, page, out);
    }
    let settings = load_settings(&paths);
    let host = Arc::new(Desktop {
        handle: handle.clone(),
        #[cfg(target_os = "macos")]
        menu: Default::default(),
    });
    let app = App::new(paths, settings, host);
    #[cfg(target_os = "macos")]
    set_menu(&handle, &app.read(|s| menu::MenuState { recents: s.recents(), gravatar: s.settings.bool("useGravatar", false) }));
    handle.manage(app.clone());
    // Asking the login shell for its PATH takes a moment, so it is done before it is first needed.
    std::thread::spawn(forkhand_core::process::search_path);
    tauri::async_runtime::spawn(async move {
        app.start_live_sync();
        match requested_repository() {
            Some(path) => {
                if let Err(failure) = app.open_repository(&path).await {
                    app.with(|s| s.toast(app::ToastKind::Error, failure.title, failure.message));
                }
            }
            None => app.restore_last().await,
        }
    });
}

pub fn run() {
    let context = tauri::generate_context!();
    let mut builder = tauri::Builder::default()
        .plugin(tauri_plugin_clipboard_manager::init())
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_notification::init())
        .plugin(tauri_plugin_opener::init());
    // The updater refuses to start without a feed and a key.
    if context.config().plugins.0.contains_key("updater") {
        builder = builder.plugin(tauri_plugin_updater::Builder::new().build());
    }
    builder
        .manage(report::Reports::default())
        .register_uri_scheme_protocol("report", |ctx, request| {
            ctx.app_handle().state::<report::Reports>().serve(request.uri().path())
        })
        .invoke_handler(commands::handler())
        .setup(|app| {
            setup(app.handle().clone());
            Ok(())
        })
        .on_menu_event(|handle, event| {
            let _ = handle.emit("menu", serde_json::json!({ "id": event.id().0 }));
        })
        .on_window_event(|window, event| {
            if let (Some(app), WindowEvent::Focused(focused)) = (window.try_state::<Arc<App>>(), event) {
                let app = app.inner().clone();
                let focused = *focused;
                tauri::async_runtime::spawn(async move {
                    app.with(|s| s.ui.active = focused);
                    // Leaving the app is a good moment to have everything on disk.
                    if !focused {
                        app.flush_jobs();
                    }
                });
            }
        })
        .build(context)
        .expect("error while running forkhand")
        .run(|handle, event| {
            if let (RunEvent::Exit, Some(app)) = (&event, handle.try_state::<Arc<App>>()) {
                app.flush_jobs();
            }
        });
}
