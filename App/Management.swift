import SwiftUI

enum ManagementPage: String, Identifiable {
    case archive = "Archive", storage = "Storage"
    var id: String { rawValue }
}

extension View {
    func archivePrompt(_ presented: Binding<Bool>, action: @escaping () -> Void) -> some View {
        confirmationDialog("Archive for 14 days?", isPresented: presented, titleVisibility: .visible) {
            Button("Archive", action: action)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Restore from the library’s … menu under Archive. After 14 days Folio permanently deletes this copy and its highlights.")
        }
    }
}

struct StorageEntry: Identifiable {
    let paper: Paper
    let bytes: Int?
    let reclaimable: Int
    var id: UUID { paper.id }

    static func scan(_ files: [(Paper, URL)]) async -> [Self] {
        var entries: [Self] = []
        for (item, url) in files {
            if Task.isCancelled { return [] }
            entries.append(autoreleasepool {
                let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
                var savings = 0
                if item.isArticle, let original = try? Data(contentsOf: url, options: .mappedIfSafe),
                   let reduced = try? reducedCopy(original) {
                    savings = max(0, original.count - reduced.count)
                }
                let overview = Archive(folder: url.deletingLastPathComponent()).overview(item.id)
                let extra = try? overview.resourceValues(forKeys: [.fileSizeKey]).fileSize
                let total = size.map { $0 + (extra ?? 0) } ?? extra
                return Self(paper: item, bytes: total, reclaimable: savings)
            })
        }
        return entries.sorted { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
    }

    static func withoutImages(at path: URL) async throws -> (Data, Data) {
        let data = try Data(contentsOf: path, options: .mappedIfSafe)
        return (data, try reducedCopy(data))
    }

    private static func reducedCopy(_ data: Data) throws -> Data {
        var article = try JSONDecoder().decode(Article.self, from: data)
        guard var figures = article.figures, figures.contains(where: { $0.image != nil }) else {
            throw Library.FigureIssue.missing
        }
        for i in figures.indices { figures[i].image = nil }
        article.figures = figures
        article.imagesRemoved = true
        return try JSONEncoder().encode(article)
    }
}

struct ManagementView: View {
    let page: ManagementPage
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var entries: [StorageEntry]?
    @State private var clearing: StorageEntry?
    @State private var deleting: Paper?
    @State private var working = false
    @State private var issue: String?
    @State private var revision = 0

    private var archived: [Paper] { library.shelf.archived }
    private func size(_ count: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
    }

