//! The macOS menu bar (`ForkhandApp.swift` commands). Each item sends a `menu` event with its id and the window does the work, so
//! the same code answers the menu here and the keys on Windows and Linux, which have no menu bar.

use tauri::{
    menu::{AboutMetadata, CheckMenuItem, Menu, MenuItem, PredefinedMenuItem, Submenu},
    AppHandle, Runtime,
};

/// What the menu shows that can change.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct MenuState {
    pub recents: Vec<String>,
    pub gravatar: bool,
}

/// The first nine sections, which ⌘1 to ⌘9 open.
const SECTIONS: [(&str, &str); 9] = [
    ("mission", "Overview"),
    ("decide", "Decide"),
    ("pipeline", "Pipeline"),
    ("jobs", "Runs"),
    ("inbox", "Review"),
    ("history", "History"),
    ("changes", "Changes"),
    ("owners", "Pull Requests"),
    ("agents", "Agents"),
];

pub fn build<R: Runtime>(app: &AppHandle<R>, state: &MenuState, updates: bool, about: &str) -> tauri::Result<Menu<R>> {
    let item = |id: &str, text: &str, key: Option<&str>| MenuItem::with_id(app, id, text, true, key);
    let line = || PredefinedMenuItem::separator(app);

    let metadata = AboutMetadata {
        name: Some("forkhand".into()),
        version: Some(env!("CARGO_PKG_VERSION").into()),
        credits: Some(format!("Review, run and ship work done by people and agents.\n\n{about}")),
        ..Default::default()
    };
    let main = Submenu::new(app, "forkhand", true)?;
    main.append(&PredefinedMenuItem::about(app, Some("About forkhand"), Some(metadata))?)?;
    if updates {
        main.append(&item("updates", "Check for Updates…", None)?)?;
    }
    main.append_items(&[
        &line()?,
        &item("settings", "Settings…", Some("Cmd+,"))?,
        &item("palette", "Command Palette…", Some("Cmd+K"))?,
        &item("branches", "Search Branches…", Some("Cmd+B"))?,
        &item("findPr", "Find or Open a Pull Request…", Some("Cmd+F"))?,
        &line()?,
        &PredefinedMenuItem::services(app, None)?,
        &line()?,
        &PredefinedMenuItem::hide(app, None)?,
        &PredefinedMenuItem::hide_others(app, None)?,
        &PredefinedMenuItem::show_all(app, None)?,
        &line()?,
        &PredefinedMenuItem::quit(app, None)?,
    ])?;

    let recent = Submenu::new(app, "Open Recent", !state.recents.is_empty())?;
    for path in &state.recents {
        let name = std::path::Path::new(path).file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
        recent.append(&item(&format!("recent:{path}"), &format!("{name} — {path}"), None)?)?;
    }
    let file = Submenu::with_items(
        app,
        "File",
        true,
        &[
            &item("open", "Open Repository…", Some("Cmd+O"))?,
            &recent,
            &item("newBranch", "New Branch…", Some("Cmd+Shift+N"))?,
            &item("refresh", "Refresh", Some("Cmd+R"))?,
            &line()?,
            &PredefinedMenuItem::close_window(app, None)?,
        ],
    )?;
    let edit = Submenu::with_items(
        app,
        "Edit",
        true,
        &[
            &PredefinedMenuItem::undo(app, None)?,
            &PredefinedMenuItem::redo(app, None)?,
            &line()?,
            &PredefinedMenuItem::cut(app, None)?,
            &PredefinedMenuItem::copy(app, None)?,
            &PredefinedMenuItem::paste(app, None)?,
            &PredefinedMenuItem::select_all(app, None)?,
        ],
    )?;
    let view = Submenu::with_items(
        app,
        "View",
        true,
        &[
            &item("toggleSidebar", "Toggle Sidebar", Some("Cmd+Ctrl+S"))?,
            &CheckMenuItem::with_id(app, "gravatar", "Use Gravatar for Commit Authors", true, state.gravatar, None::<&str>)?,
            &line()?,
            &item("zoomIn", "Zoom In", Some("Cmd+="))?,
            &item("zoomOut", "Zoom Out", Some("Cmd+-"))?,
            &item("zoomReset", "Actual Size", Some("Cmd+0"))?,
            &line()?,
            &PredefinedMenuItem::fullscreen(app, None)?,
        ],
    )?;
    let views = Submenu::with_items(
        app,
        "Views",
        true,
        &[
            &item("toggleView", "Back to the Page / Last View", Some("Cmd+\\"))?,
            &item("trailBack", "Back Along the Path", Some("Cmd+["))?,
            &item("trailForward", "Forward Along the Path", Some("Cmd+]"))?,
            &line()?,
            &item("nextView", "Next View", Some("Cmd+Alt+Right"))?,
            &item("previousView", "Previous View", Some("Cmd+Alt+Left"))?,
            &line()?,
            &item("closeViews", "Close All Views", Some("Cmd+Alt+W"))?,
        ],
    )?;
    let go = Submenu::new(app, "Go", true)?;
    for (i, (id, title)) in SECTIONS.iter().enumerate() {
        go.append(&item(&format!("go:{id}"), title, Some(&format!("Cmd+{}", i + 1)))?)?;
    }
    go.append_items(&[
        &line()?,
        &item("nextCommit", "Next Commit", Some("Cmd+Down"))?,
        &item("previousCommit", "Previous Commit", Some("Cmd+Up"))?,
    ])?;
    let window = Submenu::with_items(
        app,
        "Window",
        true,
        &[&PredefinedMenuItem::minimize(app, None)?, &PredefinedMenuItem::maximize(app, None)?],
    )?;
    let help = Submenu::with_items(
        app,
        "Help",
        true,
        &[&item("copyDiagnostics", "Copy Diagnostics", None)?, &item("crashReports", "Show Crash Reports", None)?],
    )?;
    Menu::with_items(app, &[&main, &file, &edit, &view, &views, &go, &window, &help])
}
