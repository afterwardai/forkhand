import SwiftUI
import AppKit
import BetterGitCore

struct BetterGitApp: App {
    @State private var state = AppState()
    @AppStorage("useGravatar") private var useGravatar = false
    @AppStorage("sidebarVisible") private var sidebarVisible = true

    init() {
        // Running from `swift run` has no bundle; make the process a regular GUI app.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        WindowGroup("Better Git") {
            RootView()
                .environment(state)
                .frame(minWidth: 820, minHeight: 540)
                .preferredColorScheme(.dark)
                .task {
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
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { state.section = .settings }.keyboardShortcut(",", modifiers: .command)
                Button("Command Palette…") { state.showCommand.toggle() }.keyboardShortcut("k", modifiers: .command)
                Button("Find or Open a Pull Request…") { state.showCommand = true }.keyboardShortcut("f", modifiers: .command)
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
    }
}

@main
enum Entry {
    static func main() {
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
        // `--wiki-html pages.json out.html`: render the wiki site from a model answer, for checking it by hand.
        if let i = args.firstIndex(of: "--wiki-html"), args.count > i + 2 {
            do {
                let pages = try WikiPages.parse(try String(contentsOfFile: args[i + 1], encoding: .utf8))
                try WikiSite.html(repo: "better-git-desktop", pages: pages, model: "sample").write(toFile: args[i + 2], atomically: true, encoding: .utf8)
                print("wrote \(args[i + 2])")
            } catch { print("wiki failed: \(error)") }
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
            BetterGitApp.main()
        }
    }
}
