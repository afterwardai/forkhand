import SwiftUI
import ForkhandCore

// MARK: Toasts

/// Toasts confirm an action that finished somewhere the person may not be looking. Bottom right, popover surface, at most three.
struct ToasterView: View {
    @Environment(AppState.self) private var state
    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            ForEach(state.toasts) { t in
                HStack(alignment: .top, spacing: 10) {
                    icon(t.kind).padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.title).font(Theme.Font.bodyStrong)
                        if let d = t.detail { Text(d).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true) }
                    }
                    Spacer(minLength: 8)
                    if let undo = t.undo {
                        Button("Undo") { state.dismissToast(t.id); undo() }.buttonStyle(.plain).font(Theme.Font.bodyStrong).foregroundStyle(Theme.accent)
                    }
                    Button { state.dismissToast(t.id) } label: { Image(systemName: "xmark").font(.scaled(size: 10, weight: .medium)).accessibilityLabel("Dismiss") }
                        .buttonStyle(.plain).foregroundStyle(Theme.faint).help("Dismiss")
                }
                .padding(10).frame(width: 360, alignment: .leading)
                .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.lg))
                .onTapGesture { if let go = t.open { state.dismissToast(t.id); go() } }
                .help(t.open == nil ? "" : "Open")
                .background(Theme.popover, in: RoundedRectangle(cornerRadius: Theme.Radius.lg))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg).strokeBorder(Theme.border))
                .shadow(color: .black.opacity(0.5), radius: 14, y: 6)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .padding(13).animation(.snappy(duration: 0.2), value: state.toasts.map(\.id))
        .allowsHitTesting(!state.toasts.isEmpty)
    }

    @ViewBuilder private func icon(_ k: AppToast.Kind) -> some View {
        switch k {
        case .success: Image(systemName: "checkmark.circle").foregroundStyle(Theme.success).accessibilityLabel("Success")
        case .info: Image(systemName: "info.circle").foregroundStyle(Theme.info).accessibilityLabel("Info")
        case .warning: Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.warning).accessibilityLabel("Warning")
        case .error: Image(systemName: "xmark.octagon").foregroundStyle(Theme.danger).accessibilityLabel("Error")
        case .loading: ProgressView().controlSize(.small).tint(Theme.agent)
        }
    }
}

// MARK: Command palette

private struct PaletteItem: Identifiable {
    let id: String
    let group: String
    let title: String
    let icon: String
    var shortcut: String? = nil
    let run: @MainActor (AppState) -> Void
}

/// Command-K from anywhere: go to a page, run a job on a pull request, open Settings. Type to filter; Up and Down move; Return runs; Escape closes.
struct CommandPalette: View {
    @Environment(AppState.self) private var state
    @State private var query = ""
    @State private var index = 0
    @FocusState private var focused: Bool

