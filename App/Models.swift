import Foundation

struct Position: Codable, Equatable {
    var index = 0
    var x: Double?
    var y: Double?
    var zoom: Double = 1
    var textFraction: Double?
}
struct Mark: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    var index: Int
    var rects: [CGRect]
}
struct Paper: Codable, Identifiable, Equatable {
    enum Status: String, Codable { case queue, reading, finished }
    var id = UUID()
    var title: String
    var byline: String
    var abstract: String?
    var arxiv: String?
    var hash: String
    var count: Int
    var position = Position()
    var status = Status.queue
    var marks: [Mark] = []
    var textMode = false
    // Optional additions keep the original PDF library decodable.
    var source: URL?
    var document: DocumentFormat?
    var minutes: Int?
    var postID: String?
    var layoutID: UUID?
    var collections: [String]?
    var archivedAt: Date?
    var removalDate: Date? { archivedAt?.addingTimeInterval(14 * 24 * 60 * 60) }
    var isArticle: Bool { source != nil }
    var bookmark: Bookmark {
        Bookmark(id: id, title: title, byline: byline, page: min(position.index + 1, count), count: count, queued: status == .queue,
                 articleProgress: isArticle ? min(1, max(0, position.textFraction ?? 0)) : nil, minutes: minutes)
    }
}
struct Shelf: Codable, Equatable {
    var papers: [Paper] = []
    var active: [Paper] { papers.filter { $0.document == nil && $0.archivedAt == nil } }
    var documents: [Paper] { papers.filter { $0.document != nil && $0.archivedAt == nil } }
    var archived: [Paper] {
        papers.filter { $0.archivedAt != nil }.sorted { ($0.archivedAt ?? .distantPast) > ($1.archivedAt ?? .distantPast) }
    }
    var current: Paper? {
        papers.first { $0.document == nil && $0.archivedAt == nil && $0.status == .reading } ??
            papers.first { $0.document == nil && $0.archivedAt == nil && $0.status == .queue }
    }
    mutating func open(_ id: UUID) {
        guard let i = papers.firstIndex(where: { $0.id == id && $0.archivedAt == nil }) else { return }
        var paper = papers.remove(at: i)
        paper.status = .reading
        papers.insert(paper, at: 0)
    }
    mutating func save(_ id: UUID, _ position: Position, text: Bool) {
        guard let i = papers.firstIndex(where: { $0.id == id && $0.archivedAt == nil }), papers[i].status == .reading,
              (0..<papers[i].count).contains(position.index) else { return }
        papers[i].position = position
        papers[i].textMode = text
    }
}
struct Archive {
    let folder: URL
    var index: URL { folder.appendingPathComponent("library.json") }
    func overview(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString + ".overview.md") }
    func url(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString + ".pdf") }
    func file(_ paper: Paper) -> URL {
        if let format = paper.document {
            let key = format == .folioscan ? paper.layoutID ?? paper.id : paper.id
            return folder.appendingPathComponent(key.uuidString + "." + format.rawValue)
        }
        return paper.isArticle ? folder.appendingPathComponent(paper.id.uuidString + ".article") : url(paper.id)
    }
    func load() throws -> Shelf {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: index.path) { return Shelf() }
        guard let state = try? JSONDecoder().decode(Shelf.self, from: Data(contentsOf: index)) else { throw ImportIssue.storage }
        return state
    }
    func save(_ state: Shelf) throws {
        try JSONEncoder().encode(state).write(to: index, options: .atomic)
    }
}
