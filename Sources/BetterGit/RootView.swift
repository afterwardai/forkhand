import SwiftUI
import BetterGitCore

struct RootView: View {
    @Environment(AppState.self) private var state
    @AppStorage("sidebarVisible") private var sidebarVisible = true
    @AppStorage("sidebarWidth") private var sidebarWidth = 250.0

    var body: some View {
        @Bindable var state = state
        VStack(spacing: 0) {
            TopBar(sidebarVisible: $sidebarVisible)
            Rectangle().fill(Theme.line).frame(height: 1)
            GeometryReader { geo in
                let open = !state.drawers.isEmpty && !state.drawerHidden
                let inset = open && state.drawerDocked
                    ? DrawerStack.layout(width: geo.size.width, panels: state.drawers.count, wanted: state.drawerTotal, docked: true, sidebar: sidebarVisible ? CGFloat(sidebarWidth) : 0).total : 0
                ZStack(alignment: .trailing) {
                    HStack(spacing: 0) {
                        if sidebarVisible {
                            SidebarView()
                                .frame(width: CGFloat(sidebarWidth))
                                .background(Theme.sidebar)
                            ResizeHandle(width: $sidebarWidth, range: 200...380, direction: 1, reset: 250)
                        }
                        detail
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Theme.bg)
                    }
                    .padding(.trailing, inset)
                    if !state.drawers.isEmpty {
                        DrawerStack().offset(x: state.drawerHidden ? geo.size.width : 0).transition(.move(edge: .trailing))
                        if state.drawerHidden { DrawerTab() }
                    }
                }
                .animation(.snappy(duration: 0.22), value: inset)
            }
        }
        .background(Theme.bg)
        .sheet(isPresented: $state.showJobEditor) { JobEditorSheet() }
        .overlay(alignment: .bottomTrailing) { ToasterView() }
        .overlay { if let r = state.fullReview, let pr = state.pullRequest(r.pr) { CodeReviewOverlay(pr: pr).transition(.opacity) } }
        .overlay { if state.showCommand { CommandPalette().transition(.opacity) } }
        .animation(.easeOut(duration: 0.12), value: state.showCommand)
        .background(WindowConfigurator())
        .ignoresSafeArea(.container, edges: .top)      // the custom top bar sits where the title bar was
        .tint(Theme.accentEmphasis)
        .id(state.textScale)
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
            case .pipeline: PipelineView()
            case .wiki: WikiView()
            case .readiness: ReadinessView()
            case .insights: InsightsView()
            case .factory: FactoryView()
            case .inbox: InboxView()
            case .history: HistoryView()
            case .changes: ChangesView()
            case .owners: PullRequestsView()
            case .agents: AgentsView()
            case .activity: ActivityView()
            case .jobs: JobsView()
            case .settings: SettingsView()
            }
        }
    }
}

// MARK: Sidebar (flat, built from the same Primer pieces as the pages)

struct SidebarView: View {
    @Environment(AppState.self) private var state
    @State private var filter = ""
    @State private var localOpen = true
    @State private var remoteOpen = true
    @State private var repoOpen = true
    @State private var closedRemotes: Set<String> = []

    private func matches(_ b: Branch) -> Bool { filter.isEmpty || b.name.localizedCaseInsensitiveContains(filter) }

