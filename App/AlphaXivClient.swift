import Foundation

enum AlphaXivError: LocalizedError, Equatable {
    case unauthorized, rateLimited, offline, malformed, keychain
    var errorDescription: String? {
        switch self {
        case .unauthorized: "alphaXiv key expired or invalid — update it in Settings."
        case .rateLimited: "alphaXiv rate limit reached — try again shortly."
        case .offline: "Couldn’t reach the service. Check your connection and try again."
        case .malformed: "Couldn’t read this response. Try again later."
        case .keychain: "Couldn’t update the key on this device."
        }
    }
}

enum DiscoverSource: String, Codable {
    case alphaXiv = "alphaXiv", huggingFace = "HF Daily", arxiv = "arXiv"
}

struct DiscoverItem: Identifiable, Codable, Equatable {
    let id: String
    let arxivID: String
    let title: String
    let byline: String
    let summary: String
    let publishedAt: Date?
    let source: DiscoverSource
    let upvotes: Int?

    init?(arxivID: String, title: String, byline: String = "", summary: String = "",
          publishedAt: Date? = nil, source: DiscoverSource, upvotes: Int? = nil) {
        guard let parsed = try? PaperLink(arxivID), let raw = parsed.arxiv,
              let canonical = AlphaXivLink.canonicalID(raw), !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        self.id = canonical
        self.arxivID = raw
        self.title = String(title.prefix(500))
        self.byline = String(byline.prefix(500))
        self.summary = String(summary.prefix(12_000))
        self.publishedAt = publishedAt
        self.source = source
        self.upvotes = upvotes
    }

    static func unique(_ items: [Self], limit: Int = 15) -> [Self] {
        var seen = Set<String>()
        return Array(items.filter { seen.insert($0.id).inserted }.prefix(max(0, min(limit, 15))))
    }
}

struct AlphaXivClient {
    typealias Object = [String: Any]
    private static let endpoint = URL(string: "https://api.alphaxiv.org/mcp/v1")!
    private static let cap = 2_000_000
    private let key: String
    private let transport: HTTPTransport

    init(key: String, transport: HTTPTransport = DirectHTTP()) {
        self.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        self.transport = transport
    }

