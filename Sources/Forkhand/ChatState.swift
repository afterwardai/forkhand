import SwiftUI
import ForkhandCore

/// Talking to an agent about a pull request or about a job's result.
extension AppState {
    private var chatsURL: URL? { (worktrees.first?.path ?? repo?.url.path).map { ChatStore.fileURL(forRepoRoot: $0) } }

    func loadChats() {
        guard !chatsLoaded, !Snapshot.active, let url = chatsURL else { return }
        chatsLoaded = true
        chats = ChatStore.load(from: url)
    }
    private func saveChats() { if let url = chatsURL { ChatStore.save(chats, to: url) } }

    static func chatKey(pr: Int) -> String { "pr:\(pr)" }
    static func chatKey(run: String) -> String { "run:\(run)" }

    func thread(_ key: String) -> ChatThread { chats[key] ?? ChatThread(key: key) }

    /// What conversations cost today; counted against the day's budget like a job.
    var chatCostToday: Double {
        let start = RunLedger.startOfDay()
        return chats.values.flatMap(\.messages).filter { $0.at >= start }.reduce(0) { $0 + ($1.costUSD ?? 0) }
    }

    /// Sends a question. The reply arrives when the agent finishes; until then `chatBusy[key]` says what it is doing.
    func sendChat(_ key: String, subject: ChatPrompts.Subject, pr: PullRequest?, question: String, agent: AgentChoice? = nil) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, chatBusy[key] == nil, let repo else { return }
        let provider = provider(for: chatAgents[key] ?? agent)
        guard provider.ready else { toast(.warning, "Add an API key first", "This model's account needs one in Settings."); return }
        if spentToday >= factory.dailyUSD { toast(.warning, "Today's budget is spent", "Raise daily_usd in .factory/budgets.yml to keep chatting."); return }
        loadChats()
        var t = thread(key)
        let history = t.messages
        // A question left unanswered (the app was quit mid-reply) is asked again, not written twice.
        if !(t.messages.last?.role == .user && t.messages.last?.text == q) { t.messages.append(ChatMessage(role: .user, text: q)) }
        chats[key] = t; chatBusy[key] = "Thinking…"; chatLive[key] = LiveReply(); saveChats()
        let name = repoDisplayName
        let budget = max(factoryHasBudgets ? factory.perRunUSD / 2 : agentScanBudget, 0.25)
        chatTasks[key] = Task {
            defer { chatTasks[key] = nil }
            var reply: ChatMessage
            do {
                var ctx = JobContext()
                if let pr {
                    if let cached = chatContexts[pr.number] { ctx = cached }
                    else { ctx = try await GitHubClient(repoURL: repo.url).jobContext(number: pr.number); chatContexts[pr.number] = ctx }
                    ctx.riskSummary = riskSummary(pr.number); ctx.conflictSummary = conflictSummary(pr.number)
                    ctx.status = await statusBrief(pr)
                }
                ctx.repoName = name
                let prompt = ChatPrompts.prompt(subject: subject, context: ctx, history: history, question: q)
                let r = try await JobRunner.run(prompt, kind: .custom, repo: repo.url, provider: provider, budgetUSD: budget) { e in
                    // Everything is passed on as it happens: thinking, each tool call, and the words of the answer as they are written.
                    Task { @MainActor in
                        guard self.chatBusy[key] != nil else { return }
                        var live = self.chatLive[key] ?? LiveReply()
                        live.take(e); self.chatLive[key] = live; self.chatBusy[key] = live.status
                    }
                }
                let text = JobOutput.markdown(from: r.text)
                await Task.yield()
                reply = ChatMessage(role: .assistant, text: text, costUSD: r.cost, model: r.model, steps: chatLive[key]?.kept(final: r.text))
                agentSpend += r.cost ?? 0
            } catch {
                let msg = stopped.remove(key) != nil ? "You stopped this reply." : (error as? AgentScanError)?.errorDescription ?? error.localizedDescription
                reply = ChatMessage(role: .assistant, text: String(msg.split(separator: "\n").first ?? "The agent didn't answer."), isError: true)
            }
            var cur = thread(key); cur.messages.append(reply); chats[key] = cur
            chatBusy[key] = nil; chatLive[key] = nil; saveChats()
        }
    }

    func clearChat(_ key: String) { chats[key] = nil; saveChats() }

    /// Stops the reply being written.
    func stopChat(_ key: String) {
        guard let t = chatTasks[key] else { return }
        stopped.insert(key); t.cancel()
    }

    /// Where a pull request stands right now, for an agent: checks (with the failing ones named), whether it merges, the review, open threads
    /// and clashes. Uses the newest copy of the pull request the app has, and reads its failing checks if they haven't been read yet.
    func statusBrief(_ pr: PullRequest) async -> String {
        let live = pullRequest(pr.number) ?? pr
        var failing = prDetails[pr.number]?.failing ?? []
        if live.checks == .failing, failing.isEmpty, let repo, let d = try? await GitHubClient(repoURL: repo.url).detail(number: pr.number) { failing = d.failing }
        return PRStatusBrief.text(pr: live, failing: failing, feedback: feedbackSummaries[pr.number], clashes: conflictSummary(pr.number))
    }

    /// Replaces a finished job's result with an agent's revised version of it.
    func useAsResult(_ runID: String, text: String) {
        updateRun(runID) { $0.output = text }
        toast(.success, "Result updated", "The job now shows the revised version.")
    }
}


