import XCTest
@testable import ForkhandCore

final class LegacyMigrationTests: XCTestCase {
    private func temp() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("fh-migrate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    func testMovesTheOldFolderOnce() throws {
        let base = try temp(), fm = FileManager.default
        let old = base.appendingPathComponent("BetterGit/chats", isDirectory: true)
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        try "kept".write(to: old.appendingPathComponent("a.json"), atomically: true, encoding: .utf8)

        XCTAssertTrue(LegacyMigration.moveSupportFolder(in: base))
        XCTAssertEqual(try String(contentsOf: base.appendingPathComponent("forkhand/chats/a.json"), encoding: .utf8), "kept")
        XCTAssertFalse(fm.fileExists(atPath: base.appendingPathComponent("BetterGit").path))
        XCTAssertFalse(LegacyMigration.moveSupportFolder(in: base), "nothing left to move")
    }

    func testNeverOverwritesTheNewFolder() throws {
        let base = try temp(), fm = FileManager.default
        try fm.createDirectory(at: base.appendingPathComponent("BetterGit"), withIntermediateDirectories: true)
        try fm.createDirectory(at: base.appendingPathComponent("forkhand"), withIntermediateDirectories: true)
        try "new".write(to: base.appendingPathComponent("forkhand/x.txt"), atomically: true, encoding: .utf8)

        XCTAssertFalse(LegacyMigration.moveSupportFolder(in: base))
        XCTAssertTrue(fm.fileExists(atPath: base.appendingPathComponent("BetterGit").path), "the old data is left where it is")
        XCTAssertEqual(try String(contentsOf: base.appendingPathComponent("forkhand/x.txt"), encoding: .utf8), "new")
    }

    func testCopiesSettingsButKeepsTheOnesAlreadySet() throws {
        let suite = "fh-migrate-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("dark", forKey: "appTheme")

        let n = LegacyMigration.copySettings(from: ["appTheme": "light", "textScale": 1.2, "liveSync": false], into: defaults)

        XCTAssertEqual(n, 2)
        XCTAssertEqual(defaults.string(forKey: "appTheme"), "dark")
        XCTAssertEqual(defaults.double(forKey: "textScale"), 1.2)
        XCTAssertEqual(LegacyMigration.copySettings(from: nil, into: defaults), 0)
    }

    func testTheForkhandThemeReplacesOnlyTheOldDefault() {
        func run(_ saved: String?) -> (Bool, String?) {
            let suite = "fh-theme-\(UUID().uuidString)", d = UserDefaults(suiteName: suite)!
            defer { d.removePersistentDomain(forName: suite) }
            if let saved { d.set(saved, forKey: "appTheme") }
            let changed = LegacyMigration.adoptForkhandTheme(in: d)
            XCTAssertFalse(LegacyMigration.adoptForkhandTheme(in: d), "only once")
            return (changed, d.string(forKey: "appTheme"))
        }
        XCTAssertEqual(run("darkDefault").1, "forkhandDark")
        XCTAssertEqual(run(nil).1, "forkhandDark")
        XCTAssertEqual(run("darkDimmed").1, "darkDimmed", "an explicit choice is kept")
        XCTAssertFalse(run("lightDefault").0)
    }
}
