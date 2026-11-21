import SwiftUI
import ForkhandCore

/// What reviewers said about a PR: who approved, who asked for changes, who has been asked, and every comment thread with whether it is resolved.
/// One button hands the open ones to an agent.
struct FeedbackCard: View {
    @Environment(AppState.self) private var state
    let pr: PullRequest
    var drawerID: UUID? = nil
    @State private var showResolved = false
    @State private var expanded: Set<String> = []

    var body: some View {
        let fb = state.feedback[pr.number]
        let busy = state.feedbackLoading.contains(pr.number)
        VStack(alignment: .leading, spacing: 0) {
            header(fb, busy: busy)
            if let fb {
                people(fb)
                threads(fb)
            } else if let e = state.feedbackError[pr.number] {
                Text(verbatim: e).font(Theme.Font.caption).foregroundStyle(Theme.warning).padding(12)
            } else if busy {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading the reviews…").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground) }.padding(12)
            }
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.lg))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg).strokeBorder(Theme.border))
        .opacity(fb == nil && !busy && state.feedbackError[pr.number] == nil ? 0 : 1)
    }

    // MARK: pieces

    private func header(_ fb: PRFeedback?, busy: Bool) -> some View {
        let open = fb?.unresolved.count ?? 0
        let running = state.latestRun(of: .builtin(.resolveFeedback), pr: pr.number).map { $0.status == .running || $0.status == .queued } ?? false
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { titleBlock(fb); Spacer(minLength: 8); resolveButton(fb, running: running) }
            VStack(alignment: .leading, spacing: 8) { titleBlock(fb); resolveButton(fb, running: running) }
        }
        .padding(12)
        .overlay(alignment: .bottom) { if fb != nil, open > 0 || !(fb?.reviewers.isEmpty ?? true) { Rectangle().fill(Theme.lineMuted).frame(height: 1) } }
    }

    private func titleBlock(_ fb: PRFeedback?) -> some View {
        HStack(spacing: 8) {
            Text("Feedback").font(Theme.Font.headline)
            if let fb {
                if !fb.unresolved.isEmpty { Chip(text: "\(fb.unresolved.count) open", tone: .warn, icon: "bubble.left") }
                else if !fb.threads.isEmpty { Chip(text: "All resolved", tone: .good, icon: "checkmark") }
                if !fb.changesBy.isEmpty { Chip(text: "Changes requested", tone: .bad) }
                else if !fb.approvedBy.isEmpty { Chip(text: "Approved", tone: .good, icon: "checkmark") }
            }
            Button { Task { await state.loadFeedback(pr.number, force: true) } } label: { Image(systemName: "arrow.clockwise").font(.scaled(size: 11)).accessibilityLabel("Read the reviews again") }
                .buttonStyle(.plain).foregroundStyle(Theme.mutedForeground).help("Read the reviews again")
        }
    }

    @ViewBuilder private func resolveButton(_ fb: PRFeedback?, running: Bool) -> some View {
        if let fb, fb.hasOpenFeedback {
            Button {
                if let id = state.run(.builtin(.resolveFeedback), pr: pr) { state.openRun(id, from: drawerID) }
            } label: {
                if running { HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Resolving…") } }
                else { Label("Ask an agent to resolve", systemImage: "sparkles") }
            }
            .buttonStyle(PrimerButtonStyle(variant: .default, size: .sm)).disabled(running || !state.scanProvider.ready)
            .help("An agent reads the open comments, fixes each in a worktree on this PR's branch and commits. Nothing is pushed or replied.")
        }
    }

    private func people(_ fb: PRFeedback) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(fb.reviewers) { r in
                HStack(alignment: .top, spacing: 10) {
                    Avatar(login: r.login, size: 22)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(verbatim: r.login).font(Theme.Font.bodyStrong)
                            stateChip(r.state)
                            if let d = r.submittedAt { Text(verbatim: d.formatted(.relative(presentation: .named))).font(Theme.Font.caption).foregroundStyle(Theme.faint) }
                            Spacer(minLength: 0)
                            if let u = r.url.flatMap(URL.init(string:)) { openLink(u) }
                        }
                        if !r.body.isEmpty { Text(verbatim: r.body).font(Theme.Font.body).foregroundStyle(Theme.foreground).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
            }
        }
    }

    @ViewBuilder private func stateChip(_ s: PRFeedback.State) -> some View {
        switch s {
        case .approved: Chip(text: "Approved", tone: .good, icon: "checkmark")
        case .changesRequested: Chip(text: "Changes requested", tone: .bad, icon: "plusminus")
        case .requested: Chip(text: "Review requested", tone: .warn, icon: "circle.dashed")
        case .commented: Chip(text: "Commented", tone: .neutral, icon: "bubble.left")
        case .dismissed: Chip(text: "Dismissed", tone: .neutral)
        }
    }

    private func threads(_ fb: PRFeedback) -> some View {
        let shown = showResolved ? fb.threads : fb.unresolved
        return VStack(alignment: .leading, spacing: 0) {
            if !fb.threads.isEmpty {
                HStack {
                    Text(fb.unresolved.isEmpty ? "No open comments" : "\(fb.unresolved.count) open comment thread\(fb.unresolved.count == 1 ? "" : "s")").font(Theme.Font.bodyStrong)
                    Spacer()
                    if !fb.resolved.isEmpty {
                        Button(showResolved ? "Hide \(fb.resolved.count) resolved" : "Show \(fb.resolved.count) resolved") { withAnimation(.snappy(duration: 0.18)) { showResolved.toggle() } }
                            .buttonStyle(.plain).font(Theme.Font.caption).foregroundStyle(Theme.info)
                    }
                }.padding(.horizontal, 14).padding(.vertical, 8)
            }
            ForEach(shown) { t in thread(t) }
            if !fb.conversation.isEmpty && showResolved {
                ForEach(Array(fb.conversation.enumerated()), id: \.offset) { _, c in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: "@\(c.author) on the conversation").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground)
                        Text(verbatim: c.body).font(Theme.Font.body).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }.padding(.horizontal, 14).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .top) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
                }
            }
        }
    }

    private func thread(_ t: PRFeedback.Thread) -> some View {
        let long = t.comments.count > 2 || (t.comments.first?.body.count ?? 0) > 280
        let open = expanded.contains(t.id) || !long
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: t.isResolved ? "checkmark.circle.fill" : "circle.dotted").foregroundStyle(t.isResolved ? Theme.success : Theme.warning).accessibilityLabel(t.isResolved ? "Resolved" : "Unresolved").font(.scaled(size: 12))
                Button { state.fullReview = FullReview(pr: pr.number, path: t.path) } label: {
                    Text(verbatim: t.location).font(Theme.Font.mono).foregroundStyle(Theme.info).lineLimit(1).truncationMode(.head)
                }.buttonStyle(.plain).help("Show this file in the code")
                if t.isOutdated { Chip(text: "Outdated", tone: .neutral) }
                Spacer(minLength: 0)
                if let u = t.url.flatMap(URL.init(string:)) { openLink(u) }
            }
            ForEach(Array((open ? t.comments : Array(t.comments.prefix(1))).enumerated()), id: \.offset) { _, c in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "@\(c.author)").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground)
                    Text(verbatim: open ? c.body : String(c.body.prefix(280)) + (c.body.count > 280 ? "…" : "")).font(Theme.Font.body).foregroundStyle(Theme.foreground)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
            if long {
                Button(open ? "Show less" : "Read all \(t.comments.count) comment\(t.comments.count == 1 ? "" : "s")") {
                    if open { expanded.remove(t.id) } else { expanded.insert(t.id) }
                }.buttonStyle(.plain).font(Theme.Font.caption).foregroundStyle(Theme.info)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading).opacity(t.isResolved ? 0.65 : 1)
        .overlay(alignment: .top) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
    }

    private func openLink(_ u: URL) -> some View {
        Button { NSWorkspace.shared.open(u) } label: { Image(systemName: "arrow.up.right.square").font(.scaled(size: 11)).accessibilityLabel("Open on GitHub") }
            .buttonStyle(.plain).foregroundStyle(Theme.mutedForeground).help("Open on GitHub")
    }
}

