import SwiftUI

struct ArticleReader: View {
    @EnvironmentObject private var library: Library
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme
    let paper: Paper
    let source: URL?
    @State private var styles: [DocumentText.Style] = []
    private var label: String { paper.document?.label ?? "Article" }
    @AppStorage("readingSize") private var size = 19.0
    @AppStorage("readingTheme") private var theme = 0
    @State private var blocks: [Article.Block] = []
    @AppStorage("showFigures") private var showFigures = true
    @AppStorage("showCaptions") private var showCaptions = true
    @State private var figures: [Figure] = []
    @State private var pages: [Figure] = []
    @State private var post: URL?
    @State private var original: Figure?
    @State private var pictures: [Int: [Figure]] = [:]
    @State private var pageAt: [Int: Int] = [:]
    @State private var legacy = false
    @State private var gallery = false
    @State private var selected: Figure?
    @State private var fetching = false
    @State private var refreshIssue: String?
    @State private var progress = ReaderProgress()
    @State private var ready = false
    @State private var appearance = false
    @State private var failed = false
    @State private var archiving = false
    @State private var finishing = false
    @State private var jump: Int?
    private var dark: Bool { theme == 0 ? scheme == .dark : theme == 2 }
    private var ink: Color { .ink(dark) }
    private var background: Color {
        theme == 1 ? Color(red: 0.96, green: 0.90, blue: 0.78) : .surface(dark)
    }
    private var marks: [Mark] { library.paper(paper.id)?.marks ?? [] }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: leave) { icon("chevron.left") }.accessibilityLabel(paper.document == nil ? "Library" : "Documents")
                Text(source?.host ?? paper.byline).font(.subheadline.weight(.medium)).lineLimit(1).frame(maxWidth: .infinity)
                if !pages.isEmpty {
                    Button { original = pages[progress.page] } label: { icon("doc.viewfinder") }
                        .accessibilityLabel("Show original pages")
                }
                Menu {
                    if let source {
                        Button { gallery = true } label: { Label("Figures", systemImage: "photo.on.rectangle") }
                        Button { refresh() } label: { Label("Download figures", systemImage: "arrow.down.circle") }
                            .disabled(fetching || blocks.isEmpty)
                        Link(destination: source) { Label("Open original", systemImage: "safari") }
                        ShareLink(item: source) { Label("Share article link", systemImage: "square.and.arrow.up") }
                    } else if paper.document == .folioscan {
                        if let post { Link("Open post on X", destination: post) }
                        PageShare(file: library.file(paper), title: paper.title)
                    } else {
                        ShareLink(item: library.file(paper)) { Label("Share original", systemImage: "square.and.arrow.up") }
                    }
                    Button { save(); library.refreshReader(paper.id) } label: {
                        Label("Refresh formatting", systemImage: "arrow.clockwise")
                    }.disabled(fetching || library.busy)
                    Button { archiving = true } label: { Label("Archive for 14 days", systemImage: "archivebox") }
                    Button { finishing = true } label: { Label("Mark as finished", systemImage: "checkmark.circle") }
                } label: { icon("ellipsis.circle") }.accessibilityLabel("Reading options")
            }.padding(.horizontal, 10)
            Divider()
            if failed {
                ContentUnavailableView {
                    Label("Saved copy unavailable", systemImage: "newspaper")
                } description: { Text("The offline copy couldn’t be read.") }
                actions: { if let source { Link("Open original", destination: source) } }
            } else if blocks.isEmpty {
                Spacer()
                ProgressView()
                Spacer()
            } else {
                readingSurface
            }
            ReaderBar(progress: progress).tint(ink)
            HStack {
                Menu {
                    Button("Beginning") { jump = -1 }
                    ForEach(blocks.indices.filter { blocks[$0].kind == .heading }, id: \.self) { i in
                        Button(blocks[i].text) { jump = i }
                    }
                    if !marks.isEmpty {
                        Section("Highlights") {
                            ForEach(marks) { mark in
                                Button(String(mark.text.prefix(60))) { jump = mark.index }
                            }
                        }
                    }
                } label: { icon("list.bullet") }.accessibilityLabel("Sections and highlights")
                Spacer()
                ReaderEstimate(progress: progress, minutes: paper.minutes ?? 1, article: source != nil)
                Spacer()
                Button { appearance = true } label: { icon("textformat.size") }.accessibilityLabel("Appearance")
            }.padding(.horizontal, 14)
        }
        .foregroundStyle(ink).tint(Color.accent(dark)).background(background.ignoresSafeArea())
        .readerBackGesture(enabled: original == nil && selected == nil && !library.busy, leave: leave)
        .viewer($selected)
        #if os(iOS)
        .fullScreenCover(item: $original) { page in originals(page) }
        #else
        .sheet(item: $original) { page in originals(page) }
        #endif
        .sheet(isPresented: $gallery) {
            FigureList(items: figures) { item in
                showFigures = true
                jump = item.anchor
            }
        }
        .alert("Article figures", isPresented: Binding(get: { refreshIssue != nil }, set: { if !$0 { refreshIssue = nil } })) {
            Button("OK") { refreshIssue = nil }
        } message: { Text(refreshIssue ?? "") }
        .task {
            guard blocks.isEmpty else { return }
            let path = library.file(paper)
            do {
                progress.fraction = paper.position.textFraction ?? 0
                if paper.document == .folioscan {
                    let book = try await Task.detached(priority: .userInitiated) { try ImageDocument.load(path) }.value
                    pages = book.pages
                    for i in pages.indices { pageAt[pages[i].anchor] = i }
                    figures = book.details
                    post = book.post
                    blocks = book.blocks.map(ImageDocument.structured)
                } else if let format = paper.document {
                    let document = try await Task.detached(priority: .userInitiated) {
                        try DocumentText.read(Data(contentsOf: path), format: format)
                    }.value
                    styles = document.styles
                    blocks = document.blocks
                } else {
                    let article = try await Task.detached(priority: .userInitiated) {
                        try JSONDecoder().decode(Article.self, from: Data(contentsOf: path))
                    }.value
                    guard !article.blocks.isEmpty else { throw ImportIssue.article }
                    figures = article.figures ?? []
                    legacy = article.figures == nil || article.imagesRemoved == true
                    blocks = article.blocks
                }
                pictures = Dictionary(grouping: figures, by: \.anchor)
            } catch { failed = true }
        }
        .onChange(of: phase) { _, state in if state != .active { save() } }
        .onDisappear { save() }
        .onChange(of: library.resumeRequest) { _, _ in appearance = false; finishing = false; gallery = false; selected = nil; original = nil }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            if phase == .active && !library.busy && progress.shouldSave { save() }
        }
        .sheet(isPresented: $appearance) {
            ScrollView { VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Text("Reading style").font(.system(.title2, design: .serif))
                    Spacer()
                    Button("Done") { appearance = false }
                }
                HStack { Text("A").font(.caption); Slider(value: $size, in: 15...30, step: 1); Text("A").font(.title) }
                Picker("Background", selection: $theme) {
                    Text("System").tag(0)
                    Text("Sepia").tag(1)
                    Text("Night").tag(2)
                }.pickerStyle(.segmented)
                if source != nil { FigureOptions() }
                Text(source == nil ? "Hold a passage to highlight or share it. Use the list button to jump to a heading or highlight." :
                    "Tap a figure to zoom. Hold a paragraph to highlight it. Interactive figures open on the original site.")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(24) }.presentationDetents([.height(420), .large]).presentationDragIndicator(.visible)
        }
        .archivePrompt($archiving) {
            save()
            library.archive(paper.id)
        }
        .confirmationDialog("Mark this read as finished?", isPresented: $finishing, titleVisibility: .visible) {
            Button("Mark as finished") { finish() }
        }
    }

    private func originals(_ page: Figure) -> some View {
        OriginalPages(pages: pages, start: pages.firstIndex(where: { $0.id == page.id }) ?? 0) {
            jump = $0
        }
    }

    private var readingSurface: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 19) {
                        Kicker("\(label) · \(paper.minutes ?? 1) min read").foregroundStyle(Color.accent(dark)).id(-1)
                        if styles.first?.level != 1 || blocks.first?.text != paper.title {
                            MathText(AttributedString(paper.title), size: max(33, size * 1.65)).font(.system(size: max(33, size * 1.65), weight: .medium, design: .serif))
                        }
                        if !pages.isEmpty {
                            Text("Text recognised on device. Tap a page to check charts, numbers and layout.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if let source {
                            Text(paper.byline).font(.subheadline).foregroundStyle(.secondary)
                            Link(destination: source) { Label("Open original", systemImage: "arrow.up.right.square") }
                                .font(.footnote.weight(.medium))
                        }
                        Divider()
                        if fetching { ProgressView("Saving figures…") }
                        else if legacy {
                            Button { refresh() } label: {
                                Label("Download figures for this copy", systemImage: "arrow.down.circle")
                            }.font(.subheadline)
                        }
                        ForEach(0...blocks.count, id: \.self) { i in
                            let pictures = self.pictures[i] ?? []
                            let visible = i < blocks.count && (blocks[i].kind != .caption || (pages.isEmpty && showCaptions))
                            if visible || ((showFigures || !pages.isEmpty) && !pictures.isEmpty) {
                                VStack(alignment: .leading, spacing: 12) {
                                    if showFigures || !pages.isEmpty {
                                        ForEach(pictures) { figure in
                                            InlineFigure(figure: figure, selection: $selected)
                                        }
                                    }
                                    if let page = pageAt[i] {
                                        Button { original = pages[page] } label: {
                                            HStack {
                                                Label(pages[page].caption, systemImage: "doc.viewfinder")
                                                Spacer()
                                                Text("View original").font(.footnote)
                                                Image(systemName: "chevron.right").font(.caption)
                                            }.font(.subheadline.weight(.medium)).padding(12)
                                                .background(.secondary.opacity(0.09), in: .rect(cornerRadius: 10))
                                        }
                                    } else if visible { paragraph(i) }
                                }.id(i)
                            }
                        }
                        Divider()
                        Button { finish() } label: { Label("Mark as finished", systemImage: "checkmark.circle") }
                            .buttonStyle(.borderedProminent).foregroundStyle(Color.surface(dark)).padding(.vertical, 10)
                    }.scrollTargetLayout().frame(maxWidth: 660, alignment: .leading).padding(24).frame(maxWidth: .infinity)
                    .onGeometryChange(for: Double.self) { frame in
                        let distance = max(1, frame.size.height - viewport.size.height)
                        return min(1, max(0, -frame.frame(in: .scrollView).minY / distance))
                    } action: { value in
                        if ready && value.isFinite { progress.record(value) }
                    }.id("ArticleBody")
                }
                .modifier(VisiblePassage(progress: progress, pages: pages.map(\.anchor)))
                .task {
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    ready = true
                    if paper.position.index > 0 && blocks.indices.contains(paper.position.index) && progress.fraction < 0.999 {
                        proxy.scrollTo(paper.position.index, anchor: .top)
                    } else if progress.fraction > 0 {
                        proxy.scrollTo("ArticleBody", anchor: UnitPoint(x: 0.5, y: progress.fraction))
                    }
                }.onChange(of: jump) { _, target in
                    if let target { proxy.scrollTo(target, anchor: .top); jump = nil }
                }
            }
        }
    }

    private func refresh() {
        guard let source, !fetching else { return }
        fetching = true
        Task {
            defer { fetching = false }
            do {
                let result = try await Intake.remote(PaperLink(source.absoluteString)).prepare(allowLookup: library.allowLookup)
                let saved = try library.addFigures(result, to: paper)
                pictures = Dictionary(grouping: saved, by: \.anchor)
                figures = saved
                legacy = false
                showFigures = true
            } catch is CancellationError { return }
            catch { refreshIssue = error.localizedDescription }
        }
    }

    private func paragraph(_ i: Int) -> some View {
        let block = blocks[i]
        let marked = marks.contains { $0.index == i && $0.text == block.text }
        let heading = block.kind == .heading
        let caption = block.kind == .caption
        let code = block.kind == .code
        return Group {
            if styles.indices.contains(i) {
                DocumentPassage(style: styles[i], kind: block.kind, size: size)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    if block.kind == .list { Text("•").foregroundStyle(.secondary) }
                    MathText(block.attributed, size: size * (heading ? 1.24 : caption ? 0.82 : 1), literal: code)
                        .font(.system(size: size * (heading ? 1.24 : caption || code ? 0.82 : 1),
                                      weight: heading ? .semibold : .regular, design: code ? .monospaced : .serif))
                        .italic(block.kind == .quote).lineSpacing(size * 0.31)
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(ink.opacity(caption ? 0.72 : 1))
                        .accessibilityAddTraits(heading ? .isHeader : [])
                }
            }
        }
        .padding(.leading, block.kind == .quote ? 14 : 0)
        .padding(.top, heading ? 10 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(marked ? Color.saffron.opacity(0.32) : .clear, in: .rect(cornerRadius: 5))
        .overlay(alignment: .leading) { if block.kind == .quote { Color.saffron.frame(width: 3) } }
        .contentShape(Rectangle())
        .contextMenu {
            Button {
                library.update(paper.id) { item in
                    if marked { item.marks.removeAll { $0.index == i && $0.text == block.text } }
                    else { item.marks.insert(Mark(text: block.text, index: i, rects: []), at: 0) }
                }
            } label: { Label(marked ? "Remove highlight" : "Highlight paragraph", systemImage: "highlighter") }
            ShareLink(item: block.text) { Label("Share passage", systemImage: "square.and.arrow.up") }
        }
    }
    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.title3).frame(width: 44, height: 44).contentShape(Rectangle())
    }
    private func leave() {
        guard library.reader?.id == paper.id else { return }
        library.reader = nil
        save()
    }
    private func save() {
        let fraction = progress.fraction
        guard ready, let current = library.paper(paper.id), current.layoutID == paper.layoutID,
              current.position.textFraction != fraction else { return }
        progress.saved = .now
        let anchor = min(max(0, current.count - 1), max(0, progress.anchor))
        library.commit { $0.save(paper.id, Position(index: anchor, textFraction: fraction), text: true) }
    }
    private func finish() {
        save()
        library.update(paper.id) { $0.status = .finished }
        library.reader = nil
    }
}

