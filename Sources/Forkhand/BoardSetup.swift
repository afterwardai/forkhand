import SwiftUI
import ForkhandCore

/// One line above the task board: whether this repository's tasks are shared on a Vercel Board, and the way to change that.
struct BoardStrip: View {
    @Environment(AppState.self) private var state
    @State private var setup = false

    var body: some View {
        let link = state.board
        HStack(spacing: 10) {
            Image(systemName: link.config.enabled ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
                .font(.scaled(size: 12)).foregroundStyle(link.config.enabled ? (link.lastError == nil ? Theme.success : Theme.warning) : Theme.faint).accessibilityLabel(link.config.enabled ? (link.lastError == nil ? "Sharing to a board" : "Board sharing has an error") : "Not sharing to a board")
            if link.config.enabled {
                Text(verbatim: link.identity.map { "Shared on a Vercel Board. \($0), channel \(link.config.channel)." } ?? "Sharing to a Vercel Board, channel \(link.config.channel).")
                    .font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).lineLimit(1)
                if let e = link.lastError { Text(verbatim: e).font(Theme.Font.caption).foregroundStyle(Theme.warning).lineLimit(1).help(e) }
                else if link.sent > 0 { Text("\(link.sent) update\(link.sent == 1 ? "" : "s") sent").font(Theme.Font.caption).foregroundStyle(Theme.faint) }
            } else {
                Text("Tasks stay on this Mac. Share them on a Vercel Board so teammates and other agents see them.").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button(link.config.enabled ? "Board settings" : "Share on a board…") { setup = true }.buttonStyle(.plain).font(Theme.Font.caption).foregroundStyle(Theme.info)
        }
        .padding(.horizontal, 24).padding(.bottom, 10)
        .sheet(isPresented: $setup) { BoardSetupSheet() }
        .task(id: link.config) { if link.config.enabled, link.identity == nil, !Snapshot.active { await state.checkBoard() } }
    }
}

/// Turn the mirror on or off for this repository, by editing `.factory/board.yml`. It says plainly what leaves the machine.
struct BoardSetupSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State private var enabled = false
    @State private var channel = "factory"
    @State private var profile = "forkhand"
    @State private var name = ""
    @State private var scope = ""
    @State private var share = false

    private var text: String {
        var out = ["# Mirror this repository's tasks to a Vercel Board, so teammates and agents elsewhere see them.",
                   "# This sends each task's title, brief, questions and results to Vercel. Diffs and code are never sent.",
                   "enabled: \(enabled)", "channel: \(channel)", "profile: \(profile)"]
        if !name.trimmingCharacters(in: .whitespaces).isEmpty { out.append("name: \(name)") }
        if !scope.trimmingCharacters(in: .whitespaces).isEmpty { out.append("scope: \(scope)") }
        out.append("share_to_platforms: \(share)")
        return out.joined(separator: "\n") + "\n"
    }
    private var problems: [String] { BoardConfig.parse(text).problems }

    var body: some View {
        let link = state.board
        VStack(alignment: .leading, spacing: 14) {
            Text("Share tasks on a Vercel Board").font(Theme.Font.title)
            VStack(alignment: .leading, spacing: 6) {
                Text("What is sent").font(Theme.Font.bodyStrong)
                Text("Each task's title, brief, the agent's questions, your answers and a one-line result go to your team's board on Vercel, under the name below. Diffs, code and reports are not sent, and secrets are removed from the text first. Everyone on the Vercel team can read the channel unless you close it there.")
                    .font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading).background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
            Toggle("Share this repository's tasks", isOn: $enabled).toggleStyle(.switch)
            Group {
                row("Channel") { TextField("factory", text: $channel).textFieldStyle(.roundedBorder).frame(maxWidth: 240) }
                row("Write as") { TextField("forkhand", text: $profile).textFieldStyle(.roundedBorder).frame(maxWidth: 240) }
                row("Board") { TextField("The team's default board", text: $name).textFieldStyle(.roundedBorder).frame(maxWidth: 240) }
                row("Team") { TextField("Your default team", text: $scope).textFieldStyle(.roundedBorder).frame(maxWidth: 240) }
                Toggle("Also send to the Slack, GitHub or Linear threads the board syncs with", isOn: $share).font(Theme.Font.body)
            }.disabled(!enabled).opacity(enabled ? 1 : 0.5)
            ForEach(problems, id: \.self) { Text(verbatim: $0).font(Theme.Font.caption).foregroundStyle(Theme.danger) }
            if enabled {
                HStack(spacing: 8) {
                    if link.checking { ProgressView().controlSize(.small) }
                    else if let e = link.lastError { Label(e, systemImage: "exclamationmark.triangle").font(Theme.Font.caption).foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true) }
                    else if let i = link.identity { Label(i, systemImage: "checkmark.circle").font(Theme.Font.caption).foregroundStyle(Theme.success) }
                }
            }
            Text("Saved as .factory/board.yml in the repository, so turning it on is a change your team can review.").font(Theme.Font.caption).foregroundStyle(Theme.faint)
            HStack {
                Button("Check the connection") { let t = text; state.board.config = BoardConfig.parse(t).config; Task { await state.checkBoard(); state.loadBoardConfig() } }
                    .buttonStyle(PrimerButtonStyle()).disabled(!enabled || !problems.isEmpty || link.checking).help("Asks the board who you are. Nothing is posted.")
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(PrimerButtonStyle()).keyboardShortcut(.cancelAction)
                Button("Save") { state.saveBoardConfig(text); dismiss() }.buttonStyle(PrimerButtonStyle(variant: .default)).disabled(!problems.isEmpty)
            }
        }
        .padding(22).frame(width: 580).background(Theme.popover)
        .onAppear {
            let c = link.config
            enabled = c.enabled; channel = c.channel; profile = c.profile; name = c.name; scope = c.scope; share = c.shareToPlatforms
        }
    }

    private func row<V: View>(_ label: String, @ViewBuilder _ content: () -> V) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) { Text(label).font(Theme.Font.bodyStrong).frame(width: 84, alignment: .leading); content() }
    }
}

/// The same thing as one small button, for a page header: whether tasks are shared on a board, and the way to change it.
struct BoardShareButton: View {
    @Environment(AppState.self) private var state
    @State private var setup = false
    var body: some View {
        let link = state.board
        Button { setup = true } label: {
            Label(link.config.enabled ? "Shared" : "Share", systemImage: link.config.enabled ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
                .foregroundStyle(link.config.enabled ? (link.lastError == nil ? Theme.success : Theme.warning) : Theme.mutedForeground)
        }
        .buttonStyle(PrimerButtonStyle(variant: .ghost, size: .sm))
        .help(link.config.enabled ? (link.lastError ?? link.identity ?? "Tasks are shared on a Vercel Board.") : "Tasks stay on this Mac. Share them on a Vercel Board so teammates and other agents see them.")
        .sheet(isPresented: $setup) { BoardSetupSheet() }
        .task(id: link.config) { if link.config.enabled, link.identity == nil, !Snapshot.active { await state.checkBoard() } }
    }
}
