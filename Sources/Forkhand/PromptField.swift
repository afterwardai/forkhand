import SwiftUI

/// A multi-line input that stays fast with a very long paste. SwiftUI's growing `TextField` measures the whole text on every layout pass, which
/// froze the app on a pasted report; this is a text editor in a frame whose height is worked out from a cheap estimate, so the text scrolls inside it.
/// Return sends; Shift-Return starts a new line.
struct PromptField: View {
    @Binding var text: String
    var placeholder: String
    var minLines = 3
    var maxLines = 10
    var focus: FocusState<Bool>.Binding
    var onSubmit: () -> Void = {}

    private var lines: Int {
        // Newlines plus a rough count of wrapped lines; capped, so the estimate costs nothing on a huge text.
        let sample = text.utf8.prefix(20_000)
        let breaks = sample.reduce(0) { $0 + ($1 == 10 ? 1 : 0) }
        return min(maxLines, max(minLines, breaks + 1 + sample.count / 90))
    }

    var body: some View {
        TextEditor(text: $text)
            .font(Theme.Font.body).scrollContentBackground(.hidden).focused(focus)
            .frame(height: CGFloat(lines) * 19 + 4)
            .overlay(alignment: .topLeading) {
                if text.isEmpty { Text(placeholder).font(Theme.Font.body).foregroundStyle(Theme.faint).padding(.leading, 5).padding(.top, 8).allowsHitTesting(false) }
            }
            .onKeyPress(.return, phases: .down) { press in
                if press.modifiers.contains(.shift) { return .ignored }
                onSubmit(); return .handled
            }
    }
}
