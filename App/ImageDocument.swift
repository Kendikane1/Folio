import Foundation
import CryptoKit
import ImageIO
import Vision

/// A single offline file keeps page images and stable highlight indices together.
struct ImageDocument: Codable {
    var pages: [Figure] = []
    var blocks: [Article.Block] = []
    var details: [Figure] = []
    var post: URL?

    static func load(_ file: URL) throws -> Self {
        let value = try PropertyListDecoder().decode(Self.self, from: Data(contentsOf: file, options: .mappedIfSafe))
        guard !value.pages.isEmpty, !value.blocks.isEmpty else { throw PageIssue.unreadable }
        return value
    }

    typealias Progress = @MainActor (Int, Int) -> Void

    static func prepare(count: Int, title: String? = nil, post: URL? = nil, reusePages: Bool = false,
                        progress: Progress = { _, _ in }, load: (Int) async throws -> Data) async throws -> (Paper, Data) {
        guard (1...PageIssue.maxPages).contains(count) else { throw PageIssue.limit }
        var book = ImageDocument(post: post)
        var hash = SHA256()
        var total = 0
        var first: String?
        for index in 0..<count {
            try Task.checkCancellation()
            await progress(index + 1, count)
            let data = try await load(index)
            total += data.count
            guard data.count <= PageIssue.maxFile, total <= Transfer.maxBytes else { throw PageIssue.limit }
            hash.update(data: Data(SHA256.hash(data: data)))
            let (image, bytes) = try autoreleasepool {
                guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                      let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
                      (1...32_768).contains(w), (1...32_768).contains(h), w * h <= 100_000_000,
                      let image = ArticleArt.thumbnail(source, limit: 3000),
                      let bytes = reusePages ? data : ArticleArt.encoded(image, png: false) else { throw PageIssue.unreadable }
                return (image, bytes)
            }
            var paragraphs = await recognize(image)
            try Task.checkCancellation()
            let label = "Page \(index + 1)"
            book.pages.append(Figure(anchor: book.blocks.count, caption: label, image: bytes))
            book.blocks.append(.init(kind: .heading, text: label, links: []))
            if index == 0 { first = paragraphs.first.map { String($0.text.prefix(90)) } }
            // Keep the full layout in the image. Avoid repeating the title
            // as a running header or reading page counters as prose.
            let heading = (title ?? first ?? "").lowercased()
            let author = post?.pathComponents[1].lowercased()
            if paragraphs.count > 1 {
                paragraphs.removeAll { item in
                    let text = item.text.lowercased()
                    if item.box.maxY > 0.8 && text == heading { return true }
                    guard item.box.minY < 0.07 || item.box.maxY > 0.94 else { return false }
                    let compact = text.replacingOccurrences(of: " ", with: "")
                    return compact == "\(index + 1)/\(count)" || compact == author.map { "@" + $0 }
                }
            }
            autoreleasepool { book.append(paragraphs, image: image) }
            guard book.blocks.count <= 4000,
                  book.pages.reduce(0, { $0 + ($1.image?.count ?? 0) }) <= 48_000_000 else { throw PageIssue.limit }
        }
        let words = book.blocks.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
        let name = [title, first].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "Image document"
        let credit = post.map { $0.pathComponents[1] == "i" ? "X" : "X · @" + $0.pathComponents[1] } ?? "Photos"
        var paper = Paper(title: name, byline: "\(credit) · \(count) \(count == 1 ? "page" : "pages")",
                          hash: "images:" + Data(hash.finalize()).base64EncodedString(), count: book.blocks.count)
        paper.document = .folioscan
        paper.postID = post.flatMap { PhotoPost($0.absoluteString)?.id }
        paper.minutes = max(1, (words + 219) / 220)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return (paper, try encoder.encode(book))
    }

