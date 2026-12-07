import SwiftUI
import AppKit
import ForkhandCore

struct ForkhandApp: App {
    @State private var state = AppState()
    @State private var updates = Updates()
    @AppStorage("useGravatar") private var useGravatar = false
    @AppStorage("sidebarVisible") private var sidebarVisible = true

    init() {
        Diagnostics.install()
        // Running from `swift run` has no bundle; make the process a regular GUI app.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        WindowGroup("forkhand") {
            RootView()
                .environment(state)
                .frame(minWidth: 820, minHeight: 540)
                .preferredColorScheme(state.theme.isDark ? .dark : .light)
                .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name("AppleInterfaceThemeChangedNotification"))) { _ in state.syncSystemAppearance() }
                .task {
                    state.syncSystemAppearance()
                    let args = CommandLine.arguments
                    if let arg = args.dropFirst().first, !arg.hasPrefix("-") {
                        await state.open(URL(fileURLWithPath: arg))
                    } else {
                        await state.restoreLast()
                    }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Repository…") { state.pickRepository() }.keyboardShortcut("o")
                Menu("Open Recent") {
                    ForEach(state.recents, id: \.self) { path in
                        Button(URL(fileURLWithPath: path).lastPathComponent + " — " + path) {
                            Task { await state.open(URL(fileURLWithPath: path)) }
                        }
                    }
                }.disabled(state.recents.isEmpty)
                Button("New Branch…") { state.newBranchName = ""; state.showNewBranch = true }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Refresh") { Task { await state.reload() } }.keyboardShortcut("r")
            }
            CommandGroup(after: .toolbar) {
                Button("Toggle Sidebar") { withAnimation(.snappy(duration: 0.2)) { sidebarVisible.toggle() } }
                    .keyboardShortcut("s", modifiers: [.command, .control])
                Toggle("Use Gravatar for Commit Authors", isOn: $useGravatar)
                Divider()
                Button("Zoom In") { state.zoom(1) }.keyboardShortcut("=", modifiers: .command).disabled(state.textScale >= Theme.maxTextScale - 0.001)
                Button("Zoom Out") { state.zoom(-1) }.keyboardShortcut("-", modifiers: .command).disabled(state.textScale <= Theme.minTextScale + 0.001)
                Button("Actual Size") { state.zoom(0) }.keyboardShortcut("0", modifiers: .command)
            }
            CommandGroup(replacing: .appInfo) {
                Button("About \(AppInfo.name)") {
                    NSApp.orderFrontStandardAboutPanel(options: [
                        .applicationName: AppInfo.name, .applicationVersion: AppInfo.version(), .version: AppInfo.build(),
                        .credits: NSAttributedString(string: "Review, run and ship work done by people and agents.\n\n" + AppInfo.diagnostics(recentCrashFiles: Diagnostics.recent()),
                                                     attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]),
                    ])
                }
                if updates.isAvailable { Button("Check for Updates…") { updates.checkForUpdates() } }
            }
            CommandGroup(after: .help) {
                Divider()
                Button("Copy Diagnostics") { Diagnostics.copyDiagnostics() }
                Button("Show Crash Reports") { Diagnostics.showCrashReports() }
            }
            // The Settings scene below supplies "Settings…" and ⌘, itself; these two are the app's own.
            CommandGroup(after: .appSettings) {
                Button("Command Palette…") { state.showCommand.toggle() }.keyboardShortcut("k", modifiers: .command)
                Button("Search Branches…") { state.showBranches.toggle() }.keyboardShortcut("b", modifiers: .command).disabled(state.repo == nil)
                Button("Find or Open a Pull Request…") { state.showCommand = true }.keyboardShortcut("f", modifiers: .command)
            }
            CommandMenu("Views") {
                Button(state.activeView != nil ? "Back to the Page" : "Go to the Last View") { state.toggleDrawer() }
                    .keyboardShortcut("\\", modifiers: .command)
                Button("Back Along the Path") { state.trailBack() }.keyboardShortcut("[", modifiers: .command).disabled(!state.trail.canGoBack)
                Button("Forward Along the Path") { state.trailForward() }.keyboardShortcut("]", modifiers: .command).disabled(!state.trail.canGoForward)
                Divider()
                Button("Next View") { state.cycleView(1) }.keyboardShortcut(.rightArrow, modifiers: [.command, .option]).disabled(state.drawers.isEmpty)
                Button("Previous View") { state.cycleView(-1) }.keyboardShortcut(.leftArrow, modifiers: [.command, .option]).disabled(state.drawers.isEmpty)
                Divider()
                Button("Close All Views") { state.closeAllDrawers() }.disabled(state.drawers.isEmpty)
                    .keyboardShortcut("w", modifiers: [.command, .option])
            }
            CommandMenu("Go") {
                ForEach(Array(Section.allCases.prefix(9).enumerated()), id: \.element) { i, sec in
                    Button(sec.rawValue) { state.section = sec }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
                }
                Divider()
                Button("Next Commit") { state.section = .history; Task { await state.moveSelection(1) } }
                    .keyboardShortcut(.downArrow, modifiers: .command)
                Button("Previous Commit") { state.section = .history; Task { await state.moveSelection(-1) } }
                    .keyboardShortcut(.upArrow, modifiers: .command)
            }
        }
        // The standard Settings window (⌘,): the same page the sidebar's Settings entry shows.
        Settings {
            SettingsView()
                .environment(state)
                .frame(width: 720, height: 720)
                .preferredColorScheme(state.theme.isDark ? .dark : .light)
        }
    }
}

