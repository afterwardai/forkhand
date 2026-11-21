import SwiftUI
import ForkhandCore

/// The files of a pull request and the diff of the one chosen, side by side. In a panel it has a fixed height; in the full view it fills the window.
struct ReviewSplit: View {
    @Environment(AppState.self) private var state
    let pr: PullRequest
    @Binding var selected: String?
    var listDefault: CGFloat = 230
    /// In a narrow pane: the file list on top, the diff under it.
    var stacked = false
    @AppStorage("reviewListWidth") private var storedWidth = 0.0

    var body: some View {
        let detail = state.prDetails[pr.number]
        let risk = detail?.risk ?? []
        let patch = state.prPatches[pr.number] ?? []
        let path = selected ?? Snapshot.file2 ?? risk.first(where: { $0.category != .generated })?.path ?? risk.first?.path
        let file = patch.first { $0.path == path }
        let listW = Binding<Double>(get: { storedWidth > 0 ? storedWidth : Double(listDefault) }, set: { storedWidth = $0 })
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            if stacked {
                ReviewFileList(files: risk, selected: path, showReason: false) { selected = $0 }
                    .frame(height: min(CGFloat(max(risk.count, 2)) * 28 + 36, 210)).clipped().background(Theme.card)
                Rectangle().fill(Theme.line).frame(height: 1)
            } else {
                ReviewFileList(files: risk, selected: path, showReason: listW.wrappedValue >= 260) { selected = $0 }
                    .frame(width: CGFloat(listW.wrappedValue)).background(Theme.card)
                ResizeHandle(width: listW, range: 150...520, direction: 1, reset: Double(listDefault))
            }
            Group {
                if let file { DiffViewer(file: file, remote: state.prComments[pr.number] ?? []).id(file.id) }
                else if state.prDetailLoading.contains(pr.number) || (detail == nil && state.prDetailError[pr.number] == nil) {
                    VStack(spacing: 8) { ProgressView().controlSize(.small); Text("Loading the diff…").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground) }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Text(risk.isEmpty ? "This pull request has no files." : "Pick a file to read its changes.").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.background)
        }
        .task(id: pr.number) { if !Snapshot.active { await state.loadPRDetail(pr.number) } }
    }
}

/// The changed files, either in reading order (riskiest first) or as a folder tree. A switch at the top chooses, and the choice is remembered.
struct ReviewFileList: View {
    let files: [RiskFile]
    let selected: String?
    var showReason = true
    let pick: (String) -> Void
    @AppStorage("reviewFilesAsTree") private var asTree = false
    @State private var collapsed: Set<String> = []
    @FocusState private var focused: Bool

