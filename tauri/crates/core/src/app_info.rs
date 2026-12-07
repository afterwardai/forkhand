//! Port of `AppInfo.swift`: which build this is, in one place. The About panel, "Copy Diagnostics" and crash notes all say the same
//! thing, so a report from a person points at exactly one build.

pub const NAME: &str = "forkhand";

/// What the Swift app read from its bundle's Info.plist. The Tauri app fills it from its config; a bare `cargo run` has none.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct BundleInfo {
    /// The marketing version.
    pub version: Option<String>,
    /// The build number. The updater compares it, so it must only ever go up.
    pub build: Option<String>,
    pub identifier: Option<String>,
}

fn set(value: Option<&String>) -> Option<String> {
    value.filter(|v| !v.is_empty()).cloned()
}

/// "dev" when there is no bundle.
pub fn version(info: Option<&BundleInfo>) -> String {
    set(info.and_then(|i| i.version.as_ref())).unwrap_or_else(|| "dev".into())
}

pub fn build(info: Option<&BundleInfo>) -> String {
    set(info.and_then(|i| i.build.as_ref())).unwrap_or_else(|| "0".into())
}

/// `forkhand 0.1.0 (12)`, or `forkhand dev` for an unbundled run.
pub fn title(info: Option<&BundleInfo>) -> String {
    let v = version(info);
    if v == "dev" {
        format!("{NAME} dev")
    } else {
        format!("{NAME} {v} ({})", build(info))
    }
}

/// What to paste into a bug report. No paths, repository names or account names: only the build and the machine.
pub fn diagnostics(info: Option<&BundleInfo>, os: &str, arch: &str, recent_crash_files: &[String]) -> String {
    let mut lines = vec![title(info), format!("{} {os}", platform_name()), format!("CPU {arch}")];
    if let Some(id) = info.and_then(|i| i.identifier.as_ref()) {
        lines.push(format!("Bundle {id}"));
    }
    lines.push(if recent_crash_files.is_empty() {
        "No crash reports saved".into()
    } else {
        format!("Crash reports saved: {}", recent_crash_files.join(", "))
    });
    lines.join("\n")
}

pub fn platform_name() -> &'static str {
    match std::env::consts::OS {
        "macos" => "macOS",
        "windows" => "Windows",
        "linux" => "Linux",
        other => other,
    }
}

/// The operating system's version, for `diagnostics`.
pub fn os_version() -> String {
    let run = |program: &str, args: &[&str]| {
        let mut command = std::process::Command::new(program);
        command.args(args);
        #[cfg(windows)]
        std::os::windows::process::CommandExt::creation_flags(&mut command, 0x0800_0000);
        command.output().ok().map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string()).filter(|s| !s.is_empty())
    };
    let found = match std::env::consts::OS {
        "macos" => run("/usr/bin/sw_vers", &["-productVersion"]).map(|v| format!("Version {v}")),
        "windows" => run("cmd", &["/c", "ver"]),
        _ => std::fs::read_to_string("/etc/os-release").ok().and_then(|text| {
            text.lines().find_map(|l| l.strip_prefix("PRETTY_NAME=")).map(|v| v.trim_matches('"').to_string())
        }),
    };
    found.unwrap_or_else(|| "unknown version".into())
}

/// `arm64` or `x86_64`.
pub fn machine() -> String {
    match std::env::consts::ARCH {
        "aarch64" if cfg!(target_os = "macos") => "arm64".into(),
        other => other.into(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn info(identifier: Option<&str>) -> BundleInfo {
        BundleInfo { version: Some("0.2.0".into()), build: Some("14".into()), identifier: identifier.map(Into::into) }
    }

    #[test]
    fn title_names_the_version_and_build() {
        let i = info(None);
        assert_eq!(title(Some(&i)), "forkhand 0.2.0 (14)");
        assert_eq!(version(Some(&i)), "0.2.0");
        assert_eq!(build(Some(&i)), "14");
    }

    #[test]
    fn an_unbundled_run_says_dev() {
        assert_eq!(title(None), "forkhand dev");
        assert_eq!(title(Some(&BundleInfo::default())), "forkhand dev");
        assert_eq!(build(None), "0");
    }

    #[test]
    fn diagnostics_hold_the_build_and_machine_and_nothing_personal() {
        let i = info(Some("co.architect.forkhand"));
        let text = diagnostics(Some(&i), "Version 15.1", "arm64", &["exception-1.txt".into()]);
        assert_eq!(
            text,
            format!(
                "forkhand 0.2.0 (14)\n{} Version 15.1\nCPU arm64\nBundle co.architect.forkhand\nCrash reports saved: exception-1.txt",
                platform_name()
            )
        );
        assert!(diagnostics(Some(&i), "x", "y", &[]).ends_with("No crash reports saved"));
    }
}
