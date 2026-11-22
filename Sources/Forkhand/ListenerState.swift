import SwiftUI
import ForkhandCore

// Listeners: standing instructions that start an agent job when something happens to a pull request, until a date or a spending limit.

extension AppState {
    private var listenersURL: URL? {
        (worktrees.first?.path ?? repo?.url.path).map {
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
                .appendingPathComponent("forkhand/listeners", isDirectory: true).appendingPathComponent(SessionIndexer.encode($0) + ".json")
        }
    }

    func loadListeners() {
        guard !Snapshot.active, let url = listenersURL, let data = try? Data(contentsOf: url) else { listeners = []; return }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        listeners = (try? dec.decode([Listener].self, from: data)) ?? []
    }

    func saveListeners() {
        guard !Snapshot.active, let url = listenersURL else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(listeners) { try? data.write(to: url, options: .atomic) }
    }

    func addListener(_ trigger: Listener.Trigger, expiresAt: Date?, capUSD: Double?, pattern: String? = nil) {
        listeners.insert(Listener(trigger: trigger, expiresAt: expiresAt, capUSD: capUSD, pattern: pattern), at: 0)
        saveListeners(); scheduleListenerCheck()
    }
    func deleteListener(_ id: String) { listeners.removeAll { $0.id == id }; saveListeners() }
    func setListener(_ id: String, enabled: Bool) {
        guard let i = listeners.firstIndex(where: { $0.id == id }) else { return }
        listeners[i].enabled = enabled; saveListeners()
        if enabled { scheduleListenerCheck() }
    }

    /// What the jobs a listener started have cost so far.
    func listenerSpent(_ l: Listener) -> Double { l.runIDs.reduce(0) { $0 + (jobRun($1)?.costUSD ?? 0) } }

