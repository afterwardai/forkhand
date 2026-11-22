import SwiftUI
import ForkhandCore

/// Lays children out in rows and wraps to the next row when one is full.
///
/// Each child's natural size is asked for once and kept in the layout's cache, not on every call: the window asks a layout for its size several times
/// per change (smallest, largest, real) and then places it, and asking a child for its natural size means laying out all of it. Asked each time, a
/// wrapped row of chips inside a page cost a third of the time spent drawing it.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func makeCache(subviews: Subviews) -> [CGSize] { subviews.map { $0.sizeThatFits(.unspecified) } }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) -> CGSize {
        let w = proposal.width ?? 600
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, maxX: CGFloat = 0
        for sz in cache {
            if x + sz.width > w, x > 0 { y += row + spacing; x = 0; row = 0 }
            x += sz.width + spacing; row = max(row, sz.height); maxX = max(maxX, x - spacing)
        }
        return CGSize(width: proposal.width ?? maxX, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for (s, sz) in zip(subviews, cache) {
            if x + sz.width > bounds.maxX, x > bounds.minX { y += row + spacing; x = bounds.minX; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz)); x += sz.width + spacing; row = max(row, sz.height)
        }
    }
}

// MARK: Quick run strip (in the PR drawer)

/// One button per agent job, so a PR can be reviewed, drawn, scanned or fixed in a click. Each shows where that job stands on this PR.
struct JobBar: View {
    @Environment(AppState.self) private var state
    let pr: PullRequest
    let drawerID: UUID
    /// Where a started run is shown. Without it, the run opens as a view.
    var onRun: ((String) -> Void)? = nil

    var body: some View {
        let ready = state.scanProvider.ready
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").font(.scaled(size: 12)).foregroundStyle(Theme.agent).accessibilityHidden(true)
                Text("Run with an agent").font(Theme.Font.bodyStrong)
                Spacer()
                Button { state.showJobEditor = true } label: { Label("Customize", systemImage: "slider.horizontal.3") }
                    .buttonStyle(PrimerButtonStyle(variant: .ghost, size: .xs)).help("Edit these jobs or add your own")
            }
            FlowLayout(spacing: 6) {
                scanChip(ready)
                ForEach(state.jobChoices(pullRequest: true).filter { c in
                    if case .builtin(.fixCI) = c { return pr.checks == .failing }       // only offered when there is something to fix
                    if case .builtin(.resolveConflicts) = c { return pr.mergeable == .conflicting }
                    if case .builtin(.resolveFeedback) = c { return state.feedbackSummaries[pr.number]?.hasOpen ?? (pr.review == .changesRequested) }
                    return true
                }) { c in chip(c, ready) }
            }
            if !ready { Text("Add an API key in Settings to run agents.").font(Theme.Font.caption).foregroundStyle(Theme.warning) }
        }
        .padding(.horizontal, 14).padding(.vertical, 8).background(Theme.card)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private func scanChip(_ ready: Bool) -> some View {
        let running = state.agentScanning.contains(pr.number), done = state.hasFreshVerdict(pr)
        return JobChip(title: "Risk scan", icon: "shield.lefthalf.filled", state: running ? .running : done ? .done : .idle, enabled: ready && !running,
                       help: running ? "An agent is reading this PR" : done ? "Scanned. Click to scan again" : "Have an agent rate how risky merging is",
                       run: { Task { await state.scanWithAgent(pr.number) } }, open: nil)
    }

    private func chip(_ c: JobChoice, _ ready: Bool) -> some View {
        let last = state.latestRun(of: c, pr: pr.number)
        let st: JobChip.State = switch last?.status { case .running?, .queued?: .running; case .awaitingApproval?: .waiting; case .failed?: .failed; case .done?: .done; case nil: .idle }
        let posted = last?.posts.last.flatMap { PostKind(rawValue: $0.kind) }
        return JobChip(title: c.title, icon: c.icon, state: st, edits: c.writes, posted: posted, enabled: ready && st != .running, help: c.summary + (posted.map { "\n\($0.label)." } ?? ""),
                       run: { if let id = state.run(c, pr: pr) { if let onRun { onRun(id) } else { state.openRun(id, from: drawerID) } } },
                       open: last.map { r in { state.openRun(r.id, from: drawerID) } })
    }
}

