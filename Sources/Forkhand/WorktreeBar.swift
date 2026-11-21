import SwiftUI
import ForkhandCore

/// A list of changed files beside the diff of the chosen one. Used wherever changes are shown outside a pull request: an agent's worktree, a single commit.
struct DiffBrowser: View {
    let files: [FileDiff]
    var loading = false
    @State private var chosen: String?

    var body: some View {
        let current = files.first { $0.path == chosen } ?? files.first
        HStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(files) { f in
                        Button { chosen = f.path } label: {
                            HStack(spacing: 8) {
                                Text(verbatim: (f.path as NSString).lastPathComponent).font(Theme.Font.body).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 4)
                                Text(verbatim: "+\(f.additions)").foregroundStyle(Theme.success); Text(verbatim: "−\(f.deletions)").foregroundStyle(Theme.danger)
                            }
                            .font(Theme.Font.mono.monospacedDigit())
                            .padding(.horizontal, 12).frame(height: 27).frame(maxWidth: .infinity, alignment: .leading)
                            .background(f.path == current?.path ? Theme.accentFill : Color.clear).contentShape(Rectangle())
                        }.buttonStyle(.plain).help(f.path)
                    }
                }
            }.frame(width: 260).background(Theme.card)
            Rectangle().fill(Theme.line).frame(width: 1)
            Group {
                if let current { DiffViewer(file: current).id(current.id) }
                else if loading { VStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading the changes…").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground) } }
                else { Text("Nothing changed.").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.background)
        }
    }
}

/// What a write job did, and what to do with it: read the changes, commit what's left, push to the pull request, resolve the threads it answered.
struct WorktreeBar: View {
    @Environment(AppState.self) private var state
    let run: JobRun
    @State private var showChanges = false
    @State private var showCommit = false
    @State private var showThreads = false
    @State private var confirmPush = false
    @State private var error: String?

    var body: some View {
        let info = state.worktreeInfo[run.id]
        let busy = state.worktreeBusy.contains(run.id)
        let target = run.pushTo ?? run.branch ?? "origin"
        VStack(alignment: .leading, spacing: 10) {
            FlowLayout(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.branch").foregroundStyle(Theme.mutedForeground).accessibilityHidden(true)
                    Text(verbatim: run.branch ?? "").font(Theme.Font.mono).lineLimit(1).truncationMode(.middle)
                }
                if let info {
                    Chip(text: "\(info.commits.count) commit\(info.commits.count == 1 ? "" : "s")", tone: info.commits.isEmpty ? .neutral : .accent)
                    if !info.dirty.isEmpty { Chip(text: "\(info.dirty.count) uncommitted", tone: .warn, dot: true) }
                    if info.pushed { Chip(text: "Pushed", tone: .good, icon: "checkmark") }
                    if !info.stat.isEmpty { Text(verbatim: info.stat).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground) }
                } else { ProgressView().controlSize(.small) }
            }
            FlowLayout(spacing: 8) {
                Button { showChanges = true } label: { Label("Review changes", systemImage: "doc.text.magnifyingglass") }
                    .buttonStyle(PrimerButtonStyle(variant: (info?.commits.isEmpty ?? true) && (info?.dirty.isEmpty ?? true) ? .outline : .default)).help("Read every change the agent made, file by file")
                if let info, !info.dirty.isEmpty {
                    Button { showCommit = true } label: { Label("Commit…", systemImage: "checkmark.circle") }.buttonStyle(PrimerButtonStyle()).disabled(busy)
                        .help("The agent left changes uncommitted. Commit them in its worktree.")
                }
                Button { confirmPush = true } label: {
                    if busy { HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Working…") } }
                    else { Label(run.pushTo != nil ? "Push to PR branch" : "Push branch", systemImage: "arrow.up.circle") }
                }
                .buttonStyle(PrimerButtonStyle(variant: .outline)).disabled(busy || info == nil || (info?.commits.isEmpty ?? true) || (info?.pushed ?? false) || !(info?.dirty.isEmpty ?? true))
                .help(info?.dirty.isEmpty == false ? "Commit the uncommitted changes first" : info?.pushed == true ? "Already pushed" : "Send the commits to \(target) on origin. Never forced.")
                if run.kind == .resolveFeedback, run.prNumber != nil {
                    Button { showThreads = true } label: { Label("Resolve threads…", systemImage: "checkmark.bubble") }.buttonStyle(PrimerButtonStyle())
                        .help("Reply in the comment threads and mark them resolved on GitHub")
                }
                Button { if let w = run.worktree { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: w)]) } } label: { Label("Open worktree", systemImage: "folder") }
                    .buttonStyle(PrimerButtonStyle(variant: .ghost))
            }
            if let error { Text(verbatim: error).font(Theme.Font.caption).foregroundStyle(Theme.danger).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(.horizontal, 16).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading).background(Theme.card)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
        .task(id: run.id) { if !Snapshot.active { await state.refreshWorktree(run) } }
        .sheet(isPresented: $showChanges) { ChangesSheet(run: run) }
        .sheet(isPresented: $showCommit) { CommitMessageSheet(run: run) }
        .sheet(isPresented: $showThreads) { if let n = run.prNumber { ResolveThreadsSheet(pr: n) } }
        .alert("Push to \(target)?", isPresented: $confirmPush) {
            Button("Push") { Task { error = await state.pushWorktree(run) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(run.pushTo != nil ? "This adds the agent's commits to the pull request's branch on GitHub, so everyone watching the PR sees them. It is a plain push and is refused if the branch has moved on."
                                   : "This creates the branch on origin. Nothing else changes.")
        }
    }
}

