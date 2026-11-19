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
            HStack(spacing: 0) {
                if sidebarVisible {
                    SidebarView()
                        .frame(width: CGFloat(sidebarWidth))
                        .background(Theme.panel)
                    ResizeHandle(width: $sidebarWidth, range: 200...380, direction: 1, reset: 250)
                }
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.bg)
            }
        }
        .background(Theme.bg)
        .background(WindowConfigurator())
        .ignoresSafeArea(.container, edges: .top)      // the custom top bar sits where the title bar was
        .tint(Theme.accentEmphasis)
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

    @ViewBuilder private var detail: some View {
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
            case .inbox: InboxView()
            case .history: HistoryView()
            case .changes: ChangesView()
            case .stacks: StacksView()
            case .owners: OwnersView()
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
    @State private var closedRemotes: Set<String> = []

    private func matches(_ b: Branch) -> Bool { filter.isEmpty || b.name.localizedCaseInsensitiveContains(filter) }

    var body: some View {
        let locals = state.branches.filter { !$0.isRemote && matches($0) }
        let remotes = Dictionary(grouping: state.branches.filter { $0.isRemote && matches($0) }) {
            $0.name.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
        }
        VStack(spacing: 0) {
            filterField.padding(.horizontal, 10).padding(.vertical, 10)
            SnapScroll(spacing: 1) {
                ForEach(Section.allCases.filter { $0 != .settings }) { navRow($0) }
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
            navRow(.settings).padding(.vertical, 4)
        }
    }

    // MARK: pieces

    private var filterField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Theme.faint)
            TextField("Filter branches", text: $filter).textFieldStyle(.plain).font(.system(size: 13))
            if !filter.isEmpty {
                Button { filter = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(Theme.faint)
            }
        }
        .padding(.horizontal, 10).frame(height: 30)
        .background(Theme.inset, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
    }

    private var divider: some View {
        Rectangle().fill(Theme.lineMuted).frame(height: 1).padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func navRow(_ s: Section) -> some View {
        let selected = state.section == s
        let n = badge(s)
        return Button { state.section = s } label: {
            HStack(spacing: 10) {
                Image(systemName: s.icon).font(.system(size: 13)).frame(width: 18)
                    .foregroundStyle(selected ? Theme.text : Theme.dim)
                Text(s.rawValue).font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.text : Theme.dim)
                Spacer(minLength: 0)
                if n > 0 { Counter(n: n) }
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
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.faint)
                    .rotationEffect(.degrees(open.wrappedValue ? 90 : 0)).frame(width: 12)
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.dim)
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
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.faint)
                    .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 10)
                Image(systemName: "cloud").font(.system(size: 12)).foregroundStyle(Theme.dim)
                Text(verbatim: remote).font(.system(size: 13)).foregroundStyle(Theme.text)
                Spacer()
                Text(verbatim: String(count)).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.faint)
            }
            .padding(.horizontal, 8).frame(height: 28).actionRow().contentShape(Rectangle())
        }.buttonStyle(.plain).padding(.horizontal, 8).padding(.leading, 6)
    }

    private func branchRow(_ b: Branch) -> some View {
        HStack(spacing: 8) {
            Image(systemName: b.isCurrent ? "checkmark" : "arrow.triangle.branch")
                .font(.system(size: 11, weight: b.isCurrent ? .bold : .regular))
                .foregroundStyle(b.isCurrent ? Theme.good : Theme.faint).frame(width: 16)
            Text(verbatim: b.name).font(.system(size: 13, weight: b.isCurrent ? .semibold : .regular))
                .foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            if b.isCurrent && (state.ahead > 0 || state.behind > 0) {
                Text(verbatim: [state.ahead > 0 ? "↑\(state.ahead)" : nil, state.behind > 0 ? "↓\(state.behind)" : nil]
                        .compactMap { $0 }.joined(separator: " "))
                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.dim)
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
            Image(systemName: "arrow.triangle.branch").font(.system(size: 11)).foregroundStyle(Theme.faint).frame(width: 16)
            Text(verbatim: String(b.name.dropFirst(remote.count + 1))).font(.system(size: 13))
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
        case .inbox: state.inboxItems.filter { $0.kind.isPullRequest }.count
        case .changes: state.changes.count
        case .stacks: state.stacks.filter(\.isStacked).count
        case .owners: Set(state.pullRequests.map(\.author)).count
        case .agents: state.fleet.filter { state.fleetStatus($0) == .running }.count
        default: 0
        }
    }
}
