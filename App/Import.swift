import PhotosUI
import SwiftUI
import Foundation
import CryptoKit
import PDFKit

private final class DownloadGuard: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let limit: Int
    let origin: URL?
    init(_ limit: Int, origin: URL?) { self.limit = limit; self.origin = origin }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        if let origin, let url = request.url, !ArticleArt.allowed(url, from: origin) {
            completionHandler(nil)
            return
        }
        completionHandler(request.url?.scheme == "https" && request.url?.user == nil && request.url?.password == nil ? request : nil)
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let html = ["text/html", "application/xhtml+xml"].contains(downloadTask.response?.mimeType ?? "")
        if max(totalBytesWritten, totalBytesExpectedToWrite) > (html ? min(limit, Article.maxBytes) : limit) {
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
    case photos([PhotosPickerItem]), sharedImages(URL)
    case local(URL), remote(PaperLink), sharedDocument(URL), markdown(String)
    func prepare(progress: ImageDocument.Progress = { _, _ in },
                 allowLookup: PhotoPost.Permission? = nil) async throws -> (Paper, Data) {
        switch self {
        case .photos(let items):
            return try await ImageDocument.prepare(count: items.count, progress: progress) { index in
                guard let data = try await items[index].loadTransferable(type: Data.self) else { throw PageIssue.unreadable }
                return data
            }
        case .sharedImages(let folder):
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            return try await ImageDocument.prepare(count: files.count, progress: progress) { index in
                try Data(contentsOf: files[index], options: .mappedIfSafe)
            }
        case .markdown(let text):
            guard text.utf8.count <= SharedDocument.limit else { throw DocumentIssue.size }
            if let url = PhotoPost.postURL(text), PhotoPost.isStandaloneArticle(url) {
                throw ImportIssue.standaloneXArticle
            }
            if let post = PhotoPost(text) { return try await post.prepare(progress: progress, allowLookup: allowLookup) }
            let file = SharedDocument(name: "Pasted Markdown.md", format: .md, data: Data(text.utf8))
            let (parsed, data) = try DocumentText.prepare(file)
            var paper = parsed
            if paper.title == "Pasted Markdown",
               let first = text.split(whereSeparator: \.isNewline).first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                let line = first.trimmingCharacters(in: .whitespaces)
                paper.title = line.hasPrefix("$") || line.hasPrefix("\\") ? "Math notes" : String(line.prefix(80))
            }
            return (paper, data)
        case .sharedDocument(let url):
            let file = try JSONDecoder().decode(SharedDocument.self, from: Data(contentsOf: url))
            return try DocumentText.prepare(file)
        case .local(let url):
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            if DocumentFormat(rawValue: url.pathExtension.lowercased()) != nil {
                return try DocumentText.load(url)
            }
            let name = url.deletingPathExtension().lastPathComponent
            return try Self.inspect(Transfer.read(url), fallback: UUID(uuidString: name) == nil ? name : "Imported paper")
        case .remote(let link):
            if let post = PhotoPost(link.pdf.absoluteString) { return try await post.prepare(progress: progress, allowLookup: allowLookup) }
            async let metadata = Self.citation(link.abstractURL)
            let (data, response) = try await Self.download(link.pdf, pdf: true)
            let isPDF = data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil
            if !isPDF {
                guard link.arxiv == nil else { throw ImportIssue.invalidPDF }
                guard ["text/html", "application/xhtml+xml"].contains(response.mimeType ?? "") else {
                    throw ImportIssue.invalidPDF
                }
                return try await Article.prepare(data, url: response.url ?? link.pdf)
            }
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
        let result = try await download(url, pdf: pdf)
        if pdf && result.0.prefix(1024).range(of: Data("%PDF-".utf8)) == nil { throw ImportIssue.invalidPDF }
        return result.0
    }
    static func download(_ url: URL, pdf: Bool, imageOrigin: URL? = nil, post: Bool = false) async throws -> (Data, HTTPURLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = post ? 25 : (imageOrigin == nil ? (pdf ? 90 : 10) : 5)
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let guardrail = DownloadGuard(post ? 16_000_000 : (imageOrigin == nil ? (pdf ? Transfer.maxBytes : 2_000_000) : 5_000_000), origin: post ? url : imageOrigin)
        let (temp, response): (URL, URLResponse)
        do {
            (temp,response) = try await session.download(from: url, delegate: guardrail)
        } catch let error as URLError where error.code == .cancelled && !Task.isCancelled { throw ImportIssue.tooLarge }
        defer { try? FileManager.default.removeItem(at: temp) }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ImportIssue.server((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        guard (try temp.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= guardrail.limit else { throw ImportIssue.tooLarge }
        return (try Data(contentsOf: temp, options: .mappedIfSafe), http)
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

protocol HTTPTransport {
    func send(_ request: URLRequest, limit: Int) async throws -> (Data, HTTPURLResponse)
}

// Keep companion requests ephemeral and on their original origin, even on redirects.
final class DirectHTTP: NSObject, URLSessionTaskDelegate, HTTPTransport, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func send(_ request: URLRequest, limit: Int) async throws -> (Data, HTTPURLResponse) {
        guard request.url?.scheme == "https" else { throw URLError(.badURL) }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = request.timeoutInterval
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(for: request, delegate: self)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard http.statusCode == 200 else { return (Data(), http) }
        guard http.expectedContentLength <= limit else { throw URLError(.dataLengthExceedsMaximum) }
        var data = Data()
        for try await byte in stream {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return (data, http)
    }
}

enum OverviewIssue: LocalizedError {
    case unavailable
    var errorDescription: String? { "An overview isn’t available for this paper yet." }
}

extension Intake {
    static let overviewLimit = 512_000

    static func validateOverview(_ data: Data, mime: String? = nil) throws {
        guard data.count <= overviewLimit, !data.contains(0),
              mime?.lowercased().contains("html") != true,
              let raw = String(data: data, encoding: .utf8) else { throw OverviewIssue.unavailable }
        let text = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{feff}")))
        guard !text.isEmpty, text.range(of: #"(?i)^(?:<!doctype|<html|<head|<body|<\?xml|404\b|not found$)"#,
                                       options: .regularExpression) == nil else { throw OverviewIssue.unavailable }
    }

    static func fetchOverview(arxiv: String, transport: HTTPTransport = DirectHTTP(),
                              secrets: SecretStore = KeychainSecretStore()) async throws -> Data {
        do {
            return try await publicOverview(arxiv: arxiv, transport: transport)
        } catch OverviewIssue.unavailable {
            try Task.checkCancellation()
            guard let key = secrets.load(), !key.isEmpty else { throw OverviewIssue.unavailable }
            return try await AlphaXivClient(key: key, transport: transport).paperContent(arxiv: arxiv)
        }
    }

    private static func publicOverview(arxiv: String, transport: HTTPTransport) async throws -> Data {
        guard let url = AlphaXivLink.overviewMarkdownURL(arxiv) else { throw ImportIssue.invalidLink }
        let (data, http) = try await transport.send(URLRequest(url: url, timeoutInterval: 20), limit: overviewLimit)
        if http.statusCode == 404 { throw OverviewIssue.unavailable }
        guard http.statusCode == 200 else { throw ImportIssue.server(http.statusCode) }
        try validateOverview(data, mime: http.mimeType)
        return data
    }
}
