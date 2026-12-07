//! What the state needs from the window and the system. Tauri implements it in `lib.rs`; tests record the calls.

use std::path::Path;

use serde_json::Value;

pub trait Host: Send + Sync + 'static {
    fn emit(&self, event: &str, payload: Value);
    /// A system notification, shown only when the app is not in front.
    fn notify(&self, title: &str, body: &str);
    fn copy_text(&self, text: &str);
    fn open_url(&self, url: &str);
    fn open_path(&self, path: &Path);
    /// Shows a file or folder in Finder, Explorer or the file manager.
    fn reveal(&self, path: &Path);
}

#[cfg(test)]
#[derive(Default)]
pub struct Recorder {
    pub events: std::sync::Mutex<Vec<(String, Value)>>,
    pub opened: std::sync::Mutex<Vec<String>>,
    pub copied: std::sync::Mutex<Vec<String>>,
}

#[cfg(test)]
impl Recorder {
    pub fn named(&self, event: &str) -> Vec<Value> {
        self.events.lock().unwrap().iter().filter(|(n, _)| n == event).map(|(_, v)| v.clone()).collect()
    }
}

#[cfg(test)]
impl Host for Recorder {
    fn emit(&self, event: &str, payload: Value) {
        self.events.lock().unwrap().push((event.to_string(), payload));
    }
    fn notify(&self, _: &str, _: &str) {}
    fn copy_text(&self, text: &str) {
        self.copied.lock().unwrap().push(text.to_string());
    }
    fn open_url(&self, url: &str) {
        self.opened.lock().unwrap().push(url.to_string());
    }
    fn open_path(&self, path: &Path) {
        self.opened.lock().unwrap().push(path.display().to_string());
    }
    fn reveal(&self, path: &Path) {
        self.opened.lock().unwrap().push(path.display().to_string());
    }
}
