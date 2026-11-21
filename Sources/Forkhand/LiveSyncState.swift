import SwiftUI
import AppKit
import ForkhandCore

/// What the live sync holds between asks. Not observed: none of it is drawn.
final class LiveSyncBox {
    var etags: [String: String] = [:]
    var next: [String: Date] = [:]
    var heads: [Int: String] = [:]          // the head commit of each pull request being watched, for its checks
    var lastEvent: String?
    var eventsPoll: Int?
    var loop: Task<Void, Never>?
    var busy = false
}

// Live sync: what you are looking at on GitHub is asked about every few seconds with a conditional request, which costs nothing while it
// hasn't changed, and is fetched again the moment it has. The repository's event feed says what else changed. See `SyncPolicy` for the pace.

extension AppState {
    /// The pull request on screen, if one is.
    var watchedPR: Int? {
        guard let id = activeView, let item = drawers.first(where: { $0.id == id }), case .pr(let n) = item.kind else { return nil }
        return closedPRs[n] == nil ? n : nil
    }

    func startLiveSync() {
        guard !Snapshot.active, live.loop == nil else { return }
        live.loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                await self?.liveTick()
            }
        }
    }

    /// The repository changed: nothing held about the old one applies.
    func resetLiveSync() { live.etags = [:]; live.next = [:]; live.heads = [:]; live.lastEvent = nil; liveChecked = [:] }

    private func liveTick() async {
        guard liveSync, !live.busy, let repo, let slug = githubSlug else { return }
        live.busy = true; defer { live.busy = false }
        let now = Date(), active = NSApp.isActive
        // Once the allowance has reset, the count held from before no longer applies.
        if let reset = liveReset, reset <= now { liveRemaining = nil; liveReset = nil }
        let gh = GitHubClient(repoURL: repo.url)
        func due(_ key: String, _ kind: SyncPolicy.Kind) -> Bool {
            guard let every = SyncPolicy.interval(kind, appActive: active, remaining: liveRemaining, eventsPoll: live.eventsPoll) else { return false }
            if let at = live.next[key], at > now { return false }
            live.next[key] = now.addingTimeInterval(every)
            return true
        }
        func ask(_ key: String, _ path: String) async -> GitHubReply {
            let r = await gh.conditional(path, etag: live.etags[key])
            if let n = r.remaining { liveRemaining = n; liveReset = r.reset }
            if r.ok, let e = r.etag { live.etags[key] = e }
            return r
        }

        if let n = watchedPR {
            if due("pr:\(n)", .pullRequest) {
                let r = await ask("pr:\(n)", "repos/\(slug)/pulls/\(n)")
                if r.ok || r.notModified { liveChecked[n] = Date() }
                if r.ok {
                    let first = live.heads[n] == nil
                    if let o = (try? JSONSerialization.jsonObject(with: Data(r.body.utf8))) as? [String: Any], let sha = (o["head"] as? [String: Any])?["sha"] as? String { live.heads[n] = sha }
                    // The first answer is only the version to compare against; the page has just loaded the same thing.
                    if !first { await refreshPR(n); await refreshPullRequestsQuietly() }
                }
            }
            if let sha = live.heads[n], due("checks:\(n)", .checks) {
                let key = "checks:\(n):\(sha)"
                let had = live.etags[key] != nil
                let r = await ask(key, "repos/\(slug)/commits/\(sha)/check-runs?per_page=100")
                if r.ok, had { await refreshPullRequestsQuietly(); prDetails[n] = (try? await gh.detail(number: n)) ?? prDetails[n] }
            }
        }

        if due("events", .events) {
            let r = await ask("events", "repos/\(slug)/events?per_page=50")
            if let p = r.pollInterval { live.eventsPoll = p }
            if r.ok {
                let seen = live.lastEvent
                let change = RepoEvents.changes(in: r.body, since: seen)
                live.lastEvent = change.newest ?? seen
                // The first read only marks where the feed stands.
                if seen != nil, !change.isEmpty {
                    for n in change.pullRequests where n != watchedPR { prDetails[n] = nil; prPatches[n] = nil; feedback[n] = nil; prCommits[n] = nil }   // read again when next opened
                    if let n = watchedPR, change.pullRequests.contains(n) { await refreshPR(n) }
                    await refreshPullRequestsQuietly()
                    live.next["list"] = Date().addingTimeInterval(60)
                }
            }
        }

        // The list is a full query each time, so it is only kept fresh while a page that shows it is open.
        let listPages: Set<Section> = [.owners, .pipeline, .inbox, .mission]
        if activeView == nil, listPages.contains(section), due("list", .list) { await refreshPullRequestsQuietly() }
    }

    /// Reads one pull request again and swaps the new version in, so the page never blanks while it loads.
    func refreshPR(_ n: Int) async {
        guard let repo else { return }
        let gh = GitHubClient(repoURL: repo.url)
        async let detail = try? gh.detail(number: n)
        async let patch = try? gh.patch(number: n)
        if let d = await detail { prDetails[n] = d }
        if let p = await patch { prPatches[n] = DiffParser.parse(p) }
        if let slug = githubSlug, let c = try? await gh.inlineComments(number: n, slug: slug) { prComments[n] = c }
        await loadFeedback(n, force: true)
        await loadPRCommits(n, force: true)
    }

    /// The open pull requests, read again without the spinner and without starting any scan. Nothing is redrawn when nothing changed.
    func refreshPullRequestsQuietly() async {
        guard let repo, !prLoading else { return }
        let gh = GitHubClient(repoURL: repo.url)
        guard let all = try? await gh.openPullRequests(includeChecks: false) else { return }
        let checked = (try? await gh.openPullRequests(limit: 60, includeChecks: true)) ?? []
        let fresh = Dictionary(checked.map { ($0.number, $0) }, uniquingKeysWith: { a, _ in a })
        let old = Dictionary(pullRequests.map { ($0.number, $0) }, uniquingKeysWith: { a, _ in a })
        // Checks are only read for the newest sixty; the rest keep what was known about them.
        let merged = all.map { p in fresh[p.number].map { p.withChecks($0.checks, mergeable: $0.mergeable) } ?? old[p.number].map { p.withChecks($0.checks, mergeable: $0.mergeable) } ?? p }
        guard merged != pullRequests else { return }
        pullRequests = merged
        stacks = StackDetector.stacks(from: merged)
        await loadLocalWork()
    }
}

