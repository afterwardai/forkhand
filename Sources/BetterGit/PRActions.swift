import SwiftUI
import BetterGitCore

extension AppState {
    /// Does one thing to a pull request on GitHub, says how it went, and reads the pull request again.
    func perform(_ action: PRAction, on pr: PullRequest) {
        guard let repo, prActionBusy[pr.number] == nil, action.valid else { return }
        prActionBusy[pr.number] = action.doing
        Task {
            defer { prActionBusy[pr.number] = nil }
            do {
                try await GitHubClient(repoURL: repo.url).perform(action, number: pr.number)
                toast(.success, action.done, "\(Theme.prNumber(pr.number)) \(pr.title)")
                switch action {
                case .close: closedPRs[pr.number] = "Closed"; linkedPRs[pr.number] = pr       // it leaves the open list; its page stays
                case .merge(_, let auto) where !auto: closedPRs[pr.number] = "Merged"; linkedPRs[pr.number] = pr
                case .reopen: closedPRs[pr.number] = nil
                default: break
                }
                await loadPullRequests()
                prDetails[pr.number] = nil
                await loadPRDetail(pr.number); await loadFeedback(pr.number, force: true)
            } catch {
                let msg = (error as? CommandError)?.stderr ?? error.localizedDescription
                toast(.error, "GitHub didn't accept that", String(msg.trimmingCharacters(in: .whitespacesAndNewlines).prefix(220)))
            }
        }
    }
}

/// The things GitHub lets you do to a pull request, on its page: review it, merge it, mark it ready or draft, update its branch, close it.
struct PRActionsBar: View {
    @Environment(AppState.self) private var state
    let pr: PullRequest
    enum Compose: String, Identifiable { case approve, changes, comment, reviewers; var id: String { rawValue } }
    @State private var compose: Compose?
    @State private var confirmMerge: PRAction.Merge?
    @State private var confirmQueue = false
    @State private var confirmClose = false

