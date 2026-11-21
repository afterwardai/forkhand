import SwiftUI
import AppKit

/// Makes a pull request's title (or number) open that pull request's page. It works inside rows that are themselves buttons: the title takes
/// the click, the rest of the row keeps its own. Hold ⌘ to add the page to Views and stay where you are.
private struct OpensPR: ViewModifier {
    @Environment(AppState.self) private var state
    let number: Int?
    let before: (() -> Void)?
    @State private var hover = false

    func body(content: Content) -> some View {
        if let number {
            content
                .overlay(alignment: .bottom) { if hover { Rectangle().fill(Theme.accent).frame(height: 1).offset(y: 1) } }
                .brightness(hover ? 0.12 : 0)
                .contentShape(Rectangle())
                .onHover { h in
                    hover = h
                    if h { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                }
                .onDisappear { if hover { NSCursor.pop() } }
                .highPriorityGesture(TapGesture().onEnded { before?(); state.openPR(number) })
                .help("Open pull request \(Theme.prNumber(number)). Hold ⌘ to add it to Views.")
                .accessibilityAddTraits(.isLink)
        } else {
            content
        }
    }
}

extension View {
    /// `before` runs first, for a title shown on something that covers the page (an overlay) and must get out of the way.
    func opensPR(_ number: Int?, before: (() -> Void)? = nil) -> some View { modifier(OpensPR(number: number, before: before)) }
}