struct ChangesSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let run: JobRun
    @State private var files: [FileDiff] = []
    @State private var loading = true

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Changes by the agent").font(Theme.Font.title)
                    if let c = state.worktreeInfo[run.id]?.commits, !c.isEmpty {
                        Text(verbatim: c.prefix(3).map { "\($0.prefix(7)) \($0.dropFirst(8))" }.joined(separator: "  ·  ") + (c.count > 3 ? "  ·  +\(c.count - 3) more" : "")).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).lineLimit(1)
                    }
                }
                Spacer()
                Text(verbatim: "\(files.count) file\(files.count == 1 ? "" : "s")  +\(files.reduce(0) { $0 + $1.additions })  −\(files.reduce(0) { $0 + $1.deletions })").font(Theme.Font.mono).foregroundStyle(Theme.mutedForeground)
                Button("Done") { dismiss() }.buttonStyle(PrimerButtonStyle()).keyboardShortcut(.cancelAction)
            }.padding(13)
            Rectangle().fill(Theme.line).frame(height: 1)
            DiffBrowser(files: files, loading: loading)
        }
        .frame(width: 1100, height: 720).background(Theme.popover)
        .task { files = await state.worktreeDiff(run); loading = false }
    }
}

struct CommitMessageSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let run: JobRun
    @State private var message = "fix: address review feedback"
    @State private var error: String?

    var body: some View {
        let dirty = state.worktreeInfo[run.id]?.dirty ?? []
        VStack(alignment: .leading, spacing: 12) {
            Text("Commit the agent's leftover changes").font(Theme.Font.title)
            Text("These files changed in the worktree but were not committed.").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground)
            ScrollView { VStack(alignment: .leading, spacing: 2) { ForEach(dirty, id: \.self) { Text(verbatim: $0).font(Theme.Font.mono) } }.frame(maxWidth: .infinity, alignment: .leading).padding(10) }
                .frame(height: 120).background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
            TextField("Commit message", text: $message).textFieldStyle(.roundedBorder)
            if let error { Text(verbatim: error).font(Theme.Font.caption).foregroundStyle(Theme.danger) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(PrimerButtonStyle()).keyboardShortcut(.cancelAction)
                Button("Commit") { Task { error = await state.commitWorktree(run, message: message); if error == nil { dismiss() } } }
                    .buttonStyle(PrimerButtonStyle(variant: .default)).disabled(message.trimmingCharacters(in: .whitespaces).isEmpty).keyboardShortcut(.defaultAction)
            }
        }.padding(16).frame(width: 520).background(Theme.popover)
    }
}

