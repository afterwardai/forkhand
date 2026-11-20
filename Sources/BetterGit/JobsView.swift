import SwiftUI
import WebKit
import BetterGitCore

// MARK: Starting a job

/// The jobs that apply to one PR. Starting one opens its run in the Jobs tab.
struct RunJobMenu: View {
    @Environment(AppState.self) private var state
    let pr: PullRequest
    var drawer: UUID? = nil
    var after: (() -> Void)? = nil

    var body: some View {
        Menu {
            ForEach(state.jobChoices(pullRequest: true)) { c in
                Button { start(c) } label: { Label(c.title, systemImage: c.icon) }
            }
            Divider()
            Button("Customize jobs…") { state.showJobEditor = true }
        } label: { Label("Run job", systemImage: "wand.and.stars") }
        .menuStyle(.borderlessButton).fixedSize()
        .help("Review it, draw it, or write its description with an agent")
    }

    private func start(_ choice: JobChoice) {
        let id = state.run(choice, pr: pr)
        after?()
        if let drawer, let id { state.openRun(id, from: drawer) } else { state.section = .jobs }
    }
}

// MARK: The Jobs tab

struct JobsView: View {
    @Environment(AppState.self) private var state
    @State private var pickedPR: Int?
    @State private var filter: RunFilter = .all
    @State private var taskText = ""

    enum RunFilter: String, CaseIterable, Identifiable {
        case all = "All", running = "Running", needsYou = "Needs you", failed = "Failed"
        var id: String { rawValue }
        func matches(_ r: JobRun) -> Bool {
            switch self {
            case .all: true
            case .running: r.status == .running || r.status == .queued
            case .needsYou: r.status == .awaitingApproval || (r.status == .failed && r.posts.isEmpty && r.error != nil && r.kind != .riskScan)
            case .failed: r.status == .failed
            }
        }
    }

    var body: some View {
        Group {
            if let run = state.jobRun(state.selectedJobID) {
                HStack(spacing: 0) {
                    list.frame(width: 330)
                    Rectangle().fill(Theme.line).frame(width: 1)
                    JobResultView(run: run).id(run.id)
                }
            } else {
                RunsOverview { catalog }
            }
        }
        .background(Theme.bg)
        .onAppear { state.loadJobs() }
    }

    // MARK: runs

