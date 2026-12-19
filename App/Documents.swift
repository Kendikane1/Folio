import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct DocumentsView: View {
    @EnvironmentObject private var library: Library
    @Environment(\.colorScheme) private var scheme
    let choose: () -> Void
    @State private var renaming: Paper?
    @State private var draft = ""
    @State private var photos: [PhotosPickerItem] = []
    @State private var query = ""
    @State private var discard = false
    @State private var archiving: Paper?
    @State private var deleting: Paper?

    private var documents: [Paper] { library.shelf.documents }
    private var matches: [Paper] {
        documents.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) ||
            $0.byline.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { library.showingDocuments = false } label: {
                    Image(systemName: "chevron.left").frame(width: 44, height: 44)
                }.accessibilityLabel("Library")
                Spacer()
                Text("Documents").font(.system(.title2, design: .serif, weight: .medium))
                Spacer()
                PhotosPicker(selection: $photos, maxSelectionCount: PageIssue.maxPages,
                             selectionBehavior: .ordered, matching: .images) {
                    Image(systemName: "photo.on.rectangle.angled").frame(width: 44, height: 44)
                }.accessibilityLabel("Import from Images")
                    .accessibilityHint("Select up to 20 pages in reading order")
                Button { choose() } label: {
                    Image(systemName: "plus").frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("Import document")
            }.padding(.horizontal, 10).padding(.vertical, 5)
            Divider()
            if library.pendingDocuments > 0 {
                HStack {
                    Button { query = ""; library.receive(documents: true) } label: {
                        Label("Import shared documents (\(library.pendingDocuments))", systemImage: "tray.and.arrow.down")
                    }
                    Spacer()
                    Button { discard = true } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                        .accessibilityLabel("Clear pending documents")
                        .confirmationDialog("Discard pending documents?", isPresented: $discard, titleVisibility: .visible) {
                            Button("Discard", role: .destructive) { library.discardInbox(documents: true) }
                        }
                }.padding(.horizontal, 18)
            }
            if documents.isEmpty {
                ContentUnavailableView {
                    Label("Read a document", systemImage: "doc.text")
                } description: {
                    Text("Choose a text file or select photos in page order. Documents stay off your main shelf and widgets.")
                } actions: {
                    Button(action: choose) {
                        Text("Choose from Files").frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(Color.surface(scheme == .dark))
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        HStack {
                            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                            TextField("Title or filename", text: $query).textFieldStyle(.plain)
                            if !query.isEmpty {
                                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                                    .accessibilityLabel("Clear search")
                            }
                        }.padding(12).background(.quaternary, in: .rect(cornerRadius: 12))
                        if matches.isEmpty { Text("No matching documents.").foregroundStyle(.secondary) }
                        ForEach(matches) { paper in
                            row(paper)
                            Divider()
                        }
                    }.frame(maxWidth: 620).padding(22).frame(maxWidth: .infinity)
                }.scrollDismissesKeyboard(.interactively)
            }
            Divider()
            if let id = library.duplicatePaste, let item = library.paper(id) {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.circle").foregroundStyle(Color.accent(scheme == .dark))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Already saved").font(.subheadline.weight(.semibold))
                        Text(item.title).font(.footnote).lineLimit(1).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Open") { library.duplicatePaste = nil; library.open(id) }
                    Button { library.duplicatePaste = nil } label: {
                        Image(systemName: "xmark").frame(width: 36, height: 44)
                    }.accessibilityLabel("Dismiss duplicate notice")
                }.padding(.leading, 18).padding(.trailing, 8).padding(.vertical, 6)
                    .background(.secondary.opacity(0.08))
            }
            HStack(spacing: 12) {
                Text("Paste Markdown or a public X post link.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                PasteButton(supportedContentTypes: [.plainText, .url]) { providers in
                    guard let first = providers.first else { return }
                    query = ""
                    library.paste(first)
                }
                .disabled(library.busy)
                .accessibilityIdentifier("pasteDocument")
                .foregroundStyle(Color.surface(scheme == .dark))
                .accessibilityHint("Import an X article or photo post, or save copied text as Markdown")
            }.padding(.horizontal, 18).padding(.vertical, 12)
        }
        .foregroundStyle(Color.ink(scheme == .dark))
        .background(Color.surface(scheme == .dark).ignoresSafeArea())
        .onDisappear { library.duplicatePaste = nil }
        .onChange(of: photos) { _, items in
            guard !items.isEmpty else { return }
            photos = []
            query = ""
            library.add(.photos(items))
        }
        .alert("Rename document", isPresented: Binding(get: { renaming != nil },
            set: { if !$0 { renaming = nil } }), presenting: renaming) { paper in
            TextField("Title", text: $draft)
            Button("Save") {
                library.renameDocument(paper.id, title: draft)
                query = ""
            }.disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.count > 500)
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Only the title in Folio changes.") }
        .confirmationDialog("Archive for 14 days?", isPresented: Binding(get: { archiving != nil },
            set: { if !$0 { archiving = nil } }), titleVisibility: .visible, presenting: archiving) { paper in
            Button("Archive") { library.archive(paper.id) }
            Button("Cancel", role: .cancel) {}
        } message: { paper in
            Text("Restore “\(paper.title)” from the library’s Archive within 14 days. After that, Folio deletes its copy and highlights.")
        }
        .alert("Remove document?", isPresented: Binding(get: { deleting != nil },
            set: { if !$0 { deleting = nil } }), presenting: deleting) { paper in
            Button("Remove", role: .destructive) { library.remove(paper.id) }
            Button("Cancel", role: .cancel) {}
        } message: { paper in Text("Delete Folio’s copy of “\(paper.title)” and its highlights? The original stays in Files.") }
    }

    private func row(_ paper: Paper) -> some View {
        HStack(spacing: 10) {
            Button { library.open(paper.id) } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Kicker(paper.document?.label ?? "Document").foregroundStyle(Color.accent(scheme == .dark))
                    Text(paper.title).font(.system(.headline, design: .serif)).lineLimit(3)
                    Text(paper.byline).lineLimit(1).truncationMode(.middle).font(.footnote).foregroundStyle(.secondary)
                    if paper.status == .finished {
                        Label("Finished", systemImage: "checkmark.circle").font(.caption)
                    } else {
                        let progress = paper.position.textFraction ?? 0
                        HStack {
                            ProgressView(value: progress).frame(maxWidth: 96)
                            Text(progress, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                            Text("· \(paper.minutes ?? 1) min read")
                        }.font(.caption)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Menu {
                Button { library.refreshDocument(paper.id) } label: {
                    Label("Refresh formatting", systemImage: "arrow.clockwise")
                }
                Button { draft = paper.title; renaming = paper } label: { Label("Rename", systemImage: "pencil") }
                if paper.document == .folioscan {
                    PageShare(file: library.file(paper), title: paper.title)
                } else {
                    ShareLink(item: library.file(paper)) { Label("Share original", systemImage: "square.and.arrow.up") }
                }
                Button { archiving = paper } label: { Label("Archive for 14 days", systemImage: "archivebox") }
                Button(role: .destructive) { deleting = paper } label: { Label("Remove from Folio", systemImage: "trash") }
            } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }
                .accessibilityLabel("Options for " + paper.title)
        }
    }
}

