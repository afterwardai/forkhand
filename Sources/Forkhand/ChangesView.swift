import SwiftUI
import ForkhandCore

/// The working tree, as in GitHub Desktop: one list with a checkbox per file (and per line in the diff) choosing what goes into the commit.
struct ChangesView: View {
    @Environment(AppState.self) private var state
    @AppStorage("changesWidth") private var width = 400.0
    @State private var selPath: String?
    @State private var fileDiff: FileDiff?
    @State private var query = ""
    @State private var kind: Kind = .all
    @State private var discarding: [FileChange]?
    @State private var showCoAuthor = false
    @State private var coName = ""
    @State private var coEmail = ""
    @FocusState private var focused: Bool
    /// The sidebar shows the working tree, or the commits on this branch.
    enum Tab: Hashable { case changes, commits }
    @State private var tab: Tab = Snapshot.view == "shell-changes-commits" ? .commits : .changes
    @State private var commit: Commit?

    enum Kind: String, CaseIterable, Identifiable {
        case all = "All files", included = "Included in commit", excluded = "Not included", new = "New files", modified = "Modified files", deleted = "Deleted files"
        var id: String { rawValue }
    }

    private var visible: [FileChange] {
        state.changes.filter { f in
            if !query.isEmpty && !f.path.localizedCaseInsensitiveContains(query) { return false }
            switch kind {
            case .all: return true
            case .included: return state.selection[f.path] != nil
            case .excluded: return state.selection[f.path] == nil
            case .new: return f.isUntracked || f.index == "A"
            case .modified: return f.index == "M" || f.worktree == "M"
            case .deleted: return f.index == "D" || f.worktree == "D"
            }
        }
    }

