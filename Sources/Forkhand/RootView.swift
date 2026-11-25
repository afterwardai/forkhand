import SwiftUI
import ForkhandCore

struct RootView: View {
    @Environment(AppState.self) private var state
    @AppStorage("sidebarVisible") private var sidebarVisible = true
    @AppStorage("sidebarWidth") private var sidebarWidth = 250.0

    var body: some View {
        @Bindable var state = state
        VStack(spacing: 0) {
            TopBar(sidebarVisible: $sidebarVisible)
            // Two islands, the sidebar and the page, float on the canvas with a gap between them.
            HStack(spacing: 0) {
                if sidebarVisible {
                    SidebarView()
                        .frame(width: CGFloat(sidebarWidth))
                        .background(Theme.bg)
                        .island()
                    ResizeHandle(width: $sidebarWidth, range: 200...380, direction: 1, reset: 250, gap: Theme.islandGap)
                }
                VStack(spacing: 0) {
                    // The path is shown once you have opened something from a page; on its own a sidebar page needs no breadcrumb.
                    if state.trail.steps.count > 1 { TrailBar() }
                    Group {
                        // A view (a pull request or a run opened as a page) sits over the sidebar's page until you leave it.
                        if let view = state.drawers.first(where: { $0.id == state.activeView }) { ViewPage(item: view).id(view.id) } else { detail }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.bg)
                .island()
            }
            .padding(.horizontal, Theme.islandGap).padding(.bottom, Theme.islandGap)
        }
        .background(Theme.canvas)
        .sheet(isPresented: $state.showJobEditor) { JobEditorSheet() }
        .sheet(item: $state.startPreview) { StartPreviewSheet(request: $0) }
        .sheet(isPresented: $state.showShortcuts) { ShortcutsSheet() }
        .overlay(alignment: .bottomTrailing) { ToasterView() }
        .overlay { if let r = state.fullReview, let pr = state.pullRequest(r.pr) { CodeReviewOverlay(pr: pr).transition(.opacity) } }
        .overlay { if let id = state.fullRun, let run = state.jobRun(id) { JobResultView(run: run, full: true).id(id).background(Theme.background).transition(.opacity) } }
        .overlay { if state.showCommand { CommandPalette().transition(.opacity) } }
        .animation(.easeOut(duration: 0.12), value: state.showCommand)
        .background(WindowConfigurator())
        .background(startupHook)
        .ignoresSafeArea(.container, edges: .top)      // the custom top bar sits where the title bar was
        .tint(Theme.accentEmphasis)
        .id("\(state.textScale) \(state.theme.rawValue)")
        .alert("New branch", isPresented: $state.showNewBranch) {
            TextField("Branch name", text: $state.newBranchName)
            Button("Create") { Task { await state.createBranch(state.newBranchName) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Created from the current commit and checked out.")
        }
        .sheet(item: $state.failure) { f in
            FailureSheet(failure: f, currentPath: state.repo?.url.path,
                         openWorktree: { path in Task { await state.openWorktree(path: path) } }) { state.failure = nil }
        }
    }

    @ViewBuilder private var detail: some View { content.task(id: state.repo?.url.path ?? "") { state.loadJobs() } }
    private var startupHook: some View { Color.clear.task { try? await Task.sleep(for: .seconds(2)); WebWarmup.start(); await Bench.run(state) } }

    @ViewBuilder private var content: some View {
        if state.section == .settings {
            SettingsView()
        } else if state.repo == nil {
            ContentUnavailableView {
                Label("Open a repository", systemImage: "folder.badge.plus")
            } description: {
                Text("Choose a folder that contains a git repository.")
            } actions: {
                Button("Open Repository…") { state.pickRepository() }.buttonStyle(PrimerButtonStyle(accent: true))
            }
        } else {
            switch state.section {
            case .mission: MissionControlView()
            case .decide: DecideView()
            case .pipeline: PipelineView()
            case .wiki: WikiView()
            case .readiness: ReadinessView()
            case .insights: InsightsView()
            case .factory: FactoryView()
            case .inbox: InboxView()
            case .history: HistoryView()
            case .changes: ChangesView()
            case .owners: PullRequestsView()
            case .agents: AgentsPage()
            case .worktrees: AgentsView()
            case .activity: ActivityView()
            case .jobs: AgentsPage()
            case .settings: SettingsView()
            }
        }
    }
}

// MARK: Sidebar (flat, built from the same Primer pieces as the pages)

struct SidebarView: View {
    @Environment(AppState.self) private var state
    @State private var repoOpen = true

    var body: some View {
        VStack(spacing: 0) {
            jumpField.padding(.horizontal, 10).padding(.vertical, 10)
            SnapScroll(spacing: 1) {
                GroupLabel(text: "Work")
                ForEach(Section.top) { navRow($0) }
                GroupLabel(text: "Team")
                navRow(.agents)
                listenersRow
                repositoryHeader
                if repoOpen || Section.repository.contains(state.section) { ForEach(Section.repository) { navRow($0).padding(.leading, 10) } }
                GroupLabel(text: "Insight")
                ForEach(Section.knowledge) { navRow($0) }
            }
            Rectangle().fill(Theme.lineMuted).frame(height: 1)
            VStack(spacing: 1) { branchesRow; navRow(.factory); navRow(.settings) }.padding(.vertical, 4)
        }
    }

    // MARK: pieces

    private var jumpField: some View {
        Button { state.showCommand = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "command").font(.scaled(size: 11)).foregroundStyle(Theme.mutedForeground).accessibilityHidden(true)
                Text("Jump to…").font(Theme.Font.body).foregroundStyle(Theme.mutedForeground)
                Spacer(minLength: 0)
                Kbd(keys: "⌘K")
            }
            .padding(.horizontal, 10).frame(height: Theme.Control.md)
            .background(Theme.secondary, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.border))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).help("Go to a page or run a job (⌘K)")
    }

