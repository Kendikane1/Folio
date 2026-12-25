import Foundation
import Combine

enum DiscoverFeed: Hashable {
    case hot, forYou, search(String)
}

struct DiscoverPage {
    var items: [DiscoverItem]
    var notice: String?
    var cached = false

    static func alphaXiv(_ papers: [DiscoverItem]) -> Self {
        let partial = papers.contains { $0.title == "arXiv " + $0.arxivID }
        return Self(items: papers, notice: partial ? "Some titles are unavailable. Pull to refresh." : nil)
    }
}

extension Shelf {
    var savedArxivIDs: Set<String> {
        Set(papers.filter { $0.archivedAt == nil }.compactMap { $0.arxiv.flatMap(AlphaXivLink.canonicalID) })
    }
}

@MainActor
final class DiscoverClient: ObservableObject {
    private let store: SecretStore
    private let transport: HTTPTransport
    private var cache: [DiscoverFeed: (Date, DiscoverPage)] = [:]
    @Published private(set) var connected: Bool
    @Published private(set) var revision = 0

    init(store: SecretStore = KeychainSecretStore(), transport: HTTPTransport = DirectHTTP()) {
        #if DEBUG && targetEnvironment(simulator) && os(iOS)
        if ProcessInfo.processInfo.environment["FOLIO_UI_RUN"] != nil {
            let fixture = DiscoveryFixture()
            self.store = fixture
            self.transport = fixture
            connected = false
            return
        }
        #endif
        self.store = store
        self.transport = transport
        connected = store.load() != nil
    }

    func connect(_ input: String) async throws {
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let names = try await AlphaXivClient(key: key, transport: transport).listTools()
        guard names.contains("get_hot_feed") else { throw AlphaXivError.malformed }
        try Task.checkCancellation()
        try store.save(key)
        reset(connected: true)
    }

    func forget() throws {
        try store.delete()
        reset(connected: false)
    }

    private func reset(connected: Bool) {
        cache.removeAll()
        self.connected = connected
        revision &+= 1
    }

    func load(_ feed: DiscoverFeed, refresh: Bool = false, now: Date = Date()) async throws -> DiscoverPage {
        if !refresh, let (date, value) = cache[feed], (0..<1200).contains(now.timeIntervalSince(date)) {
            var hit = value
            hit.cached = true
            return hit
        }
        let generation = revision
        let page = try await DiscoveryAPI(transport: transport).fetch(feed, key: store.load())
        try Task.checkCancellation()
        guard generation == revision else { throw CancellationError() }
        guard !page.items.isEmpty, page.notice == nil else {
            cache[feed] = nil
            return page
        }
        if cache.count >= 12, let oldest = cache.min(by: { $0.value.0 < $1.value.0 }) { cache[oldest.key] = nil }
        cache[feed] = (now, page)
        return page
    }
}

struct DiscoveryAPI {
    let transport: HTTPTransport
    private let limit = 1_000_000

    func fetch(_ feed: DiscoverFeed, key: String?) async throws -> DiscoverPage {
        var notice: String?
        if let key {
            let client = AlphaXivClient(key: key, transport: transport)
            switch feed {
            case .hot, .forYou:
                let papers = try await (feed == .hot ? client.hotFeed() : client.forYouFeed())
                if !papers.isEmpty { return .alphaXiv(papers) }
                if feed == .forYou {
                    return DiscoverPage(items: [], notice: "No personalized papers available. Try Hot or refresh later.")
                }
                notice = "No readable Hot results from alphaXiv. Showing HF Daily."
            case .search(let query):
                do {
                    let papers = try await client.discoverPapers(query: query)
                    if !papers.isEmpty { return .alphaXiv(papers) }
                    notice = "No readable results from alphaXiv. Showing arXiv results."
                }
                catch is CancellationError { throw CancellationError() }
                catch {
                    try Task.checkCancellation()
                    notice = error.localizedDescription + " Showing arXiv results."
                }
            }
        }
        try Task.checkCancellation()
        switch feed {
        case .forYou: throw AlphaXivError.unauthorized
        case .hot:
            let data = try await get(URL(string: "https://huggingface.co/api/daily_papers?limit=15")!)
            return DiscoverPage(items: try Self.daily(data), notice: notice)
        case .search(let query):
            var parts = URLComponents(string: "https://export.arxiv.org/api/query")!
            parts.queryItems = [URLQueryItem(name: "search_query", value: "all:" + query),
                                URLQueryItem(name: "start", value: "0"), URLQueryItem(name: "max_results", value: "15")]
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            guard let url = parts.url else { throw ImportIssue.invalidLink }
            return DiscoverPage(items: try AtomFeed.read(await get(url)), notice: notice)
        }
    }

