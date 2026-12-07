import SwiftUI
import ForkhandCore

/// A pull request or a run opened as a page.
struct ViewPage: View {
    @Environment(AppState.self) private var state
    let item: DrawerItem
    var body: some View {
        switch item.kind {
        case .pr(let n):
            if let pr = state.pullRequest(n) { PRPage(pr: pr, viewID: item.id) }
            else { missing("Pull request \(Theme.prNumber(n)) isn't loaded. It may be closed or in another repository.") }
        case .run(let id):
            if let run = state.jobRun(id) { RunDrawer(run: run, drawerID: item.id, isLast: true) } else { missing("That run was deleted.") }
        }
    }
    private func missing(_ text: String) -> some View {
        VStack(spacing: 12) {
            Text(text).font(Theme.Font.body).foregroundStyle(Theme.mutedForeground).multilineTextAlignment(.center)
            Button("Close this view") { state.closeDrawer(item.id) }.buttonStyle(PrimerButtonStyle())
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

enum PRTab: String, CaseIterable, Hashable {
    case overview, commits, checks, files, runs
    var title: String { switch self { case .overview: "Overview"; case .commits: "Commits"; case .checks: "Checks"; case .files: "Files changed"; case .runs: "Agent runs" } }
}

/// A pull request as a page, laid out the way GitHub lays one out so nothing has to be relearned: the title and state on top, tabs for the
/// overview, commits, checks and files, a box that says what stands between it and a merge, the description, the conversation, and a side
/// column. What is ours sits in the same places: the agent jobs and their runs, the risk reading, and a chat with an agent about the change.
struct PRPage: View {
    @Environment(AppState.self) private var state
    let pr: PullRequest
    let viewID: UUID
    /// Inside another page's side pane (History): no close button, since there is no view to close.
    var embedded = false
    @State private var tab: PRTab = Snapshot.prTab ?? .overview
    @State private var chosenPath: String?
    /// The tab whose page is on screen. It follows `tab` one turn of the run loop later.
    @State private var built: PRTab? = Snapshot.active ? (Snapshot.prTab ?? .overview) : nil
    @State private var width: CGFloat = 0
    /// The same page in a narrow pane: smaller margins, the three meters stacked, short tab names, and the file list above the diff.
    private var compact: Bool { width > 0 && width < 640 }
    private var gutter: CGFloat { compact ? 12 : 20 }

    var body: some View {
        let detail = state.prDetails[pr.number]
        VStack(spacing: 0) {
            header(detail)
            tabs(detail)
            Group {
                // The tab you chose is marked at once; its page is built a moment later, after the window has drawn that, so a heavy tab does not
                // make the click feel dead.
                if built != tab {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else { switch tab {
                case .overview: overview(detail)
                case .commits: PageScroll { VStack(alignment: .leading, spacing: 16) { CommitsCard(pr: pr); if (state.prCommits[pr.number] ?? []).isEmpty { note(state.prCommitsLoading.contains(pr.number) ? "Reading the commits…" : "No commits were found.") } }.padding(gutter).frame(maxWidth: 900, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading) }
                case .checks: checks(detail)
                case .files: ReviewSplit(pr: pr, selected: $chosenPath, listDefault: 280, stacked: compact)
                case .runs: runs
                } }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(Theme.background)
        .measuredWidth($width)
        .task(id: tab) {
            if built == tab { return }
            built = nil
            try? await Task.sleep(for: .milliseconds(30))
            built = tab
        }
        .task(id: pr.number) { if !Snapshot.active { await state.loadPRDetail(pr.number); await state.loadFeedback(pr.number); await state.loadPRCommits(pr.number) } }
    }

    // MARK: header

    private func header(_ d: PRDetail?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                (Text(verbatim: pr.title).foregroundStyle(Theme.foreground) + Text(verbatim: "  " + Theme.prNumber(pr.number)).foregroundStyle(Theme.faint))
                    .font(.scaled(size: compact ? 17 : 22, weight: .semibold)).lineLimit(compact ? 3 : 2).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Spacer(minLength: 12)
                if let u = pr.url ?? state.prURL(pr.number) {
                    if compact { Button { NSWorkspace.shared.open(u) } label: { Image(systemName: "arrow.up.right.square").font(.scaled(size: 11)).accessibilityLabel("View on GitHub") }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .icon)).help("View on GitHub") }
                    else { Button { NSWorkspace.shared.open(u) } label: { Label("View on GitHub", systemImage: "arrow.up.right.square") }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm)) }
                }
                if embedded { Button { state.openPR(pr.number) } label: { Image(systemName: "arrow.up.left.and.arrow.down.right").font(.scaled(size: 11)).accessibilityLabel("Open this pull request as a full page") }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .icon)).help("Open this pull request as a full page") }
                else { DrawerClose(id: viewID, isLast: true) }
            }
            FlowLayout(spacing: 8) {
                statePill
                HStack(spacing: 6) {
                    Avatar(login: pr.author, size: 18)
                    Text(verbatim: pr.author).font(Theme.Font.bodyStrong)
                    if let t = pr.updatedAt { Text("updated \(t.formatted(.relative(presentation: .named)))").font(Theme.Font.body).foregroundStyle(Theme.mutedForeground) }
                }
                HStack(spacing: 6) {
                    branch(pr.base)
                    Image(systemName: "arrow.left").font(.scaled(size: 10, weight: .semibold)).foregroundStyle(Theme.faint).accessibilityHidden(true)
                    branch(pr.head)
                }
                HStack(spacing: 6) {
                    Text(verbatim: "+\(pr.additions)").foregroundStyle(Theme.success); Text(verbatim: "−\(pr.deletions)").foregroundStyle(Theme.danger)
                    DiffStat(add: pr.additions, del: pr.deletions)
                }.font(Theme.Font.mono.monospacedDigit())
                PostedIcons(pr: pr.number)
                LiveBadge(pr: pr.number)
            }
        }
        .padding(.horizontal, compact ? 14 : 24).padding(.top, compact ? 14 : 20).padding(.bottom, compact ? 8 : 12).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var statePill: some View {
        let (text, color, icon): (String, Color, String) =
            pr.isDraft ? ("Draft", Theme.mutedForeground, "circle.dashed")
            : pr.review == .approved ? ("Approved", Theme.success, "checkmark")
            : pr.review == .changesRequested ? ("Changes requested", Theme.danger, "plusminus")
            : ("Open", Theme.success, "arrow.triangle.pull")
        return Label(text, systemImage: icon).font(.scaled(size: 12.5, weight: .semibold)).foregroundStyle(pr.isDraft ? Theme.foreground : .white)
            .padding(.horizontal, 10).frame(height: 23).background(pr.isDraft ? Theme.accentFill : color.opacity(0.85), in: Capsule())
    }

    private func branch(_ name: String) -> some View {
        Text(verbatim: name).font(Theme.Font.mono).foregroundStyle(Theme.info).lineLimit(1).truncationMode(.middle)
            .padding(.horizontal, 7).padding(.vertical, 2).background(Theme.info.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.Radius.sm)).frame(maxWidth: 320)
    }

    private func tabs(_ d: PRDetail?) -> some View {
        let runCount = state.jobRuns.filter { $0.prNumber == pr.number }.count
        let count: (PRTab) -> Int? = { t in
            switch t {
            case .commits: state.prCommits[pr.number]?.count
            case .checks: (d?.failing.count ?? 0) > 0 ? d?.failing.count : nil
            case .files: d?.files.count
            case .runs: runCount > 0 ? runCount : nil
            case .overview: nil
            }
        }
        let short: (PRTab) -> String = { $0 == .files ? "Files" : $0 == .runs ? "Runs" : $0.title }
        let bar = UnderlineTabs(items: PRTab.allCases.map { (value: $0, title: compact ? short($0) : $0.title, count: count($0)) }, selection: $tab).padding(.horizontal, compact ? 4 : 14)
        // In a pane too narrow for five tabs the bar scrolls sideways instead of squeezing the page.
        return Group { if compact && !Snapshot.active { ScrollView(.horizontal, showsIndicators: false) { bar.frame(minWidth: width) } } else { bar } }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(Theme.Font.body).foregroundStyle(Theme.mutedForeground).padding(.vertical, 24).frame(maxWidth: .infinity)
    }

    // MARK: overview

    private func overview(_ d: PRDetail?) -> some View {
        let item = state.inboxItems.first { $0.id == "pr:\(pr.number)" }
        return PageScroll {
            Adaptive(width: width, breakpoint: 980, side: 320, spacing: compact ? 16 : 28) {
                VStack(alignment: .leading, spacing: 16) {
                    mergeBox(d)
                    PRShip(pr: pr, style: .bar)
                    PRActionsBar(pr: pr)
                    if item != nil { PRDetailPane(item: item, pr: pr, drawerID: viewID, only: .why) }
                    description(d)
                    RiskCard(number: pr.number)
                    FeedbackCard(pr: pr, drawerID: viewID)
                    Box(title: "Ask an agent", icon: "sparkles") { PRChat(pr: pr) }
                }.frame(maxWidth: .infinity, alignment: .topLeading)
            } second: {
                side(item)
            }
            .padding(gutter)
        }
    }

    /// What stands between this pull request and a merge: the state in a sentence, then checks, comments and approvals, each with a bar.
    private func mergeBox(_ d: PRDetail?) -> some View {
        let fb = state.feedbackSummaries[pr.number]
        let (title, sub, color, icon): (String, String, Color, String) = {
            if pr.isDraft { return ("Draft", "Mark it ready for review on GitHub when you want reviews.", Theme.mutedForeground, "circle.dashed") }
            if pr.mergeable == .conflicting { return ("Conflicts with \(pr.base)", "It can't merge until the conflicts are resolved.", Theme.danger, "arrow.triangle.merge") }
            if pr.checks == .failing { return ("Checks are failing", "Fix them, or ask an agent to with Fix CI.", Theme.danger, "xmark.circle.fill") }
            if pr.review == .changesRequested { return ("Changes requested", "A reviewer asked for changes before this merges.", Theme.danger, "plusminus.circle.fill") }
            if pr.review == .approved && pr.checks != .pending { return ("Ready to merge", "Approved, and nothing is failing.", Theme.success, "checkmark.circle.fill") }
            if pr.checks == .pending { return ("Checks are running", "Waiting for CI to finish.", Theme.warning, "clock") }
            return ("Waiting for review", "No approval yet.", Theme.warning, "eye")
        }()
        let checks: (String, Color, Double) = switch pr.checks {
        case .passing: ("Passing", Theme.success, 1)
        case .failing: ("\(d?.failing.count ?? 1) failing", Theme.danger, 1)
        case .pending: ("Running", Theme.warning, 0.5)
        case .none: ("None reported", Theme.faint, 0)
        }
        let comments: (String, Color, Double) = {
            guard let fb else { return ("Not read yet", Theme.faint, 0) }
            if fb.unresolved > 0 { return ("\(fb.unresolved) open", Theme.warning, Double(fb.resolved) / Double(max(fb.resolved + fb.unresolved, 1))) }
            return (fb.resolved > 0 ? "All \(fb.resolved) resolved" : "None", fb.resolved > 0 ? Theme.success : Theme.faint, fb.resolved > 0 ? 1 : 0)
        }()
        let approvals: (String, Color, Double) = {
            if let c = fb?.changes, !c.isEmpty { return ("Changes requested by \(c.joined(separator: ", "))", Theme.danger, 1) }
            if let a = fb?.approved, !a.isEmpty { return ("Approved by \(a.joined(separator: ", "))", Theme.success, 1) }
            if pr.review == .approved { return ("Approved", Theme.success, 1) }
            if let r = fb?.requested, !r.isEmpty { return ("Waiting on \(r.joined(separator: ", "))", Theme.warning, 1) }
            return (pr.review == .required ? "1 still required" : "None yet", Theme.warning, pr.review == .required ? 1 : 0)
        }()
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.scaled(size: 16)).foregroundStyle(color).frame(width: 34, height: 34).background(color.opacity(0.14), in: Circle()).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Theme.Font.headline)
                    Text(sub).font(Theme.Font.body).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
            }.padding(12)
            Rectangle().fill(Theme.lineMuted).frame(height: 1)
            if compact {
                VStack(spacing: 0) {
                    meter("Checks", checks.0, checks.1, checks.2) { tab = .checks }
                    Rectangle().fill(Theme.lineMuted).frame(height: 1)
                    meter("Comments", comments.0, comments.1, comments.2, action: nil)
                    Rectangle().fill(Theme.lineMuted).frame(height: 1)
                    meter("Approvals", approvals.0, approvals.1, approvals.2, action: nil)
                }
            } else {
                HStack(spacing: 0) {
                    meter("Checks", checks.0, checks.1, checks.2) { tab = .checks }
                    Rectangle().fill(Theme.lineMuted).frame(width: 1)
                    meter("Comments", comments.0, comments.1, comments.2, action: nil)
                    Rectangle().fill(Theme.lineMuted).frame(width: 1)
                    meter("Approvals", approvals.0, approvals.1, approvals.2, action: nil)
                }.fixedSize(horizontal: false, vertical: true)
            }
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
    }

    private func meter(_ label: String, _ value: String, _ color: Color, _ fill: Double, action: (() -> Void)?) -> some View {
        Button { action?() } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(label).font(Theme.Font.bodyStrong)
                    Text(verbatim: value).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).lineLimit(1)
                    Spacer(minLength: 4)
                    if action != nil { Image(systemName: "chevron.right").font(.scaled(size: 9, weight: .semibold)).foregroundStyle(Theme.faint).accessibilityHidden(true) }
                }
                ThinBar(value: fill, tone: color, height: 5)
            }
            .padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(action == nil)
    }

    private func description(_ d: PRDetail?) -> some View {
        Box(title: "Description") {
            Group {
                if let body = d?.body.trimmingCharacters(in: .whitespacesAndNewlines), !body.isEmpty { MarkdownView(text: body) }
                else if d == nil { HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading the pull request…").foregroundStyle(Theme.mutedForeground) }.font(Theme.Font.body) }
                else { Text("No description.").font(Theme.Font.body).foregroundStyle(Theme.mutedForeground) }
            }.padding(13).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: side column

    private func side(_ item: InboxItem?) -> some View {
        let fb = state.feedback[pr.number]
        let people: [(String, PRFeedback.State)] = fb.map { $0.reviewers.map { ($0.login, $0.state) } } ?? pr.reviewers.map { ($0, .requested) }
        return VStack(alignment: .leading, spacing: 0) {
            JobBar(pr: pr, drawerID: viewID).clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card))
            sideSection("Reviewers") {
                if people.isEmpty { Text("No reviewers yet").font(Theme.Font.body).foregroundStyle(Theme.mutedForeground) }
                ForEach(people, id: \.0) { who, st in
                    HStack(spacing: 8) {
                        Avatar(login: who, size: 20)
                        Text(verbatim: who).font(Theme.Font.bodyStrong).lineLimit(1)
                        Spacer(minLength: 4)
                        Circle().fill(st == .approved ? Theme.success : st == .changesRequested ? Theme.danger : st == .requested ? Theme.warning : Theme.faint).frame(width: 8, height: 8)
                            .help(st == .approved ? "Approved" : st == .changesRequested ? "Asked for changes" : st == .requested ? "Review requested" : "Commented").accessibilityLabel(st == .approved ? "Approved" : st == .changesRequested ? "Asked for changes" : st == .requested ? "Review requested" : "Commented")
                    }
                }
            }
            RelatedBar(pr: pr, drawerID: viewID).clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card)).padding(.bottom, 16)
            sideSection("Actions") { PRDetailPane(item: item, pr: pr, onDismiss: item == nil ? nil : { if let item { state.dismiss(item) }; state.closeDrawer(viewID) }, drawerID: viewID, only: .actions) }
            sideSection("Intent") {
                IntentCard(sessions: SessionLinker.sessions(in: state.sessions, forPR: pr.number, branch: pr.head),
                           loading: state.sessionsLoading || !state.sessionsLoaded, prFiles: state.prDetails[pr.number]?.files.map(\.path), heading: "Agent session")
            }
        }
    }

    private func sideSection<V: View>(_ title: String, @ViewBuilder _ content: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(Theme.Font.micro).foregroundStyle(Theme.faint)
            content()
        }
        .padding(.vertical, 13).frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
    }

    // MARK: checks and runs

    private func checks(_ d: PRDetail?) -> some View {
        PageScroll {
            VStack(alignment: .leading, spacing: 16) {
                let (text, color): (String, Color) = switch pr.checks {
                case .passing: ("Every check passes.", Theme.success); case .failing: ("\(d?.failing.count ?? 1) check\((d?.failing.count ?? 1) == 1 ? " is" : "s are") failing.", Theme.danger)
                case .pending: ("Checks are still running.", Theme.warning); case .none: ("No checks were reported for this pull request.", Theme.mutedForeground)
                }
                HStack(spacing: 10) {
                    Circle().fill(color).frame(width: 8, height: 8).accessibilityHidden(true)
                    Text(text).font(Theme.Font.headline)
                    Spacer()
                    if pr.checks == .failing { Button { if let id = state.runJob(.fixCI, pr: pr) { state.openRun(id) } } label: { Label("Fix CI with an agent", systemImage: "sparkles") }.buttonStyle(PrimerButtonStyle(variant: .agent, size: .sm)).disabled(!state.scanProvider.ready) }
                    if let u = (pr.url ?? state.prURL(pr.number)).flatMap({ URL(string: $0.absoluteString + "/checks") }) {
                        Button { NSWorkspace.shared.open(u) } label: { Label("All checks on GitHub", systemImage: "arrow.up.right.square") }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm))
                    }
                }
                PRDetailPane(pr: pr, drawerID: viewID, only: .checks)
            }.padding(gutter).frame(maxWidth: 900, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var runs: some View { RunsWorkspace(pr: pr, viewID: viewID, stacked: compact) }
}

