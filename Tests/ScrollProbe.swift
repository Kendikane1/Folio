// Simulator-only measurement code. See docs/verification.md for temporary setup.
#if DEBUG && targetEnvironment(simulator) && os(iOS)
import UIKit

@MainActor enum ScrollProbe {
    static var calls = 0

    static func find(_ view: UIView) -> UIScrollView? {
        if let v = view as? UIScrollView, v.contentSize.height > 5000 { return v }
        for child in view.subviews { if let s = find(child) { return s } }
        return nil
    }

    static func run() async {
        for _ in 0..<120 {
            try? await Task.sleep(for: .milliseconds(500))
            guard let window = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow,
                  let scroll = find(window) else { continue }
            try? await Task.sleep(for: .seconds(2))
            scroll.contentOffset = .zero
            try? await Task.sleep(for: .seconds(1))
            calls = 0
            var intervals = [Double]()
            var start = CACurrentMediaTime()
            for i in 1...100 {
                scroll.contentOffset.y = Double(i) * 40
                try? await Task.sleep(for: .milliseconds(16))
                let now = CACurrentMediaTime()
                intervals.append(now - start)
                start = now
            }
            let result = "updates \(calls) total \(intervals.reduce(0, +)) p95 \(intervals.sorted()[94]) finalY \(scroll.contentOffset.y) height \(scroll.contentSize.height)"
            try? result.write(to: URL.documentsDirectory.appending(path: "probe"), atomically: true, encoding: .utf8)
            return
        }
    }
}
#endif