    var body: some View {
        let busy = state.prActionBusy[pr.number]
        let gone = state.closedPRs[pr.number]
        let mine = WorkBoard.isAuthor(pr, me: state.githubUser)
        VStack(alignment: .leading, spacing: 10) {
            if let gone {
                HStack(spacing: 10) {
                    Chip(text: gone, tone: gone == "Merged" ? .good : .neutral, dot: true)
                    Text(gone == "Merged" ? "You merged this from here." : "You closed this from here.").font(Theme.Font.body).foregroundStyle(Theme.mutedForeground)
                    Spacer()
                    if gone == "Closed" { Button("Reopen") { state.perform(.reopen, on: pr) }.buttonStyle(PrimerButtonStyle()) }
                }
            } else {
                FlowLayout(spacing: 8) {
                    if pr.mergeable == .conflicting {
                        Button { if let id = state.runJob(.resolveConflicts, pr: pr) { state.openRun(id) } } label: { Label("Resolve conflicts with an agent", systemImage: "arrow.triangle.merge") }
                            .buttonStyle(PrimerButtonStyle(variant: .agent)).disabled(!state.scanProvider.ready)
                            .help("Merges \(pr.base) into this branch in a worktree and has an agent resolve what conflicts. Nothing is pushed until you push it.")
                    }
                    if pr.isDraft {
                        Button { state.perform(.ready, on: pr) } label: { Label("Ready for review", systemImage: "eye") }.buttonStyle(PrimerButtonStyle(accent: true))
                    } else {
                        Menu {
                            ForEach(PRAction.Merge.allCases, id: \.self) { m in Button(m.title) { confirmMerge = m } }
                            Divider()
                            Button("Merge when ready (squash)") { state.perform(.merge(.squash, auto: true), on: pr) }
                            Button("Add to the merge queue") { confirmQueue = true }
                        } label: { Label("Merge", systemImage: "arrow.triangle.merge") }
                        .menuStyle(.borderedButton).fixedSize()
                        .help(pr.mergeable == .conflicting ? "It conflicts with \(pr.base); GitHub will refuse until that is resolved." : "Merge this pull request")
                    }
                    Button { compose = .approve } label: { Label("Approve", systemImage: "checkmark") }.buttonStyle(PrimerButtonStyle())
                        .disabled(mine).help(mine ? "You can't approve your own pull request" : "Approve this pull request")
                    Button { compose = .changes } label: { Label("Request changes", systemImage: "plusminus") }.buttonStyle(PrimerButtonStyle())
                        .disabled(mine).help(mine ? "You can't request changes on your own pull request" : "Ask for changes before this merges")
                    Button { compose = .comment } label: { Label("Comment", systemImage: "text.bubble") }.buttonStyle(PrimerButtonStyle())
                    Button { state.perform(.updateBranch(rebase: false), on: pr) } label: { Label("Update branch", systemImage: "arrow.triangle.2.circlepath") }.buttonStyle(PrimerButtonStyle())
                        .help("Bring \(pr.base) into this branch, as GitHub's Update branch does")
                    Button { compose = .reviewers } label: { Label("Reviewers", systemImage: "person.badge.plus") }.buttonStyle(PrimerButtonStyle())
                    if !pr.isDraft {
                        Button { state.perform(.draft, on: pr) } label: { Label("Convert to draft", systemImage: "circle.dashed") }.buttonStyle(PrimerButtonStyle(variant: .ghost))
                    }
                    Button { confirmClose = true } label: { Label("Close", systemImage: "xmark.circle") }.buttonStyle(PrimerButtonStyle(variant: .ghost)).foregroundStyle(Theme.danger)
                }
                .disabled(busy != nil)
            }
            if let busy {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(busy).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground) }
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
        .sheet(item: $compose) { c in PRComposeSheet(pr: pr, kind: c) }
        .confirmationDialog(confirmMerge.map { "\($0.title): \(Theme.prNumber(pr.number)) into \(pr.base)?" } ?? "", isPresented: Binding(get: { confirmMerge != nil }, set: { if !$0 { confirmMerge = nil } }), titleVisibility: .visible) {
            if let m = confirmMerge { Button(m.title) { state.perform(.merge(m, auto: false), on: pr) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This merges on GitHub now. It can't be undone from here.") }
        .confirmationDialog("Add \(Theme.prNumber(pr.number)) to the merge queue?", isPresented: $confirmQueue, titleVisibility: .visible) {
            Button("Add to the queue") { state.perform(.merge(nil, auto: false), on: pr) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("For repositories that merge through a queue. GitHub merges it when its turn comes and the checks pass.") }
        .confirmationDialog("Close \(Theme.prNumber(pr.number)) without merging?", isPresented: $confirmClose, titleVisibility: .visible) {
            Button("Close pull request", role: .destructive) { state.perform(.close, on: pr) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The branch is kept. You can reopen it.") }
    }
}

/// Text for a review, a comment, or the names of reviewers to ask.
struct PRComposeSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let pr: PullRequest
    let kind: PRActionsBar.Compose
    @State private var text = ""

    private var action: PRAction {
        switch kind {
        case .approve: .approve(text); case .changes: .requestChanges(text); case .comment: .comment(text)
        case .reviewers: .requestReview(PRAction.reviewers(from: text))
        }
    }
    private var title: String {
        switch kind { case .approve: "Approve"; case .changes: "Request changes"; case .comment: "Comment"; case .reviewers: "Request a review" }
    }
    private var hint: String {
        switch kind {
        case .approve: "A note is optional."
        case .changes: "Say what has to change before this merges."
        case .comment: "Posted as a comment on the pull request, under your name."
        case .reviewers: "GitHub usernames, separated by commas. A team is org/team."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: "\(title) · \(Theme.prNumber(pr.number))").font(Theme.Font.headline)
            Text(verbatim: pr.title).font(Theme.Font.body).foregroundStyle(Theme.mutedForeground).lineLimit(1)
            if kind == .reviewers {
                TextField("ann, bob", text: $text).textFieldStyle(.roundedBorder).onSubmit { send() }
            } else {
                TextEditor(text: $text).font(Theme.Font.body).scrollContentBackground(.hidden).padding(8).frame(height: 150)
                    .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.input))
            }
            Text(hint).font(Theme.Font.caption).foregroundStyle(Theme.faint)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(PrimerButtonStyle(variant: .outline)).keyboardShortcut(.cancelAction)
                Button(title) { send() }.buttonStyle(PrimerButtonStyle(accent: kind != .changes, danger: kind == .changes)).disabled(!action.valid)
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }.padding(15).frame(width: 520)
    }

    private func send() {
        guard action.valid else { return }
        state.perform(action, on: pr); dismiss()
    }
}
