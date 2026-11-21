import SwiftUI
import WebKit
import ForkhandCore

// MARK: Starting a job

/// The jobs that apply to one PR. Starting one opens its run in the Jobs tab.
struct RunJobMenu: View {
    @Environment(AppState.self) private var state
    let pr: PullRequest
    var drawer: UUID? = nil
    var after: (() -> Void)? = nil

    var body: some View {
        Menu {
            ForEach(state.jobChoices(pullRequest: true)) { c in
                Button { start(c) } label: { Label(c.title, systemImage: c.icon) }
            }
            Divider()
            Button("Customize jobs…") { state.showJobEditor = true }
        } label: { Label("Run job", systemImage: "wand.and.stars") }
        .menuStyle(.borderlessButton).fixedSize()
        .help("Review it, draw it, or write its description with an agent")
    }

    private func start(_ choice: JobChoice) {
        let id = state.run(choice, pr: pr)
        after?()
        if let drawer, let id { state.openRun(id, from: drawer) } else { state.section = .jobs }
    }
}

// MARK: The Jobs tab

struct JobsView: View {
    @Environment(AppState.self) private var state
    /// On the Agents page: `runs` is every run and the one you open; `catalog` is the jobs there are to start.
    enum Mode { case runs, catalog }
    var mode = Mode.runs
    @State private var pickedPR: Int?
    @State private var filter: RunFilter = .all
    @State private var taskText = ""
    /// How many rows of the list are built. More are added as you reach the end.
    @State private var loaded = JobStore.page

    enum RunFilter: String, CaseIterable, Identifiable {
        case all = "All", running = "Running", needsYou = "Needs you", failed = "Failed"
        var id: String { rawValue }
        func matches(_ r: JobRun) -> Bool {
            switch self {
            case .all: true
            case .running: r.status == .running || r.status == .queued
            case .needsYou: r.status == .awaitingApproval || (r.status == .failed && r.posts.isEmpty && r.error != nil && r.kind != .riskScan)
            case .failed: r.status == .failed
            }
        }
    }

    var body: some View {
        Group {
            if mode == .catalog { catalog }
            else if let run = state.jobRun(state.selectedJobID) {
                HStack(spacing: 0) {
                    list.frame(width: 330)
                    Rectangle().fill(Theme.line).frame(width: 1)
                    JobResultView(run: run).id(run.id)
                }
            } else {
                RunsOverview(tabs: false) { EmptyView() }
            }
        }
        .background(Theme.bg)
        .onAppear { state.loadJobs() }
    }

    // MARK: runs