    var body: some View {
        let locals = state.branches.filter { !$0.isRemote && matches($0) }
        let remotes = Dictionary(grouping: state.branches.filter { $0.isRemote && matches($0) }) {
            $0.name.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
        }
        VStack(spacing: 0) {
            jumpField.padding(.horizontal, 10).padding(.top, 10)
            filterField.padding(.horizontal, 10).padding(.vertical, 8)
            SnapScroll(spacing: 1) {
                ForEach(Section.top) { navRow($0) }
                repositoryHeader
                if repoOpen || Section.repository.contains(state.section) { ForEach(Section.repository) { navRow($0).padding(.leading, 10) } }
                GroupLabel(text: "Insight")
                ForEach(Section.knowledge) { navRow($0) }
                divider

                sectionHeader("Local", count: locals.count, open: $localOpen)
                if localOpen { ForEach(locals) { branchRow($0) } }

                sectionHeader("Remote", count: remotes.values.reduce(0) { $0 + $1.count }, open: $remoteOpen)
                if remoteOpen {
                    ForEach(remotes.keys.sorted(), id: \.self) { remote in
                        remoteHeader(remote, count: remotes[remote]?.count ?? 0)
                        if !closedRemotes.contains(remote) {
                            ForEach(remotes[remote] ?? []) { b in remoteRow(b, remote: remote) }
                        }
                    }
                }
            }
            Rectangle().fill(Theme.lineMuted).frame(height: 1)
            VStack(spacing: 1) { navRow(.factory); navRow(.settings) }.padding(.vertical, 4)
        }
    }

    // MARK: pieces

    private var jumpField: some View {
        Button { state.showCommand = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "command").font(.scaled(size: 11)).foregroundStyle(Theme.mutedForeground)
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

    private var filterField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.scaled(size: 12)).foregroundStyle(Theme.faint)
            TextField("Filter branches", text: $filter).textFieldStyle(.plain).font(.scaled(size: 13))
            if !filter.isEmpty {
                Button { filter = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(Theme.faint)
            }
        }
        .padding(.horizontal, 10).frame(height: 30)
        .background(Theme.inset, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
    }

    private var repositoryHeader: some View {
        Button { repoOpen.toggle() } label: {
            HStack(spacing: 5) {
                Text("REPOSITORY").font(Theme.Font.group).tracking(0.9).foregroundStyle(Theme.faint)
                Image(systemName: "chevron.right").font(.scaled(size: 8, weight: .bold)).rotationEffect(.degrees(repoOpen ? 90 : 0)).foregroundStyle(Theme.faint)
                Spacer(minLength: 0)
            }.padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 5).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var divider: some View {
        Rectangle().fill(Theme.lineMuted).frame(height: 1).padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func navRow(_ s: Section) -> some View {
        let selected = state.section == s
        let n = badge(s)
        return Button { state.section = s } label: {
            HStack(spacing: 10) {
                Image(systemName: s.icon).font(.scaled(size: 13)).frame(width: 18)
                    .foregroundStyle(selected ? Theme.text : Theme.dim)
                Text(s.rawValue).font(.scaled(size: 13, weight: selected ? .medium : .regular))
                    .foregroundStyle(selected ? Theme.text : Theme.dim)
                Spacer(minLength: 0)
                if n > 0 { NavBadge(n: n, tone: s == .mission || s == .inbox ? .warn : s == .jobs ? .agent : .neutral) }
            }
            .padding(.horizontal, 8).frame(height: 32)
            .actionRow(selected: selected)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).padding(.horizontal, 8)
    }

    private func sectionHeader(_ title: String, count: Int, open: Binding<Bool>) -> some View {
        Button { withAnimation(.snappy(duration: 0.18)) { open.wrappedValue.toggle() } } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right").font(.scaled(size: 9, weight: .bold)).foregroundStyle(Theme.faint)
                    .rotationEffect(.degrees(open.wrappedValue ? 90 : 0)).frame(width: 12)
                Text(title).font(.scaled(size: 12, weight: .semibold)).foregroundStyle(Theme.dim)
                Spacer()
                Counter(n: count)
            }
            .padding(.horizontal, 14).frame(height: 30).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func remoteHeader(_ remote: String, count: Int) -> some View {
        let open = !closedRemotes.contains(remote)
        return Button {
            if open { closedRemotes.insert(remote) } else { closedRemotes.remove(remote) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right").font(.scaled(size: 8, weight: .bold)).foregroundStyle(Theme.faint)
                    .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 10)
                Image(systemName: "cloud").font(.scaled(size: 12)).foregroundStyle(Theme.dim)
                Text(verbatim: remote).font(.scaled(size: 13)).foregroundStyle(Theme.text)
                Spacer()
                Text(verbatim: String(count)).font(.scaled(size: 11.5).monospacedDigit()).foregroundStyle(Theme.faint)
            }
            .padding(.horizontal, 8).frame(height: 28).actionRow().contentShape(Rectangle())
        }.buttonStyle(.plain).padding(.horizontal, 8).padding(.leading, 6)
    }

    private func branchRow(_ b: Branch) -> some View {
        HStack(spacing: 8) {
            Image(systemName: b.isCurrent ? "checkmark" : "arrow.triangle.branch")
                .font(.scaled(size: 11, weight: b.isCurrent ? .bold : .regular))
                .foregroundStyle(b.isCurrent ? Theme.good : Theme.faint).frame(width: 16)
            Text(verbatim: b.name).font(.scaled(size: 13, weight: b.isCurrent ? .semibold : .regular))
                .foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            if b.isCurrent && (state.ahead > 0 || state.behind > 0) {
                Text(verbatim: [state.ahead > 0 ? "↑\(state.ahead)" : nil, state.behind > 0 ? "↓\(state.behind)" : nil]
                        .compactMap { $0 }.joined(separator: " "))
                    .font(.scaled(size: 11).monospacedDigit()).foregroundStyle(Theme.dim)
            }
        }
        .padding(.horizontal, 8).frame(height: 28).actionRow()
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
        .onTapGesture { Task { await state.jump(to: b) } }
        .simultaneousGesture(TapGesture(count: 2).onEnded { Task { await state.checkout(b) } })
        .contextMenu { Button("Check out") { Task { await state.checkout(b) } } }
    }

    private func remoteRow(_ b: Branch, remote: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.branch").font(.scaled(size: 11)).foregroundStyle(Theme.faint).frame(width: 16)
            Text(verbatim: String(b.name.dropFirst(remote.count + 1))).font(.scaled(size: 13))
                .foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8).frame(height: 28).actionRow()
        .padding(.horizontal, 8).padding(.leading, 18)
        .contentShape(Rectangle())
        .onTapGesture { Task { await state.jump(to: b) } }
        .contextMenu { Button("Check out") { Task { await state.checkout(b) } } }
    }

