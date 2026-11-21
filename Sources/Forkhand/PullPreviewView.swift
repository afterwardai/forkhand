import SwiftUI
import ForkhandCore

/// The Pull button: opens a preview of the incoming commits instead of pulling blind, and shows
/// progress the moment a pull starts.
struct PullPreviewButton: View {
    @Environment(AppState.self) private var state
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 4) {
                Group {
                    if state.pulling { ProgressView().controlSize(.small) }
                    else { Image(systemName: "arrow.down").font(.scaled(size: 14, weight: .medium)).accessibilityHidden(true) }
                }.frame(width: 16, height: 16)
                if state.behind > 0 && !state.pulling { Counter(n: state.behind) }
            }
            .padding(.horizontal, 12).frame(minWidth: 40, maxHeight: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(ChromeButtonStyle(active: open))
        .disabled(state.repo == nil || state.pulling)
        .help(state.pulling ? "Pulling…" : (state.behind > 0 ? "Preview and pull \(state.behind) commit\(state.behind == 1 ? "" : "s")" : "Check for new commits")).accessibilityLabel(state.pulling ? "Pulling…" : "Preview and pull").accessibilityValue(state.behind > 0 && !state.pulling ? "\(state.behind) behind" : "")
        .overlay(alignment: .leading) { Rectangle().fill(Theme.line).frame(width: 1) }
        .popover(isPresented: $open, arrowEdge: .bottom) { PullPreviewView { open = false } }
    }
}

struct PullPreviewView: View {
    @Environment(AppState.self) private var state
    let dismiss: () -> Void

    var body: some View {
        let p = state.pullPreview
        VStack(alignment: .leading, spacing: 0) {
            header(p)
            Rectangle().fill(Theme.line).frame(height: 1)
            content(p)
            Rectangle().fill(Theme.line).frame(height: 1)
            footer(p)
        }
        .frame(width: 440)
        .background(Theme.panel)
        .task { if !Snapshot.active { await state.loadPullPreview() } }
    }

    // MARK: header

    private func header(_ p: PullPreview?) -> some View {
        HStack(spacing: 8) {
            Text("Pull from").font(.scaled(size: 13, weight: .semibold))
            if let p { BranchRef(name: p.upstream) }
            Spacer(minLength: 8)
            if state.pullPreviewChecking {
                ProgressView().controlSize(.small)
                Text("Checking…").font(.scaled(size: 12)).foregroundStyle(Theme.dim)
            }
        }
        .padding(.horizontal, 14).frame(height: 40)
    }

    // MARK: content

    @ViewBuilder private func content(_ p: PullPreview?) -> some View {
        if let p {
            VStack(alignment: .leading, spacing: 10) {
                if let e = state.pullPreviewError {
                    notice("exclamationmark.triangle.fill", Theme.warn,
                           "Couldn't check \(p.upstream) just now, so this list may be out of date. \(e)")
                }
                if !p.canFastForward {
                    notice("exclamationmark.triangle.fill", Theme.bad,
                           "Your branch has \(p.ahead) commit\(p.ahead == 1 ? "" : "s") that \(p.upstream) doesn't have. Pull can only fast-forward, so combine them in a terminal with `git pull --rebase`.")
                }
                if !p.conflictingFiles.isEmpty {
                    notice("exclamationmark.triangle.fill", Theme.warn,
                           "You have uncommitted changes to \(p.conflictingFiles.count == 1 ? "a file" : "\(p.conflictingFiles.count) files") this pull also changes: \(p.conflictingFiles.prefix(3).joined(separator: ", "))\(p.conflictingFiles.count > 3 ? " and \(p.conflictingFiles.count - 3) more" : ""). Commit or stash them first.")
                }
                if p.totalCommits == 0 {
                    upToDate(p)
                } else {
                    summary(p)
                }
            }
            .padding(12)
            if p.totalCommits > 0 { commitList(p) }
        } else if state.pullPreviewLoaded && !state.pullPreviewChecking {
            VStack(spacing: 8) {
                Image(systemName: "link.badge.plus").font(.scaled(size: 22)).foregroundStyle(Theme.dim).accessibilityHidden(true)
                Text("This branch isn't linked to a remote branch").font(.scaled(size: 13, weight: .semibold))
                Text("Push it first to publish it. After that you can pull its new commits here.")
                    .font(.scaled(size: 12)).foregroundStyle(Theme.dim).multilineTextAlignment(.center)
            }.frame(maxWidth: .infinity).padding(20)
        } else {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Looking for new commits…").foregroundStyle(Theme.dim) }
                .font(.scaled(size: 13)).frame(maxWidth: .infinity).padding(22)
        }
    }

