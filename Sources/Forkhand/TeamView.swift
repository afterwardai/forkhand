import SwiftUI
import ForkhandCore

/// The Agents page: who is on the team, every run they made, the jobs there are to start, and the templates agents are made from.
struct AgentsPage: View {
    @Environment(AppState.self) private var state
    enum Tab: String { case team, runs, jobs, templates, listeners, access }

    var body: some View {
        // Runs is the `.jobs` section, so everything that opens a run lands on this tab.
        let tab = Binding<Tab>(get: { state.section == .jobs ? .runs : (Tab(rawValue: state.agentsTab) ?? .team) },
                               set: { if $0 == .runs { state.section = .jobs } else { state.agentsTab = $0.rawValue; state.section = .agents } })
        let running = RunLedger.running(state.jobRuns).count
        VStack(spacing: 0) {
            UnderlineTabs(items: [(value: Tab.team, title: "Team", count: state.teamAgents.count), (value: Tab.runs, title: "Runs", count: running > 0 ? running : nil),
                                  (value: Tab.jobs, title: "Jobs", count: nil), (value: Tab.templates, title: "Templates", count: nil),
                                  (value: Tab.listeners, title: "Listeners", count: state.listeners.filter(\.enabled).isEmpty ? nil : state.listeners.filter(\.enabled).count),
                                  (value: Tab.access, title: "Access", count: nil)], selection: tab)
                .padding(.horizontal, 12).padding(.top, 6)
            switch tab.wrappedValue {
            case .team: TeamView()
            case .runs: JobsView(mode: .runs)
            case .jobs: JobsView(mode: .catalog)
            case .templates: TemplatesView()
            case .listeners: ListenersView()
            case .access: AccessView()
            }
        }
        .background(Theme.background)
        .sheet(item: Binding(get: { state.task(state.openTaskID) }, set: { state.openTaskID = $0?.id })) { t in TaskSheet(taskID: t.id) }
        .task { if !Snapshot.active { state.loadJobs() } }
    }
}

/// The starting points for an agent: the app's and the ones you saved. Using one opens the new-agent form filled in.
struct TemplatesView: View {
    @Environment(AppState.self) private var state
    @State private var confirmPack: SkillPack?

    var body: some View {
        PageScroll {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Agent templates").font(Theme.Font.title)
                    Text("A template is a role ready to hire: its brief, what it may touch, and the jobs, skills and standing work that go with it. Save any agent as one from its profile.")
                        .font(Theme.Font.body).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
                }
                HStack(alignment: .top, spacing: 12) {
                    teamCard(TeamTemplates.marketingTeam, icon: "megaphone",
                             blurb: "Positioning, conversion copy, search and AI visibility, and lifecycle email. Built on Corey Haines's marketing skills.", pack: .marketing)
                    teamCard(TeamTemplates.securityTeam, icon: "shield.lefthalf.filled",
                             blurb: "Scan, investigate, re-check, then fix, in the stages Vercel's deepsec uses. Only the last stage may change code.", pack: nil)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 12, alignment: .top)], alignment: .leading, spacing: 12) {
                    ForEach(state.agentTemplates) { card($0) }
                }
                Text("\(state.agentSkills.count) skills found on this Mac in ~/.claude/skills and this repository's .claude/skills. A template only gives an agent the skills you have.")
                    .font(Theme.Font.caption).foregroundStyle(Theme.faint)
            }.padding(20).frame(maxWidth: 1100, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func teamCard(_ team: String, icon: String, blurb: String, pack: SkillPack?) -> some View {
        let members = state.templates(inTeam: team)
        let hired = state.hired(inTeam: team).count
        let cover = state.skillCoverage(inTeam: team)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                AgentGlyph(icon: icon, status: nil)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(team) team").font(Theme.Font.headline)
                    Text("\(members.count) agents" + (hired > 0 ? ", \(hired) on your team" : "")).font(Theme.Font.caption).foregroundStyle(Theme.faint)
                }
            }
            Text(blurb).font(Theme.Font.body).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
            Text(members.map(\.name).joined(separator: " · ")).font(Theme.Font.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            if cover.total > 0 {
                Text("\(cover.have) of \(cover.total) of their skills are on this Mac").font(Theme.Font.caption).foregroundStyle(cover.have == cover.total ? Theme.success : Theme.faint)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Button { state.hireTeam(team) } label: { Text(hired >= members.count ? "On your team" : hired > 0 ? "Hire the rest" : "Hire the team") }
                    .buttonStyle(PrimerButtonStyle(variant: .default, size: .sm)).disabled(hired >= members.count)
                if let pack {
                    Button { confirmPack = pack } label: { Text(state.skillPackBusy == pack.id ? "Downloading…" : "Add the skills") }
                        .buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm)).disabled(state.skillPackBusy != nil)
                }
            }
        }
        .padding(14).frame(maxWidth: .infinity, minHeight: 190, alignment: .topLeading).background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
        .confirmationDialog("Add \(pack?.name ?? "skills") to this Mac?", isPresented: Binding(get: { confirmPack != nil && confirmPack?.id == pack?.id }, set: { if !$0 { confirmPack = nil } }), titleVisibility: .visible) {
            if let p = pack { Button("Download and add") { Task { await state.installSkillPack(p) } } }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let p = pack { Text("This downloads \(p.repo.replacingOccurrences(of: "https://github.com/", with: "").replacingOccurrences(of: ".git", with: "")) from GitHub (\(p.license) licence) and copies its skills you do not have into ~/.claude/skills. Only each skill's instructions and notes are copied: no scripts. Skills you already have are not touched.") }
        }
    }

    private func card(_ t: AgentTemplate) -> some View {
        let jobs = t.jobs.compactMap { id in state.allJobChoices.first { $0.id == id }?.title }
        let have = t.skills.filter { n in state.agentSkills.contains { $0.name == n } }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                AgentGlyph(icon: t.icon, status: nil)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(verbatim: t.name).font(Theme.Font.headline).lineLimit(1)
                        if t.isMine { Text("yours").font(.scaled(size: 11)).foregroundStyle(Theme.mutedForeground).padding(.horizontal, 5).overlay(Capsule().strokeBorder(Theme.line)) }
                    }
                    Text(verbatim: t.summary).font(Theme.Font.body).foregroundStyle(Theme.mutedForeground).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 5) {
                fact("May", t.canEdit ? "Edit and commit" : "Read only")
                fact("Jobs", jobs.isEmpty ? "Steps of a goal only" : jobs.joined(separator: ", "))
                fact("Skills", t.skills.isEmpty ? "None" : have.isEmpty ? "\(t.skills.count) named, none on this Mac" : have.joined(separator: ", "))
                if !t.standing.isEmpty { fact("Picks up", t.standing.compactMap { StandingWork(rawValue: $0)?.short }.joined(separator: ", ")) }
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Button("Create agent") { state.teamDraft = AgentDraft(from: t.agent(knownSkills: state.agentSkills), new: true, copy: true, keepName: true); state.agentsTab = "team"; state.section = .agents }
                    .buttonStyle(PrimerButtonStyle(size: .sm))
                if t.isMine { Button("Delete") { state.deleteTemplate(t.id) }.buttonStyle(PrimerButtonStyle(variant: .ghost, size: .sm)).foregroundStyle(Theme.danger) }
            }
        }
        .padding(14).frame(maxWidth: .infinity, minHeight: 190, alignment: .topLeading).background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
    }
    private func fact(_ k: String, _ v: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(k).foregroundStyle(Theme.mutedForeground).frame(width: 56, alignment: .leading)
            Text(verbatim: v).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }.font(Theme.Font.caption)
    }
}

