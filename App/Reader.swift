import SwiftUI
import PDFKit
#if os(iOS)
import UIKit
#endif

struct Reader: View {
    let paper: Paper
    @EnvironmentObject var library: Library
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme
    @StateObject var session: ReadingSession
    @Environment(\.openURL) private var openURL
    @State private var savedOverview = false
    @State private var showingOverview = false
    @State private var downloading = false
    @State private var overviewError: String?
    @State private var showMarks = false
    @State private var gallery = false
    @State private var selected: Figure?
    @State private var destination: CGRect?
    @AppStorage("showFigures") private var figures = true
    @State private var fonts = false
    @State private var jump = false
    @State private var archiving = false
    @State private var finish = false
    @State private var target = 1.0
    @AppStorage("readingSize") private var size = 19.0
    @AppStorage("readingFocus") private var focus = true
    @AppStorage("readingTheme") private var theme = 0
    private let pulse = Timer.publish(every: 0.6, on: .main, in: .common).autoconnect()

    init(paper: Paper, url: URL) {
        self.paper = paper
        _session = StateObject(wrappedValue: ReadingSession(paper: paper, url: url))
    }
    private var page: Int { session.position.index + 1 }
    private var dark: Bool { scheme == .dark }
    private var background: Color {
        if !showingOverview && !session.textMode { return Color.surface(dark) }
        switch theme {
        case 1: return Color(red: 0.96, green: 0.90, blue: 0.78)
        case 2: return .black
        default: return Color.surface(dark)
        }
    }
    private var ink: Color { .ink((showingOverview || session.textMode) && theme != 0 ? theme == 2 : dark) }
    var body: some View {
        VStack(spacing: 0) {
            header
            if savedOverview { modePicker }
            if downloading { ProgressView("Downloading overview…").padding(8) }
            Divider()
            Group {
                if showingOverview, let id = paper.arxiv, let link = AlphaXivLink.overviewURL(id) {
                    SavedOverview(title: paper.title, file: library.overview(paper.id), link: link, size: size)
                } else if session.document == nil {
                    ContentUnavailableView("PDF unavailable", systemImage: "doc.badge.ellipsis", description: Text("Try importing the original file again."))
                } else if session.textMode {
                    FlowPage(session: session, size: size, focus: focus, pdf: library.pdf(paper.id), selected: $selected, destination: $destination).id(page).id(focus)
                } else {
                    PDFSurface(session: session).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }.readerBackGesture(enabled: selected == nil && !library.busy, leave: leave)
            Divider()
            if !showingOverview { controls }
        }.background(background.ignoresSafeArea()).foregroundStyle(ink)
        .tint(ink).buttonStyle(.plain)
        .task(id: library.overviewRevision) {
            savedOverview = paper.arxiv != nil && library.hasOverview(paper.id)
            if !savedOverview { showingOverview = false }
        }
        .task(id: downloading) {
            guard downloading, let id = paper.arxiv else { return }
            defer { downloading = false }
            do {
                let data = try await Intake.fetchOverview(arxiv: id)
                try Task.checkCancellation()
                try library.saveOverview(data, for: paper.id)
                save()
                showingOverview = true
            } catch {
                if !Task.isCancelled { overviewError = error.localizedDescription }
            }
        }
        .alert("Overview", isPresented: Binding(get: { overviewError != nil }, set: { if !$0 { overviewError = nil } })) {
            Button("OK") {}
        } message: { Text(overviewError ?? "") }
        .onReceive(pulse) { _ in if phase == .active { save() } }
        .onChange(of: phase) { _, value in if value != .active { save() } }
        .onDisappear { save() }
        .onChange(of: library.resumeRequest) { _, _ in
            showingOverview = false
            gallery = false
            selected = nil
            showMarks = false
            fonts = false
            jump = false
            finish = false
        }
        .viewer($selected, pdf: library.pdf(paper.id)) { item in
            session.go(item.anchor)
            if session.textMode { session.toggleMode() }
        }
        .sheet(isPresented: $gallery) {
            FigureList(pdf: library.pdf(paper.id)) { item in
                session.go(item.anchor)
                if session.textMode { figures = true; destination = item.region }
            }
        }
        .sheet(isPresented: $showMarks) { markList.presentationDragIndicator(.visible) }
        .sheet(isPresented: $fonts) { ScrollView { fontOptions }.presentationDetents([.height(480), .large]).presentationDragIndicator(.visible) }
        .sheet(isPresented: $jump) { jumpOptions.presentationDetents([.height(230)]).presentationDragIndicator(.visible) }
        .archivePrompt($archiving) {
            save()
            library.archive(paper.id)
        }
        .confirmationDialog("Move this paper to Finished?", isPresented: $finish, titleVisibility: .visible) {
            Button("Mark as finished") {
                save()
                library.update(paper.id) { $0.status = .finished }
                library.reader = nil
            }
        }
    }
    private func leave() {
        guard library.reader?.id == paper.id else { return }
        library.reader = nil
        save()
    }
    private func save() {
        if !showingOverview { session.sample() }
        library.commit { state in
            state.save(paper.id, session.position, text: session.textMode)
            if let i = state.papers.firstIndex(where: { $0.id == paper.id }) { state.papers[i].marks = session.marks }
        }
    }
    private enum Mode { case pdf, text, overview }
    private var modePicker: some View {
        HStack {
            Picker("Reading mode", selection: Binding<Mode>(
                get: { showingOverview ? .overview : (session.textMode ? .text : .pdf) },
                set: { mode in
                    if mode == .overview { save() }
                    else if session.textMode != (mode == .text) { session.toggleMode() }
                    showingOverview = mode == .overview
                }
            )) {
                Text("PDF").tag(Mode.pdf)
                Text("Text").tag(Mode.text)
                Text("Overview").tag(Mode.overview)
            }.pickerStyle(.segmented)
            if showingOverview {
                Button { fonts = true } label: { symbol("textformat.size") }.accessibilityLabel("Reading style")
            }
        }.padding(.horizontal, 16).padding(.bottom, 8)
    }

    @ViewBuilder private var companionOptions: some View {
        if let id = paper.arxiv, let link = AlphaXivLink.absURL(id) {
            Section {
                Link(destination: link) { Label("Open on alphaXiv", systemImage: "arrow.up.right") }
                if savedOverview {
                    Button { library.removeOverview(paper.id) } label: { Label("Remove Overview", systemImage: "minus.circle") }
                } else {
                    Button { downloading = true } label: { Label("Download Overview", systemImage: "arrow.down.circle") }
                        .disabled(downloading)
                }
                ShareLink(item: ReadingNotes.markdown(paper, page: page, link: link, marks: session.marks)) {
                    Label("Export reading notes", systemImage: "note.text")
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Button(action: leave) { symbol("chevron.left") }.accessibilityLabel("Library")
            Text(paper.title).font(.system(.headline, design: .serif)).lineLimit(1).frame(maxWidth: .infinity)
            Menu {
                companionOptions
                Button { showingOverview = false; session.toggleMode() } label: {
                    Label(session.textMode ? "Show original PDF" : "Read as text", systemImage: session.textMode ? "doc" : "text.alignleft")
                }
                Button { save(); library.refreshReader(paper.id) } label: {
                    Label("Refresh formatting", systemImage: "arrow.clockwise")
                }
                Button { showingOverview = false; gallery = true } label: { Label("Figures", systemImage: "photo.on.rectangle") }
                Button { showMarks = true } label: { Label("Highlights (\(session.marks.count))", systemImage: "highlighter") }
                Button { archiving = true } label: { Label("Archive for 14 days", systemImage: "archivebox") }
                Button { finish = true } label: { Label("Mark as finished", systemImage: "checkmark.circle") }
                ShareLink(item: library.pdf(paper.id)) { Label("Share original PDF", systemImage: "square.and.arrow.up") }
            } label: { symbol("ellipsis.circle") }.accessibilityLabel("Reading options")
        }.padding(.horizontal, 10).padding(.vertical, 4)
    }
    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 19, weight: .medium)).frame(width: 44, height: 44).contentShape(Rectangle())
    }
    private var controls: some View {
        VStack(spacing: 3) {
            ProgressView(value: Double(page), total: Double(max(1, paper.count))).tint(ink)
            HStack(spacing: 0) {
                Button { session.toggleMode() } label: { symbol(session.textMode ? "doc" : "text.alignleft") }
                    .accessibilityLabel(session.textMode ? "Show PDF" : "Read as text")
                Button { session.go(page - 2) } label: { symbol("chevron.left") }.disabled(page < 2).accessibilityLabel("Previous page")
                Button { target = Double(page); jump = true } label: {
                    Text("\(page) / \(paper.count)").font(.subheadline.weight(.medium)).monospacedDigit().lineLimit(1)
                        .minimumScaleFactor(0.7).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                }.accessibilityLabel("Jump to page, currently \(page) of \(paper.count)")
                Button { if page < paper.count { session.go(page) } else { finish = true } } label: {
                    symbol(page == paper.count ? "checkmark.circle" : "chevron.right")
                }.accessibilityLabel(page == paper.count ? "Mark as finished" : "Next page")
                Button {
                    if session.textMode { fonts = true }
                    else if session.view.currentSelection != nil { session.highlight(); save() }
                    else { showMarks = true }
                } label: {
                    symbol(session.textMode ? "textformat.size" : "highlighter")
                        .background(session.selected ? Color.saffron : .clear, in: Circle())
                        .foregroundStyle(session.selected ? Color.spruce : ink)
                }.accessibilityLabel(session.textMode ? "Appearance" : (session.selected ? "Highlight selection" : "Highlights"))
            }.padding(.horizontal, 14)
        }
    }
    private var fontOptions: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Reading style").font(.system(.title2, design: .serif))
            HStack { Text("A").font(.caption); Slider(value: $size, in: 15...30, step: 1); Text("A").font(.title) }
            Picker("Background", selection: $theme) {
                Text("System").tag(0)
                Text("Sepia").tag(1)
                Text("Night").tag(2)
            }.pickerStyle(.segmented)
            Toggle("Focus", isOn: $focus)
            FigureOptions()
            Text("Focus hides likely footnotes, running headers and author details. Turn it off to restore the full text. Tap figures to zoom. Check the PDF for missing details.").font(.footnote).foregroundStyle(.secondary)
        }.padding(24)
    }
    private var jumpOptions: some View {
        VStack(spacing: 20) {
            Text("Page \(Int(target)) of \(paper.count)").font(.title3).monospacedDigit()
            if paper.count > 1 { Slider(value: $target, in: 1...Double(paper.count), step: 1) }
            Button("Go to page") { session.go(Int(target) - 1); jump = false }.buttonStyle(.borderedProminent)
        }.padding(24)
    }
    private var markList: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("Highlights").font(.system(.title, design: .serif))
                Spacer()
                Button("Done") { showMarks = false }
            }
            if session.marks.isEmpty {
                ContentUnavailableView("No highlights yet", systemImage: "highlighter", description: Text("Select a passage in the original PDF, then tap the highlighter in the bottom bar."))
            } else {
                ScrollView {
                    ForEach(session.marks) { mark in
                        HStack {
                            Button {
                                if session.textMode { session.toggleMode() }
                                showingOverview = false
                                session.go(mark.index)
                                showMarks = false
                            } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    Kicker("Page \(mark.index + 1)")
                                    Text(mark.text).font(.system(.body, design: .serif)).multilineTextAlignment(.leading)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                            Button(role: .destructive) { session.erase(mark); save() } label: { symbol("trash") }.accessibilityLabel("Remove highlight")
                        }.padding(.vertical, 12)
                        #if os(iOS)
                        if let id = paper.arxiv, let url = AlphaXivLink.absURL(id) {
                            Button("Copy quote & ask on alphaXiv") {
                                UIPasteboard.general.string = ReadingNotes.quote(paper, mark: mark)
                                openURL(url)
                            }.font(.subheadline).padding(.bottom, 12)
                        }
                        #endif
                        Divider()
                    }
                }
            }
        }.padding(24)
    }
}