    var body: some View {
        NavigationStack {
            Group {
                if page == .archive { archiveList }
                else if let entries { storageList(entries) }
                else { ProgressView("Checking saved files…") }
            }
            .navigationTitle(page.rawValue)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .tint(Color.accent(scheme == .dark))
        .disabled(working)
        .interactiveDismissDisabled(working)
        .overlay { if working { ProgressView().padding().background(.regularMaterial, in: .rect(cornerRadius: 12)) } }
        .task(id: revision) {
            guard page == .storage else { return }
            let files = library.shelf.papers.map { ($0, library.file($0)) }
            let result = await StorageEntry.scan(files)
            if !Task.isCancelled { entries = result }
        }
        .onChange(of: library.overviewRevision) { _, _ in revision += 1 }
        .onChange(of: library.shelf.papers) { _, _ in revision += 1 }
        .onChange(of: library.error) { _, message in
            if let message { issue = message; library.error = nil }
        }
        .alert("Delete permanently?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { paper in
            Button("Delete", role: .destructive) { library.remove(paper.id) }
            Button("Cancel", role: .cancel) {}
        } message: { paper in Text("Folio will delete “\(paper.title)” and its highlights now.") }
        .alert("Remove downloaded figures?", isPresented: Binding(get: { clearing != nil }, set: { if !$0 { clearing = nil } }),
               presenting: clearing) { entry in
            Button("Remove figures", role: .destructive) { clear(entry) }
            Button("Cancel", role: .cancel) {}
        } message: { entry in
            Text("Free \(size(entry.reclaimable)) from “\(entry.paper.title)”. Text, captions and highlights stay. Downloading again requires the original article to be available and unchanged.")
        }
        .alert(page.rawValue, isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK") { issue = nil }
        } message: { Text(issue ?? "") }
    }

    private func clear(_ entry: StorageEntry) {
        working = true
        Task {
            defer { working = false; revision += 1 }
            do { try await library.clearFigures(entry.id) }
            catch { issue = error.localizedDescription }
        }
    }

    @ViewBuilder private var archiveList: some View {
        if archived.isEmpty {
            ContentUnavailableView("Archive is empty", systemImage: "archivebox",
                description: Text("Use Details or the reading menu to set an item aside for 14 days."))
        } else {
            List {
                Section {
                    ForEach(archived) { paper in
                        HStack(alignment: .top, spacing: 14) {
                            MiniCover(paper: paper)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(paper.title).font(.system(.headline, design: .serif))
                                if let deadline = paper.removalDate {
                                    Text("Deletes \(deadline.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                                HStack {
                                    Button { library.restore(paper.id) } label: {
                                        Label("Restore", systemImage: "arrow.uturn.backward").frame(minHeight: 44)
                                    }
                                    Spacer()
                                    Button(role: .destructive) { deleting = paper } label: {
                                        Image(systemName: "trash").frame(width: 44, height: 44)
                                    }.accessibilityLabel("Delete permanently")
                                }.buttonStyle(.borderless).font(.subheadline.weight(.medium))
                            }
                        }.padding(.top, 6)
                    }
                } footer: {
                    Text("Items and highlights expire after 14 days. Folio removes expired copies while open or when you return.")
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func storageList(_ items: [StorageEntry]) -> some View {
        let total = items.reduce(0) { $0 + ($1.bytes ?? 0) }
        let pdf = items.filter { !$0.paper.isArticle && $0.paper.document == nil }.reduce(0) { $0 + ($1.bytes ?? 0) }
        let documents = items.filter { $0.paper.document != nil }.reduce(0) { $0 + ($1.bytes ?? 0) }
        let pictures = items.reduce(0) { $0 + $1.reclaimable }
        return List {
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    Text(size(total)).font(.system(.largeTitle, design: .serif, weight: .medium))
                    GeometryReader { frame in
                        let unit = frame.size.width / CGFloat(max(1, total))
                        HStack(spacing: 0) {
                            Color.accent(scheme == .dark).frame(width: unit * CGFloat(pdf))
                            Color.blue.frame(width: unit * CGFloat(max(0, total - pdf - pictures - documents)))
                            Color.purple.frame(width: unit * CGFloat(documents))
                            Color.saffron.frame(width: unit * CGFloat(pictures))
                        }
                    }.frame(height: 10).background(.quaternary).clipShape(Capsule()).accessibilityHidden(true)
                    share("PDFs", pdf, .accent(scheme == .dark))
                    share("Article text and links", max(0, total - pdf - pictures - documents), .blue)
                    if documents > 0 { share("Documents", documents, .purple) }
                    share("Downloaded figures", pictures, .saffron)
                }.padding(.vertical, 8)
            } footer: {
                Text("Saved files, including archived items. Excludes the app, library index and pending imports. PDF figures are part of the original file.")
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            }
            if !items.isEmpty {
                Section("Largest first") {
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(item.paper.title).font(.system(.headline, design: .serif)).lineLimit(3)
                                Spacer()
                                Text(item.bytes.map(size) ?? "Unavailable").font(.subheadline).monospacedDigit()
                            }
                            Text((item.paper.document?.label ?? (item.paper.isArticle ? "Article" : "PDF")) + (item.paper.archivedAt == nil ? "" : " · Archived"))
                                .font(.caption).foregroundStyle(.secondary)
                            if item.reclaimable > 0 {
                                Button { clearing = item } label: {
                                    Label("Remove figures · \(size(item.reclaimable))", systemImage: "minus.circle")
                                        .font(.subheadline).frame(minHeight: 44)
                                }.buttonStyle(.borderless)
                            }
                        }.padding(.vertical, 4)
                    }
                }
            }
        }
    }

    private func share(_ title: String, _ bytes: Int, _ color: Color) -> some View {
        HStack {
            Circle().fill(color).frame(width: 9, height: 9)
            Text(title)
            Spacer()
            Text(size(bytes)).foregroundStyle(.secondary).monospacedDigit()
        }.font(.subheadline)
    }
}