extension StandingWork {
    var short: String { switch self { case .reviewRequested: "reviews waiting on you"; case .ciFailing: "red checks"; case .conflicts: "merge conflicts"; case .changesRequested: "review feedback" } }
}

extension AgentDesk.Status {
    var word: String { switch self { case .working: "Working"; case .needsYou: "Waiting for you"; case .free: "Free"; case .paused: "Paused" } }
    var color: Color { switch self { case .working: Theme.agent; case .needsYou: Theme.warning; case .free: Theme.success; case .paused: Theme.faint } }
}

/// The agent's mark with a dot that says what it is doing.
struct AgentGlyph: View {
    let icon: String
    let status: AgentDesk.Status?
    var size: CGFloat = 30
    /// The agent this is, when it is one: its own colour tints the mark, so the same agent looks the same in every list.
    var identity: String? = nil
    var body: some View {
        let tint = identity.map { Theme.identity($0) }
        Image(systemName: icon).font(.scaled(size: size * 0.45)).foregroundStyle(tint ?? Theme.foreground).accessibilityHidden(true)
            .frame(width: size, height: size).background(tint.map { $0.opacity(0.16) } ?? Theme.secondary, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(tint.map { $0.opacity(0.28) } ?? Color.clear))
            .overlay(alignment: .bottomTrailing) {
                if let status { Circle().fill(status.color).frame(width: 9, height: 9).overlay(Circle().strokeBorder(Theme.background, lineWidth: 2)).offset(x: 3, y: 3).accessibilityLabel(status.word) }
            }
    }
}

/// A staffing board. Each agent is a row whose cells are now, next and today, so who is doing what reads across; the one you pick opens beside it.
struct TeamView: View {
    @Environment(AppState.self) private var state
    @State private var selected: String? = Snapshot.active ? "engineer" : nil
    private var editing: AgentDraft? { state.teamDraft }
    private func setEditing(_ d: AgentDraft?) { state.teamDraft = d }

    var body: some View {
        let team = state.teamAgents
        let desks = Dictionary(uniqueKeysWithValues: team.map { ($0.id, state.desk($0.id)) })
        let chosen = team.first { $0.id == selected } ?? team.first
        GeometryReader { geo in
            let wide = geo.size.width >= 980
            VStack(spacing: 0) {
                header(team, desks)
                Rectangle().fill(Theme.line).frame(height: 1)
                HStack(spacing: 0) {
                    if wide || (editing == nil && selected == nil) {
                        board(team, desks, chosen: wide ? chosen?.id : nil, showNext: geo.size.width - (wide ? 400 : 0) >= 720).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    }
                    if wide { Rectangle().fill(Theme.line).frame(width: 1) }
                    if wide || editing != nil || selected != nil {
                        Group {
                            if let draft = editing { AgentForm(draft: draft, team: team) { setEditing(nil) } saved: { selected = $0; setEditing(nil) }.id(draft.id) }
                            else if let a = chosen { AgentPanel(agent: a, desk: desks[a.id] ?? .init(), back: wide ? nil : { selected = nil }, edit: { setEditing($0) }).id(a.id) }
                        }
                        .frame(width: wide ? 400 : nil).frame(maxWidth: wide ? nil : .infinity, maxHeight: .infinity, alignment: .top).background(Theme.card)
                    }
                }
            }
        }
        .background(Theme.background)
    }