    /// Reclassify in memory without inserting blocks. Highlights in existing
    /// image documents continue to refer to exactly the same paragraph.
    static func structured(_ block: Article.Block) -> Article.Block {
        guard block.kind == .paragraph else { return block }
        var result = block
        let text = block.text
        if let mark = text.first, "•‣◦▪–-".contains(mark), text.dropFirst().first == " " {
            result.kind = .list
            result.text = String(text.dropFirst(2))
        } else if isTitle(text) {
            result.kind = .heading
        }
        return result
    }

    static func isTitle(_ text: String) -> Bool {
        guard text.count < 88, !text.contains("="), text.last.map({ !".?!,".contains($0) }) == true else { return false }
        let letters = text.filter(\.isLetter)
        return Flow.isHeading(text) || (letters.count >= 5 && letters == letters.uppercased() && text.contains(" "))
    }

    static func isPrintedMath(_ text: String) -> Bool {
        guard text.count < 108, !text.contains("\\"), text.split(separator: " ").count <= 15,
              !text.hasSuffix("."), !text.contains("://") else { return false }
        return text.range(of: #"[∫∏∑√≈≤≥≠]|[^=\s]\s*=\s*[^=\s]"#, options: .regularExpression) != nil
    }

    struct Region {
        let text: String
        let box: CGRect
        init(_ text: String, _ box: CGRect) {
            self.text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            self.box = box
        }
    }

    private static func recognize(_ image: CGImage) async -> [Region] {
        if #available(iOS 26, macOS 26, *) {
            let request = RecognizeDocumentsRequest()
            if let results = try? await request.perform(on: image) {
                let text = results.flatMap { $0.document.paragraphs }.map {
                    Region($0.transcript, $0.boundingRegion.boundingBox.cgRect)
                }.filter { !$0.text.isEmpty }
                if !text.isEmpty { return text }
            }
        }
        return autoreleasepool {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.automaticallyDetectsLanguage = true
            try? VNImageRequestHandler(cgImage: image).perform([request])
            return (request.results ?? []).compactMap { line in
                line.topCandidates(1).first.map { Region($0.string, line.boundingBox) }
            }
        }
    }

    // Keep the margin around a diagram inside the gap to the adjacent text.
    // Vision coordinates start at the bottom left.
    static func detailBounds(_ area: CGRect, in rows: [Region], padding: CGFloat) -> CGRect {
        var top = area.maxY + padding, bottom = area.minY - padding
        for row in rows where row.box.maxX > area.minX && row.box.minX < area.maxX {
            if row.box.minY >= area.maxY { top = min(top, (area.maxY + row.box.minY) / 2) }
            if row.box.maxY <= area.minY { bottom = max(bottom, (area.minY + row.box.maxY) / 2) }
        }
        return CGRect(x: area.minX, y: bottom, width: area.width, height: top - bottom)
    }

