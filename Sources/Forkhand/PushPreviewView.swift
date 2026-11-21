import SwiftUI
import ForkhandCore

extension AppState {
    /// Shows what a push would send. The list appears at once from the refs already here, then a fetch checks whether the remote moved on.
    func loadPushPreview() async {
        guard let repo else { return }
        pushPreviewChecking = false; pushPreviewLoaded = false
        pushPreview = try? await repo.pushPreview()
        pushPreviewLoaded = true
        guard pushPreview?.upstream != nil else { return }
        pushPreviewChecking = true
        defer { pushPreviewChecking = false }
        try? await repo.fetchUpstream()
        pushPreview = try? await repo.pushPreview()
        if let p = pushPreview { ahead = p.totalCommits; behind = p.behind }
    }

    /// Pushes what the preview showed. A branch that was never pushed is published and linked to its remote branch.
    func push(preview p: PushPreview?) async {
        guard let p, p.isFirstPush else { await push(); return }
        pushing = true
        defer { pushing = false }
        await mutate("Push failed") { try await $0.publish(p.branch, remote: p.remote) }
    }
}

/// One commit in a pull or push preview.
struct CommitStatRow: View {
    let c: CommitStat
    var body: some View {
        HStack(spacing: 10) {
            Avatar(login: c.name, email: c.email, size: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: c.subject.isEmpty ? "(no message)" : c.subject).font(.scaled(size: 13, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
                HStack(spacing: 8) {
                    Text(verbatim: c.name).lineLimit(1)
                    if c.attribution.isAgentInvolved { Image(systemName: "sparkle").font(.scaled(size: 9, weight: .bold)).foregroundStyle(Theme.done).help(c.attribution.model ?? c.attribution.agent?.rawValue ?? "Agent-assisted").accessibilityLabel(c.attribution.model ?? c.attribution.agent?.rawValue ?? "Agent-assisted") }
                    Text(verbatim: Fmt.ago(c.date))
                    Text(verbatim: String(c.hash.prefix(7))).font(.scaled(size: 11, design: .monospaced)).foregroundStyle(Theme.faint)
                }.font(.scaled(size: 11.5)).foregroundStyle(Theme.dim)
            }
            Spacer(minLength: 6)
            if c.files > 0 {
                HStack(spacing: 5) { Text(verbatim: "+\(c.additions)").foregroundStyle(Theme.good); Text(verbatim: "−\(c.deletions)").foregroundStyle(Theme.bad) }.font(.scaled(size: 11.5).monospacedDigit())
            }
        }
        .padding(.horizontal, 14).frame(height: 49)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
    }
}

/// The Push button: opens a preview of the outgoing commits instead of pushing blind.
struct PushPreviewButton: View {
    @Environment(AppState.self) private var state
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 4) {
                Group {
                    if state.pushing { ProgressView().controlSize(.small) }
                    else { Image(systemName: "arrow.up").font(.scaled(size: 14, weight: .medium)).accessibilityHidden(true) }
                }.frame(width: 16, height: 16)
                if state.ahead > 0 && !state.pushing { Counter(n: state.ahead) }
            }
            .padding(.horizontal, 12).frame(minWidth: 40, maxHeight: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(ChromeButtonStyle(active: open))
        .disabled(state.repo == nil || state.pushing)
        .help(state.pushing ? "Pushing…" : (state.ahead > 0 ? "Preview and push \(state.ahead) commit\(state.ahead == 1 ? "" : "s")" : "See what a push would send")).accessibilityLabel(state.pushing ? "Pushing…" : "Preview and push").accessibilityValue(state.ahead > 0 && !state.pushing ? "\(state.ahead) ahead" : "")
        .overlay(alignment: .leading) { Rectangle().fill(Theme.line).frame(width: 1) }
        .popover(isPresented: $open, arrowEdge: .bottom) { PushPreviewView { open = false } }
    }
}

struct PushPreviewView: View {
    @Environment(AppState.self) private var state
    let dismiss: () -> Void

