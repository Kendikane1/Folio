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
        var styles: [InlineStyle]?
    }
    struct InlineStyle: Codable {
        let offset: Int
        let length: Int
        let style: String
        var intent: InlinePresentationIntent? {
            switch style.lowercased() {
            case "bold": return .stronglyEmphasized
            case "italic": return .emphasized
            case "code": return .code
            default: return nil
            }
        }
    }
    struct Reference: Codable {
        var text: String
        var destination: URL
        var utf16Offset: Int?
    }

    // DraftJS counts UTF-16 units. Reject boundaries that Foundation would round.
    static func textRange(offset: Int, length: Int, in text: String) -> Range<String.Index>? {
        let units = text.utf16
        guard offset >= 0, length > 0,
              let start = units.index(units.startIndex, offsetBy: offset, limitedBy: units.endIndex),
              let end = units.index(start, offsetBy: length, limitedBy: units.endIndex),
              let lower = start.samePosition(in: text), let upper = end.samePosition(in: text) else { return nil }
        return lower..<upper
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
        // A saved single chapter can have highlights at unrelated block indices.
        // Keep it intact when the same link now imports a complete book.
        let prefix = parser.isBook ? "article:book:" : "article:"
        let key = prefix + Data(SHA256.hash(data: Data(source.absoluteString.utf8))).base64EncodedString()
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
    var chapters: [Node] = []
    var isBook = false
    var nodes = 0
    var art: [ArticleArt] = []
    var figureURL: URL?
    var blocks: [Article.Block] = []
    private let skip: Set<String> = ["script","style","noscript","template","svg","canvas","nav","aside",
        "footer","form","button","input","textarea","select","iframe","audio","video","object","embed","dialog"]
    // Layout flags such as no-sidebar and has-comments describe the container.
    private let noise = try! NSRegularExpression(pattern:
        #"(?i)(?:^|[\s_-])(?<!\bno-)(?<!\bwithout-)(?<!\bwith-)(?<!\bhas-)(comments?|related|sidebar|newsletter|subscribe|share|sharing|social|footer|cookie|advertisement|promo|breadcrumb|navigation|navbox|anim-stage|anim-bar|eq-narrow)(?!-enabled\b)(?:$|[\s_-])"#)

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
        case "header":
            if let article = node.pointee.parent, article.pointee.type == XML_ELEMENT_NODE, name(article) == "article" {
                children(node) { label in
                    guard label.pointee.type == XML_ELEMENT_NODE,
                          prop(label, "class")?.split(separator: " ").contains("chapter-label") == true,
                          !ignored(label), chapters.last != article else { return }
                    chapters.append(article)
                }
            }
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
        // A feed can also have sibling articles. Only join explicitly labelled chapters.
        if content == nil, chapters.count > 1,
           chapters.allSatisfy({ $0.pointee.parent == chapters[0].pointee.parent }) {
            isBook = true
            for chapter in chapters { try collect(chapter) }
        } else if let root = content ?? articles.max(by: { plain($0).count < plain($1).count }) ?? main ?? body {
            try collect(root)
        } else { throw ImportIssue.article }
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
        let prose = blocks.filter { [.paragraph, .quote, .list].contains($0.kind) }.reduce(0) { $0 + $1.text.count }
        if prose < 120 {
            let code = blocks.filter { $0.kind == .code }.reduce(0) { $0 + $1.text.count }
            guard prose >= 40, prose + code >= 160 else { throw ImportIssue.article }
        }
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
            if let tex = prop(node, "alttext") ?? annotation(node) {
                source = tex
            } else if tag == "math", let value = prop(node, "data-mw"), value.utf8.count <= 16_384,
                      let data = try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any],
                      let body = data["body"] as? [String: Any] {
                source = body["extsrc"] as? String
                if let attrs = data["attrs"] as? [String: Any], attrs["display"] as? String == "block" {
                    display = true
                }
            } else { return nil }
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
        case "tr": kind = .paragraph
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
                   ["div","p","li","ol","ul","table","section","blockquote","pre","figure","h1","h2","h3","article"].contains(name(child)) {
                    hasBlocks = true
                }
            }
            guard name(node) == "div", hasText, !hasBlocks else { try children(node, collect); return }
            kind = .paragraph
        }
        var text = ""
        var links: [Article.Reference] = []
        let row = name(node) == "tr"
        var cells: [String] = []
        var afterBreak = false
        func endCell() {
            let cell = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !cell.isEmpty { cells.append(cell) }
            text = ""
            afterBreak = false
        }
        func flush() throws {
            if row {
                endCell()
                text = cells.joined(separator: " · ")
                cells.removeAll()
            } else {
                text = kind == .code ? text.trimmingCharacters(in: .newlines) :
                    text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            }
            if !text.isEmpty {
                guard text.utf8.count < 150_000, blocks.count < 2500 else { throw ImportIssue.article }
                blocks.append(.init(kind: kind, text: text, links: links))
            }
            text = ""
            links = []
        }
        func append(_ item: Node) throws {
            if item.pointee.type == XML_TEXT_NODE, let value = item.pointee.content {
                let fragment = String(cString: value)
                if afterBreak && fragment.contains(where: { !$0.isWhitespace }) { afterBreak = false }
                text += fragment
                return
            }
            guard item.pointee.type == XML_ELEMENT_NODE else { return }
            if kind != .code, let math = equation(item) { afterBreak = false; text += math; return }
            guard !picture(item), !ignored(item) else { return }
            let tag = name(item)
            // Preserve nested layout rows and paragraph breaks in older essays.
            if row {
                if tag == "tr", item != node { try flush() }
                if tag == "td" || tag == "th" { endCell() }
                if tag == "br" {
                    if afterBreak { try flush() }
                    afterBreak = true
                }
            }
            if tag == "br" || tag == "p" || tag == "li" { text += "\n" }
            if isBook, tag == "a", prop(item, "href")?.hasPrefix("#fn-") == true,
               prop(item, "class")?.split(separator: " ").contains("footnote") == true { return }
            if tag == "a", let path = prop(item, "href"), !path.hasPrefix("#"),
               let dest = URL(string: path, relativeTo: source)?.absoluteURL, dest.scheme == "https",
               dest.host != nil, dest.user == nil, dest.password == nil, links.count < 32 {
                let label = plain(item)
                if !label.isEmpty { links.append(.init(text: label, destination: dest)) }
            }
            try children(item, append)
            if row, tag == "tr", item != node { try flush() }
            if prop(item, "class") == "num" { text += "  " }
        }
        try append(node)
        try flush()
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
