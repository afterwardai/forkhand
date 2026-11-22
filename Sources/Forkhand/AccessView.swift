import SwiftUI
import ForkhandCore

/// What each agent may do, side by side: whether it may edit, where, which extra commands it may run, and whether the checks are off. The settings
/// themselves are on each agent's page and in Settings; this is where they are compared.
struct AccessView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        PageScroll {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Access").font(Theme.Font.title)
                    Text("What each agent may do without asking. A run gets the app's rules, then its agent's, then whatever you approved for that run. Anything else is refused and waits in Decide.")
                        .font(Theme.Font.body).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 680, alignment: .leading)
                }
                appWide
                VStack(spacing: 0) {
                    header
                    ForEach(state.teamAgents) { row($0) }
                }
                .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card)).clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Theme.line))
            }.padding(24).frame(maxWidth: 1000, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var appWide: some View {
        let g = state.globalPermissions
        return HStack(spacing: 12) {
            Image(systemName: g.yolo ? "bolt.fill" : "checkmark.shield").foregroundStyle(g.yolo ? Theme.danger : Theme.success).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(g.yolo ? "Every agent skips permission checks (YOLO)" : "Permission checks are on for every agent").font(Theme.Font.bodyStrong)
                Text("\(g.allow.count) command\(g.allow.count == 1 ? "" : "s") allowed for everyone, besides the read-only git commands every job has.").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground)
            }
            Spacer()
            Button("Change in Settings") { state.section = .settings }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm))
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(g.yolo ? Theme.danger.opacity(0.08) : Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(g.yolo ? Theme.danger.opacity(0.4) : Theme.line))
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("Agent").frame(width: 170, alignment: .leading)
            Text("May edit").frame(width: 190, alignment: .leading)
            Text("Extra commands").frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: 50)
        }
        .font(Theme.Font.caption.weight(.semibold)).foregroundStyle(Theme.dim).padding(.horizontal, 14).frame(height: 30).background(Theme.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private func row(_ a: FactoryAgent) -> some View {
        let p = a.permissions ?? .none
        let paths = p.editPaths ?? []
        return HStack(alignment: .top, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: a.icon).font(.scaled(size: 12)).foregroundStyle(Theme.agent).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: a.name).font(Theme.Font.bodyStrong).lineLimit(1)
                    if a.isPaused { Text("Paused").font(Theme.Font.caption).foregroundStyle(Theme.faint) }
                }
            }.frame(width: 170, alignment: .leading)
            Group {
                if !a.canEdit { Text("Nothing: it reads and reports").foregroundStyle(Theme.faint) }
                else if paths.isEmpty { Text("Any file in its worktree") }
                else { FlowLayout(spacing: 4) { ForEach(paths, id: \.self) { chip($0) } } }
            }.font(Theme.Font.caption).frame(width: 190, alignment: .leading)
            Group {
                if p.yolo { Chip(text: "YOLO: checks off", tone: .bad, icon: "bolt.fill") }
                else if p.allow.isEmpty { Text("None of its own").foregroundStyle(Theme.faint).font(Theme.Font.caption) }
                else { FlowLayout(spacing: 4) { ForEach(p.allow.prefix(4), id: \.self) { chip($0) }; if p.allow.count > 4 { Text("+\(p.allow.count - 4)").font(Theme.Font.caption).foregroundStyle(Theme.faint) } } }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Button("Edit") { state.teamDraft = AgentDraft(from: a, new: false); state.agentsTab = "team"; state.section = .agents }
                .buttonStyle(PrimerButtonStyle(variant: .ghost, size: .sm)).frame(width: 50)
        }
        .padding(.horizontal, 14).padding(.vertical, 9).overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
    }

    private func chip(_ text: String) -> some View {
        Text(verbatim: text).font(Theme.Font.mono).lineLimit(1).padding(.horizontal, 6).frame(height: 20)
            .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.chip)).overlay(RoundedRectangle(cornerRadius: Theme.Radius.chip).strokeBorder(Theme.line))
    }
}
