//! API keys, in the system keyring (Keychain, Credential Manager, Secret Service). A key the Swift app saved in `keys.json` is read
//! from there and copied to the keyring. Where no keyring answers, `keys.json` is used, readable only by the user.

use std::collections::HashMap;

use crate::paths::Paths;

const SERVICE: &str = "co.architect.forkhand";
/// The Swift app's old Keychain service, from before the rename.
#[cfg(target_os = "macos")]
const OLD_SERVICE: &str = "co.architect.bettergit";

pub const LIQUID: &str = "liquid-api-key";
pub const OPEN_CODE: &str = "opencode-api-key";

fn file(paths: &Paths) -> HashMap<String, String> {
    std::fs::read(paths.keys_file()).ok().and_then(|d| serde_json::from_slice(&d).ok()).unwrap_or_default()
}

fn write_file(paths: &Paths, keys: &HashMap<String, String>) {
    let Ok(data) = serde_json::to_vec(keys) else { return };
    let path = paths.keys_file();
    if let Some(dir) = path.parent() {
        let _ = std::fs::create_dir_all(dir);
    }
    // Created with its final permissions, so the key is never on disk readable by anyone else.
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create(true).truncate(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    if let Ok(mut f) = options.open(&path) {
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = f.set_permissions(std::fs::Permissions::from_mode(0o600));
        }
        let _ = std::io::Write::write_all(&mut f, &data);
    }
}

/// The keyring talks to a system service and can block, so it runs on its own thread, outside any async runtime.
fn off_thread<T: Send + 'static>(work: impl FnOnce() -> T + Send + 'static) -> Option<T> {
    std::thread::spawn(work).join().ok()
}

fn ring_get(service: &'static str, account: &str) -> Option<String> {
    let account = account.to_string();
    off_thread(move || keyring::Entry::new(service, &account).and_then(|e| e.get_password()).ok())?.filter(|v| !v.is_empty())
}

fn ring_set(account: &str, value: &str) -> bool {
    let (account, value) = (account.to_string(), value.to_string());
    off_thread(move || {
        let Ok(entry) = keyring::Entry::new(SERVICE, &account) else { return false };
        if value.is_empty() {
            matches!(entry.delete_credential(), Ok(()) | Err(keyring::Error::NoEntry))
        } else {
            entry.set_password(&value).is_ok()
        }
    })
    .unwrap_or(false)
}

pub fn get(paths: &Paths, account: &str) -> Option<String> {
    let saved = file(paths);
    if paths.sandbox {
        return saved.get(account).filter(|v| !v.is_empty()).cloned();
    }
    if let Some(v) = ring_get(SERVICE, account) {
        return Some(v);
    }
    // `keys.json` holds an empty string for "looked, and there is none".
    if let Some(v) = saved.get(account) {
        if !v.is_empty() {
            ring_set(account, v);
            return Some(v.clone());
        }
        return None;
    }
    #[cfg(target_os = "macos")]
    if let Some(v) = ring_get(OLD_SERVICE, account) {
        ring_set(account, &v);
        return Some(v);
    }
    None
}

pub fn set(paths: &Paths, account: &str, value: &str) {
    let mut saved = file(paths);
    if !paths.sandbox && ring_set(account, value) {
        // Left empty, not removed, so the Swift app's copy never comes back over a key changed or cleared here.
        if saved.contains_key(account) || value.is_empty() {
            saved.insert(account.to_string(), String::new());
            write_file(paths, &saved);
        }
        return;
    }
    saved.insert(account.to_string(), value.to_string());
    write_file(paths, &saved);
}
