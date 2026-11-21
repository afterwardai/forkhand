import SwiftUI
import ForkhandCore

/// What an agent thought and did, as a compact list: reasoning in italics, each tool call on a line, and a result only when it failed.
struct StepList: View {
    let steps: [JobEvent]
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(steps) { e in
                switch e.kind {
                case .thought:
                    line("brain") { Text(verbatim: e.text).italic().foregroundStyle(Theme.mutedForeground).lineLimit(6) }
                case .said:
                    line("sparkle") { Text(verbatim: JobStream.readable(e.text)).foregroundStyle(Theme.mutedForeground).lineLimit(4) }
                case .tool:
                    line(e.title == "Read" ? "doc.text" : e.title == "Grep" ? "magnifyingglass" : e.title == "Glob" ? "folder" : e.title == "Bash" ? "terminal" : "wrench") {
                        (Text(verbatim: e.title + " ").fontWeight(.semibold) + Text(verbatim: e.text).font(Theme.Font.mono)).foregroundStyle(Theme.mutedForeground).lineLimit(1).truncationMode(.middle)
                    }
                case .toolResult:
                    if e.isError { line("exclamationmark.triangle") { Text(verbatim: String(e.text.split(separator: "\n").first ?? "It failed.")).font(Theme.Font.mono).foregroundStyle(Theme.bad).lineLimit(1) } }
                case .started, .partial:
                    EmptyView()
                }
            }
        }
        .font(Theme.Font.caption).textSelection(.enabled)
        .padding(.leading, 10).overlay(alignment: .leading) { Rectangle().fill(Theme.lineStrong).frame(width: 2) }
    }

    private func line<C: View>(_ icon: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: icon).font(.scaled(size: 10)).foregroundStyle(Theme.faint).frame(width: 14).accessibilityHidden(true)
            content().fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A reply as it is being written: the steps so far, the reasoning under way, and the words of the answer as they arrive.
struct LiveReplyView: View {
    let live: LiveReply
    var showSteps = true
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showSteps, !live.steps.isEmpty { StepList(steps: live.steps) }
            if !live.thinking.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: "brain").font(.scaled(size: 10)).foregroundStyle(Theme.faint).frame(width: 14).accessibilityHidden(true)
                    // The end of the thought is what is new, so that is what is kept in view.
                    Text(verbatim: live.thinking.count > 600 ? "…" + live.thinking.suffix(600) : live.thinking)
                        .font(Theme.Font.caption).italic().foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
                }
            }
            if !live.text.isEmpty { MarkdownView(text: live.text).font(.scaled(size: 13)) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