    func request(to url: URL, body: Data) throws -> URLRequest {
        guard url.absoluteString == Self.endpoint.absoluteString, !key.isEmpty,
              key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw AlphaXivError.unauthorized }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("2025-11-25", forHTTPHeaderField: "MCP-Protocol-Version")
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        return request
    }

    private func rpc(_ method: String, params: Object = [:]) async throws -> Object {
        try Task.checkCancellation()
        let id = UUID().uuidString
        let body = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        let request = try request(to: Self.endpoint, body: body)
        let pair: (Data, HTTPURLResponse)
        do { pair = try await transport.send(request, limit: Self.cap) }
        catch is CancellationError { throw CancellationError() }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch let error as URLError where error.code == .dataLengthExceedsMaximum { throw AlphaXivError.malformed }
        catch { throw AlphaXivError.offline }
        try Task.checkCancellation()
        let (data, response) = pair
        switch response.statusCode {
        case 401, 403: throw AlphaXivError.unauthorized
        case 429: throw AlphaXivError.rateLimited
        case 200: break
        default: throw AlphaXivError.malformed
        }
        guard data.count <= Self.cap else { throw AlphaXivError.malformed }
        return try Self.decode(data, mime: response.mimeType ?? "", id: id)
    }

    static func decode(_ data: Data, mime: String, id: String) throws -> Object {
        func match(_ bytes: Data) throws -> Object? {
            guard let object = (try? JSONSerialization.jsonObject(with: bytes)) as? Object,
                  object["id"] as? String == id else { return nil }
            guard object["jsonrpc"] as? String == "2.0", object["error"] == nil, let result = object["result"] as? Object,
                  result["isError"] as? Bool != true else { throw AlphaXivError.malformed }
            return result
        }
        if mime.lowercased().contains("application/json"), let result = try match(data) { return result }
        if mime.lowercased().contains("text/event-stream"), let stream = String(data: data, encoding: .utf8) {
            let normalized = stream.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            for frame in normalized.components(separatedBy: "\n\n") {
                let fields = frame.split(separator: "\n").compactMap { line -> Substring? in
                    guard line.hasPrefix("data:") else { return nil }
                    let field = line.dropFirst(5)
                    return field.first == " " ? field.dropFirst() : field
                }
                let payload = fields.joined(separator: "\n")
                if !payload.isEmpty, payload != "[DONE]", let result = try match(Data(payload.utf8)) { return result }
            }
        }
        throw AlphaXivError.malformed
    }

    func listTools() async throws -> [String] {
        let result = try await rpc("tools/list")
        guard let tools = result["tools"] as? [Object] else { throw AlphaXivError.malformed }
        let names = tools.compactMap { $0["name"] as? String }
        guard !names.isEmpty else { throw AlphaXivError.malformed }
        return names
    }

    private func call(_ name: String, _ arguments: Object = [:]) async throws -> [Any] {
        let result = try await rpc("tools/call", params: ["name": name, "arguments": arguments])
        var values: [Any] = []
        if let structured = result["structuredContent"] { values.append(structured) }
        for block in result["content"] as? [Object] ?? [] {
            guard block["type"] as? String == "text", let text = block["text"] as? String else { continue }
            if let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) { values.append(json) }
            else { values.append(text) }
        }
        guard !values.isEmpty else { throw AlphaXivError.malformed }
        return values
    }

    func hotFeed(limit: Int = 15) async throws -> [DiscoverItem] {
        try await feed("get_hot_feed", limit: limit)
    }

    func forYouFeed(limit: Int = 15) async throws -> [DiscoverItem] {
        try await feed("get_for_you_feed", limit: limit)
    }

    func discoverPapers(query: String, limit: Int = 15) async throws -> [DiscoverItem] {
        try await feed("discover_papers", ["question": query, "keywords": [query], "difficulty": 3], limit: limit)
    }

    private func feed(_ tool: String, _ arguments: Object = [:], limit: Int) async throws -> [DiscoverItem] {
        let values = try await call(tool, arguments)
        let rows = values.flatMap { Self.items($0) }
        // The feed often contains only ranked IDs. Prefer a complete row from
        // either MCP representation before doing one anonymous metadata lookup.
        var seen = Set<String>()
        let ranked = rows.filter { seen.insert($0.id).inserted }.prefix(max(0, min(limit, 15)))
        var papers = Dictionary(rows.compactMap(\.paper).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let missing = ranked.filter { papers[$0.id] == nil }
        if !missing.isEmpty {
            try Task.checkCancellation()
            do {
                let records = try await DiscoveryAPI(transport: transport).metadata(for: missing.map(\.id))
                for record in records where papers[record.id] == nil { papers[record.id] = record }
            } catch is CancellationError { throw CancellationError() }
            catch let error as URLError where error.code == .cancelled { throw CancellationError() }
            catch { /* An arXiv outage should still leave usable paper links. */ }
            try Task.checkCancellation()
        }
        return ranked.compactMap { row in
            guard let record = papers[row.id] else {
                return DiscoverItem(arxivID: row.raw, title: "arXiv \(row.raw)", source: .alphaXiv)
            }
            if record.source == .alphaXiv { return record }
            return DiscoverItem(arxivID: row.raw, title: record.title, byline: record.byline, summary: record.summary,
                                publishedAt: record.publishedAt, source: .alphaXiv)
        }
    }

    private struct FeedRow {
        let raw: String
        let id: String
        let paper: DiscoverItem?

        init?(_ value: String, title: String? = nil, byline: String = "", summary: String = "",
              date: Date? = nil, votes: Int? = nil) {
            let link: String
            if value.hasPrefix("/abs/") {
                link = "https://arxiv.org" + value
            } else if value.hasPrefix("/overview/") || value.hasPrefix("/pdf/") {
                link = "https://www.alphaxiv.org" + value
            } else {
                link = value
            }
            guard let parsed = try? PaperLink(link), let raw = parsed.arxiv,
                  let id = AlphaXivLink.canonicalID(raw) else { return nil }
            self.raw = raw
            self.id = id
            paper = DiscoverItem(arxivID: raw, title: title ?? "", byline: byline, summary: summary,
                                 publishedAt: date, source: .alphaXiv, upvotes: votes)
        }
    }

    private static func items(_ value: Any, depth: Int = 0) -> [FeedRow] {
        guard depth < 5 else { return [] }
        if let rows = value as? [Any] { return rows.flatMap { items($0, depth: depth + 1) } }
        if let text = value as? String { return textRows(text) }
        guard let row = value as? Object else { return [] }
        for name in ["papers", "results", "data", "items", "feed", "paper"] {
            guard let nested = row[name] else { continue }
            let nestedItems = items(nested, depth: depth + 1)
            if !nestedItems.isEmpty { return nestedItems }
        }
        let title = row["title"] as? String
        let authors = (row["authors"] as? [Any] ?? []).compactMap { ($0 as? String) ?? (($0 as? Object)?["name"] as? String) }
        let byline = row["authors"] as? String ?? authors.joined(separator: ", ")
        let summary = row["abstract"] as? String ?? row["summary"] as? String ?? row["snippet"] as? String ?? ""
        let date = ((row["publishedAt"] ?? row["publication_date"]) as? String).flatMap(DiscoveryAPI.date)
        for name in ["universal_paper_id", "universalPaperId", "arxiv_id", "arxivId", "arxivID", "universalId",
                     "universal_id", "id", "url", "arxiv_url", "link"] {
            if let id = row[name] as? String,
               let item = FeedRow(id, title: title, byline: byline, summary: summary, date: date, votes: row["upvotes"] as? Int) {
                return [item]
            }
        }
        return []
    }

    // Flush wrapped numbered entries at each new result to keep mixed feeds in order.
    private static func textRows(_ text: String) -> [FeedRow] {
        var rows: [FeedRow] = []
        var block = ""
        var separated = false
        func finishBlock() {
            if !block.isEmpty, let row = rankedPaper(block) { rows.append(row) }
            block = ""
        }

        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        for raw in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                separated = true
                continue
            }
            if let prefix = line.prefixMatch(of: #/^\d+\.\s+(?=\[ID=|\*\*)/#) {
                finishBlock()
                block = String(line[prefix.range.upperBound...])
            } else {
                let links = line.matches(of: #/\[([^\[\]\r\n]+)\]\(([^()\s]+)\)/#).compactMap { match in
                    FeedRow(String(match.2), title: String(match.1))
                }
                if !links.isEmpty {
                    finishBlock()
                    rows.append(contentsOf: links)
                } else if !block.isEmpty {
                    if separated && !line.hasPrefix("- ") { finishBlock() }
                    else { block += " " + line }
                }
            }
            separated = false
        }
        finishBlock()
        if rows.isEmpty, let single = FeedRow(text) { return [single] }
        return rows
    }

    private static func rankedPaper(_ block: String) -> FeedRow? {
        guard let title = block.firstMatch(of: #/\*\*(.+?)\*\*/#) else { return nil }
        if let identifier = block.prefixMatch(of: #/^\[ID=([^\]]+)\]/#) {
            let tail = block[title.range.upperBound...]
            let info = tail.firstMatch(of: #/Published\s+(\d{4}-\d\d-\d\d)([^:]*):\s*/#)
            let summary = info.map { String(tail[$0.range.upperBound...]) } ?? ""
            let org = info.flatMap { $0.2.firstMatch(of: #/\bby\s+([^·]+)/#) }
            let byline = org.map { $0.1.trimmingCharacters(in: .whitespaces) } ?? ""
            return FeedRow(String(identifier.1), title: String(title.1), byline: byline, summary: summary,
                           date: info.flatMap { DiscoveryAPI.date(String($0.1)) })
        }
        guard let id = block.firstMatch(of: #/(?i)arxiv\s+id:\s*(\S+)/#) else { return nil }
        let authors = block.firstMatch(of: #/Authors:\s*(.+?)(?:\s+- |$)/#)
        let summary = block.firstMatch(of: #/Abstract:\s*(.*)/#)
        let token = id.1.trimmingCharacters(in: CharacterSet(charactersIn: "`.,;:)"))
        return FeedRow(token, title: String(title.1), byline: authors.map { String($0.1) } ?? "",
                       summary: summary.map { String($0.1) } ?? "")
    }

    func paperContent(arxiv: String) async throws -> Data {
        guard let link = AlphaXivLink.absURL(arxiv) else { throw ImportIssue.invalidLink }
        let values = try await call("get_paper_content", ["url": link.absoluteString, "fullText": false])
        for value in values {
            let fields = value as? Object
            let text = (value as? String) ?? (fields?["markdown"] as? String) ?? (fields?["overview"] as? String)
                ?? (fields?["content"] as? String) ?? (fields?["text"] as? String)
            if let text {
                let data = Data(text.utf8)
                if (try? Intake.validateOverview(data)) != nil { return data }
            }
        }
        throw OverviewIssue.unavailable
    }
}