    var body: some View {
        @Bindable var state = state
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                UnderlineTabs(items: [(value: Tab.changes, title: "Changes", count: state.changes.isEmpty ? nil : state.changes.count), (value: Tab.commits, title: "Commits", count: state.ahead > 0 ? state.ahead : nil)], selection: $tab)
                    .padding(.horizontal, 6).padding(.top, 4)
                if tab == .commits { ChangesCommitsList(selected: $commit) } else {
                filterBar
                header
                Rectangle().fill(Theme.line).frame(height: 1)
                PageScroll {
                    LazyVStack(alignment: .leading, spacing: 0) { ForEach(visible) { row($0) } }
                }
                .overlay {
                    if state.changes.isEmpty {
                        ContentUnavailableView("No local changes", systemImage: "checkmark.circle", description: Text("Edit a file and it will show up here."))
                    } else if visible.isEmpty {
                        Text("No files match.").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground)
                    }
                }
                if !state.stashList.isEmpty { stashRow }
                Rectangle().fill(Theme.line).frame(height: 1)
                commitBox
                }
            }
            .frame(width: CGFloat(width)).background(Theme.card)

            ResizeHandle(width: $width, range: 320...640, direction: 1, reset: 400)

            Group {
                if tab == .commits { ChangesCommitDetail(commit: commit) }
                else if let fileDiff, state.changes.contains(where: { $0.path == fileDiff.path }) {
                    DiffViewer(file: fileDiff, selector: selector(fileDiff.path)).id(fileDiff.id + (fileDiff.status == .added ? "+" : ""))
                } else {
                    ContentUnavailableView("Select a file", systemImage: "doc.text.magnifyingglass", description: Text("Tick a file or a line to include it in the commit. ↑ ↓ to move, Space to tick or untick."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusable().focused($focused).focusEffectDisabled()
        .onAppear { focused = true; Task { await state.loadStashes(); await state.loadAuthor(); await state.loadBranchRules() } }
        .onKeyPress(.downArrow) { move(1); return .handled }
        .onKeyPress(.upArrow) { move(-1); return .handled }
        .onKeyPress(.space) { if let p = selPath { state.toggleFile(p) }; return selPath == nil ? .ignored : .handled }
        .onChange(of: selPath) { _, _ in loadDiff() }
        .onChange(of: state.changes) { _, _ in
            if let p = selPath, !state.changes.contains(where: { $0.path == p }) { selPath = visible.first?.path }
            loadDiff()
        }
        .confirmationDialog(discardTitle, isPresented: Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } }), titleVisibility: .visible, presenting: discarding) { files in
            Button("Discard changes", role: .destructive) { Task { await state.discard(files) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("This can't be undone. The files go back to the last commit; new files are deleted.") }
        .sheet(isPresented: $state.showStashes) { StashSheet() }
    }

    // MARK: list

    private var filterBar: some View {
        HStack(spacing: 6) {
            Menu {
                ForEach(Kind.allCases) { k in Button { kind = k } label: { if kind == k { Label(k.rawValue, systemImage: "checkmark") } else { Text(k.rawValue) } } }
            } label: {
                Image(systemName: kind == .all ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill").font(.scaled(size: 12)).accessibilityLabel("Filter changes")
                    .foregroundStyle(kind == .all ? Theme.mutedForeground : Theme.info).frame(width: 32, height: Theme.Control.md)
                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.input))
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Filter the list")
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.scaled(size: 11)).foregroundStyle(Theme.mutedForeground).accessibilityHidden(true)
                TextField("Filter", text: $query).textFieldStyle(.plain).font(Theme.Font.body)
                if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill").accessibilityLabel("Clear filter") }.buttonStyle(.plain).foregroundStyle(Theme.faint) }
            }
            .padding(.horizontal, 10).frame(height: Theme.Control.md)
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.input))
        }.padding(.horizontal, 12).padding(.vertical, 8)
    }

    private var header: some View {
        HStack(spacing: 10) {
            FileCheck(state: state.allIncluded) { state.toggleAllFiles() }
            Text("\(state.changes.count) changed file\(state.changes.count == 1 ? "" : "s")").font(Theme.Font.bodyStrong)
            Spacer(minLength: 4)
            if state.includedCount != state.changes.count && !state.changes.isEmpty {
                Text("\(state.includedCount) included").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground)
            }
        }
        .padding(.horizontal, 14).frame(height: 32)
        .contextMenu {
            Button("Discard All Changes…") { discarding = state.changes }.disabled(state.changes.isEmpty)
            Button("Stash All Changes…") { Task { await state.stashAll() } }.disabled(state.changes.isEmpty)
        }
    }

    private func row(_ f: FileChange) -> some View {
        let dir = (f.path as NSString).deletingLastPathComponent, name = (f.path as NSString).lastPathComponent
        let selected = selPath == f.path
        return HStack(spacing: 10) {
            FileCheck(state: state.inclusion(f.path)) { state.toggleFile(f.path) }
            (Text(dir.isEmpty ? "" : dir + "/").foregroundStyle(Theme.mutedForeground) + Text(name).foregroundStyle(Theme.foreground).fontWeight(.medium))
                .font(Theme.Font.body).lineLimit(1).truncationMode(.head)
            Spacer(minLength: 4)
            StatusGlyph(file: f)
        }
        .padding(.horizontal, 14).frame(height: 29)
        .actionRow(selected: selected, radius: 0)
        .contentShape(Rectangle())
        .onTapGesture { focused = true; selPath = f.path }
        .contextMenu { fileMenu(f) }
    }

    @ViewBuilder private func fileMenu(_ f: FileChange) -> some View {
        let dir = (f.path as NSString).deletingLastPathComponent, ext = (f.path as NSString).pathExtension
        let abs = state.repo?.url.appendingPathComponent(f.path)
        Button(state.inclusion(f.path) == .none ? "Include in Commit" : "Leave Out of Commit") { state.toggleFile(f.path) }
        Divider()
        Button("Discard Changes…") { discarding = [f] }
        Button("Discard All Changes…") { discarding = state.changes }
        Button("Stash All Changes…") { Task { await state.stashAll() } }
        Divider()
        Button("Ignore File (Add to .gitignore)") { Task { await state.ignore(f.path) } }
        if !dir.isEmpty { Button("Ignore Folder (Add to .gitignore)") { Task { await state.ignore(dir + "/") } } }
        if !ext.isEmpty { Button("Ignore All .\(ext) Files (Add to .gitignore)") { Task { await state.ignore("*." + ext) } } }
        Divider()
        Button("Copy File Path") { copy(abs?.path ?? f.path) }
        Button("Copy Relative File Path") { copy(f.path) }
        Divider()
        Button("Reveal in Finder") { if let abs { NSWorkspace.shared.activateFileViewerSelecting([abs]) } }
        Button("Open with Default Program") { if let abs { NSWorkspace.shared.open(abs) } }.disabled(f.index == "D" || f.worktree == "D")
    }

    private func copy(_ s: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string) }

    private var discardTitle: String {
        guard let d = discarding else { return "" }
        return d.count == 1 ? "Discard changes to \((d[0].path as NSString).lastPathComponent)?" : "Discard changes to \(d.count) files?"
    }

    private var stashRow: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Theme.line).frame(height: 1)
            Button { state.showStashes = true } label: {
                HStack(spacing: 10) {
                    Image(systemName: "tray.2").font(.scaled(size: 13)).foregroundStyle(Theme.warning).accessibilityHidden(true)
                    Text("Stashed Changes").font(Theme.Font.bodyStrong)
                    Counter(n: state.stashList.count)
                    Spacer()
                    Image(systemName: "chevron.right").font(.scaled(size: 11, weight: .semibold)).foregroundStyle(Theme.mutedForeground).accessibilityHidden(true)
                }.padding(.horizontal, 14).frame(height: 36).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
    }

    // MARK: commit box

    private var commitBox: some View {
        @Bindable var state = state
        let branch = state.currentBranch ?? "HEAD"
        let n = state.includedCount
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Avatar(login: state.authorName, email: state.authorEmail.isEmpty ? nil : state.authorEmail, size: 26)
                TextField(state.commitSummaryPlaceholder, text: $state.commitSummary).textFieldStyle(.plain).font(Theme.Font.body)
                    .padding(.horizontal, 10).frame(height: Theme.Control.md)
                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.input))
            }
            VStack(spacing: 0) {
                TextEditor(text: $state.commitDescription).font(Theme.Font.body).scrollContentBackground(.hidden).padding(6).frame(height: 76)
                    .overlay(alignment: .topLeading) {
                        if state.commitDescription.isEmpty { Text("Description").font(Theme.Font.body).foregroundStyle(Theme.mutedForeground).padding(.horizontal, 11).padding(.vertical, 11).allowsHitTesting(false) }
                    }
                HStack(spacing: 8) {
                    Button { showCoAuthor.toggle() } label: { Image(systemName: "person.badge.plus").font(.scaled(size: 12)).accessibilityLabel("Add co-authors") }
                        .buttonStyle(.plain).foregroundStyle(state.coAuthors.isEmpty ? Theme.mutedForeground : Theme.info).help("Add co-authors")
                        .popover(isPresented: $showCoAuthor) { coAuthorPopover }
                    ForEach(state.coAuthors, id: \.self) { c in
                        HStack(spacing: 4) { Text(c.components(separatedBy: " <").first ?? c).font(Theme.Font.caption)
                            Button { state.coAuthors.removeAll { $0 == c } } label: { Image(systemName: "xmark").font(.scaled(size: 8, weight: .bold)).accessibilityLabel("Remove co-author") }.buttonStyle(.plain) }
                            .padding(.horizontal, 6).padding(.vertical, 2).background(Theme.muted, in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
                    }
                    Spacer()
                }.padding(.horizontal, 10).padding(.bottom, 8)
            }
            .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.input))
            if let rules = state.branchRules[branch], rules > 0 {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.scaled(size: 12)).foregroundStyle(Theme.warning).accessibilityHidden(true)
                    Text("\(rules) rule\(rules == 1 ? "" : "s") apply to the branch **\(branch)**. Pushing may be blocked unless you can bypass them. Proceed with caution.")
                        .font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
                }
            }
            Button { Task { await state.commit() } } label: {
                Text("Commit \(n) file\(n == 1 ? "" : "s") to **\(branch)**").frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimerButtonStyle(variant: .default, size: .lg)).disabled(n == 0)
        }.padding(10)
    }

    private var coAuthorPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Add a co-author").font(Theme.Font.headline)
            TextField("Name", text: $coName).textFieldStyle(.roundedBorder)
            TextField("Email", text: $coEmail).textFieldStyle(.roundedBorder)
            Text("Adds a Co-authored-by line to the commit, so GitHub credits them.").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
            HStack { Spacer(); Button("Add") {
                let n = coName.trimmingCharacters(in: .whitespaces), e = coEmail.trimmingCharacters(in: .whitespaces)
                guard !n.isEmpty, e.contains("@") else { return }
                state.coAuthors.append("\(n) <\(e)>"); coName = ""; coEmail = ""; showCoAuthor = false
            }.buttonStyle(PrimerButtonStyle(variant: .default, size: .sm)) }
        }.padding(12).frame(width: 280)
    }

    // MARK: diff and keyboard

    private func selector(_ path: String) -> DiffSelector {
        DiffSelector(lineOn: { state.isLineIncluded(path, $0) }, toggleLine: { state.toggleLine(path, $0) },
                     hunkState: { state.hunkInclusion(path, hunk: $0) }, toggleHunk: { state.toggleHunk(path, hunk: $0) })
    }

    private func move(_ delta: Int) {
        let list = visible
        guard !list.isEmpty else { return }
        let cur = list.firstIndex { $0.path == selPath }
        selPath = list[cur.map { min(max($0 + delta, 0), list.count - 1) } ?? 0].path
    }

    private func loadDiff() {
        guard let p = selPath, let f = state.changes.first(where: { $0.path == p }) else { fileDiff = nil; return }
        Task {
            let d = await state.workingDiff(path: p, untracked: f.isUntracked)
            guard selPath == p else { return }
            state.noteDiff(d)
            fileDiff = d
        }
    }
}

