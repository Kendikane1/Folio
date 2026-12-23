#if DEBUG && targetEnvironment(simulator) && os(iOS)
import UIKit

struct DiscoveryFixture: HTTPTransport, SecretStore {
    func load() -> String? { nil }
    func save(_ value: String) throws { throw AlphaXivError.keychain }
    func delete() throws {}
    func send(_ request: URLRequest, limit: Int) async throws -> (Data, HTTPURLResponse) {
        throw URLError(.notConnectedToInternet)
    }
}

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
        if ProcessInfo.processInfo.environment["FOLIO_UI_MATH"] == "1" {
            db.showingDocuments = true
            db.add(.markdown(#"""
            # A quadratic equation

            If \(a \ne 0\), the roots of $ax^2 + bx + c = 0$ are

            \[
            x = \frac{-b \pm \sqrt{b^2 - 4ac}}{2a}.
            \]

            ## A Gaussian integral

            $$\int_{-\infty}^{\infty} e^{-x^2}\,dx = \sqrt{\pi}$$

            The **first moment** is $\mu_1$ and the variance is $\sigma^2$. A ticket costs $5 or $10.
            """#))
        }
        if ProcessInfo.processInfo.environment["FOLIO_UI_MATH"] == "2" {
            db.showingDocuments = true
            db.add(.markdown(#"""
            # Linear algebra

            \begin{aligned}
            f(x)&=x^2+2x+1\\
                &=(x+1)^2
            \end{aligned}

            $$A = \begin{pmatrix}1 & 2 \\ 3 & 4\end{pmatrix}$$

            $$\sum_{i=1}^{n} (x_i-\bar{x})^2 = \sum_{i=1}^{n} x_i^2 - 2\bar{x} \sum_{i=1}^{n} x_i + n\bar{x}^2$$

            $$ (a+b)^8 = a^8 + 8a^7b + 28a^6b^2 + 56a^5b^3 + 70a^4b^4 + 56a^3b^5 + 28a^2b^6 + 8ab^7 + b^8 $$

            Inline code `$a_i$` and unsupported $\unknown{x}$ stay literal.
            """#))
        }
        if ProcessInfo.processInfo.environment["FOLIO_UI_MATH"] == "3" {
            db.showingDocuments = true
            db.add(.markdown("""
            # Sample differences

            Let pⱼ and qⱼ denote paired observations.

            ~~~
            d_A(i,j) = A(p_j) - A(q_i)
            s_A(i,j) = RMS(d_A(i,j)) / b_j
            V[i,k] = s_A(i,j) − s_B(i,j)    with k = i + j
            Ψ₁ = mean of the first group − mean of the second group
            ~~~

            ~~~python
            rate_a = estimate(data)
            ~~~
            """))
        }
        if ProcessInfo.processInfo.environment["FOLIO_UI_LONG"] == "1" {
            db.showingDocuments = true
            let sections = (1...150).map { n in
                "## Section \(n)\n\nPassage \(n) compares $a_i$ and $b_i$. The sample measures how a long document behaves while moving between sections."
            }
            db.add(.markdown("# Field guide\n\n" + sections.joined(separator: "\n\n")))
        }
        return db
    }
}
#endif
