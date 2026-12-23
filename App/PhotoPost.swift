import Foundation

extension PhotoPost {
    /// Public pages can repeat the same photo list and include unrelated replies.
    /// Page numbers, rather than the order of HTML fragments, define the result.
    func pages(in html: String) throws -> [URL] {
        let source = html.replacingOccurrences(of: #"\""#, with: "\"")
            .replacingOccurrences(of: #"\/"#, with: "/")
        let links = source.matches(of: #/"expanded_url"\s*:\s*"(https:\/\/(?:x|twitter)\.com\/[A-Za-z0-9_]+\/status\/([0-9]+)\/photo\/([0-9]+))"/#)
        var expected = Set<Int>()
        var pages: [Int: URL] = [:]
        for link in links where link.2 == id {
            guard let number = Int(link.3), (1...PageIssue.maxPages).contains(number) else { throw PageIssue.limit }
            expected.insert(number)
            // Stop at the next entity. Short link-only entries have no image data.
            let rest = source[link.range.upperBound...].prefix(2048)
            let entity = rest.prefix(upTo: rest.range(of: #""expanded_url""#)?.lowerBound ?? rest.endIndex)
            guard let media = entity.firstMatch(of: #/"media_url_https"\s*:\s*"(https:\/\/pbs\.twimg\.com\/media\/[A-Za-z0-9_-]+\.(?:jpg|jpeg|png|webp))"/#),
                  let url = URL(string: String(media.1)) else { continue }
            if let previous = pages[number], previous != url { throw PageIssue.unavailable }
            pages[number] = url
        }
        guard !expected.isEmpty, expected == Set(1...expected.count), expected == Set(pages.keys),
              Set(pages.values).count == expected.count else { throw PageIssue.unavailable }
        return expected.sorted().compactMap { pages[$0] }
    }

    typealias Permission = @MainActor () async throws -> Void

    func prepare(progress: ImageDocument.Progress = { _, _ in },
                 allowLookup: Permission? = nil) async throws -> (Paper, Data) {
        do {
            let page = try? await Intake.download(url, pdf: false, post: true)
            try Task.checkCancellation()
            if let data = page?.0, data.count <= Article.maxBytes, let html = String(data: data, encoding: .utf8) {
                let images: [URL]?
                do { images = try pages(in: html) }
                catch PageIssue.unavailable { images = nil }
                if let images {
                    let description = html.firstMatch(of: #/<meta property="og:description" content="([^"]{1,500})"/#)
                    let title = description.map { String($0.1)
                        .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
                        .replacingOccurrences(of: "&amp;", with: "&") }
                    return try await photos(images, title: title, progress: progress)
                }
            }
            guard let allowLookup else { throw PageIssue.unavailable }
            try await allowLookup()
            try Task.checkCancellation()
            // The public lookup only needs the numeric post ID.
            let endpoint = URL(string: "https://api.fxtwitter.com/i/status/\(id)")!
            let (bytes, response) = try await Intake.download(endpoint, pdf: false, post: true)
            guard response.mimeType == "application/json", bytes.count <= Article.maxBytes else { throw PageIssue.unavailable }
            let post = try lookup(bytes)
            if let article = post.article {
                let (paper, snapshot, art) = try articleBlocks(article, author: post.author)
                var body = snapshot
                if let origin = art.first?.remote {
                    body.figures = try await ArticleArt.resolve(art, source: origin)
                } else { body.figures = [] }
                return (paper, try JSONEncoder().encode(body))
            }
            let images = try post.photos()
            return try await photos(images, title: post.text.map { String($0.prefix(500)) }, progress: progress)
        } catch is CancellationError { throw CancellationError() }
        catch PageIssue.limit { throw PageIssue.limit }
        catch { throw PageIssue.unavailable }
    }
    private func photos(_ images: [URL], title: String?, progress: ImageDocument.Progress) async throws -> (Paper, Data) {
        try await ImageDocument.prepare(count: images.count, title: title, post: url, progress: progress) { index in
            let (bytes, response) = try await Intake.download(images[index], pdf: false, post: true)
            guard response.mimeType?.hasPrefix("image/") == true else { throw PageIssue.unavailable }
            return bytes
        }
    }
}

// Only the original post's structured article can supply the body. Never
// substitute a card preview, a quoted post or HTML from the public lookup.
struct XPostResponse: Decodable {
    struct Post: Decodable {
        struct Author: Decodable { let name: String, screen_name: String }
        let id: String
        let author: Author
        let article: Body?
        let text: String?
        let media: Gallery?

        struct Gallery: Decodable {
            struct Asset: Decodable, Equatable { let type: String, url: String }
            let all: [Asset]
            let photos: [Asset]?
        }

        func photos() throws -> [URL] {
            guard article == nil, let media, let photos = media.photos, !photos.isEmpty,
                  photos == media.all else { throw PageIssue.unavailable }
            guard photos.count <= PageIssue.maxPages else { throw PageIssue.limit }
            let urls = photos.compactMap { $0.type == "photo" ? Media.imageURL($0.url) : nil }
            guard Set(urls).count == photos.count else { throw PageIssue.unavailable }
            return urls
        }
    }
    struct Body: Decodable {
        let title: String
        let content: Content
        let cover_media: Media?
        let media_entities: [Media]?
    }
    struct Content: Decodable {
        let blocks: [Block]
        let entityMap: [Entity]?
    }
    struct Block: Decodable {
        struct Span: Decodable { let key: Int, offset: Int, length: Int }
        let type: String
        let text: String
        let entityRanges: [Span]?
        let inlineStyleRanges: [Article.InlineStyle]?
    }
    struct Entity: Decodable {
        struct Value: Decodable {
            struct Fields: Decodable {
                struct Item: Decodable { let mediaId: String }
                let url: String?
                let mediaItems: [Item]?
            }
            let type: String
            let data: Fields
        }
        let key: String
        let value: Value
    }
    struct Media: Decodable {
        struct Info: Decodable { let original_img_url: String? }
        let media_id: String
        let media_info: Info
        var image: URL? { Self.imageURL(media_info.original_img_url) }
        static func imageURL(_ value: String?) -> URL? {
            guard let value, let match = value.wholeMatch(of: #/(https:\/\/pbs\.twimg\.com\/media\/[A-Za-z0-9_-]+)(?:\.(jpg|jpeg|png|webp))?(?:\?[^#]*)?/#) else { return nil }
            let format: String
            if let ext = match.2 { format = String(ext) }
            else {
                let items = URLComponents(string: value)?.queryItems?.filter { $0.name == "format" }
                guard items?.count == 1, let ext = items?.first?.value, ["jpg", "jpeg", "png", "webp"].contains(ext) else { return nil }
                format = ext
            }
            return URL(string: "\(match.1).\(format)")
        }
    }
    let tweet: Post
}

extension PhotoPost {
    func lookup(_ data: Data) throws -> XPostResponse.Post {
        let post = try JSONDecoder().decode(XPostResponse.self, from: data).tweet
        guard post.id == id else { throw PageIssue.unavailable }
        return post
    }

    func articleBlocks(_ article: XPostResponse.Body, author: XPostResponse.Post.Author) throws -> (Paper, Article, [ArticleArt]) {
        let content = article.content
        let title = article.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, (1...2500).contains(content.blocks.count),
              author.screen_name.wholeMatch(of: #/[a-zA-Z0-9_]{1,15}/#) != nil else { throw PageIssue.unavailable }
        var entities: [Int: XPostResponse.Entity.Value] = [:]
        for entry in content.entityMap ?? [] {
            guard let key = Int(entry.key), entities[key] == nil else { throw PageIssue.unavailable }
            entities[key] = entry.value
        }
        var images: [String: URL] = [:]
        for media in article.media_entities ?? [] { images[media.media_id] = media.image }
        var body = Article(blocks: [])
        var art: [ArticleArt] = []
        let imageLimit = 40
        var emittedCover = false
        var number = 0
        for block in content.blocks {
            try Task.checkCancellation()
            guard block.text.utf8.count <= 150_000, (block.entityRanges?.count ?? 0) <= 512 else { throw PageIssue.unavailable }
            let kind: Article.Block.Kind
            var text = block.text
            if block.type != "ordered-list-item" && block.type != "atomic" { number = 0 }
            switch block.type {
            case "atomic":
                for range in block.entityRanges ?? [] {
                    guard let entity = entities[range.key], entity.type == "MEDIA" else { continue }
                    for item in entity.data.mediaItems ?? [] {
                        if let image = images[item.mediaId], art.count < imageLimit {
                            art.append(ArticleArt(anchor: body.blocks.count, alt: "Article image \(art.count + 1)",
                                                  link: url, remote: image))
                            if item.mediaId == article.cover_media?.media_id { emittedCover = true }
                        }
                    }
                }
                continue
            case "header-one", "header-two", "header-three", "header-four", "header-five", "header-six": kind = .heading
            case "unordered-list-item": kind = .list
            case "ordered-list-item": number += 1; text = "\(number). " + text; kind = .paragraph
            case "blockquote": kind = .quote
            case "code-block": kind = .code
            default: kind = .paragraph
            }
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            var links: [Article.Reference] = []
            let prefixLength = text.utf16.count - block.text.utf16.count
            for range in (block.entityRanges ?? []).sorted(by: { $0.offset < $1.offset }) {
                guard let entity = entities[range.key], entity.type == "LINK",
                      let path = entity.data.url, path.utf8.count <= 4096, let target = URL(string: path),
                      target.scheme == "https", target.host != nil, target.user == nil, target.password == nil,
                      let indices = Article.textRange(offset: range.offset, length: range.length, in: block.text) else { continue }
                links.append(.init(text: String(block.text[indices]), destination: target, utf16Offset: prefixLength + range.offset))
            }
            let styles = block.inlineStyleRanges?.prefix(512).compactMap { style -> Article.InlineStyle? in
                guard style.intent != nil,
                      Article.textRange(offset: style.offset, length: style.length, in: block.text) != nil else { return nil }
                return .init(offset: prefixLength + style.offset, length: style.length, style: style.style)
            }
            body.blocks.append(.init(kind: kind, text: text, links: links, styles: styles))
        }
        guard body.blocks.contains(where: { $0.kind != .heading }) else { throw PageIssue.unavailable }
        if !emittedCover, let cover = article.cover_media?.image {
            if art.count == imageLimit { art.removeLast() }
            art.insert(ArticleArt(anchor: 0, alt: "Article cover", link: url, remote: cover), at: 0)
        }
        let words = body.blocks.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
        let byline = "\(author.name.prefix(120)) · @\(author.screen_name) · X"
        var paper = Paper(title: String(title.prefix(500)), byline: byline, hash: "article:x:\(id)", count: body.blocks.count)
        paper.source = url
        paper.postID = id
        paper.minutes = max(1, (words + 219) / 220)
        return (paper, body, art)
    }
}
