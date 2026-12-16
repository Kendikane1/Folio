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

    func prepare(progress: ImageDocument.Progress = { _, _ in }) async throws -> (Paper, Data) {
        do {
            let (data, _) = try await Intake.download(url, pdf: false, post: true)
            guard data.count <= Article.maxBytes, let html = String(data: data, encoding: .utf8) else { throw PageIssue.unavailable }
            let images = try pages(in: html)
            let description = html.firstMatch(of: #/<meta property="og:description" content="([^"]{1,500})"/#)
            let title = description.map { String($0.1)
                .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
                .replacingOccurrences(of: "&amp;", with: "&") }
            return try await ImageDocument.prepare(count: images.count, title: title, post: url, progress: progress) { index in
                let (bytes, response) = try await Intake.download(images[index], pdf: false, post: true)
                guard response.mimeType?.hasPrefix("image/") == true else { throw PageIssue.unavailable }
                return bytes
            }
        } catch is CancellationError { throw CancellationError() }
        catch PageIssue.limit { throw PageIssue.limit }
        catch { throw PageIssue.unavailable }
    }
}