/// What has been put on GitHub for a pull request from this app: a preview image, a comment, a new description, a review.
enum PostKind: String, CaseIterable {
    case preview, comment, description, review, push
    var label: String { switch self { case .preview: "Preview posted"; case .comment: "Comment posted"; case .description: "Description updated"; case .review: "Review posted"; case .push: "Pushed" } }
    var icon: String { switch self { case .preview: "photo"; case .comment: "bubble.left"; case .description: "text.alignleft"; case .review: "checkmark.bubble"; case .push: "arrow.up.circle" } }
}

extension AppState {
    /// Everything this app has posted to the PR, in a stable order.
    func posted(pr n: Int) -> [PostKind] {
        var kinds = Set(jobRuns.filter { $0.prNumber == n }.flatMap(\.posts).compactMap { PostKind(rawValue: $0.kind) })
        if agentVerdicts[n]?.postedAt != nil { kinds.insert(.review) }
        return PostKind.allCases.filter(kinds.contains)
    }
}

extension AppState {
    /// Where the latest post of this kind is on GitHub: the comment or review itself where we know it, else the pull request.
    func postURL(pr n: Int, kind: PostKind) -> URL? {
        let posts = jobRuns.filter { $0.prNumber == n }.flatMap(\.posts).filter { $0.kind == kind.rawValue }.sorted { $0.at > $1.at }
        return posts.compactMap { postLink($0, pr: n) }.first ?? (posted(pr: n).contains(kind) ? prURL(n) : nil)
    }

    /// Where a post is on GitHub. Previews posted by older versions recorded the image's address, which isn't the comment, so those open the pull request.
    func postLink(_ p: JobRun.Post, pr n: Int?) -> URL? {
        if p.kind == "preview", !(p.url ?? "").contains("#issuecomment") { return n.flatMap(prURL) }
        return p.url.flatMap(URL.init(string:)) ?? n.flatMap(prURL)
    }
}

/// A "posted" mark that opens what was posted on GitHub when clicked.
struct PostedLink<Content: View>: View {
    let url: URL?
    let label: String
    @ViewBuilder var content: Content
    var body: some View {
        if let url {
            Button { NSWorkspace.shared.open(url) } label: { content }
                .buttonStyle(.plain).help("\(label). Open it on GitHub").onHover { $0 ? NSCursor.pointingHand.push() : NSCursor.pop() }
        } else { content.help(label) }
    }
}

