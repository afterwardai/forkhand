import SwiftUI
import ForkhandCore

/// "Run a job": pick what to run it on at the left, then a table of every job with what it does, what it makes, how the last run on that
/// pull request went, and a Run button.
struct JobsCatalog: View {
    @Environment(AppState.self) private var state
    /// The pull request jobs run on; nil is the whole repository.
    @State private var pickedPR: Int?
    @State private var chosen: Bool
    @State private var query = ""
    @State private var hovered: String?
    /// The job whose "what should it build" row is open, and what was typed.
    @State private var planOpen: String?
    @State private var taskText = ""

    /// `initialPR` opens on a pull request instead of the current branch's (for snapshots).
    init(initialPR: Int? = nil) { _pickedPR = State(initialValue: initialPR); _chosen = State(initialValue: initialPR != nil) }

    // Column widths, shared by the header and the rows so they line up. The description takes the slack.
    private let wJob: CGFloat = 250, wOutput: CGFloat = 138, wLast: CGFloat = 170, wRun: CGFloat = 92
    private let rowHeight: CGFloat = 52

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Run a job").font(Theme.Font.title)
                Text("An agent reads the repository and does one defined piece of work. Nothing reaches GitHub until you post it.")
                    .font(Theme.Font.body).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
            }.padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 12)
            HStack(alignment: .top, spacing: Theme.islandGap) {
                prPane.frame(width: 300).frame(maxHeight: .infinity).background(Theme.card).island()
                jobsPane.frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.card).island()
            }.padding(.horizontal, 12).padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.background)
        .onAppear {
            // Opens on the PR for the branch you are on, unless you have already chosen.
            if !chosen { pickedPR = state.currentPR?.number }
        }
    }

    /// The selected PR, if it is still open.
    private var selectedPR: PullRequest? { pickedPR.flatMap { n in state.pullRequests.first { $0.number == n } } }

    // MARK: left: which pull request

    private var visiblePRs: [PullRequest] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "#", with: "")
        let all = state.pullRequests.sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
        guard !q.isEmpty else { return all }
        return all.filter { String($0.number).contains(q) || $0.title.lowercased().contains(q) || $0.head.lowercased().contains(q) || $0.author.lowercased().contains(q) }
    }

    private var prPane: some View {
        VStack(spacing: 0) {
            Text("Pull request").font(Theme.Font.group).foregroundStyle(Theme.faint)
                .padding(.horizontal, 14).frame(height: 36, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.scaled(size: 12)).foregroundStyle(Theme.faint).accessibilityHidden(true)
                TextField("Number, title, branch or author", text: $query).textFieldStyle(.plain).font(Theme.Font.body)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").accessibilityLabel("Clear search") }.buttonStyle(.plain).foregroundStyle(Theme.faint)
                }
            }
            .padding(.horizontal, 10).frame(height: Theme.Control.md)
            .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(Theme.borderStrong))
            .padding(.horizontal, 12).padding(.bottom, 10)
            Rectangle().fill(Theme.lineMuted).frame(height: 1)
            SnapScroll(spacing: 0) {
                if query.isEmpty { wholeRepoRow }
                ForEach(visiblePRs) { pr in prRow(pr) }
                if visiblePRs.isEmpty {
                    Text(state.pullRequests.isEmpty ? "No open pull requests." : "No pull request matches.")
                        .font(Theme.Font.body).foregroundStyle(Theme.mutedForeground).padding(14).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func pick(_ n: Int?) { pickedPR = n; chosen = true }

    private var wholeRepoRow: some View {
        let on = selectedPR == nil
        return Button { pick(nil) } label: {
            HStack(spacing: 10) {
                Image(systemName: "folder").font(.scaled(size: 13)).foregroundStyle(Theme.mutedForeground).frame(width: 18).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Whole repository").font(Theme.Font.bodyStrong).foregroundStyle(Theme.foreground)
                    Text(verbatim: state.repoDisplayName).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).frame(height: 48).frame(maxWidth: .infinity, alignment: .leading)
            .background(on ? Theme.rowSelected : (hovered == "repo" ? Theme.rowHover : .clear))
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
            .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovered = $0 ? "repo" : nil }
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func prRow(_ pr: PullRequest) -> some View {
        let on = pickedPR == pr.number
        let risk = state.prRisks[pr.number]
        return Button { pick(pr.number) } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: pr.title).font(Theme.Font.bodyStrong).foregroundStyle(Theme.foreground).lineLimit(1).truncationMode(.tail)
                    HStack(spacing: 6) {
                        Text(verbatim: Theme.prNumber(pr.number)).monospacedDigit()
                        Text(verbatim: "·")
                        Text(verbatim: pr.author).lineLimit(1)
                    }.font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground)
                }
                Spacer(minLength: 0)
                if let risk {
                    Circle().fill(risk.tier.color).frame(width: 7, height: 7).accessibilityLabel("Risk: \(risk.tier.title)")
                }
            }
            .padding(.horizontal, 14).frame(height: 48).frame(maxWidth: .infinity, alignment: .leading)
            .background(on ? Theme.rowSelected : (hovered == "pr\(pr.number)" ? Theme.rowHover : .clear))
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
            .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovered = $0 ? "pr\(pr.number)" : nil }
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: right: the jobs

    /// The newest run of each job on the selected pull request (or on the repository), from the list's own rows.
    private func lastRuns() -> [String: RunListRow.Model] {
        var best: [String: RunListRow.Model] = [:]
        for r in state.runRows {
            let key = r.jobKey + "|" + String(r.prNumber ?? 0)
            if let old = best[key], old.startedAt >= r.startedAt { continue }
            best[key] = r
        }
        return best
    }

    private var jobsPane: some View {
        let last = lastRuns()
        return VStack(spacing: 0) {
            runAsBar
            Rectangle().fill(Theme.lineMuted).frame(height: 1)
            tableHeader
            Rectangle().fill(Theme.line).frame(height: 1)
            SnapScroll(spacing: 0) {
                groupRow("Built in")
                ForEach(JobKind.listed) { kind in jobRow(.builtin(kind), last: last) }
                groupRow("Your jobs") {
                    Button { state.showJobEditor = true } label: { Label("Create or edit jobs", systemImage: "slider.horizontal.3") }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm))
                }
                if state.customJobs.isEmpty {
                    Text("Start from a template (security audit, release notes, write tests…) or write your own. They are saved in .factory/tasks/ so the team shares them.")
                        .font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(state.customJobs) { t in jobRow(.custom(t), last: last) }
            }
            if !state.scanProvider.ready {
                Rectangle().fill(Theme.lineMuted).frame(height: 1)
                Label("Add an API key in Settings to run jobs.", systemImage: "exclamationmark.triangle.fill").font(Theme.Font.body).foregroundStyle(Theme.warn)
                    .padding(.horizontal, 16).frame(height: 40).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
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
        }.padding(.horizontal, 16).frame(height: 52)
    }

    private func head(_ title: String) -> some View { Text(verbatim: title).font(Theme.Font.group).foregroundStyle(Theme.faint).lineLimit(1) }

    private var tableHeader: some View {
        HStack(spacing: 14) {
            head("Job").frame(width: wJob, alignment: .leading)
            head("What it does").frame(maxWidth: .infinity, alignment: .leading)
            head("Output").frame(width: wOutput, alignment: .leading)
            head(selectedPR.map { "Last run on \(Theme.prNumber($0.number))" } ?? "Last run").frame(width: wLast, alignment: .leading)
            Color.clear.frame(width: wRun, height: 1)
        }.padding(.horizontal, 16).frame(height: 34)
    }

    private func groupRow<T: View>(_ title: String, @ViewBuilder trailing: () -> T = { EmptyView() }) -> some View {
        HStack {
            Text(verbatim: title).font(Theme.Font.bodyStrong).foregroundStyle(Theme.mutedForeground)
            Spacer()
            trailing()
        }
        .padding(.horizontal, 16).frame(height: 44)
        .overlay(alignment: .top) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
    }

    // MARK: one job

    /// What the Run button does for a job given the selection: the same rules the cards had.
    private enum Fit {
        case task                       // Implement: asks what to build, runs on the repository
        case repo(note: String?)        // a whole-repository job
        case pr(PullRequest)            // a pull request job, with one selected
        case needsPR                    // a pull request job, with none selected
        var dimmed: Bool { if case .needsPR = self { true } else { false } }
    }

    private func fit(_ choice: JobChoice, kind: JobKind) -> Fit {
        if kind == .implement { return .task }
        if !choice.isPR { return .repo(note: selectedPR.map { "Runs on the whole repository, not on \(Theme.prNumber($0.number))" }) }
        if let pr = selectedPR { return .pr(pr) }
        return .needsPR
    }

    private func start(_ choice: JobChoice, pr: PullRequest?, task: String = "") {
        if state.run(choice, pr: pr, task: task, as: state.runAs) != nil { state.section = .jobs }
    }

    private func outputName(_ choice: JobChoice, kind: JobKind) -> String {
        kind.output == .html ? "Report page" : choice.writes ? "Commits on a branch" : "Written answer"
    }

    @ViewBuilder private func jobRow(_ choice: JobChoice, last: [String: RunListRow.Model]) -> some View {
        let kind: JobKind = { if case .builtin(let k) = choice { return k }; return .custom }()
        let fit = fit(choice, kind: kind)
        let target: PullRequest? = { if case .pr(let p) = fit { return p }; return nil }()
        let lastRun = last[choice.id + "|" + String(target?.number ?? 0)]
        let ready = state.scanProvider.ready
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: choice.icon).font(.scaled(size: 15)).foregroundStyle(Theme.mutedForeground).frame(width: 22).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: choice.title).font(Theme.Font.bodyStrong).foregroundStyle(Theme.foreground).lineLimit(1)
                        Text(verbatim: kind.output == .html ? "visual report" : choice.writes ? "edits in a worktree" : "markdown").font(Theme.Font.caption).foregroundStyle(Theme.faint)
                    }
                }.frame(width: wJob, alignment: .leading)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: choice.summary).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).lineLimit(note(fit) == nil ? 2 : 1)
                    if let n = note(fit) { Text(verbatim: n).font(Theme.Font.caption).foregroundStyle(Theme.faint).lineLimit(1) }
                }.frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: outputName(choice, kind: kind)).font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).lineLimit(1)
                    .frame(width: wOutput, alignment: .leading)
                lastRunCell(lastRun, applicable: !fit.dimmed).frame(width: wLast, alignment: .leading)
                runButton(choice, fit: fit, ready: ready).frame(width: wRun, alignment: .trailing)
            }
            .opacity(fit.dimmed ? 0.55 : 1)
            .padding(.horizontal, 16).frame(height: rowHeight)
            if case .task = fit, planOpen == choice.id {
                HStack(spacing: 10) {
                    TextField("What should it build or change?", text: $taskText, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...3)
                    Button { start(choice, pr: nil, task: taskText); taskText = ""; planOpen = nil } label: { Label("Plan it", systemImage: "play.fill") }
                        .buttonStyle(PrimerButtonStyle(accent: true)).disabled(!ready || taskText.trimmingCharacters(in: .whitespaces).isEmpty)
                }.padding(.leading, 16 + 32).padding(.trailing, 16).padding(.bottom, 12)
            }
        }
        .background(hovered == choice.id ? Theme.rowHover : .clear)
        .overlay(alignment: .top) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
        .onHover { hovered = $0 ? choice.id : (hovered == choice.id ? nil : hovered) }
    }

    private func note(_ fit: Fit) -> String? {
        switch fit {
        case .repo(let n): n
        case .needsPR: "Pick a pull request on the left to run this."
        default: nil
        }
    }

    @ViewBuilder private func lastRunCell(_ r: RunListRow.Model?, applicable: Bool) -> some View {
        if let r, applicable {
            Button { state.selectedJobID = r.id; state.section = .jobs } label: {
                HStack(spacing: 6) {
                    Circle().fill(statusColor(r.status)).frame(width: 6, height: 6).accessibilityHidden(true)
                    let ago = Ago.short(r.startedAt)
                    Text(verbatim: statusWord(r.status) + " · " + (ago == "now" ? "just now" : ago + " ago")).lineLimit(1)
                }.font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Open that run")
        } else {
            Text(applicable ? "never" : "–").font(Theme.Font.caption).foregroundStyle(Theme.faint)
        }
    }

    private func statusWord(_ s: JobRun.Status) -> String {
        switch s { case .running: "Running"; case .done: "Done"; case .failed: "Failed"; case .queued: "Queued"; case .awaitingApproval: "Needs approval" }
    }
    private func statusColor(_ s: JobRun.Status) -> Color {
        switch s { case .running: Theme.agent; case .done: Theme.success; case .failed: Theme.danger; case .queued: Theme.faint; case .awaitingApproval: Theme.warning }
    }

    @ViewBuilder private func runButton(_ choice: JobChoice, fit: Fit, ready: Bool) -> some View {
        switch fit {
        case .task:
            Button { planOpen = planOpen == choice.id ? nil : choice.id } label: { Label("Plan", systemImage: "play.fill") }
                .buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm)).disabled(!ready)
                .accessibilityLabel("Plan \(choice.title)").help("Describe what to build, then plan it")
        case .repo:
            Button { start(choice, pr: nil) } label: { Label("Run", systemImage: "play.fill") }
                .buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm)).disabled(!ready)
                .accessibilityLabel("Run \(choice.title) on \(state.repoDisplayName)").help("Run on \(state.repoDisplayName)")
        case .pr(let pr):
            Button { start(choice, pr: pr) } label: { Label("Run", systemImage: "play.fill") }
                .buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm)).disabled(!ready)
                .accessibilityLabel("Run \(choice.title) on \(Theme.prNumber(pr.number))").help("Run on \(Theme.prNumber(pr.number))")
        case .needsPR:
            Button {} label: { Label("Run", systemImage: "play.fill") }
                .buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm)).disabled(true)
                .accessibilityLabel("Run \(choice.title), pick a pull request first")
        }
    }
}
