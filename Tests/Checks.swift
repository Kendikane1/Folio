import SwiftUI
import PDFKit
import Foundation
import UniformTypeIdentifiers

@main
struct Checks {
    @MainActor
    static func main() async {
        do { try await run() }
        catch { print("FAIL", error); exit(1) }
    }
    @MainActor
    static func run() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let local = root.appendingPathComponent("app")
        let group = root.appendingPathComponent("group")
        try FileManager.default.createDirectory(at: group, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var checks = 0
        func expect(_ state: Bool, _ name: String) throws {
            if !state { throw NSError(domain: name, code: 1) }
            print("PASS  " + name)
            checks += 1
        }
        try await checkOverviews(root, expect)
        try await checkClient(expect)
        try await checkDiscovery(expect)
        try checkDiscoveryWidget(root, expect)
        let url = root.appendingPathComponent("fixture.pdf")
        if CommandLine.arguments.contains("--network") {
            try await Intake.fetch(PaperLink("1706.03762").pdf, pdf: true).write(to: url)
        } else {
            try fixture(at: url)
        }
        func send(_ provider: NSItemProvider) async -> Error? {
            await withCheckedContinuation { continuation in
                Receiver.accept([provider], root: group) { continuation.resume(returning: $0) }
            }
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--photo-post") {
            let args = CommandLine.arguments
            guard args.count == flag + 3, let url = URL(string: args[flag + 1]),
                  let count = Int(args[flag + 2]), PhotoPost(url.absoluteString) != nil else { throw ImportIssue.invalidLink }
            let db = Library(folder: local, group: group)
            let error = await send(NSItemProvider(item: url as NSURL, typeIdentifier: UTType.url.identifier))
            db.refreshInbox()
            try expect(error == nil && db.pendingDocuments == 1 && db.pending == 0, "Route shared post URL to Documents")
            db.showingDocuments = true
            db.receive(documents: true)
            while db.busy {
                if db.lookupRequested { db.decideLookup(args.contains("--allow-public-lookup")) }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            if let error = db.error { print(error) }
            let saved = Library(folder: local, group: group)
            guard let item = saved.shelf.documents.first else { throw PageIssue.unavailable }
            try expect(saved.shelf.active.isEmpty && saved.shelf.documents.count == 1 && db.pendingDocuments == 0 &&
                       db.reader?.id == item.id, "Open one saved document and clear its pending share")
            let book = try ImageDocument.load(saved.file(item))
            try expect(book.pages.count == count && book.post == PhotoPost(url.absoluteString)?.url, "Reopen \(count) pages with the canonical source")
            for (index, page) in book.pages.enumerated() {
                let end = index + 1 < count ? book.pages[index+1].anchor : book.blocks.count
                let body = book.blocks[page.anchor+1..<end].filter { $0.kind == .paragraph }
                let words = body.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
                try expect(page.bitmap(nil, pixels: 900) != nil && book.blocks[page.anchor].text == "Page \(index+1)" &&
                           words > 0 && body.first?.text.hasPrefix("No text recognised.") == false,
                           "Decode page \(index+1), \(words) recognised words")
            }
            print("Detail crops", book.details.count, "saved bytes", try Data(contentsOf: saved.file(item)).count)
            for _ in 0..<3 {
                saved.reader = nil
                let start = ContinuousClock.now
                let issue = await send(NSItemProvider(item: url as NSURL, typeIdentifier: UTType.url.identifier))
                saved.receive(documents: true)
                while saved.busy { try await Task.sleep(for: .milliseconds(10)) }
                let elapsed = start.duration(to: .now)
                try expect(issue == nil && saved.error == nil && saved.reader?.id == item.id &&
                           saved.pendingDocuments == 0 && saved.shelf.documents.count == 1,
                           "Repeat share reopens the same document")
                print("Repeat share to reader selection", elapsed)
            }
            print("\(checks) checks passed")
            return
        }
        let shareInfo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Share/Info.plist")
        let shareSettings = try PropertyListSerialization.propertyList(from: Data(contentsOf: shareInfo), format: nil) as? NSDictionary
        guard let rule = shareSettings?.value(forKeyPath: "NSExtension.NSExtensionAttributes.NSExtensionActivationRule") as? String else {
            throw ImportIssue.group
        }
        let predicate = NSPredicate(format: rule)
        let shareInputs: [([[String]], Bool)] = [
            ([["public.url"]], true),
            ([["public.url"], ["public.plain-text"]], true),
            ([["com.adobe.pdf", "public.file-url"]], true),
            ([["public.file-url"]], false),
            ([["net.daringfireball.markdown", "public.file-url"]], true),
            ([["public.plain-text", "public.file-url"]], true),
            ([["public.plain-text"]], false),
            ([["public.jpeg", "public.file-url"]], true),
            ([["public.png"], ["public.jpeg"]], true),
            ([["public.png"], ["public.movie"]], false),
            ([["com.adobe.pdf"], ["com.adobe.pdf"]], false)
        ]
        for (types, accepted) in shareInputs {
            let attachments = types.map { ["registeredTypeIdentifiers": $0] }
            let input = ["extensionItems": [["attachments": attachments]]]
            try expect(predicate.evaluate(with: input) == accepted, "Share menu matching \(types)")
        }
        let valid = ["1706.03762", "arXiv: 1706.03762", "https://arxiv.org/abs/1706.03762?ref=share", "https://arxiv.org/pdf/1706.03762.pdf#page=2","arxiv.org/html/1706.03762"]
        for raw in valid { try expect(try PaperLink(raw).pdf.absoluteString == "https://arxiv.org/pdf/1706.03762", raw) }
        try expect(try PaperLink("https://arxiv.org/abs/hep-th/9901001v2").arxiv == "hep-th/9901001v2", "Legacy identifiers")
        try expect(try PaperLink("https://example.net/get?id=5").pdf.query == "id=5", "Direct links preserve query")
        for raw in ["foo", "file:///tmp/abc", "http://example.com/x", "https://arxiv.org/abs/invalid", "https://user:pw@example.com/"] {
            try expect((try? PaperLink(raw)) == nil, "Reject " + raw)
        }
        let library = Library(folder: local, group: group)
        let prepared = try await Intake.local(url).prepare()
        let paper = try library.store(prepared)
        try expect(paper.count > 5, "Local import · \(paper.count) pages")
        try expect(try library.store(prepared).id == paper.id && library.shelf.papers.count == 1, "Deduplicate")
        try expect(Bridge.snapshot(at: group)?.queued == true, "Widget queue")
        library.open(paper.id)
        let view = ReadingSession(paper: paper, url: library.pdf(paper.id))
        guard let pdf = view.document, let page = pdf.page(at: 0) else { throw ImportIssue.invalidPDF }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 390, height: 740), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view.view
        window.contentView?.layoutSubtreeIfNeeded()
        view.restore()
        view.go(1)
        view.sample()
        try expect(view.position.index == 1, "Do not sample page one over a pending Next page jump")
        try await Task.sleep(nanoseconds: 280_000_000)
        view.sample()
        try expect(view.position.index == 1 && view.view.visiblePages.contains(pdf.page(at: 1)!),
                   "Complete a page jump requested during initial PDF layout")
        view.go(3)
        try await Task.sleep(nanoseconds: 220_000_000)
        view.sample()
        print("PDFKit destination", view.position)
        try expect(view.position.index == 3 && view.position.y != nil, "Real PDFKit navigation")
        view.view.scaleFactor = view.view.scaleFactorForSizeToFit * 1.75
        let destination = PDFDestination(page: pdf.page(at: 3)!, at: CGPoint(x: 89, y: 633))
        view.view.go(to: destination)
        try await Task.sleep(nanoseconds: 160_000_000)
        view.sample()
        try expect(view.position.zoom > 1.5 && abs((view.position.y ?? 0) - 633) < 3, "Track zoom and within-page movement")
        let lines = Flow.blocks(page.string ?? "")
        try expect(lines.count > 4, "Text mode · \(lines.count) blocks")
        func row(_ text: String, _ y: CGFloat, _ height: CGFloat = 10) -> Flow.Line {
            Flow.Line(text: text, box: CGRect(x: 50, y: y, width: 450, height: height))
        }
        let payload = #"<latexit sha1_base64="abc=">AAAB+/=="# + "\n</latexit>"
        let visible = PageArt.visibleLines([row("Diagramlabel", 615), row(payload + payload, 615, 0),
                                           row("The visible text survives.", 603), row("Diagramlabel", 500)])
        try expect(visible.map(\.text) == ["The visible text survives.", "Diagramlabel"],
                   "Remove hidden LaTeXiT runs and their clipped labels only at matching coordinates")
        try expect(Flow.blocks("Before\(payload)\(payload)after").first?.split(separator: " ") == ["Before","after"] &&
                   Flow.visibleText("a < b and <latexit> prose") == "a < b and <latexit> prose",
                   "Keep surrounding prose in raw PDF fallback without exposing encoded source")
        let variants = [#"<LATEXit foo="a" SHA1_base64="abc">code</LaTeXiT >"#, "<latexit>code\nmore</latexit>"]
        try expect(variants.allSatisfy { Flow.visibleText("start" + $0 + "end") == "start end" } &&
                   Flow.visibleText("<latexitem>example</latexitem>") == "<latexitem>example</latexitem>",
                   "Strip complete mixed-case, reordered and bare LaTeXiT runs only")
        let artwork = PageArt.visibleLines([row("Label", 615), row(variants[0], 615, 0), row("Body", 600)])
        try expect(artwork.map(\.text) == ["Body"], "Filter mixed-case LaTeXiT in positioned PDF lines and fallback text")
        let crop = CGRect(x: 0, y: 0, width: 612, height: 792)
        let rows = [
            row("A running title   12", 750), row("A short paper on the shape of river bends", 670, 18),
            row("The example author", 610), row("Abstract", 560, 12),
            row("The channel changes shape as the seasons pass.", 520),
            row("We traced the same section of river every month.", 504),
            row("The wider bend continued to move downstream.", 490),
            row("3 Results", 160, 12), row("The final measurement was taken in June.", 146),
            row("1Measured at low water.", 105, 11), row("The gauge was level.", 94, 9),
            row("†Additional note", 78, 9), row("12", 35)
        ]
        let clean = Flow.focusedText(rows, crop: crop, first: true, margins: [Flow.marginKey("A running title   11")])
        try expect(clean.contains("river bends") && clean.contains("Abstract") && !clean.contains("author"), "Keep title and abstract without byline")
        try expect(!clean.contains("running title") && !clean.contains("12"), "Hide running header and page number")
        try expect(!clean.contains("Measured") && !clean.contains("gauge") && !clean.contains("Additional"), "Hide numbered, continued and symbol footnotes")
        try expect(clean.contains("3 Results") && clean.contains("in June"), "Keep numbered heading and lower-page body")
        let sparse = [row("2 Notes", 60), row("1One short note", 45, 8)]
        try expect(Flow.focusedText(sparse, crop: crop, first: false, margins: []).contains("One short note"), "Preserve sparse pages")
        let drawn = root.appendingPathComponent("diagram.pdf")
        try diagram(at: drawn)
        guard let sample = PDFDocument(url: drawn), let drawing = sample.page(at: 0) else { throw ImportIssue.invalidPDF }
        let parts = PageArt.passages(drawing, index: 0, focus: true)
        let art = parts.compactMap { if case .illustration(let figure) = $0 { return figure }; return nil }
        let body = parts.compactMap { if case .prose(let text) = $0 { return text }; return nil }.joined()
        try expect(art.count == 1 && art.first?.caption == "Figure 1: Red square", "Locate a vector figure and distinguish a prose reference")
        try expect(body.contains("Figure 1 shows") && body.contains("closing paragraph") && !body.contains("Red square"),
                   "Keep surrounding prose and avoid duplicate captions")
        try expect(hasInk(art.first?.bitmap(drawn, pixels: 600), red: true), "Render the expected red artwork from the saved PDF")
        let chartURL = root.appendingPathComponent("chart.pdf")
        try diagram(at: chartURL, topCaption: true)
        guard let chartBook = PDFDocument(url: chartURL), let chart = chartBook.page(at: 0) else { throw ImportIssue.invalidPDF }
        let topCaption = PageArt.locate(chart, index: 0, rows: PageArt.lines(chart))
        try expect(topCaption.count == 1 && hasInk(topCaption[0].figure.bitmap(chartURL, pixels: 600), red: true) &&
                   topCaption[0].lines.count == 1, "Find the chart below its caption without consuming the following paragraph")
        let columnsURL = root.appendingPathComponent("columns.pdf")
        try equationColumns(at: columnsURL)
        guard let pair = PDFDocument(url: columnsURL), let sheet = pair.page(at: 0) else { throw ImportIssue.invalidPDF }
        let equationsByColumn = PageArt.locate(sheet, index: 0, rows: PageArt.lines(sheet))
        try expect(equationsByColumn.count == 2 && equationsByColumn.allSatisfy {
            $0.figure.equation && hasInk($0.figure.bitmap(columnsURL, pixels: 600))
        } && equationsByColumn[0].lines.isDisjoint(with: equationsByColumn[1].lines) &&
            equationsByColumn.filter { $0.figure.alt.contains("=") && !$0.figure.alt.contains("prose") }.count == 2,
                   "Separate two numbered equations at the same height and retain nearby prose")
        for rotation in [90, 180, 270] {
            let rotated = root.appendingPathComponent("rotated.pdf")
            drawing.rotation = rotation
            guard sample.write(to: rotated), let copy = PDFDocument(url: rotated), let sheet = copy.page(at: 0) else {
                throw ImportIssue.invalidPDF
            }
            let lines = PageArt.lines(sheet)
            let items = PageArt.locate(sheet, index: 0, rows: lines)
            try expect(sheet.rotation == rotation && lines.count == 3 && items.count == 1 &&
                       hasInk(items[0].figure.bitmap(rotated, pixels: 600), red: true) &&
                       Flow.focusedBlocks(sheet, index: 0).joined().contains("closing paragraph"),
                       "Preserve text and red artwork at \(rotation) degrees with a nonzero crop origin")
        }
        let focused = Flow.focusedBlocks(page, index: 0).joined(separator: " ")
        if CommandLine.arguments.contains("--network") {
            var diagrams: [Figure] = []
            var appendixProse: [String] = []
            var formulae: [Figure] = []
            for index in 0..<pdf.pageCount {
                guard let sheet = pdf.page(at: index) else { throw ImportIssue.invalidPDF }
                let passages = PageArt.passages(sheet, index: index, focus: true)
                if index >= 13 {
                    for case .prose(let text) in passages { appendixProse.append(text) }
                }
                for case .illustration(let item) in passages {
                    if item.equation { formulae.append(item) } else { diagrams.append(item) }
                }
            }
            try expect(diagrams.map { $0.anchor + 1 } == [3, 4, 13, 14, 15], "arXiv figures on pages 3, 4, 13, 14 and 15")
            try expect(diagrams.enumerated().allSatisfy { $1.caption.hasPrefix("Figure " + String($0 + 1) + ":") } &&
                       diagrams[1].caption.hasSuffix("in parallel.") && diagrams[3].caption.hasSuffix("for this word."),
                       "Join split labels and multiline captions in order")
            try expect(!appendixProse.joined().contains("Input-Input"), "Suppress duplicate panel labels outside the artwork")
            try expect(formulae.map { $0.anchor + 1 } == [4, 5, 7], "arXiv display equations on pages 4, 5 and 7")
            try expect((diagrams + formulae).allSatisfy { hasInk($0.bitmap(url, pixels: 1500)) },
                       "All eight PDF regions render nonblank from disk")
            try expect(focused.contains("Attention Is All You Need") && focused.contains("Abstract") && focused.contains("training data"), "Live focus retains title, abstract and closing words")
            try expect(!focused.contains("@") && !focused.contains("arXiv:") && !focused.contains("Equal contribution"), "Live focus suppresses email, stamp and contribution notes")
        } else {
            try expect(focused.contains("1.1 Example Section") && focused.contains("A paragraph of sample text"), "Focused PDF keeps body and heading")
        }
        guard let selection = page.selection(for: NSRange(location: 0, length: 14)) else { throw ImportIssue.invalidPDF }
        let prior = page.annotations.count
        view.view.currentSelection = selection
        view.highlight()
        try expect(view.marks.count == 1 && page.annotations.count > prior, "PDFKit highlight")
        library.commit {
            $0.save(paper.id, view.position, text: false)
            $0.papers[0].marks = view.marks
        }
        library.refreshReader(paper.id)
        try expect(library.refreshed != nil && library.reader?.position == view.position &&
                   library.reader?.marks == view.marks && (try? Data(contentsOf: library.pdf(paper.id))) == prepared.1,
                   "Refresh a PDF locally without changing its bytes, position or highlights")
        let again = Library(folder: local, group: group)
        try expect(again.shelf == library.shelf && again.shelf.current?.position.index == 3, "Disk round trip")
        guard let item = Bridge.snapshot(at: group) else { throw ImportIssue.group }
        again.handleWidget(Bridge.resumeURL)
        try expect(item.page == 4 && again.reader?.id == paper.id && again.reader?.position == view.position && !item.queued, "Cold widget resume from the saved PDF position")
        let firstRequest = again.resumeRequest
        again.handleWidget(URL(string: "folio-reader://unrelated")!)
        try expect(again.resumeRequest == firstRequest, "Ignore unknown app links")
        again.handleWidget(Bridge.resumeURL)
        try expect(again.resumeRequest == firstRequest + 1 && again.reader?.id == paper.id, "Return to an already open reader")
        let new = ReadingSession(paper: again.shelf.papers[0], url: again.pdf(paper.id))
        window.contentView = new.view
        window.contentView?.layoutSubtreeIfNeeded()
        new.restore()
        // PDFKit updates the scroll destination and current page on separate run-loop turns.
        let target = new.document?.page(at: 3)
        for _ in 0..<100 {
            if let target, new.view.currentPage == target, new.view.currentDestination?.page == target,
               new.view.visiblePages.contains(target) { break }
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        new.sample()
        print("Restored PDF destination", new.position, new.view.currentPage?.label ?? "none",
              new.view.visiblePages.compactMap(\.label))
        try expect(new.position.index == 3 && new.view.currentPage == target &&
                   new.view.currentDestination?.page == target && new.view.visiblePages.contains { $0 == target },
                   "Reopen at page four")
        try expect(abs((view.position.y ?? -100) - (new.position.y ?? 0)) < 3 &&
                   abs((view.position.x ?? -100) - (new.position.x ?? 0)) < 3 &&
                   abs(view.position.zoom - new.position.zoom) < 0.02, "Restore within-page position and zoom")
        try expect((new.document?.page(at: 0)?.annotations.count ?? 0) > prior, "Reload highlight")
        new.erase(new.marks[0])
        try expect(new.document?.page(at: 0)?.annotations.count == prior && new.marks.isEmpty, "Erase highlight")
        try expect(try Data(contentsOf: library.pdf(paper.id)) == prepared.1, "PDF bytes unchanged")
        let file = NSItemProvider()
        file.registerFileRepresentation(forTypeIdentifier: UTType.pdf.identifier, fileOptions: [], visibility: .all) { completion in
            completion(url, false, nil)
            return nil
        }
        let shareError = await send(file)
        try expect(shareError == nil, "Share extension PDF provider")

        again.refreshInbox()
        try expect(again.pending == 1, "Share inbox")
        again.receive()
        while again.busy { try await Task.sleep(nanoseconds: 20_000_000) }
        try expect(again.pending == 0 && again.shelf.papers.count == 1, "Receive shared PDF")
        let remoteURL = URL(string: "https://arxiv.org/abs/1706.03762")!
        let linkProvider = NSItemProvider(item: remoteURL as NSURL, typeIdentifier: UTType.url.identifier)
        let linkError = await send(linkProvider)
        if let linkError { print("Provider error", linkError) }
        again.refreshInbox()
        try expect(linkError == nil && again.pending == 1, "Share extension URL provider")
        let staged = try FileManager.default.contentsOfDirectory(at: Bridge.inbox(group), includingPropertiesForKeys: nil)
        try expect(try String(contentsOf: staged[0], encoding: .utf8) == "https://arxiv.org/pdf/1706.03762", "Canonical arXiv share")
        again.discardInbox()
        try expect(again.pending == 0 && again.shelf.papers.count == 1, "Discard only pending imports")
        try Transfer.stage(Data("bad link".utf8), file: false, in: group)
        again.receive()
        while again.busy { try await Task.sleep(nanoseconds: 20_000_000) }
        try expect(again.pending == 1 && again.error != nil, "Failed shares kept for retry")
        again.discardInbox()
        let bad = root.appendingPathComponent("invalid.pdf")
        try Data("<html>login</html>".utf8).write(to: bad)
        try expect((try? Transfer.read(bad)) == nil, "Reject disguised HTML")
        let handle = try FileHandle(forWritingTo: bad)
        try handle.truncate(atOffset: UInt64(Transfer.maxBytes + 1))
        try handle.close()
        try expect((try? Transfer.read(bad)) == nil, "Reject oversized files")
        let offset = Position(index: 2, textFraction: 0.444314)
        again.commit { $0.save(paper.id, offset, text: true) }
        let restored = Library(folder: local, group: group)
        try expect(restored.shelf.current?.position == offset && restored.shelf.current?.textMode == true, "Restore text and offset")
        restored.handleWidget(Bridge.resumeURL)
        try expect(restored.reader?.position == offset && restored.reader?.textMode == true, "Widget resumes saved text mode and offset")
        try FileManager.default.removeItem(at: again.pdf(paper.id))
        var enriched = prepared.0
        enriched.arxiv = "1706.03762"
        enriched.abstract = "Metadata test"
        let repaired = try again.store((enriched, prepared.1))
        try expect(try Data(contentsOf: again.pdf(paper.id)) == prepared.1 && repaired.id == paper.id && repaired.marks.count == 1 && repaired.position == offset, "Re-import repairs missing offline file and keeps progress and highlights")
        try expect(repaired.abstract == enriched.abstract && again.shelf.papers.count == 1, "Link import enriches an existing local PDF")
        again.commit { $0.save(paper.id, Position(index: 8888), text: false) }
        try expect(again.shelf.current?.position == offset, "Invalid page ignored")
        try expect(Flow.isHeading("2.1 Related Work") && !Flow.isHeading("2022 Results."), "Heading detection")
        var next = paper
        next.id = UUID()
        next.hash = "other"
        next.status = .queue
        again.commit { $0.papers.append(next) }
        try expect(Bridge.snapshot(at: group)?.id == paper.id, "Queue preserves active paper")
        again.update(paper.id) { $0.status = .finished }
        try expect(Bridge.snapshot(at: group)?.id == next.id, "Widget advances to next paper")
        again.handleWidget(Bridge.resumeURL)
        try expect(again.reader?.id == next.id && again.paper(paper.id)?.status == .finished, "A stale widget cannot reopen a finished paper")
        again.commit { $0.papers.removeAll { $0.id == next.id } }
        again.handleWidget(Bridge.resumeURL)
        try expect(again.reader == nil && again.shelf.current == nil, "Return to library after last active paper disappears")
        try expect(Bridge.snapshot(at: group) == nil, "Clear finished widget")
        again.remove(paper.id)
        try expect(again.shelf.papers.isEmpty && !FileManager.default.fileExists(atPath: again.pdf(paper.id).path) && FileManager.default.fileExists(atPath: url.path), "Remove only private copy")
        // Build 2 omitted the optional source, minutes and collections keys.
        let mixedFolder = root.appendingPathComponent("mixed")
        let mixedGroup = root.appendingPathComponent("mixed-widget")
        try FileManager.default.createDirectory(at: mixedGroup, withIntermediateDirectories: true)
        let mixed = Library(folder: mixedFolder, group: mixedGroup)
        let pdfItem = try mixed.store(prepared)
        let legacy = Library(folder: mixedFolder, group: mixedGroup)
        try expect(legacy.shelf.current?.isArticle == false && legacy.shelf.collectionNames.isEmpty, "Open the original PDF-only schema")
        let webURL = URL(string: "https://example.net/posts/river#section")!
        let markup = """
        <html><head><title>Publication</title><meta name="author" content="A. Author"></head>
        <body><nav>Never import</nav><article><h1>Water &amp; light</h1>
        <p>Our first visit to the estuary took place at dawn. Read the <a href="/notes">field notes</a>
        and compare the <a href="javascript:void(0)">observations</a> from the next trip.</p>
        <div class="newsletter"><p>Never import</p></div>
        <script>Never import</script><aside>Never import</aside>
        <h2>Results</h2><p>The channel was almost empty when we arrived.</p>
        <figure><svg><text>Never import</text></svg><figcaption>Low tide</figcaption></figure>
        <ul><li>East bank</li></ul><pre>let tide = 0</pre></article><footer>Never import</footer></body></html>
        """
        func webBlocks(_ html: String) throws -> [Article.Block] {
            let snapshot = try Article.extract(Data(html.utf8), url: webURL)
            return try JSONDecoder().decode(Article.self, from: snapshot.1).blocks
        }
        let paragraph = String(repeating: "The estuary is shallow at low tide. ", count: 4)
        let flags = try webBlocks("""
        <body class="without-sidebar"><main class="no-sidebar has-comments">
        <article class="comments-enabled"><p>\(paragraph)</p><div class="sidebar">Hidden</div>
        <article class="comment-card"><p>Excluded</p></article><p>After</p></article></main></body>
        """)
        try expect(flags.map(\.text) == [String(paragraph.dropLast()), "After"],
                   "Keep articles with layout flags and omit comment cards")
        let tableRows = try webBlocks("""
        <article><p>\(paragraph)</p><table><tr><th>Gauge</th><th>Depth</th></tr>
        <tr><td><a href="/west">West</a></td><td>3.2</td></tr><tr><td></td></tr></table>
        <table class="navbox"><tr><td>Related links</td></tr></table></article>
        """)
        try expect(tableRows.dropFirst().map(\.text) == ["Gauge · Depth", "West · 3.2"] &&
                   tableRows.last?.links.first?.destination.path == "/west", "Preserve online table headers, cells and links")
        let essay = try webBlocks("""
        <table><tr><td></td><td><table><tr><td><font>First<br>line<br> <br>\(paragraph)<br><br>
        Last</font></td></tr></table></td></tr></table>
        """)
        try expect(essay.map(\.text) == ["First line", String(paragraph.dropLast()), "Last"],
                   "Split nested layout tables into paragraphs at double breaks")
        let mathHTML = try webBlocks(#"""
        <main><p>\#(paragraph)<math data-mw='{"body":{"extsrc":"x_i"}}'>duplicate</math></p>
        <math data-mw='{"attrs":{"display":"block"},"body":{"extsrc":"\\sum_i x_i"}}'></math>
        <math data-mw='not JSON'></math></main>
        """#)
        try expect(mathHTML.count == 2 && mathHTML[0].text.hasSuffix(#"\(x_i\)"#) &&
                   mathHTML[1].text == #"\[\sum_i x_i\]"#, "Recover inline and display TeX from Parsoid metadata")
        let snippet = "<pre><code>" + String(repeating: "print(value)\n", count: 12) + "</code></pre>"
        let tip = try webBlocks("<article><p>Use this helper to inspect the current depth at each station.</p>\(snippet)</article>")
        try expect(tip.map(\.kind) == [.paragraph, .code] && (try? webBlocks("<main>\(snippet)</main>")) == nil,
                   "Accept explained code samples and reject code-only shells")
        let chapters = (1...13).map { index in
            """
            <article><header><span class="chapter-label">Chapter \(index)</span><h2>Reach \(index)</h2></header>
            <p>Station \(index)<a class="footnote" href="#fn-1">[1]</a>.</p></article>
            """
        }.joined()
        let bookHTML = "<main>\(chapters)<article><h2>Unrelated</h2></article><div id='fn-1'>Note</div></main>"
        let book = try Article.extract(Data(bookHTML.utf8), url: webURL)
        let bookBlocks = try JSONDecoder().decode(Article.self, from: book.1).blocks
        try expect(bookBlocks.map(\.text) == (1...13).flatMap { ["Reach \($0)", "Station \($0)."] },
                   "Read all labelled chapters in order without adjacent cards or dangling footnotes")
        let feed = try webBlocks("<main><article><p>Teaser</p></article><article><p>\(paragraph)</p></article></main>")
        try expect(feed.map(\.text) == [String(paragraph.dropLast())], "Keep the main article in an ordinary feed")
        let extracted = try Article.extract(Data(markup.utf8), url: webURL)
        let books = Library(folder: root.appendingPathComponent("books"), group: nil)
        let partial = try books.store(extracted)
        let complete = try books.store(book)
        let repeated = try books.store(book)
        try expect(partial.id != complete.id && repeated.id == complete.id && books.shelf.papers.count == 2 &&
                   (try? Data(contentsOf: books.file(partial))) == extracted.1,
                   "Keep older single-article snapshots intact and deduplicate repeat book imports")
        let article = try mixed.store(extracted)
        let offline = try JSONDecoder().decode(Article.self, from: Data(contentsOf: mixed.file(article)))
        try expect(article.title == "Water & light" && article.byline.contains("A. Author") && article.isArticle, "Parse article title and author")
        try expect(!offline.blocks.contains { $0.text.contains("Never import") }, "Exclude navigation, scripts, sidebars, SVG and newsletter")
        try expect(offline.blocks.map(\.kind) == [.paragraph,.heading,.paragraph,.caption,.list,.code], "Preserve article structure offline")
        let refs = offline.blocks.flatMap(\.links)
        try expect(refs.count == 1 && refs.first?.destination.absoluteString == "https://example.net/notes", "Resolve relative links and ignore unsafe schemes")
        try expect(offline.blocks[0].attributed.runs.contains { $0.link == refs[0].destination }, "Render clickable source reference")
        try expect((try? Article.extract(Data("<html><p>Sign in</p></html>".utf8), url: webURL)) == nil, "Reject empty and sign-in stubs")
        mixed.commit { shelf in
            shelf.toggleCollection("  River  studies ", for: article.id)
            shelf.toggleCollection("river studies", for: pdfItem.id)
            shelf.toggleCollection("Reading list", for: article.id)
        }
        mixed.open(article.id)
        mixed.commit { $0.save(article.id, Position(textFraction: 0.43), text: true) }
        mixed.update(article.id) { $0.marks = [Mark(text: offline.blocks[2].text, index: 2, rects: [])] }
        let drawingHTML = markup.replacingOccurrences(of: "<svg><text>Never import</text></svg>", with: """
        <svg viewBox="0 0 200 100"><script>Never import</script>
        <rect x="12" y="10" width="180" height="80" fill="#e02020" onclick="alert(1)"/></svg>
        """)
        let vector = VectorDrawing.file(Data("""
        <svg viewBox="0 0 120 80"><script>alert(1)</script><image href="https://example.net/"/>
        <rect onclick="alert(1)" width="25" height="20" fill="blue"/></svg>
        """.utf8))
        try expect(vector?.markup.contains("<rect") == true && vector?.markup.contains("alert") == false &&
                   vector?.markup.contains("example.net") == false, "Rebuild static SVG without script, handlers or external images")
        let upgraded = try await Article.prepare(Data(drawingHTML.utf8), url: webURL)
        let added = try mixed.addFigures(upgraded, to: article)
        try expect(offline.figures == nil && added.count == 1 && added.first?.anchor == 3 && added.first?.caption == "Low tide",
                   "Match a new illustration to the existing caption in a legacy article")
        let changed = try Article.extract(Data(markup.replacingOccurrences(of: "estuary", with: "bay").utf8), url: webURL)
        try expect((try? mixed.addFigures(changed, to: article)) == nil, "Decline a refresh that would change saved text")
        let after = try JSONDecoder().decode(Article.self, from: Data(contentsOf: mixed.file(article)))
        try expect(after.figures?.first?.ratio == 2 && hasInk(after.figures?.first?.bitmap(nil, pixels: 600), red: true),
                   "Reopen the offline SVG snapshot and check its aspect ratio and red pixels")
        try expect(!ArticleArt.allowed(URL(string: "https://elsewhere.example/a.png")!, from: webURL) &&
                   !ArticleArt.allowed(URL(string: "http://example.net/a.png")!, from: webURL) &&
                   ArticleArt.allowed(URL(string: "https://example.net/a.png")!, from: webURL),
                   "Limit automatic picture requests to the article HTTPS origin")
        let reopened = Library(folder: mixedFolder, group: mixedGroup)
        try expect(reopened.shelf.collectionNames.count == 2 && reopened.shelf.scoped(.collection("River studies")).papers.count == 2, "Persist mixed collections across relaunch")
        try expect(reopened.shelf.scoped(.articles).current?.id == article.id && reopened.shelf.scoped(.papers).current?.id == pdfItem.id, "Separate articles from papers")
        let snapshot = Bridge.snapshot(at: mixedGroup)
        try expect(snapshot?.fraction == 0.43 && snapshot?.compactProgress == "43% read", "Article widget shows percentage")
        reopened.handleWidget(Bridge.resumeURL)
        try expect(reopened.reader?.position.textFraction == 0.43 && reopened.reader?.marks.first?.index == 2, "Resume article with highlights from widget")
        let savedArticle = try Data(contentsOf: reopened.file(article))
        reopened.refreshReader(article.id)
        try expect(reopened.refreshed != nil && reopened.reader == reopened.paper(article.id) &&
                   (try? Data(contentsOf: reopened.file(article))) == savedArticle,
                   "Reopen the same offline article with its saved progress and annotations")
        let duplicate = try Article.extract(Data(markup.utf8), url: URL(string: "https://example.net/posts/river")!)
        try expect(try reopened.store(duplicate).position.textFraction == 0.43 && reopened.shelf.papers.count == 2, "Ignore URL fragments when deduplicating")
        let beforeArchiving = reopened.paper(article.id)
        let start = Date()
        let cutoff = start.addingTimeInterval(14 * 86_400)
        reopened.archive(article.id, now: start)
        try expect(reopened.reader == nil && reopened.shelf.archived.map(\.id) == [article.id] &&
                   reopened.shelf.scoped(.all).papers.map(\.id) == [pdfItem.id] &&
                   reopened.shelf.scoped(.articles).papers.isEmpty && !reopened.shelf.collectionNames.contains("Reading list"),
                   "Archive hides the reader, article, highlights and empty collections from the shelf")
        try expect(Bridge.snapshot(at: mixedGroup)?.id == pdfItem.id, "Archiving the current article advances the widget")
        let reload = Library(folder: mixedFolder, group: mixedGroup)
        try expect(reload.shelf.archived.first?.id == article.id && reload.shelf.current?.id == pdfItem.id,
                   "Archive survives relaunch without resuming the hidden item")
        reopened.archive(pdfItem.id, now: start)
        try expect(reopened.shelf.current == nil && reopened.shelf.active.isEmpty && Bridge.snapshot(at: mixedGroup) == nil,
                   "Clear the widget when every item is archived")
        reopened.restore(pdfItem.id, now: start)
        reopened.expireArchive(now: cutoff.addingTimeInterval(-1))
        try expect(reopened.paper(article.id)?.removalDate == cutoff && FileManager.default.fileExists(atPath: reopened.file(article).path),
                   "Keep the saved file one second before the 14-day cutoff")
        reopened.restore(article.id, now: cutoff.addingTimeInterval(-1))
        reopened.expireArchive(now: cutoff)
        try expect(reopened.paper(article.id) == beforeArchiving && Bridge.snapshot(at: mixedGroup)?.id == article.id,
                   "Restore the exact reading state, collections and highlights and cancel expiry")
        reopened.archive(article.id)
        let sizes = await StorageEntry.scan(reopened.shelf.papers.map { ($0, reopened.file($0)) })
        let originalBytes = try Data(contentsOf: reopened.file(article)).count
        guard let usage = sizes.first(where: { $0.id == article.id }) else { throw ImportIssue.storage }
        try expect(usage.bytes == originalBytes && usage.reclaimable > 0 && usage.paper.archivedAt != nil &&
                   sizes.first(where: { $0.id == pdfItem.id })?.reclaimable == 0 &&
                   sizes.compactMap(\.bytes) == sizes.compactMap(\.bytes).sorted(by: >),
                   "Measure actual saved files largest first, including the archive, with no removable PDF images")
        try await reopened.clearFigures(article.id)
        let reduced = try Data(contentsOf: reopened.file(article))
        let textOnly = try JSONDecoder().decode(Article.self, from: reduced)
        try expect(originalBytes - reduced.count == usage.reclaimable && textOnly.figures?.first?.image == nil &&
                   textOnly.imagesRemoved == true, "Removing figures frees the displayed byte estimate")
        try expect(textOnly.blocks.map(\.text) == after.blocks.map(\.text) &&
                   textOnly.blocks.flatMap(\.links).map(\.destination) == after.blocks.flatMap(\.links).map(\.destination) &&
                   textOnly.figures?.first?.caption == after.figures?.first?.caption,
                   "Keep article text, captions and source links when clearing figures")
        let cleared = await StorageEntry.scan([(article, reopened.file(article))])
        try expect(cleared.first?.reclaimable == 0, "Recalculate storage after clearing image data")
        let restoredCopy = try reopened.store(duplicate)
        try expect(restoredCopy == beforeArchiving && reopened.shelf.archived.isEmpty && reopened.shelf.papers.count == 2,
                   "Reimport restores the archived item with its position and highlights without duplication")
        _ = try reopened.addFigures(upgraded, to: article)
        let redownload = try JSONDecoder().decode(Article.self, from: Data(contentsOf: reopened.file(article)))
        try expect(redownload.imagesRemoved == nil && hasInk(redownload.figures?.first?.bitmap(nil, pixels: 600), red: true),
                   "Download figures again into the cleared copy")
        let cleanupFolder = root.appendingPathComponent("expiry")
        let cleanup = Library(folder: cleanupFolder, group: nil)
        let expiring = try cleanup.store(prepared)
        let safeCopy = try cleanup.store(upgraded)
        cleanup.archive(expiring.id, now: start)
        cleanup.expireArchive(now: cutoff)
        try expect(cleanup.paper(expiring.id) == nil && !FileManager.default.fileExists(atPath: cleanup.file(expiring).path) &&
                   FileManager.default.fileExists(atPath: cleanup.file(safeCopy).path) && FileManager.default.fileExists(atPath: url.path),
                   "At 14 days remove only the archived PDF and preserve its external original")
        cleanup.archive(safeCopy.id, now: Date().addingTimeInterval(-15 * 86_400))
        let cold = Library(folder: cleanupFolder, group: nil)
        try expect(cold.shelf.papers.isEmpty && !FileManager.default.fileExists(atPath: cold.file(safeCopy).path),
                   "Remove an overdue article and its offline figures on launch")
        reopened.commit { $0.toggleCollection("River studies", for: article.id) }
        try expect(reopened.shelf.scoped(.collection("River studies")).papers.count == 1 && reopened.paper(article.id)?.collections == ["Reading list"], "Remove membership without deleting content")
        reopened.remove(article.id)
        try expect(!FileManager.default.fileExists(atPath: reopened.file(article).path) && FileManager.default.fileExists(atPath: reopened.file(pdfItem).path), "Remove only the article snapshot")
        try expect(Bridge.snapshot(at: mixedGroup)?.articleProgress == nil && Bridge.snapshot(at: mixedGroup)?.id == pdfItem.id, "Widget returns to PDF after article removal")
        if CommandLine.arguments.contains("--network") {
            let blog = URL(string: "https://hazyresearch.stanford.edu/blog/2026-11-25-platos-key")!
            let provider = NSItemProvider(item: blog as NSURL, typeIdentifier: UTType.url.identifier)
            let issue = await send(provider)
            try expect(issue == nil, "Stage blog URL with the share receiver")
            again.receive()
            while again.busy { try await Task.sleep(nanoseconds: 20_000_000) }
            guard let post = again.shelf.current else { throw ImportIssue.article }
            let saved = try JSONDecoder().decode(Article.self, from: Data(contentsOf: again.file(post)))
            try expect(again.pending == 0 && post.title == "Plato’s Key" && post.source == blog, "Import Plato’s Key from the shared inbox")
            try expect(saved.blocks.filter { $0.kind == .heading }.count >= 5 && saved.blocks.filter { $0.kind == .caption }.count >= 6, "Retain section headings and figure captions")
            try expect(saved.blocks.flatMap(\.links).count > 1 && (post.minutes ?? 0) > 3, "Retain references and estimate reading time")
            let media = saved.figures ?? []
            let charts = media.filter { $0.image != nil && !$0.caption.isEmpty }
            let links = media.filter { $0.image == nil }.compactMap { $0.link?.fragment }
            try expect(charts.count == 4 && Set(charts.compactMap(\.image)).count == 4 &&
                       charts.allSatisfy { hasInk($0.bitmap(nil, pixels: 800)) },
                       "Reopen four distinct nonblank static chart panels from the article snapshot")
            try expect(Set(charts.map(\.anchor)).count == 2 && charts.allSatisfy { saved.blocks[$0.anchor].text == $0.caption },
                       "Match paired chart panels to their two original captions")
            try expect(links == ["mx", "cx", "fig6", "ss"], "Link four dynamic diagrams to the corresponding source fragments")
            try expect(media.contains { $0.anchor == 0 && hasInk($0.bitmap(nil, pixels: 600)) }, "Save and reload the article cover image")
            again.remove(post.id)
        }
        let handoff = root.appendingPathComponent("HANDOFF.md")
        let markdown = """
        # Index handoff

        Read the **plan** and [notes](https://example.org/notes). Ignore [local](file:example) links.

        ## Follow-up

        - [x] Saved
        - [ ] Test
            - Nested

        1. Start
        2. Finish

        > A short quote

        ```swift
        let key = "value"
        ```

        | State | Count |
        | --- | --- |
        | Ready | 12 |

        ![Diagram](https://example.org/diagram.png)
        """
        let original = Data(markdown.utf8)
        try original.write(to: handoff)
        let localDocument = try await Intake.local(handoff).prepare()
        let pasted = try await Intake.markdown(markdown).prepare()
        try expect(pasted.0.title == "Index handoff" && pasted.0.hash == localDocument.0.hash && pasted.1 == original,
                   "Paste a Markdown handoff with the same title, bytes and identity as a file import")
        let noHeading = try await Intake.markdown("\n  Release notes\n\nCheck the index.").prepare()
        try expect(noHeading.0.title == "Release notes" && noHeading.0.document == .md, "Use the first meaningful line for untitled pastes")
        let clipboard = Library(folder: root.appendingPathComponent("paste"), group: nil)
        clipboard.showingDocuments = true
        let provider = NSItemProvider(object: markdown as NSString)
        clipboard.paste(provider)
        clipboard.paste(provider)
        while clipboard.busy { try await Task.sleep(for: .milliseconds(10)) }
        let firstID = clipboard.reader?.id
        try expect(firstID != nil && clipboard.shelf.documents.count == 1, "Open a single document on the first paste")
        clipboard.reader = nil
        clipboard.paste(provider)
        while clipboard.busy { try await Task.sleep(for: .milliseconds(10)) }
        try expect(clipboard.duplicatePaste == firstID && clipboard.reader == nil && clipboard.shelf.documents.count == 1,
                   "Stay on the document list when the clipboard repeats old content")
        clipboard.paste(NSItemProvider(object: "Cancelled paste" as NSString))
        clipboard.cancel()
        clipboard.paste(NSItemProvider(object: #"$\alpha+\beta$"# as NSString))
        while clipboard.busy { try await Task.sleep(for: .milliseconds(10)) }
        try expect(clipboard.reader?.title == "Math notes" && clipboard.shelf.documents.count == 2 &&
                   clipboard.duplicatePaste == nil, "Ignore a cancelled transfer and title a formula-first paste")
        let blank = try? await Intake.markdown("   ").prepare()
        let oversized = try? await Intake.markdown(String(repeating: "a", count: SharedDocument.limit + 1)).prepare()
        try expect(blank == nil && oversized == nil, "Reject empty or oversized pasted documents")
        let parsed = try DocumentText(original, format: .md)
        try expect(localDocument.0.title == "Index handoff" && localDocument.0.byline == "HANDOFF.md" &&
                   localDocument.1 == original, "Import a local Markdown handoff without changing its bytes")
        try expect(parsed.blocks.filter { $0.kind == .heading }.map(\.text) == ["Index handoff", "Follow-up"] &&
                   parsed.styles.contains { $0.level == 2 }, "Retain a navigable heading hierarchy")
        let styles = parsed.styles
        try expect(styles.filter { $0.depth > 0 }.map(\.marker) == ["☑", "☐", "•", "1.", "2."] &&
                   styles.contains { $0.depth == 2 }, "Render task markers, numbering and nested lists")
        try expect(parsed.blocks.contains { $0.kind == .quote && $0.text == "A short quote" } &&
                   parsed.blocks.contains { $0.kind == .code && $0.text.contains("let key") } &&
                   styles.contains { $0.table.count == 2 && $0.table.last?.count == 2 }, "Keep quotes, fenced code and table cells")
        let runs = styles.flatMap { $0.text.runs.map { ($0.inlinePresentationIntent, $0.link) } }
        try expect(runs.contains { $0.0?.contains(.stronglyEmphasized) == true } &&
                   runs.compactMap { $0.1?.absoluteString } == ["https://example.org/notes"] &&
                   parsed.blocks.last?.text == "Diagram", "Keep emphasis and HTTPS links, with local links and image URLs inactive")
        var request = FileRequest()
        var dismissed: FileRequest.Session?
        for _ in 0..<2 {
            request.present(documents: true)
            guard let session = request.active else { throw DocumentIssue.type }
            request.present(documents: false)
            try expect(request.active?.id == session.id && session.types.contains(.plainText) && !session.types.contains(.pdf),
                       "Reopen Files for documents after dismissal and resist a competing PDF request")
            if let dismissed {
                try expect(!request.finish(dismissed) && request.active?.id == session.id,
                           "Ignore a late Files callback after interactive dismissal and reopening")
            }
            dismissed = session
            request.active = nil
        }
        request.present(documents: false)
        guard let pdfSession = request.active else { throw ImportIssue.invalidPDF }
        try expect(pdfSession.types == [.pdf], "Return to the PDF picker after a document cancellation")
        try expect(request.finish(pdfSession) && request.active == nil && !request.finish(pdfSession),
                   "Complete each Files selection or cancellation only once")
        let docsGroup = root.appendingPathComponent("document-group")
        try FileManager.default.createDirectory(at: docsGroup, withIntermediateDirectories: true)
        let docsFolder = root.appendingPathComponent("documents")
        let docs = Library(folder: docsFolder, group: docsGroup)
        let handoffItem = try docs.store(localDocument)
        docs.open(handoffItem.id)
        try expect(docs.showingDocuments && docs.shelf.current == nil && docs.shelf.active.isEmpty &&
                   Bridge.snapshot(at: docsGroup) == nil, "A documents-only library leaves the paper widget empty")
        let reference = try docs.store(prepared)
        docs.open(reference.id)
        let oldWidget = Bridge.snapshot(at: docsGroup)
        docs.open(handoffItem.id)
        docs.commit { $0.save(handoffItem.id, Position(textFraction: 0.52), text: true) }
        docs.update(handoffItem.id) { $0.marks = [Mark(text: parsed.blocks[1].text, index: 1, rects: [])] }
        docs.renameDocument(handoffItem.id, title: "  Release handoff  ")
        docs.renameDocument(handoffItem.id, title: "  ")
        docs.renameDocument(reference.id, title: "Ignored")
        docs.refreshDocument(handoffItem.id)
        while docs.busy { try await Task.sleep(for: .milliseconds(10)) }
        try expect(docs.error == nil && docs.reader?.layoutID != nil && docs.reader?.id == handoffItem.id,
                   "Refresh an open Markdown document in place")
        let relaunched = Library(folder: docsFolder, group: docsGroup)
        try expect(relaunched.paper(handoffItem.id)?.title == "Release handoff" &&
                   relaunched.paper(reference.id)?.title == reference.title, "Rename documents only and ignore blank titles")
        try expect(relaunched.shelf.documents.first?.marks.first?.index == 1 &&
                   relaunched.shelf.documents.first?.position.textFraction == 0.52 &&
                   (try Data(contentsOf: relaunched.file(handoffItem))) == original, "Reopen the offline document with progress and highlights")
        try expect(relaunched.shelf.scoped(.all).papers.map(\.id) == [reference.id] &&
                   relaunched.shelf.scoped(.papers).papers.count == 1 && relaunched.shelf.scoped(.articles).papers.isEmpty &&
                   oldWidget?.id == reference.id && Bridge.snapshot(at: docsGroup) == oldWidget, "Reading a document never replaces the active paper or widget")
        relaunched.open(handoffItem.id)
        relaunched.handleWidget(Bridge.resumeURL)
        try expect(relaunched.reader?.id == reference.id && !relaunched.showingDocuments, "Widget navigation leaves Documents and opens the paper")
        relaunched.archive(handoffItem.id)
        try expect(relaunched.shelf.documents.isEmpty && relaunched.shelf.archived.count == 1, "Archive documents separately from the active list")
        relaunched.restore(handoffItem.id)
        try expect(try relaunched.store(localDocument).id == handoffItem.id && relaunched.shelf.documents.count == 1 &&
                   relaunched.shelf.active.count == 1, "Restore to Documents and deduplicate identical imports")
        relaunched.remove(handoffItem.id)
        try expect(!FileManager.default.fileExists(atPath: relaunched.file(handoffItem).path) &&
                   FileManager.default.fileExists(atPath: handoff.path), "Remove only Folio’s document copy")
        let sharedFile = NSItemProvider(item: handoff as NSURL, typeIdentifier: UTType.fileURL.identifier)
        let issue = await send(sharedFile)
        again.refreshInbox()
        try expect(issue == nil && again.pendingDocuments == 1 && again.pending == 0, "Route a shared Markdown file to the documents inbox")
        again.discardInbox()
        again.receive(documents: true)
        while again.busy { try await Task.sleep(for: .milliseconds(20)) }
        try expect(again.pendingDocuments == 0 && again.shelf.documents.first?.byline == "HANDOFF.md" &&
                   again.shelf.current == nil, "Keep document shares when clearing the regular inbox and import into Documents")
        if let shared = again.shelf.documents.first { again.remove(shared.id) }
        let report = """
        <html><body><h1>Report</h1><p>Ready for review. <a href="local.txt">Local</a></p>
        <script>ignored()</script><img src="https://example.org/ignored.png">
        <table><tr><td>Checks</td><td>Passed</td></tr></table></body></html>
        """
        let reportBody = try DocumentText(Data(report.utf8), format: .html)
        try expect(reportBody.blocks.map(\.text) == ["Report", "Ready for review. Local", "Checks · Passed"] &&
                   reportBody.blocks.flatMap(\.links).isEmpty, "Extract a short static HTML report without scripts, images or local links")
        for format in [DocumentFormat.txt, .log, .yaml, .yml, .json, .jsonl] {
            let snippet = "  key: 9007199254740993\n  second line"
            let layout = try DocumentText(Data(snippet.utf8), format: format)
            try expect(layout.blocks.first?.text == snippet && layout.blocks.first?.kind == (format == .txt ? .paragraph : .code),
                       "Preserve indentation and characters in ." + format.rawValue)
        }
        try expect((try? DocumentText(Data([0, 1, 2]), format: .txt)) == nil &&
                   (try? DocumentText(Data([255]), format: .md)) == nil &&
                   (try? DocumentText(Data("   ".utf8), format: .txt)) == nil &&
                   (try? DocumentText(Data(repeating: 65, count: 512_001), format: .md)) == nil,
                   "Reject binary, invalid UTF-8, empty and oversized text")
        guard let post = PhotoPost("https://twitter.com/reader/status/123/photo/2?s=20") else { throw PageIssue.unavailable }
        let one = #"{"expanded_url":"https://x.com/reader/status/123/photo/1","media_url_https":"https://pbs.twimg.com/media/A.jpg"}"#
        let two = one.replacingOccurrences(of: "/1\"", with: "/2\"").replacingOccurrences(of: "A.jpg", with: "B.jpg")
        let reply = one.replacingOccurrences(of: "123", with: "124").replacingOccurrences(of: "A.jpg", with: "C.jpg")
        try expect(post.url.absoluteString == "https://x.com/reader/status/123" &&
                   (try post.pages(in: two + reply + one + one)).map(\.lastPathComponent) == ["A.jpg", "B.jpg"],
                   "Order photo links by page, remove repeats and exclude replies")
        try expect((try? post.pages(in: two)) == nil &&
                   (try? post.pages(in: one + two.replacingOccurrences(of: "pbs.twimg.com", with: "example.org"))) == nil &&
                   (try? post.pages(in: "Sign in")) == nil, "Reject incomplete, untrusted and unavailable photo sets")
        try expect(PhotoPost("https://x.com.example.org/reader/status/123") == nil &&
                   PhotoPost("Notes\nhttps://x.com/reader/status/123") == nil, "Keep non-post input out of the photo importer")
        try await checkXArticle(post, expect)
        let xJSON = #"""
        {"tweet":{"id":"123","author":{"name":"River Lab","screen_name":"reader"},
          "article":{"title":"  Measuring the tide  ","preview_text":"Only a preview",
          "content":{"blocks":[
            {"type":"header-two","text":"At dawn"},
            {"type":"unstyled","text":"🌊 Notes here","entityRanges":[{"key":1,"offset":3,"length":5},{"key":2,"offset":9,"length":4}]},
            {"type":"atomic","text":" ","entityRanges":[{"key":3,"offset":0,"length":1}]},
            {"type":"unordered-list-item","text":"West bank"},
            {"type":"ordered-list-item","text":"Record the depth"},
            {"type":"blockquote","text":"At dusk"}],
            "entityMap":[
              {"key":"1","value":{"type":"LINK","data":{"url":"https://example.org/notes"}}},
              {"key":"2","value":{"type":"LINK","data":{"url":"javascript:alert(1)"}}},
              {"key":"3","value":{"type":"MEDIA","data":{"mediaItems":[{"mediaId":"a"},{"mediaId":"b"}]}}}]},
          "media_entities":[
            {"media_id":"b","media_info":{"original_img_url":"https://pbs.twimg.com.example.org/media/b.png"}},
            {"media_id":"a","media_info":{"original_img_url":"https://pbs.twimg.com/media/a.png"}}]}}}
        """#
        let entry = try post.lookup(Data(xJSON.utf8))
        guard let writing = entry.article else { throw PageIssue.unavailable }
        let (xPaper, xBody, xArt) = try post.articleBlocks(writing, author: entry.author)
        try expect(xPaper.title == "Measuring the tide" && xPaper.source == post.url && xPaper.postID == post.id &&
                   xPaper.isArticle && xPaper.document == nil && xBody.blocks.map(\.kind) == [.heading,.paragraph,.list,.paragraph,.quote] &&
                   xBody.blocks[3].text == "1. Record the depth", "Keep X article structure and omit card previews")
        try expect(xBody.blocks[1].links.map(\.text) == ["Notes"] && xArt.count == 1 &&
                   xArt.first?.anchor == 2 && xArt.first?.remote?.lastPathComponent == "a.png",
                   "Resolve UTF-16 links and inline media while rejecting untrusted destinations")
        try expect((try? post.lookup(Data(xJSON.replacingOccurrences(of: "123", with: "234").utf8))) == nil &&
                   (try? post.lookup(Data(xJSON.replacingOccurrences(of: "content", with: "missing").utf8))) == nil,
                   "Reject unrelated post IDs and preview-only X articles")
        let photoData = #"{"type":"photo","url":"https://pbs.twimg.com/media/page.png?name=orig"}"#
        let galleryJSON = #"{"tweet":{"id":"123","author":{"name":"R","screen_name":"reader"},"media":{"all":[\#(photoData)],"photos":[\#(photoData)]}}}"#
        let galleryPost = try post.lookup(Data(galleryJSON.utf8))
        let partialGallery = galleryJSON.replacingOccurrences(of: #""all":["#, with: #""all":[\#(photoData),"#)
        try expect(try galleryPost.photos().map(\.absoluteString) == ["https://pbs.twimg.com/media/page.png"] &&
                   (try? post.lookup(Data(partialGallery.utf8)).photos()) == nil,
                   "Accept a complete public photo fallback and reject partial sets")
        let postShelf = Library(folder: root.appendingPathComponent("saved-posts"), group: nil)
        let savedX = try postShelf.store((xPaper, try JSONEncoder().encode(xBody)))
        postShelf.archive(savedX.id)
        postShelf.showingDocuments = true
        postShelf.add(.markdown("https://x.com/reader/status/123?s=46"), fromClipboard: true)
        for _ in 0..<100 where postShelf.busy { try await Task.sleep(for: .milliseconds(10)) }
        try expect(postShelf.reader?.id == savedX.id && !postShelf.showingDocuments && !postShelf.lookupRequested &&
                   postShelf.shelf.active.count == 1, "Reopen an archived X article from a pasted post link offline")
        let fixtures = try ["First chapter", "Second chapter"].map { text -> Data in
            guard let ctx = CGContext(data: nil, width: 640, height: 800, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw PageIssue.unreadable }
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 640, height: 800))
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.textPosition = CGPoint(x: 60, y: 500)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 48)])), ctx)
            guard let image = ctx.makeImage(), let bytes = ArticleArt.encoded(image, png: true) else { throw PageIssue.unreadable }
            return bytes
        }
        let providers = fixtures.map { bytes in
            let provider = NSItemProvider()
            provider.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { done in
                done(bytes, nil)
                return nil
            }
            return provider
        }
        let pageError: Error? = await withCheckedContinuation { done in
            Receiver.accept(providers, root: group) { done.resume(returning: $0) }
        }
        again.refreshInbox()
        try expect(pageError == nil && again.pendingDocuments == 1, "Stage two shared pictures as one document")
        again.receive(documents: true)
        while again.busy { try await Task.sleep(nanoseconds: 80_000_000) }
        guard let scan = again.shelf.documents.first, scan.document == .folioscan else { throw PageIssue.unreadable }
        let paths = again.file(scan)
        let copy = try ImageDocument.load(paths)
        try expect(copy.pages.count == 2 && copy.blocks[1].text.localizedCaseInsensitiveContains("First") &&
                   copy.blocks[copy.pages[1].anchor+1].text.localizedCaseInsensitiveContains("Second"),
                   "Read both image headings offline in share order")
        try expect(try PDFDocument(data: PagePDF(file: paths).render())?.pageCount == 2, "Export both original pages as one PDF")
        let brokenSet = try? await ImageDocument.prepare(count: 2) { $0 == 0 ? fixtures[0] : Data([0]) }
        try expect(brokenSet == nil, "Reject partial imports when a page cannot be decoded")
        let oldMark = Mark(text: copy.blocks[1].text, index: 1, rects: [])
        let lost = Mark(text: "Earlier transcription", index: copy.pages[1].anchor + 1, rects: [])
        again.update(scan.id) {
            $0.title = "Study notes"
            $0.marks = [oldMark, lost]
            $0.position.textFraction = 0.37
        }
        again.refreshDocument(scan.id)
        again.cancel()
        while again.busy { try await Task.sleep(for: .milliseconds(10)) }
        try expect(again.paper(scan.id)?.layoutID == nil && FileManager.default.fileExists(atPath: paths.path),
                   "Cancel a refresh without replacing the saved copy")
        again.refreshDocument(scan.id)
        while again.busy { try await Task.sleep(for: .milliseconds(10)) }
        guard let renewed = again.paper(scan.id) else { throw ImportIssue.storage }
        let replacement = again.file(renewed)
        let rebuilt = try ImageDocument.load(replacement)
        try expect(renewed.layoutID != nil && renewed.hash == scan.hash && renewed.title == "Study notes" &&
                   renewed.position.textFraction == 0.37 && renewed.marks.first == oldMark &&
                   renewed.marks.last?.text == lost.text && renewed.marks.last?.index == rebuilt.pages[1].anchor,
                   "Keep identity, title, progress and quotes across image recognition")
        try expect(rebuilt.pages.map(\.image) == copy.pages.map(\.image) &&
                   !FileManager.default.fileExists(atPath: paths.path), "Reuse original saved image bytes and retire the old layout")
        let postCopy = try await ImageDocument.prepare(count: 1, post: post.url) { _ in fixtures[0] }
        let offlinePost = try again.store(postCopy)
        again.update(offlinePost.id) { $0.postID = nil }
        again.archive(offlinePost.id)
        again.add(.markdown("https://twitter.com/reader/status/123/photo/1"))
        while again.busy { try await Task.sleep(for: .milliseconds(10)) }
        try expect(again.reader?.id == offlinePost.id && again.paper(offlinePost.id)?.archivedAt == nil,
                   "Recognise a legacy post offline and restore the same archived copy")
        again.archive(scan.id)
        again.expireArchive(now: Date().addingTimeInterval(15 * 86_400))
        try expect(!FileManager.default.fileExists(atPath: replacement.path), "Expire image pages and transcript together")
        func equations(_ value: AttributedString) -> [MathSource.Formula] {
            MathSource.parts(value).compactMap { if case .equation(let item) = $0 { return item }; return nil }
        }
        let math = #"""
        **Rate** \(r_i^2\) and $a_{i} * b_{j}$ next to *emphasis*.

        \[
        \frac{\alpha}{\sqrt{1+x^2}}
        \]

        $$\begin{pmatrix}1 & 0 \\ 0 & 1\end{pmatrix}$$

        `$literal$` and \$5 or $10, with $x$.

        | Symbol | Meaning |
        | --- | --- |
        | $a_{ij}$ | entry |

        ~~~swift
        let s = "$x$"
        ~~~
        """#
        let typeset = try DocumentText(Data(math.utf8), format: .md)
        let expressions = typeset.styles.flatMap { equations($0.text) }
        try expect(expressions.map(\.latex) == [#"r_i^2"#, "a_{i} * b_{j}", #"\frac{\alpha}{\sqrt{1+x^2}}"#,
            #"\begin{pmatrix}1 & 0 \\ 0 & 1\end{pmatrix}"#, "x"], "Preserve delimiters, scripts and matrix rows through Markdown")
        try expect(expressions.map(\.display) == [false, false, true, true, false] &&
                   typeset.styles[0].text.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true },
                   "Separate inline and display math without removing prose styles")
        try expect(typeset.styles.contains { $0.table.flatMap { $0 }.contains { equations($0).first?.latex == "a_{ij}" } } &&
                   typeset.blocks.last?.kind == .code && typeset.blocks.last?.text.contains("$x$") == true,
                   "Preserve table formulas and fenced code")
        try expect(equations(AttributedString("From $5 to $12, and $20 more.")).isEmpty &&
                   equations(AttributedString(#"\[unclosed"#)).isEmpty, "Keep currency and unfinished formulas literal")
        try expect(!MathSource.supportsLayout(String(repeating: "{", count: 35) + String(repeating: "}", count: 35)) &&
                   !MathSource.supportsLayout(#"\frac{1}{2"#) && !MathSource.supportsLayout(#"\input{file}"#),
                   "Decline unbalanced, excessive and external commands")
        try expect(equations(AttributedString(#"\frac{1}{1+x^2}"#)).first?.display == true &&
                   equations(AttributedString(#"The path is \folder\file"#)).isEmpty,
                   "Recognise a standalone fraction without interpreting ordinary backslashes")
        let definitions = """
        f_A(i) = RMS(x_i) − b_i
        S[i,k] = f_A(i) + f_B(k)    with k = i + 1
        Ψ₁ = mean of group one − mean of group two
        """
        let fences = try DocumentText(Data("""
        ~~~
        \(definitions)
        ~~~

        ~~~python
        \(definitions)
        ~~~

        ~~~math
        \\frac{a_i}{b_i}
        ~~~
        """.utf8), format: .md)
        let eqRows = fences.styles[0].equations
        try expect(eqRows.count == 3 && eqRows[0].formula.latex.contains(#"\mathrm{RMS}"#) &&
                   eqRows[1].note == "with k = i + 1" && eqRows[2].formula.latex.contains(#"\Psi _{1}"#) &&
                   !eqRows[2].formula.display && fences.blocks[0].text.contains(definitions),
                   "Typeset grouped definitions and keep conditions, prose and original text")
        try expect(fences.styles[1].equations.isEmpty && fences.styles[2].equations.first?.formula.latex == #"\frac{a_i}{b_i}"# &&
                   MathSource.fence("x = 1\ny = 2", language: nil).isEmpty &&
                   MathSource.fence("x_i = x[j]\nreturn x_i", language: nil).isEmpty,
                   "Respect code languages, ambiguous assignments and explicit math fences")
        try expect(equations(AttributedString("Compare xⱼ to y₁₂.")).map(\.latex) == ["x_{j}", "y_{12}"],
                   "Typeset Unicode subscripts in prose")
        let derived = MathSource.fence("""
        AVG(x_A)² − AVG(x_B)² = 2 mean(t·z) + AVG(z)²
        f_A − f_B = [mean(t·z) + AVG(z)²] /
        [s_i² (f_A + f_B)]
        """, language: nil)
        try expect(derived.count == 2 && derived[0].formula.latex.contains("^{2}") &&
                   derived[1].formula.latex.contains(#"\frac{"#) && derived[1].formula.latex.contains(#"\mathrm{mean}"#),
                   "Recognise differences, powers and bracketed fractions in a mathematical fence")
        try expect(MathSource.nativeLaTeX(#"\circlearrowleft \circlearrowright"#) == "↺ ↻" &&
                   equations(AttributedString("Use x_A and x_B, keep long_key.")).map(\.latex) == ["x_A","x_B"],
                   "Support circular arrows and short indexed variables without changing identifiers")
        try expect(equations(AttributedString(#"Look inside /tmp/a_1/b_2 or C:\a_1\b_2 for outputs."#)).isEmpty,
                   "Keep bare path components out of subscript math")
        try expect(equations(AttributedString("Use e_g or i_e with x_i, p_j and $e_g$.")).map(\.latex) == ["x_i", "p_j", "e_g"],
                   "Ignore prose shorthand while preserving indexed variables and explicit TeX")
        let cells = [ImageDocument.Region("Price", CGRect(x: 0.1, y: 0.52, width: 0.1, height: 0.03)),
                     .init("Quantity", CGRect(x: 0.3, y: 0.52, width: 0.1, height: 0.03)),
                     .init("5", CGRect(x: 0.1, y: 0.45, width: 0.02, height: 0.02)),
                     .init("Body", CGRect(x: 0.55, y: 0.45, width: 0.3, height: 0.05))]
        let grouped = ImageDocument.groupingTables([CGRect(x: 0.08, y: 0.42, width: 0.36, height: 0.14)], in: cells)
        try expect(grouped.count == 2 && grouped[0].table && grouped[0].text == "Price Quantity 5" &&
                   grouped[1].text == "Body", "Keep the header and numeric cells in one table without consuming adjacent prose")
        let sampleColumns = [0.55, 0.06].flatMap { x in
            [0.1, 0.7].map { y in ImageDocument.Region(String(repeating: "word ", count: 16),
                CGRect(x: x, y: y, width: 0.38, height: 0.09)) }
        }
        let ordered = ImageDocument.readingOrder(sampleColumns)
        try expect(ordered.map(\.box.minX) == [0.06,0.06,0.55,0.55] && ordered[0].box.maxY > ordered[1].box.maxY,
                   "Read repeated body columns top to bottom and left to right")
        let formulaBox = CGRect(x: 0.2, y: 0.3, width: 0.5, height: 0.2)
        let bounds = ImageDocument.detailBounds(formulaBox, in: [
            .init("Body", CGRect(x: 0.1, y: 0.2, width: 0.6, height: 0.09))
        ], padding: 0.03)
        try expect(bounds.minY > 0.29 && bounds.contains(formulaBox), "Keep adjacent body text out of a formula crop")
        let annotated = #"""
        <html><body><p>One <span class="katex"><math><semantics><mi>duplicate</mi>
        <annotation encoding="application/x-tex">x^2</annotation></semantics></math>
        <span class="katex-html">duplicate</span></span>.</p>
        <math display="block" alttext="\sum_i x_i"><mi>sum</mi></math>
        <script type="math/tex; mode=display">\sqrt{2}</script><script>ignored()</script></body></html>
        """#
        let imported = try DocumentText(Data(annotated.utf8), format: .html)
        try expect(imported.blocks.map(\.text) == [#"One \(x^2\)."#, #"\[\sum_i x_i\]"#, #"\[\sqrt{2}\]"#],
                   "Extract a single TeX source from annotated HTML and skip executable scripts")
        let numbered = ImageDocument.structured(.init(kind: .paragraph, text: "03 Market structure", links: []))
        let bullet = ImageDocument.structured(.init(kind: .paragraph, text: "• Entry rule", links: []))
        try expect(numbered.kind == .heading && bullet.kind == .list && bullet.text == "Entry rule" &&
                   !ImageDocument.isTitle("Ordinary prose flows onto the next line."), "Restore headings and bullets without changing block indices")
        try expect(ImageDocument.isPrintedMath("E = mc²") && !ImageDocument.isPrintedMath(#"\[x = \frac{1}{2}\]"#) &&
                   !ImageDocument.isPrintedMath("The cost is $5."), "Keep printed equations separate from TeX and prices")
        let broken = Archive(folder: local)
        try Data("invalid".utf8).write(to: broken.index)
        let safe = Library(folder: local, group: group)
        let recovered = try? safe.store(prepared)
        try expect(recovered == nil && safe.error != nil, "Protect unreadable index")
        if CommandLine.arguments.contains("--network") {
            let remote = try await Intake.remote(PaperLink("1706.03762")).prepare()
            print("Remote:", remote.0.title, remote.0.byline)
            try expect(remote.0.title == "Attention Is All You Need" && remote.0.byline.contains("Vaswani") && remote.0.abstract != nil, "Live arXiv PDF + metadata")
            try expect(remote.0.hash == paper.hash, "Remote matches offline")
        }
        print("\(checks) checks passed")
    }

    static func hasInk(_ image: CGImage?, red: Bool = false) -> Bool {
        guard let image, max(image.width, image.height) >= 500,
              let context = CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 512,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: 128, height: 128))
        var count = 0
        for i in stride(from: 0, to: 128 * 512, by: 4) {
            if red ? (bytes[i] > 160 && bytes[i + 1] < 80 && bytes[i + 2] < 80) : bytes[i + 1] < 215 { count += 1 }
        }
        return count > 50
    }

    static func equationColumns(at url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let c = CGContext(url as CFURL, mediaBox: &box, nil) else { throw ImportIssue.invalidPDF }
        c.beginPDFPage(nil)
        func draw(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat = 10) {
            c.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text,
                attributes: [.font: NSFont.systemFont(ofSize: size)])), c)
        }
        for x: CGFloat in [35, 341] {
            for i in 0..<4 { draw("A line of prose in a narrow column.", x, 710 - CGFloat(i * 14)) }
            draw("More prose immediately below the formula.", x, 581)
        }
        draw("y = x + 2", 92, 600, 13)
        draw("(1)", 264, 600, 13)
        draw("z = a + b       (2)", 430, 600, 16)
        c.endPDFPage()
        c.closePDF()
    }

    static func diagram(at url: URL, topCaption: Bool = false) throws {
        var box = CGRect(x: 10, y: 20, width: 612, height: 792)
        guard let c = CGContext(url as CFURL, mediaBox: &box, nil) else { throw ImportIssue.invalidPDF }
        c.beginPDFPage(nil)
        c.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        c.fill(CGRect(x: 190, y: 400, width: 200, height: 200))
        c.setFillColor(gray: 0, alpha: 1)
        for (text, y) in [("Figure 1 shows a simple shape.", 700), ("Figure 1: Red square", topCaption ? 619 : 375), ("A closing paragraph.", 300)] {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 13)]))
            c.textPosition = CGPoint(x: 120, y: y)
            CTLineDraw(line, c)
        }
        c.endPDFPage()
        c.closePDF()
    }

    @MainActor
    static func checkXArticle(_ post: PhotoPost, _ expect: (Bool, String) throws -> Void) async throws {
        let standalone = "https://x.com/i/article/123?s=46"
        var pasteError: String?
        var linkError: String?
        do { _ = try await Intake.markdown(standalone).prepare() } catch { pasteError = error.localizedDescription }
        do { _ = try PaperLink(standalone) } catch { linkError = error.localizedDescription }
        try expect(pasteError?.contains("/status/") == true && linkError == pasteError,
                   "Ask for the original X post on standalone article paste and link entry")
        let (note, _) = try await Intake.markdown(standalone + "\nMy own notes").prepare()
        try expect(note.document == .md, "Keep Markdown prose alongside a standalone X URL")

        let json = #"""
        {"tweet":{"id":"123","author":{"name":"Test","screen_name":"test"},"article":{"title":"Walk",
          "content":{"blocks":[
            {"type":"ordered-list-item","text":"note note then map","inlineStyleRanges":[
              {"offset":0,"length":9,"style":"Bold"},{"offset":5,"length":4,"style":"ITALIC"},
              {"offset":10,"length":4,"style":"Code"},{"offset":0,"length":4,"style":"unknown"},
              {"offset":-1,"length":3,"style":"Code"}],"entityRanges":[
              {"key":2,"offset":15,"length":3},{"key":1,"offset":5,"length":4}]},
            {"type":"atomic","text":" ","entityRanges":[{"key":3,"offset":0,"length":1}]},
            {"type":"ordered-list-item","text":"😀 path","entityRanges":[
              {"key":1,"offset":1,"length":2},{"key":2,"offset":0,"length":1}]}
          ],"entityMap":[
            {"key":"1","value":{"type":"LINK","data":{"url":"https://example.org/note"}}},
            {"key":"2","value":{"type":"LINK","data":{"url":"https://example.org/map"}}},
            {"key":"3","value":{"type":"MEDIA","data":{"mediaItems":[{"mediaId":"b"}]}}}]},
          "cover_media":{"media_id":"a","media_info":{"original_img_url":"https://pbs.twimg.com/media/a?format=jpg&name=large"}},
          "media_entities":[{"media_id":"a","media_info":{"original_img_url":"https://pbs.twimg.com/media/a.jpg"}},
                            {"media_id":"b","media_info":{"original_img_url":"https://pbs.twimg.com/media/b.png"}}]}}}
        """#
        func parse(_ input: String) throws -> (Paper, Article, [ArticleArt]) {
            let entry = try post.lookup(Data(input.utf8))
            guard let body = entry.article else { throw PageIssue.unavailable }
            return try post.articleBlocks(body, author: entry.author)
        }
        let (_, body, art) = try parse(json)
        let saved = try JSONDecoder().decode(Article.self, from: JSONEncoder().encode(body))
        let line = saved.blocks[0].attributed
        try expect(line.runs.compactMap { $0.link?.lastPathComponent } == ["note", "map"],
                   "Render out-of-order X links in source order")
        let offsets = line.runs.compactMap { $0.link == nil ? nil : String(line[..<$0.range.lowerBound].characters).utf16.count }
        try expect(offsets == [8, 18], "Place repeated links exactly after list prefixes across a save and reload")
        let intents = line.runs.filter { $0.inlinePresentationIntent != nil }
        try expect(String(line[line.runs.first!.range].characters) == "1. " &&
                   intents.contains { $0.link?.lastPathComponent == "note" &&
                       $0.inlinePresentationIntent == [.stronglyEmphasized, .emphasized] } &&
                   intents.contains { $0.inlinePresentationIntent == .code && String(line[$0.range].characters) == "then" } &&
                   saved.blocks[0].styles?.count == 3, "Keep overlapping linked X emphasis and code after numbering and reload")
        try expect(saved.blocks[1].links.isEmpty, "Reject both start and end offsets inside an emoji surrogate pair")
        try expect(saved.blocks[1].text == "2. 😀 path", "Continue numbered steps across inline media")
        try expect(art.map(\.anchor) == [0, 1] && art.first?.remote?.absoluteString == "https://pbs.twimg.com/media/a.jpg",
                   "Keep a listed but unreferenced cover and normalize its format query")
        let (_, _, inline) = try parse(json.replacingOccurrences(of: #""mediaId":"b""#, with: #""mediaId":"a""#))
        try expect(inline.map(\.anchor) == [1], "Avoid duplicating an inline cover")
        let media = XPostResponse.Media.imageURL
        try expect(["jpeg", "jpg", "png", "webp"].allSatisfy { media("https://pbs.twimg.com/media/a?format=\($0)") != nil } &&
                   media("https://pbs.twimg.com/media/a?format=svg") == nil &&
                   media("https://pbs.twimg.com/media/a/b?format=png") == nil &&
                   media("https://pbs.twimg.com.example.org/media/a?format=png") == nil,
                   "Limit query-based X images to the trusted host, path and raster formats")
        let legacy = #"{"blocks":[{"kind":"paragraph","text":"old","links":[{"text":"old","destination":"https://example.org"}]}]}"#
        let old = try JSONDecoder().decode(Article.self, from: Data(legacy.utf8))
        try expect(old.blocks[0].attributed.runs.first?.link?.host == "example.org", "Render saved links without offsets")
    }

    static func fixture(at url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let c = CGContext(url as CFURL, mediaBox: &box, nil) else { throw ImportIssue.invalidPDF }
        for page in 1...6 {
            c.beginPDFPage(nil)
            for i in 1...12 {
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: i % 2 == 1 ? "\(page).\(i) Example Section" : "A paragraph of sample text for a paper.", attributes: [.font: NSFont.systemFont(ofSize: 16)]))
                c.textPosition = CGPoint(x: 60, y: 750 - 50 * i)
                CTLineDraw(line, c)
            }
            c.endPDFPage()
        }
        c.closePDF()
    }
}

extension Checks {
    @MainActor
    static func checkOverviews(_ root: URL, _ expect: (Bool, String) throws -> Void) async throws {
        for route in ["abs/@", "pdf/@", "pdf/@.pdf", "overview/@", "overview/@.md", "@"] {
            for id in ["2405.07987v2", "hep-th/9711200", "math.GT/0309136v1", "1706.0376"] {
                let path = route.replacingOccurrences(of: "@", with: id)
                let paper = try PaperLink("https://alphaxiv.org/\(path)?ref=ignored#notes")
                try expect(paper.arxiv == id && paper.pdf.absoluteString == "https://arxiv.org/pdf/\(id)", "Import alphaXiv \(path)")
            }
        }
        for path in ["PDF/math.GT/0309136v1.PDF", "OverView/math.GT/0309136v1.Md", "ABS/math.GT/0309136v1"] {
            let paper = try PaperLink("https://www.alphaxiv.org/" + path)
            try expect(paper.arxiv == "math.GT/0309136v1", "Ignore route and extension case while preserving the ID in \(path)")
        }
        for host in ["docs.alphaxiv.org", "blog.alphaxiv.org"] {
            let url = "https://\(host)/abs/2405.07987"
            let article = try PaperLink(url)
            try expect(article.arxiv == nil && article.pdf.absoluteString == url, "Keep \(host) links as web articles")
        }
        for host in ["https://alphaxiv.org.evil.com", "https://evil-alphaxiv.org", "https://alphaxiv.com",
                     "http://alphaxiv.org", "https://alphaxiv.org@other.org", "https://alphaxiv.org:8042"] {
            try expect((try? PaperLink(host + "/abs/2405.07987")) == nil, "Reject \(host)")
        }
        let id = "2405.07987v2"
        let link = AlphaXivLink.absURL(id)!
        try expect(AlphaXivLink.canonicalID("hep-th/9711200v3") == "hep-th/9711200" &&
                   link.absoluteString == "https://www.alphaxiv.org/abs/2405.07987" &&
                   AlphaXivLink.overviewURL(id)?.path == "/overview/2405.07987" &&
                   AlphaXivLink.overviewMarkdownURL(id)?.path == "/overview/2405.07987.md" &&
                   AlphaXivLink.absURL("../other") == nil, "Build canonical alphaXiv destinations")
        let group = root.appendingPathComponent("overview-share")
        let shared = URL(string: "https://www.alphaxiv.org/overview/\(id).md")!
        let issue: Error? = await withCheckedContinuation { done in
            Receiver.accept([NSItemProvider(item: shared as NSURL, typeIdentifier: UTType.url.identifier)], root: group) {
                done.resume(returning: $0)
            }
        }
        let staged = try FileManager.default.contentsOfDirectory(at: Bridge.inbox(group), includingPropertiesForKeys: nil)
        try expect(issue == nil && staged.count == 1 && (try? String(contentsOf: staged[0], encoding: .utf8)) == "https://arxiv.org/pdf/\(id)",
                   "Share extension stages only the versioned arXiv PDF link")
        let md = Data("## Overview\n\nThe value $x_1$ matters.".utf8)
        try Intake.validateOverview(md)
        let parsed = try DocumentText.read(md, format: .markdown)
        try expect(parsed.styles.first?.level == 2 && parsed.blocks.last?.text.contains("x_1") == true, "H2 overview with inline math")
        for invalid in [Data(), Data(" \n".utf8), Data([255]), Data([65, 0]), Data(" \n<!DOCTYPE html>".utf8),
                        Data("<HTML lang=en>".utf8), Data(repeating: 65, count: 512_001)] {
            try expect((try? Intake.validateOverview(invalid)) == nil, "Reject invalid overview (\(invalid.count) bytes)")
        }
        try expect((try? Intake.validateOverview(md, mime: "text/html")) == nil, "Reject HTML response type")
        let folder = root.appendingPathComponent("overview")
        let db = Library(folder: folder, group: nil)
        let mark = Mark(text: "one\ntwo", index: 1, rects: [])
        let paper = Paper(title: "Title", byline: "", arxiv: id, hash: "fixture", count: 3, position: Position(index: 1), marks: [mark])
        let pdf = Data("unchanged".utf8)
        _ = try db.store((paper, pdf))
        let notes = ReadingNotes.markdown(paper, page: 2, link: link, marks: [mark, mark])
        try expect(notes.components(separatedBy: "## Page 2").count == 2 && notes.contains(link.absoluteString) &&
                   ReadingNotes.quote(paper, mark: mark) == "Title · Page 2\n\n> one\n> two", "Group notes by page and quote every line")
        let index = Archive(folder: folder).index
        let initial = try Data(contentsOf: index)
        try db.saveOverview(md, for: paper.id)
        let entries = await StorageEntry.scan([(paper, db.file(paper))])
        try expect(db.hasOverview(paper.id) && entries.first?.bytes == pdf.count + md.count &&
                   Library(folder: folder, group: nil).hasOverview(paper.id), "Reopen overview and include it in storage")
        db.removeOverview(paper.id)
        try expect(!db.hasOverview(paper.id) && db.overviewRevision == 2 && db.paper(paper.id) == paper &&
                   (try? Data(contentsOf: db.file(paper))) == pdf && (try? Data(contentsOf: index)) == initial,
                   "Remove overview without changing progress, marks or source")
        try db.saveOverview(md, for: paper.id)
        db.remove(paper.id)
        try expect(!db.hasOverview(paper.id) && (try? db.saveOverview(md, for: paper.id)) == nil, "Delete sidecar and reject late completion")
        _ = try db.store((paper, pdf))
        try db.saveOverview(md, for: paper.id)
        db.archive(paper.id, now: .distantPast)
        db.expireArchive()
        try expect(!db.hasOverview(paper.id) && db.paper(paper.id) == nil, "Expire archived paper and overview together")
    }
}

private final class MemoryStore: SecretStore {
    private var key: String?
    func load() -> String? { key }
    func save(_ value: String) throws {
        let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
        key = clean.isEmpty ? nil : clean
    }
    func delete() throws { key = nil }
}

private final class FixtureHTTP: HTTPTransport {
    var requests: [URLRequest] = []
    var status = 200
    var mime = "application/json"
    var failure: Error?
    var body: Data?
    var result: [String: Any] = ["tools": [["name": "get_hot_feed"]]]
    var atom: Data?
    var daily: Data?
    var overviewStatus = 404
    var overview = Data()
    var limits: [Int] = []

    func send(_ request: URLRequest, limit: Int) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        limits.append(limit)
        if let failure { throw failure }
        let url = request.url!
        func reply(_ data: Data, _ status: Int, _ mime: String) -> (Data, HTTPURLResponse) {
            (data, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": mime])!)
        }
        if url.host == "www.alphaxiv.org" { return reply(overview, overviewStatus, "text/markdown") }
        if url.host == "huggingface.co", let daily { return reply(daily, 200, "application/json") }
        if url.host == "export.arxiv.org", let atom { return reply(atom, 200, "application/atom+xml") }
        if let body { return reply(body, status, mime) }
        let requestData = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        let response: [String: Any] = ["jsonrpc": "2.0", "id": requestData["id"]!, "result": result]
        return try reply(JSONSerialization.data(withJSONObject: response), status, mime)
    }
}

extension Checks {
    @MainActor
    static func checkClient(_ expect: (Bool, String) throws -> Void) async throws {
        let store = MemoryStore()
        try store.save("  sample\n")
        try expect(store.load() == "sample", "Trim a device credential")
        try store.save("replacement")
        try expect(store.load() == "replacement", "Replace a credential")
        try store.save(" \n")
        try expect(store.load() == nil, "Empty input clears a credential")
        try store.save("sample")
        try store.delete()
        try expect(store.load() == nil, "Forget a credential")

        let http = FixtureHTTP()
        let client = AlphaXivClient(key: "sample", transport: http)
        let names = try await client.listTools()
        let sent = http.requests[0]
        try expect(names == ["get_hot_feed"] && sent.httpMethod == "POST" && sent.url?.absoluteString == "https://api.alphaxiv.org/mcp/v1" &&
                   sent.value(forHTTPHeaderField: "Authorization") == "Bearer sample" &&
                   sent.value(forHTTPHeaderField: "MCP-Protocol-Version") == "2025-11-25" &&
                   sent.timeoutInterval == 20 && http.limits == [2_000_000], "Test connection via pinned JSON-RPC tools/list")
        for host in ["http://api.alphaxiv.org", "https://api.alphaxiv.org.evil.com", "https://api.alphaxiv.org:9090",
                     "https://www.alphaxiv.org", "https://api.alphaxiv.org@other.example"] {
            try expect((try? client.request(to: URL(string: host + "/mcp/v1")!, body: Data())) == nil, "Reject non-pinned MCP destination")
        }
        let json = #"{"jsonrpc":"2.0","id":"b","result":{"tools":[]}}"#
        let split = json.replacingOccurrences(of: #","result""#, with: ",\r\ndata: \"result\"")
        for payload in ["data: \(json)\n\n", ": ping\r\n\r\ndata: [DONE]\r\n\r\ndata: {\"id\":\"a\"}\r\n\r\nevent: message\r\ndata: \(split)\r\n\r\n"] {
            let response = try AlphaXivClient.decode(Data(payload.utf8), mime: "text/event-stream", id: "b")
            try expect(response["tools"] != nil, "Decode matching SSE response across lines and frames")
        }
        try expect((try? AlphaXivClient.decode(Data(json.utf8), mime: "application/json", id: "a")) == nil, "Ignore responses for other requests")
        func mapped(_ expected: AlphaXivError) async throws {
            do {
                _ = try await client.listTools()
                try expect(false, "Unexpected tools/list success")
            } catch let error as AlphaXivError { try expect(error == expected, "Map response to \(expected)") }
        }
        for status in [401, 403, 429] {
            http.status = status
            try await mapped(status == 429 ? .rateLimited : .unauthorized)
        }
        http.status = 200
        http.result = ["isError": true, "tools": [["name": "get_hot_feed"]]]
        try await mapped(.malformed)
        http.body = Data("{".utf8)
        try await mapped(.malformed)
        http.body = Data(repeating: 32, count: 2_000_001)
        try await mapped(.malformed)
        http.failure = URLError(.timedOut)
        try await mapped(.offline)
        http.failure = URLError(.cancelled)
        do {
            _ = try await client.listTools()
            try expect(false, "Cancellation should propagate")
        } catch is CancellationError { try expect(true, "Keep cancellation distinct from offline") }

        let fallback = FixtureHTTP()
        let id = "2405.07987"
        do {
            _ = try await Intake.fetchOverview(arxiv: id, transport: fallback, secrets: store)
            try expect(false, "Missing overview should fail")
        } catch OverviewIssue.unavailable {
            try expect(fallback.requests.count == 1 && fallback.requests[0].value(forHTTPHeaderField: "Authorization") == nil,
                       "No credential or MCP request for anonymous 404")
        }
        try store.save("sample")
        fallback.result = ["content": [["type": "text", "text": "## Companion"]]]
        for status in [404, 200] {
            fallback.overviewStatus = status
            fallback.overview = Data("<html>".utf8)
            let data = try await Intake.fetchOverview(arxiv: id, transport: fallback, secrets: store)
            let request = fallback.requests.last!
            try expect(data == Data("## Companion".utf8) && request.url?.host == "api.alphaxiv.org" &&
                       String(decoding: request.httpBody!, as: UTF8.self).contains("get_paper_content"),
                       "Use authenticated manual fallback for missing or invalid public Markdown")
        }
        fallback.overview = Data("## Public".utf8)
        let before = fallback.requests.count
        let data = try await Intake.fetchOverview(arxiv: id, transport: fallback, secrets: store)
        try expect(data == fallback.overview && fallback.requests.count == before + 1 && fallback.limits.last == 512_000 &&
                   fallback.requests.last?.value(forHTTPHeaderField: "Authorization") == nil, "Public success bypasses MCP even when connected")
    }
}

extension Checks {
    @MainActor
    static func checkDiscovery(_ expect: (Bool, String) throws -> Void) async throws {
        let daily = Data("""
        [{"publishedAt":"2026-02-04T15:10:07.000Z","paper":{"id":"2405.07987v1","title":"First","summary":"Abstract",
         "authors":[{"name":"Ada"},{"name":"Bo"}],"upvotes":31}},
         {"paper":{"id":"2405.07987","title":"Other version"}},
         {"paper":{"id":"1706.03762"},"title":"Minimal"},
         {"paper":{"id":"invalid","title":"Skip"}},
         {"paper":{"id":"2201.00001"}},null]
        """.utf8)
        let list = try DiscoveryAPI.daily(daily)
        try expect(list.map(\.id) == ["2405.07987", "1706.03762"] && list[0].arxivID == "2405.07987v1" &&
                   list[0].byline == "Ada, Bo" && list[0].summary == "Abstract" && list[0].upvotes == 31 &&
                   list[0].publishedAt != nil && list[1].byline.isEmpty, "Normalize Daily Papers with duplicate versions and missing fields")
        let atom = Data("""
        <feed xmlns="http://www.w3.org/2005/Atom"><title>Search</title>
        <entry><id>http://arxiv.org/abs/hep-th/9711200v2</id><title> A
        multiline title </title><author><name> A.   B. </name></author><author><name>C.</name></author>
        <summary> Some &amp;
          more </summary><published>2020-06-02T00:00:00Z</published></entry>
        <entry><id>https://arxiv.org/abs/1706.03762</id><title>B</title></entry>
        <entry><id>https://example.org/abs/2405.07987</id><title>C</title></entry></feed>
        """.utf8)
        let results = try AtomFeed.read(atom)
        try expect(results.count == 2 && results[0].id == "hep-th/9711200" && results[0].title == "A multiline title" &&
                   results[0].summary == "Some & more" && results[0].byline == "A. B., C." && results[0].publishedAt != nil &&
                   results[1].byline.isEmpty && results[1].summary.isEmpty, "Parse Atom namespaces, legacy ids and irregular whitespace")
        for bad in ["<feed><entry>", "<html/>", "<!DOCTYPE feed><feed/>"] {
            try expect((try? AtomFeed.read(Data(bad.utf8))) == nil, "Reject invalid Atom feed")
        }
        let active = Paper(title: "A", byline: "", arxiv: "2405.07987", hash: "a", count: 1)
        let archived = Paper(title: "B", byline: "", arxiv: "1706.03762", hash: "b", count: 2, archivedAt: Date())
        try expect(Shelf(papers: [active, archived]).savedArxivIDs == Set([list[0].id]), "Match saved versions and exclude archived papers")

        let store = MemoryStore()
        let http = FixtureHTTP()
        http.body = daily
        http.atom = atom
        let model = DiscoverClient(store: store, transport: http)
        let now = Date()
        let first = try await model.load(.hot, now: now)
        let hit = try await model.load(.hot, now: now.addingTimeInterval(1199))
        try expect(first.items == list && hit.cached && http.requests.count == 1 && http.limits == [1_000_000] &&
                   http.requests[0].url?.host == "huggingface.co" && http.requests[0].timeoutInterval == 15, "Cache Daily Papers for twenty minutes")
        let expired = try await model.load(.hot, now: now.addingTimeInterval(1200))
        _ = try await model.load(.hot, refresh: true, now: now.addingTimeInterval(1201))
        try expect(!expired.cached && http.requests.count == 3, "Expire or explicitly refresh the feed")
        let search = try await model.load(.search("C++ & ML"))
        let url = http.requests.last!.url!
        try expect(search.items == results && url.host == "export.arxiv.org" && url.absoluteString.contains("%2B%2B") &&
                   url.absoluteString.contains("%26") && http.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil },
                   "Escape user query and keep public providers anonymous")
        http.body = nil
        http.status = 401
        do { try await model.connect("rejected"); try expect(false, "Unexpected connection") }
        catch AlphaXivError.unauthorized { try expect(!model.connected && store.load() == nil, "Do not save rejected credentials") }
        http.status = 200
        try await model.connect("sample")
        http.result = ["structuredContent": ["papers": [["arxivId": "2405.07987v2", "title": "One"], ["id": "bad", "title": "Skip"]]]]
        let hot = try await model.load(.hot, now: now.addingTimeInterval(1202))
        try expect(model.connected && !hot.cached && hot.items.map(\.id) == [list[0].id] && hot.items.first?.source == .alphaXiv,
                   "Connect and replace cached Daily Papers with structured MCP feed")
        let client = AlphaXivClient(key: "sample", transport: http)
        let papers: [[String: Any]] = [
            ["id": "2405.07987", "title": "First", "results": "Plain text", "publishedAt": "2026-12-23T12:34:56.789Z"],
            ["id": "1706.03762", "title": "Second", "data": ["score": 4]]
        ]
        http.result = ["structuredContent": ["papers": [], "results": papers]]
        let recovered = try await client.hotFeed()
        try expect(recovered.map(\.id) == ["2405.07987", "1706.03762"], "Skip empty wrappers and retain rows with results or data metadata")
        let seconds = recovered.first?.publishedAt?.timeIntervalSince1970 ?? 0
        try expect(abs(seconds.truncatingRemainder(dividingBy: 1) - 0.789) < 0.001, "Preserve fractional seconds in MCP dates")
        let markdown = "[First (2026)](https://arxiv.org/abs/2405.07987) [Skip](https://example.org) " +
            "[Second](https://alphaxiv.org/abs/1706.03762)\n[Third](https://arxiv.org/abs/hep-th/9711200)"
        http.result = ["content": [["type": "text", "text": markdown]]]
        let links = try await client.hotFeed()
        try expect(links.map(\.title) == ["First (2026)", "Second", "Third"], "Read all valid paper links in order across Markdown lines")
        let rows = (10000...10017).map { ["id": "2405.\($0)", "title": "Title \($0)"] }
        let payload = String(decoding: try JSONSerialization.data(withJSONObject: rows), as: UTF8.self)
        http.result = ["content": [["type": "text", "text": payload]]]
        let personal = try await model.load(.forYou)
        try expect(personal.items.count == 15 && personal.items.first?.id == "2405.10000", "Bound JSON-encoded personalized results")
        http.result = ["content": [["type": "text", "text": "[Paper](https://arxiv.org/abs/2405.07987v1)"]]]
        let related = try await model.load(.search("Selected title"))
        let body = String(decoding: http.requests.last!.httpBody!, as: UTF8.self)
        try expect(related.items.first?.id == "2405.07987" && body.contains("discover_papers") && body.contains("Selected title"),
                   "Parse linked MCP paper and send only the selected query")
        http.result = ["content": [["type": "text", "text": "{bad"]]]
        http.daily = Data("[]".utf8)
        let unsupported = try await model.load(.hot, refresh: true)
        try expect(unsupported.items.isEmpty, "Ignore unrecognized feed entries safely")
        http.daily = daily
        let substitute = try await model.load(.hot)
        try expect(!substitute.cached && substitute.items == list && substitute.notice != nil &&
                   http.requests.last?.value(forHTTPHeaderField: "Authorization") == nil, "Recover empty Hot with labeled anonymous Daily Papers")
        let noPersonal = try await model.load(.forYou, refresh: true)
        try expect(noPersonal.items.isEmpty && noPersonal.notice != nil && http.requests.last?.url?.host == "api.alphaxiv.org",
                   "Never substitute public results for personalized recommendations")
        let fallback = try await model.load(.search("attention"))
        try expect(fallback.items == results && fallback.notice != nil && http.requests.last?.url?.host == "export.arxiv.org" &&
                   http.requests.last?.value(forHTTPHeaderField: "Authorization") == nil, "Retry empty connected searches anonymously on arXiv")

        let ids = #"{"papers":[{"universal_paper_id":"1706.03762"},{"universal_paper_id":"hep-th/9711200v2"},{"universal_paper_id":"1706.03762v2"},{"universal_paper_id":"bad"}]}"#
        http.result = ["content": [["type": "text", "text": ids]]]
        let start = http.requests.count
        let ranked = try await model.load(.hot)
        let lookup = http.requests.last!
        try expect(!ranked.cached && ranked.items.map(\.title) == ["B", "A multiline title"] && ranked.notice == nil &&
                   ranked.items.allSatisfy { $0.source == .alphaXiv } && ranked.items.last?.byline == "A. B., C.",
                   "Resolve ID-only rankings in recommendation order, deduplicating versions")
        try expect(http.requests.count == start + 2 && lookup.url?.host == "export.arxiv.org" && http.limits.last == 1_000_000 &&
                   lookup.value(forHTTPHeaderField: "Authorization") == nil && lookup.url?.query == "id_list=1706.03762,hep-th/9711200&max_results=15",
                   "Make one anonymous metadata request for validated IDs only")
        try expect(ranked.items.last?.arxivID == "hep-th/9711200v2", "Keep the requested paper version after a canonical lookup")
        _ = try await DiscoveryAPI(transport: http).metadata(for: ["1706.03762v3", "hep-th/9711200v2"])
        try expect(http.requests.last?.url?.query == "id_list=1706.03762,hep-th/9711200&max_results=15",
                   "Canonicalize modern and legacy IDs at the metadata request boundary")
        http.result = ["structuredContent": ["papers": [["universal_paper_id": "2405.07987v1"], ["universal_paper_id": "1706.03762"]]]]
        let partial = try await model.load(.forYou)
        try expect(partial.items.map(\.title) == ["arXiv 2405.07987v1", "B"] && partial.notice != nil,
                   "Keep versioned links and successful matches when some metadata is missing")
        http.result["content"] = [["type": "text", "text": "[First](https://arxiv.org/abs/2405.07987) [Second](https://arxiv.org/abs/1706.03762)"]]
        let complete = try await model.load(.forYou)
        try expect(!complete.cached && complete.items.map(\.title) == ["First", "Second"] && http.requests.last?.url?.host == "api.alphaxiv.org",
                   "Retry partial feeds and prefer complete MCP rows before sending IDs elsewhere")

        let numbered = """
        1. [ID=1706.03762] **Attention Is All
        You Need**. Published 2017-06-12 by Example · 12 votes: Example summary.
        2. [ID=bad] **Ignore**
        3. **Legacy** (2 votes)
        - arXiv Id: 2405.07987
        - Authors: A, B
        - Abstract: Wrapped
        text.
        """
        http.result = ["content": [["type": "text", "text": numbered]]]
        let attention = try await model.load(.search("attention"))
        try expect(!attention.cached && attention.items.map(\.title) == ["Attention Is All You Need", "Legacy"] &&
                   attention.items.map(\.byline) == ["Example", "A, B"] && attention.items.map(\.summary) == ["Example summary.", "Wrapped text."] &&
                   attention.items.first?.publishedAt != nil && http.requests.last?.url?.host == "api.alphaxiv.org",
                   "Read numbered and multiline discover_papers text without caching the earlier fallback")
        http.result = ["structuredContent": ["papers": [["link": "/overview/1706.03762v3.md"], ["link": "/pdf/hep-th/9711200v2.pdf"]]]]
        let relative = try await client.hotFeed()
        try expect(relative.map(\.arxivID) == ["1706.03762v3", "hep-th/9711200v2"] && relative.map(\.title) == ["B", "A multiline title"],
                   "Resolve relative overview and PDF links with versions")
        http.result = ["content": [["type": "text", "text": #"{"papers":["1706.03762","hep-th/9711200","invalid","1706.03762v2"]}"#]]]
        let bare = try await client.forYouFeed()
        try expect(bare.map(\.title) == ["B", "A multiline title"] && bare.allSatisfy { $0.source == .alphaXiv },
                   "Resolve bare string ID arrays without duplicates or invalid IDs")

        let mixed = """
        [First](/overview/2405.07987)
        2. [ID=1706.03762] **Second**. Published 2017-06-12 by A: Wrapped
        summary.
        3. [Third](/pdf/hep-th/9711200.pdf) [Duplicate](/abs/1706.03762v2)
        4. [ID=1512.03385] **Fourth**
        """
        http.result = ["content": [["type": "text", "text": mixed]]]
        let ordered = try await client.discoverPapers(query: "mixed")
        try expect(ordered.map(\.title) == ["First", "Second", "Third", "Fourth"] && ordered[1].summary == "Wrapped summary.",
                   "Keep interleaved numbered and Markdown papers in order without leaking links into summaries")
        let legacy = "1. **Legacy**\r\n\r\n- arXiv Id: `hep-th/9711200v2`,\r\n- Authors: A\r\n2. **Modern**\r\n- arXiv Id: 1706.03762."
        http.result = ["content": [["type": "text", "text": legacy]]]
        let cleaned = try await client.discoverPapers(query: "legacy")
        try expect(cleaned.map(\.arxivID) == ["hep-th/9711200v2", "1706.03762"] && cleaned.first?.byline == "A",
                   "Read backticked and punctuated IDs with bullet metadata after a blank line")
        for newline in ["\n", "\r\n", "\r"] {
            let footer = ["1. [ID=1706.03762] **Paper**. Published 2017-06-12 by A: Clean", "summary.", "", "Showing top 1 result."].joined(separator: newline)
            http.result = ["content": [["type": "text", "text": footer]]]
            let isolated = try await client.discoverPapers(query: "footer")
            try expect(isolated.first?.summary == "Clean summary.", "Exclude the feed footer after a blank line with \(newline.debugDescription)")
        }
        http.daily = nil
        http.status = 429
        let backup = try await model.load(.search("Backup"))
        try expect(backup.items == results && backup.notice != nil && http.requests.last?.url?.host == "export.arxiv.org" &&
                   http.requests.last?.value(forHTTPHeaderField: "Authorization") == nil, "Retry rate-limited search on arXiv without credentials")
        try model.forget()
        http.status = 200
        http.body = daily
        let reset = try await model.load(.hot)
        try expect(!model.connected && store.load() == nil && !reset.cached && reset.items == list, "Forget key and discard personalized cache")
    }
}

extension Checks {
    @MainActor
    static func checkDiscoveryWidget(_ root: URL, _ expect: (Bool, String) throws -> Void) throws {
        let group = root.appendingPathComponent("widget-group")
        try FileManager.default.createDirectory(at: group, withIntermediateDirectories: true)
        let current = group.appendingPathComponent("current.json")
        let discover = group.appendingPathComponent("discover.json")
        let picks = DiscoverSnapshot.example.picks
        let many = picks + picks
        let snapshot = DiscoverSnapshot(updatedAt: Date(timeIntervalSince1970: 100), picks: many)
        try expect(snapshot.picks == picks && picks.count == 3, "Cap research picks at three")
        struct Unbounded: Encodable { var updatedAt: Date; var picks: [DiscoverPick] }
        let raw = try JSONEncoder().encode(Unbounded(updatedAt: snapshot.updatedAt, picks: many))
        let decoded = try JSONDecoder().decode(DiscoverSnapshot.self, from: raw)
        try expect(decoded == snapshot, "Cap decoded snapshots as well as new ones")
        try Bridge.publish(.example, at: group)
        let original = try Data(contentsOf: current)
        try Bridge.publishDiscover(snapshot, at: group)
        try expect(Bridge.discoverSnapshot(at: group) == snapshot && (try? Data(contentsOf: current)) == original,
                   "Publish Research picks without touching current.json")
        let saved = try Data(contentsOf: discover)
        try Bridge.publish(nil, at: group)
        try expect((try? Data(contentsOf: discover)) == saved && Bridge.snapshot(at: group) == nil,
                   "Resume updates leave discover.json byte-for-byte unchanged")
        try Bridge.publishDiscover(nil, at: group)
        try Bridge.publishDiscover(nil, at: group)
        try expect(Bridge.discoverSnapshot(at: group) == nil && !FileManager.default.fileExists(atPath: discover.path),
                   "Clearing picks removes only their own snapshot")
        try expect(Bridge.widgetKind == "FolioReading" && Bridge.discoverWidgetKind == "FolioDiscover" &&
                   Bridge.resumeURL.absoluteString == "folio-reader://resume" &&
                   Bridge.widgetRoute(Bridge.resumeURL) == .resume, "Preserve the installed Continue reading widget and URL")
        try expect(Bridge.discoverURL.absoluteString == "folio-reader://discover" &&
                   Bridge.widgetRoute(Bridge.discoverURL) == .discover(nil) &&
                   Bridge.widgetRoute(URL(string: "folio-reader://discover/2405.07987")!) == .discover("2405.07987"),
                   "Route Discover and modern paper links")
        let legacy = Bridge.discoverURL(for: "hep-th/9711200v2")!
        try expect(legacy.absoluteString.contains("%2F") && Bridge.widgetRoute(legacy) == .discover("hep-th/9711200") &&
                   Bridge.widgetRoute(URL(string: "folio-reader://discover/hep-th/9711200")!) == .discover("hep-th/9711200"),
                   "Route encoded and literal legacy paths")
        try expect(Bridge.discoverURL(for: "bad/path") == nil &&
                   Bridge.widgetRoute(URL(string: "folio-reader://discover/invalid")!) == nil &&
                   Bridge.widgetRoute(URL(string: "https://discover/2405.07987")!) == nil, "Reject malformed widget routes")
        let db = Library(folder: root.appendingPathComponent("widget-shelf"), group: group)
        let paper = Paper(title: "Reading", byline: "", hash: "test", count: 2)
        _ = try db.store((paper, Data("reading".utf8)))
        let items = many.compactMap { DiscoverItem(arxivID: $0.id, title: $0.title, byline: $0.byline, source: .arxiv) }
        db.publishDiscover([items[1]], from: .forYou)
        try expect(Bridge.discoverSnapshot(at: group)?.picks == [picks[1]], "For You can populate Research picks")
        db.publishDiscover(items, from: .hot)
        let curated = try Data(contentsOf: discover)
        db.publishDiscover([items[1]], from: .search("ad hoc"))
        try expect((try? Data(contentsOf: discover)) == curated, "Keep curated picks unchanged after a search")
        for feed in [DiscoverFeed.hot, .forYou, .search("no results")] {
            db.publishDiscover([], from: feed)
            try expect((try? Data(contentsOf: discover)) == curated, "Keep curated picks unchanged after empty \(feed)")
        }
        try expect(Bridge.widgetRoute(Bridge.discoverURL)?.opensDiscover == true &&
                   Bridge.widgetRoute(legacy)?.opensDiscover == true && Bridge.widgetRoute(Bridge.resumeURL)?.opensDiscover == false,
                   "Keep the Discover sheet open only for Discover routes")
        db.handleWidget(Bridge.discoverURL(for: picks[1].id)!)
        try expect(Bridge.discoverSnapshot(at: group)?.picks == picks && db.discoverPick?.id == picks[1].id &&
                   db.discoverRequest == 1 && db.reader == nil && db.resumeRequest == 0, "Focus a pick without opening or changing a saved paper")
        db.handleWidget(Bridge.discoverURL(for: picks[2].id)!)
        try expect(db.discoverPick?.id == picks[2].id && db.discoverRequest == 2, "A second widget link focuses the new pick")
        db.handleWidget(Bridge.resumeURL)
        try expect(db.reader?.id == paper.id && db.resumeRequest == 1 && db.discoverRequest == 2, "Resume still opens the current paper")
        db.clearDiscover()
        db.handleWidget(legacy)
        try expect(db.discoverRequest == 3 && db.discoverPick == nil && Bridge.discoverSnapshot(at: group) == nil &&
                   Bridge.snapshot(at: group)?.id == paper.id, "Stale picks open Discover after logout without affecting resume")
    }
}