    private var list: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Runs").font(.scaled(size: 20, weight: .semibold))
                Spacer()
                if state.selectedJobID != nil { Button { state.selectedJobID = nil } label: { Label("New", systemImage: "plus") }.buttonStyle(PrimerButtonStyle()) }
            }.padding(.horizontal, 16).frame(height: 56)
            SegmentedTabs(items: RunFilter.allCases.map { ($0, $0.rawValue) }, selection: $filter).padding(.horizontal, 14).padding(.vertical, 6)
            Rectangle().fill(Theme.line).frame(height: 1)
            let shown = state.jobRuns.filter { filter.matches($0) || (filter == .needsYou && state.task(forRun: $0.id)?.state == .blocked) }
            if state.jobRuns.isEmpty {
                Text("Nothing run yet.").font(.scaled(size: 13)).foregroundStyle(Theme.dim).padding(13).frame(maxWidth: .infinity, alignment: .leading)
                Spacer()
            } else if shown.isEmpty {
                Text("No runs match.").font(.scaled(size: 13)).foregroundStyle(Theme.dim).padding(13).frame(maxWidth: .infinity, alignment: .leading)
                Spacer()
            } else {
                SnapScroll(spacing: 0) {
                    ForEach(shown.prefix(loaded)) { r in
                        RunListRow(model: .init(r, pr: state.prSummary(for: r), selected: state.selectedJobID == r.id)).equatable()
                    }
                    if loaded < shown.count {
                        // Reaching this row loads the next page.
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Loading more of \(shown.count)…").font(.scaled(size: 12)).foregroundStyle(Theme.faint) }
                            .frame(maxWidth: .infinity).padding(.vertical, 10)
                            .onAppear { loaded = JobStore.more(loaded: loaded, total: shown.count) }
                    }
                }
                .onChange(of: filter) { _, _ in loaded = JobStore.page }
            }
        }.background(Theme.panel)
    }


    // MARK: nothing selected: what can be run

    private var catalog: some View {
        PageScroll {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Run a job").font(.scaled(size: 20, weight: .semibold))
                    Text("An agent reads the repository and does one defined piece of work. Nothing reaches GitHub until you post it.")
                        .font(.scaled(size: 13)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                }
                runAsBar
                ForEach(JobKind.listed) { kind in card(.builtin(kind)) }
                HStack {
                    Text("Your jobs").font(.scaled(size: 15, weight: .semibold))
                    Spacer()
                    Button { state.showJobEditor = true } label: { Label("Create or edit jobs", systemImage: "slider.horizontal.3") }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm))
                }.padding(.top, 8)
                if state.customJobs.isEmpty {
                    Text("Start from a template (security audit, release notes, write tests…) or write your own. They are saved in .factory/tasks/ so the team shares them.")
                        .font(.scaled(size: 12.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(state.customJobs) { t in card(.custom(t)) }
                if !state.scanProvider.ready {
                    Label("Add an API key in Settings to run jobs.", systemImage: "exclamationmark.triangle.fill").font(.scaled(size: 12.5)).foregroundStyle(Theme.warn)
                }
            }.padding(20).frame(maxWidth: 720, alignment: .leading).frame(maxWidth: .infinity, alignment: .top)
        }
    }

    /// Starts the job, as the agent picked at the top when there is one, and goes to the run.
    private func start(_ choice: JobChoice, pr: PullRequest?, task: String = "") {
        if state.run(choice, pr: pr, task: task, as: state.runAs) != nil { state.section = .jobs }
    }

    /// Who the jobs below are run as. An agent brings its brief, its skills, its model and its budget, and the run is listed as its work.
    private var runAsBar: some View {
        let chosen = state.runAs.flatMap { FactoryAgent.named($0) }
        return HStack(spacing: 10) {
            Text("Run as").font(Theme.Font.bodyStrong)
            Menu {
                Button("No one in particular") { state.runAs = nil }
                Divider()
                ForEach(state.teamAgents) { a in Button { state.runAs = a.id } label: { Label(a.name + (a.isPaused ? " (paused)" : ""), systemImage: a.icon) } }
            } label: { Label(chosen?.name ?? "No one in particular", systemImage: chosen?.icon ?? "person.crop.circle.dashed") }
            .menuStyle(.borderedButton).fixedSize()
            Text(chosen.map { "It brings its brief" + (($0.skills ?? []).isEmpty ? "" : ", \(($0.skills ?? []).count) skill\(($0.skills ?? []).count == 1 ? "" : "s")") + ", its model and its budget. The run is listed as its work." } ?? "The job runs with the model and budget in Settings.")
                .font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 9).background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
    }

    private func card(_ choice: JobChoice) -> some View {
        let kind: JobKind = { if case .builtin(let k) = choice { return k }; return .custom }()
        return Box {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: choice.icon).font(.scaled(size: 18)).foregroundStyle(Theme.accent).frame(width: 28).padding(.top, 2).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(choice.title).font(.scaled(size: 14, weight: .semibold))
                        Text(kind.output == .html ? "visual report" : choice.writes ? "edits in a worktree" : "markdown").font(.scaled(size: 11.5)).foregroundStyle(Theme.faint)
                    }
                    Text(choice.summary).font(.scaled(size: 12.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        if kind == .implement {
                            TextField("What should it build or change?", text: $taskText, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...3)
                            Button { start(choice, pr: nil, task: taskText); taskText = "" } label: { Label("Plan it", systemImage: "play.fill") }
                                .buttonStyle(PrimerButtonStyle(accent: true)).disabled(!state.scanProvider.ready || taskText.trimmingCharacters(in: .whitespaces).isEmpty)
                        } else if !choice.isPR {
                            Button { start(choice, pr: nil) } label: { Label("Run on \(state.repoDisplayName)", systemImage: "play.fill") }
                                .buttonStyle(PrimerButtonStyle(accent: true)).disabled(!state.scanProvider.ready)
                        } else {
                            Menu {
                                ForEach(state.pullRequests.sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }.prefix(40)) { pr in
                                    Button("#\(pr.number)  \(pr.title.prefix(60))") { start(choice, pr: pr) }
                                }
                            } label: { Label("Run on a PR…", systemImage: "play.fill") }
                                .menuStyle(.borderlessButton).fixedSize().disabled(!state.scanProvider.ready || state.pullRequests.isEmpty)
                        }
                    }.padding(.top, 2)
                }
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: One run

struct JobResultView: View {
    @Environment(AppState.self) private var state
    let run: JobRun
    /// Fills the window with what the run produced: no header, no conversation beside it.
    var full = false
    @State private var showPreviewPost = false
    @State private var showTextPost = false
    @State private var showReviewPost = false
    @State private var copied = false
    /// The run page is a workspace: the conversation with the agent on the left, and on the right what it produced. In a narrow window the
    /// conversation becomes the first tab instead of a column.
    enum Tab: Hashable { case chat, result, changes, commits, replay, thread, session }
    private func tabItems(_ live: JobRun, wide: Bool) -> [(Tab, String)] {
        var items: [(Tab, String)] = wide ? [] : [(.chat, "Chat")]
        // A written answer is in the thread, as the agent's message. The tab is for what isn't a message: a report page, a plan to approve,
        // an error with its way out, or a run that hasn't answered yet.
        if live.isHTML || live.status != .done { items.append((.result, live.status == .failed ? "Error" : live.status == .awaitingApproval ? "Plan" : live.isHTML ? "Report" : "Result")) }
        let info = state.worktreeInfo[live.id]
        if live.writes || live.prNumber != nil { items.append((.changes, "Changes" + ((info?.commits.count ?? 0) + (info?.dirty.count ?? 0) > 0 ? " ·" : ""))) }
        if live.writes || live.prNumber != nil { items.append((.commits, "Commits" + (info.map { $0.commits.isEmpty ? "" : " \($0.commits.count)" } ?? ""))) }
        if !live.events.isEmpty && live.status != .running { items.append((.replay, "Replay")) }
        // The task's thread gets a tab once there is more to it than one attempt: a question, an answer, or a second try.
        if let t = state.task(forRun: live.id), t.runIDs.count > 1 || t.thread.contains(where: { $0.kind == .question || $0.kind == .answer }) { items.append((.thread, "Task · \(t.thread.count)")) }
        items.append((.session, "Session"))
        return items
    }
    enum Format: Hashable { case report, text }
    @State private var format: Format = .report
    @State private var tab: Tab = .result
    @State private var picked = false
    @AppStorage("runChatWidth") private var chatWidth = 0.0