extension Article.Block {
    var attributed: AttributedString {
        var result = AttributedString(text)
        for style in styles ?? [] {
            guard let intent = style.intent,
                  let span = Article.textRange(offset: style.offset, length: style.length, in: text),
                  let range = Range(span, in: result) else { continue }
            // DraftJS allows overlapping emphasis, including linked text.
            for run in result[range].runs {
                result[run.range].inlinePresentationIntent = (run.inlinePresentationIntent ?? []).union(intent)
            }
        }
        var start = result.startIndex
        for ref in links {
            if let offset = ref.utf16Offset {
                guard let span = Article.textRange(offset: offset, length: ref.text.utf16.count, in: text),
                      text[span] == ref.text, let range = Range(span, in: result) else { continue }
                result[range].link = ref.destination
                start = range.upperBound
            } else if let range = result[start...].range(of: ref.text) {
                result[range].link = ref.destination
                start = range.upperBound
            }
        }
        return result
    }
}

// Geometry changes at scroll speed. Only the small footer views observe it.
// Store the top paragraph as well as the estimated fraction for lazy content.
@Observable private final class ReaderProgress {
    var fraction = 0.0
    var page = 0
    var anchor = 0
    var saved = ContinuousClock.now
    private var moved = ContinuousClock.now

    func record(_ value: Double) {
        fraction = value > 0 ? value : 0
        moved = .now
    }

    var shouldSave: Bool {
        moved.duration(to: .now) > .milliseconds(400) || saved.duration(to: .now) > .seconds(10)
    }
}

private struct VisiblePassage: ViewModifier {
    let progress: ReaderProgress
    let pages: [Int]
    @State private var top: Int?

    func body(content: Content) -> some View {
        content.scrollPosition(id: $top, anchor: .top)
            .onChange(of: top) { _, value in
                guard let value else { return }
                progress.anchor = value
                progress.page = pages.lastIndex { $0 <= value } ?? 0
            }
    }
}

private struct ReaderBar: View {
    let progress: ReaderProgress
    var body: some View { ProgressView(value: progress.fraction) }
}

private struct ReaderEstimate: View {
    let progress: ReaderProgress
    let minutes: Int
    let article: Bool

    var body: some View {
        let fraction = progress.fraction
        let percent = fraction.formatted(.percent.precision(.fractionLength(0)))
        let remaining = max(1, Int(ceil(Double(minutes) * (1 - fraction))))
        Text(fraction >= 0.999 ? (article ? "End of article" : "End of document") : "\(percent) · \(remaining) min left")
            .font(.subheadline.weight(.medium)).monospacedDigit()
    }
}
