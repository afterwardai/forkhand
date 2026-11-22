import SwiftUI
import ForkhandCore

/// All open work on one board. A card is a pull request, with the agent tasks on it shown on the card, or a task that has no pull request yet.
/// What waits for you is listed first; below it, each card sits in the lane that says what the work waits for.
struct PipelineView: View {
    @Environment(AppState.self) private var state
    @AppStorage("pipelineScope") private var scopeRaw = WorkScope.mine.rawValue
    @State private var composing = false
    @State private var unfolded: Set<String> = []
    @State private var allNeeds = false

    private var scope: WorkScope { state.githubUser == nil ? .team : (WorkScope(rawValue: scopeRaw) ?? .mine) }

    var body: some View {
        let whole = WorkBoard.build(prs: state.pullRequests, tasks: state.tasks, me: state.githubUser, scope: scope, risk: state.prRisks.mapValues(\.tier))
        let focus = state.focusedGoalID.flatMap { id in state.goals.first { $0.id == id } }
        let model = focus.map { g in whole.only(taskIDs: Set(g.tasks.values)) } ?? whole
        let working = focus == nil ? state.fleet.filter { state.fleetStatus($0) == .running && !$0.isMain } : []
        VStack(alignment: .leading, spacing: 0) {
            header(model)
            GoalsBar()
            if focus == nil, !model.needsYou.isEmpty { needsYou(model.needsYou) }
            if let focus { GoalRoom(goal: focus) { boardColumns(model, working: working) } }
            else { boardColumns(model, working: working) }
        }
        .sheet(isPresented: $composing) { TaskComposer() }
        .sheet(item: Binding(get: { state.task(state.openTaskID) }, set: { state.openTaskID = $0?.id })) { t in TaskSheet(taskID: t.id) }
        .onAppear { state.loadJobs() }
        .task(id: state.repo?.url.path ?? "") { if !Snapshot.active { await state.loadFleet() } }
    }

    // MARK: board

    @ViewBuilder private func boardColumns(_ model: WorkBoardModel, working: [FleetEntry]) -> some View {
        GeometryReader { g in
                // Every column is the same width: an equal share of the window, and never narrower than a card needs. When the window is too
                // narrow for that, the board scrolls sideways and the columns keep their width.
                let n = CGFloat(WorkLane.allCases.count)
                let each = max(300, ((g.size.width - 48 - 12 * (n - 1)) / n).rounded(.down))
                let cols = HStack(alignment: .top, spacing: 12) {
                    ForEach(WorkLane.allCases) { lane in
                        column(lane, model.lanes[lane] ?? [], count: model.count(lane), working: lane == .building ? working : []).frame(width: each)
                    }
                }.padding(.horizontal, 24).padding(.bottom, 20)
                if Snapshot.active { cols.frame(width: g.size.width, height: g.size.height, alignment: .top) }
                else { ScrollView(.horizontal) { cols.frame(minWidth: g.size.width, minHeight: g.size.height, maxHeight: g.size.height) } }
            }
    }

    // MARK: header

