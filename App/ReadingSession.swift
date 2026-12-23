import PDFKit
import SwiftUI

@MainActor
final class ReadingSession: ObservableObject {
    let view = PDFView()
    let document: PDFDocument?
    @Published var position: Position
    @Published var textMode: Bool
    @Published var marks: [Mark]
    @Published var selected = false
    private var rendered: [UUID: [(PDFPage, PDFAnnotation)]] = [:]
    private var ready = false
    private var restoreToken = UUID()

    init(paper: Paper, url: URL) {
        document = PDFDocument(url: url)
        position = paper.position
        textMode = paper.textMode
        marks = paper.marks
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.displaysPageBreaks = true
        view.backgroundColor = .clear
        view.document = document
        view.autoScales = true
        for mark in marks { render(mark) }
    }
    func restore() {
        guard !textMode else { return }
        ready = false
        let token = UUID()
        restoreToken = token
        Task { @MainActor [weak self] in
            for _ in 0..<30 {
                try? await Task.sleep(nanoseconds: 20_000_000)
                guard let self, self.restoreToken == token, !self.textMode else { return }
                if self.view.bounds.width > 1 && self.view.scaleFactorForSizeToFit > 0 {
                    self.place()
                    // PDFKit changes the scroll offset after the destination.
                    // Ignore samples from the old viewport until layout catches up.
                    let target = self.document?.page(at: self.position.index)
                    for attempt in 0..<15 {
                        if self.sampledPage == target { break }
                        try? await Task.sleep(nanoseconds: 20_000_000)
                        guard self.restoreToken == token, !self.textMode else { return }
                        if attempt == 5, let target, !self.view.visiblePages.contains(target) { self.place() }
                    }
                    self.ready = true
                    return
                }
            }
        }
    }
    private func place() {
        guard let page = document?.page(at: position.index) else { return }
        if !view.autoScales { view.autoScales = true }
        if position.zoom > 1.01 { view.scaleFactor = view.scaleFactorForSizeToFit * position.zoom }
        let bounds = page.bounds(for: .cropBox)
        let point = CGPoint(x: position.x ?? bounds.minX, y: position.y ?? bounds.maxY)
        view.go(to: PDFDestination(page: page, at: point))
    }
    private var sampledPage: PDFPage? {
        #if os(iOS)
        // On iPhone currentDestination can follow the lower edge of the viewport.
        // Restoring that point at the top advances the reader on every reopen.
        guard view.window != nil, !view.bounds.isEmpty else { return nil }
        let top = CGPoint(x: view.bounds.midX, y: view.bounds.minY + min(8, view.bounds.height / 2))
        return view.page(for: top, nearest: true)
        #else
        return view.currentDestination?.page
        #endif
    }
    func sample() {
        guard !textMode, ready, let document, let page = sampledPage else { return }
        #if os(iOS)
        let point = view.convert(view.bounds.origin, to: page)
        #else
        guard let point = view.currentDestination?.point else { return }
        #endif
        let index = document.index(for: page)
        guard (0..<document.pageCount).contains(index) else { return }
        guard point.x.isFinite && point.y.isFinite && abs(point.x) < 1e7 && abs(point.y) < 1e7 else { return }
        let zoom = view.scaleFactor / max(0.01, view.scaleFactorForSizeToFit)
        let next = Position(index: index, x: point.x, y: point.y, zoom: zoom.isFinite ? zoom : 1)
        if position.index != next.index || abs((position.y ?? -1e8) - point.y) > 0.5 ||
           abs((position.x ?? -1e8) - point.x) > 0.5 || abs(position.zoom - next.zoom) > 0.001 {
            position = next
        }
        let hasSelection = !(view.currentSelection?.string?.isEmpty ?? true)
        if hasSelection != selected { selected = hasSelection }
    }
    func go(_ index: Int) {
        guard let document, (0..<document.pageCount).contains(index) else { return }
        position = Position(index: index)
        view.clearSelection()
        selected = false
        if !textMode { restore() }
    }
    func toggleMode() {
        sample()
        textMode.toggle()
        selected = false
        view.clearSelection()
        if !textMode { restore() }
    }
    func highlight() {
        guard let selection = view.currentSelection, let document else { return }
        let lines = selection.selectionsByLine()
        for page in selection.pages {
            let selections = lines.filter { $0.pages.contains(page) }
            let rects = selections.map { $0.bounds(for: page) }.filter { !$0.isEmpty && !$0.isInfinite }
            guard !rects.isEmpty else { continue }
            let text = Flow.visibleText(selections.compactMap(\.string).joined(separator: " "))
            let mark = Mark(text: text, index: document.index(for: page), rects: rects)
            if !marks.contains(where: { $0.index == mark.index && $0.rects == rects }) {
                render(mark)
                marks.insert(mark, at: 0)
            }
        }
        view.clearSelection()
        selected = false
    }
    private func render(_ mark: Mark) {
        guard let page = document?.page(at: mark.index) else { return }
        rendered[mark.id] = mark.rects.map { rect in
            let annotation = PDFAnnotation(bounds: rect, forType: .highlight, withProperties: nil)
            annotation.color = .systemYellow
            page.addAnnotation(annotation)
            return (page, annotation)
        }
    }
    func erase(_ mark: Mark) {
        rendered.removeValue(forKey: mark.id)?.forEach { $0.0.removeAnnotation($0.1) }
        marks.removeAll { $0.id == mark.id }
    }
}