    private func header(_ team: [FactoryAgent], _ desks: [String: AgentDesk.Summary]) -> some View {
        let n = { (s: AgentDesk.Status) in desks.values.filter { $0.status == s }.count }
        let cost = desks.values.reduce(0) { $0 + $1.costToday }
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                Text("Agents").font(.scaled(size: 22)).tracking(-0.5)
                if n(.working) > 0 { Chip(text: "\(n(.working)) working", tone: .agent, dot: true) }
                if n(.needsYou) > 0 { Chip(text: "\(n(.needsYou)) needs you", tone: .warn, dot: true) }
                if cost > 0 { TagChip(text: MissionControlView.money(cost) + " today") }
            }
            Spacer(minLength: 8)
            Button { setEditing(AgentDraft(from: .engineer, new: true)) } label: { Text("New agent") }.buttonStyle(PrimerButtonStyle(accent: true))
        }.padding(.horizontal, 20).padding(.vertical, 14)
    }

    // MARK: board

    private func board(_ team: [FactoryAgent], _ desks: [String: AgentDesk.Summary], chosen: String?, showNext: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("Agent").frame(width: 220, alignment: .leading)
                Text("Now").frame(maxWidth: .infinity, alignment: .leading)
                if showNext { Text("Next").frame(maxWidth: .infinity, alignment: .leading) }
                Text("Today").frame(width: 130, alignment: .leading)
            }
            .font(Theme.Font.micro).foregroundStyle(Theme.mutedForeground).padding(.horizontal, 16).frame(height: 32).background(Theme.card)
            Rectangle().fill(Theme.line).frame(height: 1)
            PageScroll {
                VStack(spacing: 0) { ForEach(team) { a in row(a, desks[a.id] ?? .init(), on: a.id == chosen, showNext: showNext) } }
            }
        }
    }

    private func row(_ a: FactoryAgent, _ d: AgentDesk.Summary, on: Bool, showNext: Bool) -> some View {
        Button { setEditing(nil); selected = a.id } label: {
            HStack(alignment: .top, spacing: 0) {
                HStack(alignment: .top, spacing: 10) {
                    AgentGlyph(icon: a.icon, status: d.status, identity: a.id)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: a.name).font(Theme.Font.bodyStrong.weight(.semibold)).foregroundStyle(Theme.foreground).lineLimit(1)
                        HStack(spacing: 6) {
                            if let m = a.model { ModelLabel(model: m.model, size: 12, font: Theme.Font.caption) } else { Text("Default model").font(Theme.Font.caption) }
                            if a.isCustom { Text("yours").font(.scaled(size: 11)).padding(.horizontal, 5).overlay(Capsule().strokeBorder(Theme.line)) }
                        }.foregroundStyle(Theme.mutedForeground)
                    }
                }.frame(width: 220, alignment: .leading)
                now(d).frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 12)
                if showNext { next(d).frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 12) }
                today(d).frame(width: 130, alignment: .leading)
            }
            .padding(.horizontal, 16).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
            .background(on ? Theme.info.opacity(0.09) : Color.clear)
            .overlay(alignment: .leading) { if on { Rectangle().fill(Theme.info).frame(width: 2) } }
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
            .opacity(d.status == .paused ? 0.6 : 1).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    @ViewBuilder private func now(_ d: AgentDesk.Summary) -> some View {
        if let item = d.now.first(where: { $0.state == .blocked }) ?? d.now.first {
            HStack(alignment: .top, spacing: 10) {
            Chip(text: item.state == .blocked ? "Needs you" : "Working", tone: item.state == .blocked ? .warn : .agent, dot: true).fixedSize()
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.title).font(Theme.Font.bodyStrong).foregroundStyle(Theme.foreground).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Text(verbatim: item.context).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                if item.state == .blocked { Text(verbatim: "Asks you: " + (item.question ?? "a decision")).font(Theme.Font.caption).foregroundStyle(Theme.warning).lineLimit(3).fixedSize(horizontal: false, vertical: true) }
                else if let live = state.liveLine(item.runID) { Text(verbatim: live).font(Theme.Font.mono).foregroundStyle(Theme.agent).lineLimit(1) }
            }
            }
        } else {
            // An idle agent says nothing: a hatched strip marks time with no work on it, and a paused agent says so once.
            if d.status == .paused { Text("Paused").font(Theme.Font.body).foregroundStyle(Theme.faint) }
            else { HatchStrip().frame(maxWidth: 200).help("Free. It takes the next step that is ready.").accessibilityLabel("Idle") }
        }
    }

    @ViewBuilder private func next(_ d: AgentDesk.Summary) -> some View {
        if d.next.isEmpty { Color.clear.frame(height: 1).accessibilityHidden(true) }
        else {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(d.next.prefix(3)) { q in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if !q.label.isEmpty { Text(verbatim: q.label).font(Theme.Font.mono).foregroundStyle(Theme.faint) }
                        Text(verbatim: q.title).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).lineLimit(1)
                    }
                }
                if d.next.count > 3 { Text("and \(d.next.count - 3) more").font(Theme.Font.caption).foregroundStyle(Theme.faint) }
            }
        }
    }

    @ViewBuilder private func today(_ d: AgentDesk.Summary) -> some View {
        if d.doneToday == 0 && d.costToday == 0 && d.backToday == 0 { Color.clear.frame(height: 1).accessibilityHidden(true) } else { todayFull(d) }
    }

    private func todayFull(_ d: AgentDesk.Summary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            (Text("\(d.doneToday)").fontWeight(.semibold).foregroundStyle(Theme.foreground) + Text(" done, " + MissionControlView.money(d.costToday)))
                .font(Theme.Font.caption.monospacedDigit()).foregroundStyle(Theme.mutedForeground)
            if d.backToday > 0 { Text("\(d.backToday) sent back").font(Theme.Font.caption).foregroundStyle(Theme.warning) }
            WeekBars(week: d.week).help("Steps finished, last 7 days")
        }
    }
}