    private var repositoryHeader: some View {
        Button { repoOpen.toggle() } label: {
            HStack(spacing: 5) {
                Text("Repository").font(Theme.Font.micro).foregroundStyle(Theme.faint)
                Image(systemName: "chevron.right").font(.scaled(size: 8, weight: .bold)).rotationEffect(.degrees(repoOpen ? 90 : 0)).foregroundStyle(Theme.faint).accessibilityHidden(true)
                Spacer(minLength: 0)
            }.padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 5).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    /// The branch list is not a page of its own to scroll past every time: one row, and ⌘B.
    private var branchesRow: some View {
        Button { state.showBranches = true } label: {
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.branch").font(.scaled(size: 13)).frame(width: 18).accessibilityHidden(true).foregroundStyle(Theme.dim)
                Text("Branches").font(.scaled(size: 13)).foregroundStyle(Theme.dim)
                Spacer(minLength: 0)
                Text(verbatim: state.branches.count.formatted()).font(.scaled(size: 11.5).monospacedDigit()).foregroundStyle(Theme.faint)
            }
            .padding(.horizontal, 8).frame(height: 29).actionRow().contentShape(Rectangle())
        }
        .buttonStyle(.plain).padding(.horizontal, 8).disabled(state.repo == nil)
        .help("Search branches (⌘B)")
    }

    /// Listeners are a tab of Agents, and a place of their own in the sidebar: they are how events start agents.
    private var listenersRow: some View {
        let selected = state.section == .agents && state.agentsTab == "listeners"
        let n = state.listeners.filter(\.enabled).count
        return Button { state.agentsTab = "listeners"; state.section = .agents } label: {
            HStack(spacing: 10) {
                Image(systemName: "waveform.path.ecg").font(.scaled(size: 13)).frame(width: 18).accessibilityHidden(true).foregroundStyle(selected ? Theme.text : Theme.dim)
                Text("Listeners").font(.scaled(size: 13, weight: selected ? .medium : .regular)).foregroundStyle(selected ? Theme.text : Theme.dim)
                Spacer(minLength: 0)
                if n > 0 { NavBadge(n: n, tone: .neutral) }
            }
            .padding(.horizontal, 8).frame(height: 29).actionRow(selected: selected).contentShape(Rectangle())
        }.buttonStyle(.plain).padding(.horizontal, 8)
    }

    private func navRow(_ s: Section) -> some View {
        let onListeners = state.section == .agents && state.agentsTab == "listeners"
        let selected = (state.section == s || (s == .agents && state.section == .jobs)) && !(s == .agents && onListeners)
        let n = badge(s)
        return Button { state.section = s } label: {
            HStack(spacing: 10) {
                Image(systemName: s.icon).font(.scaled(size: 13)).frame(width: 18).accessibilityHidden(true)
                    .foregroundStyle(selected ? Theme.text : Theme.dim)
                Text(s.rawValue).font(.scaled(size: 13, weight: selected ? .medium : .regular))
                    .foregroundStyle(selected ? Theme.text : Theme.dim)
                Spacer(minLength: 0)
                if n > 0 { NavBadge(n: n, tone: s == .mission || s == .inbox ? .warn : s == .agents ? .agent : .neutral) }
            }
            .padding(.horizontal, 8).frame(height: 29)
            .actionRow(selected: selected)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).padding(.horizontal, 8)
    }

    private func badge(_ s: Section) -> Int {
        switch s {
        case .mission: NeedsYou.rank(state.inboxItems, risk: state.prRisks.mapValues(\.tier)).count
        case .decide: state.decisions.count
        case .pipeline: state.pullRequests.count
        case .insights, .wiki, .readiness, .factory: 0
        case .inbox: state.inboxItems.filter { $0.kind.isPullRequest }.count
        case .jobs, .agents: RunLedger.running(state.jobRuns).count
        case .changes: state.changes.count
        case .worktrees: state.fleet.filter { state.fleetStatus($0) == .running }.count
        default: 0
        }
    }
}
