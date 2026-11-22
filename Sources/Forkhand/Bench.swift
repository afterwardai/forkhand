import SwiftUI
import AppKit
import ForkhandCore

/// A developer tool, off unless `FORKHAND_BENCH` is set: opens each page in turn on the real repository and writes how long each took to draw
/// to /tmp/forkhand-bench.txt, so a slow page shows up as a number and can be sampled while it runs. `FORKHAND_BENCH=pr` tries the pull request tabs only.
enum Bench {
    static var on: Bool { ProcessInfo.processInfo.environment["FORKHAND_BENCH"] != nil }

    @MainActor static func run(_ state: AppState) async {
        guard on else { return }
        var log = ""
        func note(_ line: String) { log += line + "\n"; try? log.write(toFile: "/tmp/forkhand-bench.txt", atomically: true, encoding: .utf8) }
        let prOnly = ProcessInfo.processInfo.environment["FORKHAND_BENCH"] != "1"
        try? await Task.sleep(for: .seconds(Double(ProcessInfo.processInfo.environment["FORKHAND_BENCH_WAIT"] ?? "8") ?? 8))
        for _ in 0..<60 where state.pullRequests.isEmpty { try? await Task.sleep(for: .seconds(1)) }
        if !prOnly {
            for round in 1...2 {
                for s in Section.allCases where s != .settings && s != .factory {
                    let t = await settle { state.section = s }
                    note(String(format: "round %d  %@  %.0f ms", round, s.rawValue, t * 1000))
                    try? await Task.sleep(for: .milliseconds(600))
                }
            }
        }
        // FORKHAND_BENCH=runs: the Agent runs tab of the pull request with the most runs, over and over, for sampling.
        let loopRuns = ProcessInfo.processInfo.environment["FORKHAND_BENCH"] == "runs"
        let busiest = state.pullRequests.max { a, b in state.jobRuns.filter { $0.prNumber == a.number }.count < state.jobRuns.filter { $0.prNumber == b.number }.count }
        if loopRuns, let pr = busiest {
            for i in 1...12 {
                state.drawers.removeAll(); state.activeView = nil
                try? await Task.sleep(for: .milliseconds(600))
                Snapshot.prTab = .runs
                let t = await settle { _ = state.openPR(pr.number) }
                note(String(format: "runs tab #%d (%d runs) %.0f ms", pr.number, state.jobRuns.filter { $0.prNumber == pr.number }.count, t * 1000))
                try? await Task.sleep(for: .milliseconds(900)); _ = i
            }
        } else if let pr = state.pullRequests.first {
            for tab in PRTab.allCases {
                state.drawers.removeAll(); state.activeView = nil
                try? await Task.sleep(for: .milliseconds(800))
                Snapshot.prTab = tab
                let t = await settle { _ = state.openPR(pr.number) }
                note(String(format: "PR #%d tab %@  %.0f ms", pr.number, tab.rawValue, t * 1000))
                try? await Task.sleep(for: .milliseconds(1500))
            }
        }
        note("done")
    }

    /// How long the window takes to be drawn after `change`: until the main run loop is next idle.
    @MainActor private static func settle(_ change: () -> Void) async -> Double {
        let start = CFAbsoluteTimeGetCurrent()
        change()
        return await withCheckedContinuation { cont in
            var observer: CFRunLoopObserver?
            var passes = 0
            observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { obs, _ in
                passes += 1
                if passes >= 2 {                       // the second idle: the first draw is done and anything it caused as well
                    CFRunLoopRemoveObserver(CFRunLoopGetMain(), obs, .commonModes)
                    cont.resume(returning: CFAbsoluteTimeGetCurrent() - start)
                }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
    }
}
