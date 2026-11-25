import SwiftUI
import AppKit
import ForkhandCore

// MARK: Window

/// Makes the window flat Primer: transparent title bar, our own background, no title text.
struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async {
            guard let w = v.window else { return }
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.titlebarSeparatorStyle = .none
            w.backgroundColor = NSColor(Theme.canvas)
            w.isMovableByWindowBackground = false
            Self.placeTrafficLights(w)
            // AppKit puts the buttons back on resize and full screen, so they are moved again each time.
            for n in [NSWindow.didResizeNotification, NSWindow.didExitFullScreenNotification, NSWindow.didEndLiveResizeNotification, NSWindow.didBecomeKeyNotification] {
                NotificationCenter.default.addObserver(forName: n, object: w, queue: .main) { [weak w] _ in if let w { Self.placeTrafficLights(w) } }
            }
        }
        return v
    }

    /// Room at the left of the top bar for the wordmark, which sits first; the window buttons follow it.
    static let lightsInset: CGFloat = 116
    static func placeTrafficLights(_ w: NSWindow) {
        let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        let buttons = kinds.compactMap { w.standardWindowButton($0) }
        guard buttons.count == 3 else { return }
        let step = buttons[1].frame.minX - buttons[0].frame.minX
        guard step > 0, step < 40 else { return }
        for (i, b) in buttons.enumerated() { b.setFrameOrigin(NSPoint(x: lightsInset + CGFloat(i) * step, y: b.frame.minY)) }
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// Lets the empty part of the custom top bar drag the window, and double-click zoom it, like a title bar.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { window?.zoom(nil) } else { super.mouseDown(with: event) }
        }
    }
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

// MARK: Chrome buttons (flat, hover-highlighted, like GitHub Desktop's toolbar)

struct ChromeButtonStyle: ButtonStyle {
    var active = false
    func makeBody(configuration: Configuration) -> some View {
        ChromeButtonBody(configuration: configuration, active: active)
    }
}

private struct ChromeButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let active: Bool
    @State private var hover = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        configuration.label
            .foregroundStyle(Theme.text)
            .background(configuration.isPressed || active ? Theme.rowSelected : (hover ? Theme.rowHover : .clear), in: RoundedRectangle(cornerRadius: Theme.Radius.control))
            .padding(.vertical, 7)
            .opacity(enabled ? 1 : 0.4)
            .onHover { hover = $0 }
    }
}

struct ChromeIconButton: View {
    let icon: String
    var count: Int = 0
    let help: String
    var enabled = true
    var busy = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Group {
                    if busy { ProgressView().controlSize(.small) }
                    else { Image(systemName: icon).font(.scaled(size: 14, weight: .medium)).accessibilityHidden(true) }
                }.frame(width: 16, height: 16)
                if count > 0 && !busy { Counter(n: count) }
            }
            .padding(.horizontal, 12).frame(minWidth: 40, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(ChromeButtonStyle())
        .disabled(!enabled || busy)
        .help(busy ? "\(help)…" : (count > 0 ? "\(help) (\(count))" : help)).accessibilityLabel(busy ? "\(help)…" : help).accessibilityValue(count > 0 && !busy ? "\(count)" : "")
    }
}

// MARK: Top bar

struct TopBar: View {
    @Environment(AppState.self) private var state
    @Binding var sidebarVisible: Bool

    var body: some View {
        HStack(spacing: 0) {
            Wordmark().padding(.leading, 16)       // leftmost; the window buttons sit just after it
            Color.clear.frame(width: WindowConfigurator.lightsInset + 70 - 16 - 92)
            Button { withAnimation(.snappy(duration: 0.2)) { sidebarVisible.toggle() } } label: {
                Image(systemName: "sidebar.left").font(.scaled(size: 14, weight: .medium)).accessibilityLabel("Show or hide the sidebar")
                    .padding(.horizontal, 12).frame(maxHeight: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(ChromeButtonStyle()).help("Show or hide the sidebar")

            CrumbButton()

            SearchField().padding(.horizontal, 10)
            if state.agentYolo { YoloChip() }
            if state.loading || state.prLoading { ProgressView().controlSize(.small).padding(.horizontal, 10) }
            FetchButton()
            if state.repo != nil { SpendMeter() }
            RunJobButton()
            NotificationsButton()
            ViewsButton()
            PullPreviewButton()
            PushPreviewButton()
            UserMark().padding(.horizontal, 10)
        }
        .frame(height: 52)
        .padding(.horizontal, 4)
        .background(Theme.canvas)          // the toolbar sits on the canvas, not on a panel
        .background(WindowDragArea())
    }
}

// MARK: Top bar parts from the design system

/// The search field in the top bar. It opens the same palette as ⌘K: pages, pull requests and jobs.
struct SearchField: View {
    @Environment(AppState.self) private var state
    var body: some View {
        Button { state.showCommand = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.scaled(size: 12)).foregroundStyle(Theme.faint).accessibilityHidden(true)
                Text("Search runs, goals and pull requests").font(Theme.Font.body).foregroundStyle(Theme.faint).lineLimit(1)
                Spacer(minLength: 4)
                Kbd(keys: "⌘K")
            }
            .padding(.horizontal, 10).frame(height: 30)
            .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(Theme.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).frame(minWidth: 140, maxWidth: 440).help("Go to a page, a pull request or a job (⌘K)")
    }
}

/// Start a job: the one orange outlined button, because starting a job starts an agent.
struct RunJobButton: View {
    @Environment(AppState.self) private var state
    var body: some View {
        Button { state.agentsTab = "jobs"; state.section = .agents } label: {
            HStack(spacing: 6) { Image(systemName: "plus").font(.scaled(size: 11, weight: .semibold)); Text("Run a job") }
                .font(.scaled(size: 13, weight: .medium)).foregroundStyle(Theme.agent)
                .padding(.horizontal, 12).frame(height: 30)
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(Theme.agent))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).padding(.horizontal, 6).disabled(state.repo == nil).help("Start an agent on a job")
    }
}

/// You, as the round mark everyone else has in a list.
struct UserMark: View {
    @Environment(AppState.self) private var state
    var body: some View {
        let name = state.githubUser ?? "You"
        Text(Theme.initials(name)).font(.scaled(size: 10.5, weight: .semibold)).foregroundStyle(Theme.personColor(name))
            .frame(width: 26, height: 26).background(Theme.personColor(name).opacity(0.16), in: Circle())
            .help(name).accessibilityLabel("Signed in as \(name)")
    }
}
