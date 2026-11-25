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
                    Button { state.previewStart(kind, prs: [pr]) } label: { Label("Retry", systemImage: "arrow.clockwise") }
                        .buttonStyle(PrimerButtonStyle(variant: .agent, size: .xs)).help(r.error ?? "The run failed. Try again.")
                }
            } else {
                Button { state.previewStart(kind, prs: [pr]) } label: { Label(label, systemImage: "sparkles") }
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
    @State private var query = ""
    @State private var hoverID: String?

    private func matches(_ i: InboxItem) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty || i.title.lowercased().contains(q) || i.detail.lowercased().contains(q) || (i.pr.map { "#\($0.number) \($0.head)".lowercased().contains(q) } ?? false)
    }

    var body: some View {
        let shown = items.filter(matches)
        let conflicts = shown.filter { $0.kind == .conflicts && $0.pr != nil }
        let free = max(max(state.factory.slots, 1) - RunLedger.running(state.jobRuns).count, 0)
        let todo = conflicts.filter { i in i.pr.map { !hasRun(.resolveConflicts, $0, activeOnly: true) } ?? false }
        let k = min(max(free, 1), todo.count, 4)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 10) {
                Text("Review").font(.scaled(size: 22)).tracking(-0.5)
                TagChip(text: query.isEmpty ? "\(items.count) need\(items.count == 1 ? "s" : "") you" : "\(shown.count) match")
                if state.inboxLoading || state.fleetLoading { ProgressView().controlSize(.small) }
                Spacer(minLength: 8)
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.scaled(size: 12)).foregroundStyle(Theme.faint).accessibilityHidden(true)
                    TextField("Filter by title, number or branch", text: $query).textFieldStyle(.plain).font(Theme.Font.body)
                    if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill").accessibilityLabel("Clear the filter") }.buttonStyle(.plain).foregroundStyle(Theme.faint) }
                }
                .padding(.horizontal, 10).frame(width: narrow ? 160 : 280, height: 30)
                .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.control)).overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(Theme.line))
                if !todo.isEmpty && !narrow {
                    Button { state.previewStart(.resolveConflicts, prs: todo.prefix(k).compactMap(\.pr)) } label: { Label("Fix \(k) now", systemImage: "plus") }
                        .buttonStyle(PrimerButtonStyle(variant: .agent)).disabled(!state.scanProvider.ready)
                        .help("Shows what the agents will do and cost, then starts one on each conflict")
                }
                if !state.inboxDismissed.isEmpty {
                    Button("Bring back \(state.inboxDismissed.count) dismissed") { state.restoreDismissed() }.buttonStyle(PrimerButtonStyle(variant: .ghost, size: .sm))
                }
            }
            VStack(spacing: 0) {
                if shown.isEmpty && !items.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Nothing matches “\(query)”").font(Theme.Font.bodyStrong)
                        Text("Check the number or the branch name, or clear the filter to see all \(items.count).").font(Theme.Font.body).foregroundStyle(Theme.dim)
                        Button("Clear filter") { query = "" }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm))
                    }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    SnapScroll(spacing: 0) {
                        ForEach(InboxKind.allCases, id: \.self) { kind in
                            // A pull request sent back, or approved and still open, is listed under that heading whatever else is wrong with it.
                            let group = InboxBuilder.members(of: kind, in: shown, me: state.githubUser)
                            if !group.isEmpty {
                                groupHeader(kind, count: group.count)
                                if !collapsed.contains(kind) || !query.isEmpty { ForEach(group) { row($0, in: kind) } }
                            }
                        }
                    }
                }
            }
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Theme.line))
        }
        .padding(.horizontal, narrow ? 12 : 24).padding(.top, 18).padding(.bottom, 16)
        .measuredWidth($width)
    }

    /// Whether this job already has a run on the pull request that is under way (or, unless `activeOnly`, finished in the last day).
    private func hasRun(_ kind: JobKind, _ pr: PullRequest, activeOnly: Bool = false) -> Bool {
        guard let r = state.latestRun(of: .builtin(kind), pr: pr.number) else { return false }
        if r.status == .running || r.status == .queued { return true }
        return !activeOnly && Date().timeIntervalSince(r.finishedAt ?? r.startedAt) < 86_400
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

    @ViewBuilder private func row(_ item: InboxItem, in group: InboxKind) -> some View {
        if let pr = item.pr { prRow(item, pr, in: group) } else { worktreeRow(item) }
    }

    /// The dot says why it is here; everything else is quiet unless it is not the default. A passing check, a read review and a small risk show nothing.
    private func prRow(_ item: InboxItem, _ pr: PullRequest, in group: InboxKind) -> some View {
        let tier = state.prRisks[pr.number]?.tier
        let kind: InboxKind = group == .readyToMerge ? (pr.mergeable == .conflicting ? .conflicts : pr.checks == .failing ? .ciFailing : .readyToMerge) : group
        let job: JobKind? = kind == .conflicts ? .resolveConflicts : kind == .ciFailing ? .fixCI : kind == .changesRequested ? .resolveFeedback : kind == .reviewRequested ? .reviewPR : nil
        let live = job.map { hasRun($0, pr) } ?? false
        let hover = hoverID == item.id
        return HStack(spacing: 12) {
            Circle().fill(pr.isDraft && kind != .conflicts ? Theme.faint : group.color).frame(width: 7, height: 7).accessibilityHidden(true)
                .help(pr.isDraft ? "Draft" : Self.title(group))
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: pr.title).font(.scaled(size: 13.5, weight: .medium)).foregroundStyle(Theme.text).lineLimit(2).multilineTextAlignment(.leading)
                HStack(spacing: 8) {
                    Text(verbatim: Theme.prNumber(pr.number) + " " + pr.head).font(Theme.Font.mono).foregroundStyle(Theme.faint).lineLimit(1).truncationMode(.middle)
                    PostedIcons(pr: pr.number); FeedbackBadges(pr: pr)
                    if group == .readyToMerge, let b = InboxBuilder.blocker(pr) { Text(verbatim: b).font(.scaled(size: 12)).foregroundStyle(Theme.warn).lineLimit(1) }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if pr.checks == .failing && kind != .ciFailing { TagChip(text: "Checks failing", tone: .bad) }
            if let tier, tier == .high { TagChip(text: "High risk", tone: .bad) } else if let tier, tier == .medium { TagChip(text: "Medium risk", tone: .warn) }
            if pr.review == .changesRequested && kind != .changesRequested { TagChip(text: "Changes requested", tone: .bad) }
            if !narrow { SizeBar(add: pr.additions, del: pr.deletions) }
            Text(item.date.map(shortAge) ?? "").font(.scaled(size: 11.5).monospacedDigit()).foregroundStyle(Theme.faint).frame(width: 30, alignment: .trailing)
            actions(item, pr, kind: kind, visible: hover || live)
        }
        .padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 48)
        .background(hover ? Theme.inset : .clear)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
        .contentShape(Rectangle())
        .onHover { hoverID = $0 ? item.id : (hoverID == item.id ? nil : hoverID) }
        .onTapGesture { state.openPR(pr.number) }
        .contextMenu {
            if let u = pr.url { Button("Open on GitHub") { NSWorkspace.shared.open(u) } }
            Button("Open details") { state.openPR(pr.number) }
            Menu("Run job") { ForEach(state.jobChoices(pullRequest: true)) { c in Button(c.title) { state.run(c, pr: pr) } } }
            Divider()
            Button("Dismiss until it changes") { state.dismiss(item) }
        }
    }

    /// The action that settles this kind of item, then the two every row has: open it, and set it aside. They appear when you point at the row.
    private func actions(_ item: InboxItem, _ pr: PullRequest, kind: InboxKind, visible: Bool) -> some View {
        HStack(spacing: 4) {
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
        }
        .frame(width: actionsWidth, alignment: .trailing).opacity(visible ? 1 : 0).animation(.easeOut(duration: 0.1), value: visible)
    }

    private func worktreeRow(_ item: InboxItem) -> some View {
        let isSelected = item.id == selectedID
        let hover = hoverID == item.id
        return HStack(spacing: 12) {
            Circle().fill(item.kind.color).frame(width: 7, height: 7).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: item.title).font(.scaled(size: 13.5, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
                Text(verbatim: item.detail).font(.scaled(size: 12)).foregroundStyle(Theme.faint).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(item.date.map(shortAge) ?? "").font(.scaled(size: 11.5).monospacedDigit()).foregroundStyle(Theme.faint).frame(width: 30, alignment: .trailing)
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
            }.frame(width: actionsWidth, alignment: .trailing).opacity(hover || isSelected ? 1 : 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 48)
        .background(isSelected ? Theme.accent.opacity(0.10) : hover ? Theme.inset : .clear)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
        .contentShape(Rectangle())
        .onHover { hoverID = $0 ? item.id : (hoverID == item.id ? nil : hoverID) }
        .onTapGesture { selectedID = item.id }
    }
}

/// How big a change is: the numbers, and a thin bar split between what was added and what was removed.
struct SizeBar: View {
    let add: Int, del: Int
    var body: some View {
        let share = add + del > 0 ? Double(add) / Double(add + del) : 1
        VStack(alignment: .trailing, spacing: 3) {
            HStack(spacing: 5) {
                Text(verbatim: "+\(add.formatted())").foregroundStyle(Theme.good)
                Text(verbatim: "−\(del.formatted())").foregroundStyle(Theme.bad)
            }.font(.scaled(size: 11.5).monospacedDigit())
            GeometryReader { g in
                HStack(spacing: 0) {
                    Rectangle().fill(Theme.good).frame(width: g.size.width * share)
                    Rectangle().fill(Theme.bad)
                }.clipShape(Capsule())
            }.frame(width: 76, height: 3)
        }
        .frame(width: 92, alignment: .trailing).accessibilityLabel("\(add) added, \(del) removed")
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
