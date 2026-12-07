import SwiftUI
import ForkhandCore

/// The home page. One sentence says where things stand; then what needs you, the agent slots with what each is doing, the last 24 hours drawn
/// as a log with a lane per slot, what finished today, and the day's budget.
struct MissionControlView: View {
    @Environment(AppState.self) private var state
    @State private var width: CGFloat = 0
    @State private var conflictsOpen = true

    var body: some View {
        let running = RunLedger.running(state.jobRuns)
        let plans = state.jobRuns.filter { $0.status == .awaitingApproval }
        let needs = NeedsYou.rank(state.inboxItems, risk: state.prRisks.mapValues(\.tier))
        let questions = state.heldTasks.filter { $0.hold == .needsInput }
        let total = needs.count + plans.count + questions.count
        let slots = max(state.factory.slots, 1)
        let side = width > 0 ? max((width - 48 - 12) * 0.37, 300) : 360
        PageScroll {
            VStack(alignment: .leading, spacing: 16) {
                LaunchHoldBanner()
                headline(total: total, running: running.count, queued: state.queuedRuns.count, slots: slots)
                tiles(total: total, needs: needs, asks: questions.count + plans.count)
                pair(side: side) { RunsByAgentChart() } and: { waitingPanel(questions, plans, needs) }
                pair(side: nil) { slotsPanel(running, slots: slots) } and: { ClearedCard() }
                pair(side: nil) { RecentRunsPanel() } and: { RecentActionsPanel() }
            }
            .padding(24).frame(maxWidth: 1180, alignment: .leading).frame(maxWidth: .infinity, alignment: .top)
            .measuredWidth($width)
        }
        .onAppear { state.loadJobs() }
        .task(id: state.repo?.url.path ?? "") { if !Snapshot.active { await state.loadInbox() } }
    }