    var body: some View {
        let p = state.pushPreview
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(p?.isFirstPush == true ? "Publish to" : "Push to").font(.scaled(size: 13, weight: .semibold))
                if let p { BranchRef(name: p.target) }
                Spacer(minLength: 8)
                if state.pushPreviewChecking { ProgressView().controlSize(.small); Text("Checking…").font(.scaled(size: 12)).foregroundStyle(Theme.dim) }
            }.padding(.horizontal, 14).frame(height: 40)
            Rectangle().fill(Theme.line).frame(height: 1)
            content(p)
            Rectangle().fill(Theme.line).frame(height: 1)
            footer(p)
        }
        .frame(width: 440).background(Theme.panel)
        .task { if !Snapshot.active { await state.loadPushPreview(); await state.loadBranchRules() } }
    }

    @ViewBuilder private func content(_ p: PushPreview?) -> some View {
        if let p {
            VStack(alignment: .leading, spacing: 10) {
                if p.isBehind {
                    notice("exclamationmark.triangle.fill", Theme.bad, "\(p.target) has \(p.behind) commit\(p.behind == 1 ? "" : "s") you don't have, so GitHub would refuse this push. Pull first.")
                }
                if p.isFirstPush && p.totalCommits > 0 {
                    notice("info.circle.fill", Theme.info, "\(p.branch) has never been pushed. This publishes it as \(p.target) and links the two, so later pushes and pulls know where to go.")
                }
                if let rules = state.branchRules[p.branch], rules > 0, p.totalCommits > 0 {
                    notice("exclamationmark.triangle.fill", Theme.warn, "\(rules) rule\(rules == 1 ? " applies" : "s apply") to \(p.branch). The push may be blocked unless you can bypass them.")
                }
                if p.totalCommits == 0 {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill").font(.scaled(size: 20)).foregroundStyle(Theme.good).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Nothing to push").font(.scaled(size: 13, weight: .semibold))
                            Text(verbatim: "\(p.target) already has every commit on \(p.branch).").font(.scaled(size: 12)).foregroundStyle(Theme.dim)
                        }
                    }.padding(.vertical, 5)
                } else {
                    HStack(spacing: 12) {
                        Text(verbatim: "\(p.totalCommits) commit\(p.totalCommits == 1 ? "" : "s")").fontWeight(.semibold)
                        Text(verbatim: "\(p.files) file\(p.files == 1 ? "" : "s")").foregroundStyle(Theme.dim)
                        HStack(spacing: 6) { Text(verbatim: "+\(p.additions)").foregroundStyle(Theme.good); Text(verbatim: "−\(p.deletions)").foregroundStyle(Theme.bad) }
                        Spacer()
                    }.font(.scaled(size: 13).monospacedDigit())
                }
            }.padding(12)
            if p.totalCommits > 0 {
                Rectangle().fill(Theme.line).frame(height: 1)
                SnapScroll(spacing: 0) {
                    ForEach(p.commits, id: \.hash) { CommitStatRow(c: $0) }
                    if p.hiddenCommits > 0 { Text(verbatim: "and \(p.hiddenCommits) more older commits").font(.scaled(size: 12)).foregroundStyle(Theme.dim).padding(10) }
                }.frame(height: min(CGFloat(p.commits.count) * 49 + (p.hiddenCommits > 0 ? 52 : 12), 300))
            }
        } else if state.pushPreviewLoaded {
            VStack(spacing: 8) {
                Image(systemName: "arrow.triangle.branch").font(.scaled(size: 22)).foregroundStyle(Theme.dim).accessibilityHidden(true)
                Text("You aren't on a branch").font(.scaled(size: 13, weight: .semibold))
                Text("Check out a branch, or make one from this commit, to push it.").font(.scaled(size: 12)).foregroundStyle(Theme.dim).multilineTextAlignment(.center)
            }.frame(maxWidth: .infinity).padding(20)
        } else {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Looking at what would be sent…").foregroundStyle(Theme.dim) }.font(.scaled(size: 13)).frame(maxWidth: .infinity).padding(22)
        }
    }

    private func notice(_ icon: String, _ color: Color, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundStyle(color).accessibilityHidden(true)
            Text(text).font(.scaled(size: 12.5)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(color.opacity(0.4)))
    }

    private func footer(_ p: PushPreview?) -> some View {
        let n = p?.totalCommits ?? 0
        return HStack {
            Spacer()
            Button("Cancel", action: dismiss).buttonStyle(PrimerButtonStyle())
            Button { dismiss(); Task { await state.push(preview: p) } } label: { Text(n > 0 ? "\(p?.isFirstPush == true ? "Publish" : "Push") \(n) commit\(n == 1 ? "" : "s")" : "Push") }
                .buttonStyle(PrimerButtonStyle(primary: true)).disabled(p?.canPush != true || state.pushPreviewChecking).keyboardShortcut(.defaultAction)
        }.padding(10)
    }
}