/// The reviewing state of a PR in a list row: who approved, how many are asked, and how many comments are still open.
struct FeedbackBadges: View {
    @Environment(AppState.self) private var state
    let pr: PullRequest
    var body: some View {
        if let s = state.feedbackSummaries[pr.number], !pr.isDraft || s.unresolved > 0 || !s.approved.isEmpty {
            HStack(spacing: 6) {
                if s.unresolved > 0 { badge("bubble.left.fill", "\(s.unresolved)", Theme.warning, "\(s.unresolved) comment thread\(s.unresolved == 1 ? "" : "s") still open") }
                else if s.resolved > 0 { badge("checkmark.bubble", "\(s.resolved)", Theme.success, "All \(s.resolved) comment thread\(s.resolved == 1 ? "" : "s") resolved") }
                if !s.approved.isEmpty { badge("checkmark.circle.fill", "\(s.approved.count)", Theme.success, "Approved by " + s.approved.joined(separator: ", ")) }
                if !s.changes.isEmpty { badge("plusminus.circle.fill", "\(s.changes.count)", Theme.danger, "Changes requested by " + s.changes.joined(separator: ", ")) }
                if !s.requested.isEmpty && s.approved.isEmpty && s.changes.isEmpty { badge("person.crop.circle.badge.clock", "\(s.requested.count)", Theme.mutedForeground, "Review requested from " + s.requested.joined(separator: ", ")) }
            }
        }
    }
    private func badge(_ icon: String, _ text: String, _ color: Color, _ help: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon).font(.scaled(size: 10, weight: .semibold)).accessibilityHidden(true)
            Text(text).font(.scaled(size: 11.5, weight: .medium).monospacedDigit())
        }.foregroundStyle(color).help(help)
    }
}
