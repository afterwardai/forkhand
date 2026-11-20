import SwiftUI
import BetterGitCore

/// A wiki written from the code. Agents read it as context for plans and implementation.
struct WikiView: View {
    @Environment(AppState.self) private var state
    @State private var selected: String?

    var body: some View {
        let pages = state.wikiPages
        let run = state.jobRuns.first { $0.kind == .wiki && $0.status == .done }
        let building = state.jobRuns.first { $0.kind == .wiki && ($0.status == .running || $0.status == .queued) }
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Wiki").font(.system(size: 20, weight: .semibold))
                Pill(text: state.repoDisplayName, color: Theme.faint)
                Text("Written from the code. Agents read it as context.").font(.system(size: 13)).foregroundStyle(Theme.dim)
                Spacer()
                if let run, let f = run.finishedAt { Text("Refreshed \(f.formatted(.relative(presentation: .named)))").font(.system(size: 12)).foregroundStyle(Theme.faint) }
                if building != nil { ProgressView().controlSize(.small) }
                Button(pages.isEmpty ? "Write the wiki" : "Refresh") { state.runJob(.wiki, pr: nil) }
                    .buttonStyle(PrimerButtonStyle(accent: pages.isEmpty)).disabled(building != nil || !state.scanProvider.ready)
            }.padding(.horizontal, 24).frame(height: 56)
            Rectangle().fill(Theme.line).frame(height: 1)
            if pages.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "books.vertical").font(.system(size: 28)).foregroundStyle(Theme.faint)
                    Text(building != nil ? "An agent is reading the repository…" : "No wiki yet").font(.system(size: 14, weight: .medium))
                    Text("It writes Architecture, Getting started, a Glossary and a page for each package. Plan and Implement runs then read these pages first.")
                        .font(.system(size: 12.5)).foregroundStyle(Theme.dim).multilineTextAlignment(.center).frame(maxWidth: 420)
                    if !state.scanProvider.ready { Text("Add an API key in Settings first.").font(.system(size: 12.5)).foregroundStyle(Theme.warn) }
                    if let b = building { Button("Watch it work") { state.selectedJobID = b.id; state.section = .jobs }.buttonStyle(PrimerButtonStyle()) }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let current = pages.first { $0.id == selected } ?? pages[0]
                HStack(spacing: 0) {
                    tree(pages, current: current).frame(width: 240)
                    Rectangle().fill(Theme.line).frame(width: 1)
                    PageScroll { MarkdownView(text: "# \(current.title)\n\n\(current.body)").padding(32).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading) }
                }
            }
        }
    }

    private func tree(_ pages: [WikiPage], current: WikiPage) -> some View {
        let groups = pages.reduce(into: [(String, [WikiPage])]()) { acc, p in
            if let i = acc.firstIndex(where: { $0.0 == p.group }) { acc[i].1.append(p) } else { acc.append((p.group, [p])) }
        }
        return SnapScroll(spacing: 1) {
            ForEach(groups, id: \.0) { g, ps in
                if !g.isEmpty { Text(g).font(.system(size: 11.5)).foregroundStyle(Theme.faint).padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 4).frame(maxWidth: .infinity, alignment: .leading) }
                ForEach(ps) { p in
                    Button { selected = p.id } label: {
                        Text(p.title).font(.system(size: 13, weight: p.id == current.id ? .semibold : .regular)).foregroundStyle(p.id == current.id ? Theme.text : Theme.dim)
                            .padding(.horizontal, 10).frame(height: 28).frame(maxWidth: .infinity, alignment: .leading).actionRow(selected: p.id == current.id).contentShape(Rectangle())
                    }.buttonStyle(.plain).padding(.horizontal, 8).padding(.leading, g.isEmpty ? 0 : 8)
                }
            }
        }.background(Theme.panel)
    }
}
