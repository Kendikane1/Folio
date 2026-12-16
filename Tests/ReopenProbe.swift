// Disposable simulator builds only. See docs/verification.md for the insertion points.
#if DEBUG && targetEnvironment(simulator) && os(iOS)
import UIKit

@MainActor enum ReopenProbe {
    static var paragraphs = 0
    private static var start: CFTimeInterval?
    private static var samples = [String]()
    private static var running = false

    static func ready(_ library: Library, id: UUID) {
        let now = CACurrentMediaTime()
        guard !running, library.reader?.id == id else { return }
        if let start {
            samples.append("paragraphs \(paragraphs) seconds \(now - start)")
        }
        running = true
        if samples.count == 5 {
            try? samples.joined(separator: "\n").write(
                to: URL.documentsDirectory.appending(path: "reopens.txt"), atomically: true, encoding: .utf8)
            return
        }
        Task {
            try await Task.sleep(for: .seconds(1))
            guard library.reader?.id == id else { return }
            library.reader = nil
            try await Task.sleep(for: .seconds(1))
            guard library.reader == nil else { return }
            paragraphs = 0
            running = false
            start = CACurrentMediaTime()
            library.open(id)
        }
    }
}
#endif
