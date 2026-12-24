import SwiftUI
import WidgetKit
import UniformTypeIdentifiers

@MainActor
final class Library: ObservableObject {
    @Published private(set) var shelf = Shelf()
    @Published var error: String?
    @Published var reader: Paper?
    @Published var showingDocuments = false
    @Published private(set) var resumeRequest = 0
    @Published var busy = false
    @Published private(set) var refreshed: UUID?
    @Published private(set) var pageProgress: String?
    private func progress(_ page: Int, _ total: Int) {
        pageProgress = "Reading page \(page) of \(total)…"
    }
    @Published var duplicatePaste: UUID?
    private var transfer: Progress?
    private var pasteToken: UUID?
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
    @Published private(set) var overviewRevision = 0
    func overview(_ id: UUID) -> URL { disk.overview(id) }
    func hasOverview(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: overview(id).path) }

    func saveOverview(_ data: Data, for id: UUID) throws {
        guard paper(id)?.arxiv != nil else { throw ImportIssue.storage }
        try Intake.validateOverview(data)
        try data.write(to: overview(id), options: .atomic)
        overviewRevision &+= 1
    }

    func removeOverview(_ id: UUID) {
        do {
            try FileManager.default.removeItem(at: overview(id))
            overviewRevision &+= 1
        } catch let issue as CocoaError where issue.code == .fileNoSuchFile {
            return
        } catch { self.error = error.localizedDescription }
    }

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
    @Published private(set) var discoverRequest = 0
    @Published var discoverPick: DiscoverItem?

    func publishDiscover(_ items: [DiscoverItem], from feed: DiscoverFeed = .hot) {
        guard !items.isEmpty, feed == .hot || feed == .forYou else { return }
        let picks = items.prefix(3).map {
            DiscoverPick(id: $0.id, arxivID: $0.arxivID, title: $0.title, byline: $0.byline, source: $0.source.rawValue)
        }
        writePicks(DiscoverSnapshot(updatedAt: Date(), picks: picks))
    }

    func clearDiscover() {
        discoverPick = nil
        writePicks(nil)
    }

    private func writePicks(_ snapshot: DiscoverSnapshot?) {
        guard let group else { return }
        do {
            try Bridge.publishDiscover(snapshot, at: group)
            #if os(iOS)
            WidgetCenter.shared.reloadTimelines(ofKind: Bridge.discoverWidgetKind)
            #endif
        } catch { self.error = "Couldn’t update Research picks." }
    }

    func handleWidget(_ url: URL) {
        guard let route = Bridge.widgetRoute(url) else { return }
        if case .discover(let id) = route {
            discoverPick = nil
            if let id, let pick = Bridge.discoverSnapshot(at: group)?.picks.first(where: { $0.id == id }),
               let source = DiscoverSource(rawValue: pick.source) {
                discoverPick = DiscoverItem(arxivID: pick.arxivID, title: pick.title, byline: pick.byline, source: source)
            }
            discoverRequest &+= 1
            return
        }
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
        for id in removed { removeOverview(id) }
        if !removed.isEmpty { commit { $0.papers.removeAll { removed.contains($0.id) } } }
    }

    func remove(_ id: UUID) {
        guard let existing = paper(id), commit({ $0.papers.removeAll { $0.id == id } }) else { return }
        removeOverview(id)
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

    @Published private(set) var lookupRequested = false
    @Published private(set) var remembersLookup = UserDefaults.standard.bool(forKey: "allowPublicPostLookup")
    private var lookupDecision: CheckedContinuation<Bool, Never>?

    func allowLookup() async throws {
        try Task.checkCancellation()
        if remembersLookup { return }
        guard lookupDecision == nil else { throw CancellationError() }
        let allowed = await withCheckedContinuation { decision in
            lookupDecision = decision
            lookupRequested = true
        }
        guard allowed else { throw CancellationError() }
    }

    func decideLookup(_ allow: Bool, remember: Bool = false) {
        if remember {
            remembersLookup = allow
            UserDefaults.standard.set(allow, forKey: "allowPublicPostLookup")
        }
        lookupRequested = false
        let decision = lookupDecision
        lookupDecision = nil
        decision?.resume(returning: allow)
    }

    private func importItem(_ input: Intake) async throws -> Paper {
        let post: PhotoPost?
        switch input {
        case .markdown(let text): post = PhotoPost(text)
        case .remote(let link): post = PhotoPost(link.pdf.absoluteString)
        default: post = nil
        }
        if let post {
            expireArchive()
            for item in shelf.papers where item.document == .folioscan || (item.isArticle && item.postID != nil) {
                if let known = item.postID {
                    guard known == post.id else { continue }
                } else if !item.byline.hasPrefix("X ·") { continue }
                // Older copies only recorded the URL inside the offline book.
                let path = file(item)
                let saved = await Task.detached {
                    if item.isArticle, FileManager.default.isReadableFile(atPath: path.path) { return item.postID }
                    return (try? ImageDocument.load(path))?.post.flatMap { PhotoPost($0.absoluteString)?.id }
                }.value
                try Task.checkCancellation()
                guard saved == post.id, paper(item.id)?.layoutID == item.layoutID else { continue }
                if item.archivedAt != nil { restore(item.id) }
                guard let copy = paper(item.id), copy.archivedAt == nil else { throw ImportIssue.storage }
                return copy
            }
        }
        let result = try await input.prepare(progress: progress, allowLookup: allowLookup)
        try Task.checkCancellation()
        return try store(result)
    }

    func refreshReader(_ id: UUID) {
        guard !busy, reader?.id == id, let item = paper(id), item.archivedAt == nil else { return }
        if item.document != nil { refreshDocument(id); return }
        // Reopen the offline snapshot using the position just saved by the
        // reader. A formatting refresh never replaces a PDF or fetches a URL.
        guard FileManager.default.isReadableFile(atPath: file(item).path) else {
            error = ImportIssue.storage.localizedDescription
            return
        }
        reader = item
        refreshed = UUID()
    }

    func refreshDocument(_ id: UUID) {
        guard writable, !busy, let item = paper(id), let format = item.document, item.archivedAt == nil else { return }
        busy = true
        refreshed = nil
        pageProgress = "Refreshing formatting…"
        job = Task {
            defer { pageProgress = nil; busy = false; job = nil }
            let source = file(item)
            var next = item
            next.layoutID = UUID()
            let destination = file(next)
            var staged = false
            defer { if staged { try? FileManager.default.removeItem(at: destination) } }
            do {
                let blocks: [Article.Block]
                var oldPages: [Int] = [], newPages: [Int] = []
                if format == .folioscan {
                    let old = try await Task.detached { try ImageDocument.load(source) }.value
                    let result = try await ImageDocument.prepare(count: old.pages.count, post: old.post,
                                                                reusePages: true, progress: progress) { i in
                        guard let image = old.pages[i].image else { throw PageIssue.unreadable }
                        return image
                    }
                    try Task.checkCancellation()
                    // Switch the index only after the complete new file can be reopened.
                    staged = true
                    let book = try await Task.detached {
                        try result.1.write(to: destination, options: .atomic)
                        return try ImageDocument.load(destination)
                    }.value
                    guard book.pages.count == old.pages.count else { throw PageIssue.unreadable }
                    oldPages = old.pages.map(\.anchor)
                    newPages = book.pages.map(\.anchor)
                    blocks = book.blocks.map(ImageDocument.structured)
                    next.postID = result.0.postID
                    next.minutes = result.0.minutes
                } else {
                    let doc = try await Task.detached { try DocumentText(Data(contentsOf: source), format: format) }.value
                    blocks = doc.blocks
                    let words = blocks.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
                    next.minutes = max(1, (words + 219) / 220)
                }
                try Task.checkCancellation()
                guard paper(id) == item else { throw ImportIssue.storage }
                next.count = blocks.count
                next.marks = item.marks.map { mark in
                    var updated = mark
                    let page = oldPages.lastIndex { $0 <= mark.index }
                    let lower = page.map { newPages[$0] } ?? 0
                    let upper = page.flatMap { $0 + 1 < newPages.count ? newPages[$0 + 1] : nil } ?? blocks.count
                    let expected = lower + mark.index - (page.map { oldPages[$0] } ?? 0)
                    let matches = (lower..<upper).filter { blocks[$0].text == mark.text }
                    // Keep an unmatched quote navigable at its original page, without
                    // painting a different passage just because its index was reused.
                    updated.index = matches.min { abs($0 - expected) < abs($1 - expected) } ?? lower
                    return updated
                }
                if format == .folioscan || next.position.index >= blocks.count { next.position.index = 0 }
                guard commit({ shelf in
                    if let index = shelf.papers.firstIndex(where: { $0.id == id }) { shelf.papers[index] = next }
                }) else { return }
                staged = false
                if reader?.id == id { reader = next }
                refreshed = UUID()
                if source != destination { try FileManager.default.removeItem(at: source) }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    // The system may still be transferring a Universal Clipboard item.
    // Own a single request and ignore late completions after cancellation.
    func paste(_ provider: NSItemProvider) {
        guard !busy, reader == nil, showingDocuments else { return }
        duplicatePaste = nil
        let token = UUID()
        pasteToken = token
        busy = true
        pageProgress = "Receiving clipboard…"
        let finish: (String?) -> Void = { [weak self] value in
            Task { @MainActor in
                guard let self, self.pasteToken == token else { return }
                self.endTransfer()
                guard self.reader == nil, self.showingDocuments else { return }
                guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    self.error = "No text received. Copy the text again or use + to choose a file."
                    return
                }
                self.add(.markdown(value), fromClipboard: true)
            }
        }
        if provider.canLoadObject(ofClass: NSString.self) {
            transfer = provider.loadObject(ofClass: NSString.self) { object, _ in
                finish(object as? String)
            }
        } else if let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .plainText) == true }) {
            transfer = provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                finish(data.flatMap { String(data: $0, encoding: .utf8) })
            }
        } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            transfer = provider.loadObject(ofClass: NSURL.self) { object, _ in
                guard let url = object as? URL, !url.isFileURL else { finish(nil); return }
                finish(url.absoluteString)
            }
        } else { finish(nil) }
    }

    private func endTransfer() {
        pasteToken = nil
        transfer = nil
        pageProgress = nil
        busy = false
    }

    func add(_ input: Intake, start: Bool = true, fromClipboard: Bool = false) {
        guard !busy else { return }
        busy = true
        job = Task {
            defer { pageProgress = nil; busy = false; job = nil; refreshInbox() }
            do {
                let existing = fromClipboard ? Set(shelf.documents.map(\.id)) : []
                let paper = try await importItem(input)
                if existing.contains(paper.id) {
                    duplicatePaste = paper.id
                } else if start && (!fromClipboard || (showingDocuments && reader == nil)) {
                    open(paper.id)
                }
            } catch is CancellationError { return }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
    func cancel() {
        if lookupRequested { decideLookup(false) }
        if pasteToken != nil {
            transfer?.cancel()
            endTransfer()
        } else { job?.cancel() }
    }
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
                    let saved = try await importItem(input)
                    if documents && items.count == 1 && (saved.document == .folioscan || saved.isArticle) {
                        open(saved.id)
                    }
                    try FileManager.default.removeItem(at: item)
                } catch is CancellationError { break }
                catch { if !Task.isCancelled { failures.append(error.localizedDescription) } }
                if Task.isCancelled { break }
            }
            if let issue = failures.first { self.error = "Kept \(failures.count) shared item(s) for retry. " + issue }
        }
    }
}
