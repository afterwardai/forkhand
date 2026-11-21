import SwiftUI
import ForkhandCore

/// A note you wrote on one line of a diff. Kept on this Mac, per repository, until you delete it; nothing is sent anywhere.
struct LineNote: Identifiable, Codable, Hashable {
    var id = UUID()
    var repo: String
    var path: String
    /// "R" for a line in the new file (added or unchanged), "L" for a removed line.
    var side: String
    var line: Int
    var text: String
    var date = Date()

    static let key = "lineNotes.v1"
    static func load() -> [LineNote] {
        guard let d = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([LineNote].self, from: d)) ?? []
    }
    static func save(_ notes: [LineNote]) {
        if let d = try? JSONEncoder().encode(notes) { UserDefaults.standard.set(d, forKey: key) }
    }
}

extension AppState {
    private var noteRepo: String { repo?.url.path ?? "" }
    func notes(path: String, side: String, line: Int) -> [LineNote] {
        lineNotes.filter { $0.repo == noteRepo && $0.path == path && $0.side == side && $0.line == line }
    }
    func addNote(path: String, side: String, line: Int, text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        lineNotes.append(LineNote(repo: noteRepo, path: path, side: side, line: line, text: t))
    }
    func deleteNote(_ id: UUID) { lineNotes.removeAll { $0.id == id } }
}

/// The comments under one diff line: notes you wrote, comments from the pull request on GitHub, and the box to write a new one.
struct LineNotesBlock: View {
    @Environment(AppState.self) private var state
    let path: String, side: String, line: Int
    let remote: [InlineComment]
    let composing: Bool
    let lead: CGFloat
    let close: () -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        let mine = state.notes(path: path, side: side, line: line)
        if !mine.isEmpty || !remote.isEmpty || composing {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(remote.enumerated()), id: \.offset) { _, c in
                    card(author: c.author, text: c.body, tag: "GitHub", delete: nil)
                }
                ForEach(mine) { n in card(author: "You", text: n.text, tag: "Note", delete: { state.deleteNote(n.id) }) }
                if composing { composer }
            }
            .padding(.leading, lead + 8).padding(.vertical, 6).padding(.trailing, 12)
            .frame(width: 640 + lead, alignment: .leading)
            .background(Theme.card.opacity(0.6))
        }
    }

    private func card(author: String, text: String, tag: String, delete: (() -> Void)?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(verbatim: author).font(Theme.Font.bodyStrong)
                Text(verbatim: tag).font(.scaled(size: 11)).foregroundStyle(Theme.faint)
                Spacer(minLength: 0)
                if let delete {
                    Button(action: delete) { Image(systemName: "trash").font(.scaled(size: 11)).accessibilityLabel("Delete this note") }
                        .buttonStyle(.plain).foregroundStyle(Theme.faint).help("Delete this note")
                }
            }
            Text(verbatim: text).font(.scaled(size: 12.5)).foregroundStyle(Theme.foreground).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.background, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.line))
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Comment on line \(line)", text: $draft, axis: .vertical).textFieldStyle(.plain).font(.scaled(size: 12.5)).lineLimit(2...8)
                .focused($focused).padding(8)
                .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.borderStrong))
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { draft = ""; close() }.buttonStyle(PrimerButtonStyle(variant: .outline)).keyboardShortcut(.cancelAction)
                Button("Comment") { state.addNote(path: path, side: side, line: line, text: draft); draft = ""; close() }
                    .buttonStyle(PrimerButtonStyle(variant: .default)).keyboardShortcut(.return, modifiers: .command)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .onAppear { focused = true }
    }
}
