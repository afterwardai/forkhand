import SwiftUI
import AppKit
import BetterGitCore

// The wiki's vault on disk: where it is, reading it, writing it, and opening it in Obsidian.

extension AppState {
    /// On this Mac the vault sits in Application Support, one folder per repository. In the repository it is `docs/wiki`.
    var wikiVaultURL: URL? {
        guard let root = worktrees.first?.path ?? repo?.url.path else { return nil }
        if wikiVaultInRepo { return URL(fileURLWithPath: root).appendingPathComponent("docs/wiki", isDirectory: true) }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("BetterGit/wiki", isDirectory: true)
        return base.appendingPathComponent(SessionIndexer.encode(root), isDirectory: true)
    }

    /// Reads the vault. If there is none yet and the last wiki run wrote Markdown pages, the vault is made from them, so a wiki written
    /// before vaults existed doesn't have to be rebuilt.
    func loadWikiVault() async {
        guard !Snapshot.active, let dir = wikiVaultURL else { return }
        let files = await Task.detached(priority: .utility) { WikiVault.read(dir) }.value
        let pages = WikiVault.pages(from: files)
        if pages.isEmpty {
            let last = lastWikiRunPages
            if !last.isEmpty, last.contains(where: { $0.markdown != nil }) { await writeWikiVault(last, model: jobRuns.first { $0.kind == .wiki && $0.status == .done }?.model) }
            else { vaultPages = [] }
            return
        }
        vaultPages = pages
    }

    func writeWikiVault(_ pages: [WikiPage], model: String?) async {
        guard !Snapshot.active, let dir = wikiVaultURL, !pages.isEmpty else { return }
        let files = WikiVault.files(pages: pages, repo: repoDisplayName, model: model)
        do {
            try await Task.detached(priority: .utility) { try WikiVault.write(files, to: dir) }.value
            vaultPages = WikiVault.pages(from: await Task.detached(priority: .utility) { WikiVault.read(dir) }.value)
        } catch {
            toast(.error, "Couldn't write the wiki's vault", error.localizedDescription)
        }
    }

    /// Moves the vault between this Mac and the repository by writing it in the new place. The old copy is left where it was.
    func setWikiVault(inRepo: Bool) {
        guard inRepo != wikiVaultInRepo else { return }
        let pages = wikiPages
        wikiVaultInRepo = inRepo
        Task {
            await writeWikiVault(pages, model: jobRuns.first { $0.kind == .wiki && $0.status == .done }?.model)
            toast(.success, inRepo ? "The vault is in docs/wiki" : "The vault is on this Mac", inRepo ? "It will show up as changes to commit." : "The copy in docs/wiki was left in place; delete it if you don't want it.")
        }
    }

    func revealWikiVault() {
        guard let dir = wikiVaultURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([dir.appendingPathComponent(WikiVault.indexName)])
    }

    /// Opens the vault's front page in Obsidian. Obsidian only opens folders it already knows as vaults, so the first time the folder is
    /// shown in Finder to be added there with "Open folder as vault".
    func openWikiInObsidian() {
        guard let dir = wikiVaultURL else { return }
        let index = dir.appendingPathComponent(WikiVault.indexName).path
        var c = URLComponents(); c.scheme = "obsidian"; c.host = "open"; c.queryItems = [URLQueryItem(name: "path", value: index)]
        if let url = c.url, NSWorkspace.shared.urlForApplication(toOpen: url) != nil {
            NSWorkspace.shared.open(url)
            toast(.info, "Opening in Obsidian", "If Obsidian says the vault isn't found, choose Open folder as vault and pick the folder shown in Finder.")
        } else {
            toast(.warning, "Obsidian isn't installed", "The vault is a folder of Markdown notes; it is shown in Finder.")
        }
        revealWikiVault()
    }
}
