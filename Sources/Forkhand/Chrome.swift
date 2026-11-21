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

            ToolbarSegment(icon: "folder", label: "Current repository",
                           value: state.repo == nil ? "None" : state.repoDisplayName) { dismiss in RepoPicker(dismiss: dismiss) }
            if state.worktrees.count > 1 {
                ToolbarSegment(icon: "rectangle.stack", label: "Current worktree", value: state.worktreeName) { dismiss in
                    WorktreePicker(dismiss: dismiss)
                }
            }
            ToolbarSegment(icon: "arrow.triangle.branch", label: "Current branch",
                           value: state.currentBranch ?? (state.repo == nil ? "None" : "Detached HEAD"),
                           badge: state.currentPR.map { (Theme.prNumber($0.number), statusColor($0)) },
                           enabled: state.repo != nil) { dismiss in BranchPicker(dismiss: dismiss) }

            Spacer(minLength: 8)
            if state.agentYolo { YoloChip() }
            ViewsButton()
            NotificationsButton()
            if state.loading || state.prLoading { ProgressView().controlSize(.small).padding(.horizontal, 10) }
            FetchButton()
            PullPreviewButton()
            PushPreviewButton()
        }
        .frame(height: 52)
        .padding(.horizontal, 4)
        .background(Theme.canvas)          // the toolbar sits on the canvas, not on a panel
        .background(WindowDragArea())
    }
}
