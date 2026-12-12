import SwiftUI
import PDFKit

struct Reader: View {
    let paper: Paper
    @EnvironmentObject var library: Library
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme
    @StateObject var session: ReadingSession
    @State private var showMarks = false
    @State private var fonts = false
    @State private var jump = false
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
        if !session.textMode { return Color.surface(dark) }
        switch theme {
        case 1: return Color(red: 0.96, green: 0.90, blue: 0.78)
        case 2: return .black
        default: return Color.surface(dark)
        }
    }
    private var ink: Color { .ink(session.textMode && theme != 0 ? theme == 2 : dark) }
    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if session.document == nil {
                ContentUnavailableView("PDF unavailable", systemImage: "doc.badge.ellipsis", description: Text("Try importing the original file again."))
            } else if session.textMode {
                FlowPage(session: session, size: size, focus: focus).id(page).id(focus)
            } else {
                PDFSurface(session: session).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            controls
        }.background(background.ignoresSafeArea()).foregroundStyle(ink)
        .tint(ink).buttonStyle(.plain)
        .onReceive(pulse) { _ in if phase == .active { save() } }
        .onChange(of: phase) { _, value in if value != .active { save() } }
        .onDisappear { save() }
        .onChange(of: library.resumeRequest) { _, _ in
            showMarks = false
            fonts = false
            jump = false
            finish = false
        }
        .sheet(isPresented: $showMarks) { markList.presentationDragIndicator(.visible) }
        .sheet(isPresented: $fonts) { ScrollView { fontOptions }.presentationDetents([.height(355), .large]).presentationDragIndicator(.visible) }
        .sheet(isPresented: $jump) { jumpOptions.presentationDetents([.height(230)]).presentationDragIndicator(.visible) }
        .confirmationDialog("Move this paper to Finished?", isPresented: $finish, titleVisibility: .visible) {
            Button("Mark as finished") {
                save()
                library.update(paper.id) { $0.status = .finished }
                library.reader = nil
            }
        }
    }
    private func save() {
        session.sample()
        library.commit { state in
            state.save(paper.id, session.position, text: session.textMode)
            if let i = state.papers.firstIndex(where: { $0.id == paper.id }) { state.papers[i].marks = session.marks }
        }
    }
    private var header: some View {
        HStack(spacing: 4) {
            Button { save(); library.reader = nil } label: { symbol("chevron.left") }.accessibilityLabel("Library")
            Text(paper.title).font(.system(.headline, design: .serif)).lineLimit(1).frame(maxWidth: .infinity)
            Menu {
                Button { session.toggleMode() } label: {
                    Label(session.textMode ? "Show original PDF" : "Read as text", systemImage: session.textMode ? "doc" : "text.alignleft")
                }
                Button { showMarks = true } label: { Label("Highlights (\(session.marks.count))", systemImage: "highlighter") }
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
            Text("Focus hides likely footnotes, running headers and author details. Turn it off to restore the full text. Check equations and figures in the PDF.").font(.footnote).foregroundStyle(.secondary)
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
    @State private var paragraphs: [String] = []
    @State private var restored = false
    @State private var initialPage = -1
    var body: some View {
        Group {
            if paragraphs.isEmpty {
                ContentUnavailableView {
                    Label("No extractable text", systemImage: "doc.viewfinder")
                } description: { Text("This page may be a scan or an illustration.") }
                actions: { Button("Show original PDF") { session.toggleMode() } }
            } else {
                GeometryReader { viewport in
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 18) {
                                ForEach(paragraphs.indices, id: \.self) { index in
                                    let heading = Flow.isHeading(paragraphs[index])
                                    Text(paragraphs[index])
                                        .font(.system(size: heading ? size * 1.22 : size, weight: heading ? .semibold : .regular, design: .serif))
                                        .lineSpacing(size * 0.32).textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.top, heading && index > 0 ? 12 : 0)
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
                        }.task {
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
            let index = session.position.index
            initialPage = index
            if let page = session.document?.page(at: index), session.document?.allowsCopying == true {
                paragraphs = focus ? Flow.focusedBlocks(page, index: index) : Flow.blocks(page.string ?? "", pageNumber: index + 1)
            }
        }
    }
}
