import Foundation
import CryptoKit

public enum AvatarSource {
    /// GitHub App slug -> app id (avatars.githubusercontent.com/in/<id>). Add more as needed.
    static let knownApps: [String: Int] = ["github-actions": 15368]

    /// Candidate image URLs for a person, best first. Gravatar is only included when `gravatar` is true,
    /// because it sends a hash of the commit email to a third party.
    public static func candidates(name: String, email: String?, gravatar: Bool, pixels: Int) -> [URL] {
        var urls: [URL] = []
        func github(_ login: String) {
            var l = login.trimmingCharacters(in: .whitespaces)
            // `gh` reports GitHub Apps as "app/<slug>"; Apps have no user page, so some need their app id.
            if l.hasPrefix("app/") {
                l.removeFirst(4)
                if let id = knownApps[l], let u = URL(string: "https://avatars.githubusercontent.com/in/\(id)?s=\(pixels)") {
                    urls.append(u); return
                }
            }
            if l.hasSuffix("[bot]") { l = String(l.dropLast(5)) }
            guard l.range(of: #"^[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})$"#, options: .regularExpression) != nil,
                  let u = URL(string: "https://github.com/\(l).png?size=\(pixels)") else { return }
            if !urls.contains(u) { urls.append(u) }
        }
        if let email, email.lowercased().hasSuffix("@users.noreply.github.com"),
           let local = email.split(separator: "@").first, let login = local.split(separator: "+").last {
            github(String(login))
        }
        github(name)
        if gravatar, let email, email.contains("@") {
            let hash = Insecure.MD5.hash(data: Data(email.trimmingCharacters(in: .whitespaces).lowercased().utf8))
                .map { String(format: "%02x", $0) }.joined()
            if let u = URL(string: "https://www.gravatar.com/avatar/\(hash)?s=\(pixels)&d=404") { urls.append(u) }
        }
        return urls
    }
}
