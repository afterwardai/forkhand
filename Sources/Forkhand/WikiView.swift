import SwiftUI
import AppKit
import ForkhandCore

/// A wiki written from the code, shown as the interactive web page it is. Agents read the same pages as context for plans and implementation.
struct WikiView: View {
    @Environment(AppState.self) private var state
    @State private var copied = false

    var body: some View {
        let pages = state.wikiPages
        let run = state.jobRuns.first { $0.kind == .wiki && $0.status == .done }
        let building = state.jobRuns.first { $0.kind == .wiki && ($0.status == .running || $0.status == .queued) }
        VStack(spacing: 0) {
            header(pages: pages, run: run, building: building)
            Rectangle().fill(Theme.line).frame(height: 1)
            if pages.isEmpty { empty(building: building) }
            else { WebPreview(html: WikiSite.html(repo: state.repoDisplayName, pages: pages, model: run?.model, date: run?.finishedAt ?? .now, theme: state.theme))
                    // The page is rebuilt when the vault's notes change, such as after an edit in Obsidian.
                    .id(pages.reduce(pages.count) { $0 &+ $1.title.count &+ ($1.markdown?.count ?? 0) }) }
        }
        .task(id: state.repo?.url.path ?? "") { await state.loadWikiVault() }
    }

    private func header(pages: [WikiPage], run: JobRun?, building: JobRun?) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { title; Spacer(minLength: 8); status(run, building); actions(pages, building) }
            VStack(alignment: .leading, spacing: 8) { HStack { title; Spacer(); status(run, building) }; actions(pages, building) }
        }.padding(.horizontal, 24).padding(.vertical, 8).frame(minHeight: 50)
    }

    private var title: some View {
        HStack(spacing: 10) {
            Text("Wiki").font(.scaled(size: 20, weight: .semibold))
            Pill(text: state.repoDisplayName, color: Theme.faint)
        }
    }

    @ViewBuilder private func status(_ run: JobRun?, _ building: JobRun?) -> some View {
        if let run, let f = run.finishedAt { Text("Refreshed \(f.formatted(.relative(presentation: .named)))").font(.scaled(size: 12)).foregroundStyle(Theme.faint).lineLimit(1).fixedSize() }
        if building != nil { ProgressView().controlSize(.small) }
    }

    private func actions(_ pages: [WikiPage], _ building: JobRun?) -> some View {
        HStack(spacing: 8) {
            if !pages.isEmpty {
                Button { copy(pages) } label: { Label(copied ? "Copied" : "Copy as markdown", systemImage: copied ? "checkmark" : "doc.on.doc") }.buttonStyle(PrimerButtonStyle())
                Button { openInBrowser(pages) } label: { Label("Open in browser", systemImage: "safari") }.buttonStyle(PrimerButtonStyle())
                Button { save(pages) } label: { Label("Save HTML…", systemImage: "square.and.arrow.down") }.buttonStyle(PrimerButtonStyle())
                Menu {
                    Button("Open in Obsidian") { state.openWikiInObsidian() }
                    Button("Show the vault in Finder") { state.revealWikiVault() }
                    Button("Read the vault again") { Task { await state.loadWikiVault() } }
                    Divider()
                    Button((state.wikiVaultInRepo ? "" : "✓ ") + "Keep the vault on this Mac") { state.setWikiVault(inRepo: false) }
                    Button((state.wikiVaultInRepo ? "✓ " : "") + "Keep the vault in the repository (docs/wiki)") { state.setWikiVault(inRepo: true) }
                } label: { Label("Vault", systemImage: "folder") }
                .menuStyle(.borderedButton).fixedSize()
                .help("The wiki is a folder of Markdown notes that Obsidian opens. Notes you edit or add there show up here.")
            }
            Button(pages.isEmpty ? "Write the wiki" : "Refresh") { state.runJob(.wiki, pr: nil) }
                .buttonStyle(PrimerButtonStyle(accent: pages.isEmpty)).disabled(building != nil || !state.scanProvider.ready)
        }
    }

    private func empty(building: JobRun?) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "books.vertical").font(.scaled(size: 28)).foregroundStyle(Theme.faint).accessibilityHidden(true)
            Text(building != nil ? "An agent is reading the repository…" : "No wiki yet").font(.scaled(size: 14, weight: .medium))
            Text("It writes an overview, the architecture as a diagram you can click through, getting started, a glossary and a page for each package, as one web page with search. Plan and Implement runs read these pages first.")
                .font(.scaled(size: 12.5)).foregroundStyle(Theme.dim).multilineTextAlignment(.center).frame(maxWidth: 460)
            if !state.scanProvider.ready { Text("Add an API key in Settings first.").font(.scaled(size: 12.5)).foregroundStyle(Theme.warn) }
            if let b = building { Button("Watch it work") { state.selectedJobID = b.id; state.section = .jobs }.buttonStyle(PrimerButtonStyle()) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func html(_ pages: [WikiPage]) -> String {
        let run = state.jobRuns.first { $0.kind == .wiki && $0.status == .done }
        return WikiSite.html(repo: state.repoDisplayName, pages: pages, model: run?.model, date: run?.finishedAt ?? .now)
    }

    private func copy(_ pages: [WikiPage]) {
        let md = pages.map { "# \($0.title)\n\n\($0.body)" }.joined(separator: "\n\n---\n\n")
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(md, forType: .string); copied = true
        Task { try? await Task.sleep(for: .seconds(2)); copied = false }
    }

    private func openInBrowser(_ pages: [WikiPage]) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("forkhand-wiki-\(WikiSite.slug(state.repoDisplayName)).html")
        try? html(pages).write(to: url, atomically: true, encoding: .utf8)
        NSWorkspace.shared.open(url)
    }

    private func save(_ pages: [WikiPage]) {
        let panel = NSSavePanel(); panel.allowedContentTypes = [.html]; panel.nameFieldStringValue = "\(WikiSite.slug(state.repoDisplayName))-wiki.html"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? html(pages).write(to: url, atomically: true, encoding: .utf8)
    }
}
