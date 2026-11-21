import SwiftUI
import ForkhandCore

/// Commit detail, laid out like a pull request's page: the title with its hash, one line of facts, then tabs. "Files changed" is the file
/// list over the selected file's diff; "Session" is the agent session that probably wrote it, when one is found. Choosing a file replaces
/// the viewer's content (no inline expansion), so the layout never jumps.
struct CommitDetail: View {
    let commit: Commit?
    let files: [FileDiff]
    init(row: GraphRow?, files: [FileDiff]) { commit = row?.commit; self.files = files }
    init(commit: Commit?, files: [FileDiff]) { self.commit = commit; self.files = files }
    @Environment(AppState.self) private var state
    @State private var selectedPath: String? = Snapshot.file
    enum Tab: Hashable { case files, session }
    @State private var tab: Tab = .files
    @State private var copied = false

    var body: some View {
        if let c = commit {
            let selected = files.first { $0.path == selectedPath } ?? files.first
            let sessions = sessions(for: c)
            let current: Tab = sessions.isEmpty ? .files : tab
            VStack(spacing: 0) {
                header(c)
                UnderlineTabs(items: [(value: Tab.files, title: "Files changed", count: files.isEmpty ? nil : files.count)]
                              + (sessions.isEmpty ? [] : [(value: Tab.session, title: "Session", count: sessions.count > 1 ? sessions.count : nil)]), selection: $tab)
                    .padding(.horizontal, 10)
                switch current {
                case .session:
                    PageScroll { IntentCard(sessions: Array(sessions.prefix(3)), loading: false, approximate: true).padding(20) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                case .files:
                    if files.isEmpty {
                        ContentUnavailableView("No file changes", systemImage: "doc",
                                               description: Text("Merge commits and empty commits have no changes of their own."))
                            .frame(maxHeight: .infinity)
                    } else {
                        if files.count > 1 {
                            FileList(files: files, selected: selected?.path) { selectedPath = $0 }
                                .frame(height: min(CGFloat(files.count) * 27 + 10, 190)).clipped()
                            Rectangle().fill(Theme.line).frame(height: 1)
                        }
                        if let f = selected { DiffViewer(file: f).id(f.id) }
                    }
                }
            }
            .background(Theme.background)
            .onChange(of: c.hash) { _, _ in tab = .files }
        } else {
            ContentUnavailableView("Select a commit", systemImage: "point.topleft.down.to.point.bottomright.curvepath",
                                   description: Text("Its changes appear here."))
        }
    }

    /// Only agent-written commits are matched to a session, by time and branch, which is why the card says "probably".
    private func sessions(for c: Commit) -> [AgentSession] {
        guard c.attribution != .human, state.sessionsLoaded || state.sessionsLoading else { return [] }
        return SessionLinker.sessions(in: state.sessions, forCommitAt: c.date, branches: c.refs.filter { $0.kind == .local || $0.kind == .head }.map(\.name))
    }

    private func chip(_ text: String) -> some View {
        Text(verbatim: text).font(Theme.Font.mono).foregroundStyle(Theme.info).lineLimit(1)
            .padding(.horizontal, 7).padding(.vertical, 2).background(Theme.info.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
    }

    private func header(_ c: Commit) -> some View {
        let adds = files.reduce(0) { $0 + $1.additions }, dels = files.reduce(0) { $0 + $1.deletions }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Text(verbatim: c.subject).foregroundStyle(Theme.foreground)
                    .font(.scaled(size: 18, weight: .semibold)).lineLimit(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Spacer(minLength: 8)
                Button {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(c.hash, forType: .string); copied = true
                    Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.scaled(size: 11)).accessibilityLabel(copied ? "Copied" : "Copy the full hash") }
                    .buttonStyle(PrimerButtonStyle(variant: .outline, size: .icon)).help("Copy the full hash")
                if let slug = state.githubSlug, let u = URL(string: "https://github.com/\(slug)/commit/\(c.hash)") {
                    Button { NSWorkspace.shared.open(u) } label: { Image(systemName: "arrow.up.right.square").font(.scaled(size: 11)).accessibilityLabel("View on GitHub") }
                        .buttonStyle(PrimerButtonStyle(variant: .outline, size: .icon)).help("View on GitHub")
                }
            }
            FlowLayout(spacing: 8) {
                HStack(spacing: 6) {
                    Avatar(login: c.author, email: c.email, size: 18)
                    Text(verbatim: c.author).font(Theme.Font.bodyStrong).lineLimit(1)
                    Text(verbatim: "committed \(c.date.formatted(.relative(presentation: .named)))").font(Theme.Font.body).foregroundStyle(Theme.mutedForeground)
                        .help(c.date.formatted(date: .abbreviated, time: .shortened))
                }
                HStack(spacing: 6) {
                    chip(c.shortHash)
                    if let p = c.parents.first {
                        Image(systemName: "arrow.left").font(.scaled(size: 10, weight: .semibold)).foregroundStyle(Theme.faint).accessibilityHidden(true)
                        chip(String(p.prefix(7))).help(c.parents.count > 1 ? "The first of \(c.parents.count) parents" : "Its parent")
                    }
                }
                if !files.isEmpty {
                    HStack(spacing: 6) {
                        Text(verbatim: "+\(adds)").foregroundStyle(Theme.success); Text(verbatim: "−\(dels)").foregroundStyle(Theme.danger)
                        DiffStat(add: adds, del: dels)
                    }.font(Theme.Font.mono.monospacedDigit())
                }
                attributionLine(c.attribution)
            }
        }
        .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 10).frame(maxWidth: .infinity, alignment: .leading)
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
                .padding(.horizontal, 12).frame(height: 27)
                .actionRow(selected: isSelected, radius: 0)
                .contentShape(Rectangle())
                .onTapGesture { onSelect(f.path) }
            }
        }
    }
}
