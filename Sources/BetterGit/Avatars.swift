import SwiftUI
import AppKit
import BetterGitCore

/// Resolves and caches profile pictures. Order of attempts for a person:
///  1. GitHub login parsed from a `…@users.noreply.github.com` commit email
///  2. the author name, when it looks like a GitHub username (e.g. `tin-chung-architect`)
///  3. Gravatar by email hash — only when the user turned it on, since it shares a hash of the email
/// Anything that fails falls back to initials in `Avatar`.
@MainActor
final class AvatarLoader {
    static let shared = AvatarLoader()
    private var cache: [String: NSImage?] = [:]
    private var inflight: [String: Task<NSImage?, Never>] = [:]

    static var gravatarEnabled: Bool { UserDefaults.standard.bool(forKey: "useGravatar") }

    func image(name: String, email: String?, pixels: Int) async -> NSImage? {
        let urls = AvatarSource.candidates(name: name, email: email, gravatar: Self.gravatarEnabled, pixels: pixels)
        guard let key = urls.first?.absoluteString else { return nil }
        let cacheKey = key + "|" + urls.count.description
        if let hit = cache[cacheKey] { return hit }
        if let t = inflight[cacheKey] { return await t.value }
        let t = Task<NSImage?, Never> {
            for url in urls {
                var req = URLRequest(url: url, timeoutInterval: 10)
                req.cachePolicy = .returnCacheDataElseLoad
                guard let (data, resp) = try? await URLSession.shared.data(for: req),
                      (resp as? HTTPURLResponse)?.statusCode == 200,
                      let img = NSImage(data: data) else { continue }
                return img
            }
            return nil
        }
        inflight[cacheKey] = t
        let result = await t.value
        cache[cacheKey] = .some(result)
        inflight[cacheKey] = nil
        return result
    }
}

struct Avatar: View {
    let login: String
    var email: String? = nil
    var size: CGFloat = 22
    var ring: Color? = nil
    @State private var image: NSImage?

    /// GitHub draws Apps and bots as rounded squares, people as circles.
    private var isApp: Bool { login.hasPrefix("app/") || login.hasSuffix("[bot]") }
    private var shape: AnyShape { isApp ? AnyShape(RoundedRectangle(cornerRadius: size * 0.26)) : AnyShape(Circle()) }

    var body: some View {
        ZStack {
            Text(Theme.initials(login))
                .font(.scaled(size: size * 0.40, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(LinearGradient(colors: Theme.personGradient(login), startPoint: .topLeading, endPoint: .bottomTrailing), in: shape)
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
                    .frame(width: size, height: size).clipShape(shape)
            }
        }
        .overlay { if let ring { shape.stroke(ring, lineWidth: 2).padding(1) } }
        .task(id: "\(login)|\(email ?? "")") {
            image = await AvatarLoader.shared.image(name: login, email: email, pixels: Int(size * 3))
        }
    }
}
