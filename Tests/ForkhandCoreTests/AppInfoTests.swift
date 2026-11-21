import XCTest
@testable import ForkhandCore

final class AppInfoTests: XCTestCase {
    func testTitleNamesTheVersionAndBuild() {
        let info: [String: Any] = ["CFBundleShortVersionString": "0.2.0", "CFBundleVersion": "14"]
        XCTAssertEqual(AppInfo.title(info), "forkhand 0.2.0 (14)")
        XCTAssertEqual(AppInfo.version(info), "0.2.0")
        XCTAssertEqual(AppInfo.build(info), "14")
    }

    func testAnUnbundledRunSaysDev() {
        XCTAssertEqual(AppInfo.title(nil), "forkhand dev")
        XCTAssertEqual(AppInfo.title([:]), "forkhand dev")
        XCTAssertEqual(AppInfo.build(nil), "0")
    }

    func testDiagnosticsHoldTheBuildAndMachineAndNothingPersonal() {
        let info: [String: Any] = ["CFBundleShortVersionString": "0.2.0", "CFBundleVersion": "14", "CFBundleIdentifier": "co.architect.forkhand"]
        let text = AppInfo.diagnostics(info: info, os: "Version 15.1", arch: "arm64", recentCrashFiles: ["exception-1.txt"])
        XCTAssertEqual(text, """
            forkhand 0.2.0 (14)
            macOS Version 15.1
            CPU arm64
            Bundle co.architect.forkhand
            Crash reports saved: exception-1.txt
            """)
        XCTAssertTrue(AppInfo.diagnostics(info: info, os: "x", arch: "y").hasSuffix("No crash reports saved"))
    }
}
