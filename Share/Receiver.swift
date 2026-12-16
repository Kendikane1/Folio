import Foundation
import UniformTypeIdentifiers

enum Receiver {
    @MainActor
    static func accept(_ providers: [NSItemProvider], root: URL, document: @escaping @MainActor () -> Void = {}, finish: @escaping @MainActor (Error?) -> Void) {
        if !providers.isEmpty && providers.allSatisfy({ $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }) {
            document()
            Task {
                do { try await stagePages(providers, root: root); finish(nil) }
                catch { finish(error) }
            }
        } else if let file = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) }) {
            file.loadFileRepresentation(forTypeIdentifier: UTType.pdf.identifier) { url, error in
                do {
                    guard let url else { throw error ?? ImportIssue.invalidPDF }
                    try Self.stagePDF(url, root: root)
                    Task { @MainActor in finish(nil) }
                } catch { Task { @MainActor in finish(error) } }
            }
        } else if let link = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.url.identifier) }) {
            let type: UTType = link.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) ? .fileURL : .url
            link.loadItem(forTypeIdentifier: type.identifier, options: nil) { value, error in
                do {
                    let url: URL
                    if let native = value as? URL { url = native }
                    else if let data = value as? Data, let decoded = URL(dataRepresentation: data, relativeTo: nil) { url = decoded }
                    else if let string = value as? String, let decoded = URL(string: string) { url = decoded }
                    else { throw error ?? ImportIssue.invalidLink }
                    if url.isFileURL, DocumentFormat(rawValue: url.pathExtension.lowercased()) != nil {
                        let access = url.startAccessingSecurityScopedResource()
                        defer { if access { url.stopAccessingSecurityScopedResource() } }
                        try SharedDocument.read(url).stage(in: root)
                    } else if url.isFileURL { try Self.stagePDF(url, root: root) }
                    else {
                        let paper = try PaperLink(url.absoluteString)
                        if let post = PhotoPost(paper.pdf.absoluteString) {
                            let path = try Bridge.inbox(root).appendingPathComponent(UUID().uuidString + ".post")
                            try Data(post.url.absoluteString.utf8).write(to: path, options: .atomic)
                            Task { @MainActor in document(); finish(nil) }
                            return
                        }
                        try Transfer.stage(Data(paper.pdf.absoluteString.utf8), file: false, in: root)
                    }
                    Task { @MainActor in finish(nil) }
                } catch { Task { @MainActor in finish(error) } }
            }
        } else { finish(ImportIssue.invalidLink) }
    }
    // Copy each provider's temporary file before its callback returns.
    // Publish the complete ordered set with a single rename.
    private static func stagePages(_ providers: [NSItemProvider], root: URL) async throws {
        guard providers.count <= PageIssue.maxPages else { throw PageIssue.limit }
        let parent = try Bridge.inbox(root)
        let id = UUID().uuidString
        let working = parent.appendingPathComponent("." + id)
        try FileManager.default.createDirectory(at: working, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: working) }
        var total = 0
        for (i, provider) in providers.enumerated() {
            let target = working.appendingPathComponent(String(format: "%03d", i))
            let remaining = Transfer.maxBytes - total
            let bytes: Int = try await withCheckedThrowingContinuation { done in
                provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, error in
                    do {
                        guard let url else { throw error ?? PageIssue.unreadable }
                        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
                        guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize,
                              size > 0 else { throw PageIssue.unreadable }
                        guard size <= min(PageIssue.maxFile, remaining) else { throw PageIssue.limit }
                        try FileManager.default.copyItem(at: url, to: target)
                        done.resume(returning: size)
                    } catch { done.resume(throwing: error) }
                }
            }
            total += bytes
        }
        try FileManager.default.moveItem(at: working, to: parent.appendingPathComponent(id + ".photos"))
    }

    private static func stagePDF(_ url: URL, root: URL) throws {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard info.isRegularFile == true else { throw ImportIssue.invalidPDF }
        guard (info.fileSize ?? 0) <= Transfer.maxBytes else { throw ImportIssue.tooLarge }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard try handle.read(upToCount: 1024)?.range(of: Data("%PDF-".utf8)) != nil else { throw ImportIssue.invalidPDF }
        let directory = try Bridge.inbox(root)
        let name = UUID().uuidString
        let temp = directory.appendingPathComponent("." + name)
        try FileManager.default.copyItem(at: url, to: temp)
        defer { try? FileManager.default.removeItem(at: temp) }
        try FileManager.default.moveItem(at: temp, to: directory.appendingPathComponent(name + ".pdf"))
    }
}
