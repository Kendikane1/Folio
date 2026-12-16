import SwiftUI
import PDFKit

struct Figure: Codable, Identifiable {
    var id = UUID()
    let anchor: Int
    let caption: String
    var alt = ""
    var image: Data?
    var link: URL?
    var region: CGRect?
    var equation = false
}

extension Figure {
    var title: String {
        if !caption.isEmpty { return caption }
        if !alt.isEmpty { return alt }
        return equation ? "Equation" : "Illustration"
    }

    var ratio: CGFloat {
        if let region { return region.width / region.height }
        guard let image, let source = CGImageSourceCreateWithData(image as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int, h > 0 else { return 1.5 }
        return CGFloat(w) / CGFloat(h)
    }

    func bitmap(_ pdf: URL?, pixels: Int) -> CGImage? {
        if let region, let pdf, let document = CGPDFDocument(pdf as CFURL),
           document.allowsCopying, let page = document.page(at: anchor + 1) {
            return PageArt.render(page, region: region, pixels: pixels)
        }
        guard let image, let source = CGImageSourceCreateWithData(image as CFData, nil) else { return nil }
        return ArticleArt.thumbnail(source, limit: pixels)
    }
}

struct FigureOptions: View {
    @AppStorage("showFigures") var figures = true
    @AppStorage("showCaptions") var captions = true
    var body: some View {
        Toggle("Show figures", isOn: $figures)
        Toggle("Show captions", isOn: $captions)
    }
}

actor ThumbnailDecoder {
    static let shared = ThumbnailDecoder()
    func decode(_ figure: Figure, pdf: URL?, pixels: Int) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        return figure.bitmap(pdf, pixels: pixels)
    }
}

private struct Artwork: View {
    let figure: Figure
    let pdf: URL?
    var pixels = 1080
    @State private var bitmap: CGImage?
    @State private var failed = false
    @State private var nearby = false

    var body: some View {
        Color.white.aspectRatio(figure.ratio, contentMode: .fit)
            .overlay {
                if let bitmap {
                    Image(decorative: bitmap, scale: 1).resizable().scaledToFit()
                } else if failed {
                    Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.gray)
                } else if nearby { ProgressView().tint(.gray).controlSize(.small) }
            }
            .onGeometryChange(for: Bool.self) { proxy in
                let rect = proxy.frame(in: .scrollView)
                return rect.maxY > -900 && rect.minY < 2100
            } action: { nearby = $0 }
            .task(id: nearby ? figure.id : nil) {
                guard nearby else { bitmap = nil; return }
                let value = await ThumbnailDecoder.shared.decode(figure, pdf: pdf, pixels: pixels)
                guard !Task.isCancelled else { return }
                bitmap = value
                failed = value == nil
            }
    }
}

struct InlineFigure: View {
    let figure: Figure
    var pdf: URL?
    @Binding var selection: Figure?

    var body: some View {
        if figure.region != nil || figure.image != nil {
            Button { selection = figure } label: {
                Artwork(figure: figure, pdf: pdf)
                    .padding(8).frame(maxWidth: .infinity)
                    .background(.white, in: .rect(cornerRadius: 9))
                    .overlay(alignment: .bottomTrailing) {
                        if !figure.equation {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.caption2.bold()).padding(5).background(.thinMaterial, in: Circle())
                                .offset(x: 5, y: 5)
                        }
                    }
            }.buttonStyle(.plain).accessibilityLabel(figure.title).accessibilityHint("Expand and zoom")
        } else if let link = figure.link {
            Link(destination: link) {
                VStack(alignment: .leading, spacing: 8) {
                    Label("View figure on site", systemImage: "arrow.up.right.square").font(.subheadline.bold())
                    if !figure.alt.isEmpty {
                        Text(figure.alt).font(.footnote).lineSpacing(3).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14).background(.secondary.opacity(0.08), in: .rect(cornerRadius: 10))
            }
        }
    }
}