    var body: some View {
        let live = state.jobRun(run.id) ?? run
        VStack(spacing: 0) {
            if !full {
                header(live)
                metaStrip(live)
                Rectangle().fill(Theme.line).frame(height: 1)
            }
            GeometryReader { g in
                let wide = full || g.size.width >= 880
                let items = tabItems(live, wide: wide)
                let current = items.contains { $0.0 == tab } ? tab : (items.first?.0 ?? .result)
                if full {
                    side(live, items: items, current: current)
                } else if wide {
                    let w = Binding<Double>(get: { chatWidth > 0 ? min(chatWidth, Double(g.size.width) - 380) : Double(max(400, g.size.width * 0.42)) }, set: { chatWidth = $0 })
                    HStack(spacing: 0) {
                        chat(live).frame(width: CGFloat(w.wrappedValue))
                        ResizeHandle(width: w, range: 340...max(360, Double(g.size.width) - 380), direction: 1, reset: Double(max(400, g.size.width * 0.42)))
                        side(live, items: items, current: current)
                    }
                } else {
                    side(live, items: items, current: current)
                }
            }
        }
        // A job that changes code opens on what it changed; the others on what they said.
        .onAppear { if !picked { picked = true; if let t = Snapshot.runTab { tab = t } else if let t = state.fullRunTab, full { tab = t } else if live.writes, live.worktree != nil, live.status == .done { tab = .changes } } }
        .onChange(of: tab) { _, t in if !full { state.fullRunTab = t } }
        .sheet(isPresented: $showPreviewPost) { PostPreviewSheet(run: live) }
        .sheet(isPresented: $showTextPost) { PostTextSheet(run: live) }
        .sheet(isPresented: $showReviewPost) { ReviewPostSheet(run: live) }
    }