    private var rows: [FileTreeRow] { FileTree.rows(files, collapsed: collapsed) }
    /// The files in the order they are listed, for moving with the arrow keys.
    private var order: [String] { asTree ? rows.filter { !$0.isFolder }.map(\.path) : files.map(\.path) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                SegmentedTabs(items: [(false, "Risk"), (true, "Tree")], selection: $asTree)
                Spacer(minLength: 0)
                if asTree {
                    IconButton(symbol: collapsed.isEmpty ? "chevron.up.2" : "chevron.down.2", help: collapsed.isEmpty ? "Collapse all folders" : "Expand all folders") {
                        collapsed = collapsed.isEmpty ? FileTree.folderPaths(files) : []
                    }
                }
            }.padding(.horizontal, 10).frame(height: 34)
            Rectangle().fill(Theme.line).frame(height: 1)
            PageScroll {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if asTree { ForEach(rows.prefix(Snapshot.active ? 14 : 2000)) { treeRow($0) } }
                    else { ForEach(files.prefix(Snapshot.active ? 9 : 600)) { row($0) } }
                }
            }
        }
        .focusable().focused($focused).focusEffectDisabled()
        .onKeyPress(.downArrow) { step(1); return .handled }
        .onKeyPress(.upArrow) { step(-1); return .handled }
        .onChange(of: selected) { _, p in if let p { collapsed.subtract(FileTree.ancestors(of: p, in: files)) } }       // a chosen file is never hidden
    }

    private func step(_ d: Int) {
        let list = order
        guard !list.isEmpty else { return }
        let i = list.firstIndex { $0 == selected }.map { min(max($0 + d, 0), list.count - 1) } ?? 0
        pick(list[i])
    }

    // MARK: tree

    private func treeRow(_ r: FileTreeRow) -> some View {
        let indent = CGFloat(r.depth) * 14
        if r.isFolder {
            let open = !collapsed.contains(r.path)
            return AnyView(Button { if open { collapsed.insert(r.path) } else { collapsed.remove(r.path) } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.scaled(size: 8, weight: .bold)).rotationEffect(.degrees(open ? 90 : 0)).foregroundStyle(Theme.faint).frame(width: 10).accessibilityHidden(true)
                    Image(systemName: open ? "folder.fill" : "folder").font(.scaled(size: 11)).foregroundStyle(Theme.mutedForeground).accessibilityHidden(true)
                    Text(verbatim: r.name).font(.scaled(size: 12, weight: .medium)).foregroundStyle(Theme.foreground).lineLimit(1).truncationMode(.head)
                    Spacer(minLength: 4)
                    if !open { Text("\(r.fileCount)").foregroundStyle(Theme.faint) }
                    Text(verbatim: "+\(r.additions)").foregroundStyle(Theme.success)
                    Text(verbatim: "−\(r.deletions)").foregroundStyle(Theme.danger)
                }
                .font(.scaled(size: 11.5).monospacedDigit())
                .padding(.leading, 10 + indent).padding(.trailing, 12).frame(height: 25).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain))
        }
        let on = r.path == selected
        return AnyView(Button { focused = true; pick(r.path) } label: {
            HStack(spacing: 6) {
                Color.clear.frame(width: 10)
                Image(systemName: "doc.text").font(.scaled(size: 11)).foregroundStyle(Theme.faint).accessibilityHidden(true)
                Text(verbatim: r.name).font(.scaled(size: 12)).foregroundStyle(Theme.foreground).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                RiskMeter(score: r.score).frame(width: 22)
                Text(verbatim: "+\(r.additions)").foregroundStyle(Theme.success)
                Text(verbatim: "−\(r.deletions)").foregroundStyle(Theme.danger)
            }
            .font(.scaled(size: 11.5).monospacedDigit())
            .padding(.leading, 10 + indent).padding(.trailing, 12).frame(height: 25).frame(maxWidth: .infinity, alignment: .leading)
            .background(on ? Theme.accentFill : .clear)
            .overlay(alignment: .leading) { if on { Rectangle().fill(Theme.primary).frame(width: 2) } }
            .contentShape(Rectangle())
        }.buttonStyle(.plain).help(r.path))
    }

    // MARK: reading order

    private func row(_ r: RiskFile) -> some View {
        let on = r.path == selected
        let dir = (r.path as NSString).deletingLastPathComponent, name = (r.path as NSString).lastPathComponent
        let why = r.reasons.first { !["Generated", r.category.rawValue].contains($0) }
        return Button { focused = true; pick(r.path) } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: name).font(.scaled(size: 12.5, weight: .medium)).foregroundStyle(Theme.foreground).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(verbatim: "+\(r.additions)").foregroundStyle(Theme.success)
                    Text(verbatim: "−\(r.deletions)").foregroundStyle(Theme.danger)
                }.font(.scaled(size: 11.5).monospacedDigit())
                HStack(spacing: 6) {
                    RiskMeter(score: r.score).frame(width: 28)
                    Text(verbatim: r.category.rawValue).foregroundStyle(r.category == .generated ? Theme.faint : Theme.mutedForeground).lineLimit(1).fixedSize()
                    if let why, showReason { Text(verbatim: why).foregroundStyle(Theme.warning).lineLimit(1) }
                    Text(verbatim: dir.isEmpty ? "" : dir + "/").foregroundStyle(Theme.faint).lineLimit(1).truncationMode(.head)
                    Spacer(minLength: 0)
                }.font(.scaled(size: 11))
            }
            .padding(.horizontal, 12).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
            .background(on ? Theme.accentFill : .clear)
            .overlay(alignment: .leading) { if on { Rectangle().fill(Theme.primary).frame(width: 2) } }
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
            .contentShape(Rectangle())
        }.buttonStyle(.plain).help(([r.path] + r.reasons.filter { $0 != "Generated" }).joined(separator: "\n"))
    }
}

/// The whole window given to reading one pull request's code: the file list on the left, the diff filling the rest.
struct CodeReviewOverlay: View {
    @Environment(AppState.self) private var state
    let pr: PullRequest
    @State private var selected: String?

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea().onTapGesture { state.fullReview = nil }
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    PRIcon(color: pr.isDraft ? Theme.mutedForeground : Theme.success, size: 15)
                    Text(verbatim: pr.title).font(Theme.Font.headline).lineLimit(1).opensPR(pr.number, before: { state.fullReview = nil })
                    Text(verbatim: Theme.prNumber(pr.number)).font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.faint)
                    Text(verbatim: "+\(pr.additions)").font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.success)
                    Text(verbatim: "−\(pr.deletions)").font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.danger)
                    Spacer(minLength: 8)
                    Button { state.fullReview = nil; state.openPR(pr.number) } label: { Label("Back to the panel", systemImage: "sidebar.right") }
                        .buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm))
                    if let u = pr.url ?? state.prURL(pr.number) {
                        Button { NSWorkspace.shared.open(u) } label: { Label("View on GitHub", systemImage: "arrow.up.right.square") }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm))
                    }
                    IconButton(symbol: "xmark", help: "Close (Esc)") { state.fullReview = nil }.keyboardShortcut(.cancelAction)
                }.padding(.horizontal, 16).frame(height: 43).background(Theme.card)
                Rectangle().fill(Theme.line).frame(height: 1)
                ReviewSplit(pr: pr, selected: $selected, listDefault: 320)
            }
            .background(Theme.background)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xl))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.xl).strokeBorder(Theme.lineStrong))
            .shadow(color: .black.opacity(0.6), radius: 30, y: 12)
            .padding(22)
        }
        .onAppear { selected = state.fullReview?.path }
    }
}
