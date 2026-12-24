import SwiftUI

struct AlphaXivSettingsView: View {
    @ObservedObject var client: DiscoverClient
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var testing = false
    @State private var issue: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label(client.connected ? "Connected" : "Using HF Daily and arXiv",
                          systemImage: client.connected ? "checkmark.circle" : "safari")
                    Text("Create a personal key in alphaXiv Settings → MCP/API. Folio keeps it in iOS Keychain on this device only and sends it solely to api.alphaxiv.org.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Section {
                    SecureField("Personal API key", text: $input)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    Button(testing ? "Testing…" : "Test & Save") {
                        issue = nil
                        testing = true
                    }.disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if let issue { Text(issue).font(.footnote).foregroundStyle(.secondary) }
                } footer: {
                    Text("Folio looks up missing paper titles on arXiv. Search retries on arXiv if alphaXiv fails or returns no usable papers. Related searches send only the title you choose.")
                }
                if client.connected {
                    Button("Forget alphaXiv key", role: .destructive) {
                        do { try client.forget(); input = ""; dismiss() }
                        catch { issue = error.localizedDescription }
                    }
                }
            }
            .disabled(testing)
            .navigationTitle("alphaXiv Account")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .task(id: testing) {
                guard testing else { return }
                defer { testing = false; input = "" }
                do { try await client.connect(input); dismiss() }
                catch { if !Task.isCancelled { issue = error.localizedDescription } }
            }
        }
    }
}

struct DiscoverView: View {
    @ObservedObject var client: DiscoverClient
    @EnvironmentObject private var library: Library
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var feed = DiscoverFeed.hot
    @State private var query = ""
    @State private var items: [DiscoverItem] = []
    @State private var preview: DiscoverItem?
    @State private var account = false
    @State private var loading = false
    @State private var issue: String?
    @State private var saving: String?
    @State private var requestID = UUID()
    @FocusState private var editing: Bool