struct JobChip: View {
    enum State { case idle, running, waiting, done, failed }
    let title: String
    let icon: String
    var state: State = .idle
    var edits = false
    var posted: PostKind? = nil
    var enabled = true
    var help = ""
    let run: () -> Void
    var open: (() -> Void)?

    var body: some View {
        HStack(spacing: 0) {
            Button(action: run) {
                HStack(spacing: 6) {
                    if state == .running { ProgressView().controlSize(.mini).tint(Theme.agent) } else { Image(systemName: icon).font(.scaled(size: 11)).accessibilityHidden(true) }
                    Text(title).font(.scaled(size: 12.5, weight: .medium))
                    if edits { Image(systemName: "pencil").font(.scaled(size: 9)).foregroundStyle(Theme.faint).help("This job edits files in its own worktree").accessibilityLabel("This job edits files in its own worktree") }
                    switch state {
                    case .done:
                        if let posted { Image(systemName: posted.icon).font(.scaled(size: 9, weight: .bold)).foregroundStyle(Theme.success).help(posted.label).accessibilityLabel(posted.label) }
                        else { Image(systemName: "checkmark").font(.scaled(size: 9, weight: .bold)).foregroundStyle(Theme.success).accessibilityLabel("Done") }
                    case .failed: Circle().fill(Theme.danger).frame(width: 6, height: 6).accessibilityLabel("Failed")
                    case .waiting: Circle().fill(Theme.warning).frame(width: 6, height: 6).accessibilityLabel("Waiting")
                    default: EmptyView()
                    }
                }
                .padding(.horizontal, 10).frame(height: Theme.Control.sm).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(!enabled).help(help)
            if let open {
                Rectangle().fill(Theme.border).frame(width: 1, height: 14)
                Button(action: open) { Image(systemName: state == .running ? "text.bubble" : "doc.text").font(.scaled(size: 11)).accessibilityLabel(state == .running ? "Watch it work" : "Open the last result").foregroundStyle(Theme.mutedForeground).frame(width: 26, height: Theme.Control.sm).contentShape(Rectangle()) }
                    .buttonStyle(.plain).help(state == .running ? "Watch it work" : "Open the last result")
            }
        }
        .foregroundStyle(state == .running ? Theme.agent : Theme.foreground)
        .background(state == .running ? Theme.agent.opacity(0.1) : Color.clear, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(state == .running ? Theme.agent.opacity(0.4) : Theme.input))
        .opacity(enabled || state == .running ? 1 : 0.5)
    }
}

// MARK: Job editor

/// Create, copy and edit the jobs agents run. They are saved in `.factory/tasks/` so a team shares and reviews them like code.
struct JobEditorSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State private var draft: JobTemplate?
    @State private var originalID: String?
    @State private var budgetText = ""
    @State private var viewing: JobKind?
    @State private var confirmDelete = false