struct FlowPage: View {
    @ObservedObject var session: ReadingSession
    var size: Double
    let focus: Bool
    let pdf: URL
    @Binding var selected: Figure?
    @Binding var destination: CGRect?
    @AppStorage("showFigures") private var figures = true
    @AppStorage("showCaptions") private var captions = true
    @State private var paragraphs: [Passage] = []
    @State private var restored = false
    @State private var initialPage = -1
    var body: some View {
        Group {
            if !paragraphs.contains(where: { part in
                if case .illustration(let item) = part { return figures || item.equation || captions }
                return true
            }) {
                ContentUnavailableView {
                    Label("No extractable text", systemImage: "doc.viewfinder")
                } description: { Text("This page may be a scan or contain only hidden figures.") }
                actions: { Button("Show original PDF") { session.toggleMode() } }
            } else {
                GeometryReader { viewport in
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 18) {
                                ForEach(paragraphs.indices, id: \.self) { index in
                                    switch paragraphs[index] {
                                    case .prose(let text):
                                        let heading = Flow.isHeading(text)
                                        MathText(AttributedString(text), size: heading ? size * 1.22 : size)
                                            .font(.system(size: heading ? size * 1.22 : size, weight: heading ? .semibold : .regular, design: .serif))
                                            .lineSpacing(size * 0.32).textSelection(.enabled)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.top, heading && index > 0 ? 12 : 0)
                                    case .illustration(let figure):
                                        if figures || captions || figure.equation {
                                            VStack(alignment: .leading, spacing: 12) {
                                                if figures || figure.equation {
                                                    InlineFigure(figure: figure, pdf: pdf, selection: $selected)
                                                }
                                                if captions && !figure.caption.isEmpty {
                                                    MathText(AttributedString(figure.caption), size: size * 0.82).font(.system(size: size * 0.82, design: .serif))
                                                        .lineSpacing(4).foregroundStyle(.secondary).textSelection(.enabled)
                                                        .fixedSize(horizontal: false, vertical: true)
                                                }
                                            }.id(figure.id)
                                        }
                                    }
                                }
                            }.padding(24)
                            .onGeometryChange(for: Double.self) { content in
                                let distance = max(1, content.size.height - viewport.size.height)
                                let offset = -content.frame(in: .scrollView).minY
                                return min(1, max(0, offset / distance))
                            } action: { fraction in
                                guard restored, initialPage == session.position.index, fraction.isFinite else { return }
                                session.position.textFraction = fraction
                            }.id("PageBody")
                        }.task(id: destination) {
                            if let target = destination {
                                await Task.yield()
                                guard initialPage == session.position.index, !Task.isCancelled else { return }
                                for case let .illustration(item) in paragraphs where item.region == target {
                                    proxy.scrollTo(item.id, anchor: .top)
                                }
                                destination = nil
                                restored = true
                                return
                            }
                            guard !restored else { return }
                            let fraction = session.position.textFraction ?? 0
                            if fraction > 0 {
                                await Task.yield()
                                proxy.scrollTo("PageBody", anchor: UnitPoint(x: 0.5, y: fraction))
                            }
                            restored = true
                        }
                    }
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            guard initialPage < 0 else { return }
            let index = session.position.index
            initialPage = index
            if let page = session.document?.page(at: index), session.document?.allowsCopying == true {
                paragraphs = PageArt.passages(page, index: index, focus: focus)
            }
        }
    }
}

