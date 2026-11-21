import SwiftUI

/// The forkhand mark: a fork whose tines are fingers. Blue is the lead tine (you), orange the other two (your agents). Drawn in the same
/// 64-unit box as the app icon (scripts/make-icon.swift), so the two always match.
struct ForkhandMark: View {
    var size: CGFloat = 20
    var ink: Color = Theme.foreground
    var lead: Color = Theme.primary
    var agent: Color = Theme.agent
    /// Dots take these colours, or all take `ink` for a one-colour mark (a menu bar, a watermark).
    var mono = false

    var body: some View {
        Canvas { ctx, sz in
            let k = sz.width / 64
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
            let line = StrokeStyle(lineWidth: (size <= 24 ? 6 : 5) * k, lineCap: .round, lineJoin: .round)
            var tines = Path()
            tines.move(to: pt(18, 24)); tines.addLine(to: pt(18, 38))
            tines.move(to: pt(32, 12)); tines.addLine(to: pt(32, 56))
            tines.move(to: pt(46, 24)); tines.addLine(to: pt(46, 38))
            tines.move(to: pt(18, 38)); tines.addQuadCurve(to: pt(32, 48), control: pt(18, 48)); tines.addQuadCurve(to: pt(46, 38), control: pt(46, 48))
            ctx.stroke(tines, with: .color(ink), style: line)
            func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ c: Color) {
                ctx.fill(Path(ellipseIn: CGRect(x: (x - r) * k, y: (y - r) * k, width: 2 * r * k, height: 2 * r * k)), with: .color(mono ? ink : c))
            }
            dot(18, 22, 4.8, agent); dot(46, 22, 4.8, agent); dot(32, 10, 6.3, lead)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// The mark and the name, as the top bar shows them.
struct Wordmark: View {
    var body: some View {
        HStack(spacing: 8) {
            ForkhandMark(size: 22)
            Text("Forkhand").font(.scaled(size: 14, weight: .semibold)).tracking(-0.2).foregroundStyle(Theme.foreground)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("Forkhand")
    }
}

extension View {
    /// A panel that floats on the window canvas: rounded, with a hairline, clipped so its content never touches the corners.
    func island(radius: CGFloat = Theme.Radius.island) -> some View {
        clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.line))
    }
}