    private var list: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Runs").font(.scaled(size: 20, weight: .semibold))
                Spacer()
                if state.selectedJobID != nil { Button { state.selectedJobID = nil } label: { Label("New", systemImage: "plus") }.buttonStyle(PrimerButtonStyle()) }
            }.padding(.horizontal, 16).frame(height: 56)
            SegmentedTabs(items: RunFilter.allCases.map { ($0, $0.rawValue) }, selection: $filter).padding(.horizontal, 14).padding(.vertical, 8)
            Rectangle().fill(Theme.line).frame(height: 1)
            let shown = state.jobRuns.filter { filter.matches($0) || (filter == .needsYou && state.task(forRun: $0.id)?.state == .blocked) }
            if state.jobRuns.isEmpty {
                Text("Nothing run yet.").font(.scaled(size: 13)).foregroundStyle(Theme.dim).padding(16).frame(maxWidth: .infinity, alignment: .leading)
                Spacer()
            } else if shown.isEmpty {
                Text("No runs match.").font(.scaled(size: 13)).foregroundStyle(Theme.dim).padding(16).frame(maxWidth: .infinity, alignment: .leading)
                Spacer()
            } else {
                SnapScroll(spacing: 0) { ForEach(shown) { runRow($0) } }
            }
        }.background(Theme.panel)
    }

    private func runRow(_ r: JobRun) -> some View {
        let selected = state.selectedJobID == r.id
        return Button { state.selectedJobID = r.id } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: r.icon).font(.scaled(size: 13)).foregroundStyle(Theme.dim).frame(width: 18).padding(.top, 2)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: r.title).font(.scaled(size: 13, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    if let pr = state.prSummary(for: r) {
                        Text(verbatim: pr.title).font(.scaled(size: 12.5)).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.tail)
                    }
                    FlowLayout(spacing: 6) {
                        switch r.status {
                        case .running: Chip(text: "Running", tone: .agent, dot: true)
                        case .done: Chip(text: "Done", tone: .good)
                        case .failed: Chip(text: "Failed", tone: .bad)
                        case .queued: Chip(text: "Queued", tone: .neutral)
                        case .awaitingApproval: Chip(text: "Needs approval", tone: .warn, dot: true)
                        }
                        if let p = r.posts.last { PostChip(post: p, pr: r.prNumber) }
                        Text(verbatim: r.startedAt.formatted(.relative(presentation: .named))).lineLimit(1).fixedSize()
                        if let c = r.costUSD { Text(verbatim: String(format: "$%.2f", c)).monospacedDigit().lineLimit(1).fixedSize() }
                    }.font(.scaled(size: 12)).foregroundStyle(Theme.dim)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Theme.rowSelected : Color.clear)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
        .contextMenu { Button("Delete run", role: .destructive) { state.deleteRun(r.id) } }
    }

    // MARK: nothing selected: what can be run

    private var catalog: some View {
        PageScroll {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Run a job").font(.scaled(size: 20, weight: .semibold))
                    Text("An agent reads the repository and does one defined piece of work. Nothing reaches GitHub until you post it.")
                        .font(.scaled(size: 13)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(JobKind.listed) { kind in card(.builtin(kind)) }
                HStack {
                    Text("Your jobs").font(.scaled(size: 15, weight: .semibold))
                    Spacer()
                    Button { state.showJobEditor = true } label: { Label("Create or edit jobs", systemImage: "slider.horizontal.3") }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm))
                }.padding(.top, 8)
                if state.customJobs.isEmpty {
                    Text("Start from a template (security audit, release notes, write tests…) or write your own. They are saved in .factory/tasks/ so the team shares them.")
                        .font(.scaled(size: 12.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(state.customJobs) { t in card(.custom(t)) }
                if !state.scanProvider.ready {
                    Label("Add an API key in Settings to run jobs.", systemImage: "exclamationmark.triangle.fill").font(.scaled(size: 12.5)).foregroundStyle(Theme.warn)
                }
            }.padding(24).frame(maxWidth: 720, alignment: .leading).frame(maxWidth: .infinity, alignment: .top)
        }
    }

    private func card(_ choice: JobChoice) -> some View {
        let kind: JobKind = { if case .builtin(let k) = choice { return k }; return .custom }()
        return Box {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: choice.icon).font(.scaled(size: 18)).foregroundStyle(Theme.accent).frame(width: 28).padding(.top, 2)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(choice.title).font(.scaled(size: 14, weight: .semibold))
                        Text(kind.output == .html ? "visual report" : choice.writes ? "edits in a worktree" : "markdown").font(.scaled(size: 11.5)).foregroundStyle(Theme.faint)
                    }
                    Text(choice.summary).font(.scaled(size: 12.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        if kind == .implement {
                            TextField("What should it build or change?", text: $taskText, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...3)
                            Button { state.runJob(kind, pr: nil, task: taskText); taskText = "" } label: { Label("Plan it", systemImage: "play.fill") }
                                .buttonStyle(PrimerButtonStyle(accent: true)).disabled(!state.scanProvider.ready || taskText.trimmingCharacters(in: .whitespaces).isEmpty)
                        } else if !choice.isPR {
                            Button { state.run(choice, pr: nil) } label: { Label("Run on \(state.repoDisplayName)", systemImage: "play.fill") }
                                .buttonStyle(PrimerButtonStyle(accent: true)).disabled(!state.scanProvider.ready)
                        } else {
                            Menu {
                                ForEach(state.pullRequests.sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }.prefix(40)) { pr in
                                    Button("#\(pr.number)  \(pr.title.prefix(60))") { state.run(choice, pr: pr) }
                                }
                            } label: { Label("Run on a PR…", systemImage: "play.fill") }
                                .menuStyle(.borderlessButton).fixedSize().disabled(!state.scanProvider.ready || state.pullRequests.isEmpty)
                        }
                    }.padding(.top, 2)
                }
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: One run

struct JobResultView: View {
    @Environment(AppState.self) private var state
    let run: JobRun
    @State private var showPreviewPost = false
    @State private var showTextPost = false
    @State private var showReviewPost = false
    @State private var copied = false
    enum Tab: Hashable { case result, conversation, replay, thread }
    /// The task's thread gets a tab once there is more to it than one attempt: a question, an answer, or a second try.
    private func tabItems(_ live: JobRun) -> [(Tab, String)] {
        var items: [(Tab, String)] = [(.result, live.status == .failed ? "Error" : "Result"), (.conversation, "Conversation · \(live.events.count)"), (.replay, "Replay")]
        if let t = state.task(forRun: live.id), t.runIDs.count > 1 || t.thread.contains(where: { $0.kind == .question || $0.kind == .answer }) { items.append((.thread, "Task · \(t.thread.count)")) }
        return items
    }
    enum Format: Hashable { case report, text }
    @State private var format: Format = .report
    @State private var tab: Tab = Snapshot.view == "jobsfx-live" ? .conversation : .result

