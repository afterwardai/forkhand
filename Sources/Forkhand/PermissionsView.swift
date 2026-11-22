import SwiftUI
import ForkhandCore

/// The permissions form, for the whole app (Settings) or for one agent (its edit page): a YOLO switch and a list of commands and tools the
/// agent may use without asking. A background agent has nobody to ask, so anything it needs and does not have here is refused.
struct PermissionsEditor: View {
    enum Scope: Equatable { case app, agent(String) }
    @Binding var permissions: AgentPermissions
    var scope: Scope = .app
    /// The app-wide YOLO switch is on, so an agent's own switch changes nothing until it is turned off.
    var appYolo = false
    @State private var draft = ""
    @State private var confirmYolo = false
    @State private var pathDraft = ""

    private var who: String { if case .agent(let n) = scope { n } else { "every agent" } }
    private var parsed: [String] { AgentPermissions.rules(from: draft) }
    private var draftIsText: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            yolo
            Rectangle().fill(Theme.lineMuted).frame(height: 1)
            allowed
            if case .agent = scope {
                Rectangle().fill(Theme.lineMuted).frame(height: 1)
                editPaths
            }
        }
        .alert("Turn on YOLO mode for \(who)?", isPresented: $confirmYolo) {
            Button("Turn on YOLO", role: .destructive) { permissions.yolo = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(scope == .app ? "Every agent" : "This agent") will run any command and edit any file without asking, in your repository or its worktree. Nothing is pushed for you, but a command can still reach outside the repository, such as the network or your home folder. Use it only for work you trust.")
        }
    }

    // MARK: YOLO

    private var yolo: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Image(systemName: "bolt.fill").font(.scaled(size: 11)).foregroundStyle(permissions.yolo ? Theme.danger : Theme.faint).accessibilityHidden(true)
                        Text("YOLO mode").font(.scaled(size: 13, weight: .semibold))
                        if permissions.yolo { Text("on").font(.scaled(size: 11, weight: .medium)).foregroundStyle(Theme.danger) }
                    }
                    Text(scope == .app
                         ? "Skips every permission check for all agents. They run any command and edit any file without asking."
                         : "Skips every permission check for this agent only. It runs any command and edits any file without asking.")
                        .font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Toggle("YOLO mode", isOn: Binding(get: { permissions.yolo }, set: { on in if on { confirmYolo = true } else { permissions.yolo = false } }))
                    .labelsHidden().toggleStyle(.switch).tint(Theme.danger)
            }
            if appYolo, scope != .app {
                Text("YOLO is on for the whole app, so this agent skips checks whatever this says.").font(Theme.Font.caption).foregroundStyle(Theme.warning)
            }
        }
        .padding(12)
        .background(permissions.yolo ? Theme.danger.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(permissions.yolo ? Theme.danger.opacity(0.4) : Theme.line))
    }

    // MARK: allowed rules

    private var allowed: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Always allowed").font(.scaled(size: 13, weight: .semibold))
                Text(verbatim: String(permissions.allow.count)).font(.scaled(size: 11.5).monospacedDigit()).foregroundStyle(Theme.faint)
            }
            Text(scope == .app ? "Commands and tools any agent may use without asking, on top of the read-only git commands every job already has."
                               : "Commands and tools only this agent may use without asking, on top of the app's list and the read-only git commands every job has.")
                .font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)

            if permissions.allow.isEmpty {
                Text("Nothing extra yet.").font(Theme.Font.caption).foregroundStyle(Theme.faint)
            } else {
                VStack(spacing: 0) {
                    ForEach(permissions.allow, id: \.self) { rule in ruleRow(rule) }
                }
                .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.line))
            }

            HStack(spacing: 8) {
                TextField("git fetch   or   Bash(npm run test:*)", text: $draft).textFieldStyle(.plain).font(Theme.Font.mono)
                    .padding(.horizontal, 10).frame(height: Theme.Control.md)
                    .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(Theme.borderStrong))
                    .onSubmit { add() }
                Button("Add") { add() }.buttonStyle(PrimerButtonStyle(variant: .outline)).disabled(parsed.isEmpty)
            }
            if draftIsText, parsed.isEmpty {
                Text("That is not one command. Put each command on its own line, without && or |.").font(Theme.Font.caption).foregroundStyle(Theme.danger)
            }

            let open = AgentPermissions.suggestions.filter { !permissions.allow.contains($0.rule) }
            if !open.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Commonly needed").font(Theme.Font.caption).foregroundStyle(Theme.faint)
                    FlowLayout(spacing: 6) {
                        ForEach(open, id: \.rule) { s in
                            Button { permissions.allow.append(s.rule) } label: {
                                HStack(spacing: 4) { Image(systemName: "plus").font(.scaled(size: 9, weight: .semibold)).accessibilityHidden(true); Text(verbatim: s.title).font(Theme.Font.mono) }
                            }
                            .buttonStyle(PrimerButtonStyle(variant: .outline, size: .xs)).help("Allow \(s.rule)").accessibilityLabel("Allow \(s.title)")
                        }
                    }
                }
            }
            Text("Rules are Claude Code's: Bash(git fetch:*) allows git fetch with any arguments. Pushing is never offered here; add it yourself if you want it.")
                .font(Theme.Font.caption).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: where it may write

    private var paths: [String] { permissions.editPaths ?? [] }
    private var pathClean: String? { AgentPermissions.cleanPath(pathDraft) }

    private var editPaths: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Where it may write").font(.scaled(size: 13, weight: .semibold))
            Text(paths.isEmpty ? "Any file in its worktree. Add a path to limit it: anything else is refused, not just discouraged."
                               : "Only these. An edit anywhere else is refused, and shows up in Decide so you can allow it.")
                .font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
            if !paths.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(paths, id: \.self) { p in
                        HStack(spacing: 6) {
                            Text(verbatim: p).font(Theme.Font.mono)
                            Button { permissions.editPaths = paths.filter { $0 != p } } label: { Image(systemName: "xmark").font(.scaled(size: 9, weight: .semibold)).accessibilityLabel("Remove \(p)") }
                                .buttonStyle(.plain).foregroundStyle(Theme.faint)
                        }
                        .padding(.horizontal, 8).frame(height: 24).background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.chip))
                        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.chip).strokeBorder(Theme.line))
                    }
                }
            }
            HStack(spacing: 8) {
                TextField("docs/**   or   rs/api-gateway/src/*.rs", text: $pathDraft).textFieldStyle(.plain).font(Theme.Font.mono)
                    .padding(.horizontal, 10).frame(height: Theme.Control.md)
                    .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(Theme.borderStrong))
                    .onSubmit { addPath() }
                Button("Add") { addPath() }.buttonStyle(PrimerButtonStyle(variant: .outline)).disabled(pathClean == nil)
            }
            if !pathDraft.trimmingCharacters(in: .whitespaces).isEmpty, pathClean == nil {
                Text("Use a path inside the repository, such as docs/**. No leading slash, no “..”.").font(Theme.Font.caption).foregroundStyle(Theme.danger)
            }
        }
    }

    private func addPath() {
        guard let p = pathClean else { return }
        if !paths.contains(p) { permissions.editPaths = paths + [p] }
        pathDraft = ""
    }

    private func ruleRow(_ rule: String) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: rule).font(Theme.Font.mono).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            if let why = AgentPermissions.caution(for: rule) {
                Text(why).font(.scaled(size: 11, weight: .medium)).foregroundStyle(Theme.warning)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Theme.warning.opacity(0.13), in: RoundedRectangle(cornerRadius: Theme.Radius.chip))
            }
            Spacer(minLength: 8)
            Button { permissions.allow.removeAll { $0 == rule } } label: { Image(systemName: "xmark").font(.scaled(size: 10, weight: .semibold)).frame(width: 22, height: 22).contentShape(Rectangle()) }
                .buttonStyle(.plain).foregroundStyle(Theme.faint).help("Stop allowing this").accessibilityLabel("Remove \(rule)")
        }
        .padding(.horizontal, 10).frame(height: 30)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
    }

    private func add() {
        for r in parsed where !permissions.allow.contains(r) { permissions.allow.append(r) }
        if !parsed.isEmpty { draft = "" }
    }
}

/// A warning in the top bar while YOLO is on for the whole app, so it is never on without being seen. Opens Settings.
struct YoloChip: View {
    @Environment(AppState.self) private var state
    var body: some View {
        Button { state.section = .settings } label: {
            HStack(spacing: 5) {
                Image(systemName: "bolt.fill").font(.scaled(size: 10)).accessibilityHidden(true)
                Text("YOLO").font(.scaled(size: 11.5, weight: .semibold))
            }
            .foregroundStyle(Theme.danger).padding(.horizontal, 8).frame(height: Theme.Control.xs)
            .background(Theme.danger.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.Radius.chip))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.chip).strokeBorder(Theme.danger.opacity(0.4)))
        }
        .buttonStyle(.plain).padding(.horizontal, 6)
        .help("Every agent skips permission checks. Open Settings to turn it off.").accessibilityLabel("YOLO mode is on for every agent")
    }
}
