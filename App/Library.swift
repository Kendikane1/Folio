import SwiftUI
import WidgetKit

@MainActor
final class Library: ObservableObject {
    @Published private(set) var shelf = Shelf()
    @Published var error: String?
    @Published var reader: Paper?
    @Published var showingDocuments = false
    @Published private(set) var resumeRequest = 0
    @Published var busy = false
    @Published private(set) var pageProgress: String?
    private func progress(_ page: Int, _ total: Int) {
        pageProgress = "Reading page \(page) of \(total)…"
    }
    @Published var pending = 0
    @Published var pendingDocuments = 0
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
            expireArchive()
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
    func renameDocument(_ id: UUID, title: String) {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 500, paper(id)?.document != nil else { return }
        update(id) { $0.title = name }
        if reader?.id == id { reader = paper(id) }
    }
    func handleWidget(_ url: URL) {
        guard url == Bridge.resumeURL else { return }
        resumeRequest &+= 1
        showingDocuments = false
        if let current = shelf.current { open(current.id) }
        else { reader = nil }
    }
    func open(_ id: UUID) {
        guard let item = paper(id), item.archivedAt == nil else { error = "This item is no longer in your library."; return }
        if reader?.id == id { return }
        if commit({ $0.open(id) }) {
            showingDocuments = item.document != nil
            reader = paper(id)
        }
    }
    func archive(_ id: UUID, now: Date = Date()) {
        guard let item = paper(id), item.archivedAt == nil else { return }
        update(id) { $0.archivedAt = now }
        if paper(id)?.archivedAt != nil, reader?.id == id { reader = nil }
    }

    func restore(_ id: UUID, now: Date = Date()) {
        guard let date = paper(id)?.removalDate else { return }
        guard date > now else { expireArchive(now: now); return }
        update(id) { $0.archivedAt = nil }
    }

    // Only remove app-owned files for explicit, expired archive entries.
    // Keep the entry for a later retry if the file cannot be deleted.
    func expireArchive(now: Date = Date()) {
        guard writable else { return }
        var removed = Set<UUID>()
        for item in shelf.papers {
            guard let deadline = item.removalDate, deadline <= now else { continue }
            do {
                try FileManager.default.removeItem(at: file(item))
                removed.insert(item.id)
            } catch let problem as CocoaError where problem.code == .fileNoSuchFile {
                removed.insert(item.id)
            } catch { self.error = error.localizedDescription }
        }
        if !removed.isEmpty { commit { $0.papers.removeAll { removed.contains($0.id) } } }
    }

    func remove(_ id: UUID) {
        guard let existing = paper(id), commit({ $0.papers.removeAll { $0.id == id } }) else { return }
        do { try FileManager.default.removeItem(at: file(existing)) } catch { self.error = error.localizedDescription }
    }
    func store(_ result: (Paper, Data)) throws -> Paper {
        let (paper, data) = result
        guard writable else { throw ImportIssue.storage }
        expireArchive()
        if let copy = shelf.papers.first(where: { $0.hash == paper.hash }) {
            // Restore an offline file without resetting the reader or its highlights.
            let existing = file(copy)
            if !FileManager.default.fileExists(atPath: existing.path) {
                try data.write(to: existing, options: .atomic)
            }
            if copy.archivedAt != nil {
                restore(copy.id)
                guard let restored = self.paper(copy.id), restored.archivedAt == nil else { throw ImportIssue.storage }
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
        current.imagesRemoved = nil
        try JSONEncoder().encode(current).write(to: path, options: .atomic)
        return figures
    }

    func clearFigures(_ id: UUID) async throws {
        guard writable, let item = paper(id), item.isArticle else { throw ImportIssue.storage }
        let path = file(item)
        let (original, smaller) = try await StorageEntry.withoutImages(at: path)
        // An expiry or a new download may have happened during preparation.
        guard paper(id) != nil, try Data(contentsOf: path, options: .mappedIfSafe) == original else {
            throw ImportIssue.storage
        }
        try smaller.write(to: path, options: .atomic)
    }

    func add(_ input: Intake, start: Bool = true) {
        guard !busy else { return }
        busy = true
        job = Task {
            defer { pageProgress = nil; busy = false; job = nil; refreshInbox() }
            do {
                let result = try await input.prepare(progress: progress)
                try Task.checkCancellation()
                let paper = try store(result)
                if start { open(paper.id) }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
    func cancel() { job?.cancel() }
    private func inbox(documents: Bool) -> [URL] {
        guard let group, let dir = try? Bridge.inbox(group) else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
            .filter { (documents ? ["document", "photos", "post"] : ["pdf","link"]).contains($0.pathExtension) && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }
    }
    func refreshInbox() {
        pending = inbox(documents: false).count
        pendingDocuments = inbox(documents: true).count
    }
    func discardInbox(documents: Bool = false) {
        guard !busy else { return }
        do { for url in inbox(documents: documents) { try FileManager.default.removeItem(at: url) } }
        catch { self.error = error.localizedDescription }
        refreshInbox()
    }
    func receive(documents: Bool = false) {
        guard !busy else { return }
        busy = true
        job = Task {
            defer { pageProgress = nil; busy = false; job = nil; refreshInbox() }
            var failures: [String] = []
            let items = inbox(documents: documents)
            for item in items {
                pageProgress = nil
                do {
                    try Task.checkCancellation()
                    let input: Intake
                    switch item.pathExtension {
                    case "photos": input = .sharedImages(item)
                    case "document": input = .sharedDocument(item)
                    case "pdf": input = .local(item)
                    default: input = .remote(try PaperLink(String(contentsOf: item, encoding: .utf8)))
                    }
                    let result = try await input.prepare(progress: progress)
                    try Task.checkCancellation()
                    let saved = try store(result)
                    if documents && items.count == 1 && saved.document == .folioscan {
                        open(saved.id)
                    }
                    try FileManager.default.removeItem(at: item)
                } catch { if !Task.isCancelled { failures.append(error.localizedDescription) } }
                if Task.isCancelled { break }
            }
            if let issue = failures.first { self.error = "Kept \(failures.count) shared item(s) for retry. " + issue }
        }
    }
}
