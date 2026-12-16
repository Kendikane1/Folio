import Foundation
import CryptoKit
import libxml2

/// An offline snapshot. Never load the source HTML in a web view.
struct Article: Codable {
    static let maxBytes = 8_000_000
    struct Block: Codable {
        enum Kind: String, Codable { case paragraph, heading, quote, list, code, caption }
        var kind: Kind
        var text: String
        var links: [Reference]
    }
    struct Reference: Codable {
        var text: String
        var destination: URL
    }
    var blocks: [Block]
    var figures: [Figure]?
    var imagesRemoved: Bool?

    static func extract(_ data: Data, url: URL) throws -> (Paper, Data) {
        let (paper, body, _) = try parse(data, url: url)
        return (paper, try JSONEncoder().encode(body))
    }

    static func prepare(_ data: Data, url: URL) async throws -> (Paper, Data) {
        var (paper, body, candidates) = try parse(data, url: url)
        body.figures = try await ArticleArt.resolve(candidates, source: url)
        return (paper, try JSONEncoder().encode(body))
    }

    private static func withDOM<T>(_ data: Data, read: (xmlNodePtr) throws -> T) throws -> T {
        let options = HTML_PARSE_RECOVER.rawValue | HTML_PARSE_NONET.rawValue |
                      HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue
        let doc = data.withUnsafeBytes { bytes in
            htmlReadMemory(bytes.baseAddress?.assumingMemoryBound(to: CChar.self), Int32(data.count),
                           nil, "UTF-8", Int32(options))
        }
        guard let doc else { throw ImportIssue.article }
        defer { xmlFreeDoc(doc) }
        guard let root = xmlDocGetRootElement(doc) else { throw ImportIssue.article }
        return try read(root)
    }

    static func localHTML(_ data: Data) throws -> [Block] {
        try withDOM(data) { root in
            let parser = ArticleParser(source: nil)
            try parser.scan(root)
            return try parser.read().blocks
        }
    }

    private static func parse(_ data: Data, url: URL) throws -> (Paper, Article, [ArticleArt]) {
        guard (1...maxBytes).contains(data.count), url.scheme == "https", let host = url.host,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw ImportIssue.article }
        parts.fragment = nil
        let source = parts.url ?? url
        let parser = ArticleParser(source: source)
        let body = try withDOM(data) { root in
            try parser.scan(root)
            return try parser.read()
        }
        let words = body.blocks.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
        let site = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        let title = [parser.heading, parser.social, parser.title, site].first { !$0.isEmpty } ?? site
        let byline = parser.author.isEmpty ? site : "\(parser.author.prefix(160)) · \(site)"
        let key = "article:" + Data(SHA256.hash(data: Data(source.absoluteString.utf8))).base64EncodedString()
        var paper = Paper(title: String(title.prefix(500)), byline: byline, hash: key, count: body.blocks.count)
        paper.source = source
        paper.minutes = max(1, (words + 219) / 220)
        return (paper, body, parser.art)
    }
}