/// On a pull request's page: that it is kept current, when it was last checked, and how much of the hour's allowance is left. Click to stop or start.
struct LiveBadge: View {
    @Environment(AppState.self) private var state
    let pr: Int

    var body: some View {
        let paused = (state.liveRemaining ?? .max) < SyncPolicy.reserve
        let on = state.liveSync && !paused
        TimelineView(.periodic(from: .now, by: 1)) { t in
            let ago = state.liveChecked[pr].map { max(0, Int(t.date.timeIntervalSince($0))) }
            Button { state.liveSync.toggle() } label: {
                HStack(spacing: 5) {
                    Circle().fill(on ? Theme.success : paused && state.liveSync ? Theme.warning : Theme.faint).frame(width: 7, height: 7).accessibilityHidden(true)
                    Text(!state.liveSync ? "Live off" : paused ? "Live paused" : ago.map { $0 < 2 ? "Live" : "Live · \($0)s ago" } ?? "Live").font(Theme.Font.caption.monospacedDigit())
                }
                .foregroundStyle(Theme.mutedForeground).padding(.horizontal, 8).frame(height: 23)
                .background(Theme.secondary, in: Capsule()).contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(!state.liveSync ? "This page is not being kept current. Click to turn live updates on."
                  : SyncPolicy.note(remaining: state.liveRemaining, reset: state.liveReset) + " Checking a pull request that hasn't changed costs nothing. Click to turn live updates off.")
        }
    }
}