/// "Views" in the top bar: every pull request and run you have opened. Click one to go to it; ⌘-click anything elsewhere to add it here without leaving.
struct ViewsButton: View {
    @Environment(AppState.self) private var state
    @State private var open = false
    var compact = false
    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 7) {
                Image(systemName: "square.on.square").font(.scaled(size: 13, weight: .medium)).accessibilityHidden(true)
                if !compact { Text("Views").font(.scaled(size: 13, weight: .medium)) }
                if !state.drawers.isEmpty { Counter(n: state.drawers.count) }
                Image(systemName: "chevron.down").font(.scaled(size: 9, weight: .semibold)).foregroundStyle(Theme.faint).accessibilityHidden(true)
            }
            .foregroundStyle(state.activeView != nil ? Theme.foreground : Theme.mutedForeground)
            .padding(.horizontal, 12).frame(maxHeight: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Pull requests and runs you have opened. ⌘-click one anywhere to add it here.")
        .popover(isPresented: $open, arrowEdge: .bottom) { ViewsPopover(open: $open) }
    }
}

/// The Views menu: what you have open, searched, sorted, and gathered into stacks.
struct ViewsPopover: View {
    @Environment(AppState.self) private var state
    @Binding var open: Bool
    @State private var query = ""
    @AppStorage("viewsSort") private var sortRaw = ViewsList.Sort.newest.rawValue