#if os(iOS)
struct PDFSurface: UIViewRepresentable {
    let session: ReadingSession
    func makeUIView(context: Context) -> PDFView { session.restore(); return session.view }
    func updateUIView(_ uiView: PDFView, context: Context) {}
}
#else
struct PDFSurface: NSViewRepresentable {
    let session: ReadingSession
    func makeNSView(context: Context) -> PDFView { session.restore(); return session.view }
    func updateNSView(_ nsView: PDFView, context: Context) {}
}
#endif

enum Flow {
    static func isHeading(_ text: String) -> Bool {
        guard text.count < 90 else { return false }
        return ["abstract","references","introduction","conclusion","acknowledgements","acknowledgments","appendix"].contains(text.lowercased()) ||
            text.range(of: #"^\d{1,2}(?:\.\d{1,2})*\.?\s+[A-Z][^.!?]+$"#, options: .regularExpression) != nil
    }

    // LaTeXiT embeds editable source next to the visible artwork. PDFKit
    // exposes it as text even when no line geometry is available.
    static func hasLaTeXiT(_ text: String) -> Bool {
        text.contains("<") && text.range(of: "<latexit", options: .caseInsensitive) != nil
    }

    static func visibleText(_ text: String) -> String {
        guard hasLaTeXiT(text) else { return text }
        return text.replacingOccurrences(of: #"(?i)<latexit(?:\s[^<>]*)?>[^<]*</latexit\s*>"#,
                                         with: " ", options: .regularExpression)
    }

    static func blocks(_ string: String, pageNumber: Int? = nil) -> [String] {
        var result: [String] = []
        var current = ""
        func flush() {
            if !current.isEmpty { result.append(current); current = "" }
        }
        let lines = visibleText(string).components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        let typical = lines.map(\.count).sorted().dropFirst(lines.count * 3 / 4).first ?? 0
        for (index, line) in lines.enumerated() {
            if line.isEmpty { flush(); continue }
            if let pageNumber, line == String(pageNumber), index == lines.count - 1 { continue }
            if isHeading(line) { flush(); result.append(line); continue }
            if line.hasPrefix("•") || line.hasPrefix("Figure ") || line.hasPrefix("Table ") { flush() }
            if current.hasSuffix("-"), line.first?.isLowercase == true { current.removeLast() }
            else if !current.isEmpty { current += " " }
            current += line
            let ended = ".!?".contains(current.last ?? " ")
            if ended && (current.count > 420 || Double(line.count) < Double(typical) * 0.92) { flush() }
        }
        flush()
        return result
    }
}

extension Flow {
    struct Line {
        let text: String
        let box: CGRect
        var height: CGFloat { box.height }
    }

