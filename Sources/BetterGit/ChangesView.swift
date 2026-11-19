import SwiftUI
import BetterGitCore

struct ChangesView: View {
    @Environment(AppState.self) private var state
    @AppStorage("changesWidth") private var width = 380.0
    @State private var selKey: String?
    @State private var fileDiff: FileDiff?
    @FocusState private var focused: Bool

    private struct Item: Identifiable {
        let file: FileChange
        let staged: Bool
        var id: String { "\(staged ? "S" : "U"):\(file.path)" }
    }

    private var staged: [Item] { state.changes.filter(\.isStaged).map { Item(file: $0, staged: true) } }
    private var unstaged: [Item] { state.changes.filter(\.isUnstaged).map { Item(file: $0, staged: false) } }
    private var items: [Item] { staged + unstaged }

    var body: some View {
        @Bindable var state = state
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if !staged.isEmpty { header("Staged", staged.count); ForEach(staged) { row($0) } }
                        if !unstaged.isEmpty { header("Changes", unstaged.count); ForEach(unstaged) { row($0) } }
                    }
                }
                .overlay {
                    if state.changes.isEmpty {
                        ContentUnavailableView("Working tree is clean", systemImage: "checkmark.circle",
                                               description: Text("Edit a file and it will show up here."))
                    }
                }
                Divider().overlay(Theme.line)
                VStack(alignment: .leading, spacing: 8) {
                    TextEditor(text: $state.commitMessage)
                        .font(.body).scrollContentBackground(.hidden)
                        .padding(6).frame(height: 76)
                        .background(Theme.inset, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
                        .overlay(alignment: .topLeading) {
                            if state.commitMessage.isEmpty {
                                Text("Commit message").foregroundStyle(Theme.faint).padding(.horizontal, 11).padding(.vertical, 14)
                                    .allowsHitTesting(false)
                            }
                        }
                    Button { Task { await state.commit() } } label: {
                        Text("Commit \(staged.count) file\(staged.count == 1 ? "" : "s")").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PrimerButtonStyle(primary: true))
                    .disabled(state.commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || staged.isEmpty)
                }
                .padding(12)
            }
            .frame(width: CGFloat(width))
            .background(Theme.panel)

            ResizeHandle(width: $width, range: 280...620, direction: 1, reset: 380)

            Group {
                if let fileDiff { DiffViewer(file: fileDiff).id(fileDiff.id + (fileDiff.status == .added ? "+" : "")) }
                else {
                    ContentUnavailableView("Select a file", systemImage: "doc.text.magnifyingglass",
                                           description: Text("↑ ↓ to move, Space to stage or unstage."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusable().focused($focused).focusEffectDisabled()
        .onAppear { focused = true }
        .onKeyPress(.downArrow) { move(1); return .handled }
        .onKeyPress(.upArrow) { move(-1); return .handled }
        .onKeyPress(characters: CharacterSet(charactersIn: "j")) { _ in move(1); return .handled }
        .onKeyPress(characters: CharacterSet(charactersIn: "k")) { _ in move(-1); return .handled }
        .onKeyPress(.space) { toggleSelected(); return .handled }
        .onChange(of: selKey) { _, _ in loadDiff() }
        .onChange(of: state.changes) { _, _ in
            if let k = selKey, !items.contains(where: { $0.id == k }) { selKey = items.first?.id }
            loadDiff()
        }
    }

    private func header(_ title: String, _ n: Int) -> some View {
        HStack { Text(title); Spacer(); Text("\(n)").monospacedDigit() }
            .font(.caption.weight(.semibold)).foregroundStyle(Theme.dim)
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 4)
    }

    private func row(_ it: Item) -> some View {
        let code = it.staged ? it.file.index : (it.file.worktree == "?" ? "U" : it.file.worktree)
        let dir = (it.file.path as NSString).deletingLastPathComponent
        let name = (it.file.path as NSString).lastPathComponent
        return HStack(spacing: 8) {
            Text(String(code)).font(.system(.caption, design: .monospaced).bold())
                .frame(width: 18).foregroundStyle(color(code))
            (Text(dir.isEmpty ? "" : dir + "/").foregroundStyle(Theme.dim) + Text(name).foregroundStyle(Theme.text).fontWeight(.medium))
                .font(.callout).lineLimit(1).truncationMode(.head)
            Spacer(minLength: 4)
            Button { Task { it.staged ? await state.unstage(it.file) : await state.stage(it.file) } } label: {
                Image(systemName: it.staged ? "minus.circle" : "plus.circle")
            }.buttonStyle(.borderless).help(it.staged ? "Unstage" : "Stage")
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .actionRow(selected: selKey == it.id, radius: 0)
        .contentShape(Rectangle())
        .onTapGesture { focused = true; selKey = it.id }
    }

    private func move(_ delta: Int) {
        let list = items
        guard !list.isEmpty else { return }
        let cur = list.firstIndex { $0.id == selKey }
        let next = cur.map { min(max($0 + delta, 0), list.count - 1) } ?? 0
        selKey = list[next].id
    }

    private func toggleSelected() {
        guard let it = items.first(where: { $0.id == selKey }) else { return }
        // Keep the cursor on this file after it moves between sections.
        selKey = "\(it.staged ? "U" : "S"):\(it.file.path)"
        Task { it.staged ? await state.unstage(it.file) : await state.stage(it.file) }
    }

    private func loadDiff() {
        guard let it = items.first(where: { $0.id == selKey }) else { fileDiff = nil; return }
        let key = it.id
        Task {
            let d = await state.fileDiff(path: it.file.path, staged: it.staged, untracked: it.file.worktree == "?")
            if selKey == key { fileDiff = d }
        }
    }

    private func color(_ c: Character) -> Color {
        switch c { case "A", "U": Theme.good; case "D": Theme.bad; case "M": Theme.warn; case "R": Theme.accent; default: Theme.dim }
    }
}
