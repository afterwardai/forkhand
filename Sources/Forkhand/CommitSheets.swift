import SwiftUI
import ForkhandCore

/// The forms behind the History commit menu. Each says what it will do before it does it, and warns when it rewrites or discards work.
struct CommitSheetHost: View {
    @Environment(AppState.self) private var state
    let sheet: CommitSheet

    var body: some View {
        switch sheet {
        case .amend(let sha): AmendSheet(sha: sha)
        case .reset(let sha): ResetSheet(sha: sha)
        case .branch(let sha): NameSheet(sha: sha, isTag: false)
        case .tag(let sha): NameSheet(sha: sha, isTag: true)
        }
    }
}

private struct SheetFrame<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: title).font(.scaled(size: 15, weight: .semibold))
            content
        }.padding(16).frame(width: 520)
    }
}

private struct Warning: View {
    let text: String
    var body: some View {
        Label { Text(verbatim: text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true) }
            .font(.scaled(size: 12.5)).foregroundStyle(Theme.warn).labelStyle(.titleAndIcon)
    }
}

struct AmendSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let sha: String
    @State private var message = ""
    @State private var facts = AppState.CommitFacts()
    @State private var loaded = false

    var body: some View {
        SheetFrame(title: "Amend the last commit") {
            Text("Changes the message of the latest commit. Anything staged goes into it too.").font(.scaled(size: 12.5)).foregroundStyle(Theme.dim)
            TextEditor(text: $message).font(.scaled(size: 13)).scrollContentBackground(.hidden).padding(8).frame(height: 120)
                .background(Theme.inset, in: RoundedRectangle(cornerRadius: 7)).overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.line))
            if facts.onRemote { Warning(text: "This commit is already on a remote branch. Amending it rewrites history, so the next push has to be a force push.") }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(PrimerButtonStyle())
                Button("Amend") { Task { await state.amendCommit(message: message.trimmingCharacters(in: .whitespacesAndNewlines)); dismiss() } }
                    .buttonStyle(PrimerButtonStyle(accent: true)).disabled(!loaded || message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .task { facts = await state.commitFacts(sha); message = facts.message; loaded = true }
    }
}

struct ResetSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let sha: String
    @State private var mode: ResetMode = .mixed
    @State private var facts = AppState.CommitFacts()

    var body: some View {
        SheetFrame(title: "Reset the branch to \(String(sha.prefix(7)))") {
            Picker("", selection: $mode) { ForEach(ResetMode.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.segmented).labelsHidden()
            Text(mode.explanation).font(.scaled(size: 12.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            Text(facts.commitsUndone == 1 ? "1 commit will come off this branch." : "\(facts.commitsUndone) commits will come off this branch.")
                .font(.scaled(size: 12.5, weight: .medium))
            if facts.onRemote { Warning(text: "Some of them are on a remote branch. Pushing afterwards needs a force push.") }
            if mode == .hard && facts.dirty { Warning(text: "You have uncommitted changes. A hard reset deletes them and they can't be brought back.") }
            if mode == .hard { Warning(text: "The undone commits stay reachable through the reflog for a while, but their changes are gone from your files.") }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(PrimerButtonStyle())
                Button { Task { await state.resetBranch(to: sha, mode: mode); dismiss() } } label: { Text("Reset (\(mode.title.lowercased()))") }
                    .buttonStyle(PrimerButtonStyle(accent: mode != .hard, danger: mode == .hard))
            }
        }
        .task { facts = await state.commitFacts(sha) }
    }
}

struct NameSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let sha: String
    let isTag: Bool
    @State private var name = ""
    @State private var note = ""
    @State private var checkout = true
    @State private var valid = false
    @State private var checking = false

    var body: some View {
        SheetFrame(title: (isTag ? "Create a tag at " : "Create a branch at ") + String(sha.prefix(7))) {
            TextField(isTag ? "Tag name, for example v1.2.0" : "Branch name", text: $name).textFieldStyle(.roundedBorder)
            if !name.isEmpty && !valid && !checking { Text("That isn't a valid name.").font(.scaled(size: 12)).foregroundStyle(Theme.bad) }
            if isTag {
                TextField("Message (optional: makes an annotated tag)", text: $note).textFieldStyle(.roundedBorder)
            } else {
                Toggle("Check out the new branch", isOn: $checkout).toggleStyle(.switch).controlSize(.small).font(.scaled(size: 12.5))
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(PrimerButtonStyle())
                Button(isTag ? "Create tag" : "Create branch") {
                    Task {
                        if isTag { await state.createTag(name, at: sha, message: note) } else { await state.createBranch(name, at: sha, checkout: checkout) }
                        dismiss()
                    }
                }.buttonStyle(PrimerButtonStyle(accent: true)).disabled(!valid)
            }
        }
        .task(id: name) {
            checking = true
            valid = isTag ? await state.isValidTagName(name) : await state.isValidBranchName(name)
            checking = false
        }
    }
}