    static func focusedBlocks(_ page: PDFPage, index: Int) -> [String] {
        let raw = page.string ?? ""
        func fallback() -> [String] { blocks(raw, pageNumber: index + 1) }
        let lines = PageArt.lines(page)
        guard lines.count > 2 else { return fallback() }
        let layout = PageArt.layout(page, rows: lines)
        let text = focusedText(layout.rows, crop: layout.crop, first: index == 0, margins: margins(page, index: index))
        return text.isEmpty ? fallback() : blocks(text)
    }

    static func margins(_ page: PDFPage, index: Int) -> Set<String> {
        var margins = Set<String>()
        if let doc = page.document {
            for other in [index - 2, index - 1, index + 1, index + 2] where (0..<doc.pageCount).contains(other) {
                guard let s = doc.page(at: other)?.string else { continue }
                let rows = s.split(whereSeparator: \.isNewline)
                for row in rows.prefix(3) + rows.suffix(3) {
                    margins.insert(marginKey(String(row)))
                }
            }
        }
        return margins
    }

    static func marginKey(_ text: String) -> String {
        text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^\d+\s+|\s+\d+$"#, with: "", options: .regularExpression)
    }

    static func focusedText(_ lines: [Line], crop: CGRect, first: Bool, margins: Set<String>) -> String {
        let heights = lines.filter { $0.text.count >= 35 && $0.box.width > $0.box.height && $0.height > 0 }
            .map(\.height).sorted()
        guard crop.height > 0, heights.count >= 3 else { return lines.map(\.text).joined(separator: "\n") }
        let body = heights[heights.count / 2]
        let abstract = first ? lines.firstIndex { $0.text.lowercased() == "abstract" } : nil
        // Only trim the byline area when a distinct title precedes an explicit abstract.
        let title = abstract.flatMap { end in
            lines[..<end].lastIndex { $0.height > body * 1.42 && $0.box.width > $0.box.height }
        }
        var note: Line?
        var kept: [String] = []
        for (i, line) in lines.enumerated() {
            let t = line.text
            let y = (line.box.midY - crop.minY) / crop.height
            if line.box.height > 3 * line.box.width &&
                (line.box.midX < crop.minX + crop.width * 0.1 || line.box.midX > crop.maxX - crop.width * 0.1) { continue }
            if let title, let abstract, i < abstract {
                if i > title || (i < title && line.height < body * 1.3) { continue }
            }
            if y < 0.105 || y > 0.89 {
                if t.range(of: #"(?i)^(?:page\s*)?[-–—]?\s*\d{1,4}(?:\s*(?:/|of)\s*\d{1,4})?\s*[-–—]?$"#, options: .regularExpression) != nil { continue }
                if t.count < 140 && line.height <= body * 1.08 && margins.contains(marginKey(t)) { continue }
                if y < 0.085 && line.height < body * 0.96 &&
                    t.range(of: #"(?i)©|copyright|conference|proceedings|doi\.org|doi:"#, options: .regularExpression) != nil { continue }
            }
            if y < 0.29 {
                // The raised marker can make the first line taller than the body.
                // Keep ordinary numbered headings and bracketed references.
                let raised = t.range(of: #"^(?:[∗*†‡§¶⁎¹²³⁴⁵⁶⁷⁸⁹]\s*|\d{1,2})\p{L}"#, options: .regularExpression) != nil
                let numbered = t.range(of: #"^\d{1,2}[.)]?\s+\p{L}"#, options: .regularExpression) != nil
                let follows = note.map { above in
                    let gap = above.box.midY - line.box.midY
                    return gap > 0 && gap < body * 1.9 && line.box.minX < above.box.maxX && line.box.maxX > above.box.minX
                } ?? false
                if (raised && line.height <= body * 1.22) || (numbered && line.height < body * 0.96) ||
                   (follows && line.height <= body * 1.04 && !isHeading(t)) {
                    note = line
                    continue
                }
            }
            note = nil
            kept.append(t)
        }
        let text = kept.joined(separator: "\n")
        // A page of notes or sparse diagrams is better shown intact.
        if text.utf16.count < lines.reduce(0, { $0 + $1.text.utf16.count }) / 4 {
            return lines.map(\.text).joined(separator: "\n")
        }
        return text
    }
}