    var body: some View {
        let live = state.jobRun(run.id) ?? run
        VStack(spacing: 0) {
            header(live)
            if live.status != .running && !live.events.isEmpty {
                HStack(spacing: 12) {
                    SegmentedTabs(items: tabItems(live), selection: $tab)
                    // A result that is a page can also be read as text, to copy or post.
                    if live.status == .done, live.text != nil, tab == .result {
                        SegmentedTabs(items: [(Format.report, "Report"), (Format.text, "Text")], selection: $format)
                    }
                }.padding(.vertical, 8).padding(.horizontal, 12)
            }
            metaStrip(live)
            Rectangle().fill(Theme.line).frame(height: 1)
            if let held = state.task(forRun: live.id), held.state == .blocked, held.hold == .needsInput, held.lastRun == live.id { QuestionBar(task: held) }
            if live.status == .done, live.writes, live.worktree != nil { WorktreeBar(run: live) }
            if live.status == .done, !live.denials.isEmpty { ApprovalBar(run: live) }
            if live.status == .running || tab == .conversation { JobConversationView(run: live) }
            else if tab == .replay && !live.events.isEmpty { ReplayView(run: live) }
            else if tab == .thread, let t = state.task(forRun: live.id) {
                PageScroll {
                    VStack(alignment: .leading, spacing: 0) {
                        TaskThreadList(task: t)
                        let others = t.runIDs.filter { $0 != live.id }.compactMap { state.jobRun($0) }
                        if !others.isEmpty {
                            HStack(spacing: 8) {
                                Text("Other attempts").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground)
                                ForEach(others) { r in Button(r.startedAt.formatted(.relative(presentation: .named))) { state.selectedJobID = r.id }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .xs)) }
                            }.padding(.horizontal, 18).padding(.vertical, 10)
                        }
                    }.padding(.vertical, 8).frame(maxWidth: 800, alignment: .leading).frame(maxWidth: .infinity)
                }
            }
            else {
            switch live.status {
            case .running: EmptyView()
            case .queued:
                VStack(spacing: 12) {
                    Image(systemName: "clock").font(.scaled(size: 24)).foregroundStyle(Theme.dim)
                    Text("Every agent slot is busy. This starts when one is free.").font(.scaled(size: 13)).foregroundStyle(Theme.dim)
                    Button("Cancel") { state.cancelQueued(live.id) }.buttonStyle(PrimerButtonStyle())
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            case .awaitingApproval:
                PlanApprovalView(run: live)
            case .failed:
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.scaled(size: 24)).foregroundStyle(Theme.warn)
                    Text(verbatim: live.error ?? "The job failed.").font(.scaled(size: 13)).multilineTextAlignment(.center).frame(maxWidth: 480)
                    HStack {
                        Button("Settings") { state.section = .settings }.buttonStyle(PrimerButtonStyle())
                        Button { rerun(live) } label: { Label("Run again", systemImage: "arrow.clockwise") }.buttonStyle(PrimerButtonStyle(accent: true))
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            case .done:
                if live.isHTML, format == .text, let text = live.text { TextResult(text: text) }
                else if live.isHTML, let html = live.output { WebPreview(html: html) }
                else { PageScroll { MarkdownView(text: live.output ?? "").padding(24).frame(maxWidth: 800, alignment: .leading).frame(maxWidth: .infinity) } }
            }
            }
            if live.status == .done { RunChat(run: live) }
        }
        .sheet(isPresented: $showPreviewPost) { PostPreviewSheet(run: live) }
        .sheet(isPresented: $showTextPost) { PostTextSheet(run: live) }
        .sheet(isPresented: $showReviewPost) { ReviewPostSheet(run: live) }
    }

    /// What this run was given and what it has used, in one line each.
    private func metaStrip(_ r: JobRun) -> some View {
        let budget = state.factoryHasBudgets ? state.factory.perRunUSD : nil
        let end = r.finishedAt ?? .now
        let lanes = Set(r.events.compactMap(\.lane)).sorted()
        return FlowLayout(spacing: 22) {
            meta("Agents", lanes.isEmpty ? "One agent" : lanes.joined(separator: " and ") + ", in parallel")
            if let m = r.model { meta("Model", m.replacingOccurrences(of: "claude-", with: "")) }
            meta("Cost", (r.costUSD.map { String(format: "$%.2f", $0) } ?? "–") + (budget.map { String(format: " of $%.2f budget", $0) } ?? ""))
            meta("Time", ReplayClock.format(end.timeIntervalSince(r.startedAt)))
            meta("Tools", r.writes ? "Read, search, edit, run checks" : "Read and search only")
            if let b = r.branch { meta("Branch", b) }
        }.padding(.horizontal, 16).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading).background(Theme.inset)
    }
    private func meta(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(k).font(.scaled(size: 11)).foregroundStyle(Theme.faint)
            Text(verbatim: v).font(.scaled(size: 12)).foregroundStyle(Theme.dim).lineLimit(1)
        }
    }

    private func header(_ r: JobRun) -> some View {
        let titleBlock = VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: r.title).font(.scaled(size: 15, weight: .semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            FlowLayout(spacing: 10) {
                if let m = r.model { Text(verbatim: m.replacingOccurrences(of: "claude-", with: "")) }
                if let c = r.costUSD { Text(verbatim: String(format: "$%.2f", c)).monospacedDigit() }
                ForEach(Array(r.posts.enumerated()), id: \.offset) { _, p in
                    PostedLink(url: state.postLink(p, pr: r.prNumber), label: "Posted \(p.kind)") {
                        Label("\(PostKind(rawValue: p.kind)?.label ?? "Posted " + p.kind) \(p.at.formatted(.relative(presentation: .named)))" + " ↗", systemImage: PostKind(rawValue: p.kind)?.icon ?? "paperplane.fill").foregroundStyle(Theme.good)
                    }
                }
            }.font(.scaled(size: 12)).foregroundStyle(Theme.dim)
        }
        return VStack(alignment: .leading, spacing: 0) {
            // Side by side when there is room; otherwise the buttons wrap onto their own rows under the title.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    titleBlock
                    Spacer(minLength: 8)
                    if r.status == .done { HStack(spacing: 8) { rerunButton(r); actions(r) } }       // a failed run has its own Run again button below
                }
                VStack(alignment: .leading, spacing: 10) {
                    titleBlock
                    if r.status == .done { FlowLayout(spacing: 8) { rerunButton(r); actions(r) } }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
            if let pr = state.prSummary(for: r) { prLine(pr).padding(.horizontal, 16).padding(.bottom, 10) }
        }
    }

    /// Which pull request this is: its title (a link), who wrote it, the branches, and how big it is.
    private func prLine(_ pr: PRSummary) -> some View {
        let title = Text(verbatim: pr.title).font(.scaled(size: 13, weight: .medium)).foregroundStyle(Theme.text)
        let facts = FlowLayout(spacing: 8) {
            Avatar(login: pr.author, size: 16)
            Text(verbatim: pr.author).font(.scaled(size: 12.5)).foregroundStyle(Theme.dim).lineLimit(1)
            BranchRef(name: pr.head)
            Text("into").font(.scaled(size: 12)).foregroundStyle(Theme.faint)
            BranchRef(name: pr.base)
            Text(verbatim: "+\(pr.additions)").foregroundStyle(Theme.good)
            Text(verbatim: "−\(pr.deletions)").foregroundStyle(Theme.bad)
        }.font(.scaled(size: 12.5).monospacedDigit())
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { title.lineLimit(1); Spacer(minLength: 8); facts.fixedSize() }
            VStack(alignment: .leading, spacing: 6) { title.lineLimit(2).fixedSize(horizontal: false, vertical: true); facts }
        }
    }

    @ViewBuilder private func actions(_ r: JobRun) -> some View {
        if r.isHTML {
            if let text = r.text {
                Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string); copied = true
                    Task { try? await Task.sleep(for: .seconds(2)); copied = false } } label: { Label(copied ? "Copied" : "Copy as text", systemImage: copied ? "checkmark" : "doc.on.doc") }.buttonStyle(PrimerButtonStyle())
                if r.prNumber != nil {
                    if r.review != nil { Button { showReviewPost = true } label: { Label("Post review…", systemImage: "text.bubble") }.buttonStyle(PrimerButtonStyle(accent: true)) }
                    else { Button { showTextPost = true } label: { Label("Post to PR…", systemImage: "paperplane") }.buttonStyle(PrimerButtonStyle(accent: true)) }
                }
            }
            Button { open(r) } label: { Label("Open in browser", systemImage: "safari") }.buttonStyle(PrimerButtonStyle())
            Button { savePNG(r) } label: { Label("Save image…", systemImage: "square.and.arrow.down") }.buttonStyle(PrimerButtonStyle())
            if r.prNumber != nil {
                Button { showPreviewPost = true } label: { Label("Post preview…", systemImage: "photo") }.buttonStyle(r.text == nil ? PrimerButtonStyle(accent: true) : PrimerButtonStyle())
            }
        } else {
            Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(r.output ?? "", forType: .string); copied = true
                Task { try? await Task.sleep(for: .seconds(2)); copied = false } } label: { Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") }.buttonStyle(PrimerButtonStyle())
            if r.prNumber != nil {
                Button { showTextPost = true } label: { Label(r.kind == .writeDescription ? "Use as description…" : "Post to PR…", systemImage: "paperplane") }.buttonStyle(PrimerButtonStyle(accent: true))
            }
        }
    }

    /// The PR a run was for, if it is still open. A PR job can't run without it.
    private func pullRequest(for r: JobRun) -> PullRequest? { r.prNumber.flatMap { n in state.pullRequests.first { $0.number == n } } }

    private func rerunButton(_ r: JobRun) -> some View {
        let missing = r.isPRScope && pullRequest(for: r) == nil
        return Button { rerun(r) } label: { Label("Run again", systemImage: "arrow.clockwise") }
            .buttonStyle(PrimerButtonStyle()).disabled(missing || !state.scanProvider.ready)
            .help(missing ? "This pull request isn't open any more" : !state.scanProvider.ready ? "Add an API key in Settings first"
                  : r.status == .done ? "Run it again as a new run. This result is kept." : "Run it again")
    }

    /// Starts a fresh run of the same job. A finished result is kept next to the new one so the two can be compared; a failed run is replaced.
    private func rerun(_ r: JobRun) {
        let pr = pullRequest(for: r)
        if r.status == .failed { state.deleteRun(r.id) }
        state.rerun(r, pr: pr)
    }

    private func open(_ r: JobRun) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("better-git-\(r.kind.rawValue)-\(r.id.prefix(8)).html")
        try? (r.output ?? "").write(to: url, atomically: true, encoding: .utf8)
        NSWorkspace.shared.open(url)
    }

    private func savePNG(_ r: JobRun) {
        let panel = NSSavePanel(); panel.allowedContentTypes = [.png]; panel.nameFieldStringValue = "\(r.kind.rawValue)-\(r.prNumber.map(String.init) ?? "repo").png"
        guard panel.runModal() == .OK, let url = panel.url, let html = r.output else { return }
        Task { if let png = try? await HTMLCapture.png(html: html) { try? png.write(to: url) } }
    }
}

