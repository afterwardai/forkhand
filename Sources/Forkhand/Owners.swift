import SwiftUI
import ForkhandCore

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

/// Which columns fit. The title always keeps at least 260pt. Columns are dropped lowest-priority first as the table narrows
/// (updated, stack, author, the diffstat squares, checks, changes, review, risk); what a dropped column said moves under the title.
struct TableCols {
    var stack = false, author = false, updated = false
    var compact = false        // narrow Changes column, no diffstat squares
    var checks = true, changes = true, review = true, risk = true

    static let titleMin: CGFloat = 260
    static let actions: CGFloat = 60 + 32            // the action buttons and the table's side padding
    static let gap: CGFloat = 12

    static func forWidth(_ w: CGFloat, showAuthor: Bool) -> TableCols {
        // Every optional column with its width, in the order they are added back as room grows.
        var c = TableCols(stack: false, author: false, updated: false, compact: true, checks: false, changes: false, review: false, risk: false)
        var used = titleMin + actions
        func fit(_ width: CGFloat) -> Bool { let need = width + gap; if used + need <= w { used += need; return true }; return false }
        if fit(68) { c.risk = true }
        if fit(128) { c.review = true }
        if fit(92) { c.changes = true }
        if fit(48) { c.checks = true }
        if c.changes, used + 58 <= w { used += 58; c.compact = false }
        if showAuthor, fit(140) { c.author = true }
        if fit(56) { c.stack = true }
        if fit(84) { c.updated = true }
        return c
    }
}

// MARK: Page