extension View {
    func readerBackGesture(enabled: Bool, leave: @escaping () -> Void) -> some View {
        #if os(iOS)
        modifier(ReaderBackGesture(enabled: enabled, leave: leave))
        #else
        self
        #endif
    }
}

#if os(iOS)
private struct ReaderBackGesture: ViewModifier {
    let enabled: Bool
    let leave: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var offset: CGFloat = 0

    func body(content: Content) -> some View {
        content.offset(x: reduceMotion ? 0 : min(90, offset * 0.52))
            .background {
                EdgeBackHost(enabled: enabled, offset: $offset, leave: leave)
                    .frame(width: 0, height: 0)
            }
    }
}

// Listen on the hosting view so the invisible anchor never covers reader controls.
private struct EdgeBackHost: UIViewRepresentable {
    let enabled: Bool
    @Binding var offset: CGFloat
    let leave: () -> Void

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: AnchorView, context: Context) {
        view.host = self
        view.pan.isEnabled = enabled
        view.edgeBand.isEnabled = enabled
        view.attachIfNeeded()
    }

    static func dismantleUIView(_ view: AnchorView, coordinator: ()) {
        view.detach()
        view.host = nil
    }

    final class AnchorView: UIView, UIGestureRecognizerDelegate {
        var host: EdgeBackHost?
        private weak var hostController: UIViewController?
        lazy var pan: UIScreenEdgePanGestureRecognizer = {
            let gesture = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handle(_:)))
            gesture.edges = .left
            gesture.delegate = self
            return gesture
        }()

        // UIKit's bezel zone can be narrower than the reader's 24-point edge.
        // The fallback handles touches in that band only if the system edge pan fails.
        lazy var edgeBand: UIPanGestureRecognizer = {
            let gesture = UIPanGestureRecognizer(target: self, action: #selector(handle(_:)))
            gesture.maximumNumberOfTouches = 1
            gesture.delegate = self
            gesture.require(toFail: pan)
            return gesture
        }()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { detach() } else { attachIfNeeded() }
        }

        func attachIfNeeded() {
            guard window != nil, host != nil else { return }
            var responder = next
            while let current = responder {
                if let controller = current as? UIViewController {
                    guard pan.view !== controller.view else { return }
                    detach()
                    hostController = controller
                    controller.view.addGestureRecognizer(pan)
                    controller.view.addGestureRecognizer(edgeBand)
                    return
                }
                responder = current.next
            }
        }

        func detach() {
            edgeBand.view?.removeGestureRecognizer(edgeBand)
            pan.view?.removeGestureRecognizer(pan)
            hostController = nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            gestureRecognizer !== edgeBand || touch.location(in: window).x <= 24
        }

        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            // A finger held briefly at the edge can have zero initial velocity.
            host?.enabled == true && hostController?.presentedViewController == nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            gestureRecognizer === pan && otherGestureRecognizer is UIPanGestureRecognizer
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            gestureRecognizer === edgeBand && otherGestureRecognizer is UIPanGestureRecognizer
        }

        @objc private func handle(_ pan: UIPanGestureRecognizer) {
            guard let host else { return }
            let translation = pan.translation(in: pan.view)
            let tx = translation.x
            let horizontal = tx > 1.4 * abs(translation.y)
            switch pan.state {
            case .changed:
                host.offset = horizontal ? tx : 0
            case .ended:
                host.offset = 0
                guard host.enabled, horizontal, hostController?.presentedViewController == nil else { return }
                let vx = pan.velocity(in: pan.view).x
                if tx >= 72 || (tx >= 36 && vx >= 260) { host.leave() }
            case .cancelled, .failed:
                host.offset = 0
            default:
                break
            }
        }
    }
}
#endif

