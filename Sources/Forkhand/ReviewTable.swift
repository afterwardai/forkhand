import SwiftUI
import AppKit
import ForkhandCore

/// What an agent job on a pull request is doing, where its button was: start it, or see how the run it started is going. Starting one keeps
/// you on the page you are on.
struct RunQuickAction: View {
    @Environment(AppState.self) private var state
    let kind: JobKind
    let pr: PullRequest
    let label: String

    /// The latest run of this job on this pull request, while it is under way or for a day after it ends.
    private var run: JobRun? {
        guard let r = state.latestRun(of: .builtin(kind), pr: pr.number) else { return nil }
        return r.status == .running || r.status == .queued || Date().timeIntervalSince(r.finishedAt ?? r.startedAt) < 86_400 ? r : nil
    }

    var body: some View {
        HStack(spacing: 6) {
            if let r = run {
                switch r.status {
                case .running:
                    Button { state.openRun(r.id) } label: {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini).tint(Theme.agent)
                            Text(r.startedAt, style: .timer).monospacedDigit().foregroundStyle(Theme.agent)
                        }.font(.scaled(size: 12, weight: .medium))
                    }.buttonStyle(.plain).help("\(kind.title) is running. Click to watch.")
                    Button("Stop") { state.stopRun(r.id) }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .xs))
                case .queued:
                    Text("Queued").font(.scaled(size: 12, weight: .medium)).foregroundStyle(Theme.dim).help("Starts when an agent slot is free")
                    Button("Cancel") { state.cancelQueued(r.id) }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .xs))
                case .done, .awaitingApproval:
                    Button { state.openRun(r.id) } label: { Label("Result", systemImage: "checkmark") }
                        .buttonStyle(PrimerButtonStyle(variant: .outline, size: .xs)).help("\(kind.title) finished. Open its result.")
                case .failed:
                    Button { state.runJob(kind, pr: pr) } label: { Label("Retry", systemImage: "arrow.clockwise") }
                        .buttonStyle(PrimerButtonStyle(variant: .agent, size: .xs)).help(r.error ?? "The run failed. Try again.")
                }
            } else {
                Button { state.runJob(kind, pr: pr) } label: { Label(label, systemImage: "sparkles") }
                    .buttonStyle(PrimerButtonStyle(variant: .agent, size: .xs)).disabled(!state.scanProvider.ready)
                    .help(state.scanProvider.ready ? "\(kind.title) with an agent. You stay on this page." : "Add an API key in Settings first")
            }
        }.lineLimit(1).fixedSize()
    }
}

/// The Review page's list, in the same table as Pull Requests: one box, the same columns and row, grouped by why each item needs you, with
/// the action that settles it on the row.
struct ReviewTable: View {
    @Environment(AppState.self) private var state
    let items: [InboxItem]
    @Binding var selectedID: String?
    @Binding var collapsed: Set<InboxKind>
    @State private var width: CGFloat = 0

    /// Beside an open item the list is a narrow column: the row keeps its two icons and drops the worded button.
    private var narrow: Bool { width > 0 && width < 640 }
    private var actionsWidth: CGFloat { narrow ? 60 : 196 }