// MARK: Posting

/// Captures the page as an image, shows it, and posts it to the PR on confirmation.
struct PostPreviewSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let run: JobRun
    @State private var png: Data?
    @State private var failure: String?
    @State private var text = ""
    @State private var error: String?

    var body: some View {
        let busy = state.jobPosting.contains(run.id)
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: "Post a preview on \(Theme.prNumber(run.prNumber ?? 0))").font(.scaled(size: 15, weight: .semibold))
            Text("The page is captured as an image and saved on a branch called better-git-previews in this repository, then shown in a comment on the pull request. Anyone who can see the repository can see it.")
                .font(.scaled(size: 12.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            Group {
                if let png, let image = NSImage(data: png) {
                    // The page is tall, so it scrolls at a readable width instead of shrinking to a thumbnail.
                    ScrollView {
                        Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: .infinity)
                    }
                    .frame(height: 380).clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
                } else if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn).font(.scaled(size: 12.5))
                } else {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Capturing the page…").foregroundStyle(Theme.dim) }
                }
            }.frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
            Text("Comment text (optional)").font(.scaled(size: 12, weight: .medium)).foregroundStyle(Theme.dim)
            TextEditor(text: $text).font(.scaled(size: 12.5)).scrollContentBackground(.hidden).padding(6).frame(height: 70)
                .background(Theme.inset, in: RoundedRectangle(cornerRadius: 7)).overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.line))
            if let error { Text(verbatim: error).font(.scaled(size: 12.5)).foregroundStyle(Theme.bad).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(PrimerButtonStyle())
                Button {
                    guard let png else { return }
                    Task { error = await state.postPreview(run, png: png, text: text); if error == nil { dismiss() } }
                } label: { if busy { ProgressView().controlSize(.small) } else { Text(verbatim: "Post to \(Theme.prNumber(run.prNumber ?? 0))") } }
                    .buttonStyle(PrimerButtonStyle(accent: true)).disabled(png == nil || busy)
            }
        }
        .padding(20).frame(width: 680)
        .task {
            guard png == nil, let html = run.output else { return }
            do { png = try await HTMLCapture.png(html: html) } catch { failure = error.localizedDescription }
        }
    }
}

