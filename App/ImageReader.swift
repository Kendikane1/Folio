import SwiftUI
import UniformTypeIdentifiers

struct PageShare: View {
    let file: URL
    let title: String
    var body: some View {
        ShareLink(item: PagePDF(file: file), preview: SharePreview(title)) {
            Label("Share pages as PDF", systemImage: "square.and.arrow.up")
        }
    }
}

struct PagePDF: Transferable {
    let file: URL
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .pdf) { item in
            try item.render()
        }
    }

    func render() throws -> Data {
        let book = try ImageDocument.load(file)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: nil, nil) else { throw PageIssue.unreadable }
        for page in book.pages {
            try autoreleasepool {
                guard let image = page.bitmap(nil, pixels: 3000) else { throw PageIssue.unreadable }
                var rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
                let box = Data(bytes: &rect, count: MemoryLayout<CGRect>.size)
                context.beginPDFPage([kCGPDFContextMediaBox: box] as CFDictionary)
                context.draw(image, in: rect)
                context.endPDFPage()
            }
        }
        context.closePDF()
        return data as Data
    }
}

/// Keep the reading position when checking a diagram. If the reader turns
/// pages, return to the corresponding page heading in the transcript.
struct OriginalPages: View {
    let pages: [Figure]
    let start: Int
    let move: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var index: Int
    @State private var target: Int?
    @State private var zoomed: Int?

    init(pages: [Figure], start: Int, move: @escaping (Int) -> Void) {
        self.pages = pages
        self.start = start
        self.move = move
        _index = State(initialValue: start)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { dismiss() } label: { Label("Reading", systemImage: "chevron.left") }
                Spacer()
                Text("Original").font(.headline)
            }.padding()
            GeometryReader { frame in
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVStack(spacing: 0) {
                            ForEach(pages.indices, id: \.self) { i in
                                OriginalImage(page: pages[i], active: index == i) { enlarged in
                                    guard index == i else { return }
                                    zoomed = enlarged ? i : nil
                                }
                                .frame(width: frame.size.width, height: frame.size.height)
                                .onGeometryChange(for: Bool.self) { cell in
                                    let rect = cell.frame(in: .scrollView)
                                    return rect.minY <= frame.size.height / 2 && rect.maxY > frame.size.height / 2
                                } action: { centered in
                                    if centered { index = i }
                                }
                                .id(i)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .scrollTargetBehavior(.paging)
                    .scrollDisabled(zoomed != nil)
                    .onAppear { proxy.scrollTo(start, anchor: .top) }
                    .onChange(of: target) { _, page in
                        guard let page else { return }
                        withAnimation(.snappy) { proxy.scrollTo(page, anchor: .top) }
                        target = nil
                    }
                    .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { swipe in
                        let dx = swipe.translation.width
                        guard zoomed == nil, abs(dx) > 55, abs(dx) > 1.6 * abs(swipe.translation.height) else { return }
                        turn(dx < 0 ? 1 : -1)
                    })
                }
            }
            HStack {
                Button { turn(-1) } label: { Image(systemName: "chevron.left").frame(width: 54, height: 48) }
                    .disabled(index == 0).accessibilityLabel("Previous page")
                Spacer()
                Text("Page \(index + 1) of \(pages.count)").monospacedDigit()
                Spacer()
                Button { turn(1) } label: { Image(systemName: "chevron.right").frame(width: 54, height: 48) }
                    .disabled(index + 1 == pages.count).accessibilityLabel("Next page")
            }.padding(.horizontal)
        }
        .background(Color.black.ignoresSafeArea()).foregroundStyle(.white).tint(.white).preferredColorScheme(.dark)
        .onChange(of: index) { _, _ in zoomed = nil }
        .onDisappear { if index != start { move(pages[index].anchor) } }
    }

    private func turn(_ offset: Int) {
        guard pages.indices.contains(index + offset) else { return }
        zoomed = nil
        target = index + offset
    }
}

private struct OriginalImage: View {
    let page: Figure
    let active: Bool
    let zoomChanged: (Bool) -> Void
    @State private var bitmap: CGImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let bitmap {
                #if os(iOS)
                ZoomCanvas(image: bitmap, zoomChanged: zoomChanged, close: {})
                    .id(active).accessibilityLabel(page.caption)
                #else
                Image(decorative: bitmap, scale: 1).resizable().scaledToFit()
                #endif
            } else if failed {
                Text("This page could not be displayed.")
            } else { ProgressView() }
        }
        .task(id: page.id) {
            let value = await ThumbnailDecoder.shared.decode(page, pdf: nil, pixels: 3000)
            guard !Task.isCancelled else { return }
            bitmap = value
            failed = value == nil
        }
        .onDisappear { bitmap = nil }
    }
}