    /// A chart or table can yield a jumble of disconnected labels. Keep a
    /// zoomable crop for dense groups and retain the full page in every case.
    private mutating func append(_ regions: [Region], image: CGImage) {
        let start = blocks.count
        var i = 0
        while i < regions.count {
            let row = regions[i]
            i += 1
            if row.text.count == 1, row.text.first?.isUppercase == true,
               i < regions.count, regions[i].text.first?.isLowercase == true,
               row.box.maxX <= regions[i].box.minX + 0.02, row.box.intersects(regions[i].box.insetBy(dx: -0.03, dy: 0)) {
                blocks.append(.init(kind: .paragraph, text: row.text + regions[i].text, links: []))
                i += 1
                continue
            }
            // OCR often loses exponents and stacked denominators. For an
            // isolated printed formula keep its pixels instead of guessing TeX.
            if Self.isPrintedMath(row.text), details.count < 80 {
                var box = row.box
                var stop = i
                while stop < regions.count, stop - i < 4 {
                    let next = regions[stop]
                    guard Self.isPrintedMath(next.text),
                          next.box.midY < box.midY, box.minY - next.box.maxY < 0.02,
                          abs(next.box.midX - box.midX) < 0.11 else { break }
                    box = box.union(next.box)
                    stop += 1
                }
                box = Self.detailBounds(box, in: regions, padding: min(box.height * 0.55, 0.015))
                let width = CGFloat(image.width), height = CGFloat(image.height)
                let rect = CGRect(x: box.minX * width, y: (1 - box.maxY) * height,
                                  width: box.width * width, height: box.height * height)
                    .insetBy(dx: -0.018 * width, dy: 0)
                    .intersection(CGRect(x: 0, y: 0, width: width, height: height))
                if let crop = image.cropping(to: rect), let bytes = ArticleArt.encoded(crop, png: false) {
                    let text = regions[(i - 1)..<stop].map(\.text).joined(separator: " ")
                    details.append(Figure(anchor: blocks.count, caption: "", alt: text, image: bytes, equation: true))
                    blocks.append(.init(kind: .caption, text: text, links: []))
                    i = stop
                    continue
                }
            }
            var area = row.box
            var end = i
            if row.box.width < 0.31 && row.text.count < 55 && !Self.isTitle(row.text) {
                // Axis values and the legend can be on opposite sides of a chart.
                let axis = row.text.count < 14 && row.text.contains(where: \.isNumber)
                while end < regions.count {
                    let next = regions[end]
                    guard next.box.width < 0.31, next.text.count < 55, !Self.isTitle(next.text),
                          area.insetBy(dx: axis ? -0.26 : -0.19, dy: -0.08).intersects(next.box),
                          area.union(next.box).width < 0.55 else { break }
                    area = area.union(next.box)
                    end += 1
                }
            }
            if end - i >= 3 && area.height > 0.035 && details.count < 80 {
                if end < regions.count {
                    let caption = regions[end]
                    if caption.box.height < 0.019, caption.box.width < 0.37, caption.text.count <= 85,
                       !Self.isTitle(caption.text), abs(caption.box.midX - area.midX) < 0.08,
                       (0...0.026).contains(area.minY - caption.box.maxY) {
                        area = area.union(caption.box)
                        end += 1
                    }
                }
                area = Self.detailBounds(area, in: regions, padding: 0.025)
                // Include ticks beyond the recognised labels without crossing the gutter.
                var left = area.minX - 0.07, right = area.maxX + 0.07
                if area.maxX <= 0.5 { right = min(0.5, right) }
                if area.minX >= 0.5 { left = max(0.5, left) }
                let w = CGFloat(image.width), h = CGFloat(image.height)
                let rect = CGRect(x: left * w, y: (1 - area.maxY) * h, width: (right - left) * w, height: area.height * h)
                    .intersection(CGRect(x: 0, y: 0, width: w, height: h))
                if let crop = image.cropping(to: rect), let bytes = ArticleArt.encoded(crop, png: false) {
                    details.append(Figure(anchor: blocks.count, caption: "Page \(pages.count) detail", image: bytes))
                    blocks.append(.init(kind: .caption, text: "Detail from page \(pages.count)", links: []))
                    i = end
                    continue
                }
            }
            // Join unfinished sentences split by a drop cap or a column break.
            let previous = regions[max(0, i - 2)].box
            let sameColumn = abs(previous.midX - row.box.midX) < 0.12 && abs(previous.minY - row.box.maxY) < 0.025
            let nextColumn = previous.minY < 0.14 && row.box.maxY > 0.65 &&
                previous.maxX < row.box.minX && previous.width > 0.3 && row.box.width > 0.3
            if blocks.count > start, blocks.last?.kind == .paragraph, i >= 2, !Self.isTitle(regions[i - 2].text),
               row.text.first?.isLowercase == true, row.text.count > 35,
               let last = blocks.last?.text.last, last.isLetter || last.isNumber || last == ",",
               sameColumn || nextColumn {
                blocks[blocks.count - 1].text += " " + row.text
            } else {
                blocks.append(.init(kind: .paragraph, text: row.text, links: []))
            }
        }
        if blocks.count == start {
            blocks.append(.init(kind: .paragraph, text: "No text recognised. Tap the page to view the image.", links: []))
        }
    }
}
