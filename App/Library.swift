import SwiftUI
import WidgetKit

@MainActor
final class Library: ObservableObject {
    @Published private(set) var shelf = Shelf()
    @Published var error: String?
    @Published var reader: Paper?
    @Published private(set) var resumeRequest = 0
    @Published var busy = false
    @Published var pending = 0
    private let disk: Archive
    private let group: URL?
    private var writable = false
    private var lastPublished: Bookmark?
    private var job: Task<Void, Never>?
    init(folder: URL = URL.applicationSupportDirectory.appendingPathComponent("Folio", isDirectory: true), group: URL? = Bridge.group) {
        self.disk = Archive(folder: folder)
        self.group = group
        do {
            shelf = try disk.load()
            writable = true
            lastPublished = Bridge.snapshot(at: group)
            publish()
        } catch { self.error = error.localizedDescription }
    }
    func file(_ paper: Paper) -> URL { disk.file(paper) }
    func pdf(_ id: UUID) -> URL { disk.url(id) }
    func paper(_ id: UUID) -> Paper? { shelf.papers.first { $0.id == id } }
    private func publish() {
        let item = shelf.current?.bookmark
        guard let group, lastPublished != item else { return }
        do {
            try Bridge.publish(item, at: group)
            lastPublished = item
            #if os(iOS)
            WidgetCenter.shared.reloadTimelines(ofKind: Bridge.widgetKind)
            #endif
        } catch { self.error = error.localizedDescription }
    }
    @discardableResult
    func commit(_ edit: (inout Shelf) -> Void) -> Bool {
        guard writable else { error = ImportIssue.storage.localizedDescription; return false }
        var next = shelf
        edit(&next)
        if next == shelf { return true }
        do {
            try disk.save(next)
            shelf = next
            publish()
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
    func update(_ id: UUID, _ edit: (inout Paper) -> Void) {
        commit { state in
            if let index = state.papers.firstIndex(where: { $0.id == id }) { edit(&state.papers[index]) }
        }
    }
    func handleWidget(_ url: URL) {
        guard url == Bridge.resumeURL else { return }
        resumeRequest &+= 1
        if let current = shelf.current { open(current.id) }
        else { reader = nil }
    }
    func open(_ id: UUID) {
        guard paper(id) != nil else { error = "This item is no longer in your library."; return }
        if reader?.id == id { return }
        if commit({ $0.open(id) }) { reader = paper(id) }
    }
    func remove(_ id: UUID) {
        guard let existing = paper(id), commit({ $0.papers.removeAll { $0.id == id } }) else { return }
        do { try FileManager.default.removeItem(at: file(existing)) } catch { self.error = error.localizedDescription }
    }
    func store(_ result: (Paper, Data)) throws -> Paper {
        let (paper, data) = result
        guard writable else { throw ImportIssue.storage }
        if let copy = shelf.papers.first(where: { $0.hash == paper.hash }) {
            // Restore an offline file without resetting the reader or its highlights.
            let existing = file(copy)
            if !FileManager.default.fileExists(atPath: existing.path) {
                try data.write(to: existing, options: .atomic)
            }
            if copy.arxiv == nil, paper.arxiv != nil {
                update(copy.id) { saved in
                    saved.arxiv = paper.arxiv
                    saved.abstract = saved.abstract ?? paper.abstract
                    if saved.byline == "PDF document" { saved.byline = paper.byline }
                    if saved.title == "Imported paper" { saved.title = paper.title }
                }
            }
            return self.paper(copy.id) ?? copy
        }
        let path = file(paper)
        try data.write(to: path, options: [.atomic])
        guard commit({ $0.papers.insert(paper, at: 0) }) else {
            try? FileManager.default.removeItem(at: path)
            throw ImportIssue.storage
        }
        return paper
    }
    enum FigureIssue: LocalizedError {
        case changed, missing
        var errorDescription: String? {
            switch self {
            case .changed: return "The source text changed. Your saved article and highlights are unchanged."
            case .missing: return "No new figures were available. Try opening the original."
            }
        }
    }

    // Keep the original blocks and links. Old highlights refer to block indices.
    func addFigures(_ result: (Paper, Data), to item: Paper) throws -> [Figure] {
        guard writable, item.isArticle, paper(item.id) != nil, result.0.hash == item.hash else { throw FigureIssue.changed }
        let path = file(item)
        var current = try JSONDecoder().decode(Article.self, from: Data(contentsOf: path))
        let updated = try JSONDecoder().decode(Article.self, from: result.1)
        guard current.blocks.map(\.text) == updated.blocks.map(\.text) else { throw FigureIssue.changed }
        guard let figures = updated.figures, !figures.isEmpty else { throw FigureIssue.missing }
        let old = current.figures ?? []
        guard old.filter({ $0.image != nil }).allSatisfy({ previous in
            figures.contains { $0.anchor == previous.anchor && $0.alt == previous.alt && $0.image != nil }
        }) else { throw FigureIssue.missing }
        current.figures = figures
        try JSONEncoder().encode(current).write(to: path, options: .atomic)
        return figures
    }

    func add(_ input: Intake, start: Bool = true) {
        guard !busy else { return }
        busy = true
        job = Task {
            defer { busy = false; job = nil; refreshInbox() }
            do {
                let result = try await input.prepare()
                try Task.checkCancellation()
                let paper = try store(result)
                if start { open(paper.id) }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
    func cancel() { job?.cancel() }
    private var inbox: [URL] {
        guard let group, let dir = try? Bridge.inbox(group) else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
            .filter { ["pdf","link"].contains($0.pathExtension) && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }
    }
    func refreshInbox() { pending = inbox.count }
    func discardInbox() {
        guard !busy else { return }
        do { for url in inbox { try FileManager.default.removeItem(at: url) } }
        catch { self.error = error.localizedDescription }
        refreshInbox()
    }
    func receive() {
        guard !busy else { return }
        busy = true
        job = Task {
            defer { busy = false; job = nil; refreshInbox() }
            var failures: [String] = []
            for item in inbox {
                do {
                    try Task.checkCancellation()
                    let input: Intake = item.pathExtension == "pdf" ? .local(item) : .remote(try PaperLink(String(contentsOf: item, encoding: .utf8)))
                    let result = try await input.prepare()
                    try Task.checkCancellation()
                    _ = try store(result)
                    try FileManager.default.removeItem(at: item)
                } catch { if !Task.isCancelled { failures.append(error.localizedDescription) } }
                if Task.isCancelled { break }
            }
            if let issue = failures.first { self.error = "Kept \(failures.count) shared item(s) for retry. " + issue }
        }
    }
}
