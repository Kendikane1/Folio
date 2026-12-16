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
    @State private var bitmap: CGImage?
    @State private var failed = false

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
            Group {
                if let bitmap {
                    #if os(iOS)
                    ZoomCanvas(image: bitmap) { dismiss() }.id(index).accessibilityLabel(pages[index].caption)
                    #else
                    Image(decorative: bitmap, scale: 1).resizable().scaledToFit()
                    #endif
                } else if failed {
                    Text("This page could not be displayed.")
                } else { ProgressView() }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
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
        .task(id: index) {
            let page = pages[index]
            let value = await Task.detached(priority: .userInitiated) { page.bitmap(nil, pixels: 3000) }.value
            guard !Task.isCancelled else { return }
            bitmap = value
            failed = value == nil
        }
        .onDisappear { if index != start { move(pages[index].anchor) } }
    }

    private func turn(_ offset: Int) {
        guard pages.indices.contains(index + offset) else { return }
        bitmap = nil
        failed = false
        index += offset
    }
}