enum ReadingNotes {
    private static func block(_ text: String) -> String {
        "> " + text.replacingOccurrences(of: "\n", with: "\n> ")
    }

    static func quote(_ paper: Paper, mark: Mark) -> String {
        "\(paper.title) · Page \(mark.index + 1)\n\n" + block(mark.text)
    }

    static func markdown(_ paper: Paper, page: Int, link: URL, marks: [Mark]) -> String {
        var lines = ["# \(paper.title)", "[arXiv \(paper.arxiv ?? "")](\(link.absoluteString))", "Page \(page) of \(paper.count)"]
        for (index, group) in Dictionary(grouping: marks, by: \.index).sorted(by: { $0.key < $1.key }) {
            lines.append("## Page \(index + 1)")
            lines += group.map { block($0.text) }
        }
        return lines.joined(separator: "\n\n")
    }
}

private struct SavedOverview: View {
    let title: String
    let file: URL
    let link: URL
    let size: Double
    @State private var document: DocumentText?
    @State private var failed = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                Text(title).font(.system(size: size * 1.35, weight: .semibold, design: .serif))
                Text("alphaXiv Overview · Saved offline").font(.subheadline).foregroundStyle(.secondary)
                Link("Open on alphaXiv", destination: link).underline()
                Divider()
                if let document {
                    ForEach(document.blocks.indices, id: \.self) { i in
                        DocumentPassage(style: document.styles[i], kind: document.blocks[i].kind, size: size)
                    }
                } else if failed {
                    Text("Unable to read this copy. Remove the overview and download it again.")
                } else { ProgressView() }
            }.padding(24)
        }
        .task(id: file) {
            do {
                document = try await Task.detached(priority: .userInitiated) { [file] in
                    try DocumentText.read(Data(contentsOf: file), format: .markdown)
                }.value
            } catch { failed = true }
        }
    }
}
