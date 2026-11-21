import SwiftUI
import ForkhandCore

/// The maker's mark for a model, as a small tile. A model nobody here recognises gets a plain chip symbol.
struct ModelIcon: View {
    let model: String
    var size: CGFloat = 14
    @MainActor private static var cache: [ModelMaker: NSImage] = [:]

    @MainActor static func image(_ maker: ModelMaker) -> NSImage? {
        if let i = cache[maker] { return i }
        guard let b64 = ModelIconData.jpeg[maker.rawValue], let d = Data(base64Encoded: b64), let i = NSImage(data: d) else { return nil }
        cache[maker] = i
        return i
    }

    /// The mark at menu size, with rounded corners.
    @MainActor private static var menuCache: [ModelMaker: NSImage] = [:]
    @MainActor static func menuImage(_ maker: ModelMaker) -> NSImage? {
        if let i = menuCache[maker] { return i }
        guard let src = image(maker) else { return nil }
        let size = NSSize(width: 16, height: 16)
        let out = NSImage(size: size, flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).addClip()
            src.draw(in: rect)
            return true
        }
        menuCache[maker] = out
        return out
    }

    var body: some View {
        if let maker = ModelMaker.of(model), let img = Self.image(maker) {
            Image(nsImage: img).resizable().interpolation(.high).frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.24))
                .help(maker.title)
        } else {
            Image(systemName: "cpu").font(.system(size: size * 0.78)).foregroundStyle(Theme.faint).frame(width: size, height: size).accessibilityHidden(true)
        }
    }
}

/// A model's mark and its short name, wherever a model is named.
struct ModelLabel: View {
    let model: String
    var size: CGFloat = 14
    var font: Font = Theme.Font.mono
    var body: some View {
        HStack(spacing: 5) {
            ModelIcon(model: model, size: size)
            Text(verbatim: AgentChoice.short(model)).font(font).lineLimit(1)
        }
    }
}
