import SwiftUI
import UniformTypeIdentifiers

#if !CHECKS
@main
struct FolioApp: App {
    #if DEBUG && targetEnvironment(simulator) && os(iOS)
    @StateObject private var library = Library.simulatorLibrary() ?? Library()
    #else
    @StateObject private var library = Library()
    #endif
    var body: some Scene {
        WindowGroup { Root().environmentObject(library) }
    }
}
#endif

// A new identity on each opening keeps a late delegate callback from
// dismissing the next picker or routing its file to the previous importer.
struct FileRequest {
    struct Session: Identifiable {
        let id = UUID()
        let documents: Bool
        var types: [UTType] { documents ? DocumentFormat.pickerTypes : [.pdf] }
    }
    var active: Session?

    mutating func present(documents: Bool) {
        guard active == nil else { return }
        active = Session(documents: documents)
    }

    mutating func finish(_ session: Session) -> Bool {
        guard active?.id == session.id else { return false }
        active = nil
        return true
    }
}

#if os(iOS)
private struct FilesPicker: UIViewControllerRepresentable {
    let session: FileRequest.Session
    let complete: (URL?) -> Void

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let complete: (URL?) -> Void
        init(_ complete: @escaping (URL?) -> Void) { self.complete = complete }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            complete(urls.first)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { complete(nil) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(complete) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: session.types)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}
#endif

