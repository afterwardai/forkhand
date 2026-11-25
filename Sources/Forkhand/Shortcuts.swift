import SwiftUI
import ForkhandCore

/// The keys that work everywhere, in one place. Opened with ? in the palette or from the Help menu.
struct ShortcutsSheet: View {
    @Environment(AppState.self) private var state
    private let keys: [(String, String)] = [
        ("⌘K", "Jump to a page or run a command"), ("⌘B", "Search branches"), ("⌘1 to ⌘9", "Go to a page"),
        ("J  K", "Move down or up in Decide"), ("⏎", "Accept, in Decide"), ("S", "Skip, in Decide"),
        ("⌘[  ⌘]", "Back and forward along the path"), ("⌘+  ⌘−", "Text size"), ("Esc", "Close a panel or the palette"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Keyboard shortcuts").font(.scaled(size: 17, weight: .medium))
            Text("Every list works the same way.").font(Theme.Font.body).foregroundStyle(Theme.dim).padding(.bottom, 8)
            ForEach(keys, id: \.0) { k in
                HStack(spacing: 14) {
                    Text(verbatim: k.0).font(Theme.Font.mono).frame(width: 96, alignment: .leading)
                    Text(k.1).font(Theme.Font.body).foregroundStyle(Theme.dim)
                    Spacer(minLength: 0)
                }.padding(.vertical, 4)
            }
            HStack { Spacer(); Button("Close") { state.showShortcuts = false }.buttonStyle(PrimerButtonStyle(variant: .outline)).keyboardShortcut(.cancelAction) }.padding(.top, 10)
        }
        .padding(20).frame(width: 440).background(Theme.panel)
    }
}