    private var items: [PaletteItem] {
        var all: [PaletteItem] = []
        for (i, s) in Section.allCases.enumerated() {
            all.append(PaletteItem(id: "go-\(s.rawValue)", group: "Go to", title: s.rawValue, icon: s.icon, shortcut: i < 9 ? "⌘\(i + 1)" : nil) { $0.section = s })
        }
        let prs = state.pullRequests.sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }.prefix(40)
        for pr in prs {
            all.append(PaletteItem(id: "open-\(pr.number)", group: "Pull requests", title: "Open \(Theme.prNumber(pr.number)) \(pr.title.prefix(56))", icon: "arrow.triangle.pull") { $0.openPR(pr.number, force: true) })
        }
        for pr in prs {
            for choice in state.jobChoices(pullRequest: true).filter({ !$0.writes }) {
                all.append(PaletteItem(id: "run-\(choice.id)-\(pr.number)", group: "Run", title: "\(choice.title) \(Theme.prNumber(pr.number)) \(pr.title.prefix(48))", icon: choice.icon) { st in
                    st.run(choice, pr: pr); st.section = .jobs })
            }
        }
        all.append(PaletteItem(id: "jobs-editor", group: "Run", title: "Customize agent jobs…", icon: "slider.horizontal.3") { $0.showJobEditor = true })
        all.append(PaletteItem(id: "do-branches", group: "Do", title: "Search branches", icon: "arrow.triangle.branch", shortcut: "⌘B") { $0.showBranches = true })
        if !state.launchHeld.isEmpty {
            let n = state.launchHeld.count
            all.append(PaletteItem(id: "do-resume", group: "Do", title: "Resume \(n) held step\(n == 1 ? "" : "s")", icon: "play.circle") { st in st.resumeHeld(); st.toast(.success, "Resumed \(n) step\(n == 1 ? "" : "s")") })
        }
        all.append(PaletteItem(id: "do-shortcuts", group: "Do", title: "Keyboard shortcuts", icon: "keyboard", shortcut: "?") { $0.showShortcuts = true })
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if let link = PRLinkParser.parse(query) {
            all.insert(PaletteItem(id: "link-\(link.number)", group: "Pull requests", title: "Open pull request \(Theme.prNumber(link.number))" + (link.slug.map { " in \($0)" } ?? ""), icon: "link") { st in Task { await st.openPullRequest(link) } }, at: 0)
            return [all[0]]
        }
        let filtered = q.isEmpty ? Array(all.filter { $0.group == "Go to" || $0.group == "Do" || $0.id == "jobs-editor" }) : all.filter { $0.title.lowercased().contains(q) }
        return Array(filtered.prefix(12))
    }

    var body: some View {
        let list = items
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea().onTapGesture { state.showCommand = false }
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.scaled(size: 13)).foregroundStyle(Theme.mutedForeground).accessibilityHidden(true)
                    TextField("Paste a pull request link, or type a command or page…", text: $query).textFieldStyle(.plain).font(.scaled(size: 14)).focused($focused)
                        .onSubmit { run(list) }
                    Kbd(keys: "esc")
                }.padding(.horizontal, 14).frame(height: Theme.Control.lg + 8)
                Rectangle().fill(Theme.border).frame(height: 1)
                if list.isEmpty {
                    Text("No match. Try a PR number or the name of a page.").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).padding(16).frame(maxWidth: .infinity)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(list.enumerated()), id: \.element.id) { i, item in
                            if i == 0 || list[i - 1].group != item.group {
                                Text(item.group).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).padding(.horizontal, 10).padding(.top, i == 0 ? 2 : 10).padding(.bottom, 4)
                            }
                            row(item, active: i == index).onTapGesture { index = i; run(list) }
                        }
                    }.padding(6)
                }
            }
            .frame(width: 540)
            .background(Theme.popover, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.xl).strokeBorder(Theme.border))
            .shadow(color: .black.opacity(0.6), radius: 28, y: 14)
            .frame(maxHeight: .infinity, alignment: .top).padding(.top, 90)
        }
        .onAppear { focused = true; index = 0 }
        .onChange(of: query) { _, v in
            index = 0
            // A whole GitHub link pasted in opens straight away.
            if let link = PRLinkParser.parse(v), link.isURL { state.showCommand = false; Task { await state.openPullRequest(link) } }
        }
        .onKeyPress(.downArrow) { index = min(index + 1, max(list.count - 1, 0)); return .handled }
        .onKeyPress(.upArrow) { index = max(index - 1, 0); return .handled }
        .onKeyPress(.escape) { state.showCommand = false; return .handled }
    }

    private func row(_ item: PaletteItem, active: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.icon).font(.scaled(size: 12)).foregroundStyle(Theme.mutedForeground).frame(width: 16).accessibilityHidden(true)
            Text(item.title).font(Theme.Font.body).lineLimit(1)
            Spacer(minLength: 8)
            if let k = item.shortcut { Kbd(keys: k) }
        }
        .padding(.horizontal, 8).frame(height: 29).background(active ? Theme.accentFill : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.md)).contentShape(Rectangle())
    }

    private func run(_ list: [PaletteItem]) {
        guard list.indices.contains(index) else { return }
        let item = list[index]
        state.showCommand = false
        item.run(state)
    }
}


// MARK: Notification bell

/// The bell in the top bar: what toasts said recently, newest first. Clicking one goes to what it is about.
struct NotificationsButton: View {
    @Environment(AppState.self) private var state
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            Image(systemName: state.unreadNotifications > 0 ? "bell.badge" : "bell").font(.scaled(size: 14, weight: .medium))
                .symbolRenderingMode(state.unreadNotifications > 0 ? .palette : .monochrome)
                .foregroundStyle(state.unreadNotifications > 0 ? Theme.agent : Theme.mutedForeground, Theme.mutedForeground)
                .padding(.horizontal, 12).frame(maxHeight: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(ChromeButtonStyle()).help("Notifications")
        .accessibilityLabel("Notifications").accessibilityValue(state.unreadNotifications > 0 ? "\(state.unreadNotifications) unread" : "")
        .popover(isPresented: $open, arrowEdge: .bottom) { list }
        .onChange(of: open) { _, now in if !now { for i in state.notifications.indices { state.notifications[i].read = true } } }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Notifications").font(Theme.Font.bodyStrong)
                Spacer()
                if !state.notifications.isEmpty { Button("Clear") { state.notifications = [] }.buttonStyle(.plain).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground) }
            }.padding(12)
            Rectangle().fill(Theme.lineMuted).frame(height: 1)
            if state.notifications.isEmpty {
                Text("Nothing yet.").font(Theme.Font.caption).foregroundStyle(Theme.faint).padding(12)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(state.notifications) { n in
                            Button { open = false; n.open?() } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(n.title).font(Theme.Font.bodyStrong)
                                        Spacer(minLength: 4)
                                        Text(n.date, style: .relative).font(Theme.Font.caption).foregroundStyle(Theme.faint)
                                    }
                                    if let d = n.detail { Text(d).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).lineLimit(3).multilineTextAlignment(.leading) }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 8).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).disabled(n.open == nil)
                            .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
                        }
                    }
                }.frame(maxHeight: 360)
            }
        }
        .frame(width: 340)
    }
}