/// A file's checkbox: empty, ticked, or a dash when only some lines are included.
struct FileCheck: View {
    let state: AppState.Inclusion
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 4).fill(state == .none ? Color.clear : Theme.primary)
                RoundedRectangle(cornerRadius: 4).strokeBorder(state == .none ? Theme.input : Theme.primary, lineWidth: 1)
                if state == .all { Image(systemName: "checkmark").font(.scaled(size: 9, weight: .bold)).foregroundStyle(.white).accessibilityHidden(true) }
                if state == .some { Image(systemName: "minus").font(.scaled(size: 9, weight: .bold)).foregroundStyle(.white).accessibilityHidden(true) }
            }.frame(width: 16, height: 16).contentShape(Rectangle())
        }.buttonStyle(.plain).help(state == .none ? "Include in the commit" : "Leave out of the commit").accessibilityLabel("Include in the commit").accessibilityValue(state == .all ? "Included" : state == .some ? "Partly included" : "Not included")
    }
}

/// The small coloured square at the end of a row: added, modified, deleted, renamed.
struct StatusGlyph: View {
    let file: FileChange
    var body: some View {
        let code: Character = file.isUntracked ? "A" : (file.index != " " && file.index != "?" ? file.index : file.worktree)
        let (symbol, color): (String, Color) = switch code {
        case "A": ("plus", Theme.success)
        case "D": ("minus", Theme.danger)
        case "R": ("arrow.right", Theme.info)
        default: ("circle.fill", Theme.warning)
        }
        Image(systemName: symbol).font(.scaled(size: code == "M" ? 6 : 8, weight: .bold)).foregroundStyle(color)
            .frame(width: 18, height: 18)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(color.opacity(0.4)))
            .help(code == "A" ? "New file" : code == "D" ? "Deleted" : code == "R" ? "Renamed" : "Modified").accessibilityLabel(code == "A" ? "New file" : code == "D" ? "Deleted" : code == "R" ? "Renamed" : "Modified")
    }
}

