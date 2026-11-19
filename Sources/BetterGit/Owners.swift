import SwiftUI
import BetterGitCore

// MARK: Sorting

enum PRSort: String, CaseIterable {
    case title, review, size, updated, stack, author

    func areInOrder(_ a: PullRequest, _ b: PullRequest, stack: [Int: (pos: Int, size: Int)]) -> Bool {
        switch self {
        case .title: a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
        case .review: (a.health.rawValue, a.number) < (b.health.rawValue, b.number)
        case .size: (a.additions + a.deletions) < (b.additions + b.deletions)
        case .updated: (a.updatedAt ?? .distantPast) < (b.updatedAt ?? .distantPast)
        case .stack: (stack[a.number]?.size ?? 1, a.number) < (stack[b.number]?.size ?? 1, b.number)
        case .author: a.author.localizedCaseInsensitiveCompare(b.author) == .orderedAscending
        }
    }
}

/// Which columns fit. The title keeps at least ~330pt; optional columns then join by priority
/// (author, stack position, updated) only while there is room left over.
struct TableCols {
    let stack: Bool, author: Bool, updated: Bool
    let compact: Bool          // narrow Changes column, no diffstat squares

    static let base: CGFloat = 880

    static func forWidth(_ w: CGFloat, showAuthor: Bool) -> TableCols {
        var budget = w - base
        var author = false, stack = false, updated = false
        if showAuthor, budget >= 152 { author = true; budget -= 152 }
        if budget >= 68 { stack = true; budget -= 68 }
        if budget >= 96 { updated = true }
        return TableCols(stack: stack, author: author, updated: updated, compact: w < 700)
    }
}

// MARK: Page

struct OwnersView: View {
    @Environment(AppState.self) private var state
    @AppStorage("ownersWidth") private var listWidth = 230.0
    @State private var role: OwnerGroup.Role = .author
    @State private var selected: String? = Snapshot.owner   // nil = everyone