/// An editable preview of text that is about to go onto the PR: a review comment, or a new description.
struct PostTextSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let run: JobRun
    @State private var text = ""
    @State private var asComment = false
    @State private var error: String?

    private var isDescription: Bool { run.kind == .writeDescription && !asComment }

    var body: some View {
        let busy = state.jobPosting.contains(run.id)
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: (isDescription ? "Replace the description of " : "Post a comment on ") + Theme.prNumber(run.prNumber ?? 0)).font(.scaled(size: 15, weight: .semibold))
            Text(isDescription ? "This overwrites the current description. Anything not copied here is lost." : "This is written on the pull request from your GitHub account. Edit it first if you like.")
                .font(.scaled(size: 12.5)).foregroundStyle(isDescription ? Theme.warn : Theme.dim).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text).font(.scaled(size: 12.5, design: .monospaced)).scrollContentBackground(.hidden).padding(8).frame(minHeight: 300)
                .background(Theme.inset, in: RoundedRectangle(cornerRadius: 7)).overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.line))
            if run.kind == .writeDescription {
                Toggle("Post as a comment instead", isOn: $asComment).toggleStyle(.switch).controlSize(.small).font(.scaled(size: 12.5))
            }
            if let error { Text(verbatim: error).font(.scaled(size: 12.5)).foregroundStyle(Theme.bad).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(PrimerButtonStyle())
                Button {
                    Task {
                        error = isDescription ? await state.applyJobDescription(run, body: text) : await state.postJobComment(run, body: text)
                        if error == nil { dismiss() }
                    }
                } label: { if busy { ProgressView().controlSize(.small) } else { Text(isDescription ? "Replace description" : "Post comment") } }
                    .buttonStyle(PrimerButtonStyle(accent: !isDescription, danger: isDescription)).disabled(busy || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20).frame(width: 680)
        .onAppear { if text.isEmpty { text = run.text ?? run.output ?? "" } }
    }
}

