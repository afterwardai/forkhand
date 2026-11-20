import SwiftUI
import AppKit
import BetterGitCore

extension InboxKind {
    var color: Color {
        switch self {
        case .reviewRequested: Theme.accent
        case .conflicts, .changesRequested, .ciFailing: Theme.bad
        case .needsRestack: Theme.warn
        case .readyToMerge: Theme.good
        case .unpushedWork: Theme.bad
        case .idleChanges: Theme.warn
        }
    }

    var icon: String {
        switch self {
        case .reviewRequested: "eye"
        case .conflicts: "arrow.triangle.merge"
        case .changesRequested: "plusminus"
        case .ciFailing: "xmark.circle"
        case .needsRestack: "arrow.triangle.2.circlepath"
        case .readyToMerge: "checkmark.circle"
        case .unpushedWork: "icloud.slash"
        case .idleChanges: "pencil"
        }
    }
}

struct InboxView: View {
    @Environment(AppState.self) private var state
    @AppStorage("inboxWidth") private var listWidth = 380.0
    @State private var selectedID: String? = Snapshot.file
    @State private var collapsed: Set<InboxKind> = Snapshot.active ? [] : [.unpushedWork, .idleChanges]

    var body: some View {
        let items = state.inboxItems
        // Pull requests open in the drawer; only items without one (agent worktrees) are read here.
        let selected = items.first { $0.id == selectedID && $0.pr == nil }
        GeometryReader { geo in
            let compact = geo.size.width < 820
            let w = CGFloat(min(listWidth, Double(geo.size.width) * 0.45))
            HStack(spacing: 0) {
                if !compact || selected == nil {
                    list(items)
                        .frame(width: compact || selected == nil ? geo.size.width : w, height: geo.size.height, alignment: .top)
                        .clipped()
                        .background(Theme.bg)
                    if !compact && selected != nil { ResizeHandle(width: $listWidth, range: 300...560, direction: 1, reset: 380) }
                }
                if selected != nil {
                    detail(selected, items: items, showBack: compact)
                        .frame(maxWidth: .infinity)
                        .frame(height: geo.size.height, alignment: .top)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .task(id: state.repo?.url.path ?? "") { if !Snapshot.active { await state.loadInbox() } }
        .onChange(of: items.map(\.id)) { _, ids in
            // Keep the selection valid as items come and go (dismissed, merged, fixed).
            if let s = selectedID, !ids.contains(s) { selectedID = nil }
        }
    }

    // MARK: list

    private func list(_ items: [InboxItem]) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Inbox").font(.system(size: 20, weight: .semibold))
                if !items.isEmpty { Counter(n: items.count) }
                if state.inboxLoading || state.fleetLoading { ProgressView().controlSize(.small) }
                Spacer()
                if !state.inboxDismissed.isEmpty {
                    Menu {
                        Button("Bring back \(state.inboxDismissed.count) dismissed") { state.restoreDismissed() }
                    } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            Rectangle().fill(Theme.line).frame(height: 1)

            if state.githubUser == nil && state.inboxLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if state.githubUser == nil {
                ContentUnavailableView("Can't tell who you are on GitHub", systemImage: "person.crop.circle.badge.exclamationmark",
                                       description: Text("Run `gh auth login` in Terminal, then reopen this tab."))
            } else if items.isEmpty {
                ContentUnavailableView {
                    Label("Nothing needs you", systemImage: "checkmark.circle")
                } description: {
                    Text(state.fleetLoading ? "Still checking your agent worktrees…" : "No reviews waiting, nothing red, no conflicts, no unpushed agent work.")
                }
            } else {
                SnapScroll(spacing: 0) {
                    ForEach(InboxKind.allCases, id: \.self) { kind in
                        let group = items.filter { $0.kind == kind }
                        if !group.isEmpty {
                            groupHeader(kind, count: group.count)
                            if !collapsed.contains(kind) { ForEach(group) { row($0) } }
                        }
                    }
                }
            }
        }
    }

    private func groupHeader(_ kind: InboxKind, count: Int) -> some View {
        let open = !collapsed.contains(kind)
        return Button {
            if open { collapsed.insert(kind) } else { collapsed.remove(kind) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.faint)
                    .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 12)
                Image(systemName: kind.icon).font(.system(size: 12)).foregroundStyle(kind.color)
                Text(kind.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.text)
                Spacer()
                Counter(n: count)
            }
            .padding(.horizontal, 14).frame(height: 34).background(Theme.panel).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func row(_ item: InboxItem) -> some View {
        let isSelected = item.id == selectedID
        return Button { selectedID = item.id; if let pr = item.pr { state.openPR(pr.number) } } label: {
            HStack(alignment: .top, spacing: 10) {
                if let pr = item.pr { Avatar(login: pr.author, size: 22).padding(.top, 1) }
                else { Image(systemName: "cpu").font(.system(size: 12)).foregroundStyle(Theme.done).frame(width: 22, height: 22) }
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: item.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    Text(verbatim: item.detail).font(.system(size: 12)).foregroundStyle(Theme.dim).lineLimit(2).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 3) {
                    if let pr = item.pr {
                        Text(verbatim: Theme.prNumber(pr.number)).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Theme.faint)
                        RiskLabel(risk: state.prRisks[pr.number], scanning: false)
                    }
                    if let d = item.date { Text(verbatim: shortAge(d)).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.faint) }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? Theme.accent.opacity(0.12) : .clear)

            .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    // MARK: detail

    @ViewBuilder private func detail(_ item: InboxItem?, items: [InboxItem], showBack: Bool) -> some View {
        if let item {
            VStack(spacing: 0) {
                if showBack {
                    HStack {
                        Button { selectedID = nil } label: { Label("Inbox", systemImage: "chevron.left") }.buttonStyle(.plain)
                            .foregroundStyle(Theme.accent).font(.system(size: 13))
                        Spacer()
                    }.padding(.horizontal, 14).frame(height: 36).background(Theme.panel)
                    Rectangle().fill(Theme.line).frame(height: 1)
                }
                if let pr = item.pr { PRDetailPane(item: item, pr: pr, onDismiss: { state.dismiss(item); selectedID = nil }).id(item.id) }
                else { WorktreeDetailPane(item: item, onDismiss: { state.dismiss(item); selectedID = nil }) }
            }
            .background(Theme.bg)
        } else {
            ContentUnavailableView("Select an item", systemImage: "tray",
                                   description: Text("Each one shows why it needs you, what to read first, and a prompt you can hand to an agent."))
        }
    }
}

// MARK: Pull request

/// A pull request read in full: header, risk, intent, feedback, reading order and diff. In the Inbox it also says why the PR is
/// there and can be dismissed; opened from elsewhere (`item` nil) it is just the PR.
struct PRDetailPane: View {
    @Environment(AppState.self) private var state
    var item: InboxItem? = nil
    let pr: PullRequest
    var onDismiss: (() -> Void)? = nil
    var onJobStarted: (() -> Void)? = nil
    /// Set when the pane is inside a drawer, so jobs it starts open beside it.
    var drawerID: UUID? = nil
    @State private var chosenPath: String?
    @State private var copied = false

    var body: some View {
        let detail = state.prDetails[pr.number]
        let risk = detail?.risk ?? []
        let comments = state.prComments[pr.number] ?? []
        let patch = state.prPatches[pr.number] ?? []
        let path = chosenPath ?? Snapshot.file2 ?? risk.first(where: { $0.category != .generated })?.path ?? risk.first?.path
        let file = patch.first { $0.path == path }

        PageScroll {
            VStack(alignment: .leading, spacing: 16) {
                header(detail)
                if item != nil { why }
                RiskCard(number: pr.number)
                IntentCard(sessions: SessionLinker.sessions(in: state.sessions, forPR: pr.number, branch: pr.head),
                           loading: state.sessionsLoading || !state.sessionsLoaded, prFiles: detail?.files.map(\.path))
                actions(detail, comments)
                if state.prDetailLoading.contains(pr.number) && detail == nil { loadingBox }
                if let e = state.prDetailError[pr.number] { errorBox(e) }
                if let d = detail {
                    if !d.failing.isEmpty { failingBox(d.failing) }
                    if !(d.changesRequested.isEmpty && comments.isEmpty) { feedbackBox(d, comments) }
                    filesBox(risk, selected: path)
                }
            }.padding(16)
        }
        .task(id: pr.number) { if !Snapshot.active { await state.loadPRDetail(pr.number) } }
    }

    // MARK: pieces

    private func header(_ d: PRDetail?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HoverLink(text: pr.title, url: pr.url, font: .system(size: 18, weight: .semibold), color: Theme.text)
            HStack(spacing: 8) {
                Text(verbatim: Theme.prNumber(pr.number)).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(Theme.dim)
                BranchRef(name: pr.head)
                Text("into").font(.system(size: 12)).foregroundStyle(Theme.faint)
                BranchRef(name: pr.base)
                if let k = pr.agent { AgentTag(kind: k) }
                PRBadges(pr: pr)
            }
            HStack(spacing: 8) {
                Avatar(login: pr.author, size: 20)
                Text(verbatim: pr.author).font(.system(size: 13)).foregroundStyle(Theme.dim)
                Text(verbatim: "+\(pr.additions)").foregroundStyle(Theme.good)
                Text(verbatim: "−\(pr.deletions)").foregroundStyle(Theme.bad)
                if let d = d { Text(verbatim: "\(d.files.count) files").foregroundStyle(Theme.dim) }
            }.font(.system(size: 12.5).monospacedDigit())
        }
    }

    @ViewBuilder private var why: some View {
        if let item {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: item.kind.icon).foregroundStyle(item.kind.color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.kind.title).font(.system(size: 13, weight: .semibold))
                    Text(verbatim: item.detail).font(.system(size: 12.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(item.kind.color.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func actions(_ d: PRDetail?, _ comments: [InlineComment]) -> some View {
        let worktree = state.fleet.first { $0.branch == pr.head }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { actionButtons(d, comments, worktree) }
            VStack(alignment: .leading, spacing: 8) { HStack(spacing: 8) { actionButtons(d, comments, worktree) } }
        }
    }

    @ViewBuilder private func actionButtons(_ d: PRDetail?, _ comments: [InlineComment], _ worktree: FleetEntry?) -> some View {
        Button {
            let text = AgentPrompt.forPullRequest(pr, kind: item?.kind ?? .reviewRequested, detail: d, comments: comments, base: state.fleetBase.isEmpty ? "origin/main" : state.fleetBase)
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
            copied = true
            Task { try? await Task.sleep(for: .seconds(2)); copied = false }
        } label: {
            Label(copied ? "Copied" : ((item?.kind ?? .reviewRequested) == .reviewRequested ? "Copy review brief" : "Copy prompt for an agent"),
                  systemImage: copied ? "checkmark" : "sparkles")
        }
        .buttonStyle(PrimerButtonStyle(accent: true))
        .help("Everything an agent needs to act on this: the goal, failing checks, review feedback, and the riskiest files.")
        RunJobMenu(pr: pr, drawer: drawerID, after: onJobStarted)
        if let w = worktree {
            Button { Task { await state.open(URL(fileURLWithPath: w.path)) } } label: { Label("Open worktree", systemImage: "rectangle.stack") }
                .buttonStyle(PrimerButtonStyle())
        }
        Spacer(minLength: 0)
        if let onDismiss {
            Button(action: onDismiss) { Label("Dismiss", systemImage: "eye.slash") }.buttonStyle(PrimerButtonStyle())
                .help("Hide this until the pull request changes")
        }
    }

    private var loadingBox: some View {
        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading the pull request…").foregroundStyle(Theme.dim) }
            .font(.system(size: 13)).padding(14)
    }

    private func errorBox(_ e: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn)
            Text(verbatim: e).font(.system(size: 12.5))
            Spacer()
            Button("Try again") { Task { await state.loadPRDetail(pr.number) } }.buttonStyle(PrimerButtonStyle())
        }.padding(12).background(Theme.warn.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
    }

    private func failingBox(_ f: [FailingCheck]) -> some View {
        Box(title: "Failing checks", count: f.count) {
            VStack(spacing: 0) {
                ForEach(f, id: \.name) { c in
                    HStack(spacing: 10) {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.bad)
                        HoverLink(text: c.name, url: c.url, font: .system(size: 13), color: Theme.text)
                        Spacer()
                    }
                    .padding(.horizontal, 14).frame(height: 36)
                    .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
                }
            }
        }
    }

    private func feedbackBox(_ d: PRDetail, _ comments: [InlineComment]) -> some View {
        Box(title: "Review feedback", count: d.changesRequested.count + comments.count) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(d.changesRequested, id: \.author) { r in
                    HStack(alignment: .top, spacing: 10) {
                        Avatar(login: r.author, size: 22)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(verbatim: r.author).font(.system(size: 13, weight: .semibold))
                                Pill(text: "Changes requested", color: Theme.bad)
                            }
                            Text(verbatim: r.body.isEmpty ? "No summary." : r.body).font(.system(size: 12.5)).foregroundStyle(Theme.text)
                                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                    }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
                }
                ForEach(Array(comments.prefix(12).enumerated()), id: \.offset) { _, c in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: (c.line.map { "\(c.path):\($0)" } ?? c.path)).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Theme.accent)
                        Text(verbatim: "@\(c.author)  \(c.body)").font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
                }
                if comments.count > 12 {
                    Text(verbatim: "\(comments.count - 12) more inline comments on GitHub.").font(.system(size: 12)).foregroundStyle(Theme.dim).padding(12)
                }
            }
        }
    }

    /// The files in reading order and the diff of the chosen one, side by side, with a button to give it the whole window.
    private func filesBox(_ risk: [RiskFile], selected: String?) -> some View {
        Box(title: "Files", count: risk.count, trailing: AnyView(HStack(spacing: 8) {
            Text("Riskiest first").font(.system(size: 12)).foregroundStyle(Theme.dim)
            IconButton(symbol: "arrow.up.left.and.arrow.down.right", help: "Read the code full screen") { state.fullReview = FullReview(pr: pr.number, path: selected) }
        })) {
            ReviewSplit(pr: pr, selected: $chosenPath, listDefault: 200).frame(height: 560)
        }
    }

    private func readingOrder(_ risk: [RiskFile], selected: String?) -> some View {
        Box(title: "Reading order", count: risk.count, trailing: AnyView(
            Text("Riskiest first").font(.system(size: 12)).foregroundStyle(Theme.dim))) {
            VStack(spacing: 0) {
                ForEach(risk.prefix(Snapshot.active ? 8 : 400)) { r in
                    let isSel = r.path == selected
                    HStack(spacing: 10) {
                        RiskMeter(score: r.score).frame(width: 38)
                        Pill(text: r.category.rawValue, color: r.category == .generated ? Theme.faint : Theme.dim)
                        (Text(verbatim: (r.path as NSString).deletingLastPathComponent.isEmpty ? "" : (r.path as NSString).deletingLastPathComponent + "/").foregroundStyle(Theme.dim)
                         + Text(verbatim: (r.path as NSString).lastPathComponent).foregroundStyle(Theme.text).fontWeight(.medium))
                            .font(.system(size: 12.5)).lineLimit(1).truncationMode(.head)
                        Spacer(minLength: 6)
                        ForEach(r.reasons.filter { !["Generated", r.category.rawValue].contains($0) }.prefix(1), id: \.self) { why in
                            Text(verbatim: why).font(.system(size: 11.5)).foregroundStyle(Theme.warn).lineLimit(1)
                        }
                        Text(verbatim: "+\(r.additions)").foregroundStyle(Theme.good)
                        Text(verbatim: "−\(r.deletions)").foregroundStyle(Theme.bad)
                    }
                    .font(.system(size: 12).monospacedDigit())
                    .padding(.horizontal, 14).frame(height: 34)
                    .background(isSel ? Theme.accent.opacity(0.12) : .clear)

                    .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
                    .contentShape(Rectangle())
                    .onTapGesture { chosenPath = r.path }
                }
            }
        }
    }

    @ViewBuilder private func diffBlock(_ file: FileDiff?, loading: Bool) -> some View {
        if let file {
            DiffViewer(file: file, fitUpTo: 560).id(file.id)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
        } else if loading {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Loading the diff…").foregroundStyle(Theme.dim) }.font(.system(size: 13)).padding(14)
        }
    }
}