private final class ArticleParser {
    typealias Node = xmlNodePtr
    let source: URL?
    var heading = "", social = "", title = "", author = ""
    var body: Node?, main: Node?, content: Node?
    var articles: [Node] = []
    var nodes = 0
    var art: [ArticleArt] = []
    var figureURL: URL?
    var blocks: [Article.Block] = []
    private let skip: Set<String> = ["script","style","noscript","template","svg","canvas","nav","aside",
        "footer","form","button","input","textarea","select","iframe","audio","video","object","embed","dialog"]
    private let noise = try! NSRegularExpression(pattern:
        #"(?i)(?:^|[ _-])(comments?|related|sidebar|newsletter|subscribe|share|sharing|social|footer|cookie|advertisement|promo|breadcrumb|navigation|anim-stage|anim-bar|eq-narrow)(?:$|[ _-])"#)

    init(source: URL?) { self.source = source }

    func name(_ node: Node) -> String { String(cString: node.pointee.name) }
    func prop(_ node: Node, _ key: String) -> String? {
        guard let value = xmlGetProp(node, key) else { return nil }
        defer { xmlFree(value) }
        return String(cString: value)
    }
    func ignored(_ node: Node) -> Bool {
        if skip.contains(name(node)) || prop(node, "hidden") != nil || prop(node, "aria-hidden") == "true" { return true }
        let labels = [prop(node, "class"), prop(node, "id"), prop(node, "role")].compactMap { $0 }.joined(separator: " ")
        return noise.firstMatch(in: labels, range: NSRange(labels.startIndex..., in: labels)) != nil
    }
    func children(_ node: Node, _ visit: (Node) throws -> Void) rethrows {
        var child = node.pointee.children
        while let current = child {
            try visit(current)
            child = current.pointee.next
        }
    }
    func plain(_ node: Node) -> String {
        guard let text = xmlNodeGetContent(node) else { return "" }
        defer { xmlFree(text) }
        return String(cString: text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    func scan(_ node: Node) throws {
        guard node.pointee.type == XML_ELEMENT_NODE, !ignored(node) else { return }
        nodes += 1
        guard nodes < 80_000 else { throw ImportIssue.article }
        if nodes % 256 == 0 { try Task.checkCancellation() }
        switch name(node) {
        case "body": body = node
        case "article": if articles.count < 12 { articles.append(node) }
        case "main": main = node
        case "h1": if heading.isEmpty { heading = plain(node) }
        case "title": if title.isEmpty { title = plain(node) }
        case "meta":
            let key = prop(node, "property") ?? prop(node, "name")
            let value = prop(node, "content")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if key == "og:title" { social = value }
            if key == "author" { author = value }
        default:
            if prop(node, "role") == "main" { main = node }
            if prop(node, "itemprop") == "articleBody" { content = node }
            if prop(node, "rel") == "author" && author.isEmpty { author = plain(node) }
        }
        try children(node, scan)
    }
    func read() throws -> Article {
        guard let root = content ?? articles.max(by: { plain($0).count < plain($1).count }) ?? main ?? body else {
            throw ImportIssue.article
        }
        try collect(root)
        if source == nil { return Article(blocks: blocks) }
        let originalCount = blocks.count
        if let i = blocks.firstIndex(where: { $0.kind == .heading && $0.text == heading }), i < 4 {
            blocks.removeFirst(i + 1)
        }
        if let first = blocks.first, first.text.count < 160, first.links.count > 1,
           first.text.replacingOccurrences(of: ", ", with: "") == first.links.map(\.text).joined() {
            if author.isEmpty { author = first.text }
            blocks.removeFirst()
        }
        if let first = blocks.first, !author.isEmpty && first.text == author { blocks.removeFirst() }
        let prose = blocks.filter { [.paragraph, .quote, .list].contains($0.kind) }
        guard prose.reduce(0, { $0 + $1.text.count }) >= 120, blocks.count <= 2500 else { throw ImportIssue.article }
        let removed = originalCount - blocks.count
        art = art.filter { $0.anchor >= removed }
        for i in art.indices { art[i].anchor -= removed }
        return Article(blocks: blocks)
    }
    /// Prefer a publisher's TeX annotation over flattened MathML or the
    /// duplicate visual layer in a KaTeX fragment. Never run page scripts.
    private func equation(_ node: Node) -> String? {
        let tag = name(node)
        guard ["script", "math", "span", "div"].contains(tag),
              prop(node, "hidden") == nil, prop(node, "aria-hidden") != "true" else { return nil }
        let classes = (prop(node, "class") ?? "").split(separator: " ")
        var display = prop(node, "display") == "block" || classes.contains("katex-display")
        let source: String?
        if tag == "script", let type = prop(node, "type")?.lowercased(),
           type.split(separator: ";").first == "math/tex" {
            display = type.contains("display")
            source = plain(node)
        } else if tag == "math" || classes.contains("katex") || classes.contains("katex-display") {
            func annotation(_ element: Node) -> String? {
                if name(element) == "annotation", prop(element, "encoding")?.lowercased() == "application/x-tex" {
                    return plain(element)
                }
                var found: String?
                children(element) { child in
                    if found == nil, child.pointee.type == XML_ELEMENT_NODE { found = annotation(child) }
                }
                return found
            }
            source = prop(node, "alttext") ?? annotation(node)
        } else { return nil }
        guard let source, !source.isEmpty, source.utf8.count <= 4096 else { return nil }
        return display ? "\\[" + source + "\\]" : "\\(" + source + "\\)"
    }

    func collect(_ node: Node) throws {
        guard node.pointee.type == XML_ELEMENT_NODE else { return }
        if let math = equation(node) {
            guard blocks.count < 2500 else { throw ImportIssue.article }
            blocks.append(.init(kind: .paragraph, text: math, links: []))
            return
        }
        guard !picture(node), !ignored(node) else { return }
        try Task.checkCancellation()
        if name(node) == "figure", let source {
            let previous = figureURL
            var parts = URLComponents(url: source, resolvingAgainstBaseURL: false)
            parts?.fragment = prop(node, "id")
            figureURL = parts?.url ?? source
            let start = art.count
            let first = blocks.count
            try children(node, collect)
            if let caption = blocks[first...].first(where: { $0.kind == .caption }) {
                for i in start..<art.count { art[i].caption = caption.text }
            }
            figureURL = previous
            return
        }
        let kind: Article.Block.Kind
        switch name(node) {
        case "h1","h2","h3","h4","h5","h6": kind = .heading
        case "p": kind = .paragraph
        case "tr" where source == nil: kind = .paragraph
        case "li": kind = .list
        case "pre": kind = .code
        case "blockquote": kind = .quote
        case "figcaption": kind = .caption
        default:
            var hasText = false
            var hasBlocks = false
            children(node) { child in
                if child.pointee.type == XML_TEXT_NODE, !plain(child).isEmpty { hasText = true }
                if child.pointee.type == XML_ELEMENT_NODE,
                   ["div","p","li","ol","ul","section","blockquote","pre","figure","h1","h2","h3","article"].contains(name(child)) {
                    hasBlocks = true
                }
            }
            guard name(node) == "div", hasText, !hasBlocks else { try children(node, collect); return }
            kind = .paragraph
        }
        var text = ""
        var links: [Article.Reference] = []
        func append(_ item: Node) {
            if item.pointee.type == XML_TEXT_NODE, let value = item.pointee.content {
                text += String(cString: value)
                return
            }
            guard item.pointee.type == XML_ELEMENT_NODE else { return }
            if kind != .code, let math = equation(item) { text += math; return }
            guard !picture(item), !ignored(item) else { return }
            let tag = name(item)
            if source == nil, (tag == "td" || tag == "th"), !text.isEmpty { text += " · " }
            if tag == "br" || tag == "p" || tag == "li" { text += "\n" }
            if tag == "a", let path = prop(item, "href"), !path.hasPrefix("#"),
               let dest = URL(string: path, relativeTo: source)?.absoluteURL, dest.scheme == "https",
               dest.host != nil, dest.user == nil, dest.password == nil, links.count < 32 {
                let label = plain(item)
                if !label.isEmpty { links.append(.init(text: label, destination: dest)) }
            }
            children(item, append)
            if prop(item, "class") == "num" { text += "  " }
        }
        append(node)
        text = kind == .code ? text.trimmingCharacters(in: .newlines) : text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty else { return }
        guard text.utf8.count < 150_000, blocks.count < 2500 else { throw ImportIssue.article }
        blocks.append(.init(kind: kind, text: text, links: links))
    }
}

private extension ArticleParser {
    func picture(_ node: Node) -> Bool {
        let tag = name(node)
        let stage = prop(node, "class")?.split(separator: " ").contains("anim-stage") == true
        guard ["img", "svg", "video", "canvas"].contains(tag) || stage else { return false }
        guard let source, art.count < 40, prop(node, "aria-hidden") != "true", prop(node, "hidden") == nil else { return true }
        if stage { children(node) { if $0.pointee.type == XML_ELEMENT_NODE { _ = picture($0) } }; return true }
        for key in ["width", "height"] {
            if let value = prop(node, key), let length = Int(value), length < 48 { return true }
        }
        let alt = prop(node, "alt") ?? prop(node, "aria-label") ?? ""
        var item = ArticleArt(anchor: blocks.count, alt: String(alt.prefix(800)), link: figureURL ?? source)
        if tag == "svg" {
            item.vector = VectorDrawing(node)
            if item.vector == nil && figureURL == nil { return true }
        } else {
            let path = prop(node, "data-src") ?? prop(node, "poster") ?? prop(node, "src")
                ?? prop(node, "srcset")?.split(separator: ",").first?.split(separator: " ").first.map(String.init)
            if let path, !path.isEmpty, tag != "video" || prop(node, "poster") != nil,
               let url = URL(string: path, relativeTo: source)?.absoluteURL, ArticleArt.allowed(url, from: source) {
                item.remote = url
            } else if figureURL == nil { return true }
        }
        art.append(item)
        return true
    }
}