/// Small icons for what has been posted to a PR, for cards and table rows. Each opens it on GitHub, and says what it is on hover.
struct PostedIcons: View {
    @Environment(AppState.self) private var state
    let pr: Int
    var body: some View {
        let kinds = state.posted(pr: pr)
        if !kinds.isEmpty {
            HStack(spacing: 4) {
                ForEach(kinds, id: \.self) { k in
                    PostedLink(url: state.postURL(pr: pr, kind: k), label: k.label) {
                        Image(systemName: k.icon).font(.scaled(size: 9, weight: .semibold)).foregroundStyle(Theme.success).accessibilityHidden(true)
                            .frame(width: 18, height: 18).background(Theme.success.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.success.opacity(0.3)))
                    }
                }
            }
        }
    }
}

/// The same, written out, for a PR's header.
struct PostedChips: View {
    @Environment(AppState.self) private var state
    let pr: Int
    var body: some View {
        ForEach(state.posted(pr: pr), id: \.self) { k in
            let url = state.postURL(pr: pr, kind: k)
            PostedLink(url: url, label: k.label) { Chip(text: k.label + (url == nil ? "" : " ↗"), tone: .good, icon: k.icon) }
        }
    }
}

/// One post of a run, as a chip that opens it on GitHub.
struct PostChip: View {
    @Environment(AppState.self) private var state
    let post: JobRun.Post
    var pr: Int?
    var body: some View {
        if let k = PostKind(rawValue: post.kind) {
            let url = state.postLink(post, pr: pr)
            PostedLink(url: url, label: k.label) { Chip(text: k.label + (url == nil ? "" : " ↗"), tone: .good, icon: k.icon) }
        }
    }
}


extension AppState {
    /// Posts a review with its findings on the lines they are about. If GitHub refuses a line (the PR moved on since it was read), the review is
    /// posted without them and the comments are listed in its text instead, so nothing is lost.
    func postReviewWithComments(_ run: JobRun, body: String, event: ReviewComposer.Event, comments: [InlineDraft]) async -> String? {
        guard let repo, let n = run.prNumber, !jobPosting.contains(run.id) else { return nil }
        jobPosting.insert(run.id); defer { jobPosting.remove(run.id) }
        if githubSlug == nil { githubSlug = await repo.remoteSlug().flatMap(GitHubClient.slug(fromRemote:)) }
        guard let slug = githubSlug else { return "This repository has no GitHub remote." }
        let gh = GitHubClient(repoURL: repo.url)
        do {
            let link = try await gh.postReview(number: n, slug: slug, body: body, event: event, comments: comments)
            record(run.id, .init(kind: "review", url: link ?? prURL(n)?.absoluteString))
            toast(.success, "Review posted", comments.isEmpty ? "On \(Theme.prNumber(n))." : "With \(comments.count) comment\(comments.count == 1 ? "" : "s") on the lines they are about.")
            return nil
        } catch {
            let msg = error.localizedDescription
            guard !comments.isEmpty, msg.contains("422") || msg.localizedCaseInsensitiveContains("could not be resolved") || msg.localizedCaseInsensitiveContains("line") else {
                return String(msg.split(separator: "\n").first ?? "GitHub refused the review.")
            }
            let listed = comments.map { "- `\($0.path):\($0.line)` \($0.body.replacingOccurrences(of: "\n", with: " "))" }.joined(separator: "\n")
            do {
                let link = try await gh.postReview(number: n, slug: slug, body: body + "\n\n**Comments that couldn't be placed on a line**\n" + listed, event: event, comments: [])
                record(run.id, .init(kind: "review", url: link ?? prURL(n)?.absoluteString))
                toast(.warning, "Review posted without line comments", "GitHub couldn't place them, so they are in the review text.")
                return nil
            } catch { return String(error.localizedDescription.split(separator: "\n").first ?? "GitHub refused the review.") }
        }
    }
}