    private func header(_ model: WorkBoardModel) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text("Pipeline").font(Theme.Font.title)
            if state.githubUser != nil {
                SegmentedTabs(items: [(WorkScope.mine.rawValue, "Mine · \(model.mineCount)"), (WorkScope.team.rawValue, "Everyone · \(model.teamCount)")], selection: $scopeRaw)
            }
            Text(scope == .mine ? "Your pull requests, the ones you review, and everything you asked agents to do." : "Every open pull request and task in this repository.")
                .font(.scaled(size: 13)).foregroundStyle(Theme.dim).lineLimit(1)
            Spacer(minLength: 8)
            BoardShareButton()
            tasksMenu
            Button { composing = true } label: { Label("New task", systemImage: "plus") }.buttonStyle(PrimerButtonStyle(variant: .default, size: .sm))
        }.padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 14)
    }

    /// Every task, open first, to reach one that is no longer on a card.
    private var tasksMenu: some View {
        let list = state.tasks.filter { $0.job != "follow-up" }.sorted { ($0.isOpen ? 0 : 1, $1.createdAt) < ($1.isOpen ? 0 : 1, $0.createdAt) }
        return Menu {
            if list.isEmpty { Text("No tasks yet") }
            ForEach(list.prefix(25)) { t in
                Button { state.openTaskID = t.id } label: { Text(verbatim: "\(TaskBoard.column(t, in: state.tasks).title): \(t.title)") }
            }
        } label: { Label("Tasks \(list.filter(\.isOpen).count)", systemImage: "checklist") }
        .menuStyle(.borderlessButton).fixedSize().help("Every task, newest first")
    }

    // MARK: needs you

    private func needsYou(_ items: [WorkItem]) -> some View {
        let shown = allNeeds ? items : Array(items.prefix(4))
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill").font(.scaled(size: 12)).foregroundStyle(Theme.warning).accessibilityHidden(true)
                Text("Needs you").font(Theme.Font.headline)
                Counter(n: items.count)
                Spacer()
                if items.count > 4 { Button(allNeeds ? "Show fewer" : "Show all \(items.count)") { withAnimation(.snappy(duration: 0.18)) { allNeeds.toggle() } }.buttonStyle(.plain).font(Theme.Font.caption).foregroundStyle(Theme.info) }
            }.padding(.horizontal, 14).padding(.vertical, 7)
            ForEach(shown) { item in
                Button { open(item) } label: {
                    HStack(spacing: 10) {
                        Chip(text: item.attention?.label ?? "", tone: tone(item.attention), dot: true).fixedSize()
                        if let n = item.pr?.number { Text(Theme.prNumber(n)).font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.faint) }
                        Text(verbatim: item.pr?.title ?? item.task?.title ?? "").font(Theme.Font.bodyStrong).lineLimit(1).opensPR(item.pr?.number)
                        Text(verbatim: item.attention?.detail ?? "").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(action(item.attention)).font(Theme.Font.caption).foregroundStyle(Theme.info)
                        Image(systemName: "chevron.right").font(.scaled(size: 9, weight: .semibold)).foregroundStyle(Theme.faint).accessibilityHidden(true)
                    }
                    .padding(.horizontal, 14).frame(height: 32).contentShape(Rectangle())
                    .overlay(alignment: .top) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
                }.buttonStyle(.plain)
            }
        }
        .background(Theme.card)
        .overlay(alignment: .leading) { LaneRail(color: Theme.warning) }
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card))
        .padding(.horizontal, 24).padding(.bottom, 14)
    }

    private func tone(_ a: WorkAttention?) -> Chip.Tone {
        switch a { case .question, .approval: .warn; case .changesRequested, .checksFailing, .conflicts: .bad; case .reviewRequested: .accent; case nil: .neutral }
    }
    private func action(_ a: WorkAttention?) -> String {
        switch a { case .question: "Answer"; case .approval: "Review the plan"; case .reviewRequested: "Review"; default: "Open" }
    }
    private func open(_ item: WorkItem) {
        switch item.attention {
        case .question(let id, _): state.decideFocus = "task:" + id; state.section = .decide
        case .approval(let id): state.openTaskID = id
        default: if let n = item.pr?.number { state.openPR(n) } else if let t = item.task { state.openTaskID = t.id }
        }
    }

    // MARK: lanes

    private func column(_ lane: WorkLane, _ groups: [LaneGroup], count: Int, working: [FleetEntry]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: icon(lane)).font(.scaled(size: 12)).foregroundStyle(Theme.dim).accessibilityHidden(true)
                Text(lane.title).font(Theme.Font.headline).lineLimit(1).fixedSize().layoutPriority(1)
                Counter(n: count + working.count)
                Spacer(minLength: 4)
                Text(lane.hint).font(Theme.Font.caption).foregroundStyle(Theme.faint).lineLimit(1)
            }.padding(.horizontal, 6).frame(height: 25)
            // The cards are direct children of a lazy stack, so a lane with a hundred of them only builds the ones in view.
            let rows = laneRows(groups, lane)
            PageScroll { LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(working, id: \.path) { w in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) { Chip(text: "Agent working", tone: .agent, dot: true); Spacer(minLength: 0) }
                        Text(w.name).font(.scaled(size: 12.5, weight: .medium)).lineLimit(1)
                        Text(w.lastSubject ?? "Working").font(Theme.Font.caption).foregroundStyle(Theme.dim).lineLimit(2)
                    }.card()
                }
                ForEach(rows) { r in
                    switch r.kind {
                    case .header(let g): groupHeader(g, lane)
                    case .item(let item): if item.pr != nil { prCard(item, lane) } else if let t = item.task { TaskCard(task: t) }
                    }
                }
                if groups.isEmpty && working.isEmpty { Text(empty(lane)).font(Theme.Font.caption).foregroundStyle(Theme.faint).padding(.horizontal, 6).padding(.top, 2).fixedSize(horizontal: false, vertical: true) }
            } }
        }
        .padding(8).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .leading) { Rectangle().fill(Theme.borderMuted).frame(width: 1) }
    }

    private struct LaneRow: Identifiable {
        enum Kind { case header(LaneGroup), item(WorkItem) }
        let id: String
        let kind: Kind
    }

    /// A lane's groups as one flat list: each group's heading, then its cards unless the group is folded.
    private func laneRows(_ groups: [LaneGroup], _ lane: WorkLane) -> [LaneRow] {
        var out: [LaneRow] = []
        for g in groups {
            let key = "\(lane.rawValue):\(g.id)"
            if !g.title.isEmpty { out.append(LaneRow(id: "h-" + key, kind: .header(g))) }
            if !(g.folded && !unfolded.contains(key)) { out += g.items.map { LaneRow(id: "i-" + key + "-" + $0.id, kind: .item($0)) } }
        }
        return out
    }

    @ViewBuilder private func groupHeader(_ g: LaneGroup, _ lane: WorkLane) -> some View {
        let key = "\(lane.rawValue):\(g.id)"
        let folded = g.folded && !unfolded.contains(key)
        Button { if g.folded { if unfolded.contains(key) { unfolded.remove(key) } else { unfolded.insert(key) } } } label: {
            HStack(spacing: 6) {
                if g.folded { Image(systemName: folded ? "chevron.right" : "chevron.down").font(.scaled(size: 9, weight: .bold)).foregroundStyle(Theme.faint).accessibilityHidden(true) }
                Text(g.title).font(Theme.Font.caption.weight(.semibold)).foregroundStyle(Theme.mutedForeground)
                Text("\(g.items.count)").font(Theme.Font.caption.monospacedDigit()).foregroundStyle(Theme.faint)
                Spacer()
            }.padding(.horizontal, 6).padding(.top, 4).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!g.folded)
    }

    private func icon(_ l: WorkLane) -> String {
        switch l { case .building: "hammer"; case .checks: "checkmark.shield"; case .review: "eye"; case .ready: "shippingbox" }
    }
    private func empty(_ l: WorkLane) -> String {
        switch l {
        case .building: "Nothing is being written. Add a task and an agent takes it."
        case .checks: "No pull request is waiting on CI."
        case .review: "Nothing is waiting for a review."
        case .ready: "Nothing is approved and green yet."
        }
    }

    // MARK: cards

    private func prCard(_ item: WorkItem, _ lane: WorkLane) -> some View {
        let pr = item.pr!
        let tier = state.prRisks[pr.number]?.tier
        let cc = state.conflictCount(for: pr.number)
        return Button { state.openPR(pr.number) } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    if let t = tier { Chip(text: t.title, tone: t == .high ? .bad : t == .medium ? .warn : .good) }
                    Text(Theme.prNumber(pr.number)).font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.faint)
                    Spacer(minLength: 4)
                    status(pr, lane)
                }
                Text(pr.title).font(.scaled(size: 12.5)).lineLimit(2).multilineTextAlignment(.leading)
                if let t = item.tasks.first(where: { $0.goalID != nil }) { GoalTag(task: t) }
                if !item.tasks.isEmpty {
                    FlowLayout(spacing: 5) { ForEach(item.tasks.prefix(4)) { t in taskChip(t) } }
                }
                Rectangle().fill(Theme.lineMuted).frame(height: 1)
                HStack(spacing: 8) {
                    Text(pr.author).font(Theme.Font.caption).foregroundStyle(Theme.dim).lineLimit(1)
                    Spacer(minLength: 4)
                    PostedIcons(pr: pr.number); FeedbackBadges(pr: pr)
                    if cc > 0 { Label("\(cc)", systemImage: "arrow.triangle.merge").labelStyle(.titleAndIcon).font(Theme.Font.caption.monospacedDigit()).foregroundStyle(Theme.warn).help("May conflict with \(cc) other open pull request\(cc == 1 ? "" : "s")") }
                    Text("+\(pr.additions)").font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.good)
                    Text("−\(pr.deletions)").font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.bad)
                }
            }
            .laneCard(edge: item.attention != nil ? Theme.warning : state.laneColor(forPR: pr.number) ?? Theme.border)
        }.buttonStyle(.plain)
    }

    /// The one thing about the pull request that explains its lane.
    @ViewBuilder private func status(_ pr: PullRequest, _ lane: WorkLane) -> some View {
        switch lane {
        case .building: Chip(text: "Draft", tone: .neutral)
        case .checks:
            Chip(text: pr.mergeable == .conflicting ? "Conflicts" : pr.checks == .failing ? "Checks failing" : "Checks running",
                 tone: pr.checks == .pending && pr.mergeable != .conflicting ? .neutral : .bad, dot: true)
        case .review:
            if pr.review == .changesRequested { Chip(text: "Changes requested", tone: .bad) }
            else if WorkBoard.isReviewer(pr, me: state.githubUser) { Chip(text: "Your review", tone: .accent, dot: true) }
        case .ready: Chip(text: "Approved", tone: .good, icon: "checkmark")
        }
    }

    /// A task on this pull request: which job, and where it stands. Click to read its thread.
    private func taskChip(_ t: FactoryTask) -> some View {
        let label = state.choice(for: t.job)?.title ?? t.job
        let (text, tone, dot): (String, Chip.Tone, Bool) = switch t.state {
        case .claimed: (label, .agent, true)
        case .blocked: (label + (t.hold == .awaitingApproval ? ": approve" : ": question"), .warn, true)
        case .ready: (label + (TaskBoard.canStart(t, in: state.tasks) ? ": queued" : ": waiting"), .neutral, false)
        case .suspended: (label + ": suspended", .neutral, false)
        case .done: (label + " ✓", .good, false)
        case .failed: (label + " failed", .bad, false)
        }
        return Button { state.openTaskID = t.id } label: { Chip(text: text, tone: tone, dot: dot) }.buttonStyle(.plain).help(t.question ?? t.thread.last?.text ?? t.title)
    }
}

private extension View {
    func card() -> some View {
        laneCard(edge: Theme.agent)
    }
}