struct DocumentPassage: View {
    let style: DocumentText.Style
    let kind: Article.Block.Kind
    let size: Double

    var body: some View {
        if style.divider {
            Divider()
        } else if !style.equations.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(style.equations.indices, id: \.self) { i in
                    let row = style.equations[i]
                    let equation = MathText(AttributedString(row.formula.source), size: size * 0.92, formula: row.formula)
                    let note = Text(verbatim: row.note).font(.system(size: size * 0.92, design: .serif))
                        .lineSpacing(size * 0.22).fixedSize(horizontal: false, vertical: true)
                    if row.formula.display {
                        VStack(spacing: 3) {
                            equation
                            if !row.note.isEmpty { note.foregroundStyle(.secondary) }
                        }
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 6) { equation.fixedSize(); note }
                    }
                }
            }.padding(.vertical, 8)
        } else if !style.table.isEmpty {
            ScrollView(.horizontal) {
                Grid(alignment: .topLeading, horizontalSpacing: 20, verticalSpacing: 10) {
                    ForEach(style.table.indices, id: \.self) { row in
                        GridRow {
                            ForEach(style.table[row].indices, id: \.self) { col in
                                MathText(style.table[row][col], size: size * 0.84).fontWeight(row == 0 ? .semibold : .regular)
                                    .frame(idealWidth: 130, maxWidth: 225, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        if row == 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                    }
                }.padding(14)
            }.font(.system(size: size * 0.84)).background(.secondary.opacity(0.07), in: .rect(cornerRadius: 12))
        } else {
            let scale = style.level == 1 ? 1.62 : style.level == 2 ? 1.3 : style.level > 0 ? 1.1 : 1
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                if !style.marker.isEmpty { Text(style.marker).foregroundStyle(.secondary) }
                MathText(style.text, size: size * scale, literal: kind == .code)
                    .font(.system(size: size * (kind == .code ? 0.81 : scale),
                                  weight: kind == .heading ? .semibold : .regular,
                                  design: kind == .code ? .monospaced : .serif))
                    .lineSpacing(size * (kind == .code ? 0.19 : 0.31))
                    .fixedSize(horizontal: false, vertical: true)
                    .italic(kind == .quote)
                    .accessibilityAddTraits(kind == .heading ? .isHeader : [])
            }
            .padding(.leading, CGFloat(min(4, max(0, style.depth - 1))) * 15)
            .padding(kind == .code ? 14 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(kind == .code ? Color.secondary.opacity(0.08) : .clear, in: .rect(cornerRadius: 12))
        }
    }
}
