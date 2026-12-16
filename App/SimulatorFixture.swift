#if DEBUG && targetEnvironment(simulator) && os(iOS)
import UIKit

extension Library {
    /// A separate temporary collection for UI tests. Never uses the real shared group.
    static func simulatorLibrary() -> Library? {
        guard let rootID = ProcessInfo.processInfo.environment["FOLIO_UI_RUN"],
              let id = UUID(uuidString: rootID) else { return nil }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(id.uuidString)
        let db = Library(folder: root, group: nil)
        if db.shelf.papers.isEmpty {
            let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 390, height: 960))
            let data = renderer.pdfData { context in
                for page in 1...5 {
                    context.beginPage()
                    for row in 1...15 {
                        let line = "Reading test page \(page), line \(row)" as NSString
                        line.draw(at: CGPoint(x: 26, y: 54 * row), withAttributes: [.font: UIFont.systemFont(ofSize: 16), .foregroundColor: UIColor.black])
                    }
                }
            }
            do {
                var result = try Intake.inspect(data, fallback: "Folio Simulator Test")
                result.0.title = "Folio Simulator Test"
                _ = try db.store(result)
            } catch { db.error = error.localizedDescription }
        }
        if ProcessInfo.processInfo.environment["FOLIO_UI_PAGES"] == "1" {
            db.showingDocuments = true
            if db.shelf.documents.isEmpty {
                let images = ["Sample chapter", "Second chapter"].map { title in
                    UIGraphicsImageRenderer(size: CGSize(width: 360, height: 480)).image { context in
                        UIColor.white.setFill()
                        context.fill(CGRect(x: 0, y: 0, width: 360, height: 480))
                        (title as NSString).draw(at: CGPoint(x: 20, y: 60),
                            withAttributes: [.font: UIFont.systemFont(ofSize: 26), .foregroundColor: UIColor.black])
                    }.pngData()
                }
                db.busy = true
                Task {
                    defer { db.busy = false }
                    do {
                        let result = try await ImageDocument.prepare(count: 2, title: "Chapters") { index in
                            guard let data = images[index] else { throw PageIssue.unreadable }
                            return data
                        }
                        _ = try db.store(result)
                    } catch { db.error = error.localizedDescription }
                }
            }
        }
        if let link = ProcessInfo.processInfo.environment["FOLIO_UI_POST"], PhotoPost(link) != nil {
            db.showingDocuments = true
            db.add(.markdown(link))
        }
        return db
    }
}
#endif
