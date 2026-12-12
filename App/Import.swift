import Foundation
import CryptoKit
import PDFKit

private final class DownloadGuard: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let limit: Int
    init(_ limit: Int) { self.limit = limit }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url?.scheme == "https" ? request : nil)
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if max(totalBytesWritten, totalBytesExpectedToWrite) > limit {
            downloadTask.taskDescription = "limit"
            downloadTask.cancel()
        }
    }
}

struct Citation {
    var title: String?
    var authors: [String]
    var year: String?
    var summary: String?
    init(_ html: String) {
        func values(_ key: String) -> [String] {
            let regex = try! NSRegularExpression(pattern: "name=\"citation_\(key)\"\\s+content=\"([^\"]+)\"", options: .caseInsensitive)
            return regex.matches(in: html, range: NSRange(html.startIndex..., in: html)).compactMap { match in
                guard let range = Range(match.range(at: 1), in: html) else { return nil }
                var value = String(html[range])
                for (entity, replacement) in [("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
                    value = value.replacingOccurrences(of: entity, with: replacement)
                }
                return value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            }
        }
        title = values("title").first
        authors = values("author")
        year = values("date").first.map { String($0.prefix(4)) }
        summary = values("abstract").first
    }
    var byline: String? {
        guard let first = authors.first else { return nil }
        let name = first.components(separatedBy: ", ").reversed().joined(separator: " ")
        let short = first.components(separatedBy: ", ").first ?? first
        return (authors.count > 1 ? short + " et al." : name) + (year.map { " · " + $0 } ?? "")
    }
}

enum Intake {
    case local(URL), remote(PaperLink)
    func prepare() async throws -> (Paper, Data) {
        switch self {
        case .local(let url):
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let name = url.deletingPathExtension().lastPathComponent
            return try Self.inspect(Transfer.read(url), fallback: UUID(uuidString: name) == nil ? name : "Imported paper")
        case .remote(let link):
            async let metadata = Self.citation(link.abstractURL)
            let data = try await Self.fetch(link.pdf, pdf: true)
            let info = await metadata
            try Task.checkCancellation()
            return try Self.inspect(data, fallback: link.pdf.deletingPathExtension().lastPathComponent, citation: info, id: link.arxiv)
        }
    }
    static func citation(_ url: URL?) async -> Citation? {
        guard let url, let data = try? await fetch(url, pdf: false), let html = String(data: data, encoding: .utf8) else { return nil }
        return Citation(html)
    }
    static func fetch(_ url: URL, pdf: Bool) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = pdf ? 90 : 10
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let guardrail = DownloadGuard(pdf ? Transfer.maxBytes : 2_000_000)
        let (temp, response): (URL, URLResponse)
        do {
            (temp,response) = try await session.download(from: url, delegate: guardrail)
        } catch let error as URLError where error.code == .cancelled && !Task.isCancelled { throw ImportIssue.tooLarge }
        defer { try? FileManager.default.removeItem(at: temp) }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ImportIssue.server((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        guard (try temp.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= guardrail.limit else { throw ImportIssue.tooLarge }
        return pdf ? try Transfer.read(temp) : try Data(contentsOf: temp)
    }
    static func inspect(_ data: Data, fallback: String, citation: Citation? = nil, id: String? = nil) throws -> (Paper, Data) {
        guard let pdf = PDFDocument(data: data) else { throw ImportIssue.invalidPDF }
        guard !pdf.isLocked else { throw ImportIssue.locked }
        guard pdf.pageCount > 0, pdf.page(at: 0) != nil else { throw ImportIssue.invalidPDF }
        func attribute(_ key: PDFDocumentAttribute) -> String? {
            guard let value = pdf.documentAttributes?[key] as? String else { return nil }
            let clean = value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            return clean.isEmpty || clean.lowercased() == "untitled" ? nil : String(clean.prefix(500))
        }
        let title = citation?.title ?? attribute(.titleAttribute) ?? (fallback.isEmpty ? "Imported paper" : fallback)
        let author = citation?.byline ?? attribute(.authorAttribute) ?? id.map { "arXiv · " + $0 } ?? "PDF document"
        let hash = Data(SHA256.hash(data: data)).base64EncodedString()
        return (Paper(title: title, byline: author, abstract: citation?.summary, arxiv: id, hash: hash, count: pdf.pageCount), data)
    }
}