    private func badge(_ s: Section) -> Int {
        switch s {
        case .mission: NeedsYou.rank(state.inboxItems, risk: state.prRisks.mapValues(\.tier)).count
        case .pipeline: state.pullRequests.count
        case .insights, .wiki, .readiness, .factory: 0
        case .inbox: state.inboxItems.filter { $0.kind.isPullRequest }.count
        case .jobs: RunLedger.running(state.jobRuns).count
        case .changes: state.changes.count
        case .agents: state.fleet.filter { state.fleetStatus($0) == .running }.count
        default: 0
        }
    }
}

/// What is left on the edge when the drawer is hidden: one click brings it back.
private struct DrawerTab: View {
    @Environment(AppState.self) private var state
    var body: some View {
        Button { state.toggleDrawer() } label: {
            VStack(spacing: 6) {
                Image(systemName: "sidebar.right").font(.scaled(size: 12, weight: .semibold))
                Text("\(state.drawers.count)").font(Theme.Font.mono.monospacedDigit())
            }
            .foregroundStyle(Theme.foreground).padding(.vertical, 12).padding(.horizontal, 7)
            .background(Theme.card, in: UnevenRoundedRectangle(topLeadingRadius: 8, bottomLeadingRadius: 8))
            .overlay(UnevenRoundedRectangle(topLeadingRadius: 8, bottomLeadingRadius: 8).strokeBorder(Theme.border))
        }
        .buttonStyle(.plain).help("Show the drawer (⌘\\)").frame(maxHeight: .infinity, alignment: .center)
    }
}