/// Seven small bars, today last and in blue.
struct WeekBars: View {
    let week: [AgentDesk.Day]
    var body: some View {
        let top = max(week.map(\.done).max() ?? 0, 1)
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(Array(week.enumerated()), id: \.offset) { i, d in
                RoundedRectangle(cornerRadius: 1).fill(i == week.count - 1 ? Theme.info : Theme.line).frame(width: 5, height: max(CGFloat(d.done) / CGFloat(top) * 16, 2))
            }
        }.frame(height: 16, alignment: .bottom)
    }
}

extension AppState {
    /// The last thing a running step did, in a line.
    func liveLine(_ runID: String?) -> String? {
        guard let r = runID.flatMap({ jobRun($0) }), r.status == .running else { return nil }
        guard let e = events(of: r).last(where: { $0.kind == .tool || $0.kind == .said }) else { return "Starting…" }
        return (e.kind == .tool ? e.title + " " : "") + String(e.text.split(separator: "\n").first ?? "").prefix(90)
    }
}

// MARK: side panel

/// One agent: its work, its profile and its record, with the things you do to it.
struct AgentPanel: View {
    @Environment(AppState.self) private var state
    let agent: FactoryAgent
    let desk: AgentDesk.Summary
    var back: (() -> Void)?
    let edit: (AgentDraft) -> Void
    enum Tab: Hashable { case work, profile, record }
    @State private var tab: Tab = Snapshot.view == "shell-team-profile" ? .profile : Snapshot.view == "shell-team-record" ? .record : .work
    @State private var giving = false
    @State private var taskText = ""
    @State private var confirmDelete = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                if let back { Button(action: back) { Label("All agents", systemImage: "chevron.left") }.buttonStyle(.plain).foregroundStyle(Theme.info).font(Theme.Font.body) }
                HStack(alignment: .top, spacing: 10) {
                    AgentGlyph(icon: agent.icon, status: desk.status, identity: agent.id)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: agent.name).font(.scaled(size: 16, weight: .semibold)).lineLimit(1)
                        Text(verbatim: agent.summary).font(Theme.Font.body).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    Chip(text: desk.status.word, tone: desk.status == .working ? .agent : desk.status == .needsYou ? .warn : desk.status == .free ? .good : .neutral, dot: true)
                }
                FlowLayout(spacing: 6) {
                    Button(agent.isPaused ? "Resume" : "Pause") { state.setPaused(agent.id, !agent.isPaused) }.buttonStyle(PrimerButtonStyle(size: .sm))
                        .help(agent.isPaused ? "Let it take work again" : "It finishes what it is doing and takes nothing new")
                    Button("Give it a task") { giving = true }.buttonStyle(PrimerButtonStyle(size: .sm)).disabled(!state.scanProvider.ready)
                        .popover(isPresented: $giving, arrowEdge: .bottom) { give }
                    if !state.jobs(of: agent).isEmpty {
                        Menu {
                            ForEach(state.jobs(of: agent)) { c in
                                if c.isPR {
                                    Menu(c.title) { ForEach(state.pullRequests.sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }.prefix(30)) { pr in Button("\(Theme.prNumber(pr.number))  \(String(pr.title.prefix(56)))") { start(c, pr) } } }
                                } else if c.id == JobKind.implement.rawValue { Button(c.title + "…") { giving = true } }
                                else { Button(c.title) { start(c, nil) } }
                            }
                        } label: { Text("Run a job") }.menuStyle(.borderedButton).fixedSize().disabled(!state.scanProvider.ready || agent.isPaused)
                            .help("Start one of its jobs, as \(agent.name)")
                    }
                    Button("Duplicate") { edit(AgentDraft(from: agent, new: true, copy: true)) }.buttonStyle(PrimerButtonStyle(variant: .ghost, size: .sm))
                    if agent.isCustom { Button("Delete") { confirmDelete = true }.buttonStyle(PrimerButtonStyle(variant: .ghost, size: .sm)).foregroundStyle(Theme.danger) }
                    else if !FactoryAgent.builtIn.contains(agent) { Button("Reset") { state.removeAgent(agent.id) }.buttonStyle(PrimerButtonStyle(variant: .ghost, size: .sm)).help("Put this agent back the way the app ships it") }
                }
            }.padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 12)
            UnderlineTabs(items: [(value: Tab.work, title: "Work", count: desk.now.count + desk.next.count > 0 ? desk.now.count + desk.next.count : nil), (value: Tab.profile, title: "Profile", count: nil), (value: Tab.record, title: "Record", count: nil)], selection: $tab).padding(.horizontal, 8)
            PageScroll {
                VStack(alignment: .leading, spacing: 18) {
                    switch tab { case .work: work; case .profile: profile; case .record: record }
                }.padding(.horizontal, 18).padding(.vertical, 14).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .confirmationDialog("Delete \(agent.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete agent", role: .destructive) { state.removeAgent(agent.id) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Work it has not started is marked failed on the board, so you can hand it to another agent. What it finished stays.") }
    }

    private var give: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("A task for \(agent.name)").font(Theme.Font.bodyStrong)
            Text(agent.canEdit ? "Say what to do and how you will know it is done. It works in its own worktree and pushes nothing." : "Say what to find out or review. It reads and reports; it changes no code.")
                .font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $taskText).font(Theme.Font.body).frame(height: 90).padding(6).scrollContentBackground(.hidden)
                .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.md)).overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.input))
            HStack {
                Spacer()
                Button("Cancel") { giving = false }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm))
                Button("Give task") { if state.giveTask(taskText, to: agent.id) != nil { taskText = ""; giving = false } }.buttonStyle(PrimerButtonStyle(accent: true))
                    .disabled(taskText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(14).frame(width: 380)
    }

    private func start(_ c: JobChoice, _ pr: PullRequest?) { if state.run(c, pr: pr, as: agent.id) != nil { state.section = .jobs } }
    private func heading(_ t: String) -> some View { Text(t).font(Theme.Font.micro).foregroundStyle(Theme.mutedForeground) }
    private func tags(_ items: [(icon: String, text: String, help: String)], none: String) -> some View {
        Group {
            if items.isEmpty { hint(none) }
            else {
                FlowLayout(spacing: 5) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, it in
                        HStack(spacing: 4) { Image(systemName: it.icon).font(.scaled(size: 9.5)).accessibilityHidden(true); Text(verbatim: it.text).font(Theme.Font.caption).lineLimit(1) }
                            .padding(.horizontal, 7).frame(height: 22).background(Theme.secondary, in: RoundedRectangle(cornerRadius: Theme.Radius.sm)).help(it.help)
                    }
                }
            }
        }
    }
    private func hint(_ t: String) -> some View { Text(t).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true) }

    // MARK: work

    @ViewBuilder private var work: some View {
        VStack(alignment: .leading, spacing: 4) {
            heading("Now")
            if desk.now.isEmpty { hint(agent.isPaused ? "Paused. Resume it to let it take work." : "Free. It takes the next step that becomes ready.") }
            ForEach(desk.now) { item in
                line(item, mark: "▸", sub: item.state == .blocked ? "Asks you: " + (item.question ?? "a decision") : state.liveLine(item.runID), subColor: item.state == .blocked ? Theme.warning : Theme.agent, mono: item.state != .blocked) {
                    if item.state == .blocked { Button("Answer") { state.openTaskID = item.id }.buttonStyle(PrimerButtonStyle(size: .xs)).foregroundStyle(Theme.warning) }
                    else if let r = item.runID { Button("Stop") { state.stopRun(r) }.buttonStyle(PrimerButtonStyle(size: .xs)) }
                }
            }
        }
        VStack(alignment: .leading, spacing: 4) {
            heading("Up next")
            if desk.next.isEmpty { hint("Nothing is queued for it.") }
            ForEach(desk.next) { item in
                line(item, mark: item.label, sub: nil) { Text(item.canStart ? (state.agentMayTake(state.task(item.id) ?? FactoryTask(title: "", job: "", brief: .init(what: ""))) ? "ready" : "held") : "waiting").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground) }
            }
        }
        VStack(alignment: .leading, spacing: 4) {
            heading("Finished")
            if desk.finished.isEmpty { hint("Nothing yet.") }
            ForEach(desk.finished.prefix(Snapshot.active ? 5 : 30)) { item in
                line(item, mark: item.state == .failed ? "✕" : "✓", sub: item.result.isEmpty ? nil : item.result) {
                    Text(item.state == .failed ? "Failed" : item.sentBack ? "A fix" : "Done").font(Theme.Font.caption).foregroundStyle(item.state == .failed ? Theme.danger : item.sentBack ? Theme.warning : Theme.success)
                }
            }
        }
    }

    private func line<T: View>(_ item: AgentDesk.Item, mark: String, sub: String?, subColor: Color = Theme.mutedForeground, mono: Bool = false, @ViewBuilder trailing: () -> T) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: mark).font(Theme.Font.mono).foregroundStyle(Theme.faint).frame(width: 26, alignment: .leading).lineLimit(1)
            Button { if let r = item.runID { state.openRun(r) } else { state.openTaskID = item.id } } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: item.title).font(Theme.Font.bodyStrong).foregroundStyle(Theme.foreground).lineLimit(1)
                    Text(verbatim: item.context).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).lineLimit(1)
                    if let sub { Text(verbatim: sub).font(mono ? Theme.Font.mono : Theme.Font.caption).foregroundStyle(subColor).lineLimit(1) }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).help(item.runID == nil ? "Open the task" : "Open the run")
            trailing()
        }
        .padding(.vertical, 6).overlay(alignment: .top) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
    }

    // MARK: profile

    @ViewBuilder private var profile: some View {
        VStack(alignment: .leading, spacing: 6) {
            heading("Brief")
            Text(verbatim: agent.instructions).font(Theme.Font.body).lineLimit(Snapshot.active ? 6 : 12).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                .padding(10).frame(maxWidth: .infinity, alignment: .leading).background(Theme.background, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
        }
        Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow { fact("May"); Text(agent.canEdit ? "Read, edit and commit in its worktree. Never pushes." : "Read only. It reports; it changes no code.").fixedSize(horizontal: false, vertical: true) }
            GridRow { fact("Model"); if let m = agent.model { ModelLabel(model: m.model) } else { Text("The model in Settings") } }
            GridRow {
                fact("Budget")
                VStack(alignment: .leading, spacing: 4) {
                    Text(budgetText)
                    if let day = agent.perDayUSD, day > 0 {
                        ThinBar(value: min(desk.costToday / day, 1), tone: desk.costToday >= day ? Theme.danger : Theme.info, height: 5)
                        Text(verbatim: MissionControlView.money(desk.costToday) + " of today's " + MissionControlView.money(day) + (desk.costToday >= day ? ". It takes no more work today." : "")).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground)
                    }
                }
            }
        }.font(Theme.Font.body)
        VStack(alignment: .leading, spacing: 6) {
            heading("Jobs")
            tags(state.jobs(of: agent).map { (icon: $0.icon, text: $0.title, help: $0.summary) }, none: "None. It takes steps of a goal and tasks you give it.")
        }
        VStack(alignment: .leading, spacing: 6) {
            heading("Skills")
            tags((agent.skills ?? []).map { n in (icon: state.agentSkills.contains { $0.name == n } ? "bolt" : "exclamationmark.triangle", text: n, help: state.agentSkills.first { $0.name == n }?.summary ?? "This skill isn't on this Mac any more, so the agent isn't told about it.") },
                 none: "None. It works from its brief alone.")
        }
        VStack(alignment: .leading, spacing: 4) {
            heading("Standing work")
            ForEach(StandingWork.allCases.filter { agent.canEdit || !$0.needsEdit }) { w in
                Toggle(isOn: Binding(get: { agent.does(w) }, set: { state.setStanding(agent.id, w, on: $0) })) { Text(w.title).font(Theme.Font.body).fixedSize(horizontal: false, vertical: true) }
                    .toggleStyle(.switch).controlSize(.mini).padding(.vertical, 3)
            }
            hint("Standing work is picked up without being asked: each pull request once, within its budget. Nothing is pushed.")
        }
        HStack(spacing: 8) {
            Button("Edit profile") { edit(AgentDraft(from: agent, new: false)) }.buttonStyle(PrimerButtonStyle(size: .sm))
            Button("Save as template") { state.saveTemplate(from: agent) }.buttonStyle(PrimerButtonStyle(variant: .ghost, size: .sm)).help("Keep this role as a template, to make more agents like it")
        }
    }
    private func fact(_ t: String) -> some View { Text(t).foregroundStyle(Theme.mutedForeground).frame(width: 64, alignment: .leading) }

    // MARK: record

    @ViewBuilder private var record: some View {
        let done = desk.doneWeek, back = desk.backWeek
        VStack(alignment: .leading, spacing: 6) {
            heading("Last 7 days")
            HStack(spacing: 8) {
                fig("\(done)", "steps done"); fig("\(Int((desk.backRate * 100).rounded()))%", "were fixes")
                fig(MissionControlView.money(done == 0 ? 0 : desk.costWeek / Double(done)), "a step"); fig(MissionControlView.money(desk.costWeek), "in all")
            }
        }
        VStack(alignment: .leading, spacing: 6) {
            heading("Steps a day")
            let top = max(desk.week.map(\.done).max() ?? 0, 1)
            let cal = Calendar.current, today = cal.startOfDay(for: .now)
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(Array(desk.week.enumerated()), id: \.offset) { i, d in
                    dayBar(d, top: top, name: String((cal.date(byAdding: .day, value: i - 6, to: today) ?? today).formatted(.dateTime.weekday(.abbreviated)).prefix(2)))
                }
            }.frame(height: 70)
            HStack(spacing: 14) { key(Theme.success, "First time"); key(Theme.warning, "Fixes after a review") }
        }
        hint(done == 0 ? "Nothing finished this week, so there is no record to read yet."
             : desk.backRate > 0.1 ? "More than one step in ten was a fix a reviewer asked for. Read what was sent back and tighten the brief."
             : "Little of its work comes back. The brief is doing its job.")
    }
    private func dayBar(_ d: AgentDesk.Day, top: Int, name: String) -> some View {
        let unit = 46 / CGFloat(top)
        return VStack(spacing: 2) {
            Spacer(minLength: 0)
            if d.back > 0 { Rectangle().fill(Theme.warning).frame(height: CGFloat(d.back) * unit) }
            RoundedRectangle(cornerRadius: 2).fill(d.done > d.back ? Theme.success : Theme.line).frame(height: max(CGFloat(d.done - d.back) * unit, 2))
            Text(verbatim: name).font(.scaled(size: 10.5, design: .monospaced)).foregroundStyle(Theme.faint)
        }.frame(maxWidth: .infinity).help("\(d.done) done, \(d.back) of them fixes")
    }
    private var budgetText: String {
        let step = agent.perStepUSD.map { MissionControlView.money($0) + " a step" } ?? "The factory's budget a step"
        let day = agent.perDayUSD.map { ", " + MissionControlView.money($0) + " a day" } ?? ", no daily limit"
        return step + day
    }
    private func fig(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: value).font(.scaled(size: 16, weight: .semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).lineLimit(1)
        }.padding(.horizontal, 9).padding(.vertical, 7).frame(maxWidth: .infinity, alignment: .leading).background(Theme.background, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
    }
    private func key(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 5) { RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 8, height: 8); Text(t).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground) }
    }
}

