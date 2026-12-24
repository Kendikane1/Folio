import Foundation
import UniformTypeIdentifiers

struct Bookmark: Codable, Equatable {
    var id: UUID
    var title: String
    var byline: String
    var page: Int
    var count: Int
    var queued: Bool
    var articleProgress: Double?
    var minutes: Int?
    var fraction: Double { articleProgress ?? Double(page) / Double(max(count, 1)) }
    var percent: String { fraction.formatted(.percent.precision(.fractionLength(0))) }
    var summary: String {
        if articleProgress == 1 && !queued { return "End of article" }
        if let minutes { return queued ? "\(minutes) min read" : "\(max(1, Int(ceil((1 - fraction) * Double(minutes))))) min left" }
        return queued ? "\(count) pages" : "Page \(page) of \(count)"
    }
    var compactProgress: String {
        if articleProgress != nil { return queued ? summary : percent + " read" }
        return queued ? "Start reading" : summary
    }
    static let example = Bookmark(id: UUID(), title: "Attention Is All You Need", byline: "Vaswani et al. · 2017", page: 6, count: 15, queued: false)
}

enum Bridge {
    static var group: URL? {
        #if os(iOS)
        guard let id = Bundle.main.object(forInfoDictionaryKey: "FolioGroup") as? String, !id.isEmpty else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id)
        #else
        return nil
        #endif
    }
    static func snapshot(at root: URL?) -> Bookmark? {
        guard let url = root?.appendingPathComponent("current.json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Bookmark?.self, from: data)
    }
    static func publish(_ item: Bookmark?, at root: URL) throws {
        try JSONEncoder().encode(item).write(to: root.appendingPathComponent("current.json"), options: .atomic)
    }
    static func inbox(_ root: URL) throws -> URL {
        let dir = root.appendingPathComponent("Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    // A cached widget can outlive its paper. Resolve the current paper at tap time.
    static let resumeURL = URL(string: "folio-reader://resume")!
    static let widgetKind = "FolioReading"
}

enum ImportIssue: LocalizedError {
    case article, standaloneXArticle, invalidLink, invalidPDF, locked, tooLarge, server(Int), group, storage
    var errorDescription: String? {
        switch self {
        case .article: return "Folio couldn’t find readable article text. Try a public article URL or save the page as a PDF."
        case .standaloneXArticle: return "Open the original post on X and choose Share → Copy Link. Paste the post link containing /status/ instead of the article link."
        case .invalidLink: return "Paste an HTTPS article or PDF link, or an arXiv ID."
        case .invalidPDF: return "This isn’t a readable PDF. If the site requires a login, save the PDF to Files and import it from there."
        case .locked: return "This PDF is password protected. Import an unlocked copy."
        case .tooLarge: return "The import limit is 100 MB for a PDF and 8 MB for a web page."
        case .server(let code): return "The site returned error \(code). Check the link or import a saved copy."
        case .group: return "Shared storage is unavailable. Check the App Group configuration in Xcode."
        case .storage: return "Folio couldn’t read the library. Existing files have been preserved."
        }
    }
}

enum AlphaXivLink {
    static let pattern = #"^(?:[0-9]{4}\.[0-9]{4,5}|[A-Za-z][A-Za-z.\-]*/[0-9]{7})(?:v[1-9][0-9]*)?$"#

    static func canonicalID(_ raw: String) -> String? {
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id.range(of: pattern, options: .regularExpression) != nil else { return nil }
        return id.replacingOccurrences(of: #"v\d+$"#, with: "", options: .regularExpression)
    }

    static func absURL(_ arxiv: String) -> URL? {
        canonicalID(arxiv).flatMap { URL(string: "https://www.alphaxiv.org/abs/\($0)") }
    }
    static func overviewURL(_ arxiv: String) -> URL? {
        canonicalID(arxiv).flatMap { URL(string: "https://www.alphaxiv.org/overview/\($0)") }
    }
    static func overviewMarkdownURL(_ arxiv: String) -> URL? {
        overviewURL(arxiv)?.appendingPathExtension("md")
    }
}

struct PaperLink: Equatable {
    let pdf: URL
    let arxiv: String?
    var abstractURL: URL? { arxiv.flatMap { URL(string: "https://arxiv.org/abs/\($0)") } }

    init(_ raw: String) throws {
        let input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = AlphaXivLink.pattern
        var candidate = input.replacingOccurrences(of: #"(?i)^arxiv:\s*"#, with: "", options: .regularExpression)
        if candidate.range(of: pattern, options: .regularExpression) == nil {
            var source = input
            if input.hasPrefix("arxiv.org/") { source = "https://" + source }
            guard let url = URL(string: source), let host = url.host?.lowercased(), !host.isEmpty,
                  url.user == nil, url.password == nil, ["https","http"].contains(url.scheme?.lowercased() ?? "") else { throw ImportIssue.invalidLink }
            if PhotoPost.isStandaloneArticle(url) { throw ImportIssue.standaloneXArticle }
            if ["alphaxiv.org", "www.alphaxiv.org"].contains(host) {
                guard url.scheme?.lowercased() == "https", url.port == nil || url.port == 443 else { throw ImportIssue.invalidLink }
                var path = url.pathComponents.dropFirst()
                let route = path.first?.lowercased()
                if ["abs", "pdf", "overview"].contains(route ?? "") { path = path.dropFirst() }
                candidate = path.joined(separator: "/")
                if route == "pdf", candidate.lowercased().hasSuffix(".pdf") { candidate.removeLast(4) }
                if route == "overview", candidate.lowercased().hasSuffix(".md") { candidate.removeLast(3) }
            } else if host.contains("alphaxiv") && !host.hasSuffix(".alphaxiv.org") {
                throw ImportIssue.invalidLink
            } else if ["arxiv.org","www.arxiv.org","export.arxiv.org"].contains(host) {
                let path = url.pathComponents.dropFirst()
                guard let first = path.first, ["pdf","abs","html"].contains(first) else { throw ImportIssue.invalidLink }
                candidate = path.dropFirst().joined(separator: "/").replacingOccurrences(of: #"\.pdf$"#, with: "", options: .regularExpression)
            } else {
                guard url.scheme?.lowercased() == "https" else { throw ImportIssue.invalidLink }
                self.pdf = url
                self.arxiv = nil
                return
            }
        }
        guard candidate.range(of: pattern, options: .regularExpression) != nil,
              let url = URL(string: "https://arxiv.org/pdf/\(candidate)") else { throw ImportIssue.invalidLink }
        pdf = url
        arxiv = candidate
    }
}

enum Transfer {
    static let maxBytes = 100_000_000
    static func read(_ url: URL) throws -> Data {
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard info.isRegularFile == true else { throw ImportIssue.invalidPDF }
        guard (info.fileSize ?? 0) <= maxBytes else { throw ImportIssue.tooLarge }
        let data = try Data(contentsOf: url)
        guard data.count <= maxBytes else { throw ImportIssue.tooLarge }
        guard data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil else { throw ImportIssue.invalidPDF }
        return data
    }
    static func stage(_ data: Data, file: Bool, in root: URL) throws {
        let folder = try Bridge.inbox(root)
        try data.write(to: folder.appendingPathComponent(UUID().uuidString + (file ? ".pdf" : ".link")), options: .atomic)
    }
}

enum DocumentFormat: String, Codable {
    case folioscan, md, markdown, txt, log, json, jsonl, yaml, yml, html, htm

    var label: String {
        switch self {
        case .folioscan: return "Image document"
        case .md, .markdown: return "Markdown"
        case .txt: return "Plain text"
        case .html, .htm: return "HTML"
        case .yaml, .yml: return "YAML"
        default: return rawValue.uppercased()
        }
    }

    static var pickerTypes: [UTType] {
        [.plainText, .json, .yaml, .html] + ["md", "markdown", "log", "jsonl", "yml"].compactMap {
            UTType(filenameExtension: $0)
        }
    }
}

enum DocumentIssue: LocalizedError {
    case type, size, encoding, empty, complex
    var errorDescription: String? {
        switch self {
        case .type: return "Choose a Markdown, HTML, TXT, JSON, JSONL, YAML or log file."
        case .size: return "Select a document up to 512 KB."
        case .encoding: return "Save this document as UTF-8 text and try again."
        case .empty: return "This document has no readable text."
        case .complex: return "This document has too many sections. Try a shorter excerpt."
        }
    }
}

struct SharedDocument: Codable {
    static let limit = 512_000
    let name: String
    let format: DocumentFormat
    let data: Data

    static func read(_ url: URL) throws -> Self {
        guard let format = DocumentFormat(rawValue: url.pathExtension.lowercased()), format != .folioscan else { throw DocumentIssue.type }
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard info.isRegularFile == true else { throw DocumentIssue.type }
        guard (info.fileSize ?? 0) <= limit else { throw DocumentIssue.size }
        let data = try Data(contentsOf: url)
        guard data.count <= limit else { throw DocumentIssue.size }
        guard !data.contains(0), String(data: data, encoding: .utf8) != nil else { throw DocumentIssue.encoding }
        return Self(name: url.lastPathComponent, format: format, data: data)
    }

    func stage(in root: URL) throws {
        let url = try Bridge.inbox(root).appendingPathComponent(UUID().uuidString + ".document")
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

enum PageIssue: LocalizedError {
    case unavailable, unreadable, limit
    static let maxPages = 20
    static let maxFile = 24_000_000
    var errorDescription: String? {
        switch self {
        case .unavailable: return "Couldn’t retrieve a public X article or complete photo set. Copy the original post link, paste the text, or choose saved photos in Documents."
        case .unreadable: return "A page could not be read. Check the images or try saving the pages to Photos."
        case .limit: return "Choose 1–20 images, up to 24 MB each and 100 MB total."
        }
    }
}

/// Only accept a complete post URL. Leave prose containing a link as Markdown.
struct PhotoPost {
    let url: URL
    let id: String
    private static func isPublicURL(_ input: URL) -> Bool {
        input.scheme?.lowercased() == "https" && input.port == nil && input.user == nil && input.password == nil &&
        ["x.com", "www.x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com"].contains(input.host?.lowercased() ?? "")
    }
    static func isStandaloneArticle(_ url: URL) -> Bool {
        isPublicURL(url) && url.path.wholeMatch(of: #/\/i\/article\/[0-9]{1,22}\/?/#) != nil
    }
    static func postURL(_ text: String) -> URL? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.contains(where: \.isWhitespace), let url = URL(string: value), isPublicURL(url) else { return nil }
        return url
    }
    init?(_ text: String) {
        guard let input = Self.postURL(text),
              let match = input.path.wholeMatch(of: #/\/([a-zA-Z0-9_]{1,15}|i\/web)\/status\/([0-9]{1,22})(?:\/photo\/[0-9]+|\/article)?\/?/#),
              let canonical = URL(string: "https://x.com/\(match.1)/status/\(match.2)") else { return nil }
        id = String(match.2)
        url = canonical
    }
}

struct DiscoverPick: Codable, Equatable, Identifiable {
    let id: String
    let arxivID: String
    let title: String
    let byline: String
    let source: String
}

struct DiscoverSnapshot: Codable, Equatable {
    let updatedAt: Date
    let picks: [DiscoverPick]

    init(updatedAt: Date, picks: [DiscoverPick]) {
        self.updatedAt = updatedAt
        self.picks = Array(picks.prefix(3))
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(updatedAt: try values.decode(Date.self, forKey: .updatedAt),
                  picks: try values.decode([DiscoverPick].self, forKey: .picks))
    }

    static let example = DiscoverSnapshot(updatedAt: Date(), picks: [
        DiscoverPick(id: "1706.03762", arxivID: "1706.03762", title: "Attention Is All You Need",
                     byline: "Vaswani et al.", source: "arXiv"),
        DiscoverPick(id: "2405.07987", arxivID: "2405.07987", title: "The Platonic Representation Hypothesis",
                     byline: "Huh et al.", source: "arXiv"),
        DiscoverPick(id: "1512.03385", arxivID: "1512.03385", title: "Deep Residual Learning for Image Recognition",
                     byline: "He et al.", source: "arXiv")
    ])
}

extension Bridge {
    static let discoverWidgetKind = "FolioDiscover"
    static let discoverURL = URL(string: "folio-reader://discover")!

    static func discoverURL(for arxivID: String) -> URL? {
        guard let id = AlphaXivLink.canonicalID(arxivID),
              let encoded = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: ".-"))) else { return nil }
        return URL(string: discoverURL.absoluteString + "/" + encoded)
    }

    enum WidgetRoute: Equatable {
        case resume, discover(String?)

        var opensDiscover: Bool {
            if case .discover = self { return true }
            return false
        }
    }

    static func widgetRoute(_ url: URL) -> WidgetRoute? {
        if url == resumeURL { return .resume }
        guard url.scheme == discoverURL.scheme, url.host == discoverURL.host,
              url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil else { return nil }
        let path = url.path(percentEncoded: false)
        if path.isEmpty || path == "/" { return .discover(nil) }
        guard path.hasPrefix("/"), let id = AlphaXivLink.canonicalID(String(path.dropFirst())) else { return nil }
        return .discover(id)
    }

    static func discoverSnapshot(at group: URL?) -> DiscoverSnapshot? {
        guard let file = group?.appendingPathComponent("discover.json"),
              let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(DiscoverSnapshot.self, from: data)
    }

    static func publishDiscover(_ snapshot: DiscoverSnapshot?, at group: URL?) throws {
        guard let file = group?.appendingPathComponent("discover.json") else { return }
        if let snapshot {
            try JSONEncoder().encode(snapshot).write(to: file, options: .atomic)
        } else {
            do { try FileManager.default.removeItem(at: file) }
            catch let error as CocoaError where error.code == .fileNoSuchFile { return }
        }
    }
}
