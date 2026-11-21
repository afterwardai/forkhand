import SwiftUI
import ForkhandCore

extension AppState {
    func localWork(_ pr: PullRequest) -> LocalWork? { localWork[pr.head].flatMap { $0.isClean ? nil : $0 } }

    /// Reads what this Mac has for each open pull request that GitHub doesn't.
    func loadLocalWork() async {
        guard let repo, !Snapshot.active else { return }
        localWork = await LocalWorkScan.scan(repo: repo.url, heads: pullRequests.map(\.head))
    }

    /// Commits everything changed in the pull request's worktree, and pushes too when asked.
    func commitLocal(_ pr: PullRequest, message: String, push: Bool) {
        guard let path = localWork[pr.head]?.path, prActionBusy[pr.number] == nil else { return }
        prActionBusy[pr.number] = "Committing…"
        Task {
            defer { prActionBusy[pr.number] = nil }
            do {
                try await JobWorktree.commit(at: URL(fileURLWithPath: path), message: message)
                toast(.success, "Committed", "\(Theme.prNumber(pr.number)) \(pr.title)")
                await loadLocalWork()
                if push { prActionBusy[pr.number] = nil; pushLocal(pr) }
            } catch { toast(.error, "Git didn't commit that", Self.gitMessage(error)) }
        }
    }

    /// A plain push of the branch to origin. Git refuses it if the branch moved on GitHub; nothing is forced.
    func pushLocal(_ pr: PullRequest) {
        guard let repo, prActionBusy[pr.number] == nil else { return }
        prActionBusy[pr.number] = "Pushing…"
        Task {
            defer { prActionBusy[pr.number] = nil }
            do {
                _ = try await Shell.run("git", ["push", "origin", "refs/heads/\(pr.head):refs/heads/\(pr.head)"], cwd: repo.url)
                _ = await Shell.capture("git", ["fetch", "origin", pr.head], cwd: repo.url, timeout: 60)       // so the count of commits not pushed is right again
                toast(.success, "Pushed", "\(Theme.prNumber(pr.number)) \(pr.title)")
                await loadLocalWork()
                await loadPullRequests()
            } catch { toast(.error, "Git didn't push that", Self.gitMessage(error)) }
        }
    }

    private static func gitMessage(_ error: Error) -> String {
        String(((error as? CommandError)?.stderr ?? error.localizedDescription).trimmingCharacters(in: .whitespacesAndNewlines).prefix(220))
    }
}

/// What a pull request has on this Mac that GitHub doesn't, and the things you do about it. Three shapes: `chips` says it and offers
/// Commit and Push beside it (a table row); `menu` is every way to ship it behind one button; `bar` is both, written out (the page).
struct PRShip: View {
    @Environment(AppState.self) private var state
    let pr: PullRequest
    enum Style { case chips, menu, bar }
    var style: Style = .chips
    @State private var committing = false
    @State private var confirmPush = false
    @State private var confirmMerge: PRAction.Merge?
    @State private var confirmQueue = false

