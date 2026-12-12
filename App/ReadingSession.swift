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
                    self.ready = true
                    return
                }
            }
        }
    }
    private func place() {
        guard let page = document?.page(at: position.index) else { return }
        view.autoScales = true
        if position.zoom > 1.01 { view.scaleFactor = view.scaleFactorForSizeToFit * position.zoom }
        let bounds = page.bounds(for: .cropBox)
        let point = CGPoint(x: position.x ?? bounds.minX, y: position.y ?? bounds.maxY)
        view.go(to: PDFDestination(page: page, at: point))
    }
    func sample() {
        guard !textMode, ready, let document, let destination = view.currentDestination,
              let page = destination.page else { return }
        let index = document.index(for: page)
        guard (0..<document.pageCount).contains(index) else { return }
        let point = destination.point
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
        if !textMode { place() }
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
            let text = selections.compactMap(\.string).joined(separator: " ")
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

    static func blocks(_ string: String, pageNumber: Int? = nil) -> [String] {
        var result: [String] = []
        var current = ""
        func flush() {
            if !current.isEmpty { result.append(current); current = "" }
        }
        let lines = string.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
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