/// A text result you can read and copy, set in a plain column.
struct TextResult: View {
    let text: String
    var body: some View {
        PageScroll {
            Text(verbatim: text).font(.scaled(size: 12.5, design: .monospaced)).foregroundStyle(Theme.foreground).textSelection(.enabled)
                .padding(24).frame(maxWidth: 860, alignment: .leading).frame(maxWidth: .infinity)
        }
    }
}

// MARK: Rendering

/// The page the agent made, shown live (it loads Tailwind and Mermaid from CDNs, so it needs the network).
struct WebPreview: NSViewRepresentable {
    let html: String
    func makeNSView(context: Context) -> WKWebView {
        let w = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        w.setValue(false, forKey: "drawsBackground")
        w.loadHTMLString(html, baseURL: nil)
        return w
    }
    func updateNSView(_ view: WKWebView, context: Context) {}
}

/// Just enough Markdown for the reports: headings, bullets, code blocks, and inline formatting inside paragraphs.
struct MarkdownView: View {
    let text: String

    private struct Block: Identifiable { let id: Int; let kind: Kind; let text: String
        enum Kind { case h1, h2, h3, bullet, code, para } }

    private var blocks: [Block] {
        var out: [Block] = []; var code: [String]? = nil
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if raw.hasPrefix("```") {
                if let c = code { out.append(Block(id: out.count, kind: .code, text: c.joined(separator: "\n"))); code = nil } else { code = [] }
                continue
            }
            if code != nil { code!.append(raw); continue }
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { continue }
            if t.hasPrefix("### ") { out.append(Block(id: out.count, kind: .h3, text: String(t.dropFirst(4)))) }
            else if t.hasPrefix("## ") { out.append(Block(id: out.count, kind: .h2, text: String(t.dropFirst(3)))) }
            else if t.hasPrefix("# ") { out.append(Block(id: out.count, kind: .h1, text: String(t.dropFirst(2)))) }
            else if t.hasPrefix("- ") || t.hasPrefix("* ") { out.append(Block(id: out.count, kind: .bullet, text: String(t.dropFirst(2)))) }
            else { out.append(Block(id: out.count, kind: .para, text: t)) }
        }
        if let c = code { out.append(Block(id: out.count, kind: .code, text: c.joined(separator: "\n"))) }
        return out
    }

    private func inline(_ s: String) -> Text {
        if let a = try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) { return Text(a) }
        return Text(verbatim: s)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks) { b in
                switch b.kind {
                case .h1: inline(b.text).font(.scaled(size: 20, weight: .semibold)).padding(.top, 6)
                case .h2: inline(b.text).font(.scaled(size: 17, weight: .semibold)).padding(.top, 10)
                case .h3: inline(b.text).font(.scaled(size: 14.5, weight: .semibold)).padding(.top, 4)
                case .bullet: HStack(alignment: .top, spacing: 8) { Text("•").foregroundStyle(Theme.faint); inline(b.text).font(.scaled(size: 13)) }
                case .code: Text(verbatim: b.text).font(.scaled(size: 12, design: .monospaced)).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.inset, in: RoundedRectangle(cornerRadius: 6))
                case .para: inline(b.text).font(.scaled(size: 13)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }.textSelection(.enabled)
    }
}