/// Reply in the open review threads and mark them resolved on GitHub. Nothing is posted until you press the button.
struct ResolveThreadsSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let pr: Int
    @State private var resolve: Set<String> = []
    @State private var replies: [String: String] = [:]
    @State private var error: String?
    @State private var working = false

    var body: some View {
        let threads = state.feedback[pr]?.unresolved ?? []
        VStack(alignment: .leading, spacing: 12) {
            Text("Resolve threads on GitHub").font(Theme.Font.title)
            Text("Tick the threads the agent's changes answer. A reply is optional and is written as you, so read it first. Push the changes before you resolve.").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
            if threads.isEmpty { Text("No open threads.").font(Theme.Font.body).foregroundStyle(Theme.mutedForeground).padding(.vertical, 20) }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(threads) { t in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 10) {
                                FileCheck(state: resolve.contains(t.id) ? .all : .none) { if resolve.contains(t.id) { resolve.remove(t.id) } else { resolve.insert(t.id) } }
                                Text(verbatim: t.location).font(Theme.Font.mono).foregroundStyle(Theme.info).lineLimit(1).truncationMode(.head)
                                Spacer()
                            }
                            Text(verbatim: t.comments.first.map { "@\($0.author): \($0.body)" } ?? "").font(Theme.Font.body).lineLimit(3).foregroundStyle(Theme.foreground)
                            TextField("Reply (optional)", text: Binding(get: { replies[t.id] ?? "" }, set: { replies[t.id] = $0 }), axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...4)
                        }.padding(10).overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
                    }
                }
            }.frame(minHeight: 160, maxHeight: 440)
            if let error { Text(verbatim: error).font(Theme.Font.caption).foregroundStyle(Theme.danger) }
            HStack {
                Button("Select all") { resolve = Set(threads.map(\.id)) }.buttonStyle(.plain).font(Theme.Font.caption).foregroundStyle(Theme.info)
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(PrimerButtonStyle()).keyboardShortcut(.cancelAction)
                Button {
                    working = true
                    Task {
                        let acts = threads.compactMap { t -> AppState.ThreadAction? in
                            let r = replies[t.id] ?? ""
                            return resolve.contains(t.id) || !r.trimmingCharacters(in: .whitespaces).isEmpty ? .init(id: t.id, resolve: resolve.contains(t.id), reply: r) : nil
                        }
                        error = await state.actOnThreads(pr: pr, actions: acts); working = false
                        if error == nil { dismiss() }
                    }
                } label: { if working { ProgressView().controlSize(.small) } else { Text("Update threads") } }
                    .buttonStyle(PrimerButtonStyle(variant: .default)).disabled(working || (resolve.isEmpty && replies.values.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty }))
            }
        }.padding(16).frame(width: 640).background(Theme.popover)
    }
}

/// The commits of a pull request, newest last. Click one to read what it changed.
struct CommitsCard: View {
    @Environment(AppState.self) private var state
    let pr: PullRequest
    @State private var all = false
    @State private var open: PRCommit?

    var body: some View {
        let commits = state.prCommits[pr.number] ?? []
        if !commits.isEmpty {
            let shown = all || commits.count <= 6 ? commits : Array(commits.suffix(6))
            Box(title: "Commits", count: commits.count) {
                VStack(spacing: 0) {
                    if shown.count < commits.count {
                        Button("Show the earlier \(commits.count - shown.count)") { withAnimation(.snappy(duration: 0.18)) { all = true } }
                            .buttonStyle(.plain).font(Theme.Font.caption).foregroundStyle(Theme.info).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(shown) { c in
                        Button { open = c } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(verbatim: c.short).font(Theme.Font.mono).foregroundStyle(Theme.info)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: c.headline).font(Theme.Font.body).foregroundStyle(Theme.foreground).lineLimit(2).multilineTextAlignment(.leading)
                                    Text(verbatim: ([c.authors.joined(separator: ", ")] + [c.date.map { $0.formatted(.relative(presentation: .named)) } ?? ""]).filter { !$0.isEmpty }.joined(separator: " · "))
                                        .font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right").font(.scaled(size: 10, weight: .semibold)).foregroundStyle(Theme.faint).accessibilityHidden(true)
                            }
                            .padding(.horizontal, 14).padding(.vertical, 7).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain).help("Read what this commit changed")
                        .overlay(alignment: .top) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
                    }
                }
            }
            .sheet(item: $open) { c in CommitDiffSheet(commit: c) }
        }
    }
}

struct CommitDiffSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let commit: PRCommit

    var body: some View {
        let files = state.commitDiffs[commit.oid]
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: commit.headline).font(Theme.Font.title).lineLimit(2)
                    Text(verbatim: ([commit.short, commit.authors.joined(separator: ", ")] + [commit.date.map { $0.formatted(.relative(presentation: .named)) } ?? ""]).filter { !$0.isEmpty }.joined(separator: " · ")).font(Theme.Font.mono).foregroundStyle(Theme.mutedForeground)
                    if !commit.body.isEmpty { Text(verbatim: commit.body).font(Theme.Font.body).foregroundStyle(Theme.foreground).lineLimit(6).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
                }
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(PrimerButtonStyle()).keyboardShortcut(.cancelAction)
            }.padding(13)
            Rectangle().fill(Theme.line).frame(height: 1)
            DiffBrowser(files: files ?? [], loading: files == nil)
        }
        .frame(width: 1100, height: 720).background(Theme.popover)
        .task { await state.loadCommitDiff(commit.oid) }
    }
}
