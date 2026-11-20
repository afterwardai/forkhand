import SwiftUI
import BetterGitCore

/// The home page: what needs a person, what the agents are doing now, and what the factory has cost today.
struct MissionControlView: View {
    @Environment(AppState.self) private var state
    @State private var width: CGFloat = 0

    var body: some View {
        let since = RunLedger.startOfDay()
        let today = RunLedger.totals(state.jobRuns, since: since)
        let running = RunLedger.running(state.jobRuns)
        let queued = state.queuedRuns
        let plans = state.jobRuns.filter { $0.status == .awaitingApproval }
        let needs = NeedsYou.rank(state.inboxItems, risk: state.prRisks.mapValues(\.tier))
        let questions = state.heldTasks.filter { $0.hold == .needsInput }
        let total = needs.count + plans.count + questions.count
        PageScroll {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("Mission Control").font(.scaled(size: 20, weight: .semibold))
                    Text("\(state.repoDisplayName) · \(running.count) running, \(total) need you").font(.scaled(size: 13)).foregroundStyle(Theme.dim)
                    Spacer()
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 168), spacing: 12)], spacing: 12) {
                    KPITile(label: "Needs you", value: "\(total)", note: total == 0 ? "All clear" : "waiting on a person", tone: total == 0 ? Theme.good : Theme.warn, icon: "hand.raised")
                    KPITile(label: "Running", value: "\(running.count) of \(state.factory.slots)", note: "agent slots", tone: running.isEmpty ? Theme.text : Theme.agent, icon: "bolt") {
                        ThinBar(value: Double(running.count) / Double(max(state.factory.slots, 1)), tone: Theme.agent)
                    }
                    KPITile(label: "Queued", value: "\(queued.count)", note: queued.isEmpty ? "No wait" : "waiting for a slot", icon: "clock")
                    KPITile(label: "Spend today", value: Self.money(today.cost + state.chatCostToday), note: "of \(Self.money(state.factory.dailyUSD)) a day", tone: state.spentToday >= state.factory.dailyUSD ? Theme.bad : Theme.text, icon: "dollarsign.circle") {
                        ThinBar(value: state.spentToday / max(state.factory.dailyUSD, 0.01), tone: state.spentToday >= state.factory.dailyUSD * 0.8 ? Theme.warn : Theme.accent)
                    }
                    KPITile(label: "Posted", value: Self.percent(state.jobRuns, since: since.addingTimeInterval(-6 * 86_400)), note: "of runs, 7 days", icon: "paperplane")
                    KPITile(label: "Failed", value: Self.failed(state.jobRuns, since: since.addingTimeInterval(-6 * 86_400)), note: "of runs, 7 days", icon: "exclamationmark.triangle")
                }
                Adaptive(width: width, breakpoint: 900, side: 340) {
                    VStack(spacing: 16) { needsBox(plans, needs); runningBox(running) }
                } second: {
                    VStack(spacing: 16) { queueBox(queued, running.count); activityBox(); spendBox(since) }
                }
            }
            .padding(24).frame(maxWidth: 1180, alignment: .leading).frame(maxWidth: .infinity, alignment: .top)
            .measuredWidth($width)
        }
        .onAppear { state.loadJobs() }
        .task(id: state.repo?.url.path ?? "") { if !Snapshot.active { await state.loadInbox() } }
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

    // MARK: needs you

    private func needsBox(_ plans: [JobRun], _ items: [InboxItem]) -> some View {
        Box(title: "Needs you", icon: "hand.raised", count: plans.count + items.count + state.heldTasks.filter { $0.hold == .needsInput }.count, trailing: AnyView(Button("Open Review") { state.section = .inbox }.buttonStyle(.plain).font(.scaled(size: 12)).foregroundStyle(Theme.accent))) {
            if plans.isEmpty && items.isEmpty && state.heldTasks.allSatisfy({ $0.hold != .needsInput }) {
                empty("Nothing is waiting on you.")
            } else {
                VStack(spacing: 0) {
                    ForEach(state.heldTasks.filter { $0.hold == .needsInput }) { t in
                        needRow(tag: "Question", tagColor: Theme.warn, title: t.title, detail: t.question ?? "An agent stopped to ask you.", action: "Answer") {
                            UserDefaults.standard.set("tasks", forKey: "pipelineMode"); state.section = .pipeline; state.openTaskID = t.id
                        }
                    }
                    ForEach(plans) { r in
                        needRow(tag: "Plan", tagColor: Theme.warn, title: "Approve the plan: \(r.title.replacingOccurrences(of: "Implement · ", with: ""))",
                                detail: "Nothing is written until you approve.", action: "Review plan") { state.selectedJobID = r.id; state.section = .jobs }
                    }
                    ForEach(items.prefix(6)) { item in
                        let tier = item.pr.flatMap { state.prRisks[$0.number]?.tier }
                        let gates = item.pr.map { state.gateHits($0.number) } ?? []
                        needRow(tag: tag(item, tier), tagColor: color(item.kind), title: item.title,
                                detail: gates.first.map { "\($0.name): \($0.note). " + item.detail } ?? item.detail,
                                action: item.kind == .ciFailing && item.pr != nil ? "Fix with agent" : "Open") {
                            if item.kind == .ciFailing, let pr = item.pr { state.runJob(.fixCI, pr: pr); state.section = .jobs } else if let pr = item.pr { state.openPR(pr.number) } else { state.section = .inbox }
                        }
                    }
                }
            }
        }
    }

    private func tag(_ item: InboxItem, _ tier: RiskTier?) -> String {
        if item.kind == .ciFailing { return "CI failed" }
        if item.kind == .conflicts { return "Conflicts" }
        if let t = tier, t == .high { return "High risk" }
        return item.kind == .changesRequested ? "Sent back" : "Review"
    }

    private func needRow(tag: String, tagColor: Color, title: String, detail: String, action: String, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Chip(text: tag, tone: tagColor == Theme.bad ? .bad : .warn).frame(minWidth: 84, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.scaled(size: 13)).lineLimit(1)
                Text(detail).font(.scaled(size: 12)).foregroundStyle(Theme.dim).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button(action, action: perform).buttonStyle(PrimerButtonStyle(variant: action == "Fix with agent" ? .agent : action == "Review plan" ? .default : .outline, size: .sm)).lineLimit(1).fixedSize()
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
    }

    private func color(_ k: InboxKind) -> Color {
        switch k { case .changesRequested, .ciFailing, .conflicts: Theme.bad; default: Theme.warn }
    }

    // MARK: running, queue, activity, spend

    private func runningBox(_ runs: [JobRun]) -> some View {
        Box(title: "Running", icon: "bolt", count: runs.count, trailing: AnyView(Text("\(runs.count) of \(state.factory.slots) slots").font(.scaled(size: 12)).foregroundStyle(Theme.faint))) {
            if runs.isEmpty {
                empty("No agents running. Start a job from Runs, or run Fix CI from a card above.")
            } else {
                VStack(spacing: 0) {
                    ForEach(runs) { r in
                        Button { state.selectedJobID = r.id; state.section = .jobs } label: {
                            HStack(spacing: 10) {
                                ProgressView().controlSize(.small).tint(Theme.agent)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(r.title).font(.scaled(size: 13)).lineLimit(1)
                                    Text(r.events.last(where: { $0.kind != .toolResult })?.text ?? "Starting…").font(.scaled(size: 12, design: r.events.isEmpty ? .default : .monospaced)).foregroundStyle(Theme.dim).lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                VStack(alignment: .trailing, spacing: 1) {
                                    Text(r.startedAt, style: .timer).font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.agent)
                                    Text("\(r.events.filter { $0.kind == .tool }.count) tool call\(r.events.filter { $0.kind == .tool }.count == 1 ? "" : "s")").font(.scaled(size: 11.5)).foregroundStyle(Theme.faint)
                                }
                            }
                            .padding(.horizontal, 16).padding(.vertical, 9).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
                    }
                }
            }
        }
    }

    private func queueBox(_ queued: [JobRun], _ inUse: Int) -> some View {
        Box(title: "Queue", icon: "clock", count: queued.count, trailing: AnyView(Text("slots \(inUse) / \(state.factory.slots)").font(.scaled(size: 12).monospacedDigit()).foregroundStyle(Theme.faint))) {
            if queued.isEmpty { empty("Nothing is waiting for a slot.") } else {
                VStack(spacing: 0) {
                    ForEach(Array(queued.prefix(6).enumerated()), id: \.element.id) { i, r in
                        HStack(spacing: 8) {
                            Text("\(i + 1)").font(.scaled(size: 12).monospacedDigit()).foregroundStyle(Theme.faint).frame(width: 16)
                            Text(r.title).font(.scaled(size: 12.5)).lineLimit(1)
                            Spacer(minLength: 6)
                            Button("Cancel") { state.cancelQueued(r.id) }.buttonStyle(.plain).font(.scaled(size: 12)).foregroundStyle(Theme.dim)
                        }.padding(.horizontal, 16).padding(.vertical, 7)
                    }
                    if queued.count > 6 { Text("\(queued.count - 6) more…").font(.scaled(size: 12)).foregroundStyle(Theme.faint).padding(.horizontal, 16).padding(.bottom, 8) }
                }
            }
        }
    }

    /// The last 24 hours, from the run ledger: what finished, failed or was posted.
    private func activityBox() -> some View {
        let cutoff = Date().addingTimeInterval(-86_400)
        var rows: [(Date, String, Color)] = []
        for r in state.jobRuns where r.kind != .riskScan {
            if let f = r.finishedAt, f >= cutoff {
                rows.append((f, r.status == .failed ? "\(r.title) failed" : "\(r.title) finished", r.status == .failed ? Theme.bad : Theme.good))
            }
            for p in r.posts where p.at >= cutoff { rows.append((p.at, "Posted \(p.kind) from \(r.title)", Theme.accent)) }
        }
        rows.sort { $0.0 > $1.0 }
        return Box(title: "Last 24 hours", icon: "clock.arrow.circlepath") {
            if rows.isEmpty { empty("No finished runs in the last day.") } else {
                VStack(spacing: 0) {
                    ForEach(Array(rows.prefix(6).enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 8) {
                            Circle().fill(row.2).frame(width: 6, height: 6)
                            Text(row.1).font(.scaled(size: 12.5)).lineLimit(1)
                            Spacer(minLength: 6)
                            Text(Ago.short(row.0)).font(Theme.Font.mono).foregroundStyle(Theme.faint)
                        }.padding(.horizontal, 16).padding(.vertical, 6)
                    }
                }.padding(.vertical, 4)
            }
        }
    }

    private func spendBox(_ since: Date) -> some View {
        let days = (0..<14).map { i -> Double in
            let d0 = Calendar.current.date(byAdding: .day, value: -(13 - i), to: since) ?? since, d1 = d0.addingTimeInterval(86_400)
            return state.jobRuns.filter { $0.startedAt >= d0 && $0.startedAt < d1 }.reduce(0) { $0 + ($1.costUSD ?? 0) }
        }
        return Box(title: "Spend", icon: "dollarsign.circle", trailing: AnyView(Text("14 days").font(Theme.Font.caption).foregroundStyle(Theme.faint))) {
            VStack(alignment: .leading, spacing: 12) {
                DotMatrix(values: days, tone: Theme.accent, rows: 8).frame(height: 64)
                let by = RunLedger.spendByKind(state.jobRuns, since: since)
                if by.isEmpty { Text("Nothing spent yet today.").font(Theme.Font.caption).foregroundStyle(Theme.faint) } else {
                    let top = by.first?.cost ?? 1
                    VStack(spacing: 9) {
                        ForEach(by, id: \.kind) { row in
                            HStack(spacing: 10) {
                                Text(row.kind.title).font(Theme.Font.caption).foregroundStyle(Theme.dim).frame(width: 100, alignment: .leading)
                                ThinBar(value: row.cost / top)
                                Text(Self.money(row.cost)).font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.dim).frame(width: 48, alignment: .trailing)
                            }
                        }
                    }
                }
            }.padding(16)
        }
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(.scaled(size: 12.5)).foregroundStyle(Theme.faint).frame(maxWidth: .infinity, alignment: .leading).padding(16)
    }
}