    var body: some View {
        let work = state.localWork(pr)
        let busy = state.prActionBusy[pr.number] != nil
        Group {
            switch style {
            case .chips: if let work { HStack(spacing: 6) { status(work); buttons(work, size: .xs) }.disabled(busy) }
            case .bar:
                if let work {
                    HStack(spacing: 10) {
                        Image(systemName: "laptopcomputer").foregroundStyle(Theme.warning).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("This Mac has work GitHub doesn't").font(Theme.Font.bodyStrong)
                            Text(verbatim: (work.summary ?? "") + (work.path.map { " in " + ($0 as NSString).abbreviatingWithTildeInPath } ?? "")).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).lineLimit(2)
                        }
                        Spacer(minLength: 8)
                        buttons(work, size: .sm)
                    }
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.warning.opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.Radius.card)).disabled(busy)
                }
            case .menu:
                Menu {
                    if let work {
                        if work.uncommitted > 0 { Button("Commit \(work.uncommitted) file\(work.uncommitted == 1 ? "" : "s")…") { committing = true } }
                        if work.unpushed > 0 { Button("Push \(work.unpushed) commit\(work.unpushed == 1 ? "" : "s")") { confirmPush = true } }
                        Divider()
                    }
                    if pr.isDraft { Button("Mark ready for review") { state.perform(.ready, on: pr) } }
                    else {
                        ForEach(PRAction.Merge.allCases, id: \.self) { m in Button(m.title) { confirmMerge = m } }
                        Button("Merge when ready (squash)") { state.perform(.merge(.squash, auto: true), on: pr) }
                        Button("Add to the merge queue") { confirmQueue = true }
                    }
                } label: { Image(systemName: "ellipsis").frame(width: 26, height: 26).contentShape(Rectangle()).accessibilityLabel("Commit, push, merge or queue this pull request") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().foregroundStyle(Theme.dim).disabled(busy)
                .help("Commit, push, merge or queue this pull request")
            }
        }
        .sheet(isPresented: $committing) { CommitLocalSheet(pr: pr) }
        .confirmationDialog("Push \(state.localWork[pr.head]?.unpushed ?? 0) commit(s) to \(pr.head)?", isPresented: $confirmPush, titleVisibility: .visible) {
            Button("Push") { state.pushLocal(pr) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("A plain push to origin. Git refuses it if the branch has moved on GitHub; nothing is forced.") }
        .confirmationDialog(confirmMerge.map { "\($0.title): \(Theme.prNumber(pr.number)) into \(pr.base)?" } ?? "", isPresented: Binding(get: { confirmMerge != nil }, set: { if !$0 { confirmMerge = nil } }), titleVisibility: .visible) {
            if let m = confirmMerge { Button(m.title) { state.perform(.merge(m, auto: false), on: pr) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text((state.localWork(pr).flatMap(\.summary).map { "This Mac still has \($0), which won't be part of the merge. " } ?? "") + "This merges on GitHub now. It can't be undone from here.") }
        .confirmationDialog("Add \(Theme.prNumber(pr.number)) to the merge queue?", isPresented: $confirmQueue, titleVisibility: .visible) {
            Button("Add to the queue") { state.perform(.merge(nil, auto: false), on: pr) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("For repositories that merge through a queue. GitHub merges it when its turn comes and the checks pass.") }
    }

    private func status(_ work: LocalWork) -> some View {
        HStack(spacing: 6) {
            if work.uncommitted > 0 {
                Label("\(work.uncommitted) uncommitted", systemImage: "pencil").foregroundStyle(Theme.warning).help(work.uncommittedText.map { $0 + (work.path.map { " in " + $0 } ?? "") } ?? "")
            }
            if work.unpushed > 0 {
                Label("\(work.unpushed) not pushed", systemImage: "arrow.up").foregroundStyle(Theme.info).help(work.unpushedText ?? "")
            }
        }.font(.scaled(size: 12, weight: .medium).monospacedDigit()).labelStyle(.titleAndIcon).lineLimit(1).fixedSize()
    }

    @ViewBuilder private func buttons(_ work: LocalWork, size: PrimerButtonStyle.Size) -> some View {
        if work.uncommitted > 0 {
            Button { committing = true } label: { Text("Commit…").fixedSize() }.buttonStyle(PrimerButtonStyle(variant: .outline, size: size)).help("Commit the changed files in this pull request's worktree")
        }
        if work.unpushed > 0 {
            Button { confirmPush = true } label: { Text(work.unpushed == 1 ? "Push 1 commit" : "Push \(work.unpushed) commits").fixedSize() }.buttonStyle(PrimerButtonStyle(variant: .outline, size: size)).help("Push to \(pr.head) on origin")
        }
    }
}

/// A message for the commit, then Commit, or Commit and push.
struct CommitLocalSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let pr: PullRequest
    @State private var message = ""

    var body: some View {
        let work = state.localWork[pr.head]
        let ok = !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 12) {
            Text("Commit to \(pr.head)").font(Theme.Font.headline)
            Text(verbatim: "\(work?.uncommittedText ?? "Changes") in \(((work?.path ?? "") as NSString).abbreviatingWithTildeInPath). Every changed file is included.")
                .font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $message).font(Theme.Font.body).frame(height: 90).padding(6)
                .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.md)).overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.input))
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(PrimerButtonStyle(variant: .outline)).keyboardShortcut(.cancelAction)
                Button("Commit") { state.commitLocal(pr, message: message, push: false); dismiss() }.buttonStyle(PrimerButtonStyle()).disabled(!ok)
                Button("Commit and push") { state.commitLocal(pr, message: message, push: true); dismiss() }.buttonStyle(PrimerButtonStyle(accent: true)).disabled(!ok)
            }
        }.padding(16).frame(width: 460)
    }
}
