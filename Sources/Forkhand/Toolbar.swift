import SwiftUI
import AppKit
import ForkhandCore

// MARK: Segment button (GitHub Desktop style: small label over a bold value, opens a popover)

struct ToolbarSegment<Pop: View>: View {
    let icon: String
    let label: String
    let value: String
    var badge: (text: String, color: Color)? = nil
    var enabled = true
    let popover: (@escaping () -> Void) -> Pop
    @State private var open = false

    init(icon: String, label: String, value: String, badge: (text: String, color: Color)? = nil,
         enabled: Bool = true, @ViewBuilder popover: @escaping (@escaping () -> Void) -> Pop) {
        self.icon = icon; self.label = label; self.value = value; self.badge = badge
        self.enabled = enabled; self.popover = popover
    }

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundStyle(Theme.dim).frame(width: 16).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(label).font(.scaled(size: 10.5)).foregroundStyle(Theme.dim).lineLimit(1)
                    Text(value).font(.scaled(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                }
                if let badge {
                    Text(verbatim: badge.text).font(.scaled(size: 10.5, weight: .semibold).monospacedDigit())
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(badge.color.opacity(0.15), in: Capsule())
                        .overlay(Capsule().strokeBorder(badge.color.opacity(0.5)))
                        .foregroundStyle(badge.color)
                }
                Image(systemName: "chevron.down").font(.scaled(size: 9, weight: .bold)).foregroundStyle(Theme.faint).accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .frame(minWidth: 70, maxWidth: 210, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(ChromeButtonStyle(active: open))
        .disabled(!enabled)
        .help("\(label): \(value)")
        .popover(isPresented: $open, arrowEdge: .bottom) { popover { open = false } }
    }
}

// MARK: Filterable list used by every picker (repos, worktrees and ~1,700 branches all need a filter)

struct FilterList<Item: Identifiable, Row: View, Footer: View>: View {
    let items: [Item]
    let prompt: String
    let matches: (Item, String) -> Bool
    let row: (Item) -> Row
    let footer: Footer
    var empty = "Nothing matches"
    @State private var query = ""
    @FocusState private var focused: Bool

    init(items: [Item], prompt: String, matches: @escaping (Item, String) -> Bool,
         @ViewBuilder row: @escaping (Item) -> Row, @ViewBuilder footer: () -> Footer, empty: String = "Nothing matches") {
        self.items = items; self.prompt = prompt; self.matches = matches
        self.row = row; self.footer = footer(); self.empty = empty
    }

    var body: some View {
        let shown = query.isEmpty ? items : items.filter { matches($0, query) }
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.faint).accessibilityHidden(true)
                TextField(prompt, text: $query).textFieldStyle(.plain).focused($focused)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").accessibilityLabel("Clear search") }
                        .buttonStyle(.plain).foregroundStyle(Theme.faint)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            Divider().overlay(Theme.line)
            Group {
                if Snapshot.active {
                    VStack(alignment: .leading, spacing: 0) { ForEach(shown.prefix(9)) { row($0) }; Spacer(minLength: 0) }
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(shown) { row($0) }
                            if shown.isEmpty {
                                Text(empty).foregroundStyle(Theme.dim).frame(maxWidth: .infinity).padding(20)
                            }
                        }
                    }
                }
            }
            .frame(height: 300)
            Divider().overlay(Theme.line)
            footer.padding(8)
        }
        .frame(width: 340)
        .background(Theme.panel)
        .onAppear { focused = true }
    }
}