    /// The conversation: what was asked, each step the agent took, anything it needs from you, then your follow-ups and a place to write one.
    private func chat(_ live: JobRun) -> some View {
        VStack(spacing: 0) {
            if live.status == .queued {
                VStack(spacing: 10) {
                    Image(systemName: "clock").font(.scaled(size: 22)).foregroundStyle(Theme.dim).accessibilityHidden(true)
                    Text("Every agent slot is busy. This starts when one is free.").font(Theme.Font.body).foregroundStyle(Theme.dim)
                    Button("Cancel") { state.cancelQueued(live.id) }.buttonStyle(PrimerButtonStyle())
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                JobConversationView(run: live, opening: RunBrief.text(live, pr: state.prSummary(for: live)), chatKey: AppState.chatKey(run: live.id))
            }
            if live.external != nil, live.status == .running { ExternalBar(run: live) }
            if let held = state.task(forRun: live.id), held.state == .blocked, held.hold == .needsInput, held.lastRun == live.id { QuestionBar(task: held) }
            if live.status == .done, !live.denials.isEmpty { ApprovalBar(run: live) }
            // The box is there while the agent works too, so it can be stopped from it.
            if live.status != .queued { RunChat(run: live) }
        }
        .background(Theme.background)
    }

    private func side(_ live: JobRun, items: [(Tab, String)], current: Tab) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                SegmentedTabs(items: items, selection: $tab)
                // A result that is a page can also be read as text, to copy or post.
                if live.status == .done, live.text != nil, current == .result { SegmentedTabs(items: [(Format.report, "Report"), (Format.text, "Text")], selection: $format) }
                Spacer(minLength: 0)
                if full {
                    Text(verbatim: live.title).font(Theme.Font.bodyStrong).foregroundStyle(Theme.mutedForeground).lineLimit(1)
                    Button { state.fullRun = nil } label: { Label("Exit full view", systemImage: "arrow.down.right.and.arrow.up.left") }
                        .buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm)).keyboardShortcut(.cancelAction).help("Back to the run (Esc)")
                } else {
                    Button { state.fullRun = live.id } label: { Image(systemName: "arrow.up.left.and.arrow.down.right").font(.scaled(size: 11, weight: .semibold)).accessibilityLabel("View this in full") }
                        .buttonStyle(PrimerButtonStyle(variant: .outline, size: .icon)).help("View this in full")
                }
            }.padding(.vertical, 6).padding(.horizontal, 12).padding(.leading, full ? 72 : 0)     // clear of the window's close buttons
            Rectangle().fill(Theme.lineMuted).frame(height: 1)
            Group {
                switch current {
                case .chat: chat(live)
                case .result: result(live)
                case .changes: RunChangesPane(run: live)
                case .commits: RunCommitsPane(run: live)
                case .replay: ReplayView(run: live)
                case .session: RunSessionPane(run: live)
                case .thread:
                    if let t = state.task(forRun: live.id) {
                        PageScroll {
                            VStack(alignment: .leading, spacing: 0) {
                                TaskThreadList(task: t)
                                let others = t.runIDs.filter { $0 != live.id }.compactMap { state.jobRun($0) }
                                if !others.isEmpty {
                                    HStack(spacing: 8) {
                                        Text("Other attempts").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground)
                                        ForEach(others) { r in Button(r.startedAt.formatted(.relative(presentation: .named))) { state.selectedJobID = r.id }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .xs)) }
                                    }.padding(.horizontal, 18).padding(.vertical, 8)
                                }
                            }.padding(.vertical, 6).frame(maxWidth: 800, alignment: .leading).frame(maxWidth: .infinity)
                        }
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.card)
    }

    /// What the run produced: its report or text, the plan waiting for approval, or why it failed.
    @ViewBuilder private func result(_ live: JobRun) -> some View {
        switch live.status {
        case .running, .queued:
            VStack(spacing: 10) {
                if live.status == .running { ProgressView().controlSize(.small) }
                Text(live.status == .running ? "The result appears here when the agent finishes." : "Waiting for a free agent.").font(Theme.Font.body).foregroundStyle(Theme.mutedForeground)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        case .awaitingApproval:
            PlanApprovalView(run: live)
        case .failed:
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill").font(.scaled(size: 24)).foregroundStyle(Theme.warn).accessibilityHidden(true)
                Text(verbatim: live.error ?? "The job failed.").font(.scaled(size: 13)).multilineTextAlignment(.center).frame(maxWidth: 480)
                HStack {
                    Button("Settings") { state.section = .settings }.buttonStyle(PrimerButtonStyle())
                    Button { rerun(live) } label: { Label("Run again", systemImage: "arrow.clockwise") }.buttonStyle(PrimerButtonStyle(accent: true))
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        case .done:
            if live.isHTML, format == .text, let text = live.text { TextResult(text: text) }
            else if live.isHTML, let html = live.output { WebPreview(html: html) }
            else { PageScroll { MarkdownView(text: live.output ?? "").padding(20).frame(maxWidth: 800, alignment: .leading).frame(maxWidth: .infinity) } }
        }
    }

    /// What this run was given and what it has used, in one line each.
    private func metaStrip(_ r: JobRun) -> some View {
        let budget = state.factoryHasBudgets ? state.factory.perRunUSD : nil
        let end = r.finishedAt ?? .now
        let lanes = Set(r.events.compactMap(\.lane)).sorted()
        return FlowLayout(spacing: 22) {
            meta("Agents", lanes.isEmpty ? "One agent" : lanes.joined(separator: " and ") + ", in parallel")
            if let m = r.model {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Model").font(.scaled(size: 11)).foregroundStyle(Theme.faint)
                    ModelLabel(model: m, size: 13, font: .scaled(size: 12)).foregroundStyle(Theme.dim)
                }
            }
            meta("Cost", (r.costUSD.map { String(format: "$%.2f", $0) } ?? "–") + (budget.map { String(format: " of $%.2f budget", $0) } ?? ""))
            meta("Time", ReplayClock.format(end.timeIntervalSince(r.startedAt)))
            meta("Tools", r.writes ? "Read, search, edit, run checks" : "Read and search only")
            if let b = r.branch { meta("Branch", b) }
        }.padding(.horizontal, 16).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading).background(Theme.inset)
    }
    private func meta(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(k).font(.scaled(size: 11)).foregroundStyle(Theme.faint)
            Text(verbatim: v).font(.scaled(size: 12)).foregroundStyle(Theme.dim).lineLimit(1)
        }
    }

    private func header(_ r: JobRun) -> some View {
        let titleBlock = VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: r.title).font(.scaled(size: 15, weight: .semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            FlowLayout(spacing: 10) {
                if let m = r.model { ModelLabel(model: m, size: 13, font: .scaled(size: 12)) }
                if let c = r.costUSD { Text(verbatim: String(format: "$%.2f", c)).monospacedDigit() }
                ForEach(Array(r.posts.enumerated()), id: \.offset) { _, p in
                    PostedLink(url: state.postLink(p, pr: r.prNumber), label: "Posted \(p.kind)") {
                        Label("\(PostKind(rawValue: p.kind)?.label ?? "Posted " + p.kind) \(p.at.formatted(.relative(presentation: .named)))" + " ↗", systemImage: PostKind(rawValue: p.kind)?.icon ?? "paperplane.fill").foregroundStyle(Theme.good)
                    }
                }
            }.font(.scaled(size: 12)).foregroundStyle(Theme.dim)
        }
        return VStack(alignment: .leading, spacing: 0) {
            // Side by side when there is room; otherwise the buttons wrap onto their own rows under the title.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    titleBlock
                    Spacer(minLength: 8)
                    if r.status == .done { HStack(spacing: 8) { rerunButton(r); actions(r) } }       // a failed run has its own Run again button below
                }
                VStack(alignment: .leading, spacing: 10) {
                    titleBlock
                    if r.status == .done { FlowLayout(spacing: 8) { rerunButton(r); actions(r) } }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
            if let pr = state.prSummary(for: r) { prLine(pr).padding(.horizontal, 16).padding(.bottom, 10) }
        }
    }

    /// Which pull request this is: its title (a link), who wrote it, the branches, and how big it is.
    private func prLine(_ pr: PRSummary) -> some View {
        let title = Text(verbatim: pr.title).font(.scaled(size: 13, weight: .medium)).foregroundStyle(Theme.text)
        let facts = FlowLayout(spacing: 8) {
            Avatar(login: pr.author, size: 16)
            Text(verbatim: pr.author).font(.scaled(size: 12.5)).foregroundStyle(Theme.dim).lineLimit(1)
            BranchRef(name: pr.head)
            Text("into").font(.scaled(size: 12)).foregroundStyle(Theme.faint)
            BranchRef(name: pr.base)
            Text(verbatim: "+\(pr.additions)").foregroundStyle(Theme.good)
            Text(verbatim: "−\(pr.deletions)").foregroundStyle(Theme.bad)
        }.font(.scaled(size: 12.5).monospacedDigit())
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { title.lineLimit(1).opensPR(pr.number, before: { state.fullRun = nil }); Spacer(minLength: 8); facts.fixedSize() }
            VStack(alignment: .leading, spacing: 6) { title.lineLimit(2).fixedSize(horizontal: false, vertical: true).opensPR(pr.number, before: { state.fullRun = nil }); facts }
        }
    }

    @ViewBuilder private func actions(_ r: JobRun) -> some View {
        if r.isHTML {
            if let text = r.text {
                Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string); copied = true
                    Task { try? await Task.sleep(for: .seconds(2)); copied = false } } label: { Label(copied ? "Copied" : "Copy as text", systemImage: copied ? "checkmark" : "doc.on.doc") }.buttonStyle(PrimerButtonStyle())
                if r.prNumber != nil {
                    if r.review != nil { Button { showReviewPost = true } label: { Label("Post review…", systemImage: "text.bubble") }.buttonStyle(PrimerButtonStyle(accent: true)) }
                    else { Button { showTextPost = true } label: { Label("Post to PR…", systemImage: "paperplane") }.buttonStyle(PrimerButtonStyle(accent: true)) }
                }
            }
            Button { open(r) } label: { Label("Open in browser", systemImage: "safari") }.buttonStyle(PrimerButtonStyle())
            Button { savePNG(r) } label: { Label("Save image…", systemImage: "square.and.arrow.down") }.buttonStyle(PrimerButtonStyle())
            if r.prNumber != nil {
                Button { showPreviewPost = true } label: { Label("Post preview…", systemImage: "photo") }.buttonStyle(r.text == nil ? PrimerButtonStyle(accent: true) : PrimerButtonStyle())
            }
        } else {
            Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(r.output ?? "", forType: .string); copied = true
                Task { try? await Task.sleep(for: .seconds(2)); copied = false } } label: { Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") }.buttonStyle(PrimerButtonStyle())
            if r.prNumber != nil {
                Button { showTextPost = true } label: { Label(r.kind == .writeDescription ? "Use as description…" : "Post to PR…", systemImage: "paperplane") }.buttonStyle(PrimerButtonStyle(accent: true))
            }
        }
    }

    /// The PR a run was for, if it is still open. A PR job can't run without it.
    private func pullRequest(for r: JobRun) -> PullRequest? { r.prNumber.flatMap { n in state.pullRequests.first { $0.number == n } } }

    private func rerunButton(_ r: JobRun) -> some View {
        let missing = r.isPRScope && pullRequest(for: r) == nil
        return Button { rerun(r) } label: { Label("Run again", systemImage: "arrow.clockwise") }
            .buttonStyle(PrimerButtonStyle()).disabled(missing || !state.scanProvider.ready)
            .help(missing ? "This pull request isn't open any more" : !state.scanProvider.ready ? "Add an API key in Settings first"
                  : r.status == .done ? "Run it again as a new run. This result is kept." : "Run it again")
    }

    /// Starts a fresh run of the same job. A finished result is kept next to the new one so the two can be compared; a failed run is replaced.
    private func rerun(_ r: JobRun) {
        let pr = pullRequest(for: r)
        if r.status == .failed { state.deleteRun(r.id) }
        state.rerun(r, pr: pr)
    }

    private func open(_ r: JobRun) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("forkhand-\(r.kind.rawValue)-\(r.id.prefix(8)).html")
        try? (r.output ?? "").write(to: url, atomically: true, encoding: .utf8)
        NSWorkspace.shared.open(url)
    }

    private func savePNG(_ r: JobRun) {
        let panel = NSSavePanel(); panel.allowedContentTypes = [.png]; panel.nameFieldStringValue = "\(r.kind.rawValue)-\(r.prNumber.map(String.init) ?? "repo").png"
        guard panel.runModal() == .OK, let url = panel.url, let html = r.output else { return }
        Task { if let png = try? await HTMLCapture.png(html: html) { try? png.write(to: url) } }
    }
}

