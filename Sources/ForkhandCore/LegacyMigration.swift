import Foundation

/// The app used to be called Better Git. Its saved data lived in `Application Support/BetterGit` and its settings under the bundle id
/// `co.architect.bettergit`; both are carried over once, so a rename doesn't look like a wiped install.
public enum LegacyMigration {
    public static let oldFolder = "BetterGit"
    public static let newFolder = "forkhand"
    public static let oldBundleID = "co.architect.bettergit"

    /// Moves `BetterGit` to `forkhand` inside `base` (Application Support). Does nothing when there is no old folder, or the new one already
    /// exists, so it never overwrites anything the app has saved since. Returns whether it moved.
    @discardableResult
    public static func moveSupportFolder(in base: URL, fileManager fm: FileManager = .default) -> Bool {
        let old = base.appendingPathComponent(oldFolder, isDirectory: true), new = base.appendingPathComponent(newFolder, isDirectory: true)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: old.path, isDirectory: &isDir), isDir.boolValue, !fm.fileExists(atPath: new.path) else { return false }
        return (try? fm.moveItem(at: old, to: new)) != nil
    }

    /// Copies each setting from the old app's defaults into `defaults`, except the ones already set there. Returns how many it copied.
    @discardableResult
    public static func copySettings(from old: [String: Any]?, into defaults: UserDefaults) -> Int {
        var n = 0
        for (key, value) in old ?? [:] where defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key); n += 1
        }
        return n
    }

    /// The forkhand look became the default theme. Someone still on the old default (GitHub Dark Default, or no choice saved) moves to it once;
    /// anyone who picked another theme keeps it. Returns whether it changed the theme.
    @discardableResult
    public static func adoptForkhandTheme(in defaults: UserDefaults) -> Bool {
        let flag = "forkhandThemeAdopted"
        guard !defaults.bool(forKey: flag) else { return false }
        defaults.set(true, forKey: flag)
        guard [nil, "darkDefault"].contains(defaults.string(forKey: "appTheme")) else { return false }
        defaults.set("forkhandDark", forKey: "appTheme")
        return true
    }

    /// Every step, once per launch, against the real locations. Cheap when there is nothing to do.
    public static func run() {
        if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first { moveSupportFolder(in: support) }
        let flag = "legacySettingsCopied"
        if !UserDefaults.standard.bool(forKey: flag) {
            copySettings(from: UserDefaults.standard.persistentDomain(forName: oldBundleID), into: UserDefaults.standard)
            UserDefaults.standard.set(true, forKey: flag)
        }
        adoptForkhandTheme(in: UserDefaults.standard)
    }
}