/// The stash list: what was set aside, with Restore and Discard on each.
struct StashSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State private var files: [String: [String]] = [:]
    @State private var dropping: StashEntry?

    var body: some View {
        VStack(spacing: 0) {
            HStack { Text("Stashed Changes").font(Theme.Font.title); Spacer(); Button("Done") { dismiss() }.buttonStyle(PrimerButtonStyle(variant: .default)) }.padding(16)
            Rectangle().fill(Theme.line).frame(height: 1)
            if state.stashList.isEmpty {
                Text("Nothing is stashed.").font(Theme.Font.body).foregroundStyle(Theme.mutedForeground).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(state.stashList) { e in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(e.message).font(Theme.Font.bodyStrong).lineLimit(2)
                                        Text("\(e.ref) · \(e.when)").font(Theme.Font.mono).foregroundStyle(Theme.mutedForeground)
                                    }
                                    Spacer()
                                    Button("Discard") { dropping = e }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm))
                                    Button("Restore") { Task { await state.restoreStash(e.ref) } }.buttonStyle(PrimerButtonStyle(variant: .default, size: .sm))
                                }
                                if let list = files[e.ref], !list.isEmpty {
                                    Text(list.prefix(6).joined(separator: "\n") + (list.count > 6 ? "\n+ \(list.count - 6) more" : "")).font(Theme.Font.mono).foregroundStyle(Theme.mutedForeground)
                                }
                            }.padding(.horizontal, 20).padding(.vertical, 10)
                            .overlay(alignment: .bottom) { Rectangle().fill(Theme.borderMuted).frame(height: 1) }
                        }
                    }
                }
            }
        }
        .frame(width: 560, height: 420).background(Theme.popover)
        .task { await state.loadStashes(); for e in state.stashList { if let r = state.repo { files[e.ref] = await r.stashFiles(e.ref) } } }
        .confirmationDialog("Discard this stash?", isPresented: Binding(get: { dropping != nil }, set: { if !$0 { dropping = nil } }), titleVisibility: .visible, presenting: dropping) { e in
            Button("Discard stash", role: .destructive) { Task { await state.dropStash(e.ref) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("The stashed changes are deleted. This can't be undone.") }
    }
}