// MARK: Posting

/// Captures the page as an image, shows it, and posts it to the PR on confirmation.
struct PostPreviewSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let run: JobRun
    @State private var png: Data?
    @State private var failure: String?
    @State private var text = ""
    @State private var error: String?

    var body: some View {
        let busy = state.jobPosting.contains(run.id)
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: "Post a preview on \(Theme.prNumber(run.prNumber ?? 0))").font(.scaled(size: 15, weight: .semibold))
            Text("The page is captured as an image and saved on a branch called forkhand-previews in this repository, then shown in a comment on the pull request. Anyone who can see the repository can see it.")
                .font(.scaled(size: 12.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            Group {
                if let png, let image = NSImage(data: png) {
                    // The page is tall, so it scrolls at a readable width instead of shrinking to a thumbnail.
                    ScrollView {
                        Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: .infinity)
                    }
                    .frame(height: 380).clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
                } else if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn).font(.scaled(size: 12.5))
                } else {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Capturing the page…").foregroundStyle(Theme.dim) }
                }
            }.frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
            Text("Comment text (optional)").font(.scaled(size: 12, weight: .medium)).foregroundStyle(Theme.dim)
            TextEditor(text: $text).font(.scaled(size: 12.5)).scrollContentBackground(.hidden).padding(6).frame(height: 70)
                .background(Theme.inset, in: RoundedRectangle(cornerRadius: 7)).overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.line))
            if let error { Text(verbatim: error).font(.scaled(size: 12.5)).foregroundStyle(Theme.bad).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(PrimerButtonStyle())
                Button {
                    guard let png else { return }
                    Task { error = await state.postPreview(run, png: png, text: text); if error == nil { dismiss() } }
                } label: { if busy { ProgressView().controlSize(.small) } else { Text(verbatim: "Post to \(Theme.prNumber(run.prNumber ?? 0))") } }
                    .buttonStyle(PrimerButtonStyle(accent: true)).disabled(png == nil || busy)
            }
        }
        .padding(16).frame(width: 680)
        .task {
            guard png == nil, let html = run.output else { return }
            do { png = try await HTMLCapture.png(html: html) } catch { failure = error.localizedDescription }
        }
    }
}