struct OwnersView: View {
    @Environment(AppState.self) private var state
    /// Set for the Stacks view: the same table, every PR, laid out as stacks with indentation, and no list of people.
    var stacksFilter: StackFilter? = nil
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
                    let showList = geo.size.width >= 640 && stacksFilter == nil
                    let listW = CGFloat(min(listWidth, Double(geo.size.width) * 0.4))
                    HStack(spacing: 0) {
                        if showList {
                            OwnerList(groups: groups, role: $role, selected: $selected, total: state.pullRequests.count,
                                      counts: (authors.count, reviewers.count))
                                .frame(width: listW)
                                .background(Theme.bg)
                            ResizeHandle(width: $listWidth, range: 200...380, direction: 1, reset: 230)
                        }
                        OwnerDetail(owner: stacksFilter == nil ? current?.owner : nil, role: role, prs: stacksFilter == nil ? (current?.prs ?? state.pullRequests) : state.pullRequests,
                                    groups: groups, selected: $selected, showPicker: !showList && stacksFilter == nil, stacksFilter: stacksFilter,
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
                else { Image(systemName: "person.2.fill").font(.scaled(size: 11)).foregroundStyle(Theme.dim).frame(width: 20, height: 20).accessibilityHidden(true) }
                Text(verbatim: title).font(.scaled(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if blocked > 0 { Circle().fill(Theme.bad).frame(width: 7, height: 7).accessibilityLabel("\(blocked) blocked").help("\(blocked) blocked") }
                Counter(n: count)
            }
            .padding(.horizontal, 8).frame(height: 31)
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
        if Snapshot.active { VStack(spacing: spacing) { content }.frame(maxHeight: .infinity, alignment: .top).padding(.vertical, 5) }
        else { ScrollView { LazyVStack(spacing: spacing) { content }.padding(.vertical, 5) } }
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
    var stacksFilter: StackFilter? = nil          // non-nil: show the PRs as stacks, indented by how deep they sit
    let width: CGFloat

    @State private var query = ""
    @State private var sort: PRSort = .updated
    @State private var ascending = false
    @State private var picked: Int?
    @State private var confirmScan = false
    @State private var expanded: Set<Int> = PRRunsAccordion.initiallyExpanded      // PRs whose agent runs are showing

    private func toggleRuns(_ n: Int) {
        if expanded.contains(n) { expanded.remove(n) } else { expanded.insert(n) }
    }

    /// A PR row and, when it is open, its agent runs directly under it.
    @ViewBuilder private func rowBlock(_ pr: PullRequest, cols: TableCols, info: [Int: (pos: Int, size: Int)], runs: [Int: [JobRun]], depth: Int = 0) -> some View {
        let mine = runs[pr.number] ?? []
        let open = expanded.contains(pr.number)
        VStack(spacing: 0) {
            row(pr, cols: cols, info: info, depth: depth, runCount: mine.count, open: open)
            if open { PRRunsList(pr: pr, runs: mine, indent: 16 + PRRunsAccordion.toggleWidth + 12 + 30 + CGFloat(depth) * 22) }
        }
    }

    private var stackInfo: [Int: (pos: Int, size: Int)] {
        var out: [Int: (Int, Int)] = [:]
        for s in state.stacks where s.isStacked {
            for (i, e) in s.entries.enumerated() { out[e.pr.number] = (i + 1, s.entries.count) }
        }
        return out
    }

    var body: some View {
        let info = stackInfo
        let cols = tableCols()
        let rows = visibleRows(info)
        let runs = PRRunsAccordion.group(state.jobRuns)         // one pass per render, not one filter per row
        let items = stacksFilter == nil ? [] : treeItems()
        VStack(spacing: 0) {
            header
            VStack(spacing: 0) {
                summaryBar
                Rectangle().fill(Theme.line).frame(height: 1)
                columnHeader(cols)
                Rectangle().fill(Theme.line).frame(height: 1)
                if rows.isEmpty {
                    ContentUnavailableView(query.isEmpty ? "No pull requests" : "No matches", systemImage: "tray",
                                           description: Text(query.isEmpty ? (stacksFilter == nil ? "Nothing open for this person." : "No stack matches this filter.") : "Try a different search."))
                        .frame(maxHeight: .infinity)
                } else if stacksFilter != nil {
                    SnapScroll(spacing: 0) {
                        ForEach(items) { item in
                            switch item {
                            case .header(let s): stackHeader(s)
                            case .pr(let pr, let depth): rowBlock(pr, cols: cols, info: info, runs: runs, depth: depth).overlay(alignment: .leading) { if let c = state.laneColor(forPR: pr.number) { LaneRail(color: c) } }
                            }
                        }
                    }.padding(.vertical, -6)
                } else {
                    SnapScroll(spacing: 0) { ForEach(rows) { pr in rowBlock(pr, cols: cols, info: info, runs: runs) } }
                        .padding(.vertical, -6)
                }
            }
            .background(Theme.bg)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
            .padding(.horizontal, 16).padding(.bottom, 16)
            .frame(maxHeight: .infinity)
        }
    }

    // MARK: header

    private var header: some View {
        HStack(spacing: 10) {
            if let owner { Avatar(login: owner, size: 28) }
            Text(verbatim: stacksFilter != nil ? "Stacks" : (owner ?? "Everyone")).font(.scaled(size: 20, weight: .semibold)).lineLimit(1)
            if showPicker {
                Menu {
                    Button("Everyone") { selected = nil }
                    Divider()
                    ForEach(groups) { g in Button("\(g.owner) (\(g.prCount))") { selected = g.owner } }
                } label: { Image(systemName: "person.2").accessibilityLabel("Choose owner") }
                .menuStyle(.borderlessButton).fixedSize()
            }
            Spacer()
            scanMenu
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.faint).accessibilityHidden(true)
                TextField("Filter, or paste a PR link", text: $query).textFieldStyle(.plain).frame(width: 200)
                    .onChange(of: query) { _, v in
                        // A whole GitHub link pasted here opens that pull request in the drawer.
                        if let link = PRLinkParser.parse(v), link.isURL { query = ""; Task { await state.openPullRequest(link) } }
                    }
                    .onSubmit { if let link = PRLinkParser.parse(query) { query = ""; Task { await state.openPullRequest(link) } } }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").accessibilityLabel("Clear filter") }.buttonStyle(.plain).foregroundStyle(Theme.faint)
                }
            }
            .padding(.horizontal, 10).frame(height: 27)
            .background(Theme.inset, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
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
        .menuStyle(.borderlessButton).fixedSize().font(.scaled(size: 13))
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
            .font(.scaled(size: 13))
            Spacer(minLength: 8)
            if count(.blocked) > 0 { Pill(text: "\(count(.blocked)) blocked", color: Theme.bad) }
            if count(.waiting) > 0 { Pill(text: "\(count(.waiting)) waiting", color: Theme.warn) }
            if count(.ready) > 0 { Pill(text: "\(count(.ready)) ready", color: Theme.good) }
            if count(.draft) > 0 { Pill(text: "\(count(.draft)) draft", color: Theme.dim) }
        }
        .padding(.horizontal, 16).frame(height: 40)
        .background(Theme.panel)
    }

    /// Which columns fit. In the Stacks view the Stack column is dropped: the indentation already says it.
    private func tableCols() -> TableCols {
        var c = TableCols.forWidth(width, showAuthor: owner == nil || role == .reviewer)
        if stacksFilter != nil { c.stack = false }
        return c
    }

    private enum TreeItem: Identifiable {
        case header(PRStack)
        case pr(PullRequest, Int)
        var id: String { switch self { case .header(let s): "h\(s.id)"; case .pr(let p, _): "p\(p.number)" } }
    }

    private func matches(_ pr: PullRequest, _ q: String) -> Bool {
        q.isEmpty || pr.title.localizedCaseInsensitiveContains(q) || pr.head.localizedCaseInsensitiveContains(q)
            || String(pr.number).contains(q) || pr.author.localizedCaseInsensitiveContains(q)
    }

    /// The stacks the filter keeps, bottom of each stack first. A search keeps the PRs that match.
    private func treeStacks() -> [(stack: PRStack, entries: [StackEntry])] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let filter = stacksFilter ?? .all
        return state.stacks.compactMap { s in
            if filter == .stacked, !s.isStacked { return nil }
            if filter == .conflicting, !s.entries.contains(where: { state.conflictCount(for: $0.pr.number) > 0 }) { return nil }
            let kept = s.entries.filter { matches($0.pr, q) }
            return kept.isEmpty ? nil : (s, kept)
        }
    }