    private func upToDate(_ p: PullPreview) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill").font(.scaled(size: 20)).foregroundStyle(Theme.good).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("You're up to date").font(.scaled(size: 13, weight: .semibold))
                Text(verbatim: "Nothing new on \(p.upstream).").font(.scaled(size: 12)).foregroundStyle(Theme.dim)
            }
        }.padding(.vertical, 5)
    }

    private func summary(_ p: PullPreview) -> some View {
        HStack(spacing: 12) {
            Text(verbatim: "\(p.totalCommits) commit\(p.totalCommits == 1 ? "" : "s")").fontWeight(.semibold)
            Text(verbatim: "\(p.files) file\(p.files == 1 ? "" : "s")").foregroundStyle(Theme.dim)
            HStack(spacing: 6) {
                Text(verbatim: "+\(p.additions)").foregroundStyle(Theme.good)
                Text(verbatim: "−\(p.deletions)").foregroundStyle(Theme.bad)
            }
            Spacer()
        }.font(.scaled(size: 13).monospacedDigit())
    }

    private func commitList(_ p: PullPreview) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(Theme.line).frame(height: 1)
            SnapScroll(spacing: 0) {
                ForEach(p.commits, id: \.hash) { c in row(c) }
                if p.hiddenCommits > 0 {
                    Text(verbatim: "and \(p.hiddenCommits) more older commits")
                        .font(.scaled(size: 12)).foregroundStyle(Theme.dim).padding(10)
                }
            }
            .frame(height: min(CGFloat(p.commits.count) * 49 + (p.hiddenCommits > 0 ? 52 : 12), 300))
        }
    }

    private func row(_ c: CommitStat) -> some View {
        HStack(spacing: 10) {
            Avatar(login: c.name, email: c.email, size: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: c.subject.isEmpty ? "(no message)" : c.subject)
                    .font(.scaled(size: 13, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
                HStack(spacing: 8) {
                    Text(verbatim: c.name).lineLimit(1)
                    if c.attribution.isAgentInvolved {
                        Image(systemName: "sparkle").font(.scaled(size: 9, weight: .bold)).foregroundStyle(Theme.done)
                            .help(c.attribution.model ?? c.attribution.agent?.rawValue ?? "Agent-assisted").accessibilityLabel(c.attribution.model ?? c.attribution.agent?.rawValue ?? "Agent-assisted")
                    }
                    Text(verbatim: Fmt.ago(c.date))
                    Text(verbatim: String(c.hash.prefix(7))).font(.scaled(size: 11, design: .monospaced)).foregroundStyle(Theme.faint)
                }.font(.scaled(size: 11.5)).foregroundStyle(Theme.dim)
            }
            Spacer(minLength: 6)
            if c.files > 0 {
                HStack(spacing: 5) {
                    Text(verbatim: "+\(c.additions)").foregroundStyle(Theme.good)
                    Text(verbatim: "−\(c.deletions)").foregroundStyle(Theme.bad)
                }.font(.scaled(size: 11.5).monospacedDigit())
            }
        }
        .padding(.horizontal, 14).frame(height: 49)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
    }

    private func notice(_ icon: String, _ color: Color, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundStyle(color).accessibilityHidden(true)
            Text(text).font(.scaled(size: 12.5)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(color.opacity(0.4)))
    }

    // MARK: footer

    private func footer(_ p: PullPreview?) -> some View {
        let n = p?.totalCommits ?? 0
        let canPull = n > 0 && p?.isBlocked == false && !state.pullPreviewChecking
        return HStack {
            Spacer()
            Button("Cancel", action: dismiss).buttonStyle(PrimerButtonStyle())
            Button { dismiss(); Task { await state.pull() } } label: {
                Text(n > 0 ? "Pull \(n) commit\(n == 1 ? "" : "s")" : "Pull")
            }
            .buttonStyle(PrimerButtonStyle(primary: true)).disabled(!canPull).keyboardShortcut(.defaultAction)
        }
        .padding(10)
    }
}