    var body: some View {
        let cols = TableCols.forWidth(max(width - 32 - (actionsWidth - 60), 0), showAuthor: true)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Review").font(.scaled(size: 20, weight: .semibold))
                if state.inboxLoading || state.fleetLoading { ProgressView().controlSize(.small) }
                Spacer()
                if !state.inboxDismissed.isEmpty {
                    Button("Bring back \(state.inboxDismissed.count) dismissed") { state.restoreDismissed() }.buttonStyle(PrimerButtonStyle(variant: .ghost, size: .sm))
                }
            }
            VStack(spacing: 0) {
                summary
                Rectangle().fill(Theme.line).frame(height: 1)
                columnHeader(cols)
                Rectangle().fill(Theme.line).frame(height: 1)
                SnapScroll(spacing: 0) {
                    ForEach(InboxKind.allCases, id: \.self) { kind in
                        // A pull request sent back, or approved and still open, is listed under that heading whatever else is wrong with it.
                        let group = InboxBuilder.members(of: kind, in: items, me: state.githubUser)
                        if !group.isEmpty {
                            groupHeader(kind, count: group.count)
                            if !collapsed.contains(kind) { ForEach(group) { row($0, cols, in: kind) } }
                        }
                    }
                }
            }
            .background(Theme.bg)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Theme.line))
        }
        .padding(.horizontal, narrow ? 12 : 20).padding(.top, 14).padding(.bottom, 16)
        .measuredWidth($width)
    }

    private var summary: some View {
        HStack(spacing: 14) {
            Image(systemName: "tray.full").font(.scaled(size: 13)).foregroundStyle(Theme.good).accessibilityHidden(true)
            Text("\(items.count) need\(items.count == 1 ? "s" : "") you").font(.scaled(size: 13, weight: .semibold))
            Spacer()
            ForEach(InboxKind.allCases, id: \.self) { k in
                let n = InboxBuilder.members(of: k, in: items, me: state.githubUser).count
                if n > 0, !narrow {
                    HStack(spacing: 5) { Circle().fill(k.color).frame(width: 6, height: 6).accessibilityHidden(true); Text(verbatim: "\(n) \(Self.title(k).lowercased())") }
                        .font(.scaled(size: 12)).foregroundStyle(Theme.dim).lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 16).frame(height: 40).background(Theme.panel)
    }

    private func columnHeader(_ c: TableCols) -> some View {
        HStack(spacing: 12) {
            Text("Title").padding(.leading, 30).frame(minWidth: TableCols.titleMin - 30, maxWidth: .infinity, alignment: .leading)
            if c.review { Text("Review").frame(width: 128, alignment: .leading) }
            if c.checks { Text("Checks").frame(width: 48) }
            if c.risk { Text("Risk").frame(width: 68, alignment: .leading) }
            if c.changes { Text("Changes").frame(width: c.compact ? 92 : 150, alignment: .trailing) }
            if c.updated { Text("Updated").frame(width: 84, alignment: .trailing) }
            if c.author { Text("Author").frame(width: 140, alignment: .leading) }
            Color.clear.frame(width: actionsWidth)
        }
        .font(.scaled(size: 12, weight: .semibold)).foregroundStyle(Theme.dim)
        .padding(.horizontal, 16).frame(height: 31).background(Theme.panel)
    }

    private func groupHeader(_ kind: InboxKind, count: Int) -> some View {
        let open = !collapsed.contains(kind)
        return Button { if open { collapsed.insert(kind) } else { collapsed.remove(kind) } } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right").font(.scaled(size: 9, weight: .bold)).foregroundStyle(Theme.faint).rotationEffect(.degrees(open ? 90 : 0)).frame(width: 12).accessibilityHidden(true)
                RoundedRectangle(cornerRadius: 2).fill(kind.color).frame(width: 8, height: 8)
                Text(Self.title(kind)).font(.scaled(size: 12.5, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Text(verbatim: "\(count)").font(.scaled(size: 12)).foregroundStyle(Theme.dim)
                if !narrow { Text(verbatim: hint(kind)).font(.scaled(size: 12)).foregroundStyle(Theme.faint).lineLimit(1) }
                Spacer()
            }
            .padding(.horizontal, 16).frame(height: 30).background(Theme.panel)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    static func title(_ k: InboxKind) -> String { k == .readyToMerge ? "Approved, not merged" : k.title }

    private func hint(_ k: InboxKind) -> String {
        switch k {
        case .reviewRequested: "Someone is waiting on you"
        case .conflicts: "Yours, and no longer merges"
        case .changesRequested: "Yours, sent back by a reviewer"
        case .ciFailing: "Yours, with red checks"
        case .needsRestack: "The pull request under it has merged"
        case .readyToMerge: "Yours, approved, and still open"
        case .unpushedWork: "Commits that exist only on this Mac"
        case .idleChanges: "Uncommitted work with no agent running"
        }
    }

    // MARK: rows

    @ViewBuilder private func row(_ item: InboxItem, _ c: TableCols, in group: InboxKind) -> some View {
        if let pr = item.pr { prRow(item, pr, c, in: group) } else { worktreeRow(item) }
    }

    private func prRow(_ item: InboxItem, _ pr: PullRequest, _ c: TableCols, in group: InboxKind) -> some View {
        HStack(spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                PRIcon(color: pr.isDraft ? Theme.faint : Theme.good, size: 16).frame(width: 18).padding(.top, 2)
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: pr.title).font(.scaled(size: 14, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(2).multilineTextAlignment(.leading)
                    HStack(spacing: 8) {
                        Text(verbatim: Theme.prNumber(pr.number)).font(.scaled(size: 12, design: .monospaced)).foregroundStyle(Theme.dim)
                        BranchRef(name: pr.head)
                        PostedIcons(pr: pr.number); FeedbackBadges(pr: pr)
                        if !c.updated, let d = item.date { Text(verbatim: shortAge(d)).font(.scaled(size: 12)).foregroundStyle(Theme.faint) }
                        // In the approved group, what still stands between it and a merge.
                        if group == .readyToMerge, let b = InboxBuilder.blocker(pr) { Text(verbatim: b).font(.scaled(size: 12)).foregroundStyle(Theme.warn).lineLimit(1) }
                    }
                    if !(c.review && c.risk && c.changes) {
                        HStack(spacing: 10) {
                            if !c.review { PRCells.review(pr) }
                            if !c.risk { RiskLabel(risk: state.prRisks[pr.number], scanning: false) }
                            if !c.changes { PRCells.changes(pr) }
                            if !c.checks { PRCells.checks(pr) }
                        }
                    } else if !c.checks { PRCells.checks(pr) }
                }
            }.frame(minWidth: TableCols.titleMin - 30, maxWidth: .infinity, alignment: .leading)
            if c.review { PRCells.review(pr).frame(width: 128, alignment: .leading) }
            if c.checks { PRCells.checks(pr).frame(width: 48) }
            if c.risk { RiskLabel(risk: state.prRisks[pr.number], scanning: false).frame(width: 68, alignment: .leading) }
            if c.changes {
                HStack(spacing: 8) { PRCells.changes(pr); if !c.compact { DiffStat(add: pr.additions, del: pr.deletions) } }.frame(width: c.compact ? 92 : 150, alignment: .trailing)
            }
            if c.updated { Text(item.date.map(shortAge) ?? "—").font(.scaled(size: 12).monospacedDigit()).foregroundStyle(Theme.dim).frame(width: 84, alignment: .trailing) }
            if c.author {
                HStack(spacing: 6) {
                    Avatar(login: pr.author, size: 20)
                    Text(verbatim: pr.author).font(.scaled(size: 13)).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle)
                }.frame(width: 140, alignment: .leading)
            }
            actions(item, pr, in: group)
        }
        .padding(.horizontal, 16).padding(.vertical, 6).frame(minHeight: 50)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
        .contentShape(Rectangle())
        .onTapGesture { state.openPR(pr.number) }
        .contextMenu {
            if let u = pr.url { Button("Open on GitHub") { NSWorkspace.shared.open(u) } }
            Button("Open details") { state.openPR(pr.number) }
            Menu("Run job") { ForEach(state.jobChoices(pullRequest: true)) { c in Button(c.title) { state.run(c, pr: pr) } } }
            Divider()
            Button("Dismiss until it changes") { state.dismiss(item) }
        }
    }

    /// The action that settles this kind of item, then the two every row has: open it, and set it aside.
    private func actions(_ item: InboxItem, _ pr: PullRequest, in group: InboxKind) -> some View {
        // The action is the one for the heading it is listed under, except that an approved one is first unblocked.
        let kind: InboxKind = group == .readyToMerge ? (pr.mergeable == .conflicting ? .conflicts : pr.checks == .failing ? .ciFailing : .readyToMerge) : group
        return HStack(spacing: 4) {
            Spacer(minLength: 0)
            if !narrow { switch kind {
            case .conflicts: RunQuickAction(kind: .resolveConflicts, pr: pr, label: "Resolve")
            case .ciFailing: RunQuickAction(kind: .fixCI, pr: pr, label: "Fix CI")
            case .changesRequested: RunQuickAction(kind: .resolveFeedback, pr: pr, label: "Resolve")
            case .reviewRequested: RunQuickAction(kind: .reviewPR, pr: pr, label: "Review")
            case .needsRestack:
                Button { state.perform(.updateBranch(rebase: false), on: pr) } label: { Label("Update", systemImage: "arrow.triangle.2.circlepath") }
                    .buttonStyle(PrimerButtonStyle(variant: .outline, size: .xs)).disabled(state.prActionBusy[pr.number] != nil)
                    .help("Bring \(pr.base) into this branch on GitHub")
            case .readyToMerge:
                Button { state.openPR(pr.number) } label: { Label("Merge…", systemImage: "arrow.triangle.merge") }
                    .buttonStyle(PrimerButtonStyle(variant: .outline, size: .xs)).help("Open it to merge")
            case .unpushedWork, .idleChanges: EmptyView()
            } }
            Button { state.openPR(pr.number) } label: { Image(systemName: "eye").frame(width: 26, height: 26).contentShape(Rectangle()).accessibilityLabel("Open this pull request") }
                .buttonStyle(.plain).foregroundStyle(Theme.dim).help("Open this pull request")
            Button { state.dismiss(item) } label: { Image(systemName: "bell.slash").frame(width: 26, height: 26).contentShape(Rectangle()).accessibilityLabel("Dismiss until it changes") }
                .buttonStyle(.plain).foregroundStyle(Theme.dim).help("Dismiss until it changes")
        }.frame(width: actionsWidth, alignment: .trailing)
    }

    private func worktreeRow(_ item: InboxItem) -> some View {
        let isSelected = item.id == selectedID
        return HStack(spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "cpu").font(.scaled(size: 13)).foregroundStyle(Theme.done).frame(width: 18).padding(.top, 2).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: item.title).font(.scaled(size: 14, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    Text(verbatim: item.detail).font(.scaled(size: 12)).foregroundStyle(Theme.dim).lineLimit(1)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if let d = item.date { Text(verbatim: shortAge(d)).font(.scaled(size: 12).monospacedDigit()).foregroundStyle(Theme.dim) }
            HStack(spacing: 4) {
                Spacer(minLength: 0)
                if !narrow, let path = item.worktreePath {
                    Button { NSWorkspace.shared.open(URL(fileURLWithPath: path)) } label: { Label("Open folder", systemImage: "folder") }
                        .buttonStyle(PrimerButtonStyle(variant: .outline, size: .xs))
                }
                Button { selectedID = item.id } label: { Image(systemName: "eye").frame(width: 26, height: 26).contentShape(Rectangle()).accessibilityLabel("See what is in it") }
                    .buttonStyle(.plain).foregroundStyle(Theme.dim).help("See what is in it")
                Button { state.dismiss(item) } label: { Image(systemName: "bell.slash").frame(width: 26, height: 26).contentShape(Rectangle()).accessibilityLabel("Dismiss until it changes") }
                    .buttonStyle(.plain).foregroundStyle(Theme.dim).help("Dismiss until it changes")
            }.frame(width: actionsWidth, alignment: .trailing)
        }
        .padding(.horizontal, 16).padding(.vertical, 6).frame(minHeight: 50)
        .background(isSelected ? Theme.accent.opacity(0.10) : .clear)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
        .contentShape(Rectangle())
        .onTapGesture { selectedID = item.id }
    }
}

/// The cells every pull request table shows the same way.
enum PRCells {
    @MainActor @ViewBuilder static func review(_ pr: PullRequest) -> some View {
        if pr.isDraft { Pill(text: "Draft", color: Theme.dim) }
        else {
            switch pr.review {
            case .approved: Pill(text: "Approved", color: Theme.good, icon: "checkmark")
            case .changesRequested: Pill(text: "Changes requested", color: Theme.bad, icon: "plusminus")
            case .required: Pill(text: "Review required", color: Theme.warn, icon: "circle.dashed")
            case .none: Text("—").foregroundStyle(Theme.faint)
            }
        }
    }

    @MainActor @ViewBuilder static func checks(_ pr: PullRequest) -> some View {
        switch pr.checks {
        case .passing: Image(systemName: "checkmark").font(.scaled(size: 12, weight: .bold)).foregroundStyle(Theme.good).accessibilityLabel("All checks passed").help("All checks passed")
        case .failing: Image(systemName: "xmark").font(.scaled(size: 12, weight: .bold)).foregroundStyle(Theme.bad).accessibilityLabel("Some checks failed").help("Some checks failed")
        case .pending: Image(systemName: "circle.fill").font(.scaled(size: 8)).foregroundStyle(Theme.warn).accessibilityLabel("Checks are running").help("Checks are running")
        case .none: Text("—").foregroundStyle(Theme.faint)
        }
    }

    @MainActor static func changes(_ pr: PullRequest) -> some View {
        HStack(spacing: 4) {
            Text(verbatim: "+\(pr.additions)").foregroundStyle(Theme.good)
            Text(verbatim: "−\(pr.deletions)").foregroundStyle(Theme.bad)
        }.font(.scaled(size: 12).monospacedDigit())
    }
}