struct FigureList: View {
    var pdf: URL?
    var items: [Figure] = []
    let jump: (Figure) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var scanned: [Figure]?
    var body: some View {
        NavigationStack {
            Group {
                if let figures = pdf == nil ? items : scanned {
                    if figures.isEmpty {
                        ContentUnavailableView("No figures found", systemImage: "photo.on.rectangle",
                            description: Text("Check the original for diagrams without a recognizable caption or image."))
                    } else {
                        List(figures) { item in
                            Button {
                                dismiss()
                                jump(item)
                            } label: {
                                HStack(spacing: 16) {
                                    if item.region != nil || item.image != nil {
                                        Artwork(figure: item, pdf: pdf, pixels: 280)
                                            .frame(width: 88, height: 82).clipped()
                                    } else { Image(systemName: "safari").frame(width: 88, height: 82) }
                                    VStack(alignment: .leading, spacing: 6) {
                                        if pdf != nil { Kicker("Page \(item.anchor + 1)") }
                                        Text(item.title).font(.system(.subheadline, design: .serif))
                                            .lineLimit(4).multilineTextAlignment(.leading)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }.listStyle(.plain)
                    }
                } else { ProgressView("Finding figures…") }
            }.navigationTitle("Figures")
                .toolbar { Button("Done") { dismiss() } }
        }.task {
            guard let pdf else { return }
            let task = Task.detached(priority: .userInitiated) { () -> [Figure] in
                guard let document = PDFDocument(url: pdf), document.allowsCopying else { return [] }
                var result: [Figure] = []
                for index in 0..<document.pageCount {
                    if Task.isCancelled { break }
                    autoreleasepool {
                        guard let page = document.page(at: index),
                              page.string?.localizedCaseInsensitiveContains("fig") == true else { return }
                        result += PageArt.locate(page, index: index, rows: PageArt.lines(page))
                            .map(\.figure).filter { !$0.equation }
                    }
                }
                return result
            }
            scanned = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        }
    }
}

extension View {
    func viewer(_ figure: Binding<Figure?>, pdf: URL? = nil, original: @escaping (Figure) -> Void = { _ in }) -> some View {
        #if os(iOS)
        fullScreenCover(item: figure) { FigureViewer(figure: $0, pdf: pdf, original: original) }
        #else
        sheet(item: figure) { FigureViewer(figure: $0, pdf: pdf, original: original).frame(width: 600, height: 650) }
        #endif
    }
}

private struct FigureViewer: View {
    let figure: Figure
    let pdf: URL?
    let original: (Figure) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("showCaptions") private var captions = true
    @State private var bitmap: CGImage?
    @State private var failed = false
    @State private var expanded = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }.accessibilityLabel("Close")
                Spacer()
                if let link = figure.link {
                    Link("Open original ↗", destination: link)
                } else if pdf != nil {
                    Button("View PDF · p. \(figure.anchor + 1)") { dismiss(); original(figure) }
                }
            }.font(.subheadline.weight(.medium)).padding(.horizontal, 14)
            Group {
                if let bitmap {
                    #if os(iOS)
                    ZoomCanvas(image: bitmap) { dismiss() }.accessibilityLabel(figure.title)
                    #else
                    Image(decorative: bitmap, scale: 1).resizable().scaledToFit()
                    #endif
                } else if failed { Text("Open the original to see this figure.") }
                else { ProgressView() }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if captions && !figure.caption.isEmpty {
                Button {
                    expanded.toggle()
                } label: {
                    HStack {
                        Text(figure.caption).multilineTextAlignment(.leading).lineLimit(expanded ? 8 : 2)
                        Image(systemName: expanded ? "chevron.down" : "chevron.up")
                    }.font(.callout).padding(16)
                }
            }
        }.buttonStyle(.plain).foregroundStyle(.white).tint(.white)
            .background(Color.black.ignoresSafeArea()).preferredColorScheme(.dark)
            .task {
                bitmap = await Task.detached(priority: .userInitiated) { [figure, pdf] in
                    figure.bitmap(pdf, pixels: 3000)
                }.value
                failed = bitmap == nil
            }
    }
}

#if os(iOS)
struct ZoomCanvas: UIViewRepresentable {
    let image: CGImage
    var zoomChanged: ((Bool) -> Void)?
    let close: () -> Void
    func makeUIView(context: Context) -> Canvas { Canvas(image: image, zoomChanged: zoomChanged, close: close) }
    func updateUIView(_ view: Canvas, context: Context) {}

    final class Canvas: UIScrollView, UIScrollViewDelegate {
        let picture: UIImageView
        let close: () -> Void
        var previous = CGSize.zero

        private let zoomChanged: ((Bool) -> Void)?
        private var zoomed = false

        init(image: CGImage, zoomChanged: ((Bool) -> Void)?, close: @escaping () -> Void) {
            self.zoomChanged = zoomChanged
            picture = UIImageView(image: UIImage(cgImage: image))
            self.close = close
            super.init(frame: .zero)
            delegate = self
            contentInsetAdjustmentBehavior = .never
            showsVerticalScrollIndicator = false
            showsHorizontalScrollIndicator = false
            addSubview(picture)
            contentSize = picture.bounds.size
            let tap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
            tap.numberOfTapsRequired = 2
            addGestureRecognizer(tap)
            if zoomChanged == nil {
                let swipe = UISwipeGestureRecognizer(target: self, action: #selector(dismissIfFitted))
                swipe.direction = .down
                addGestureRecognizer(swipe)
            } else {
                panGestureRecognizer.isEnabled = false
            }
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.width > 0, bounds.height > 0, bounds.size != previous else { return }
            previous = bounds.size
            let scale = min(bounds.width / picture.bounds.width, bounds.height / picture.bounds.height)
            maximumZoomScale = max(1, scale * 8)
            minimumZoomScale = scale
            zoomScale = scale
            centerPicture()
            contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top)
        }
        func centerPicture() {
            let x = max(0, (bounds.width - picture.frame.width) / 2)
            let y = max(0, (bounds.height - picture.frame.height) / 2)
            contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        }
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            centerPicture()
            guard let zoomChanged else { return }
            let magnified = zoomScale > minimumZoomScale * 1.01
            guard magnified != zoomed else { return }
            zoomed = magnified
            panGestureRecognizer.isEnabled = magnified
            DispatchQueue.main.async { zoomChanged(magnified) }
        }
        @objc func dismissIfFitted() { if zoomScale <= minimumZoomScale * 1.01 { close() } }
        @objc func toggleZoom(_ tap: UITapGestureRecognizer) {
            if zoomScale > minimumZoomScale * 1.01 { setZoomScale(minimumZoomScale, animated: true); return }
            let point = tap.location(in: picture)
            let size = CGSize(width: bounds.width / (minimumZoomScale * 3), height: bounds.height / (minimumZoomScale * 3))
            zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                            width: size.width, height: size.height), animated: true)
        }
    }
}
#endif
