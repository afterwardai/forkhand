import AppKit
import ForkhandCore
#if canImport(MetricKit)
import MetricKit
#endif

/// Crash reports that stay on this Mac. Nothing is sent anywhere: a person opens the folder and attaches a file if they choose to.
///
/// Two sources. An uncaught Objective-C exception is written here the moment it happens. A hard crash (a trap, a bad access) is caught by
/// macOS, which hands the report to MetricKit on a later launch; that is written here too. macOS also keeps its own `.ips` copy in
/// `~/Library/Logs/DiagnosticReports`, which "Show Crash Reports" opens when this folder is empty.
enum Diagnostics {
    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("\(LegacyMigration.newFolder)/crashes", isDirectory: true)
    }

    static func install() {
        NSSetUncaughtExceptionHandler { e in
            let text = "\(AppInfo.title())\n\(e.name.rawValue): \(e.reason ?? "no reason")\n\n" + e.callStackSymbols.joined(separator: "\n")
            Diagnostics.save(text, prefix: "exception", ext: "txt")
        }
        #if canImport(MetricKit)
        MXMetricManager.shared.add(Receiver.shared)
        #endif
    }

    static func save(_ text: String, prefix: String, ext: String) {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        try? text.write(to: folder.appendingPathComponent("\(prefix)-\(stamp).\(ext)"), atomically: true, encoding: .utf8)
        prune()
    }

    /// The saved files, newest first.
    static func recent(limit: Int = 5) -> [String] {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let dated = items.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        return dated.sorted { $0.1 > $1.1 }.prefix(limit).map { $0.0.lastPathComponent }
    }

    /// Keeps the folder from growing without end: the 20 newest files stay.
    private static func prune(keep: Int = 20) {
        let all = recent(limit: .max)
        for name in all.dropFirst(keep) { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
    }

    static func copyDiagnostics() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(AppInfo.diagnostics(recentCrashFiles: recent()), forType: .string)
    }

    static func showCrashReports() {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let hasOwn = !recent(limit: 1).isEmpty
        let system = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
        NSWorkspace.shared.open(hasOwn || !fm.fileExists(atPath: system.path) ? folder : system)
    }

    #if canImport(MetricKit)
    private final class Receiver: NSObject, MXMetricManagerSubscriber {
        static let shared = Receiver()
        func didReceive(_ payloads: [MXDiagnosticPayload]) {
            for p in payloads { Diagnostics.save(String(decoding: p.jsonRepresentation(), as: UTF8.self), prefix: "diagnostic", ext: "json") }
        }
    }
    #endif
}