    /// Looks at the pull requests a moment after they change, so a burst of updates is one look.
    func scheduleListenerCheck() {
        guard !listeners.isEmpty else { return }
        listenerCheck?.cancel()
        listenerCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { self?.evaluateListeners() }
        }
    }

    func evaluateListeners() {
        guard repo != nil, !listeners.isEmpty else { return }
        let out = ListenerEngine.evaluate(listeners, prs: pullRequests, me: githubUser, spent: { self.listenerSpent($0) },
                                          busy: { kind, n in self.latestRun(of: .builtin(kind), pr: n).map { $0.status == .running || $0.status == .queued } ?? false })
        for (id, keys) in out.forget { if let i = listeners.firstIndex(where: { $0.id == id }) { listeners[i].handled.removeAll { keys.contains($0) } } }
        guard scanProvider.ready else { saveListeners(); return }
        for f in out.fires {
            guard let pr = pullRequest(f.prNumber), let runID = runJob(f.job, pr: pr), let i = listeners.firstIndex(where: { $0.id == f.listenerID }) else { continue }
            listeners[i].handled = Array((listeners[i].handled + [f.key]).suffix(200))
            listeners[i].runIDs = Array((listeners[i].runIDs + [runID]).suffix(200))
            listeners[i].firedCount += 1
            toast(.info, "A listener started \(f.job.title)", "On \(Theme.prNumber(pr.number)): \(pr.title)")
        }
        saveListeners()
        Task { await checkFileListeners() }
    }

    /// Files: when the checkout has new commits that touch what a listener watches, start its job. The first look only notes where the checkout is.
    func checkFileListeners() async {
        guard let repo, scanProvider.ready else { return }
        let watching = listeners.filter { $0.trigger == .filesChange && $0.enabled && !$0.isExpired() && !$0.isOverCap(spent: listenerSpent($0)) }
        for l in watching {
            let head = (await Shell.capture("git", ["rev-parse", "HEAD"], cwd: repo.url, timeout: 15)).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !head.isEmpty, let i = listeners.firstIndex(where: { $0.id == l.id }) else { continue }
            guard let seen = l.lastSeen else { listeners[i].lastSeen = head; saveListeners(); continue }
            if seen == head { continue }
            let diff = await Shell.capture("git", ["diff", "--name-only", seen, head], cwd: repo.url, timeout: 30)
            let paths = diff.stdout.split(separator: "\n").map(String.init)
            guard let j = listeners.firstIndex(where: { $0.id == l.id }) else { continue }
            listeners[j].lastSeen = head
            let hit = ListenerEngine.changedFiles(matching: l.pattern ?? "docs/**", in: paths)
            let running = jobRuns.contains { $0.kind == l.trigger.job && ($0.status == .running || $0.status == .queued) }
            if !hit.isEmpty, !running, let runID = runJob(l.trigger.job, pr: nil), let k = listeners.firstIndex(where: { $0.id == l.id }) {
                listeners[k].runIDs = Array((listeners[k].runIDs + [runID]).suffix(200)); listeners[k].firedCount += 1
                toast(.info, "A listener started \(l.trigger.job.title)", "\(hit.count) file\(hit.count == 1 ? "" : "s") matching \(l.pattern ?? "docs/**") changed.")
            }
            saveListeners()
        }
    }
}

/// Listeners on the Agents page: what starts agents on its own, with a time limit and a spending limit.
struct ListenersView: View {
    @Environment(AppState.self) private var state
    @State private var trigger: Listener.Trigger = .ciFails
    @State private var days = 7
    @State private var cap = 5.0
    @State private var pattern = "docs/**"

    var body: some View {
        PageScroll {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Listeners").font(Theme.Font.title)
                    Text("A listener starts an agent by itself when something happens to a pull request, until a date or a spending limit. It starts one job at a time, never starts the same job twice for one problem, and never pushes.")
                        .font(Theme.Font.body).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 640, alignment: .leading)
                }
                newForm
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) { Text("On now").font(Theme.Font.headline); Counter(n: state.listeners.filter(\.enabled).count) }.padding(.bottom, 8)
                    if state.listeners.isEmpty {
                        Text("Nothing is listening. Add one above.").font(Theme.Font.caption).foregroundStyle(Theme.faint).padding(.vertical, 8)
                    } else {
                        VStack(spacing: 0) { ForEach(state.listeners) { row($0) } }
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
                            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Theme.line))
                    }
                }
            }.padding(24).frame(maxWidth: 860, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { state.loadListeners() }
    }

    private var newForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New listener").font(Theme.Font.bodyStrong)
            HStack(alignment: .bottom, spacing: 14) {
                field("When") {
                    Picker("When", selection: $trigger) { ForEach(Listener.Trigger.allCases, id: \.self) { Text($0.title).tag($0) } }.labelsHidden().frame(width: 300)
                }
                field("For") {
                    Picker("For", selection: $days) { Text("1 day").tag(1); Text("3 days").tag(3); Text("1 week").tag(7); Text("Until I stop it").tag(0) }.labelsHidden().frame(width: 140)
                }
                field("Spend at most") {
                    Picker("Spend at most", selection: $cap) { Text("$2").tag(2.0); Text("$5").tag(5.0); Text("$10").tag(10.0); Text("No limit").tag(0.0) }.labelsHidden().frame(width: 110)
                }
                if trigger == .filesChange {
                    field("Files") { TextField("docs/**", text: $pattern).textFieldStyle(.roundedBorder).font(Theme.Font.mono).frame(width: 180) }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                Button { add() } label: { Label("Turn it on", systemImage: "ear") }.buttonStyle(PrimerButtonStyle(variant: .default))
                    .disabled(trigger != .filesChange && state.githubUser == nil || trigger == .filesChange && pattern.trimmingCharacters(in: .whitespaces).isEmpty)
                    .help(trigger != .filesChange && state.githubUser == nil ? "Needs your GitHub sign-in, so it knows which pull requests are yours" : "")
                Text(verbatim: "Then: \(trigger.actionTitle.lowercased()), as \(trigger.job.title).").font(Theme.Font.caption).foregroundStyle(Theme.faint)
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card)).overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Theme.line))
    }

    private func field<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) { Text(label).font(Theme.Font.caption).foregroundStyle(Theme.faint); content() }
    }

    private func add() {
        state.addListener(trigger, expiresAt: days == 0 ? nil : Calendar.current.date(byAdding: .day, value: days, to: .now), capUSD: cap == 0 ? nil : cap,
                          pattern: trigger == .filesChange ? pattern.trimmingCharacters(in: .whitespaces) : nil)
    }

    private func row(_ l: Listener) -> some View {
        let spent = state.listenerSpent(l)
        let (word, tone): (String, Color) = l.isExpired() ? ("Expired", Theme.faint) : l.isOverCap(spent: spent) ? ("Limit reached", Theme.warning) : l.enabled ? ("Listening", Theme.success) : ("Off", Theme.faint)
        return HStack(alignment: .top, spacing: 12) {
            Circle().fill(tone).frame(width: 8, height: 8).padding(.top, 6).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: l.title).font(Theme.Font.bodyStrong).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Text(word).foregroundStyle(tone)
                    if let e = l.expiresAt { Text(l.isExpired() ? "ended \(e.formatted(.relative(presentation: .named)))" : "until \(e.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))") }
                    else { Text("no end date") }
                    Text(verbatim: String(format: "$%.2f", spent) + (l.capUSD.map { String(format: " of $%.2f", $0) } ?? " spent"))
                    Text("started \(l.firedCount) job\(l.firedCount == 1 ? "" : "s")")
                }.font(Theme.Font.caption).foregroundStyle(Theme.faint)
            }
            Spacer(minLength: 8)
            Toggle("On", isOn: Binding(get: { l.enabled }, set: { state.setListener(l.id, enabled: $0) })).labelsHidden().toggleStyle(.switch).controlSize(.small)
                .accessibilityLabel("Listener on")
            Button { state.deleteListener(l.id) } label: { Image(systemName: "trash").accessibilityLabel("Delete this listener") }
                .buttonStyle(.plain).foregroundStyle(Theme.faint).help("Delete this listener")
        }
        .padding(.horizontal, 14).padding(.vertical, 10).overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
    }
}
