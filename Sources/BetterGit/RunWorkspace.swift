import SwiftUI
import BetterGitCore

/// What a run was asked, as the first message of its conversation.
enum RunBrief {
    static func text(_ run: JobRun, pr: PRSummary?) -> String {
        var out: String
        if let task = run.task, !task.isEmpty { out = task }
        else if let pr { out = "\(run.label) on \(Theme.prNumber(pr.number)): \(pr.title)" }
        else { out = run.label }
        if let note = run.note, !note.isEmpty { out += "\n\n" + note }
        return out
    }
}

/// The code a run changed. For a job that edits, that is its own worktree: every change against where it started, committed or not, with the
/// buttons to commit and push. For a job that only reads a pull request, it is the pull request's changes, since that is what it read.
struct RunChangesPane: View {
    @Environment(AppState.self) private var state
    let run: JobRun
    @State private var files: [FileDiff] = []
    @State private var loading = true
    @State private var chosen: String?

    var body: some View {
        if run.writes, run.worktree != nil {
            VStack(spacing: 0) {
                if run.status == .done { WorktreeBar(run: run) }
                if !loading && files.isEmpty {
                    Text(run.status == .running ? "Changes appear here as the agent makes them. Reload to see them." : "This run changed no files.")
                        .font(Theme.Font.body).foregroundStyle(Theme.mutedForeground).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else { DiffBrowser(files: files, loading: loading) }
            }
            // Reload when the run settles, and when a commit or a push changes what is in the worktree.
            .task(id: "\(run.id)|\(run.status.rawValue)|\(state.worktreeInfo[run.id]?.head ?? "")|\(state.worktreeInfo[run.id]?.dirty.count ?? 0)") {
                guard !Snapshot.active else { loading = false; return }
                files = await state.worktreeDiff(run); loading = false
            }
        } else if let n = run.prNumber, let pr = state.pullRequest(n) {
            VStack(spacing: 0) {
                Text("This job only reads. These are the pull request's changes, which is what it read.").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground)
                    .padding(.horizontal, 14).frame(height: 32).frame(maxWidth: .infinity, alignment: .leading)
                Rectangle().fill(Theme.lineMuted).frame(height: 1)
                ReviewSplit(pr: pr, selected: $chosen, listDefault: 220)
            }
        } else {
            Text("This job only reads, so it changed nothing.").font(Theme.Font.body).foregroundStyle(Theme.mutedForeground).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// The commits a run made, each with its diff beside it. For a job that only reads a pull request, the pull request's commits.
struct RunCommitsPane: View {
    @Environment(AppState.self) private var state
    let run: JobRun
    @State private var picked: String?
    @State private var diffs: [String: [FileDiff]] = [:]

    var body: some View {
        if run.writes, run.worktree != nil {
            let commits = state.worktreeInfo[run.id]?.commits ?? []
            if commits.isEmpty {
                Text(state.worktreeInfo[run.id] == nil ? "Reading the worktree…" : "The agent made no commits.").font(Theme.Font.body).foregroundStyle(Theme.mutedForeground)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .task(id: run.id) { if !Snapshot.active { await state.refreshWorktree(run) } }
            } else {
                let current = picked ?? commits.first.map { String($0.prefix(while: { $0 != " " })) }
                HStack(spacing: 0) {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(commits, id: \.self) { line in
                                let sha = String(line.prefix(while: { $0 != " " }))
                                Button { picked = sha } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: String(line.dropFirst(sha.count + 1))).font(Theme.Font.bodyStrong).foregroundStyle(Theme.foreground).lineLimit(2).multilineTextAlignment(.leading)
                                        Text(verbatim: String(sha.prefix(7))).font(Theme.Font.mono).foregroundStyle(Theme.info)
                                    }
                                    .padding(.horizontal, 12).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(sha == current ? Theme.accentFill : Color.clear).contentShape(Rectangle())
                                    .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
                                }.buttonStyle(.plain)
                            }
                        }
                    }.frame(width: 230).background(Theme.card)
                    Rectangle().fill(Theme.line).frame(width: 1)
                    DiffBrowser(files: current.flatMap { diffs[$0] } ?? [], loading: current.map { diffs[$0] == nil } ?? false).id(current)
                }
                .task(id: current) {
                    guard let sha = current, diffs[sha] == nil, !Snapshot.active else { return }
                    diffs[sha] = await state.worktreeCommitDiff(run, sha: sha)
                }
            }
        } else if let n = run.prNumber, let pr = state.pullRequest(n) {
            PageScroll {
                VStack(alignment: .leading, spacing: 12) {
                    CommitsCard(pr: pr)
                    if (state.prCommits[n] ?? []).isEmpty { Text("Reading the pull request's commits…").font(Theme.Font.body).foregroundStyle(Theme.mutedForeground) }
                }.padding(16)
            }
            .task(id: n) { if !Snapshot.active { await state.loadPRCommits(n) } }
        } else {
            Text("This job made no commits.").font(Theme.Font.body).foregroundStyle(Theme.mutedForeground).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

extension AppState {
    /// One commit of a run's worktree, as a diff.
    func worktreeCommitDiff(_ run: JobRun, sha: String) async -> [FileDiff] {
        guard let path = run.worktree else { return [] }
        let out = await Shell.capture("git", ["show", "--format=", sha], cwd: URL(fileURLWithPath: path), timeout: 60)
        return DiffParser.parse(out.stdout)
    }
}
