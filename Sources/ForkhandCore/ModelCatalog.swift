import Foundation

public struct ModelInfo: Identifiable, Hashable, Sendable, Codable {
    public var id: String
    public var name: String?          // a display name, when the endpoint gives one
    public var owner: String?
    public var modality: String?      // text, image, embedding, speech, ...; nil when the endpoint doesn't say
    public var contextLength: Int?
    public var isRouter: Bool = false // an id that picks a model for you, such as liquid.auto
    // From an exchange catalog (Liquid Inference): who makes the model, how many providers serve it, and what it costs.
    public var creator: String?
    public var providers: Int?
    public var regions: [String]?
    public var outputPrice: Double?   // USD per million generated tokens, cheapest live offer
    public var supportsTools: Bool?
    public init(id: String, name: String? = nil, owner: String? = nil, modality: String? = nil, contextLength: Int? = nil, isRouter: Bool = false,
                creator: String? = nil, providers: Int? = nil, regions: [String]? = nil, outputPrice: Double? = nil, supportsTools: Bool? = nil) {
        self.id = id; self.name = name; self.owner = owner; self.modality = modality; self.contextLength = contextLength; self.isRouter = isRouter
        self.creator = creator; self.providers = providers; self.regions = regions; self.outputPrice = outputPrice; self.supportsTools = supportsTools
    }
    public var title: String { name?.isEmpty == false ? name! : id }
    /// An agent needs a text model. Endpoints that don't say are assumed to be text.
    public var isText: Bool { modality == nil || modality == "text" }
}

public enum ModelCatalogError: Error, LocalizedError, Equatable {
    case badURL
    case unauthorized
    case notFound
    case server(Int, String)
    case network(String)
    case unreadable

    public var errorDescription: String? {
        switch self {
        case .badURL: "That doesn't look like a URL."
        case .unauthorized: "The endpoint rejected the API key."
        case .notFound: "The endpoint has no model list at /v1/models."
        case .server(let code, let msg): "The endpoint answered \(code)" + (msg.isEmpty ? "." : ": \(msg)")
        case .network(let m): "Couldn't reach the endpoint: \(m)"
        case .unreadable: "The endpoint answered, but not with a model list."
        }
    }
}

/// Lists the models an OpenAI- or Anthropic-compatible endpoint serves (`GET {base}/v1/models`).
/// Both header styles are sent, so either kind of server accepts the request, and both response shapes are read.
public enum ModelCatalog {
    /// `https://host`, `https://host/`, `https://host/v1` and `https://host/v1/models` all give `https://host/v1/models`.
    public static func modelsURL(for origin: String, after: String? = nil) -> URL? {
        var s = origin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "https://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        for suffix in ["/models", "/v1"] where s.hasSuffix(suffix) { s.removeLast(suffix.count) }
        while s.hasSuffix("/") { s.removeLast() }
        guard var c = URLComponents(string: s + "/v1/models"), let host = c.host, !host.isEmpty else { return nil }
        var items = [URLQueryItem(name: "limit", value: "1000")]
        if let after { items.append(URLQueryItem(name: "after_id", value: after)) }
        c.queryItems = items
        return c.url
    }

    public struct Page: Sendable {
        public var models: [ModelInfo]
        public var hasMore: Bool
        public var lastID: String?
    }