struct Root: View {
    @EnvironmentObject var library: Library
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase
    @State private var confirmation = false
    @State private var scope: LibraryScope = .all
    @State private var adding = false
    @State private var files = FileRequest()
    @State private var afterDismiss = false
    @State private var details: Paper?
    @State private var management: ManagementPage?
    @State private var start = true
    @State private var incoming: URL?
    @State private var discovering = false
    @State private var account = false
    @StateObject private var discovery = DiscoverClient()
    var body: some View {
        ZStack {
            Color.surface(scheme == .dark).ignoresSafeArea()
            if let paper = library.reader {
                if paper.isArticle || paper.document != nil {
                    ArticleReader(paper: paper, source: paper.source).id(paper.layoutID ?? paper.id)
                        .id(paper.isArticle ? library.refreshed : nil)
                } else {
                    Reader(paper: paper, url: library.pdf(paper.id)).id(paper.id).id(library.refreshed)
                }
            } else if library.showingDocuments {
                DocumentsView(choose: { files.present(documents: true) })
            } else {
                Bookshelf(adding: $adding, details: $details, scope: $scope, management: $management,
                          discovering: $discovering, account: $account)
            }
            if library.lookupRequested {
                Color.black.opacity(0.3).ignoresSafeArea()
                VStack(spacing: 16) {
                    Text("Look up this X post?").font(.headline)
                    Text("X didn’t include the full post. Folio can send its public post ID to FxTwitter, a third-party service. Your clipboard text and tracking parameters stay private.")
                        .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    Button("Allow for public posts") { library.decideLookup(true, remember: true) }
                        .buttonStyle(.borderedProminent)
                    Button("Allow once") { library.decideLookup(true) }
                    Button("Cancel", role: .cancel) { library.decideLookup(false) }
                }.padding(24).frame(maxWidth: 360).background(.regularMaterial, in: .rect(cornerRadius: 24)).padding()
            } else if library.busy {
                Color.black.opacity(0.2).ignoresSafeArea()
                VStack(spacing: 18) {
                    ProgressView()
                    Text(library.pageProgress ?? "Saving to Folio…").font(.headline)
                    Button("Cancel") { library.cancel() }
                }.padding(28).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
            }
        }.tint(.accent(scheme == .dark))
        .overlay(alignment: .top) {
            if confirmation {
                Label("Formatting refreshed", systemImage: "checkmark.circle.fill")
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("formattingConfirmation")
                    .font(.subheadline.weight(.medium)).padding(12)
                    .background(.regularMaterial, in: Capsule()).padding(.top, 8)
                    .allowsHitTesting(false)
            }
        }
        .task(id: library.refreshed) {
            confirmation = library.refreshed != nil
            if confirmation {
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled { confirmation = false }
            }
        }
        .sheet(isPresented: $adding, onDismiss: {
            if afterDismiss { afterDismiss = false; files.present(documents: false) }
        }) {
            AddPaper(start: $start, choose: {
                afterDismiss = true
                adding = false
            }) { link in
                adding = false
                scope = .all
                library.add(.remote(link), start: start)
            }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
        .onChange(of: discovery.revision) { _, _ in library.clearDiscover() }
        .onChange(of: library.discoverRequest) { _, _ in discovering = true }
        .sheet(isPresented: $discovering, onDismiss: { library.discoverPick = nil }) {
            DiscoverView(client: discovery).id(library.discoverRequest)
                .environmentObject(library).presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $account) { AlphaXivSettingsView(client: discovery) }
        .sheet(item: $management) { page in
            ManagementView(page: page).environmentObject(library).presentationDragIndicator(.visible)
        }
        .sheet(item: $details) { paper in
            PaperInfo(paper: paper).environmentObject(library).presentationDragIndicator(.visible)
        }
        #if os(iOS)
        .sheet(item: $files.active) { session in
            FilesPicker(session: session) { url in
                guard files.finish(session), let url else { return }
                importFile(url, documents: session.documents)
            }.presentationDragIndicator(.visible)
        }
        #else
        .fileImporter(isPresented: Binding(get: { files.active != nil }, set: { if !$0 { files.active = nil } }),
                      allowedContentTypes: files.active?.types ?? [.pdf]) { [session = files.active] result in
            guard let session else { return }
            do { importFile(try result.get(), documents: session.documents) }
            catch { library.error = error.localizedDescription }
        }
        #endif
        .alert("Folio", isPresented: Binding(get: { !discovering && library.error != nil }, set: { if !$0 { library.error = nil } })) {
            Button("OK") { library.error = nil }
        } message: { Text(library.error ?? "") }
        .onChange(of: library.shelf.collectionNames) { _, names in
            if case .collection(let name) = scope, !names.contains(name) { scope = .all }
        }
        .onOpenURL { url in
            afterDismiss = false
            adding = false
            files.active = nil
            details = nil
            management = nil
            // Dismissing an open Discover sheet would clear the incoming pick on dismissal.
            if Bridge.widgetRoute(url)?.opensDiscover != true { discovering = false }
            account = false
            if library.busy { incoming = url } else { handle(url) }
        }
        .onChange(of: library.busy) { _, busy in
            if !busy, let incoming { self.incoming = nil; handle(incoming) }
        }
        .onChange(of: phase, initial: true) { _, new in
            if new == .active { library.expireArchive(); library.refreshInbox() }
        }
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { now in
            if phase == .active { library.expireArchive(now: now) }
        }
    }
    private func importFile(_ url: URL, documents: Bool) {
        if documents {
            guard DocumentFormat(rawValue: url.pathExtension.lowercased()) != nil else {
                library.error = DocumentIssue.type.localizedDescription
                return
            }
            library.add(.local(url))
        } else {
            scope = .all
            library.add(.local(url), start: start)
        }
    }
    private func handle(_ url: URL) {
        if url.isFileURL { library.add(.local(url)) }
        else { library.handleWidget(url) }
    }
}

struct Bookshelf: View {
    @EnvironmentObject var library: Library
    @Environment(\.colorScheme) var scheme
    @Binding var adding: Bool
    @Binding var details: Paper?
    @Binding var scope: LibraryScope
    @Binding var management: ManagementPage?
    @Binding var discovering: Bool
    @Binding var account: Bool
    @State private var tab = 0
    @State private var search = ""
    @State private var searching = false
    @State private var discard = false
    @FocusState private var focused: Bool
    private var dark: Bool { scheme == .dark }
    private var subset: Shelf { library.shelf.scoped(scope) }
    private var current: Paper? { subset.current }
    private var filtered: [Paper] {
        subset.papers.filter { paper in
            if !search.isEmpty {
                let fields = [paper.title, paper.byline] + (paper.collections ?? [])
                return fields.joined(separator: " ").localizedCaseInsensitiveContains(search)
            }
            if tab == 1 { return paper.status == .finished }
            if tab == 2 { return !paper.marks.isEmpty }
            return paper.status != .finished && paper.id != current?.id
        }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 23) {
                header
                if library.pending > 0 {
                    HStack {
                        Button { scope = .all; tab = 0; library.receive() } label: {
                            Label("Import shared items (\(library.pending))", systemImage: "tray.and.arrow.down.fill")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        Button { discard = true } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                            .accessibilityLabel("Clear shared inbox")
                            .confirmationDialog("Discard pending imports? Your library and original files will stay intact.", isPresented: $discard, titleVisibility: .visible) {
                                Button("Clear inbox", role: .destructive) { library.discardInbox() }
                            }
                    }.padding(5).background(.quaternary, in: .rect(cornerRadius: 15))
                }
                if library.shelf.active.isEmpty { welcome }
                else {
                    LibraryScopes(shelf: library.shelf, scope: $scope)
                        .padding(.vertical, -8)
                    if searching {
                        TextField("Title, author or collection", text: $search).textFieldStyle(.plain).focused($focused)
                            .padding(13).background(.quaternary, in: .rect(cornerRadius: 14))
                    }
                    if search.isEmpty, tab == 0, let current { hero(current) }
                    if search.isEmpty {
                        Picker("Collection", selection: $tab) {
                            Text("Library").tag(0)
                            Text("Finished").tag(1)
                            Text("Highlights").tag(2)
                        }.pickerStyle(.segmented).labelsHidden()
                    }
                    rows
                }
            }.frame(maxWidth: 600).padding(.horizontal, 21).padding(.top, 14).padding(.bottom, 42)
                .frame(maxWidth: .infinity)
        }.foregroundStyle(Color.ink(dark)).buttonStyle(.plain).scrollDismissesKeyboard(.interactively)
    }
    private var header: some View {
        HStack(spacing: 6) {
            Text("Folio").font(.system(size: 43, weight: .medium, design: .serif)).tracking(-1.7)
                .lineLimit(1).minimumScaleFactor(0.6)
            Spacer()
            if !library.shelf.active.isEmpty {
                Button {
                    searching.toggle()
                    search = ""
                    focused = searching
                } label: {
                    Image(systemName: searching ? "xmark" : "magnifyingglass").font(.title3).frame(width: 44, height: 44)
                }.accessibilityLabel(searching ? "Close search" : "Search library")
            }
            Button { discovering = true } label: {
                Image(systemName: "safari").font(.title3).frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("Discover papers").accessibilityIdentifier("discoverButton")
            Menu {
                Button { library.showingDocuments = true } label: { Label("Documents", systemImage: "doc.text") }
                Button { management = .archive } label: { Label("Archive", systemImage: "archivebox") }
                Button { management = .storage } label: { Label("Storage", systemImage: "internaldrive") }
                Button { account = true } label: { Label("alphaXiv Account", systemImage: "person.crop.circle") }
                if library.remembersLookup {
                    Button("Forget FxTwitter permission") { library.decideLookup(false, remember: true) }
                }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }.accessibilityLabel("Library options")
            Button { adding = true } label: {
                Image(systemName: "plus").font(.title3.weight(.medium)).frame(width: 45, height: 45)
                    .foregroundStyle(Color.surface(dark)).background(Color.accent(dark), in: Circle())
            }.accessibilityLabel("Add to library")
        }
    }
    private var welcome: some View {
        VStack(alignment: .leading, spacing: 28) {
            VStack(alignment: .leading, spacing: 20) {
                Image(systemName: "bookmark.fill").font(.title).foregroundStyle(Color.saffron)
                Text("A few pages\nat a time.").font(.system(size: 37, weight: .medium, design: .serif))
                    .foregroundStyle(Color.paper).fixedSize(horizontal: false, vertical: true)
                Button { adding = true } label: {
                    Label(library.shelf.papers.contains(where: { $0.document == nil }) ? "Add a read" : "Add your first read", systemImage: "plus").font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 18).padding(.vertical, 14).foregroundStyle(Color.spruce).background(Color.paper, in: Capsule())
                }.padding(.top, 18)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(25).background { CoverBackground() }.clipShape(.rect(cornerRadius: 26))
            Label("Save a PDF, arXiv paper or web article to read offline.", systemImage: "doc.badge.plus")
            Label("Add Folio to your Home Screen or Lock Screen to resume with a tap.", systemImage: "square.grid.2x2")
        }.font(.body).foregroundStyle(Color.ink(dark).opacity(0.78)).lineSpacing(3)
    }
    private func hero(_ paper: Paper) -> some View {
        VStack(spacing: 0) {
            Button { library.open(paper.id) } label: {
                Cover(item: paper.bookmark).padding(22).background { CoverBackground() }.clipShape(.rect(cornerRadius: 24))
            }.accessibilityHint("Open reader").accessibilityIdentifier("currentPaper")
            HStack {
                Label("Saved offline", systemImage: "checkmark.circle").font(.caption)
                Spacer()
                ItemMenu(paper: paper, details: $details, featured: true).id(paper.id)
            }.padding(.horizontal, 4).foregroundStyle(.secondary)
        }.padding(.bottom, -16)
    }
    @ViewBuilder private var rows: some View {
        if subset.papers.isEmpty && search.isEmpty {
            ContentUnavailableView(scope == .articles ? "No articles yet" : "No papers yet",
                                   systemImage: scope == .articles ? "newspaper" : "doc.text",
                                   description: Text(scope == .articles ? "Tap + to save an article or blog link." : "Tap + to save a PDF or arXiv paper."))
        } else if filtered.isEmpty {
            Text(!search.isEmpty ? "No matches in this group." : ["Your next read will appear here.", "Finished items will appear here.", "Highlight PDF text or hold an article paragraph to save it here."][tab])
                .font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 18).frame(maxWidth: .infinity)
        } else {
            LazyVStack(alignment: .leading, spacing: 18) {
                ForEach(filtered) { paper in
                    if tab == 2 && search.isEmpty {
                        Kicker(paper.title).lineLimit(2)
                        ForEach(paper.marks) { mark in
                            Button {
                                library.update(paper.id) { $0.position = Position(index: mark.index); $0.textMode = false }
                                library.open(paper.id)
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(mark.text).font(.system(.body, design: .serif)).lineLimit(4)
                                    Text(paper.isArticle ? "Passage \(mark.index + 1)" : "Page \(mark.index + 1)").font(.caption).foregroundStyle(.secondary)
                                }.padding(.leading, 12).overlay(alignment: .leading) { Color.saffron.frame(width: 3) }
                            }
                        }
                    } else {
                        HStack(spacing: 10) {
                            Button { library.open(paper.id) } label: {
                                HStack(spacing: 14) {
                                    MiniCover(paper: paper)
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(paper.title).font(.system(.headline, design: .serif)).lineLimit(3)
                                        Text(paper.byline).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                        Text(status(paper)).font(.caption.weight(.medium)).foregroundStyle(Color.accent(dark))
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                }.contentShape(Rectangle())
                            }
                            ItemMenu(paper: paper, details: $details)
                        }
                    }
                    Divider()
                }
            }
        }
    }
    private func status(_ p: Paper) -> String {
        if p.isArticle {
            if p.status == .finished { return "Article · Finished" }
            return "Article · " + p.bookmark.compactProgress
        }
        switch p.status {
        case .reading: return "Page \(p.position.index + 1) of \(p.count)"
        case .finished: return "Finished"
        case .queue: return "Up next · \(p.count) pages"
        }
    }
}

