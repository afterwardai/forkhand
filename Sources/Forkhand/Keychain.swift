import Foundation
import Security

/// Where the app keeps its API keys: one file only you can read (mode 0600), in Application Support.
///
/// It was the login Keychain. For an app that isn't signed with an Apple-issued certificate, macOS ties "Always Allow" to the exact build, so
/// every rebuild asked for the login password again. A key saved by an older version is read from the Keychain once, moved here, and the
/// Keychain is not touched again.
enum KeychainStore {
    private static let service = "co.architect.bettergit"   // the old name on purpose: keys saved before the rename still sit under it
    private static var cache: [String: String]?

    private static var fileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("forkhand/keys.json")
    }

    private static func load() -> [String: String] {
        if let cache { return cache }
        let d = (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        cache = d
        return d
    }

    private static func save(_ d: [String: String]) {
        cache = d
        let url = fileURL, fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(d) else { return }
        // Created with its final permissions, so the key is never on disk readable by anyone else.
        if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try? data.write(to: url)
    }

    static func get(_ account: String) -> String? {
        var d = load()
        if let v = d[account] { return v.isEmpty ? nil : v }
        // Not here yet: look in the Keychain one last time, then remember the answer either way.
        let old = legacy(account)
        d[account] = old ?? ""
        save(d)
        return old
    }

    static func set(_ value: String, for account: String) {
        var d = load()
        d[account] = value
        save(d)
    }

    private static func legacy(_ account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
}
