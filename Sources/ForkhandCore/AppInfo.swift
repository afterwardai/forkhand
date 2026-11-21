import Foundation

/// Which build this is, in one place: the About panel, "Copy Diagnostics" and crash notes all say the same thing, so a report from a person
/// points at exactly one build.
public enum AppInfo {
    public static let name = "forkhand"

    /// The marketing version (`CFBundleShortVersionString`); "dev" when run from `swift run`, where there is no bundle.
    public static func version(_ info: [String: Any]? = Bundle.main.infoDictionary) -> String {
        (info?["CFBundleShortVersionString"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "dev"
    }

    /// The build number (`CFBundleVersion`). Sparkle compares this, not the version, so it must only ever go up.
    public static func build(_ info: [String: Any]? = Bundle.main.infoDictionary) -> String {
        (info?["CFBundleVersion"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "0"
    }

    /// `forkhand 0.1.0 (12)`, or `forkhand dev` for an unbundled run.
    public static func title(_ info: [String: Any]? = Bundle.main.infoDictionary) -> String {
        let v = version(info), b = build(info)
        return v == "dev" ? "\(name) dev" : "\(name) \(v) (\(b))"
    }

    /// What to paste into a bug report. No paths, repository names or account names: only the build and the machine.
    public static func diagnostics(info: [String: Any]? = Bundle.main.infoDictionary, os: String = ProcessInfo.processInfo.operatingSystemVersionString,
                                   arch: String = machine(), recentCrashFiles: [String] = []) -> String {
        var l = [title(info), "macOS \(os)", "CPU \(arch)"]
        if let id = info?["CFBundleIdentifier"] as? String { l.append("Bundle \(id)") }
        l.append(recentCrashFiles.isEmpty ? "No crash reports saved" : "Crash reports saved: " + recentCrashFiles.joined(separator: ", "))
        return l.joined(separator: "\n")
    }

    /// `arm64` or `x86_64`.
    public static func machine() -> String {
        var u = utsname(); uname(&u)
        return withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
