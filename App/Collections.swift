import SwiftUI

enum LibraryScope: Hashable {
    case all, papers, articles, collection(String)

    func includes(_ paper: Paper) -> Bool {
        switch self {
        case .all: return true
        case .papers: return !paper.isArticle
        case .articles: return paper.isArticle
        case .collection(let name): return paper.collections?.contains(name) == true
        }
    }
}

extension Shelf {
    var collectionNames: [String] {
        Set(active.flatMap { $0.collections ?? [] }).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
    func scoped(_ scope: LibraryScope) -> Shelf {
        Shelf(papers: active.filter(scope.includes))
    }
    mutating func toggleCollection(_ input: String, for id: UUID) {
        let trimmed = input.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !trimmed.isEmpty, trimmed.count <= 60, let i = papers.firstIndex(where: { $0.id == id }) else { return }
        let name = collectionNames.first { $0.localizedCaseInsensitiveCompare(trimmed) == .orderedSame } ?? trimmed
        var names = papers[i].collections ?? []
        if let pos = names.firstIndex(of: name) { names.remove(at: pos) }
        else { names.append(name) }
        papers[i].collections = names.isEmpty ? nil : names
    }
}

struct LibraryScopes: View {
    let shelf: Shelf
    @Binding var scope: LibraryScope
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                pill(.all, "All", "square.stack")
                pill(.papers, "Papers", "doc.text")
                pill(.articles, "Articles", "newspaper")
                ForEach(shelf.collectionNames, id: \.self) { name in
                    pill(.collection(name), name, "folder")
                }
            }
        }
    }
    private func pill(_ value: LibraryScope, _ label: String, _ icon: String) -> some View {
        let selected = scope == value
        let dark = scheme == .dark
        return Button { scope = value } label: {
            Label(label, systemImage: icon).lineLimit(1).font(.subheadline.weight(.medium))
                .foregroundStyle(selected ? Color.surface(dark) : Color.ink(dark))
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(selected ? Color.accent(dark) : Color.accent(dark).opacity(0.075), in: Capsule())
                .frame(minHeight: 44).contentShape(Rectangle())
        }.accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct CollectionChoices: View {
    @EnvironmentObject private var library: Library
    let id: UUID
    @State private var input = ""
    private var assigned: [String] { library.paper(id)?.collections ?? [] }
    private var name: String { input.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    private var canAdd: Bool {
        !name.isEmpty && name.count <= 60 && !assigned.contains { $0.localizedCaseInsensitiveCompare(name) == .orderedSame }
    }
    private func add() {
        guard canAdd else { return }
        if library.commit({ $0.toggleCollection(name, for: id) }) { input = "" }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Kicker("Collections").foregroundStyle(.secondary)
            ForEach(library.shelf.collectionNames, id: \.self) { title in
                Button { library.commit { $0.toggleCollection(title, for: id) } } label: {
                    HStack {
                        Image(systemName: assigned.contains(title) ? "checkmark.circle.fill" : "circle")
                        Text(title)
                        Spacer()
                    }.frame(minHeight: 40).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(assigned.contains(title) ? .isSelected : [])
            }
            HStack {
                TextField("New collection", text: $input).textFieldStyle(.roundedBorder).onSubmit(add)
                Button(action: add) { Image(systemName: "plus.circle.fill").font(.title2).frame(width: 44, height: 44) }
                    .buttonStyle(.plain).disabled(!canAdd).accessibilityLabel("Add to collection")
            }
            if name.count > 60 { Text("Use up to 60 characters.").font(.caption) }
        }
    }
}