struct PickerRow<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    var icon: String
    var selected = false
    var action: () -> Void
    @ViewBuilder var trailing: Trailing
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundStyle(selected ? Theme.good : Theme.dim).frame(width: 16).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).fontWeight(selected ? .semibold : .regular).lineLimit(1).truncationMode(.middle)
                    if let subtitle { Text(subtitle).font(.scaled(size: 11)).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle) }
                }
                Spacer(minLength: 4)
                trailing
                if selected { Image(systemName: "checkmark").font(.scaled(size: 11, weight: .bold)).foregroundStyle(Theme.good).accessibilityHidden(true) }
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(hover ? Theme.accent.opacity(0.18) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

// MARK: The three pickers

struct RepoPicker: View {
    @Environment(AppState.self) private var state
    let dismiss: () -> Void
    private struct Entry: Identifiable { let path: String; var id: String { path } }

    var body: some View {
        FilterList(items: state.recents.map(Entry.init), prompt: "Filter repositories",
                   matches: { $0.path.localizedCaseInsensitiveContains($1) },
                   row: { e in
            PickerRow(title: URL(fileURLWithPath: e.path).lastPathComponent, subtitle: (e.path as NSString).abbreviatingWithTildeInPath,
                      icon: "folder", selected: state.repo?.url.path == e.path) {
                dismiss(); Task { await state.open(URL(fileURLWithPath: e.path)) }
            } trailing: { EmptyView() }
        }, footer: {
            Button { dismiss(); state.pickRepository() } label: {
                Label("Open Repository…", systemImage: "plus").frame(maxWidth: .infinity)
            }.controlSize(.regular)
        }, empty: "No recent repositories")
    }
}

struct WorktreePicker: View {
    @Environment(AppState.self) private var state
    let dismiss: () -> Void

    var body: some View {
        let current = state.currentWorktree?.path
        FilterList(items: state.worktrees, prompt: "Filter worktrees",
                   matches: { $0.name.localizedCaseInsensitiveContains($1) || ($0.branch ?? "").localizedCaseInsensitiveContains($1) },
                   row: { w in
            PickerRow(title: w.name, subtitle: w.branch ?? "Detached HEAD",
                      icon: w.isMain ? "house" : "rectangle.stack", selected: w.path == current) {
                dismiss(); Task { await state.open(URL(fileURLWithPath: w.path)) }
            } trailing: {
                if w.isMain { Pill(text: "main", color: Theme.accent) }
                if w.isLocked { Image(systemName: "lock.fill").font(.scaled(size: 11)).foregroundStyle(Theme.dim).accessibilityLabel("Locked") }
            }
        }, footer: {
            Text("\(state.worktrees.count) worktrees").font(.scaled(size: 11)).foregroundStyle(Theme.dim).frame(maxWidth: .infinity)
        })
    }
}

struct BranchPicker: View {
    @Environment(AppState.self) private var state
    let dismiss: () -> Void

    var body: some View {
        // Locals first, then remotes that have no local branch of the same name.
        let locals = state.branches.filter { !$0.isRemote }
        let localNames = Set(locals.map(\.name))
        let remotes = state.branches.filter { b in
            b.isRemote && !localNames.contains(String(b.name.drop(while: { $0 != "/" }).dropFirst()))
        }
        FilterList(items: locals + remotes, prompt: "Filter branches",
                   matches: { $0.name.localizedCaseInsensitiveContains($1) },
                   row: { b in
            PickerRow(title: b.name, subtitle: nil,
                      icon: b.isRemote ? "cloud" : "arrow.triangle.branch", selected: b.isCurrent) {
                dismiss(); Task { await state.checkout(b) }
            } trailing: {
                if let pr = state.pullRequests.first(where: { $0.head == b.name }) {
                    Text(verbatim: Theme.prNumber(pr.number)).font(.scaled(size: 11).monospacedDigit()).foregroundStyle(statusColor(pr))
                }
            }
        }, footer: {
            Button { dismiss(); state.newBranchName = ""; state.showNewBranch = true } label: {
                Label("New Branch…", systemImage: "plus").frame(maxWidth: .infinity)
            }.controlSize(.regular)
        })
    }
}

// MARK: One crumb for repository, worktree and branch

/// One button where there were three. It names the repository and the branch; its menu changes either, and the branch search (⌘B) opens from it.
struct CrumbButton: View {
    @Environment(AppState.self) private var state
    @State private var open = false

    var body: some View {
        let branch = state.currentBranch ?? (state.repo == nil ? "None" : "Detached HEAD")
        Button { open.toggle() } label: {
            HStack(spacing: 8) {
                Text(state.repo == nil ? "No repository" : state.repoDisplayName).font(.scaled(size: 13, weight: .medium)).lineLimit(1)
                if state.repo != nil {
                    Text(verbatim: branch).font(Theme.Font.mono).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle)
                    if let pr = state.currentPR {
                        Text(verbatim: Theme.prNumber(pr.number)).font(.scaled(size: 11).monospacedDigit()).foregroundStyle(statusColor(pr))
                    }
                }
                Image(systemName: "chevron.down").font(.scaled(size: 9, weight: .bold)).foregroundStyle(Theme.faint).accessibilityHidden(true)
            }
            .padding(.horizontal, 12).frame(minWidth: 170, maxWidth: 380, maxHeight: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(ChromeButtonStyle(active: open))
        .help("Repository, worktree and branch. ⌘B searches branches.")
        .accessibilityLabel("Repository \(state.repoDisplayName), branch \(branch)")
        .popover(isPresented: $open, arrowEdge: .bottom) { menu }
        .overlay(alignment: .bottom) {
            Color.clear.frame(width: 1, height: 1)
                .popover(isPresented: Binding(get: { state.showBranches }, set: { state.showBranches = $0 }), arrowEdge: .bottom) {
                    BranchPicker(dismiss: { state.showBranches = false })
                }
        }
    }

    private func heading(_ t: String) -> some View {
        Text(t).font(Theme.Font.micro).foregroundStyle(Theme.faint).padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 3)
    }

    private var menu: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                heading("Repository")
                ForEach(Array(state.recents.prefix(6)), id: \.self) { path in
                    PickerRow(title: URL(fileURLWithPath: path).lastPathComponent, subtitle: nil, icon: "folder", selected: state.repo?.url.path == path) {
                        open = false; Task { await state.open(URL(fileURLWithPath: path)) }
                    } trailing: { EmptyView() }
                }
                PickerRow(title: "Open repository…", subtitle: nil, icon: "plus") { open = false; state.pickRepository() } trailing: { EmptyView() }
                if state.worktrees.count > 1 {
                    heading("Worktree")
                    let current = state.currentWorktree?.path
                    ForEach(state.worktrees.prefix(8)) { w in
                        PickerRow(title: w.name, subtitle: w.branch ?? "Detached HEAD", icon: w.isMain ? "house" : "rectangle.stack", selected: w.path == current) {
                            open = false; Task { await state.open(URL(fileURLWithPath: w.path)) }
                        } trailing: { if w.isMain { Pill(text: "main", color: Theme.accent) } }
                    }
                    if state.worktrees.count > 8 { Text("\(state.worktrees.count - 8) more in Worktrees").font(Theme.Font.caption).foregroundStyle(Theme.faint).padding(.horizontal, 12).padding(.vertical, 4) }
                }
                heading("Branch")
                PickerRow(title: "Search \(state.branches.count.formatted()) branches", subtitle: state.currentBranch, icon: "arrow.triangle.branch") {
                    open = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { state.showBranches = true }
                } trailing: { Kbd(keys: "⌘B") }
            }.padding(.bottom, 6)
        }
        .frame(width: 320).frame(maxHeight: 460).background(Theme.panel)
    }
}