private struct ItemMenu: View {
    let paper: Paper
    @Binding var details: Paper?
    var featured = false
    @EnvironmentObject private var library: Library
    @State private var archiving = false

    var body: some View {
        Menu {
            Button { details = paper } label: { Label("Details", systemImage: "info.circle") }
            Button { archiving = true } label: { Label("Archive for 14 days", systemImage: "archivebox") }
        } label: {
            if featured {
                Label("More", systemImage: "ellipsis.circle").font(.subheadline).frame(minHeight: 44)
            } else {
                Image(systemName: "ellipsis").frame(width: 44, height: 44)
            }
        }
        .accessibilityLabel("Options for " + paper.title)
        .archivePrompt($archiving) { library.archive(paper.id) }
    }
}

struct MiniCover: View {
    let paper: Paper
    var body: some View {
        let choices: [Color] = [.spruce, Color(red: 0.56, green: 0.27, blue: 0.19), Color(red: 0.21, green: 0.29, blue: 0.43)]
        ZStack(alignment: .topLeading) {
            choices[Int(paper.hash.utf8.first ?? 0) % choices.count]
            Leaves().offset(x: 8, y: 18)
            Group {
                if paper.document != nil { Image(systemName: "doc.text") }
                else if paper.isArticle { Image(systemName: "newspaper").font(.title2) }
                else { Text(String(paper.title.prefix(1))).font(.system(size: 26, design: .serif)) }
            }.foregroundStyle(Color.paper).padding(8)
        }.frame(width: 56, height: 76).clipShape(.rect(cornerRadius: 6)).accessibilityHidden(true)
    }
}