// MARK: create and edit

/// An agent being written: the form's fields, as text.
struct AgentDraft: Identifiable {
    var id = UUID()
    var agent: FactoryAgent
    var isNew: Bool
    var perStep: String
    var perDay: String
    init(from a: FactoryAgent, new: Bool, copy: Bool = false, keepName: Bool = false) {
        agent = a; isNew = new
        if new { agent.name = keepName ? a.name : copy ? a.name + " 2" : ""; agent.summary = copy ? a.summary : ""; agent.paused = nil; agent.standing = copy ? a.standing : nil; agent.custom = true; if !copy { agent.icon = "sparkles"; agent.jobs = nil; agent.skills = nil } }
        perStep = a.perStepUSD.map { String(format: "%.2f", $0) } ?? ""
        perDay = a.perDayUSD.map { String(format: "%.2f", $0) } ?? ""
    }
    static let icons = ["sparkles", "hammer", "checkmark.seal", "building.columns", "magnifyingglass", "shield", "doc.text", "book", "paintbrush", "chart.bar", "ladybug", "shippingbox", "lock", "globe", "wrench.and.screwdriver", "text.bubble"]
}

struct AgentForm: View {
    @Environment(AppState.self) private var state
    @State var draft: AgentDraft
    let team: [FactoryAgent]
    let cancel: () -> Void
    let saved: (String) -> Void
    @State private var skillQuery = ""