// MARK: The agent's conversation

/// Everything the agent says and does, in order, live while it runs: its commentary, each file it reads and search it makes,
/// and what comes back. For a review, the two agents are told apart by a label.
struct JobConversationView: View {
    let run: JobRun
    /// For replay: show only what had happened this many seconds into the run.
    var upTo: TimeInterval? = nil
    @State private var expanded: Set<String> = []

    private var events: [JobEvent] { upTo.map { t in run.events.filter { $0.at.timeIntervalSince(run.startedAt) <= t } } ?? run.events }
    private var lanes: [String] { Array(Set(run.events.compactMap(\.lane))).sorted() }

    var body: some View {
        VStack(spacing: 0) {
            if run.status == .running { liveBar }
            if events.isEmpty {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Starting the agent…").foregroundStyle(Theme.dim)
                    Text("The first steps appear here as soon as it begins.").font(.scaled(size: 12)).foregroundStyle(Theme.faint)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if Snapshot.active {
                VStack(alignment: .leading, spacing: 0) { rows }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                ScrollViewReader { proxy in
                    ScrollView { LazyVStack(alignment: .leading, spacing: 0) { rows }.padding(.vertical, 8) }
                        .onChange(of: events.count) { _, _ in
                            if run.status == .running || upTo != nil, let last = events.last { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(last.id, anchor: .bottom) } }
                        }
                }
            }
        }
    }

    static func clock(_ t: TimeInterval) -> String { String(format: "%d:%02d", Int(max(t, 0)) / 60, Int(max(t, 0)) % 60) }

    private var liveBar: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let secs = Int(ctx.date.timeIntervalSince(run.startedAt))
            let tools = run.events.filter { $0.kind == .tool }.count
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Working").font(.scaled(size: 12.5, weight: .medium))
                Text(verbatim: String(format: "%d:%02d", secs / 60, secs % 60)).font(.scaled(size: 12.5).monospacedDigit()).foregroundStyle(Theme.dim)
                Text(verbatim: "\(tools) tool call\(tools == 1 ? "" : "s")").font(.scaled(size: 12.5)).foregroundStyle(Theme.dim)
                Spacer()
                Text("The page or report is written at the end, so the last step can take a few minutes.").font(.scaled(size: 12)).foregroundStyle(Theme.faint)
            }.padding(.horizontal, 16).frame(height: 36).background(Theme.panel)
        }
    }

    @ViewBuilder private var rows: some View {
        ForEach(events) { e in row(e).id(e.id) }
    }

    @ViewBuilder private func row(_ e: JobEvent) -> some View {
        HStack(alignment: .top, spacing: 10) {
            icon(e).frame(width: 18).padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if lanes.count > 1, let lane = e.lane { Text(verbatim: lane).font(.scaled(size: 11, weight: .medium)).foregroundStyle(Theme.accent) }
                    if e.kind == .tool { Text(verbatim: e.title).font(.scaled(size: 12, weight: .semibold)).foregroundStyle(Theme.dim) }
                    Text(verbatim: upTo == nil ? e.at.formatted(date: .omitted, time: .standard) : Self.clock(e.at.timeIntervalSince(run.startedAt))).font(.scaled(size: 11).monospacedDigit()).foregroundStyle(Theme.faint)
                }
                switch e.kind {
                case .started:
                    Text(verbatim: e.text).font(.scaled(size: 12.5)).foregroundStyle(Theme.dim)
                case .said:
                    VStack(alignment: .leading, spacing: 4) {
                        MarkdownView(text: expanded.contains(e.id) || e.characters == 0 ? e.text : String(e.text.prefix(600)) + (e.text.count > 600 ? "…" : ""))
                            .font(.scaled(size: 13))
                        if e.characters > 0 { Text(verbatim: "\(e.characters) characters").font(.scaled(size: 11.5)).foregroundStyle(Theme.faint) }
                        if e.text.count > 600 { expandButton(e) }
                    }
                case .tool:
                    Text(verbatim: e.text).font(.scaled(size: 12.5, design: .monospaced)).foregroundStyle(Theme.text).lineLimit(2).truncationMode(.middle)
                case .toolResult:
                    let open = expanded.contains(e.id)
                    let lines = e.text.split(separator: "\n", omittingEmptySubsequences: false)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: open ? e.text : String(lines.first ?? "").prefix(160) + (lines.count > 1 ? "  …" : ""))
                            .font(.scaled(size: 12, design: .monospaced)).foregroundStyle(e.isError ? Theme.bad : Theme.faint)
                            .lineLimit(open ? nil : 1).textSelection(.enabled)
                        if lines.count > 1 || e.characters > 0 { expandButton(e) }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, e.kind == .toolResult ? 2 : 6).frame(maxWidth: .infinity, alignment: .leading)
        .background(e.kind == .said ? Theme.panel.opacity(0.6) : Color.clear)
    }

    private func expandButton(_ e: JobEvent) -> some View {
        Button(expanded.contains(e.id) ? "Show less" : "Show more") {
            if expanded.contains(e.id) { expanded.remove(e.id) } else { expanded.insert(e.id) }
        }.buttonStyle(.plain).font(.scaled(size: 11.5)).foregroundStyle(Theme.accent)
    }

    @ViewBuilder private func icon(_ e: JobEvent) -> some View {
        switch e.kind {
        case .started: Image(systemName: "play.circle").foregroundStyle(Theme.dim)
        case .said: Image(systemName: "sparkle").foregroundStyle(Theme.accent)
        case .tool:
            Image(systemName: e.title == "Read" ? "doc.text" : e.title == "Grep" ? "magnifyingglass" : e.title == "Glob" ? "folder" : e.title == "Bash" ? "terminal" : "wrench")
                .foregroundStyle(Theme.dim)
        case .toolResult: Image(systemName: "arrow.turn.down.right").foregroundStyle(e.isError ? Theme.bad : Theme.faint)
        }
    }
}


