import SwiftUI
import ForkhandCore

/// The Commits tab of the Changes sidebar: the commits on the branch you are on, newest first. The ones not pushed yet are marked.
/// Choosing one shows it beside the list, the way a changed file is shown.
struct ChangesCommitsList: View {
    @Environment(AppState.self) private var state
    @Binding var selected: Commit?
    @State private var commits: [Commit] = []
    @State private var loaded = false
    @State private var query = ""
    @State private var shown = 60

    var body: some View {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let list = q.isEmpty ? commits : commits.filter { $0.subject.lowercased().contains(q) || $0.author.lowercased().contains(q) || $0.hash.hasPrefix(q) }
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.scaled(size: 11)).foregroundStyle(Theme.mutedForeground).accessibilityHidden(true)
                TextField("Filter commits", text: $query).textFieldStyle(.plain).font(Theme.Font.body)
                if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill").accessibilityLabel("Clear filter") }.buttonStyle(.plain).foregroundStyle(Theme.faint) }
            }
            .padding(.horizontal, 10).frame(height: Theme.Control.md).overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.input))
            .padding(.horizontal, 12).padding(.vertical, 8)
            HStack(spacing: 8) {
                Text(verbatim: "\(commits.count)\(commits.count >= 300 ? "+" : "") commit\(commits.count == 1 ? "" : "s") on \(state.currentBranch ?? "this commit")").font(Theme.Font.bodyStrong).lineLimit(1)
                Spacer(minLength: 4)
                if state.ahead > 0 { Label("\(state.ahead) not pushed", systemImage: "arrow.up").font(Theme.Font.caption).foregroundStyle(Theme.info).labelStyle(.titleAndIcon) }
            }.padding(.horizontal, 14).frame(height: 32)
            Rectangle().fill(Theme.line).frame(height: 1)
            PageScroll {
                LazyVStack(spacing: 0) {
                    ForEach(Array(list.prefix(shown).enumerated()), id: \.element.id) { i, c in row(c, unpushed: q.isEmpty && i < state.ahead) }
                    if shown < list.count { Color.clear.frame(height: 1).onAppear { shown += 60 } }
                }
            }
            .overlay {
                if loaded && commits.isEmpty { ContentUnavailableView("No commits yet", systemImage: "clock", description: Text("Your first commit will show up here.")) }
                else if loaded && list.isEmpty { Text("No commits match.").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground) }
            }
        }
        // Read again whenever the branch or its tip changes: a commit, a pull, a checkout.
        .task(id: (state.currentBranch ?? "") + (state.rows.first?.id ?? "") + "\(state.ahead)") { await load() }
    }

    private func load() async {
        guard !Snapshot.active, let repo = state.repo else { commits = Snapshot.active ? state.rows.map(\.commit) : []; loaded = true; return }
        commits = (try? await repo.log(limit: 300, ref: "HEAD")) ?? []
        loaded = true
        if let s = selected, !commits.contains(where: { $0.id == s.id }) { selected = nil }
    }

    private func row(_ c: Commit, unpushed: Bool) -> some View {
        let on = selected?.id == c.id
        return Button { selected = c } label: {
            HStack(spacing: 10) {
                Avatar(login: c.author, email: c.email, size: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: c.subject.isEmpty ? "(no message)" : c.subject).font(Theme.Font.bodyStrong).foregroundStyle(Theme.foreground).lineLimit(1)
                    HStack(spacing: 6) {
                        Text(verbatim: c.author).lineLimit(1)
                        Text(verbatim: Fmt.ago(c.date))
                        Text(verbatim: c.shortHash).font(.scaled(size: 11, design: .monospaced)).foregroundStyle(Theme.faint)
                        if c.attribution != .human { Image(systemName: "sparkle").font(.scaled(size: 9, weight: .bold)).foregroundStyle(Theme.done).accessibilityLabel("Made with an agent") }
                    }.font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground)
                }
                Spacer(minLength: 4)
                if unpushed { Image(systemName: "arrow.up").font(.scaled(size: 10, weight: .semibold)).foregroundStyle(Theme.info).help("Not pushed yet").accessibilityLabel("Not pushed yet") }
            }
            .padding(.horizontal, 14).frame(height: 46)
            .background(on ? Theme.accentFill : Color.clear)
            .overlay(alignment: .leading) { if on { Rectangle().fill(Theme.info).frame(width: 2) } }
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

/// The commit chosen in the Commits tab, with its own files, loaded when it is chosen.
struct ChangesCommitDetail: View {
    @Environment(AppState.self) private var state
    let commit: Commit?
    @State private var files: [FileDiff] = []

    var body: some View {
        CommitDetail(commit: commit, files: files)
            .task(id: commit?.id ?? "") {
                files = []
                guard !Snapshot.active, let repo = state.repo, let hash = commit?.hash else { return }
                let patch = (try? await repo.show(hash)) ?? ""
                if commit?.hash == hash { files = DiffParser.parse(patch) }
            }
    }
}
