import Foundation

/// Puts a screenshot on a pull request. GitHub has no image-upload API for comments, so the image is committed to a branch of its own
/// in the same repository (`better-git-previews`, no shared history with the code) and the comment embeds it by URL. That URL
/// shows the image to anyone who can see the repository, private or public.
public enum PreviewPublisher {
    public static let branch = "better-git-previews"
    /// Runs `gh` with arguments and optional stdin; returns stdout, throws on failure. Injected so the sequence can be tested.
    public typealias GH = @Sendable (_ args: [String], _ stdin: String?) async throws -> String

    public static func imageURL(slug: String, path: String) -> URL {
        let escaped = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        return URL(string: "https://github.com/\(slug)/blob/\(branch)/\(escaped)?raw=true")!
    }

    static func json(_ object: Any) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data(), as: UTF8.self)
    }

    static func field(_ response: String, _ path: [String]) -> String? {
        var cur: Any? = (try? JSONSerialization.jsonObject(with: Data(response.utf8)))
        for k in path { cur = (cur as? [String: Any])?[k] }
        return cur as? String
    }

    /// Adds `png` at `path` on the preview branch (creating the branch the first time) and returns where it can be seen.
    public static func publish(png: Data, path: String, slug: String, message: String, gh: GH) async throws -> URL {
        let blob = try await gh(["api", "-X", "POST", "repos/\(slug)/git/blobs", "--input", "-"], json(["content": png.base64EncodedString(), "encoding": "base64"]))
        guard let blobSHA = field(blob, ["sha"]) else { throw CommandError(command: "gh api blobs", status: 1, stderr: "GitHub didn't return a blob id.") }

        // Does the branch exist already? A missing ref is an error from gh, not a failure of ours.
        var parent: String?
        var baseTree: String?
        if let ref = try? await gh(["api", "repos/\(slug)/git/ref/heads/\(branch)"], nil), let sha = field(ref, ["object", "sha"]) {
            parent = sha
            if let commit = try? await gh(["api", "repos/\(slug)/git/commits/\(sha)"], nil) { baseTree = field(commit, ["tree", "sha"]) }
        }

        var treeBody: [String: Any] = ["tree": [["path": path, "mode": "100644", "type": "blob", "sha": blobSHA]]]
        if let baseTree { treeBody["base_tree"] = baseTree }
        let tree = try await gh(["api", "-X", "POST", "repos/\(slug)/git/trees", "--input", "-"], json(treeBody))
        guard let treeSHA = field(tree, ["sha"]) else { throw CommandError(command: "gh api trees", status: 1, stderr: "GitHub didn't return a tree id.") }

        var commitBody: [String: Any] = ["message": message, "tree": treeSHA, "parents": parent.map { [$0] } ?? []]
        commitBody["message"] = message
        let commit = try await gh(["api", "-X", "POST", "repos/\(slug)/git/commits", "--input", "-"], json(commitBody))
        guard let commitSHA = field(commit, ["sha"]) else { throw CommandError(command: "gh api commits", status: 1, stderr: "GitHub didn't return a commit id.") }

        if parent != nil {
            _ = try await gh(["api", "-X", "PATCH", "repos/\(slug)/git/refs/heads/\(branch)", "--input", "-"], json(["sha": commitSHA, "force": false]))
        } else {
            _ = try await gh(["api", "-X", "POST", "repos/\(slug)/git/refs", "--input", "-"], json(["ref": "refs/heads/\(branch)", "sha": commitSHA]))
        }
        return imageURL(slug: slug, path: path)
    }

    public static func commentBody(title: String, text: String, image: URL) -> String {
        var out = ["### \(title)", ""]
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out += [text.trimmingCharacters(in: .whitespacesAndNewlines), ""] }
        out += ["[![\(title)](\(image.absoluteString))](\(image.absoluteString))", "",
                "<sub>Generated from the diff and the repository. It can be wrong: check it before relying on it.</sub>"]
        return Redactor.redact(out.joined(separator: "\n"))
    }

    /// The file name for a preview: stable per PR, new for each version.
    public static func path(prNumber: Int, date: Date = .now) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"; f.timeZone = TimeZone(identifier: "UTC"); f.locale = Locale(identifier: "en_US_POSIX")
        return "pr-\(prNumber)/preview-\(f.string(from: date)).png"
    }
}

extension GitHubClient {
    /// `gh` as a function for `PreviewPublisher`: stdin in, stdout out, failure as a thrown `CommandError`.
    public var gh: PreviewPublisher.GH {
        let cwd = repoURL
        return { args, stdin in
            let out = await Shell.capture("gh", args, cwd: cwd, stdin: stdin, timeout: 90)
            guard out.status == 0 else {
                let msg = out.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                throw CommandError(command: "gh " + (args.first ?? ""), status: out.status, stderr: msg.isEmpty ? out.stdout : msg)
            }
            return out.stdout
        }
    }

    /// Posts a comment and returns its address on GitHub (`gh` prints it).
    @discardableResult
    public func comment(number: Int, body: String) async throws -> String? {
        let out = try await gh(["pr", "comment", String(number), "--body-file", "-"], body)
        return out.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.last { $0.hasPrefix("https://") }
    }

    public func setBody(number: Int, body: String) async throws {
        _ = try await gh(["pr", "edit", String(number), "--body-file", "-"], body)
    }

    /// What a job needs to know about a PR: its text, commits and the issues it closes, plus the diff.
    public func jobContext(number: Int) async throws -> JobContext {
        let json = try await gh(["pr", "view", String(number), "--json", "title,body,baseRefName,headRefName,commits,closingIssuesReferences"], nil)
        var (c, issues) = Self.parseJobContext(Data(json.utf8))
        c.number = number
        for n in issues.prefix(3) {
            if let raw = try? await gh(["issue", "view", String(n), "--json", "title,body"], nil),
               let o = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] {
                c.linkedIssues.append("#\(n) \((o["title"] as? String) ?? "")\n\(String(((o["body"] as? String) ?? "").prefix(4000)))")
            }
        }
        c.diff = try await patch(number: number)
        return c
    }

    static func parseJobContext(_ data: Data) -> (JobContext, [Int]) {
        var c = JobContext()
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return (c, []) }
        c.title = (o["title"] as? String) ?? ""; c.body = (o["body"] as? String) ?? ""
        c.base = (o["baseRefName"] as? String) ?? ""; c.head = (o["headRefName"] as? String) ?? ""
        c.commits = ((o["commits"] as? [[String: Any]]) ?? []).compactMap { $0["messageHeadline"] as? String }
        let issues = ((o["closingIssuesReferences"] as? [[String: Any]]) ?? []).compactMap { $0["number"] as? Int }
        return (c, issues)
    }
}