    private var sort: ViewsList.Sort { ViewsList.Sort(rawValue: sortRaw) ?? .newest }

    private var items: [ViewsList.Item] {
        state.drawers.map { d in
            switch d.kind {
            case .pr(let n):
                let p = state.pullRequest(n)
                return ViewsList.Item(id: d.id.uuidString, pr: n, isRun: false, title: p?.title ?? "Pull request", date: p?.updatedAt)
            case .run(let id):
                let r = state.jobRun(id)
                return ViewsList.Item(id: d.id.uuidString, pr: r?.prNumber, isRun: true, title: r?.label ?? "Run",
                                      extra: (r?.title ?? "") + " " + (r.map { Self.status($0) } ?? ""), date: r?.startedAt)
            }
        }
    }

    private static func status(_ r: JobRun) -> String { r.status == .running ? "Running" : r.status == .failed ? "Failed" : r.status == .done ? "Done" : "Waiting" }
    private func drawer(_ item: ViewsList.Item) -> DrawerItem? { state.drawers.first { $0.id.uuidString == item.id } }

    var body: some View {
        let sections = ViewsList.sections(items: items, prs: state.pullRequests, query: query, sort: sort)
        return VStack(alignment: .leading, spacing: 0) {
            if state.drawers.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("No views yet").font(Theme.Font.bodyStrong)
                    Text("Open a pull request or a run and it is kept here. Hold ⌘ while you click to add it without leaving the page you are on.")
                        .font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
                }.padding(14)
            } else {
                header
                Rectangle().fill(Theme.line).frame(height: 1)
                if sections.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Nothing matches “\(query)”").font(Theme.Font.bodyStrong)
                        Text("Search a title, a number such as #3916, an author or a branch.").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground)
                        Button("Clear search") { query = "" }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm))
                    }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    SnapScroll(spacing: 0) {
                        ForEach(sections) { sectionView($0) }
                    }.frame(maxHeight: 440)
                }
                Rectangle().fill(Theme.line).frame(height: 1)
                HStack(spacing: 8) {
                    if state.activeView != nil { Button("Back to the page") { state.toggleDrawer(); open = false }.buttonStyle(PrimerButtonStyle(variant: .ghost, size: .sm)) }
                    Text("\(state.drawers.count) open").font(Theme.Font.caption).foregroundStyle(Theme.faint)
                    Spacer()
                    Button("Close all") { state.closeAllDrawers(); open = false }.buttonStyle(PrimerButtonStyle(variant: .ghost, size: .sm))
                }.padding(8)
            }
        }
        .frame(width: 440).background(Theme.popover)
    }

    private var header: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").font(.scaled(size: 12)).foregroundStyle(Theme.faint).accessibilityHidden(true)
                TextField("Search by title, number or author", text: $query).textFieldStyle(.plain).font(Theme.Font.body)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").accessibilityLabel("Clear search") }.buttonStyle(.plain).foregroundStyle(Theme.faint)
                }
            }
            .padding(.horizontal, 9).frame(height: 28)
            .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(Theme.line))
            Menu {
                Picker("Sort", selection: $sortRaw) {
                    Text("Newest first").tag(ViewsList.Sort.newest.rawValue)
                    Text("PR number").tag(ViewsList.Sort.number.rawValue)
                }.pickerStyle(.inline)
            } label: {
                HStack(spacing: 6) {
                    Text(sort == .newest ? "Newest" : "PR number").font(.scaled(size: 12.5)).foregroundStyle(Theme.foreground)
                    Image(systemName: "chevron.down").font(.scaled(size: 9, weight: .bold)).foregroundStyle(Theme.dim)
                }
                .padding(.horizontal, 9).frame(height: 28)
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(Theme.line))
            }.menuStyle(.button).buttonStyle(.plain).fixedSize().help("Sort the list")
        }.padding(10)
    }

    @ViewBuilder private func sectionView(_ s: ViewsList.Section) -> some View {
        switch s.kind {
        case .stack:
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "square.stack.3d.up").font(.scaled(size: 11)).foregroundStyle(Theme.faint).accessibilityHidden(true)
                    Text("Stack of \(s.stackSize)").font(.scaled(size: 12, weight: .medium)).foregroundStyle(Theme.dim)
                    if let t = s.trunk { Text(verbatim: "on " + t).font(Theme.Font.mono).foregroundStyle(Theme.faint).lineLimit(1) }
                    Spacer(minLength: 4)
                    Text("\(s.groups.count) open").font(Theme.Font.caption).foregroundStyle(Theme.faint)
                }.padding(.horizontal, 12).frame(height: 28).background(Theme.card)
                ForEach(s.groups) { g in groupView(g, stacked: true) }
            }
            .overlay(alignment: .topLeading) { Rectangle().fill(Theme.borderStrong).frame(width: 1).padding(.top, 36).padding(.bottom, 14).padding(.leading, 21) }
        case .single, .repo:
            ForEach(s.groups) { g in groupView(g, stacked: false) }
        }
    }

    @ViewBuilder private func groupView(_ g: ViewsList.Group, stacked: Bool) -> some View {
        if let item = g.prItem { row(item, indent: stacked ? 14 + CGFloat(min(g.depth, 3)) * 10 : 0, nested: false) }
        else if let n = g.pr { prHeader(n, indent: stacked ? 14 + CGFloat(min(g.depth, 3)) * 10 : 0) }
        ForEach(g.runs) { run in row(run, indent: (stacked ? 14 + CGFloat(min(g.depth, 3)) * 10 : 0) + (g.pr != nil ? 22 : 0), nested: g.pr != nil) }
    }

    /// A pull request that isn't a view itself but has runs that are: its name, as the heading of its runs. Click to open it.
    private func prHeader(_ n: Int, indent: CGFloat) -> some View {
        let pr = state.pullRequest(n)
        return Button { state.openPR(n); open = false } label: {
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.pull").font(.scaled(size: 12)).foregroundStyle(Theme.faint).frame(width: 18).accessibilityHidden(true)
                Text(verbatim: Theme.prNumber(n) + " " + (pr?.title ?? "Pull request")).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).lineLimit(1)
                Spacer(minLength: 4)
                Text("Open").font(Theme.Font.caption).foregroundStyle(Theme.info)
            }
            .padding(.leading, 12 + indent).padding(.trailing, 12).frame(height: 28).contentShape(Rectangle())
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
        }.buttonStyle(.plain).help("Open this pull request and add it to Views")
    }

    private func row(_ item: ViewsList.Item, indent: CGFloat, nested: Bool) -> some View {
        let d = drawer(item)
        let on = d?.id == state.activeView
        let p = item.pr.flatMap { state.pullRequest($0) }
        let run = d.flatMap { dd -> JobRun? in if case .run(let id) = dd.kind { return state.jobRun(id) }; return nil }
        let icon = item.isRun ? (run?.icon ?? "sparkles") : "arrow.triangle.pull"
        let tint: Color = item.isRun ? Theme.agent : (p?.isDraft == true ? Theme.faint : Theme.success)
        let sub: String = item.isRun
            ? (run.map { Self.status($0) + " · " + $0.startedAt.formatted(.relative(presentation: .named)) } ?? "")
            : [item.pr.map { Theme.prNumber($0) }, p.map { "by " + $0.author }, p?.updatedAt.map { $0.formatted(.relative(presentation: .named)) }].compactMap { $0 }.joined(separator: " · ")
        return HStack(spacing: 8) {
            Button { if let d { state.activeView = d.id }; open = false } label: {
                HStack(spacing: 10) {
                    Image(systemName: icon).font(.scaled(size: 12)).foregroundStyle(tint).frame(width: 18).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: item.title).font(.scaled(size: 13, weight: .medium)).foregroundStyle(Theme.foreground).lineLimit(1)
                        Text(verbatim: sub).font(Theme.Font.mono).foregroundStyle(Theme.faint).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button { if let d { state.closeDrawer(d.id) } } label: {
                Image(systemName: "xmark").font(.scaled(size: 10, weight: .semibold)).accessibilityLabel("Remove from Views").foregroundStyle(Theme.faint).frame(width: 22, height: 22).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Remove from Views")
        }
        .padding(.leading, 12 + indent).padding(.trailing, 8).frame(height: nested ? 40 : 46)
        .background(on ? Theme.accentFill : Color.clear)
        .overlay(alignment: .leading) { if on { LaneRail(color: Theme.primary) } }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
    }
}
