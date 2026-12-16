import Foundation
import CryptoKit

/// The original bytes stay on disk. Rebuild the presentation locally on open.
/// No web view, remote images, linked files or executable code.
struct DocumentText {
    static let limit = SharedDocument.limit
    struct Style {
        var text = AttributedString()
        var level = 0
        var marker = ""
        var depth = 0
        var divider = false
        var fenceLanguage: String?
        var equations: [MathSource.EquationLine] = []
        var table: [[AttributedString]] = []
    }
    var blocks: [Article.Block] = []
    var styles: [Style] = []

    // Reuse the parsed value across import, opening and a quick return to the
    // same document. The content digest invalidates edited files automatically.
    private final class Entry {
        let value: DocumentText
        init(_ value: DocumentText) { self.value = value }
    }
    private static let recent: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 3
        cache.totalCostLimit = 600_000
        return cache
    }()

    static func key(_ data: Data, format: DocumentFormat) -> String {
        "document:" + format.rawValue + ":" + Data(SHA256.hash(data: data)).base64EncodedString()
    }

    static func read(_ data: Data, format: DocumentFormat) throws -> DocumentText {
        let id = key(data, format: format) as NSString
        if let hit = recent.object(forKey: id) { return hit.value }
        let value = try DocumentText(data, format: format)
        recent.setObject(Entry(value), forKey: id, cost: data.count)
        return value
    }

    static func load(_ url: URL) throws -> (Paper, Data) {
        try prepare(SharedDocument.read(url))
    }

    static func prepare(_ file: SharedDocument) throws -> (Paper, Data) {
        let format = file.format
        let data = file.data
        let body = try read(data, format: format)
        let name = (file.name as NSString).deletingPathExtension
        let title = body.styles.first?.level == 1 ? body.blocks[0].text : name
        let words = body.blocks.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
        let key = key(data, format: format)
        var paper = Paper(title: String(title.prefix(500)), byline: file.name,
                          hash: key, count: body.blocks.count)
        paper.document = format
        paper.minutes = max(1, (words + 219) / 220)
        return (paper, data)
    }

    init(_ data: Data, format: DocumentFormat) throws {
        guard format != .folioscan else { throw DocumentIssue.type }
        guard data.count <= Self.limit else { throw DocumentIssue.size }
        guard var source = String(data: data, encoding: .utf8), !source.contains("\0") else { throw DocumentIssue.encoding }
        if source.first == "\u{feff}" { source.removeFirst() }
        source = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw DocumentIssue.empty }
        switch format {
        case .md, .markdown:
            try markdown(source)
        case .html, .htm:
            blocks = try Article.localHTML(data)
            styles = blocks.enumerated().map { index, block in
                Style(text: block.attributed, level: block.kind == .heading ? (index == 0 ? 1 : 2) : 0,
                      marker: block.kind == .list ? "•" : "")
            }
        case .txt:
            for text in source.components(separatedBy: "\n\n") where !text.isEmpty {
                try append(.paragraph, Style(text: AttributedString(text)))
            }
        default:
            // Keep IDs, indentation, numeric precision and key order exactly as supplied.
            let lines = source.components(separatedBy: "\n")
            for i in stride(from: 0, to: lines.count, by: 40) {
                try append(.code, Style(text: AttributedString(lines[i..<min(i + 40, lines.count)].joined(separator: "\n"))))
            }
        }
        guard !blocks.isEmpty else { throw DocumentIssue.empty }
    }

    private mutating func append(_ kind: Article.Block.Kind, _ style: Style) throws {
        let text = style.table.isEmpty ? String(style.text.characters) :
            style.table.map { $0.map { String($0.characters) }.joined(separator: "\t") }.joined(separator: "\n")
        guard !text.isEmpty else { return }
        guard blocks.count < 2500 else { throw DocumentIssue.complex }
        blocks.append(.init(kind: kind, text: text, links: []))
        var presentation = style
        if kind == .code, let language = style.fenceLanguage {
            presentation.equations = MathSource.fence(text, language: language)
        }
        styles.append(presentation)
    }

    private mutating func markdown(_ source: String) throws {
        let shield = MathSource.Shield(source)
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible)
        let parsed = try AttributedString(markdown: shield.markdown, options: options)
        // One intent may span many inline runs. Keep an entire table
        // together so each cell remains aligned with its column.
        var previous: Int?
        var kind: Article.Block.Kind = .paragraph
        var style = Style()
        for run in parsed.runs {
            try Task.checkCancellation()
            let path = run.presentationIntent?.components ?? []
            let key = path.first(where: { if case .table = $0.kind { return true }; return false })?.identity
                ?? path.first?.identity ?? 0
            if previous != key {
                if previous != nil { try append(kind, style) }
                previous = key
                style = Style()
                kind = .paragraph
                for intent in path {
                    switch intent.kind {
                    case .header(let level): kind = .heading; style.level = level
                    case .codeBlock(let language): kind = .code; style.fenceLanguage = language ?? ""
                    case .blockQuote: if kind == .paragraph { kind = .quote }
                    case .thematicBreak: style.divider = true
                    case .listItem(let number):
                        if style.depth == 0 {
                            if kind == .paragraph { kind = .list }
                            style.marker = "\(number)."
                        }
                        style.depth += 1
                    case .unorderedList: if style.depth == 1 { style.marker = "•" }
                    default: break
                    }
                }
            }
            var fragment = shield.restore(String(parsed[run.range].characters))
            fragment.inlinePresentationIntent = kind == .code ? .code : run.inlinePresentationIntent
            if let target = run.link, let url = URL(string: String(shield.restore(target.absoluteString).characters)),
               url.scheme == "https", url.host != nil, url.user == nil, url.password == nil {
                fragment.link = url
            }
            var row: Int?, column = 0
            for intent in path {
                switch intent.kind {
                case .tableCell(let index): column = index
                case .tableHeaderRow: row = 0
                case .tableRow(let index): row = index
                default: break
                }
            }
            if let row {
                guard (0..<500).contains(row), (0..<32).contains(column) else { throw DocumentIssue.complex }
                while style.table.count <= row { style.table.append([]) }
                while style.table[row].count <= column { style.table[row].append(AttributedString()) }
                style.table[row][column].append(fragment)
            } else {
                if kind == .list && style.text.characters.isEmpty {
                    let prefix = String(fragment.characters.prefix(4)).lowercased()
                    if prefix == "[x] " || prefix == "[ ] " {
                        style.marker = prefix == "[x] " ? "☑" : "☐"
                        fragment.removeSubrange(fragment.startIndex..<fragment.characters.index(fragment.startIndex, offsetBy: 4))
                    }
                }
                style.text.append(fragment)
            }
        }
        if previous != nil { try append(kind, style) }
    }
}