enum ReplayClock { static func format(_ t: TimeInterval) -> String { String(format: "%d:%02d", Int(max(t, 0)) / 60, Int(max(t, 0)) % 60) } }

// MARK: Replay

/// Scrubs through a finished run: drag the slider and the conversation shows what had happened by then.
struct ReplayView: View {
    let run: JobRun
    @State private var t: Double = 0
    private var length: Double { max(1, (run.events.last?.at ?? run.finishedAt ?? .now).timeIntervalSince(run.startedAt)) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(ReplayClock.format(t)).font(.scaled(size: 12).monospacedDigit()).foregroundStyle(Theme.dim).frame(width: 40, alignment: .trailing)
                Slider(value: $t, in: 0...length)
                Text(ReplayClock.format(length)).font(.scaled(size: 12).monospacedDigit()).foregroundStyle(Theme.faint).frame(width: 40, alignment: .leading)
            }.padding(.horizontal, 16).frame(height: 40).background(Theme.panel)
            Rectangle().fill(Theme.line).frame(height: 1)
            JobConversationView(run: run, upTo: t)
        }
        .onAppear { t = length }
    }
}

// MARK: Plan approval

/// The agent's plan, ready for a decision. Nothing is written until it is approved; the plan can be edited first.
struct PlanApprovalView: View {
    @Environment(AppState.self) private var state
    let run: JobRun
    @State private var plan = ""
    @State private var loaded = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "hand.raised.fill").foregroundStyle(Theme.warn)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Approve the plan").font(.scaled(size: 13.5, weight: .semibold))
                    Text("No code is written until you approve. Edit the plan if it needs changing; the agent will follow your version.").font(.scaled(size: 12)).foregroundStyle(Theme.dim)
                }
                Spacer()
                Button("Decline") { state.rejectPlan(run.id) }.buttonStyle(PrimerButtonStyle())
                Button { state.approvePlan(run.id, plan: plan) } label: { Label("Approve and run", systemImage: "checkmark") }.buttonStyle(PrimerButtonStyle(accent: true))
            }.padding(.horizontal, 16).padding(.vertical, 10).background(Theme.panel)
            Rectangle().fill(Theme.line).frame(height: 1)
            TextEditor(text: $plan).font(.scaled(size: 13, design: .monospaced)).scrollContentBackground(.hidden).padding(12).background(Theme.inset)
        }
        .onAppear { if !loaded { plan = run.output ?? ""; loaded = true } }
    }
}