struct RiskMeter: View {
    let score: Int
    var body: some View {
        let color: Color = score >= 80 ? Theme.bad : score >= 60 ? Theme.warn : score >= 35 ? Theme.accent : Theme.faint
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color(hex: 0x6E7681, opacity: 0.3))
                Capsule().fill(color).frame(width: max(4, g.size.width * CGFloat(score) / 100))
            }
        }.frame(height: 5).help("Risk \(score) of 100")
    }
}

// MARK: Agent worktree

struct WorktreeDetailPane: View {
    @Environment(AppState.self) private var state
    let item: InboxItem
    let onDismiss: () -> Void
    @State private var copied = false

    var body: some View {
        let entry = state.fleet.first { $0.path == item.worktreePath }
        PageScroll {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: item.title).font(.system(size: 18, weight: .semibold))
                    HStack(spacing: 8) {
                        if let b = entry?.branch { BranchRef(name: b) }
                        if let k = entry?.agent { AgentTag(kind: k) }
                        if let e = entry { StatusPill(status: state.fleetStatus(e), running: state.runningAgent(in: e)?.kind) }
                    }
                    if let e = entry, !e.lastSubject.isEmpty {
                        Text(verbatim: "Last commit: " + e.lastSubject).font(.system(size: 12.5)).foregroundStyle(Theme.dim)
                    }
                }
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: item.kind.icon).foregroundStyle(item.kind.color)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.kind.title).font(.system(size: 13, weight: .semibold))
                        Text(verbatim: item.detail).font(.system(size: 12.5)).foregroundStyle(Theme.dim)
                    }
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(item.kind.color.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))

                if let e = entry {
                    IntentCard(sessions: SessionLinker.sessions(in: state.sessions, forWorktree: e.path, branch: e.branch),
                               loading: state.sessionsLoading || !state.sessionsLoaded)
                }

                HStack(spacing: 8) {
                    Button {
                        guard let e = entry else { return }
                        let text = AgentPrompt.forWorktree(name: e.name, branch: e.branch, unpushed: e.unpushed, dirty: e.dirtyFiles,
                                                           base: state.fleetBase.isEmpty ? "origin/main" : state.fleetBase)
                        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
                        copied = true
                        Task { try? await Task.sleep(for: .seconds(2)); copied = false }
                    } label: { Label(copied ? "Copied" : "Copy prompt for an agent", systemImage: copied ? "checkmark" : "sparkles") }
                        .buttonStyle(PrimerButtonStyle(accent: true))
                    if let p = item.worktreePath {
                        Button { Task { await state.open(URL(fileURLWithPath: p)) } } label: { Label("Open worktree", systemImage: "rectangle.stack") }
                            .buttonStyle(PrimerButtonStyle())
                        Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) } label: { Label("Reveal in Finder", systemImage: "folder") }
                            .buttonStyle(PrimerButtonStyle())
                    }
                    Spacer(minLength: 0)
                    Button(action: onDismiss) { Label("Dismiss", systemImage: "eye.slash") }.buttonStyle(PrimerButtonStyle())
                }

                if let e = entry, !e.dirtyFiles.isEmpty {
                    Box(title: "Uncommitted files", count: e.dirtyFiles.count) {
                        VStack(spacing: 0) {
                            ForEach(e.dirtyFiles.prefix(40), id: \.self) { f in
                                Text(verbatim: f).font(.system(size: 12.5, design: .monospaced)).lineLimit(1).truncationMode(.head)
                                    .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                                    .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
                            }
                        }
                    }
                }
            }.padding(16)
        }
    }
}