    var body: some View {
        let authors = OwnerGrouping.byAuthor(state.pullRequests)
        let reviewers = OwnerGrouping.byReviewer(state.pullRequests)
        let groups = role == .author ? authors : reviewers
        let current = groups.first { $0.owner == selected }   // falls back to Everyone if the person vanished
        VStack(spacing: 0) {
            if let e = state.prError {
                PRErrorView(message: e)
            } else if state.pullRequests.isEmpty && !state.prLoading {
                ContentUnavailableView("No open pull requests", systemImage: "tray",
                                       description: Text("Open PRs on this repository appear here, grouped by person."))
            } else {
                GeometryReader { geo in
                    let showList = geo.size.width >= 640
                    let listW = CGFloat(min(listWidth, Double(geo.size.width) * 0.4))
                    HStack(spacing: 0) {
                        if showList {
                            OwnerList(groups: groups, role: $role, selected: $selected, total: state.pullRequests.count,
                                      counts: (authors.count, reviewers.count))
                                .frame(width: listW)
                                .background(Theme.bg)
                            ResizeHandle(width: $listWidth, range: 200...380, direction: 1, reset: 230)
                        }
                        OwnerDetail(owner: current?.owner, role: role, prs: current?.prs ?? state.pullRequests,
                                    groups: groups, selected: $selected, showPicker: !showList,
                                    width: geo.size.width - (showList ? listW + 1 : 0))
                    }
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: role) { _, _ in selected = nil }
    }
}

// MARK: People (ActionList)

struct OwnerList: View {
    let groups: [OwnerGroup]
    @Binding var role: OwnerGroup.Role
    @Binding var selected: String?
    let total: Int
    let counts: (authors: Int, reviewers: Int)

    var body: some View {
        VStack(spacing: 0) {
            UnderlineTabs(items: [(OwnerGroup.Role.author, "Authors", counts.authors),
                                  (OwnerGroup.Role.reviewer, "Reviewers", counts.reviewers)],
                          selection: $role)
                .padding(.horizontal, 8).padding(.top, 4)
            SnapScroll(spacing: 2) {
                row(name: nil, title: "Everyone", count: total, blocked: 0)
                Rectangle().fill(Theme.lineMuted).frame(height: 1).padding(.vertical, 4).padding(.horizontal, 8)
                ForEach(groups) { g in row(name: g.owner, title: g.owner, count: g.prCount, blocked: g.blockedCount) }
            }
        }
    }

    private func row(name: String?, title: String, count: Int, blocked: Int) -> some View {
        let isSelected = selected == name
        return Button { selected = name } label: {
            HStack(spacing: 8) {
                if let name { Avatar(login: name, size: 20) }
                else { Image(systemName: "person.2.fill").font(.system(size: 11)).foregroundStyle(Theme.dim).frame(width: 20, height: 20) }
                Text(verbatim: title).font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if blocked > 0 { Circle().fill(Theme.bad).frame(width: 7, height: 7).help("\(blocked) blocked") }
                Counter(n: count)
            }
            .padding(.horizontal, 8).frame(height: 34)
            .actionRow(selected: isSelected)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).padding(.horizontal, 8)
    }
}

/// Scrolls normally; ImageRenderer (snapshot mode) can't draw scroll views, so it gets a plain stack.
struct SnapScroll<Content: View>: View {
    var spacing: CGFloat = 2
    @ViewBuilder let content: Content
    var body: some View {
        if Snapshot.active { VStack(spacing: spacing) { content }.frame(maxHeight: .infinity, alignment: .top).padding(.vertical, 6) }
        else { ScrollView { LazyVStack(spacing: spacing) { content }.padding(.vertical, 6) } }
    }
}

// MARK: PR list (Primer DataTable inside a Box)

struct OwnerDetail: View {
    @Environment(AppState.self) private var state
    let owner: String?
    let role: OwnerGroup.Role
    let prs: [PullRequest]
    let groups: [OwnerGroup]
    @Binding var selected: String?
    let showPicker: Bool
    let width: CGFloat

    @State private var query = ""
    @State private var sort: PRSort = .updated
    @State private var ascending = false
    @State private var picked: Int?
    @State private var previewing: PullRequest?
    @State private var confirmScan = false

    private var stackInfo: [Int: (pos: Int, size: Int)] {
        var out: [Int: (Int, Int)] = [:]
        for s in state.stacks where s.isStacked {
            for (i, e) in s.entries.enumerated() { out[e.pr.number] = (i + 1, s.entries.count) }
        }
        return out
    }

    var body: some View {
        let info = stackInfo
        let cols = TableCols.forWidth(width, showAuthor: owner == nil || role == .reviewer)
        let rows = visibleRows(info)
        VStack(spacing: 0) {
            header
            VStack(spacing: 0) {
                summaryBar
                Rectangle().fill(Theme.line).frame(height: 1)
                columnHeader(cols)
                Rectangle().fill(Theme.line).frame(height: 1)
                if rows.isEmpty {
                    ContentUnavailableView(query.isEmpty ? "No pull requests" : "No matches", systemImage: "tray",
                                           description: Text(query.isEmpty ? "Nothing open for this person." : "Try a different search."))
                        .frame(maxHeight: .infinity)
                } else {
                    SnapScroll(spacing: 0) { ForEach(rows) { pr in row(pr, cols: cols, info: info) } }
                        .padding(.vertical, -6)
                }
            }
            .background(Theme.bg)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
            .padding(.horizontal, 16).padding(.bottom, 16)
            .frame(maxHeight: .infinity)
        }
        .sheet(item: $previewing) { PRPreviewSheet(pr: $0) }
    }

    // MARK: header

    private var header: some View {
        HStack(spacing: 10) {
            if let owner { Avatar(login: owner, size: 28) }
            Text(verbatim: owner ?? "Everyone").font(.system(size: 20, weight: .semibold)).lineLimit(1)
            if showPicker {
                Menu {
                    Button("Everyone") { selected = nil }
                    Divider()
                    ForEach(groups) { g in Button("\(g.owner) (\(g.prCount))") { selected = g.owner } }
                } label: { Image(systemName: "person.2") }
                .menuStyle(.borderlessButton).fixedSize()
            }
            Spacer()
            scanMenu
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.faint)
                TextField("Filter pull requests", text: $query).textFieldStyle(.plain).frame(width: 180)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(Theme.faint)
                }
            }
            .padding(.horizontal, 10).frame(height: 30)
            .background(Theme.inset, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
    }

    /// Asks the agent to read every PR in the current view that it hasn't read yet. Costs money, so it asks first.
    private var scanMenu: some View {
        let rows = visibleRows(stackInfo)
        let todo = rows.filter { !state.hasFreshVerdict($0) }
        let busy = !state.agentScanning.isEmpty
        return Menu {
            Button("Scan \(todo.count) unscanned PR\(todo.count == 1 ? "" : "s") in this view…") { confirmScan = true }.disabled(todo.isEmpty || busy)
            Divider()
            Button("Agent settings") { state.section = .settings }
        } label: {
            if busy { HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Scanning \(state.agentScanning.count)…") } }
            else { Label("Risk scan", systemImage: "sparkle") }
        }
        .menuStyle(.borderlessButton).fixedSize().font(.system(size: 13))
        .confirmationDialog("Scan \(todo.count) pull request\(todo.count == 1 ? "" : "s") with an agent?", isPresented: $confirmScan, titleVisibility: .visible) {
            Button("Scan \(todo.count)") { let n = todo.map(\.number); Task { await state.scanPRs(n) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Each scan sends the diff to \(state.scanKind == .endpoint ? state.scanModel : "your Claude account") with secrets removed, and costs up to \(String(format: "$%.2f", state.agentScanBudget)). At most \(String(format: "$%.2f", Double(todo.count) * state.agentScanBudget)) in all.")
        }
    }

    /// Box header, like GitHub's "29 Open" row.
    private var summaryBar: some View {
        let count = { (h: PullRequest.Health) in prs.filter { $0.health == h }.count }
        return HStack(spacing: 10) {
            Label { Text(verbatim: "\(prs.count) Open").fontWeight(.semibold) } icon: {
                PRIcon(color: Theme.good, size: 16)
            }
            .font(.system(size: 13))
            Spacer(minLength: 8)
            if count(.blocked) > 0 { Pill(text: "\(count(.blocked)) blocked", color: Theme.bad) }
            if count(.waiting) > 0 { Pill(text: "\(count(.waiting)) waiting", color: Theme.warn) }
            if count(.ready) > 0 { Pill(text: "\(count(.ready)) ready", color: Theme.good) }
            if count(.draft) > 0 { Pill(text: "\(count(.draft)) draft", color: Theme.dim) }
        }
        .padding(.horizontal, 16).frame(height: 44)
        .background(Theme.panel)
    }

    private func visibleRows(_ info: [Int: (pos: Int, size: Int)]) -> [PullRequest] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let filtered = q.isEmpty ? prs : prs.filter {
            $0.title.localizedCaseInsensitiveContains(q) || $0.head.localizedCaseInsensitiveContains(q)
                || String($0.number).contains(q) || $0.author.localizedCaseInsensitiveContains(q)
        }
        return filtered.sorted { ascending ? sort.areInOrder($0, $1, stack: info) : sort.areInOrder($1, $0, stack: info) }
    }

    // MARK: columns

    private func columnHeader(_ c: TableCols) -> some View {
        HStack(spacing: 12) {
            head("Title", .title).padding(.leading, 30).frame(maxWidth: .infinity, alignment: .leading)
            head("Review", .review).frame(width: 128, alignment: .leading)
            Text("Checks").frame(width: 48)
            Text("Risk").frame(width: 68, alignment: .leading)
            head("Changes", .size).frame(width: c.compact ? 92 : 150, alignment: .trailing)
            if c.updated { head("Updated", .updated).fixedSize().frame(width: 84, alignment: .trailing) }
            if c.stack { head("Stack", .stack).frame(width: 56, alignment: .leading) }
            if c.author { head("Author", .author).frame(width: 140, alignment: .leading) }
            Color.clear.frame(width: 60)
        }
        .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.dim)
        .padding(.horizontal, 16).frame(height: 34)
        .background(Theme.panel)
    }

    private func head(_ title: String, _ key: PRSort) -> some View {
        Button {
            if sort == key { ascending.toggle() } else { sort = key; ascending = key == .title || key == .author }
        } label: {
            HStack(spacing: 3) {
                Text(title)
                if sort == key { Image(systemName: ascending ? "arrow.up" : "arrow.down").font(.system(size: 8, weight: .bold)) }
            }
            .foregroundStyle(sort == key ? Theme.text : Theme.dim)
        }
        .buttonStyle(.plain)
    }

    private func row(_ pr: PullRequest, cols c: TableCols, info: [Int: (pos: Int, size: Int)]) -> some View {
        let isPicked = picked == pr.number
        return HStack(spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                PRIcon(color: pr.isDraft ? Theme.faint : Theme.good, size: 16).frame(width: 18).padding(.top, 2)
                    .help(pr.isDraft ? "Draft pull request" : "Open pull request")
                VStack(alignment: .leading, spacing: 5) {
                    HoverLink(text: pr.title, url: pr.url, font: .system(size: 14, weight: .semibold), color: Theme.text)
                    HStack(spacing: 8) {
                        HoverLink(text: Theme.prNumber(pr.number), url: pr.url, font: .system(size: 12, design: .monospaced), color: Theme.dim)
                        BranchRef(name: pr.head)
                        if let k = pr.agent { AgentTag(kind: k) }
                        if !c.updated, let d = pr.updatedAt {
                            Text(verbatim: shortAge(d)).font(.system(size: 12)).foregroundStyle(Theme.faint)
                        }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)

            reviewCell(pr).frame(width: 128, alignment: .leading)
            checksCell(pr).frame(width: 48)
            RiskLabel(risk: state.prRisks[pr.number], scanning: state.riskScanning).frame(width: 68, alignment: .leading)
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Text(verbatim: "+\(pr.additions)").foregroundStyle(Theme.good)
                    Text(verbatim: "−\(pr.deletions)").foregroundStyle(Theme.bad)
                }.font(.system(size: 12).monospacedDigit())
                if !c.compact { DiffStat(add: pr.additions, del: pr.deletions) }
            }.frame(width: c.compact ? 92 : 150, alignment: .trailing)
            if c.updated {
                Text(pr.updatedAt.map(shortAge) ?? "—").font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.dim)
                    .frame(width: 84, alignment: .trailing)
            }
            if c.stack {
                Group {
                    if let s = info[pr.number] { Pill(text: "\(s.pos) of \(s.size)", color: Theme.accent) }
                    else { Text("—").foregroundStyle(Theme.faint) }
                }.frame(width: 56, alignment: .leading)
            }
            if c.author {
                HStack(spacing: 6) {
                    Avatar(login: pr.author, size: 20)
                    Text(verbatim: pr.author).font(.system(size: 13)).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle)
                }.frame(width: 140, alignment: .leading)
            }
            actionsCell(pr)
        }
        .padding(.horizontal, 16).frame(height: 56)
        .background(isPicked ? Theme.accent.opacity(0.10) : .clear)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
        .contentShape(Rectangle())
        .onTapGesture { picked = pr.number }
        .contextMenu {
            if let u = pr.url { Button("Open on GitHub") { NSWorkspace.shared.open(u) } }
            Button("Preview") { previewing = pr }
            Menu("Run job") {
                ForEach(JobKind.allCases.filter { $0.scope == .pullRequest }) { k in Button(k.title) { state.runJob(k, pr: pr); state.section = .jobs } }
            }
            Button(state.hasFreshVerdict(pr) ? "Rescan with agent" : "Scan with agent") { Task { await state.scanWithAgent(pr.number) } }
            Divider()
            Button("Copy branch name") { copy(pr.head) }
            Button("Copy PR number") { copy(Theme.prNumber(pr.number)) }
        }
    }

    /// Two quick actions per row: have the agent read the PR, and open it in full without leaving the table.
    private func actionsCell(_ pr: PullRequest) -> some View {
        let scanning = state.agentScanning.contains(pr.number)
        let scanned = state.hasFreshVerdict(pr)
        return HStack(spacing: 4) {
            Button {
                if scanned { previewing = pr }
                else {
                    Task { await state.scanWithAgent(pr.number) }
                    if !state.scanProvider.ready { previewing = pr }          // the preview explains what's missing
                }
            } label: {
                Group {
                    if scanning { ProgressView().controlSize(.mini) }
                    else { Image(systemName: scanned ? "sparkles" : "sparkle") }
                }.frame(width: 26, height: 26).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(scanned ? Theme.accent : Theme.dim).disabled(scanning)
            .help(scanning ? "An agent is reading this PR" : scanned ? "Scanned. Open the result" : "Request a risk scan from an agent")
            Button { previewing = pr } label: { Image(systemName: "eye").frame(width: 26, height: 26).contentShape(Rectangle()) }
                .buttonStyle(.plain).foregroundStyle(Theme.dim).help("Preview this pull request")
        }.frame(width: 60, alignment: .trailing)
    }

    @ViewBuilder private func reviewCell(_ pr: PullRequest) -> some View {
        if pr.isDraft { Pill(text: "Draft", color: Theme.dim) }
        else {
            switch pr.review {
            case .approved: Pill(text: "Approved", color: Theme.good, icon: "checkmark")
            case .changesRequested: Pill(text: "Changes requested", color: Theme.bad, icon: "plusminus")
            case .required: Pill(text: "Review required", color: Theme.warn, icon: "circle.dashed")
            case .none: Text("—").foregroundStyle(Theme.faint)
            }
        }
    }

    @ViewBuilder private func checksCell(_ pr: PullRequest) -> some View {
        switch pr.checks {
        case .passing: Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.good).help("All checks passed")
        case .failing: Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.bad).help("Some checks failed")
        case .pending: Image(systemName: "circle.fill").font(.system(size: 8)).foregroundStyle(Theme.warn).help("Checks are running")
        case .none: Text("—").foregroundStyle(Theme.faint)
        }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}


/// A pull request in full, over the table: risk, intent, feedback, reading order and the diff.
struct PRPreviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let pr: PullRequest

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(verbatim: "Preview · \(Theme.prNumber(pr.number))").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.dim)
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark") }.buttonStyle(.plain).foregroundStyle(Theme.dim)
                    .keyboardShortcut(.cancelAction).help("Close (Esc)")
            }.padding(.horizontal, 16).frame(height: 40)
            Rectangle().fill(Theme.line).frame(height: 1)
            PRDetailPane(pr: pr, onJobStarted: { dismiss() }).id(pr.number)
        }
        .frame(width: 940, height: 720).background(Theme.bg)
    }
}