// MARK: Fetch status

struct FetchButton: View {
    @Environment(AppState.self) private var state
    var iconOnly = false

    var body: some View {
        Button { Task { await state.fetch() } } label: {
            ViewThatFits(in: .horizontal) {
                if !iconOnly { content(showText: true) }
                content(showText: false)
            }
            .padding(.horizontal, 12).frame(maxHeight: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(ChromeButtonStyle())
        .disabled(state.repo == nil || state.fetching)
        .help("Fetch from all remotes. " + subtitle)
    }

    private func content(showText: Bool) -> some View {
        HStack(spacing: 8) {
            if state.fetching { ProgressView().controlSize(.small).frame(width: 16) }
            else { Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(Theme.dim).frame(width: 16).accessibilityHidden(true) }
            if showText {
                VStack(alignment: .leading, spacing: 1) {
                    Text(state.fetching ? "Fetching…" : "Fetch all").font(.scaled(size: 13, weight: .semibold))
                    Text(subtitle).font(.scaled(size: 10.5)).foregroundStyle(Theme.dim).lineLimit(1)
                }
            }
        }
        .fixedSize()
    }

    private var subtitle: String {
        guard let d = state.lastFetch else { return "Never fetched" }
        // The formatter says "in 0 seconds" for a fetch that just finished.
        if Date.now.timeIntervalSince(d) < 10 { return "Last fetched just now" }
        return "Last fetched " + RelativeDateTimeFormatter().localizedString(for: d, relativeTo: .now)
    }
}

// MARK: Error modal

struct FailureSheet: View {
    let failure: AppFailure
    var currentPath: String? = nil
    var openWorktree: ((String) -> Void)? = nil
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").font(.scaled(size: 17)).foregroundStyle(Theme.warn).accessibilityHidden(true)
                Text(failure.title).font(.scaled(size: 15, weight: .semibold))
            }
            if let advice = failure.advice { adviceBox(advice) }
            Text("Details").font(.scaled(size: 11, weight: .medium)).foregroundStyle(Theme.dim)
            ScrollView {
                Text(failure.message).font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            .frame(maxHeight: 160)
            .background(Theme.bg, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
            HStack {
                Spacer()
                Button("Copy Details") { copy("\(failure.title)\n\(failure.message)") }.buttonStyle(PrimerButtonStyle())
                if let path = failure.advice?.worktreePath, path != currentPath, let openWorktree {
                    Button("Open Worktree") { openWorktree(path) }.buttonStyle(PrimerButtonStyle())
                }
                Button("OK", action: dismiss).buttonStyle(PrimerButtonStyle(accent: true)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(16).frame(width: 520)
        .background(Theme.panel)
    }

    private func adviceBox(_ a: GitAdvice) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "lightbulb.fill").foregroundStyle(Theme.accent).accessibilityHidden(true)
                Text(a.summary).font(.scaled(size: 12)).fixedSize(horizontal: false, vertical: true)
            }
            if !a.commands.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(a.commands, id: \.self) { c in
                        Text("$ \(c)").font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                .background(Theme.bg, in: RoundedRectangle(cornerRadius: 6))
                Button { copy(a.commands.joined(separator: "\n")) } label: {
                    Label("Copy commands", systemImage: "doc.on.doc")
                }.buttonStyle(PrimerButtonStyle())
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.accent.opacity(0.35)))
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

// MARK: Spend meter

/// What has been spent today against the day's cap, always in view, so a run never comes as a surprise on the bill.
struct SpendMeter: View {
    @Environment(AppState.self) private var state
    var compact = false

    var body: some View {
        let spent = state.spentToday, cap = state.factory.dailyUSD
        let share = cap > 0 ? min(spent / cap, 1) : 0
        let tone: Color = spent >= cap && cap > 0 ? Theme.bad : share > 0.8 ? Theme.warning : Theme.agent
        Button { state.section = .mission } label: {
            HStack(spacing: 7) {
                Text(MissionControlView.money(spent)).font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.foreground)
                if !compact { Text("/ " + MissionControlView.money(cap)).font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.faint) }
                Capsule().fill(Theme.line).frame(width: compact ? 28 : 40, height: 4)
                    .overlay(alignment: .leading) { Capsule().fill(tone).frame(width: (compact ? 28 : 40) * share, height: 4) }
            }
            .padding(.horizontal, 10).frame(maxHeight: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(ChromeButtonStyle())
        .help("Spent today against the daily cap. Click for the day's runs.")
        .accessibilityLabel("Spent today").accessibilityValue("\(MissionControlView.money(spent)) of \(MissionControlView.money(cap))")
    }
}