    var body: some View {
        let nameOK = !draft.agent.name.trimmingCharacters(in: .whitespaces).isEmpty && !draft.agent.instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                AgentGlyph(icon: draft.agent.icon, status: nil)
                VStack(alignment: .leading, spacing: 2) {
                    Text(draft.isNew ? "New agent" : "Edit \(draft.agent.name)").font(.scaled(size: 16, weight: .semibold)).lineLimit(1)
                    Text("A role with its own brief, permissions and budget.").font(Theme.Font.body).foregroundStyle(Theme.mutedForeground)
                }
                Spacer()
            }.padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 12)
            Rectangle().fill(Theme.lineMuted).frame(height: 1)
            PageScroll {
                VStack(alignment: .leading, spacing: 14) {
                    if draft.isNew {
                        field("Start from") {
                            FlowLayout(spacing: 6) {
                                ForEach(state.agentTemplates) { t in
                                    pill(t.name, icon: t.icon, on: draft.agent.instructions == t.instructions) {
                                        let a = t.agent(knownSkills: state.agentSkills)
                                        draft.agent.instructions = a.instructions; draft.agent.canEdit = a.canEdit; draft.agent.jobs = a.jobs; draft.agent.skills = a.skills; draft.agent.standing = a.standing; draft.agent.icon = a.icon
                                        if draft.agent.summary.isEmpty { draft.agent.summary = a.summary }
                                    }
                                }
                                pill("Blank", icon: "square.dashed", on: draft.agent.instructions.isEmpty) { draft.agent.instructions = ""; draft.agent.jobs = nil; draft.agent.skills = nil; draft.agent.standing = nil }
                            }
                        }
                    }
                    field("Name") { input("Docs Writer", $draft.agent.name) }
                    field("What it is for", note: "One line, shown on its row and told to the planner.") { input("Keeps the docs in step with the code", $draft.agent.summary) }
                    field("Brief", note: "Written to the agent, like briefing a new colleague.") {
                        TextEditor(text: $draft.agent.instructions).font(Theme.Font.body).frame(height: 130).padding(6).scrollContentBackground(.hidden)
                            .background(Theme.background, in: RoundedRectangle(cornerRadius: Theme.Radius.md)).overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.input))
                    }
                    field("May") { SegmentedTabs(items: [(value: false, title: "Read only"), (value: true, title: "Edit and commit")], selection: $draft.agent.canEdit) }
                    field("Jobs", note: "What it can be asked to run.") {
                        FlowLayout(spacing: 6) {
                            ForEach(state.allJobChoices) { c in
                                let on = (draft.agent.jobs ?? []).contains(c.id)
                                pill(c.title, icon: c.icon, on: on) { draft.agent.jobs = Self.toggled(c.id, in: draft.agent.jobs) }.opacity(c.writes && !draft.agent.canEdit && !on ? 0.5 : 1)
                            }
                        }
                    }
                    field("Skills", note: "\((draft.agent.skills ?? []).count) of \(state.agentSkills.count) on this Mac") { skillPicker }
                    field("Model") {
                        HStack(spacing: 10) {
                            SegmentedTabs(items: [(value: false, title: "From Settings"), (value: true, title: "Its own")], selection: Binding(get: { draft.agent.model != nil }, set: { draft.agent.model = $0 ? state.defaultAgent : nil }))
                            if draft.agent.model != nil { AgentPicker(selection: Binding(get: { draft.agent.model ?? state.defaultAgent }, set: { draft.agent.model = $0 })) }
                        }
                    }
                    field("Permissions", note: "What it may do without asking. Its own rules and YOLO switch, on top of the app's.") {
                        PermissionsEditor(permissions: Binding(get: { draft.agent.permissions ?? .none }, set: { draft.agent.permissions = $0.isEmpty ? nil : $0 }),
                                          scope: .agent(draft.agent.name.isEmpty ? "this agent" : draft.agent.name), appYolo: state.agentYolo)
                    }
                    HStack(alignment: .top, spacing: 12) {
                        field("Dollars a step", note: "Empty: the factory's") { input("1.00", $draft.perStep) }
                        field("Dollars a day", note: "Empty: no limit") { input("10.00", $draft.perDay) }
                    }
                    field("Mark") {
                        FlowLayout(spacing: 4) {
                            ForEach(AgentDraft.icons, id: \.self) { i in
                                Button { draft.agent.icon = i } label: { Image(systemName: i).accessibilityLabel("Icon \(i)").font(.scaled(size: 12)).frame(width: 28, height: 28).background(draft.agent.icon == i ? Theme.accentFill : Color.clear, in: RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle()) }.buttonStyle(.plain)
                            }
                        }
                    }
                    HStack {
                        Spacer()
                        Button("Cancel", action: cancel).buttonStyle(PrimerButtonStyle(variant: .outline)).keyboardShortcut(.cancelAction)
                        Button(draft.isNew ? "Create agent" : "Save") { save() }.buttonStyle(PrimerButtonStyle(accent: true)).disabled(!nameOK)
                    }
                }.padding(.horizontal, 18).padding(.vertical, 14)
            }
        }
    }

    private func save() {
        var a = draft.agent
        a.name = String(a.name.trimmingCharacters(in: .whitespaces).prefix(40))
        a.summary = a.summary.trimmingCharacters(in: .whitespaces).isEmpty ? "A role you defined." : String(a.summary.trimmingCharacters(in: .whitespaces).prefix(140))
        let money: (String) -> Double? = { Double($0.replacingOccurrences(of: "$", with: "").replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 ? $0 : nil } }
        a.perStepUSD = money(draft.perStep); a.perDayUSD = money(draft.perDay)
        a.skills = a.skills?.filter { n in state.agentSkills.contains { $0.name == n } }
        if a.skills?.isEmpty == true { a.skills = nil }
        if !a.canEdit { a.standing = a.standing?.filter { StandingWork(rawValue: $0)?.needsEdit == false } }
        if draft.isNew { saved(state.addAgent(a)) } else { state.saveAgent(a); saved(a.id) }
    }

    static func toggled(_ id: String, in list: [String]?) -> [String]? {
        var l = list ?? []
        if let i = l.firstIndex(of: id) { l.remove(at: i) } else { l.append(id) }
        return l.isEmpty ? nil : l
    }

    /// The skills it has, as pills you can take away, over a list of every skill to add from.
    private var skillPicker: some View {
        let mine = draft.agent.skills ?? []
        let q = skillQuery.trimmingCharacters(in: .whitespaces).lowercased()
        let rest = state.agentSkills.filter { !mine.contains($0.name) && (q.isEmpty || $0.name.lowercased().contains(q) || $0.summary.lowercased().contains(q)) }
        return VStack(alignment: .leading, spacing: 6) {
            if !mine.isEmpty { FlowLayout(spacing: 6) { ForEach(mine, id: \.self) { n in pill(n, icon: "xmark", on: true) { draft.agent.skills = Self.toggled(n, in: draft.agent.skills) } } } }
            if state.agentSkills.isEmpty { Text("No skills were found in ~/.claude/skills or this repository's .claude/skills.").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground) }
            else {
                input("Find a skill", $skillQuery)
                let rows = VStack(spacing: 0) {
                    ForEach(rest.prefix(Snapshot.active ? 4 : 200)) { sk in
                        Button { draft.agent.skills = Self.toggled(sk.name, in: draft.agent.skills) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Image(systemName: "plus").font(.scaled(size: 9, weight: .semibold)).foregroundStyle(Theme.faint).accessibilityHidden(true)
                                Text(verbatim: sk.name).font(Theme.Font.bodyStrong).lineLimit(1).fixedSize()
                                Text(verbatim: sk.summary).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).lineLimit(1)
                                Spacer(minLength: 0)
                            }.padding(.horizontal, 8).frame(height: 26).contentShape(Rectangle())
                        }.buttonStyle(.plain).help(sk.summary)
                    }
                }
                Group { if Snapshot.active { rows } else { ScrollView { rows }.frame(height: min(CGFloat(max(rest.count, 1)) * 26, 132)) } }
                    .background(Theme.background, in: RoundedRectangle(cornerRadius: Theme.Radius.md)).overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.lineMuted))
            }
        }
    }

    private func field<V: View>(_ title: String, note: String? = nil, @ViewBuilder _ content: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title).font(Theme.Font.bodyStrong)
                if let note { Text(note).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).lineLimit(1) }
            }
            content()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func input(_ placeholder: String, _ text: Binding<String>) -> some View {
        TextField(placeholder, text: text).textFieldStyle(.plain).font(Theme.Font.body).padding(.horizontal, 9).frame(height: 28)
            .background(Theme.background, in: RoundedRectangle(cornerRadius: Theme.Radius.md)).overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.input))
    }
    private func pill(_ text: String, icon: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) { Image(systemName: icon).font(.scaled(size: 10)).accessibilityHidden(true); Text(text).font(Theme.Font.caption) }
                .foregroundStyle(on ? Theme.foreground : Theme.mutedForeground).padding(.horizontal, 9).frame(height: 24)
                .background(on ? Theme.info.opacity(0.15) : Color.clear, in: Capsule()).overlay(Capsule().strokeBorder(on ? Theme.info : Theme.line)).contentShape(Capsule())
        }.buttonStyle(.plain)
    }
}