    /// Two boxes side by side, as tall as each other; stacked when the page is narrow.
    @ViewBuilder private func pair<A: View, B: View>(side: CGFloat?, @ViewBuilder _ a: () -> A, @ViewBuilder and b: () -> B) -> some View {
        if width == 0 || width >= 900 {
            HStack(alignment: .top, spacing: 12) {
                a().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                if let side { b().frame(width: side).frame(maxHeight: .infinity, alignment: .topLeading) } else { b().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) }
            }.fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading, spacing: 12) { a(); b() }
        }
    }

    static func money(_ v: Double) -> String { v < 10 ? String(format: "$%.2f", v) : String(format: "$%.0f", v) }
    static func percent(_ runs: [JobRun], since: Date) -> String {
        let t = runs.filter { $0.startedAt >= since && $0.status != .running && $0.status != .queued }
        return t.isEmpty ? "–" : "\(Int((Double(t.filter { !$0.posts.isEmpty }.count) / Double(t.count) * 100).rounded()))%"
    }
    static func failed(_ runs: [JobRun], since: Date) -> String {
        let t = runs.filter { $0.startedAt >= since && $0.status != .running && $0.status != .queued }
        return t.isEmpty ? "–" : "\(Int((Double(t.filter { $0.status == .failed }.count) / Double(t.count) * 100).rounded()))%"
    }

    // MARK: the headline

    private func headline(total: Int, running: Int, queued: Int, slots: Int) -> some View {
        let first = total == 0
            ? Text("Nothing needs you.")
            : Text(total == 1 ? "1 thing" : "\(total) things").foregroundStyle(Theme.agent) + Text(total == 1 ? " needs you." : " need you.")
        let second: String = running == 0
            ? (total == 0 ? (slots == 1 ? "The slot is free." : "All \(slots) slots are free.") : "No agent is working.")
            : (running == 1 ? "1 agent is working." : "\(running) agents are working.") + (queued > 0 ? " \(queued) waiting for a slot." : "")
        let last = state.jobRuns.compactMap(\.finishedAt).max()
        let sub = "\(Self.money(state.spentToday)) spent today of \(Self.money(state.factory.dailyUSD))." + (running == 0 ? (last.map { " The last run finished \(Ago.short($0) == "now" ? "just now" : Ago.short($0) + " ago")." } ?? " Nothing has run yet.") : "")
        return VStack(alignment: .leading, spacing: 8) {
            (first + Text("\n" + second)).font(.scaled(size: 30)).tracking(-0.9).lineSpacing(1).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 640, alignment: .leading)
            Text(verbatim: sub).font(.scaled(size: 13.5)).foregroundStyle(state.spentToday >= state.factory.dailyUSD ? Theme.bad : Theme.dim)
        }
    }

    // MARK: tiles

    private func tiles(total: Int, needs: [InboxItem], asks: Int) -> some View {
        let cap = state.factory.dailyUSD, spent = state.spentToday
        let filled = cap > 0 ? min(40, Int((spent / (cap / 40)).rounded(.down))) : 0
        let ch = RunTrend.change(state.jobRuns, days: 30)
        let runs90 = RunTally.byDay(state.jobRuns, days: 90) { _ in "all" }.total
        let prs = state.pullRequests
        let conflicting = prs.filter { $0.mergeable == .conflicting }.count, drafts = prs.filter(\.isDraft).count, failing = prs.filter { $0.checks == .failing }.count
        let prTicks = (prs.filter { $0.mergeable == .conflicting }.map { _ in Theme.bad } + prs.filter { $0.mergeable != .conflicting && $0.checks == .failing }.map { _ in Theme.warning }
                       + prs.filter { $0.mergeable != .conflicting && $0.checks != .failing && $0.isDraft }.map { _ in Theme.faint.opacity(0.7) }
                       + prs.filter { $0.mergeable != .conflicting && $0.checks != .failing && !$0.isDraft }.map { _ in Theme.success }).prefix(48)
        let rest = total - asks
        let cols = Array(repeating: GridItem(.flexible(), spacing: 12), count: width > 0 && width < 760 ? 2 : 4)
        return LazyVGrid(columns: cols, spacing: 12) {
            StatTile(title: "Needs you", value: String(total), caption: total == 0 ? "Nothing is waiting" : asks == 0 ? "\(rest) to review" : rest == 0 ? "\(asks) to answer" : "\(asks) to answer, \(rest) to review",
                     footer: "Open Decide", action: { state.section = .decide }) {
                TickGauge(colors: Array(repeating: Theme.agent, count: asks) + Array(repeating: Theme.bad, count: max(rest, 0)), maxTick: 6)
            }
            StatTile(title: "Spent today", value: Self.money(spent), tag: TagChip(text: "of \(Self.money(cap))"), caption: "One tick is \(Self.money(cap / 40))",
                     footer: "See today's runs", action: { state.section = .jobs }) {
                TickGauge(colors: (0..<40).map { $0 < filled ? (spent >= cap ? Theme.bad : Theme.agent) : Theme.faint.opacity(0.38) }, maxTick: 8,
                          pointer: (at: cap > 0 ? spent / cap : 0, label: Self.money(spent)), axis: ("$0", Self.money(cap)))
            }
            StatTile(title: "Runs, 90 days", value: runs90.formatted(),
                     tag: ch.percent.map { TagChip(text: ($0 >= 0 ? "↑ " : "↓ ") + "\(abs($0))%", tone: $0 >= 0 ? .good : .warn) },
                     caption: ch.percent == nil ? "by week, all agents" : "against the 30 days before", footer: "See all runs", action: { state.section = .jobs }) {
                MiniSpark(values: RunTrend.weekly(state.jobRuns, weeks: 13))
            }
            StatTile(title: "Open pull requests", value: prs.count.formatted(), tag: conflicting > 0 ? TagChip(text: "↑ \(conflicting)", tone: .warn) : nil,
                     caption: [conflicting > 0 ? "\(conflicting) conflict" : nil, failing > 0 ? "\(failing) failing" : nil, drafts > 0 ? "\(drafts) draft" : nil].compactMap { $0 }.joined(separator: ", ").nonEmpty ?? "all clear",
                     footer: "Open Pipeline", action: { state.section = .pipeline }) {
                TickGauge(colors: Array(prTicks), maxTick: 5)
            }
        }
    }

    // MARK: waiting on you

    private func waitingPanel(_ questions: [FactoryTask], _ plans: [JobRun], _ items: [InboxItem]) -> some View {
        let total = questions.count + plans.count + items.count
        let rest = ungrouped(items)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Waiting on you").font(.scaled(size: 14))
                Text(verbatim: String(total)).font(.scaled(size: 12.5).monospacedDigit()).foregroundStyle(Theme.faint)
                Spacer(minLength: 0)
            }
            if total == 0 {
                Text("Nothing is waiting for you. Agents carry on by themselves.").font(Theme.Font.body).foregroundStyle(Theme.faint).padding(.vertical, 10)
            }
            VStack(spacing: 0) {
                ForEach(questions) { t in
                    waitRow(agent: t.assignee, icon: state.agent(for: t)?.icon, title: t.title, sub: "An agent asks, " + (state.agent(for: t)?.name ?? "an agent"), action: "Answer", variant: .outline) {
                        state.decideFocus = "task:" + t.id; state.section = .decide
                    }
                }
                ForEach(plans) { r in
                    waitRow(agent: nil, icon: "list.bullet.clipboard", title: r.title.replacingOccurrences(of: "Implement · ", with: ""), sub: "Approve the plan", action: "Read", variant: .outline) { state.selectedJobID = r.id; state.section = .jobs }
                }
                conflictGroup(items)
                ForEach(rest.prefix(5)) { itemRow($0) }
            }
            if rest.count > 5 {
                Button("\(rest.count - 5) more in Review") { state.section = .inbox }.buttonStyle(.plain).font(Theme.Font.caption).foregroundStyle(Theme.accent)
            }
            Spacer(minLength: 0)
            Button("Open Decide") { state.section = .decide }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm))
        }
        .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Theme.line))
    }

    /// One compact row: who, what, and the one thing to do about it. A run already started from here shows how it is going in the button's place.
    private func waitRow(agent: String?, icon: String?, title: String, sub: String, action: String, variant: PrimerButtonStyle.Variant, run: JobRun? = nil, pr: Int? = nil, indent: Bool = false, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            if !indent { AgentAvatar(id: agent, icon: icon, size: 26) }
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.scaled(size: 13, weight: .medium)).lineLimit(2).fixedSize(horizontal: false, vertical: true).opensPR(pr)
                Text(sub).font(.scaled(size: 12)).foregroundStyle(Theme.faint).lineLimit(1)
            }
            Spacer(minLength: 6)
            if let run { HStack(spacing: 8) { runStatus(run, again: perform) }.lineLimit(1).fixedSize() }
            else {
                Button(action, action: perform).buttonStyle(PrimerButtonStyle(variant: variant, size: .sm)).lineLimit(1).fixedSize()
                    .disabled(variant == .agent && !state.scanProvider.ready)
                    .help(variant == .agent ? (state.scanProvider.ready ? "Starts an agent on it. You stay on this page." : "Add an API key in Settings first") : "")
            }
        }
        .padding(.vertical, 8).padding(.leading, indent ? 36 : 0)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
    }

    /// Merge conflicts, when there are several: they are one row with one button, not the same row repeated.
    private func isGroupedConflict(_ i: InboxItem) -> Bool { i.kind == .conflicts && i.pr != nil }
    private func conflictRows(_ items: [InboxItem]) -> [InboxItem] { items.filter(isGroupedConflict) }
    private func ungrouped(_ items: [InboxItem]) -> [InboxItem] { conflictRows(items).count >= 3 ? items.filter { !isGroupedConflict($0) } : items }

    @ViewBuilder private func conflictGroup(_ items: [InboxItem]) -> some View {
        let all = conflictRows(items)
        if all.count >= 3 {
            let free = max(max(state.factory.slots, 1) - RunLedger.running(state.jobRuns).count, 0)
            let todo = all.filter { i in i.pr.map { recentRun(.resolveConflicts, pr: $0.number)?.status != .running && recentRun(.resolveConflicts, pr: $0.number)?.status != .queued } ?? false }
            let k = min(max(free, 1), todo.count, 4)
            HStack(spacing: 10) {
                AgentAvatar(id: "ci-fixer", icon: "wrench.and.screwdriver", size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(all.count) merge conflicts").font(.scaled(size: 13, weight: .medium))
                    Text(todo.isEmpty ? "An agent is on each of them." : "CI Fixer can take \(k) now, one in each free slot").font(.scaled(size: 12)).foregroundStyle(Theme.faint).lineLimit(2)
                }
                Spacer(minLength: 6)
                if !todo.isEmpty {
                    Button("Fix \(k) now") { state.previewStart(.resolveConflicts, prs: todo.prefix(k).compactMap(\.pr)) }
                        .buttonStyle(PrimerButtonStyle(variant: .agent, size: .sm)).fixedSize().disabled(!state.scanProvider.ready)
                        .help(state.scanProvider.ready ? "Shows what the agents will do and cost, then starts them" : "Add an API key in Settings first")
                }
                Button { withAnimation(.snappy(duration: 0.18)) { conflictsOpen.toggle() } } label: {
                    Image(systemName: "chevron.right").font(.scaled(size: 11, weight: .semibold)).rotationEffect(.degrees(conflictsOpen ? 90 : 0)).foregroundStyle(Theme.faint)
                        .frame(width: 24, height: 24).contentShape(Rectangle()).accessibilityLabel(conflictsOpen ? "Hide the conflicts" : "Show the conflicts")
                }.buttonStyle(.plain)
            }
            .padding(.vertical, 8)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
            if conflictsOpen {
                ForEach(all.prefix(6)) { itemRow($0, indent: true) }
                if all.count > 6 {
                    Button("\(all.count - 6) more in Review") { state.section = .inbox }.buttonStyle(.plain).font(Theme.Font.caption).foregroundStyle(Theme.accent)
                        .padding(.leading, 36).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder private func itemRow(_ item: InboxItem, indent: Bool = false) -> some View {
        let tier = item.pr.flatMap { state.prRisks[$0.number]?.tier }
        // What an agent can fix is started from here, and the row then shows how that run is going. You stay on this page.
        let fix: JobKind? = item.pr == nil ? nil : item.kind == .ciFailing ? .fixCI : item.kind == .conflicts ? .resolveConflicts : nil
        let run = fix.flatMap { k in item.pr.flatMap { recentRun(k, pr: $0.number) } }
        waitRow(agent: fix == nil ? nil : "ci-fixer", icon: fix == nil ? "arrow.triangle.pull" : "wrench.and.screwdriver", title: item.title,
                sub: tag(item, tier) + (item.pr.map { " · " + Theme.prNumber($0.number) } ?? ""), action: fix != nil ? "Fix" : "Open", variant: fix != nil ? .agent : .outline,
                run: run, pr: item.pr?.number, indent: indent) {
            if let fix, let pr = item.pr { state.previewStart(fix, prs: [pr]) }
            else if let pr = item.pr { state.openPR(pr.number) } else { state.section = .inbox }
        }
    }

    private func tag(_ item: InboxItem, _ tier: RiskTier?) -> String {
        if item.kind == .ciFailing { return "CI failed" }
        if item.kind == .conflicts { return "Conflicts" }
        if let t = tier, t == .high { return "High risk" }
        return item.kind == .changesRequested ? "Sent back" : "Review"
    }

    /// The latest run of a job on a pull request, if it is under way or finished in the last day. Older ones don't speak for the row any more.
    private func recentRun(_ kind: JobKind, pr: Int) -> JobRun? {
        guard let r = state.latestRun(of: .builtin(kind), pr: pr) else { return nil }
        return r.status == .running || r.status == .queued || Date().timeIntervalSince(r.finishedAt ?? r.startedAt) < 86_400 ? r : nil
    }

    /// How the run started from a row is going, in the place where its button was.
    @ViewBuilder private func runStatus(_ r: JobRun, again: @escaping () -> Void) -> some View {
        switch r.status {
        case .running:
            Button { state.openRun(r.id) } label: {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small).tint(Theme.agent)
                    Text("Working").foregroundStyle(Theme.agent)
                    Text(r.startedAt, style: .timer).monospacedDigit().foregroundStyle(Theme.agent)
                }.font(.scaled(size: 12.5, weight: .medium))
            }.buttonStyle(.plain).help("An agent is on it. Click to watch.")
            Button("Stop") { state.stopRun(r.id) }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .xs))
        case .queued:
            Text("Queued").font(.scaled(size: 12.5, weight: .medium)).foregroundStyle(Theme.dim).help("Starts when an agent slot is free")
            Button("Cancel") { state.cancelQueued(r.id) }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .xs))
        case .done, .awaitingApproval:
            Label("Done", systemImage: "checkmark").font(.scaled(size: 12.5, weight: .medium)).foregroundStyle(Theme.good)
            Button("View result") { state.openRun(r.id) }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm))
        case .failed:
            Label("Failed", systemImage: "xmark").font(.scaled(size: 12.5, weight: .medium)).foregroundStyle(Theme.bad).help(r.failureText)
            Button("Try again", action: again).buttonStyle(PrimerButtonStyle(variant: .agent, size: .sm))
        }
    }

    private func needRow(tag: String, tagColor: Color, title: String, detail: String, action: String, pr: Int? = nil, run: JobRun? = nil, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 7) {
                Circle().fill(tagColor).frame(width: 7, height: 7).accessibilityHidden(true)
                Text(tag).font(.scaled(size: 12.5, weight: .semibold)).foregroundStyle(tagColor).lineLimit(1)
            }.frame(width: 124, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.scaled(size: 13, weight: .semibold)).lineLimit(1).opensPR(pr)
                Text(detail).font(.scaled(size: 12)).foregroundStyle(Theme.dim).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let run { HStack(spacing: 8) { runStatus(run, again: perform) }.lineLimit(1).fixedSize() }
            else {
                Button(action, action: perform).buttonStyle(PrimerButtonStyle(variant: action == "Fix with agent" ? .agent : .outline, size: .sm)).lineLimit(1).fixedSize()
                    .disabled(action == "Fix with agent" && !state.scanProvider.ready)
                    .help(action == "Fix with agent" ? (state.scanProvider.ready ? "Starts an agent on it. You stay on this page." : "Add an API key in Settings first") : "")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
    }

    private func color(_ k: InboxKind) -> Color {
        switch k { case .changesRequested, .ciFailing, .conflicts: Theme.bad; default: Theme.warn }
    }

    // MARK: slots

    private func heading(_ title: String, _ sub: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(.scaled(size: 13, weight: .semibold))
            Text(verbatim: sub).font(.scaled(size: 12.5)).foregroundStyle(Theme.faint)
            Spacer(minLength: 0)
        }
    }

    private func suggestions(_ n: Int) -> [NextJob] {
        guard n > 0 else { return [] }
        // What ran in the last day, or is running or queued, isn't suggested again.
        let cutoff = Date().addingTimeInterval(-86_400)
        let skip = Set(state.jobRuns.filter { $0.startedAt >= cutoff || $0.status == .running || $0.status == .queued }.compactMap { r in r.prNumber.map { NextJobs.key(r.kind, $0) } })
        return NextJobs.suggest(prs: state.pullRequests, unresolved: state.feedbackSummaries.mapValues(\.unresolved), me: state.githubUser, skip: skip, limit: n)
    }

    private func slotsPanel(_ running: [JobRun], slots: Int) -> some View {
        let shown = Array(running.sorted { $0.startedAt < $1.startedAt }.prefix(slots))
        let free = slots - shown.count
        let ideas = suggestions(free)
        let conflicts = state.inboxItems.filter { $0.kind == .conflicts && $0.pr != nil }
        let todo = conflicts.filter { i in i.pr.map { recentRun(.resolveConflicts, pr: $0.number)?.status != .running && recentRun(.resolveConflicts, pr: $0.number)?.status != .queued } ?? false }
        let k = min(free, todo.count)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Agent slots").font(.scaled(size: 14))
                Text(verbatim: "\(shown.count) of \(slots) in use").font(.scaled(size: 12.5)).foregroundStyle(Theme.faint)
                Spacer(minLength: 0)
                if k > 0 {
                    Button("Start all \(k)") { state.previewStart(.resolveConflicts, prs: todo.prefix(k).compactMap(\.pr)) }
                        .buttonStyle(PrimerButtonStyle(variant: .agent, size: .sm)).disabled(!state.scanProvider.ready)
                        .help("Shows what the agents will do and cost, then starts one on each conflict")
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 2), spacing: 8) {
                ForEach(0..<slots, id: \.self) { i in
                    if i < shown.count { busyBay(i + 1, shown[i]) }
                    else { freeBay(i + 1, i - shown.count < ideas.count ? ideas[i - shown.count] : nil, explain: i - shown.count == ideas.count) }
                }
            }
            if !state.queuedRuns.isEmpty {
                Text("\(state.queuedRuns.count) waiting for a slot").font(.scaled(size: 12.5)).foregroundStyle(Theme.faint)
            }
        }
        .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Theme.line))
    }

    private func busyBay(_ n: Int, _ r: JobRun) -> some View {
        let step = state.events(of: r).last(where: { $0.kind != .toolResult })
        let pr = state.prSummary(for: r)
        return Button { state.selectedJobID = r.id; state.section = .jobs } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Slot \(n)").font(Theme.Font.mono).foregroundStyle(Theme.faint)
                    Spacer()
                    Text(r.startedAt, style: .timer).font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.agent)
                }
                Text(verbatim: r.custom?.templateID == AppState.chatTemplateID ? "Chat" : r.label).font(.scaled(size: 13.5, weight: .semibold)).lineLimit(1)
                Text(verbatim: pr.map { "\(Theme.prNumber($0.number)) \($0.title)" } ?? r.task ?? state.repoDisplayName).font(.scaled(size: 12.5)).foregroundStyle(Theme.dim).lineLimit(1).opensPR(pr?.number)
                Text(verbatim: step.map { "\($0.title) \($0.text)".split(separator: "\n").first.map(String.init) ?? $0.title } ?? "Starting…")
                    .font(Theme.Font.mono).foregroundStyle(Theme.agent).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 2)
                HStack(spacing: 8) {
                    ModelLabel(model: r.agent?.model ?? r.model ?? state.defaultAgent.model, size: 13).foregroundStyle(Theme.dim)
                    Spacer(minLength: 4)
                    Button("Stop") { state.stopRun(r.id) }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .xs))
                }
            }
            .padding(10).frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
            .overlay(alignment: .top) { UnevenRoundedRectangle(topLeadingRadius: Theme.Radius.card, topTrailingRadius: Theme.Radius.card).fill(Theme.agent).frame(height: 2) }
            .contentShape(Rectangle())
        }.buttonStyle(.plain).help("Open this run")
    }

    /// `explain` is set on the first slot with no suggestion, so the reason is said once and not in every empty slot.
    private func freeBay(_ n: Int, _ idea: NextJob?, explain: Bool) -> some View {
        let ready = state.scanProvider.ready
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Slot \(n)").font(Theme.Font.mono).foregroundStyle(Theme.faint)
                Spacer()
                Text("free").font(Theme.Font.mono).foregroundStyle(Theme.faint)
            }
            if let idea {
                Text(verbatim: idea.title.replacingOccurrences(of: "#\(idea.pr)", with: Theme.prNumber(idea.pr))).font(.scaled(size: 13.5, weight: .medium)).foregroundStyle(Theme.dim).lineLimit(1)
                Text(verbatim: state.pullRequest(idea.pr)?.title ?? "").font(.scaled(size: 12.5)).foregroundStyle(Theme.faint).lineLimit(1).opensPR(idea.pr)
                Text(verbatim: idea.why).font(.scaled(size: 12.5)).foregroundStyle(Theme.dim).lineLimit(1)
                Spacer(minLength: 2)
                HStack {
                    Spacer()
                    Button("Start") { if let pr = state.pullRequest(idea.pr) { state.runJob(idea.kind, pr: pr) } }
                        .buttonStyle(PrimerButtonStyle(variant: .outline, size: .xs)).disabled(!ready)
                        .help(ready ? "Start \(idea.kind.title) in this slot" : "Add an API key in Settings first")
                }
            } else {
                if explain {
                    Text("Nothing to suggest").font(.scaled(size: 13.5, weight: .medium)).foregroundStyle(Theme.faint)
                    Text("Your pull requests have no red checks, open comments or reviews waiting.").font(.scaled(size: 12.5)).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 2)
            }
        }
        .padding(10).frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
        .background(DotField().clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card)))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Theme.lineStrong, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
    }

    // MARK: the last 24 hours

    /// Every kind of job is the same gray. The kind is in the row's help and in the lists below; colour is kept for what is live (orange),
    /// what failed (red) and what was posted (a white dot). Nine hues told a person nothing they could not read.
    static func kindColor(_ kind: JobKind, custom: String? = nil) -> Color { Theme.bar }

    private func logSection(slots: Int) -> some View {
        let now = Date()
        let spans = ShiftLog.spans(state.jobRuns, now: now)
        let lanes = ShiftLog.lanes(spans, count: slots)
        let posted = spans.filter(\.posted).count, failed = spans.filter(\.failed).count
        let sub = spans.isEmpty ? "No runs" : "\(spans.count) run\(spans.count == 1 ? "" : "s")" + (posted > 0 ? ", \(posted) posted" : "") + (failed > 0 ? ", \(failed) failed" : "")
        let fmt = Date.FormatStyle().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
        return VStack(alignment: .leading, spacing: 10) {
            heading("Last 24 hours", sub)
            VStack(alignment: .leading, spacing: 8) {
                VStack(spacing: 6) {
                    ForEach(Array(lanes.enumerated()), id: \.offset) { i, lane in
                        HStack(spacing: 8) {
                            Text("\(i + 1)").font(.scaled(size: 11, design: .monospaced)).foregroundStyle(Theme.faint).frame(width: 12, alignment: .trailing)
                            GeometryReader { g in
                                ZStack(alignment: .topLeading) {
                                    RoundedRectangle(cornerRadius: 4).fill(Theme.background)
                                    ForEach(lane) { s in
                                        let p = ShiftLog.place(s, now: now)
                                        let w = max(CGFloat(p.width) * g.size.width, 4), x = min(CGFloat(p.x) * g.size.width, g.size.width - w)
                                        bar(s).frame(width: w, height: 14).offset(x: x, y: 3)
                                            .onTapGesture { state.selectedJobID = s.id; state.section = .jobs }
                                            .help("\(s.title), \(ReplayClock.format(s.end.timeIntervalSince(s.start)))" + (s.live ? ", running now" : ", \(Ago.short(s.end, now: now)) ago") + (s.posted ? ", posted" : "") + (s.failed ? ", failed" : ""))
                                    }
                                }
                            }.frame(height: 20)
                        }
                    }
                }
                .overlay(alignment: .trailing) { Rectangle().fill(Theme.agent).frame(width: 1).padding(.vertical, -4) }
                HStack {
                    ForEach(0..<7, id: \.self) { i in
                        Text(verbatim: i == 6 ? "now" : now.addingTimeInterval(Double(i - 6) * 4 * 3600).formatted(fmt))
                        if i < 6 { Spacer(minLength: 0) }
                    }
                }.font(.scaled(size: 11, design: .monospaced)).foregroundStyle(Theme.faint).padding(.leading, 20)
                FlowLayout(spacing: 14) {
                    key("Run") { RoundedRectangle(cornerRadius: 2).fill(Theme.bar) }
                    key("Running now") { RoundedRectangle(cornerRadius: 2).fill(Theme.agent) }
                    key("Failed") { RoundedRectangle(cornerRadius: 2).fill(Theme.bad.opacity(0.35)).overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Theme.bad)) }
                    key("Posted to GitHub") { Circle().fill(Theme.text).frame(width: 6, height: 6).accessibilityHidden(true) }
                }.padding(.top, 2)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
        }
    }

    private func bar(_ s: RunSpan) -> some View {
        let c = s.live ? Theme.agent : Self.kindColor(s.kind, custom: s.custom)
        return RoundedRectangle(cornerRadius: 3)
            .fill(s.failed ? Theme.bad.opacity(0.35) : c.opacity(s.live ? 1 : 0.9))
            .overlay { if s.failed { RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.bad) } }
            .overlay(alignment: .topTrailing) { if s.posted { Circle().fill(Theme.text).frame(width: 6, height: 6).accessibilityLabel("Posted to GitHub").overlay(Circle().strokeBorder(Theme.inset, lineWidth: 1.5).padding(-1.5)).offset(x: 3, y: -5) } }
            .contentShape(Rectangle())
    }

    private func key<M: View>(_ name: String, @ViewBuilder mark: () -> M) -> some View {
        HStack(spacing: 6) { mark().frame(width: 10, height: 10); Text(name).font(.scaled(size: 12)).foregroundStyle(Theme.dim) }
    }

    // MARK: finished today, budget

    /// What a finished run came to, in a line.
    private func outcome(_ r: JobRun) -> String {
        if r.status == .failed { return r.failureText }
        if let risk = r.prNumber.flatMap({ state.prRisks[$0] }), r.kind == .riskScan { return "\(risk.tier.title) risk." }
        if let rev = r.review { let n = rev.findings.count; return n == 0 ? "No findings." : n == 1 ? "1 finding." : "\(n) findings." }
        if r.writes, let info = state.worktreeInfo[r.id] { let n = info.commits.count; return n == 0 ? "No commits." : (n == 1 ? "1 commit" : "\(n) commits") + " on its own branch." + (info.pushed ? "" : " Not pushed yet.") }
        if let pr = state.prSummary(for: r) { return pr.title }
        return r.task ?? ""
    }

    private func finishedSection(_ since: Date) -> some View {
        let done = state.jobRuns.filter { ($0.finishedAt ?? .distantPast) >= since && $0.status != .running && $0.status != .queued }.sorted { ($0.finishedAt ?? .distantPast) > ($1.finishedAt ?? .distantPast) }
        let fmt = Date.FormatStyle().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("Finished today").font(.scaled(size: 13, weight: .semibold))
                if !done.isEmpty { Text("\(done.count)").font(.scaled(size: 12.5)).foregroundStyle(Theme.faint) }
                Spacer()
                Button("All runs") { state.section = .jobs }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .xs))
            }
            if done.isEmpty {
                Text("Nothing has finished today. Start a job from a free slot above, or with Run a job.").font(.scaled(size: 12.5)).foregroundStyle(Theme.faint).padding(.vertical, 10)
            }
            ForEach(done.prefix(8)) { r in
                Button { state.selectedJobID = r.id; state.section = .jobs } label: {
                    HStack(spacing: 12) {
                        Text(verbatim: (r.finishedAt ?? r.startedAt).formatted(fmt)).font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.faint).frame(width: 44, alignment: .leading)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: r.title).font(.scaled(size: 13, weight: .medium)).lineLimit(1)
                            if !outcome(r).isEmpty { Text(verbatim: outcome(r)).font(.scaled(size: 12.5)).foregroundStyle(r.status == .failed ? Theme.bad : Theme.dim).lineLimit(1).opensPR(outcome(r) == state.prSummary(for: r)?.title ? r.prNumber : nil) }
                        }
                        Spacer(minLength: 8)
                        if r.status == .failed { Chip(text: "Failed", tone: .bad) }
                        else if r.status == .awaitingApproval { Chip(text: "Needs you", tone: .warn) }
                        else if let p = r.posts.last { PostChip(post: p, pr: r.prNumber) }
                        Text(verbatim: r.costUSD.map { String(format: "$%.2f", $0) } ?? "–").font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.dim).frame(width: 46, alignment: .trailing)
                    }
                    .padding(.vertical, 7).contentShape(Rectangle())
                    .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
                }.buttonStyle(.plain)
            }
            if done.count > 8 { Text("and \(done.count - 8) more").font(.scaled(size: 12)).foregroundStyle(Theme.faint).padding(.top, 4) }
        }
    }

    private func budgetSection(_ since: Date) -> some View {
        let by = RunLedger.spendByKind(state.jobRuns, since: since)
        let cap = max(state.factory.dailyUSD, 0.01)
        let days = (0..<14).map { i -> Double in
            let d0 = Calendar.current.date(byAdding: .day, value: -(13 - i), to: since) ?? since, d1 = d0.addingTimeInterval(86_400)
            return state.jobRuns.filter { $0.startedAt >= d0 && $0.startedAt < d1 }.reduce(0) { $0 + ($1.costUSD ?? 0) }
        }
        let top = max(days.max() ?? 0, 0.01)
        let week = since.addingTimeInterval(-6 * 86_400)
        let posted = Self.percent(state.jobRuns, since: week), failed = Self.failed(state.jobRuns, since: week)
        return VStack(alignment: .leading, spacing: 10) {
            heading("Budget", "today")
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: Self.money(state.spentToday)).font(.scaled(size: 22, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(state.spentToday >= cap ? Theme.bad : Theme.text)
                Text(verbatim: "of \(Self.money(cap))").font(.scaled(size: 13)).foregroundStyle(Theme.dim)
            }
            GeometryReader { g in
                HStack(spacing: 0) {
                    // One fill: how much of today's budget is gone. The split by kind is the list below.
                    Rectangle().fill(state.spentToday >= cap ? Theme.bad : Theme.text.opacity(0.85)).frame(width: min(state.spentToday / cap, 1) * g.size.width)
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 8).background(Theme.inset).clipShape(Capsule())
            VStack(spacing: 5) {
                ForEach(by, id: \.kind) { row in spendRow(row.kind.title, row.cost, Self.kindColor(row.kind)) }
                if state.chatCostToday > 0 { spendRow("Follow-up chat", state.chatCostToday, Theme.faint) }
                if by.isEmpty && state.chatCostToday == 0 { Text("Nothing spent yet today.").font(.scaled(size: 12.5)).foregroundStyle(Theme.faint).frame(maxWidth: .infinity, alignment: .leading) }
            }
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(Array(days.enumerated()), id: \.offset) { i, d in
                    UnevenRoundedRectangle(topLeadingRadius: 2, topTrailingRadius: 2).fill(i == days.count - 1 ? Theme.foreground : Theme.lineStrong)
                        .frame(height: max(CGFloat(d / top) * 44, 2)).help(Self.money(d))
                }
            }.frame(height: 44, alignment: .bottom).padding(.top, 6)
            HStack {
                Text("14 days"); Spacer(); Text(verbatim: "most: \(Self.money(days.max() ?? 0))")
            }.font(.scaled(size: 12)).foregroundStyle(Theme.faint)
            if posted != "–" {
                Text("In the last 7 days, \(posted) of results were posted to GitHub and \(failed == "0%" ? "none" : failed) failed.")
                    .font(.scaled(size: 12.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
            }
        }
    }

    private func spendRow(_ name: String, _ cost: Double, _ color: Color) -> some View {
        HStack(spacing: 7) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            Text(name).font(.scaled(size: 12.5)).foregroundStyle(Theme.dim)
            Spacer()
            Text(verbatim: Self.money(cost)).font(Theme.Font.mono.monospacedDigit())
        }
    }
}