@main
enum Entry {
    static func main() {
        LegacyMigration.run()   // before anything reads its saved data or settings: they used to live under the name Better Git
        let args = CommandLine.arguments
        // `--capture page.html out.png`: render a page the way "post preview" does, for checking pages by hand.
        if let i = args.firstIndex(of: "--capture"), args.count > i + 2 {
            _ = NSApplication.shared
            Task { @MainActor in
                do {
                    let html = try String(contentsOfFile: args[i + 1], encoding: .utf8)
                    let png = try await HTMLCapture.png(html: html)
                    try png.write(to: URL(fileURLWithPath: args[i + 2]))
                    print("wrote \(args[i + 2]) (\(png.count / 1024) KB)")
                } catch { print("capture failed: \(error.localizedDescription)") }
                exit(0)
            }
            RunLoop.main.run()
        }
        // `--wiki-plan /path/to/repo`: print what the wiki would cover (packages found, pages planned), without running any agent.
        if let i = args.firstIndex(of: "--wiki-plan"), args.count > i + 1 {
            let url = URL(fileURLWithPath: args[i + 1])
            Task {
                let inv = await RepoInventory.scan(repo: url, repoName: url.lastPathComponent)
                print(JobPrompts.brief(inv, repoName: url.lastPathComponent))
                for it in WikiPlan.items(inv) { print("PAGE \(it.group) / \(it.title): \(it.modules.joined(separator: ", "))") }
                exit(0)
            }
            RunLoop.main.run()
        }
        // `--wiki-deep-html page.md out.html`: render one Markdown wiki page (with its citations checked against this checkout), for checking it by hand.
        if let i = args.firstIndex(of: "--wiki-deep-html"), args.count > i + 2 {
            let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            let md = (try? String(contentsOfFile: args[i + 1], encoding: .utf8)) ?? ""
            let checked = WikiMarkdown.process(md, files: [], lineCount: { p in (try? String(contentsOf: cwd.appendingPathComponent(p), encoding: .utf8)).map { $0.components(separatedBy: "\n").count } })
            var page = WikiPage(group: "System Architecture", title: "Agent jobs")
            page.sections = []; page.about = "How a job goes from a button to an agent run and back to a result."; page.markdown = checked.markdown; page.sources = checked.sources
            page.sourceBase = "https://github.com/chungquantin/software-factory/blob/main/"
            page.files = Array(Set(checked.sources.map(\.path))).sorted().map { WikiPage.File(path: $0, role: "") }
            page.related = ["Glossary"]
            let g = WikiPage(group: "", title: "Glossary", summary: "Words the code uses.", terms: [.init(term: "Job", meaning: "One agent run.")])
            try? WikiSite.html(repo: "forkhand", pages: [page, g], model: "sample", theme: ProcessInfo.processInfo.environment["BG_THEME"].flatMap(AppTheme.init(rawValue:))).write(toFile: args[i + 2], atomically: true, encoding: .utf8)
            print("wrote \(args[i + 2]): \(checked.sources.count) citations kept, \(checked.dropped) dropped")
            exit(0)
        }
        // `--wiki-html pages.json out.html`: render the wiki site from a model answer, for checking it by hand.
        if let i = args.firstIndex(of: "--wiki-html"), args.count > i + 2 {
            do {
                let pages = try WikiPages.parse(try String(contentsOfFile: args[i + 1], encoding: .utf8))
                try WikiSite.html(repo: "forkhand", pages: pages, model: "sample", theme: ProcessInfo.processInfo.environment["BG_THEME"].flatMap(AppTheme.init(rawValue:))).write(toFile: args[i + 2], atomically: true, encoding: .utf8)
                print("wrote \(args[i + 2])")
            } catch { print("wiki failed: \(error)") }
            exit(0)
        }
        // `--visualize-html answer.json out.html`: render the Visualize report from a model answer on made-up facts (a stack of three), for checking it by hand.
        if let i = args.firstIndex(of: "--visualize-html"), args.count > i + 2 {
            do {
                var f = PRReportFacts(number: 3557, title: "feat(x402): price floor", author: "tin", base: "main", head: "x402/price-floor", additions: 48, deletions: 6, commits: 3)
                f.stack = [("feat(x402): price floor", true), ("docs(x402): spec for credit", false), ("feat(x402): store balances", false)].enumerated().map { .init(number: 3557 + $0.offset, title: $0.element.0, current: $0.element.1) }
                let ins = try PRInsights.parse(try String(contentsOfFile: args[i + 1], encoding: .utf8), facts: f)
                try PRReportRenderer.html(facts: f, insights: ins).write(toFile: args[i + 2], atomically: true, encoding: .utf8)
                print("wrote \(args[i + 2])")
            } catch { print("visualize failed: \(error)") }
            exit(0)
        }
        // `--review-html out.html`: render a sample three-reviewer report (risk, tests and hygiene findings), for checking it by hand.
        if let i = args.firstIndex(of: "--review-html"), args.count > i + 1 {
            func f(_ cat: String, _ kind: String, _ sev: String, _ title: String, _ detail: String, _ file: String, _ line: Int, _ fix: String) -> String {
                #"{"category":"\#(cat)","kind":"\#(kind)","severity":"\#(sev)","title":"\#(title)","detail":"\#(detail)","file":"\#(file)","line":\#(line),"fix":"\#(fix)"}"#
            }
            func ans(_ v: String, _ s: String, _ fs: [String]) -> String { #"{"verdict":"\#(v)","summary":"\#(s)","findings":[\#(fs.joined(separator: ","))],"checked":["the diff","callers of price()"],"notChecked":["the importer"]}"# }
            let co = ReviewReport.parse(lane: "Correctness", text: ans("block", "Two things change for existing callers.", [
                f("risk", "api", "high", "Seller::price now returns nano-USD", "Callers in router-gateway read it as micro-USD, so every quote is 1000x too high until they are updated together.", "rs/sdk-internal/x402/src/sale.rs", 173, "Add price_nano and keep price in micro-USD for one release."),
                f("risk", "deployment", "high", "New required env var BOOK_URL", "The service refuses to boot without it and the Helm chart does not set it, so the rollout restarts into a crash loop.", "deploy/book/values.yaml", 12, "Set a default in the chart before this merges."),
                f("risk", "bug", "medium", "Cap can exceed the paid amount", "At price_bps below 10,000 the floored price gives a cap twice the payment.", "rs/sdk-internal/x402/src/sale.rs", 180, "Clamp the cap to min(amount, cost-based cap).")]))
            let qa = ReviewReport.parse(lane: "QA", text: ans("concerns", "Good unit tests; the floored path has no integration test.", [
                f("tests", "missing", "medium", "No test for price_bps below 10,000", "The unit test uses 5,000 bps but never checks the cap.", "rs/sdk-internal/x402/tests/sale.rs", 40, "Add a case at 4,000 bps asserting cap <= paid."),
                f("tests", "weak", "low", "Test mirrors the implementation", "It recomputes the formula instead of asserting a known price.", "rs/sdk-internal/x402/tests/sale.rs", 22, "Assert literal expected prices.")]))
            let hy = ReviewReport.parse(lane: "Hygiene", text: ans("pass", "Mostly tidy. One wrapper adds nothing.", [
                f("hygiene", "deepen", "medium", "quote() only forwards to price()", "It has the same signature as price(); deleting it concentrates nothing because callers already import price. A shallow pass-through.", "rs/sdk-internal/x402/src/sale.rs", 60, "Delete quote() and call price() directly."),
                f("hygiene", "simplify", "low", "Three nested ifs decide the floor", "Guard clauses flatten it to one level with the same behaviour.", "rs/sdk-internal/x402/src/sale.rs", 150, "Return early for each case."),
                f("hygiene", "rename", "nit", "Local named d", "Name it floored_cap.", "rs/sdk-internal/x402/src/sale.rs", 171, "Rename d.")]))
            var facts = PRReportFacts(number: 3557, title: "fix(x402): price each call at $0.001 or more", author: "loc-nguyen", base: "main", head: "loc/x402-price-floor", additions: 32, deletions: 10, commits: 2)
            facts.date = .now
            let s = ReviewReport.synthesize([co, qa, hy])
            try? ReviewReport.html(s, facts: facts, cost: 0.29, model: "sonnet").write(toFile: args[i + 1], atomically: true, encoding: .utf8)
            print("wrote \(args[i + 1]) (\(s.recommendation.title))")
            exit(0)
        }
        // Offscreen render mode: no window server connection needed.
        if let i = args.firstIndex(of: "--snapshot"), args.count > i + 4 {
            _ = NSApplication.shared
            Task { @MainActor in
                await Snapshot.run(repo: URL(fileURLWithPath: args[i + 1]), out: args[i + 2],
                                   width: CGFloat(Double(args[i + 3]) ?? 1000),
                                   height: CGFloat(Double(args[i + 4]) ?? 700),
                                   view: args.count > i + 5 ? args[i + 5] : "history")
            }
            RunLoop.main.run()
        } else {
            ForkhandApp.main()
        }
    }
}