/// An editable preview of text that is about to go onto the PR: a review comment, or a new description.
struct PostTextSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let run: JobRun
    @State private var text = ""
    @State private var asComment = false
    @State private var error: String?

    private var isDescription: Bool { run.kind == .writeDescription && !asComment }

    var body: some View {
        let busy = state.jobPosting.contains(run.id)
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: (isDescription ? "Replace the description of " : "Post a comment on ") + Theme.prNumber(run.prNumber ?? 0)).font(.scaled(size: 15, weight: .semibold))
            Text(isDescription ? "This overwrites the current description. Anything not copied here is lost." : "This is written on the pull request from your GitHub account. Edit it first if you like.")
                .font(.scaled(size: 12.5)).foregroundStyle(isDescription ? Theme.warn : Theme.dim).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text).font(.scaled(size: 12.5, design: .monospaced)).scrollContentBackground(.hidden).padding(8).frame(minHeight: 300)
                .background(Theme.inset, in: RoundedRectangle(cornerRadius: 7)).overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.line))
            if run.kind == .writeDescription {
                Toggle("Post as a comment instead", isOn: $asComment).toggleStyle(.switch).controlSize(.small).font(.scaled(size: 12.5))
            }
            if let error { Text(verbatim: error).font(.scaled(size: 12.5)).foregroundStyle(Theme.bad).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(PrimerButtonStyle())
                Button {
                    Task {
                        error = isDescription ? await state.applyJobDescription(run, body: text) : await state.postJobComment(run, body: text)
                        if error == nil { dismiss() }
                    }
                } label: { if busy { ProgressView().controlSize(.small) } else { Text(isDescription ? "Replace description" : "Post comment") } }
                    .buttonStyle(PrimerButtonStyle(accent: !isDescription, danger: isDescription)).disabled(busy || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16).frame(width: 680)
        .onAppear { if text.isEmpty { text = run.text ?? run.output ?? "" } }
    }
}

/// A text result you can read and copy, set in a plain column.
struct TextResult: View {
    let text: String
    var body: some View {
        PageScroll {
            Text(verbatim: text).font(.scaled(size: 12.5, design: .monospaced)).foregroundStyle(Theme.foreground).textSelection(.enabled)
                .padding(20).frame(maxWidth: 860, alignment: .leading).frame(maxWidth: .infinity)
        }
    }
}

// MARK: Rendering

/// The page the agent made, shown live (it loads Tailwind and Mermaid from CDNs, so it needs the network).
struct WebPreview: NSViewRepresentable {
    let html: String
    func makeNSView(context: Context) -> WKWebView {
        let w = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        w.setValue(false, forKey: "drawsBackground")
        w.loadHTMLString(html, baseURL: nil)
        return w
    }
    func updateNSView(_ view: WKWebView, context: Context) {}
}

// MARK: The agent's conversation

/// Everything the agent says and does, in order, live while it runs: its commentary, each file it reads and search it makes,
/// and what comes back. For a review, the two agents are told apart by a label.
struct JobConversationView: View {
    @Environment(AppState.self) private var state
    let run: JobRun
    /// What the run was asked, shown as the first message of the thread.
    var opening: String? = nil
    /// When set, the follow-up messages you and the agent exchange about this run come after its steps, in the same thread.
    var chatKey: String? = nil
    /// For replay: show only what had happened this many seconds into the run.
    var upTo: TimeInterval? = nil
    @State private var expanded: Set<String> = []

    private var events: [JobEvent] { upTo.map { t in run.events.filter { $0.at.timeIntervalSince(run.startedAt) <= t } } ?? run.events }
    private var lanes: [String] { Array(Set(run.events.compactMap(\.lane))).sorted() }