    private var saved: Set<String> { library.shelf.savedArxivIDs }
    private var related: [Paper] { library.shelf.active.filter { $0.arxiv != nil } }
    private var dark: Bool { scheme == .dark }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    filters
                    if feed == .hot, let pick = library.discoverPick {
                        Text("From Research picks").font(.caption).foregroundStyle(.secondary)
                        row(items.first(where: { $0.id == pick.id }) ?? pick)
                    }
                    if loading { ProgressView("Finding papers…").frame(maxWidth: .infinity).padding() }
                    if let issue { Text(issue).font(.subheadline).foregroundStyle(.secondary) }
                    if !loading && items.isEmpty && feed != .search("") {
                        if issue == nil { Text("No papers found. Try another search.").foregroundStyle(.secondary) }
                        Button("Try again") { Task { await load(refresh: true) } }
                    }
                    ForEach(items.filter { feed != .hot || $0.id != library.discoverPick?.id }) { item in
                        Divider()
                        row(item)
                    }
                }.padding(22)
            }
            .background(Color.surface(dark))
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await load(refresh: true) }
            .navigationTitle("Discover")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $account) { AlphaXivSettingsView(client: client) }
            .sheet(item: $preview) { item in details(item) }
            .task(id: feed) { await load() }
            .onDisappear { requestID = UUID() }
            .onChange(of: client.revision) { _, _ in
                query = ""
                items = []
                if feed == .hot { Task { await load() } } else { feed = .hot }
            }
            .onChange(of: library.error) { _, error in
                if let error {
                    preview = nil
                    issue = error
                    library.error = nil
                }
            }
            .onChange(of: library.busy) { _, busy in if !busy { saving = nil } }
        }
        .tint(Color.accent(dark))
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                let count = library.shelf.active.filter { $0.status == .reading }.count
                if count > 0 { Text("\(count) in progress on your shelf").font(.footnote).foregroundStyle(.secondary) }
                Spacer()
                Button { account = true } label: {
                    Text(client.connected ? "alphaXiv" : "HF Daily · arXiv").font(.caption.weight(.medium))
                        .padding(.horizontal, 12).padding(.vertical, 8).background(.quaternary, in: Capsule())
                }.accessibilityHint("Open alphaXiv Account")
            }
            Picker("Feed", selection: $feed) {
                Text(client.connected ? "Hot" : "Trending").tag(DiscoverFeed.hot)
                if client.connected { Text("For You").tag(DiscoverFeed.forYou) }
                Text("Search").tag(searchTag)
            }.pickerStyle(.segmented)
            if case .search = feed {
                HStack {
                    TextField("Topic or paper title", text: $query).focused($editing)
                        .submitLabel(.search).onSubmit(search).textFieldStyle(.roundedBorder)
                    Button(action: search) { Image(systemName: "arrow.right.circle.fill").font(.title2) }
                        .accessibilityLabel("Search papers")
                }
                if !related.isEmpty {
                    Menu {
                        ForEach(related) { paper in
                            Button(paper.title) { query = paper.title; search() }
                        }
                    } label: { Label("Related to a paper", systemImage: "books.vertical") }
                    Text("Only the selected title is sent. \(client.connected ? "Search can fall back to arXiv." : "")")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var searchTag: DiscoverFeed {
        if case .search = feed { return feed }
        return .search("")
    }

    private func search() {
        let term = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
        guard !term.isEmpty else { return }
        editing = false
        if feed == .search(term) { Task { await load(refresh: true) } }
        else { feed = .search(term) }
    }

    private func row(_ item: DiscoverItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { preview = item } label: {
                VStack(alignment: .leading, spacing: 7) {
                    Text(item.title).font(.system(.title3, design: .serif, weight: .medium))
                    if !item.byline.isEmpty { Text(item.byline).font(.caption).lineLimit(1).foregroundStyle(.secondary) }
                    if !item.summary.isEmpty { Text(item.summary).font(.subheadline).lineLimit(3).foregroundStyle(.secondary) }
                }.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            HStack {
                Text(item.source.rawValue).font(.caption).padding(.horizontal, 9).padding(.vertical, 5)
                    .background(.quaternary, in: Capsule())
                Spacer()
                saveButton(item, full: false)
            }
        }
    }

    private func details(_ item: DiscoverItem) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(item.title).font(.system(.title2, design: .serif, weight: .semibold))
                    if !item.byline.isEmpty { Text(item.byline).foregroundStyle(.secondary) }
                    saveButton(item, full: true)
                    if let url = AlphaXivLink.absURL(item.id) { Link("Open on alphaXiv", destination: url) }
                    Text(item.summary.isEmpty ? "Abstract unavailable." : item.summary)
                        .font(.system(.body, design: .serif)).lineSpacing(5)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(22)
            }.navigationTitle("Abstract")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { preview = nil } } }
        }
    }

    @ViewBuilder private func saveButton(_ item: DiscoverItem, full: Bool) -> some View {
        if saved.contains(item.id) {
            Label("Saved", systemImage: "checkmark").font(.subheadline).foregroundStyle(.secondary)
        } else if saving == item.id {
            Button("Cancel save") { library.cancel() }
        } else {
            Button(full ? "Save to Folio" : "Save") {
                guard let link = try? PaperLink(item.arxivID), link.arxiv != nil else { return }
                saving = item.id
                library.add(.remote(link), start: false)
            }.buttonStyle(.bordered).disabled(library.busy)
        }
    }

    private func load(refresh: Bool = false) async {
        let token = UUID()
        requestID = token
        issue = nil
        if !refresh { items = [] }
        if feed == .search("") { query = ""; loading = false; editing = true; return }
        loading = true
        defer { if token == requestID { loading = false } }
        do {
            let requestedFeed = feed
            let page = try await client.load(requestedFeed, refresh: refresh)
            guard token == requestID, feed == requestedFeed, !Task.isCancelled else { return }
            items = page.items
            issue = page.notice
            if phase == .active && !page.cached && page.notice == nil { library.publishDiscover(page.items, from: requestedFeed) }
        } catch is CancellationError {
        } catch {
            guard token == requestID, !Task.isCancelled else { return }
            if error is URLError || (error as? AlphaXivError) == .offline {
                issue = "Connect to browse new papers — your saved library is always offline."
            } else { issue = error.localizedDescription }
        }
    }
}