    private let icons = ["sparkles", "lock.shield", "checklist", "text.bubble", "wand.and.rays", "checkmark.seal", "doc.text", "gauge.with.needle",
                         "externaldrive.badge.checkmark", "trash.slash", "books.vertical", "hammer", "eye", "ladybug", "bolt", "flag", "magnifyingglass", "wrench.and.screwdriver"]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Agent jobs").font(Theme.Font.title)
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(PrimerButtonStyle(variant: .default)).keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 20).frame(height: 56)
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack(spacing: 0) {
                list.frame(width: 250)
                Rectangle().fill(Theme.line).frame(width: 1)
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 860, height: 600).background(Theme.background)
        .confirmationDialog("Delete this job?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete job", role: .destructive) { if let id = originalID { state.deleteJob(id) }; draft = nil; originalID = nil }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Its file is removed. Past runs are kept.") }
    }

    // MARK: list

    private var list: some View {
        VStack(spacing: 0) {
            SnapScroll(spacing: 1) {
                GroupLabel(text: "Your jobs")
                if state.customJobs.isEmpty { Text("None yet.").font(Theme.Font.caption).foregroundStyle(Theme.faint).padding(.horizontal, 16).padding(.bottom, 4) }
                ForEach(state.customJobs) { t in row(t.name + (t.isGlobal ? "  ·  global" : ""), t.icon, selected: originalID == t.id) { edit(t) } }
                GroupLabel(text: "Built in")
                ForEach(JobKind.listed) { k in row(k.title, k.icon, selected: viewing == k) { draft = nil; originalID = nil; viewing = k } }
            }
            Rectangle().fill(Theme.line).frame(height: 1)
            Menu {
                Button("Blank job") { startNew(JobTemplate(name: "", instructions: "")) }
                Divider()
                SwiftUI.Section("From a template") {
                    ForEach(JobTemplates.starters) { t in Button { startNew(t) } label: { Label(t.name, systemImage: t.icon) } }
                }
            } label: { Label("New job", systemImage: "plus").frame(maxWidth: .infinity) }
                .menuStyle(.borderlessButton).padding(10)
        }.background(Theme.inset)
    }

    private func row(_ title: String, _ icon: String, selected: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.scaled(size: 12)).foregroundStyle(Theme.mutedForeground).frame(width: 16).accessibilityHidden(true)
                Text(title).font(Theme.Font.body).foregroundStyle(selected ? Theme.foreground : Theme.mutedForeground).lineLimit(1)
                Spacer(minLength: 0)
            }.padding(.horizontal, 10).frame(height: 27).actionRow(selected: selected).contentShape(Rectangle())
        }.buttonStyle(.plain).padding(.horizontal, 8)
    }

    // MARK: detail

    @ViewBuilder private var detail: some View {
        if draft != nil { form }
        else if let k = viewing { builtinDetail(k) }
        else {
            VStack(spacing: 8) {
                Image(systemName: "slider.horizontal.3").font(.scaled(size: 26)).foregroundStyle(Theme.faint).accessibilityHidden(true)
                Text("Pick a job to edit, or create a new one").font(Theme.Font.bodyStrong)
                Text("Start from a template such as a security audit or release notes, or write your own instructions. Keep a job in this repository, where the team shares it, or globally on this Mac for every repository.")
                    .font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).multilineTextAlignment(.center).frame(maxWidth: 380)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func builtinDetail(_ k: JobKind) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) { Image(systemName: k.icon).font(.scaled(size: 18)).foregroundStyle(Theme.info).accessibilityHidden(true); Text(k.title).font(Theme.Font.title) }
            Text(k.summary).font(Theme.Font.body).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
            Text("Built in jobs are part of the app and can't be edited.").font(Theme.Font.caption).foregroundStyle(Theme.faint)
            if let copy = JobTemplates.builtinCopy(k) {
                Button { startNew(copy) } label: { Label("Make my own copy to edit", systemImage: "doc.on.doc") }.buttonStyle(PrimerButtonStyle(variant: .default))
                Text("Copies its instructions into a new job you can change.").font(Theme.Font.caption).foregroundStyle(Theme.faint)
            } else {
                Text("This one writes a structured report, so it has no editable instructions. Start a new job from a template instead.").font(Theme.Font.caption).foregroundStyle(Theme.faint)
            }
            Spacer()
        }.padding(20)
    }

    private var form: some View {
        let binding = Binding<JobTemplate>(get: { draft ?? JobTemplate(name: "", instructions: "") }, set: { draft = $0 })
        let t = binding.wrappedValue
        let problems = t.problems
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    field("Name") { TextField("Security audit", text: binding.name).textFieldStyle(.roundedBorder) }
                    field("Kept in") {
                        SegmentedTabs(items: [(false, "This repository"), (true, "Global, on this Mac")], selection: binding.isGlobal)
                        Text(t.isGlobal ? "Offered in every repository you open. It is a file on this Mac and never shows up as a change in git."
                                        : "Saved as .factory/tasks/\(t.id.isEmpty ? "name" : t.id).yml, so it shows up as a change to commit and the team gets it too.")
                            .font(Theme.Font.caption).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
                    }
                    field("Applies to") {
                        SegmentedTabs(items: [(JobTemplate.Scope.pullRequest, "Pull request"), (.repository, "Whole repository")], selection: binding.scope)
                        Text(t.scope == .pullRequest ? "The agent is given the PR's title, description, commits, linked issue and diff." : "The agent explores the repository on its own.")
                            .font(Theme.Font.caption).foregroundStyle(Theme.faint)
                    }
                    field("Icon") {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 34), spacing: 6)], spacing: 6) {
                            ForEach(icons, id: \.self) { s in
                                Button { draft?.icon = s } label: {
                                    Image(systemName: s).font(.scaled(size: 13)).frame(width: 34, height: 30).accessibilityLabel("Icon \(s)")
                                        .foregroundStyle(t.icon == s ? Theme.primaryForeground : Theme.mutedForeground)
                                        .background(t.icon == s ? Theme.primary : Theme.secondary, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                    field("Short description") { TextField("One line shown on the job's card", text: binding.summary).textFieldStyle(.roundedBorder) }
                    field("Instructions") {
                        TextEditor(text: binding.instructions).font(.scaled(size: 13)).scrollContentBackground(.hidden).padding(6).frame(height: 190)
                            .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.md)).overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.input))
                        Text("Write it like a brief to a colleague: what to look for, what to leave alone, how long the answer should be. The agent also sees the repository's CLAUDE.md.")
                            .font(Theme.Font.caption).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
                    }
                    field("Can it change files?") {
                        Toggle(isOn: binding.canEdit) { Text("Let it edit files and commit").font(Theme.Font.body) }.toggleStyle(.switch)
                        Text(t.canEdit ? "It works in its own git worktree on a new branch and commits there. Nothing is pushed, and your checkout isn't touched." : "Read-only: it can read and search the repository and run read-only git commands.")
                            .font(Theme.Font.caption).foregroundStyle(t.canEdit ? Theme.warning : Theme.faint).fixedSize(horizontal: false, vertical: true)
                    }
                    field("Budget per run (optional)") {
                        TextField("Default (\(String(format: "$%.2f", state.factory.perRunUSD)))", text: $budgetText).textFieldStyle(.roundedBorder).frame(width: 160)
                            .onChange(of: budgetText) { _, v in draft?.budget = Double(v.trimmingCharacters(in: .whitespaces)) }
                    }
                }.padding(20)
            }
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack(spacing: 10) {
                if !problems.isEmpty { Text(problems[0]).font(Theme.Font.caption).foregroundStyle(Theme.warning) }
                Spacer()
                if originalID != nil { Button("Delete") { confirmDelete = true }.buttonStyle(PrimerButtonStyle(variant: .destructive)) }
                Button("Save job") { save() }.buttonStyle(PrimerButtonStyle(variant: .default)).disabled(!problems.isEmpty)
            }.padding(.horizontal, 20).frame(height: 54)
        }
    }

    private func field<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) { Text(title).font(Theme.Font.bodyStrong); content() }
    }

    // MARK: actions

    private func edit(_ t: JobTemplate) { viewing = nil; draft = t; originalID = t.id; budgetText = t.budget.map { String($0) } ?? "" }

    private func startNew(_ t: JobTemplate) {
        viewing = nil
        var n = t; n.id = unique(t.id.isEmpty ? "job" : t.id)
        draft = n; originalID = nil; budgetText = n.budget.map { String($0) } ?? ""
    }

    private func unique(_ base: String) -> String {
        var id = base, i = 2
        let taken = Set(state.customJobs.map(\.id)) .union(FactoryConfig.files.map { ($0 as NSString).lastPathComponent.replacingOccurrences(of: ".yml", with: "") })
        while taken.contains(id) { id = "\(base)-\(i)"; i += 1 }
        return id
    }

    private func save() {
        guard var t = draft else { return }
        if originalID == nil { t.id = unique(JobTemplates.slug(t.name)) }
        t.name = t.name.trimmingCharacters(in: .whitespaces)
        // If the job was moved between the repository and this Mac, its old file is removed.
        let before = originalID.flatMap { id in state.customJobs.first { $0.id == id } }?.isGlobal
        state.saveJob(t, wasGlobal: before == t.isGlobal ? nil : before)
        draft = t; originalID = t.id
    }
}