    var body: some View {
        VStack(spacing: 0) {
            if run.status == .running, run.external == nil { liveBar }
            if events.isEmpty && run.status == .running {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Starting the agent…").foregroundStyle(Theme.dim)
                    Text("The first steps appear here as soon as it begins.").font(.scaled(size: 12)).foregroundStyle(Theme.faint)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if Snapshot.active {
                VStack(alignment: .leading, spacing: 0) { openingBubble; rows; resultMessage; followUps }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                ScrollViewReader { proxy in
                    ScrollView { LazyVStack(alignment: .leading, spacing: 0) { openingBubble; rows; resultMessage; followUps; Color.clear.frame(height: 1).id("thread-end") }.padding(.vertical, 6) }
                        .onChange(of: events.count) { _, _ in
                            if run.status == .running || upTo != nil, let last = events.last { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(last.id, anchor: .bottom) } }
                        }
                        // A new message, or the agent starting or finishing a reply, brings the end of the thread into view.
                        .onChange(of: chatKey.map { state.thread($0).messages.count } ?? 0) { _, _ in withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("thread-end", anchor: .bottom) } }
                        .onChange(of: chatKey.flatMap { state.chatBusy[$0] } == nil) { _, _ in proxy.scrollTo("thread-end", anchor: .bottom) }
                        .onAppear { if chatKey.map({ !state.thread($0).messages.isEmpty }) ?? false { proxy.scrollTo("thread-end", anchor: .bottom) } }
                }
            }
        }
    }

    static func clock(_ t: TimeInterval) -> String { String(format: "%d:%02d", Int(max(t, 0)) / 60, Int(max(t, 0)) % 60) }

    private var liveBar: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let secs = Int(ctx.date.timeIntervalSince(run.startedAt))
            let tools = run.events.filter { $0.kind == .tool }.count
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Working").font(.scaled(size: 12.5, weight: .medium))
                Text(verbatim: String(format: "%d:%02d", secs / 60, secs % 60)).font(.scaled(size: 12.5).monospacedDigit()).foregroundStyle(Theme.dim)
                Text(verbatim: "\(tools) tool call\(tools == 1 ? "" : "s")").font(.scaled(size: 12.5)).foregroundStyle(Theme.dim)
                Spacer()
                Text("The page or report is written at the end, so the last step can take a few minutes.").font(.scaled(size: 12)).foregroundStyle(Theme.faint)
            }.padding(.horizontal, 16).frame(height: 32).background(Theme.panel)
        }
    }

    @ViewBuilder private var openingBubble: some View {
        if let opening, upTo == nil {
            HStack {
                Spacer(minLength: 40)
                Text(verbatim: opening).font(Theme.Font.body).foregroundStyle(Theme.foreground)
                    .padding(.horizontal, 12).padding(.vertical, 7).background(Theme.accentFill, in: RoundedRectangle(cornerRadius: Theme.Radius.lg))
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }.padding(.horizontal, 14).padding(.top, 4).padding(.bottom, 8)
        }
    }

    /// The run's answer has its place in the thread, as the agent's message, once the run is done.
    private var answer: String? {
        guard upTo == nil, run.status == .done, let out = run.output, !out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return out
    }

    /// The agent's last words are the answer itself, so that step isn't shown a second time above it.
    private var shownEvents: [JobEvent] {
        guard let out = answer, !run.isHTML, let last = events.last, last.kind == .said else { return events }
        let head = String(last.text.prefix(120))
        return out.contains(head) || JobStream.readable(last.text) != last.text ? Array(events.dropLast()) : events
    }

    /// What the agent answered, in the thread where you asked. A report is a page, so it is named here and shown beside the thread.
    @ViewBuilder private var resultMessage: some View {
        if let out = answer {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Circle().fill(Theme.agent).frame(width: 6, height: 6).accessibilityHidden(true)
                    Text("Agent").font(Theme.Font.micro).foregroundStyle(Theme.mutedForeground)
                    if let m = run.model { ModelLabel(model: m, size: 12).foregroundStyle(Theme.faint) }
                    if let c = run.costUSD { Text(String(format: "$%.2f", c)).font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.faint) }
                    if let t = run.finishedAt { Text(verbatim: t.formatted(date: .omitted, time: .shortened)).font(Theme.Font.mono).foregroundStyle(Theme.faint) }
                }
                if run.isHTML {
                    Text("The report is ready. It is shown beside this thread.").font(.scaled(size: 13)).foregroundStyle(Theme.foreground)
                    Button { state.fullRun = run.id } label: { Label("View it in full", systemImage: "arrow.up.left.and.arrow.down.right") }
                        .buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm))
                } else {
                    MarkdownView(text: out).font(.scaled(size: 13)).textSelection(.enabled)
                    Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(out, forType: .string) } label: { Label("Copy", systemImage: "doc.on.doc") }
                        .buttonStyle(.plain).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading).id("answer")
        } else if upTo == nil, run.status == .failed {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").font(.scaled(size: 12)).foregroundStyle(Theme.warning).padding(.top, 2).accessibilityHidden(true)
                Text(verbatim: run.error ?? "The job failed.").font(.scaled(size: 13)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }.padding(.horizontal, 14).padding(.vertical, 8)
        }
    }

    @ViewBuilder private var followUps: some View {
        if let chatKey, upTo == nil, !state.thread(chatKey).messages.isEmpty || state.chatBusy[chatKey] != nil {
            HStack(spacing: 8) {
                Rectangle().fill(Theme.lineMuted).frame(height: 1)
                Text("Follow-up").font(Theme.Font.caption).foregroundStyle(Theme.faint).fixedSize()
                Rectangle().fill(Theme.lineMuted).frame(height: 1)
            }.padding(.horizontal, 14).padding(.vertical, 8)
            ChatMessages(key: chatKey, subject: { RunChat.subject(run) }, pr: run.prNumber.flatMap { state.pullRequest($0) }, runID: run.id)
                .padding(.horizontal, 14).padding(.bottom, 10)
        }
    }

    @ViewBuilder private var rows: some View {
        ForEach(shownEvents) { e in row(e).id(e.id) }
        // The message being written right now, word by word, until it lands above as a step.
        if upTo == nil, run.status == .running, let live = state.runLive[run.id], !live.text.isEmpty || !live.thinking.isEmpty {
            LiveReplyView(live: live, showSteps: false).padding(.horizontal, 16).padding(.vertical, 5).id("live")
        }
    }

    @ViewBuilder private func row(_ e: JobEvent) -> some View {
        HStack(alignment: .top, spacing: 10) {
            icon(e).frame(width: 18).padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if lanes.count > 1, let lane = e.lane { Text(verbatim: lane).font(.scaled(size: 11, weight: .medium)).foregroundStyle(Theme.accent) }
                    if e.kind == .tool { Text(verbatim: e.title).font(.scaled(size: 12, weight: .semibold)).foregroundStyle(Theme.dim) }
                    Text(verbatim: upTo == nil ? e.at.formatted(date: .omitted, time: .standard) : Self.clock(e.at.timeIntervalSince(run.startedAt))).font(.scaled(size: 11).monospacedDigit()).foregroundStyle(Theme.faint)
                }
                switch e.kind {
                case .started:
                    Text(verbatim: e.text).font(.scaled(size: 12.5)).foregroundStyle(Theme.dim)
                case .said:
                    let plain = JobStream.readable(e.text)
                    if plain != e.text, !expanded.contains(e.id) {
                        // A result written as data is named, not printed; the page it becomes is on the right.
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: plain).font(.scaled(size: 13)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                            Button("Show the data") { expanded.insert(e.id) }.buttonStyle(.plain).font(.scaled(size: 11.5)).foregroundStyle(Theme.accent)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            MarkdownView(text: expanded.contains(e.id) || e.characters == 0 ? e.text : String(e.text.prefix(600)) + (e.text.count > 600 ? "…" : ""))
                                .font(.scaled(size: 13))
                            if e.characters > 0 { Text(verbatim: "\(e.characters) characters").font(.scaled(size: 11.5)).foregroundStyle(Theme.faint) }
                            if e.text.count > 600 { expandButton(e) }
                        }
                    }
                case .thought:
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: expanded.contains(e.id) ? e.text : String(e.text.prefix(280)) + (e.text.count > 280 ? "…" : ""))
                            .font(.scaled(size: 12.5)).italic().foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        if e.text.count > 280 { expandButton(e) }
                    }
                case .partial:
                    EmptyView()
                case .tool:
                    Text(verbatim: e.text).font(.scaled(size: 12.5, design: .monospaced)).foregroundStyle(Theme.text).lineLimit(2).truncationMode(.middle)
                case .toolResult:
                    let open = expanded.contains(e.id)
                    let lines = e.text.split(separator: "\n", omittingEmptySubsequences: false)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: open ? e.text : String(lines.first ?? "").prefix(160) + (lines.count > 1 ? "  …" : ""))
                            .font(.scaled(size: 12, design: .monospaced)).foregroundStyle(e.isError ? Theme.bad : Theme.faint)
                            .lineLimit(open ? nil : 1).textSelection(.enabled)
                        if lines.count > 1 || e.characters > 0 { expandButton(e) }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, e.kind == .toolResult ? 2 : 6).frame(maxWidth: .infinity, alignment: .leading)
        .background(e.kind == .said ? Theme.panel.opacity(0.6) : Color.clear)
    }

    private func expandButton(_ e: JobEvent) -> some View {
        Button(expanded.contains(e.id) ? "Show less" : "Show more") {
            if expanded.contains(e.id) { expanded.remove(e.id) } else { expanded.insert(e.id) }
        }.buttonStyle(.plain).font(.scaled(size: 11.5)).foregroundStyle(Theme.accent)
    }

    @ViewBuilder private func icon(_ e: JobEvent) -> some View {
        switch e.kind {
        case .started: Image(systemName: "play.circle").foregroundStyle(Theme.dim).accessibilityHidden(true)
        case .said: Image(systemName: "sparkle").foregroundStyle(Theme.accent).accessibilityHidden(true)
        case .thought: Image(systemName: "brain").foregroundStyle(Theme.faint).accessibilityHidden(true)
        case .partial: EmptyView()
        case .tool:
            Image(systemName: e.title == "Read" ? "doc.text" : e.title == "Grep" ? "magnifyingglass" : e.title == "Glob" ? "folder" : e.title == "Bash" ? "terminal" : "wrench")
                .foregroundStyle(Theme.dim).accessibilityHidden(true)
        case .toolResult: Image(systemName: "arrow.turn.down.right").foregroundStyle(e.isError ? Theme.bad : Theme.faint).accessibilityHidden(true)
        }
    }
}