    func metadata(for ids: [String]) async throws -> [DiscoverItem] {
        let canonical = ids.compactMap(AlphaXivLink.canonicalID)
        guard !ids.isEmpty, canonical.count == ids.count, canonical.count <= 15 else {
            throw ImportIssue.invalidLink
        }
        var parts = URLComponents(string: "https://export.arxiv.org/api/query")!
        parts.queryItems = [URLQueryItem(name: "id_list", value: canonical.joined(separator: ",")),
                            URLQueryItem(name: "max_results", value: "15")]
        guard let url = parts.url else { throw ImportIssue.invalidLink }
        return try AtomFeed.read(await get(url))
    }

    private func get(_ url: URL) async throws -> Data {
        let (data, response) = try await transport.send(URLRequest(url: url, timeoutInterval: 15), limit: limit)
        if response.statusCode == 429 { throw ImportIssue.server(429) }
        guard response.statusCode == 200, data.count <= limit else { throw AlphaXivError.malformed }
        return data
    }

    static func daily(_ data: Data) throws -> [DiscoverItem] {
        typealias Object = [String: Any]
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [Any] else { throw AlphaXivError.malformed }
        return DiscoverItem.unique(rows.compactMap { entry in
            guard let row = entry as? Object, let paper = row["paper"] as? Object,
                  let id = paper["id"] as? String,
                  let title = (paper["title"] ?? row["title"]) as? String else { return nil }
            let authors = (paper["authors"] as? [Object] ?? []).compactMap { $0["name"] as? String }
            let date = (row["publishedAt"] ?? paper["publishedAt"]) as? String
            return DiscoverItem(arxivID: id, title: title, byline: authors.joined(separator: ", "),
                                summary: (paper["summary"] ?? row["summary"]) as? String ?? "",
                                publishedAt: date.flatMap(Self.date), source: .huggingFace,
                                upvotes: (paper["upvotes"] ?? row["upvotes"]) as? Int)
        })
    }

    static func date(_ raw: String) -> Date? {
        if raw.count == 10 { return try? Date(raw + "T00:00:00Z", strategy: .iso8601) }
        return (try? Date(raw, strategy: .iso8601)) ?? (try? Date(raw, strategy: .iso8601.time(includingFractionalSeconds: true)))
    }
}

final class AtomFeed: NSObject, XMLParserDelegate {
    private var path: [String] = []
    private var fields: [String: String] = [:]
    private var authors: [String] = []
    private var items: [DiscoverItem] = []
    private var isFeed = false
    private var text = ""

    static func read(_ data: Data) throws -> [DiscoverItem] {
        guard let xml = String(data: data, encoding: .utf8), !xml.contains("<!DOCTYPE") else { throw AlphaXivError.malformed }
        let parser = XMLParser(data: data)
        let delegate = AtomFeed()
        parser.delegate = delegate
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), parser.parserError == nil, delegate.isFeed else { throw AlphaXivError.malformed }
        return DiscoverItem.unique(delegate.items)
    }

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        path.append(element)
        if path == ["feed"] { isFeed = true }
        if path == ["feed", "entry"] { fields.removeAll(); authors.removeAll() }
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, foundCDATA data: Data) { text += String(decoding: data, as: UTF8.self) }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        defer { path.removeLast() }
        let value = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if path == ["feed", "entry", "author", "name"] { authors.append(value) }
        if path.count == 3, path[1] == "entry" { fields[element] = value }
        if path == ["feed", "entry"], let id = fields["id"], let title = fields["title"],
           let item = DiscoverItem(arxivID: id, title: title, byline: authors.joined(separator: ", "),
                                   summary: fields["summary"] ?? "", publishedAt: fields["published"].flatMap(DiscoveryAPI.date),
                                   source: .arxiv) { items.append(item) }
    }
}