    /// Reads `{data:[{id, display_name?, owned_by?}], has_more?, last_id?}` (OpenAI and Anthropic) or `{models:[{name}]}`.
    public static func parse(_ data: Data) throws -> Page {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw ModelCatalogError.unreadable }
        let rows = (root["data"] as? [[String: Any]]) ?? (root["models"] as? [[String: Any]])
        guard let rows else { throw ModelCatalogError.unreadable }
        let models: [ModelInfo] = rows.compactMap { r in
            guard let id = (r["id"] as? String) ?? (r["name"] as? String), !id.isEmpty else { return nil }
            let ctx = (r["context_length"] as? Int) ?? (r["max_input_tokens"] as? Int)
            return ModelInfo(id: id, name: r["display_name"] as? String, owner: (r["owned_by"] as? String) ?? (r["owner"] as? String),
                             modality: r["modality"] as? String, contextLength: ctx, isRouter: (r["match_type"] as? String) == "router")
        }
        return Page(models: models, hasMore: (root["has_more"] as? Bool) ?? false, lastID: root["last_id"] as? String)
    }

    /// `GET {base}/v1/exchange/models`: a flat list of every served model with its creator, provider count, regions and price.
    /// Provider names are not part of it; an exchange keeps them private, so this reports how many providers serve each model.
    public static func exchangeURL(for origin: String) -> URL? {
        guard let u = modelsURL(for: origin), var c = URLComponents(url: u, resolvingAgainstBaseURL: false) else { return nil }
        c.path = "/v1/exchange/models"; c.query = nil
        return c.url
    }

    /// Reads the exchange catalog: a bare array of model rows (`kind` is absent for chat models).
    public static func parseExchange(_ data: Data) throws -> [ModelInfo] {
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { throw ModelCatalogError.unreadable }
        return rows.compactMap { r in
            guard let id = r["model"] as? String, !id.isEmpty else { return nil }
            let kind = (r["kind"] as? String) ?? "chat"
            let caps = (r["capabilities"] as? [[String: Any]])?.compactMap { $0["id"] as? String }
            let price = (r["rate_generation_usd_per_mtok"] as? [String: Any]).flatMap { ($0["min"] as? Double) ?? ($0["max"] as? Double) }
            return ModelInfo(id: id, owner: nil, modality: kind == "chat" ? "text" : kind.replacingOccurrences(of: "_generation", with: "").replacingOccurrences(of: "_", with: " "),
                             contextLength: r["max_input_tokens"] as? Int, creator: (r["creator_name"] as? String) ?? (r["creator"] as? String),
                             providers: r["providers"] as? Int, regions: r["regions"] as? [String], outputPrice: price,
                             supportsTools: caps.map { $0.contains("tools") })
        }
    }

    /// Adds the exchange's details to a model list, keeping every entry of the list (routers and collections have no exchange row).
    public static func merge(_ list: [ModelInfo], exchange: [ModelInfo]) -> [ModelInfo] {
        let by = Dictionary(exchange.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out = list.map { m -> ModelInfo in
            guard let e = by[m.id] else { return m }
            var n = m
            n.creator = e.creator; n.providers = e.providers; n.regions = e.regions; n.outputPrice = e.outputPrice; n.supportsTools = e.supportsTools
            if n.contextLength == nil { n.contextLength = e.contextLength }
            if n.modality == nil || e.modality != "text" { n.modality = e.modality ?? n.modality }
            return n
        }
        let have = Set(list.map(\.id))
        out += exchange.filter { !have.contains($0.id) }
        return out
    }

    public static func request(url: URL, apiKey: String) -> URLRequest {
        var r = URLRequest(url: url, timeoutInterval: 20)
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if !apiKey.isEmpty {
            r.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")      // OpenAI style
            r.setValue(apiKey, forHTTPHeaderField: "x-api-key")                        // Anthropic style
            r.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        }
        return r
    }

    public static func fetch(origin: String, apiKey: String, session: URLSession = .shared) async throws -> [ModelInfo] {
        guard var url = modelsURL(for: origin) else { throw ModelCatalogError.badURL }
        var all: [ModelInfo] = []
        var seen = Set<String>()
        for _ in 0..<10 {                                                              // paginated endpoints: at most 10 pages
            let (data, response): (Data, URLResponse)
            do { (data, response) = try await session.data(for: request(url: url, apiKey: apiKey)) }
            catch { throw ModelCatalogError.network((error as? URLError)?.localizedDescription ?? error.localizedDescription) }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                switch http.statusCode {
                case 401, 403: throw ModelCatalogError.unauthorized
                case 404: throw ModelCatalogError.notFound
                default: throw ModelCatalogError.server(http.statusCode, String(String(decoding: data, as: UTF8.self).prefix(120)))
                }
            }
            let page = try parse(data)
            for m in page.models where seen.insert(m.id).inserted { all.append(m) }
            guard page.hasMore, let last = page.lastID, let next = modelsURL(for: origin, after: last) else { break }
            url = next
        }
        // Ids that pick a model for you come first, then everything else by name.
        // Exchange endpoints add who makes each model, how many providers serve it, and its price. Not every endpoint has them.
        if let ex = exchangeURL(for: origin),
           let (data, response) = try? await session.data(for: request(url: ex, apiKey: apiKey)),
           (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false,
           let rows = try? parseExchange(data) {
            all = merge(all, exchange: rows)
        }
        return all.sorted { a, b in
            if a.isRouter != b.isRouter { return a.isRouter }
            return a.id.localizedStandardCompare(b.id) == .orderedAscending
        }
    }
}
