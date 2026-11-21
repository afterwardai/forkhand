import SwiftUI
import ForkhandCore

/// One theme to pick, drawn in its own colours: a strip of window, sidebar and card, a line of text, and the marks it uses for added,
/// removed, links and the button to press.
struct ThemeSwatch: View {
    let theme: AppTheme
    let selected: Bool
    let pick: () -> Void

    var body: some View {
        let p = theme.palette
        Button(action: pick) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    Color(p.sidebar).frame(width: 34)
                    VStack(alignment: .leading, spacing: 5) {
                        RoundedRectangle(cornerRadius: 2).fill(Color(p.foreground)).frame(width: 70, height: 4)
                        RoundedRectangle(cornerRadius: 2).fill(Color(p.muted)).frame(width: 46, height: 4)
                        HStack(spacing: 4) {
                            ForEach(Array([p.success, p.danger, p.accent, p.agent, p.done].enumerated()), id: \.offset) { _, c in Circle().fill(Color(c)).frame(width: 7, height: 7) }
                            Spacer(minLength: 0)
                            RoundedRectangle(cornerRadius: 2).fill(Color(p.cta)).frame(width: 22, height: 8)
                        }
                    }
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(p.card))
                    .padding(6).background(Color(p.background))
                }
                .frame(height: 54)
                HStack(spacing: 6) {
                    Image(systemName: selected ? "largecircle.fill.circle" : "circle").font(.scaled(size: 11)).foregroundStyle(selected ? Theme.accent : Theme.faint).accessibilityHidden(true)
                    Text(verbatim: theme.title.replacingOccurrences(of: "GitHub ", with: "")).font(.scaled(size: 12, weight: selected ? .semibold : .regular)).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8).padding(.vertical, 6).background(Theme.card)
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(selected ? Theme.accent : Theme.line, lineWidth: selected ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(theme.title)
    }
}
