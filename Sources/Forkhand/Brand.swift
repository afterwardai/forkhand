import SwiftUI
import ForkhandCore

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


// MARK: Agent identity

extension Theme {
    /// One colour for each agent that is the same wherever it shows: the avatar in a list, the message in a chat, the bar in the activity chart. It comes from
    /// the agent's place on the team, taken from the series colours without the blue (that is you) and the orange (that is whichever agent is running now).
    /// Past five agents the same hues come round again, a little quieter, so no two neighbours match.
    static func identity(_ agentID: String?) -> Color {
        guard let id = agentID else { return Theme.agent }
        let hues = Array(palette.lanes.dropFirst().prefix(5)).map { Color($0) }
        guard !hues.isEmpty else { return Theme.agent }
        let all = AgentRoster.all.map(\.id)
        let i = all.firstIndex(of: id) ?? Int(UInt32(truncatingIfNeeded: id.hashValue & 0x7FFF_FFFF) % 97)
        return hues[i % hues.count].opacity(i / hues.count == 0 ? 1 : 0.62)
    }
}

/// An agent as a round mark in its own colour: a soft gradient with its glyph, the way a person's avatar is a coloured dot.
struct AgentAvatar: View {
    let id: String?
    var icon: String? = nil
    var size: CGFloat = 26
    var body: some View {
        let c = Theme.identity(id)
        Circle().fill(LinearGradient(colors: [c, c.opacity(0.62)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: size, height: size)
            .overlay {
                if let icon, size >= 22 { Image(systemName: icon).font(.system(size: size * 0.46, weight: .semibold)).foregroundStyle(Color.black.opacity(0.62)) }
            }
            .overlay(Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}

/// Diagonal hairlines for time with nothing on it: an idle agent, an empty stretch of a chart. Quiet on purpose.
struct HatchStrip: View {
    var height: CGFloat = 6
    var body: some View {
        Canvas { ctx, size in
            var path = Path()
            var x: CGFloat = -size.height
            while x < size.width { path.move(to: CGPoint(x: x, y: size.height)); path.addLine(to: CGPoint(x: x + size.height, y: 0)); x += 6 }
            ctx.stroke(path, with: .color(Theme.faint.opacity(0.35)), lineWidth: 1)
        }
        .frame(height: height).frame(maxWidth: .infinity, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: 2))
    }
}

/// A field of small dots, for a place that is open and waiting: a free slot.
struct DotField: View {
    var body: some View {
        Canvas { ctx, size in
            var y: CGFloat = 4
            while y < size.height { var x: CGFloat = 4; while x < size.width { ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.2, height: 1.2)), with: .color(Theme.faint.opacity(0.4))); x += 7 }; y += 7 }
        }.accessibilityHidden(true)
    }
}
