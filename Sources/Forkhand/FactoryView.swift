import SwiftUI
import ForkhandCore

/// The factory's rules as files in the repository: tasks, gates, triggers and budgets. Changing them is a reviewed change.
struct FactoryView: View {
    @Environment(AppState.self) private var state
    @State private var path = "tasks/review-pr.yml"
    @State private var text = ""
    @State private var loadedPath = ""

    private var saved: String { state.factoryFiles[path] ?? "" }
    private var dirty: Bool { text != saved }
    private var problems: [String] {
        if path.hasPrefix("tasks/") { return FactoryConfig.validateTask(text) }
        if path == "budgets.yml" { return FactoryConfig.parseBudgets(text).1 }
        if path == "gates.yml" { return FactoryConfig.parseGates(text).problems }
        return []
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Factory").font(.scaled(size: 20, weight: .semibold))
                Text("Tasks, gates and triggers live in the repository, so changing them is a reviewed change").font(.scaled(size: 13)).foregroundStyle(Theme.dim)
                Spacer()
                Pill(text: problems.isEmpty ? "Valid" : "\(problems.count) problem\(problems.count == 1 ? "" : "s")", color: problems.isEmpty ? Theme.good : Theme.warn)
                Button("Save") { state.saveFactoryFile(path, text) }.buttonStyle(PrimerButtonStyle(accent: true)).disabled(!dirty || !problems.isEmpty)
            }.padding(.horizontal, 24).frame(height: 56)
            Rectangle().fill(Theme.line).frame(height: 1)
            if state.factoryFiles.isEmpty && state.repo != nil {
                VStack(spacing: 10) {
                    Image(systemName: "curlybraces").font(.scaled(size: 28)).foregroundStyle(Theme.faint).accessibilityHidden(true)
                    Text("This repository has no .factory folder yet").font(.scaled(size: 14, weight: .medium))
                    Text("Add starting files for the tasks, gates, triggers and budgets. Until then the app uses its own defaults.").font(.scaled(size: 12.5)).foregroundStyle(Theme.dim).frame(maxWidth: 420).multilineTextAlignment(.center)
                    Button("Create the starting files") { state.createFactoryDefaults(); text = state.factoryFiles[path] ?? "" }.buttonStyle(PrimerButtonStyle(accent: true))
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    tree.frame(width: 250)
                    Rectangle().fill(Theme.line).frame(width: 1)
                    editor
                    Rectangle().fill(Theme.line).frame(width: 1)
                    summary.frame(width: 360)
                }
            }
        }
        .onAppear { state.loadFactory(); state.loadFactoryHistory(); sync() }
        .onChange(of: path) { _, _ in sync() }
        .onChange(of: state.factoryFiles) { _, _ in if !dirty || loadedPath != path { sync() } }
    }

    private func sync() { text = state.factoryFiles[path] ?? ""; loadedPath = path }

    private var tree: some View {
        SnapScroll(spacing: 1) {
            group("tasks", FactoryConfig.files.filter { $0.hasPrefix("tasks/") } + state.customJobs.filter { !$0.isGlobal }.map(\.path))
            group("rules", FactoryConfig.files.filter { !$0.hasPrefix("tasks/") })
            Text("context").font(.scaled(size: 11.5)).foregroundStyle(Theme.faint).padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 4).frame(maxWidth: .infinity, alignment: .leading)
            Button { state.section = .wiki } label: {
                Label("wiki/ (generated)", systemImage: "books.vertical").font(.scaled(size: 13)).foregroundStyle(Theme.dim).padding(.horizontal, 10).frame(height: 25).frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(.plain).padding(.horizontal, 8).padding(.leading, 8)
        }.background(Theme.panel)
    }

    private func group(_ title: String, _ files: [String]) -> some View {
        VStack(spacing: 1) {
            Text(".factory/\(title)").font(.scaled(size: 11.5)).foregroundStyle(Theme.faint).padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 4).frame(maxWidth: .infinity, alignment: .leading)
            ForEach(files, id: \.self) { f in
                Button { path = f } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "doc.text").font(.scaled(size: 12)).foregroundStyle(Theme.faint).accessibilityHidden(true)
                        Text(f.split(separator: "/").last.map(String.init) ?? f).font(.scaled(size: 13, weight: f == path ? .semibold : .regular)).foregroundStyle(f == path ? Theme.text : Theme.dim)
                        if state.factoryFiles[f] == nil { Text("not created").font(.scaled(size: 11)).foregroundStyle(Theme.faint) }
                    }.padding(.horizontal, 10).frame(height: 25).frame(maxWidth: .infinity, alignment: .leading).actionRow(selected: f == path).contentShape(Rectangle())
                }.buttonStyle(.plain).padding(.horizontal, 8).padding(.leading, 8)
            }
        }
    }

    private var editor: some View {
        VStack(spacing: 0) {
            HStack { Text(".factory/" + path).font(.scaled(size: 12.5, design: .monospaced)).foregroundStyle(Theme.dim); if dirty { Circle().fill(Theme.warn).frame(width: 6, height: 6).accessibilityLabel("Unsaved changes") }; Spacer() }
                .padding(.horizontal, 16).frame(height: 32).background(Theme.panel)
            Rectangle().fill(Theme.line).frame(height: 1)
            TextEditor(text: $text).font(.scaled(size: 12.5, design: .monospaced)).scrollContentBackground(.hidden).padding(10).background(Theme.inset)
            if !problems.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(problems, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill").font(.scaled(size: 12)).foregroundStyle(Theme.warn) }
                }.padding(10).frame(maxWidth: .infinity, alignment: .leading).background(Theme.panel)
            }
        }
    }

    private var summary: some View {
        SnapScroll(spacing: 14) {
            VStack(spacing: 14) {
                Box(title: "What the factory does now") {
                    VStack(alignment: .leading, spacing: 9) {
                        row("Agents at once", "\(state.factory.slots)")
                        row("Spend per day", MissionControlView.money(state.factory.dailyUSD))
                        row("Budget per run", String(format: "$%.2f", state.factory.perRunUSD))
                        row("Tries before it stops", "\(state.factory.maxTries)")
                        if !state.factoryHasBudgets { Text("No budgets.yml yet, so the app's own settings apply.").font(.scaled(size: 12)).foregroundStyle(Theme.faint) }
                    }.padding(13)
                }
                Box(title: "Gates the agent can't edit") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(state.factory.gates, id: \.self) { g in
                            HStack(spacing: 8) { Circle().fill(Theme.good).frame(width: 6, height: 6).accessibilityHidden(true); Text(g.name).font(.scaled(size: 12.5)); Spacer(); Text(g.note).font(.scaled(size: 12)).foregroundStyle(Theme.faint) }
                        }
                        Text("Read from the base branch, so a PR can't loosen its own rules.").font(.scaled(size: 12)).foregroundStyle(Theme.dim)
                    }.padding(13)
                }
                Box(title: "History") {
                    VStack(alignment: .leading, spacing: 8) {
                        if state.factoryHistory.isEmpty { Text("No commits touch .factory/ yet.").font(.scaled(size: 12.5)).foregroundStyle(Theme.faint) }
                        ForEach(state.factoryHistory, id: \.self) { l in
                            let p = l.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                            if p.count >= 4 { (Text(p[0]).font(.scaled(size: 12, design: .monospaced)).foregroundStyle(Theme.accent) + Text("  \(p[1])  ").font(.scaled(size: 12.5)) + Text("\(p[2]) · \(p[3])").font(.scaled(size: 11.5)).foregroundStyle(Theme.faint)) }
                        }
                    }.padding(13)
                }
            }.padding(13)
        }.background(Theme.bg)
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack { Text(k).font(.scaled(size: 12.5)).foregroundStyle(Theme.dim); Spacer(); Text(v).font(.scaled(size: 12.5).monospacedDigit()) }
    }
}
