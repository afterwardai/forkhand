import SwiftUI
import BetterGitCore

/// Commit detail: a compact header, a selectable file list, and the selected file's diff.
/// Choosing a file replaces the viewer's content (no inline expansion), so the layout never jumps.
struct CommitDetail: View {
    let row: GraphRow?
    let files: [FileDiff]
    @Environment(AppState.self) private var state
    @State private var selectedPath: String? = Snapshot.file

    var body: some View {
        if let c = row?.commit {
            let selected = files.first { $0.path == selectedPath } ?? files.first
            VStack(spacing: 0) {
                header(c)
                commitIntent(c)
                Rectangle().fill(Theme.line).frame(height: 1)
                if files.isEmpty {
                    ContentUnavailableView("No file changes", systemImage: "doc",
                                           description: Text("Merge commits and empty commits have no changes of their own."))
                        .frame(maxHeight: .infinity)
                } else {
                    if files.count > 1 {
                        FileList(files: files, selected: selected?.path) { selectedPath = $0 }
                            .frame(height: min(CGFloat(files.count) * 30 + 12, 210))
                        Rectangle().fill(Theme.line).frame(height: 1)
                    }
                    if let f = selected { DiffViewer(file: f).id(f.id) }
                }
            }
        } else {
            ContentUnavailableView("Select a commit", systemImage: "point.topleft.down.to.point.bottomright.curvepath",
                                   description: Text("Its changes appear here."))
        }
    }

    /// Only agent-written commits get the card, matched by time and branch, so it says "probably".
    @ViewBuilder private func commitIntent(_ c: Commit) -> some View {
        if c.attribution != .human, state.sessionsLoaded || state.sessionsLoading {
            let found = SessionLinker.sessions(in: state.sessions, forCommitAt: c.date, branches: c.refs.filter { $0.kind == .local || $0.kind == .head }.map(\.name))
            if !found.isEmpty {
                IntentCard(sessions: Array(found.prefix(3)), loading: false, approximate: true).padding(.horizontal, 16).padding(.bottom, 12)
            }
        }
    }

    private func header(_ c: Commit) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: c.subject).font(.scaled(size: 15, weight: .semibold)).lineLimit(3).textSelection(.enabled)
            HStack(spacing: 8) {
                Avatar(login: c.author, email: c.email, size: 22)
                Text(verbatim: c.author).font(.scaled(size: 13, weight: .medium)).lineLimit(1)
                Text(c.date.formatted(date: .abbreviated, time: .shortened)).font(.scaled(size: 12)).foregroundStyle(Theme.dim)
            }
            attributionLine(c.attribution)
            HStack(spacing: 8) {
                Text(verbatim: c.shortHash).font(.scaled(size: 12, design: .monospaced))
                if let p = c.parents.first {
                    Text("parent").foregroundStyle(Theme.faint)
                    Text(verbatim: String(p.prefix(7))).font(.scaled(size: 12, design: .monospaced))
                }
                Spacer()
                if !files.isEmpty {
                    Text(verbatim: "\(files.count) file\(files.count == 1 ? "" : "s")").foregroundStyle(Theme.dim)
                    Text(verbatim: "+\(files.reduce(0) { $0 + $1.additions })").foregroundStyle(Theme.good)
                    Text(verbatim: "−\(files.reduce(0) { $0 + $1.deletions })").foregroundStyle(Theme.bad)
                }
            }
            .font(.scaled(size: 12).monospacedDigit()).foregroundStyle(Theme.dim).textSelection(.enabled)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.panel)
    }
}

extension CommitDetail {
    /// "Claude Opus 5.5 co-authored this", or "Written by Claude", or "Automated". Nothing for plain human commits.
    @ViewBuilder func attributionLine(_ a: Attribution) -> some View {
        switch a.role {
        case .human: EmptyView()
        case .assisted, .agent:
            let who = a.model ?? a.agent?.rawValue ?? "An agent"
            Pill(text: a.role == .agent ? "Written by \(who)" : "\(who) co-authored this", color: Theme.done, icon: "sparkle")
        case .bot: Pill(text: "Automated commit", color: Theme.dim, icon: "gearshape.fill")
        }
    }
}

struct FileList: View {
    let files: [FileDiff]
    let selected: String?
    let onSelect: (String) -> Void

    var body: some View {
        SnapScroll(spacing: 0) {
            ForEach(files) { f in
                let isSelected = f.path == selected
                HStack(spacing: 8) {
                    StatusBadge(status: f.status)
                    (Text(verbatim: f.directory.isEmpty ? "" : f.directory + "/").foregroundStyle(Theme.dim)
                     + Text(verbatim: f.name).foregroundStyle(Theme.text).fontWeight(isSelected ? .semibold : .medium))
                        .font(.scaled(size: 13)).lineLimit(1).truncationMode(.head)
                    Spacer(minLength: 6)
                    if f.isBinary { Text("binary").font(.scaled(size: 11)).foregroundStyle(Theme.faint) }
                    else {
                        Text(verbatim: "+\(f.additions)").foregroundStyle(Theme.good)
                        Text(verbatim: "−\(f.deletions)").foregroundStyle(Theme.bad)
                    }
                }
                .font(.scaled(size: 12).monospacedDigit())
                .padding(.horizontal, 12).frame(height: 30)
                .actionRow(selected: isSelected, radius: 0)
                .contentShape(Rectangle())
                .onTapGesture { onSelect(f.path) }
            }
        }
    }
}