    private func treeItems() -> [TreeItem] {
        treeStacks().flatMap { (s, entries) -> [TreeItem] in
            (s.isStacked ? [TreeItem.header(s)] : []) + entries.map { TreeItem.pr($0.pr, $0.depth) }
        }
    }

    /// A line above a stack of two or more: how big it is and where it stands.
    private func stackHeader(_ s: PRStack) -> some View {
        let n = s.entries.count
        let count = { (h: PullRequest.Health) in s.entries.filter { $0.pr.health == h }.count }
        let clashes = s.entries.filter { state.conflictCount(for: $0.pr.number) > 0 }.count
        let parts = [count(.blocked) > 0 ? "\(count(.blocked)) blocked" : nil, count(.waiting) > 0 ? "\(count(.waiting)) need review" : nil,
                     count(.ready) > 0 ? "\(count(.ready)) ready" : nil, count(.draft) > 0 ? "\(count(.draft)) draft" : nil,
                     clashes > 0 ? "\(clashes) may conflict" : nil].compactMap { $0 }
        return HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(state.laneColor(forPR: s.root.number) ?? Theme.mutedForeground).frame(width: 9, height: 9)
            Text("Stack of \(n)").font(Theme.Font.bodyStrong)
            Text(parts.joined(separator: " · ")).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).lineLimit(1)
            Spacer(minLength: 8)
            Text("+\(s.entries.reduce(0) { $0 + $1.pr.additions })").foregroundStyle(Theme.success)
            Text("−\(s.entries.reduce(0) { $0 + $1.pr.deletions })").foregroundStyle(Theme.danger)
        }
        .font(Theme.Font.mono.monospacedDigit()).padding(.horizontal, 16).frame(height: 31).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card).overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
    }

    private func visibleRows(_ info: [Int: (pos: Int, size: Int)]) -> [PullRequest] {
        if stacksFilter != nil { return treeStacks().flatMap { $0.entries.map(\.pr) } }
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
            head("Title", .title).padding(.leading, 30 + PRRunsAccordion.toggleWidth + 12).frame(minWidth: TableCols.titleMin - 30, maxWidth: .infinity, alignment: .leading)
            if c.review { head("Review", .review).frame(width: 128, alignment: .leading) }
            if c.checks { Text("Checks").frame(width: 48) }
            if c.risk { Text("Risk").frame(width: 68, alignment: .leading) }
            if c.changes { head("Changes", .size).frame(width: c.compact ? 92 : 150, alignment: .trailing) }
            if c.updated { head("Updated", .updated).fixedSize().frame(width: 84, alignment: .trailing) }
            if c.stack { head("Stack", .stack).frame(width: 56, alignment: .leading) }
            if c.author { head("Author", .author).frame(width: 140, alignment: .leading) }
            Color.clear.frame(width: 90)
        }
        .font(.scaled(size: 12, weight: .semibold)).foregroundStyle(Theme.dim)
        .padding(.horizontal, 16).frame(height: 31)
        .background(Theme.panel)
    }

    private func head(_ title: String, _ key: PRSort) -> some View {
        if stacksFilter != nil { return AnyView(Text(title).foregroundStyle(Theme.dim)) }
        return AnyView(Button {
            if sort == key { ascending.toggle() } else { sort = key; ascending = key == .title || key == .author }
        } label: {
            HStack(spacing: 3) {
                Text(title)
                if sort == key { Image(systemName: ascending ? "arrow.up" : "arrow.down").font(.scaled(size: 8, weight: .bold)).accessibilityLabel(ascending ? "Sorted ascending" : "Sorted descending") }
            }
            .foregroundStyle(sort == key ? Theme.text : Theme.dim)
        }
        .buttonStyle(.plain))
    }

    private func row(_ pr: PullRequest, cols c: TableCols, info: [Int: (pos: Int, size: Int)], depth: Int = 0, runCount: Int = 0, open: Bool = false) -> some View {
        let isPicked = picked == pr.number
        return HStack(spacing: 12) {
            PRRunsToggle(count: runCount, open: open) { withAnimation(.snappy(duration: 0.18)) { toggleRuns(pr.number) } }
            HStack(alignment: .top, spacing: 12) {
                if depth > 0 { TreeElbow().stroke((stacksFilter != nil ? state.laneColor(forPR: pr.number) : nil)?.opacity(0.8) ?? Theme.faint.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, lineCap: .round)).frame(width: 16, height: 24).padding(.leading, CGFloat(depth - 1) * 22 + 2).padding(.trailing, -4) }
                PRIcon(color: pr.isDraft ? Theme.faint : Theme.good, size: 16).frame(width: 18).padding(.top, 2)
                    .help(pr.isDraft ? "Draft pull request" : "Open pull request")
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: pr.title).font(.scaled(size: 14, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(2).multilineTextAlignment(.leading)
                    HStack(spacing: 8) {
                        Text(verbatim: Theme.prNumber(pr.number)).font(.scaled(size: 12, design: .monospaced)).foregroundStyle(Theme.dim)
                        if runCount > 0 { PRRunsChip(count: runCount, open: open) { withAnimation(.snappy(duration: 0.18)) { toggleRuns(pr.number) } } }
                        BranchRef(name: pr.head)
                        if let k = pr.agent { AgentTag(kind: k) }
                        PostedIcons(pr: pr.number); FeedbackBadges(pr: pr)
                        if !c.updated, let d = pr.updatedAt {
                            Text(verbatim: shortAge(d)).font(.scaled(size: 12)).foregroundStyle(Theme.faint)
                        }
                    }
                    PRShip(pr: pr)
                    // What a dropped column would have said.
                    if !(c.review && c.risk && c.changes) {
                        HStack(spacing: 10) {
                            if !c.review { reviewCell(pr) }
                            if !c.risk { RiskLabel(risk: state.prRisks[pr.number], scanning: state.riskScanning) }
                            if !c.changes {
                                HStack(spacing: 4) { Text(verbatim: "+\(pr.additions)").foregroundStyle(Theme.good); Text(verbatim: "−\(pr.deletions)").foregroundStyle(Theme.bad) }
                                    .font(.scaled(size: 12).monospacedDigit())
                            }
                            if !c.checks { checksCell(pr) }
                        }
                    } else if !c.checks { checksCell(pr) }
                }
            }.frame(minWidth: TableCols.titleMin - 30, maxWidth: .infinity, alignment: .leading)

            if c.review { reviewCell(pr).frame(width: 128, alignment: .leading) }
            if c.checks { checksCell(pr).frame(width: 48) }
            if c.risk { RiskLabel(risk: state.prRisks[pr.number], scanning: state.riskScanning).frame(width: 68, alignment: .leading) }
            if c.changes {
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        Text(verbatim: "+\(pr.additions)").foregroundStyle(Theme.good)
                        Text(verbatim: "−\(pr.deletions)").foregroundStyle(Theme.bad)
                    }.font(.scaled(size: 12).monospacedDigit())
                    if !c.compact { DiffStat(add: pr.additions, del: pr.deletions) }
                }.frame(width: c.compact ? 92 : 150, alignment: .trailing)
            }
            if c.updated {
                Text(pr.updatedAt.map(shortAge) ?? "—").font(.scaled(size: 12).monospacedDigit()).foregroundStyle(Theme.dim)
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
                    Text(verbatim: pr.author).font(.scaled(size: 13)).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle)
                }.frame(width: 140, alignment: .leading)
            }
            actionsCell(pr)
        }
        .padding(.horizontal, 16).padding(.vertical, 6).frame(minHeight: 50)
        .background(isPicked ? Theme.accent.opacity(0.10) : .clear)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
        .contentShape(Rectangle())
        .onTapGesture { picked = pr.number; state.openPR(pr.number) }
        .contextMenu {
            if let u = pr.url { Button("Open on GitHub") { NSWorkspace.shared.open(u) } }
            Button("Open details") { state.openPR(pr.number) }
            Menu("Run job") {
                ForEach(state.jobChoices(pullRequest: true)) { c in Button(c.title) { state.run(c, pr: pr); state.section = .jobs } }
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
                if scanned { state.openPR(pr.number) }
                else {
                    Task { await state.scanWithAgent(pr.number) }
                    if !state.scanProvider.ready { state.openPR(pr.number) }          // the preview explains what's missing
                }
            } label: {
                Group {
                    if scanning { ProgressView().controlSize(.mini) }
                    else { Image(systemName: scanned ? "sparkles" : "sparkle").accessibilityHidden(true) }
                }.frame(width: 26, height: 26).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(scanned ? Theme.accent : Theme.dim).disabled(scanning)
            .help(scanning ? "An agent is reading this PR" : scanned ? "Scanned. Open the result" : "Request a risk scan from an agent").accessibilityLabel(scanning ? "An agent is reading this PR" : scanned ? "Scanned. Open the result" : "Request a risk scan from an agent")
            Button { state.openPR(pr.number) } label: { Image(systemName: "eye").accessibilityLabel("Preview this pull request").frame(width: 26, height: 26).contentShape(Rectangle()) }
                .buttonStyle(.plain).foregroundStyle(Theme.dim).help("Preview this pull request")
            PRShip(pr: pr, style: .menu)
        }.frame(width: 90, alignment: .trailing)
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
        case .passing: Image(systemName: "checkmark").font(.scaled(size: 12, weight: .bold)).foregroundStyle(Theme.good).accessibilityLabel("All checks passed").help("All checks passed")
        case .failing: Image(systemName: "xmark").font(.scaled(size: 12, weight: .bold)).foregroundStyle(Theme.bad).accessibilityLabel("Some checks failed").help("Some checks failed")
        case .pending: Image(systemName: "circle.fill").font(.scaled(size: 8)).foregroundStyle(Theme.warn).accessibilityLabel("Checks are running").help("Checks are running")
        case .none: Text("—").foregroundStyle(Theme.faint)
        }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}


/// The elbow that joins an indented PR to the one it sits on: down from above, then across to the PR's icon.
struct TreeElbow: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX + 2, y: r.minY - 6))
        p.addLine(to: CGPoint(x: r.minX + 2, y: r.midY + 2))
        p.addQuadCurve(to: CGPoint(x: r.minX + 8, y: r.midY + 8), control: CGPoint(x: r.minX + 2, y: r.midY + 8))
        p.addLine(to: CGPoint(x: r.maxX, y: r.midY + 8))
        return p
    }
}