enum ReplayClock { static func format(_ t: TimeInterval) -> String { String(format: "%d:%02d", Int(max(t, 0)) / 60, Int(max(t, 0)) % 60) } }

// MARK: Replay

/// Scrubs through a finished run: drag the slider and the conversation shows what had happened by then.
struct ReplayView: View {
    let run: JobRun
    @State private var t: Double = 0
    private var length: Double { max(1, (run.events.last?.at ?? run.finishedAt ?? .now).timeIntervalSince(run.startedAt)) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(ReplayClock.format(t)).font(.scaled(size: 12).monospacedDigit()).foregroundStyle(Theme.dim).frame(width: 40, alignment: .trailing)
                Slider(value: $t, in: 0...length)
                Text(ReplayClock.format(length)).font(.scaled(size: 12).monospacedDigit()).foregroundStyle(Theme.faint).frame(width: 40, alignment: .leading)
            }.padding(.horizontal, 16).frame(height: 36).background(Theme.panel)
            Rectangle().fill(Theme.line).frame(height: 1)
            JobConversationView(run: run, upTo: t)
        }
        .onAppear { t = length }
    }
}

// MARK: Plan approval

/// The agent's plan, ready for a decision. Nothing is written until it is approved; the plan can be edited first.
struct PlanApprovalView: View {
    @Environment(AppState.self) private var state
    let run: JobRun
    @State private var plan = ""
    @State private var loaded = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "hand.raised.fill").foregroundStyle(Theme.warn).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Approve the plan").font(.scaled(size: 13.5, weight: .semibold))
                    Text("No code is written until you approve. Edit the plan if it needs changing; the agent will follow your version.").font(.scaled(size: 12)).foregroundStyle(Theme.dim)
                }
                Spacer()
                Button("Decline") { state.rejectPlan(run.id) }.buttonStyle(PrimerButtonStyle())
                Button { state.approvePlan(run.id, plan: plan) } label: { Label("Approve and run", systemImage: "checkmark") }.buttonStyle(PrimerButtonStyle(accent: true))
            }.padding(.horizontal, 16).padding(.vertical, 8).background(Theme.panel)
            Rectangle().fill(Theme.line).frame(height: 1)
            TextEditor(text: $plan).font(.scaled(size: 13, design: .monospaced)).scrollContentBackground(.hidden).padding(10).background(Theme.inset)
        }
        .onAppear { if !loaded { plan = run.output ?? ""; loaded = true } }
    }
}
