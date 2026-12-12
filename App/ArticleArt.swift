import WebKit
import ImageIO
import libxml2
import UniformTypeIdentifiers

struct ArticleArt {
    var anchor: Int
    let alt: String
    let link: URL
    var caption = ""
    var remote: URL?
    var vector: VectorDrawing?

    static func allowed(_ image: URL, from source: URL) -> Bool {
        image.scheme == "https" && image.host != nil && image.host == source.host &&
        image.port == source.port && image.user == nil && image.password == nil
    }

    static func resolve(_ items: [Self], source: URL) async throws -> [Figure] {
        var output: [Figure] = []
        var renderer: DrawingRenderer?
        var remaining = 12_000_000
        let deadline = ContinuousClock.now + .seconds(45)
        var retry: [(Int, VectorDrawing)] = []
        for item in items {
            try Task.checkCancellation()
            var data: Data?
            if remaining > 0 && ContinuousClock.now < deadline {
                var drawing = item.vector
                if let remote = item.remote, allowed(remote, from: source),
                   let (bytes, response) = try? await Intake.download(remote, pdf: false, imageOrigin: source) {
                    if response.mimeType == "image/svg+xml" { drawing = VectorDrawing.file(bytes) }
                    else { data = raster(bytes) }
                }
                if let drawing {
                    if renderer == nil { renderer = await DrawingRenderer() }
                    data = await renderer?.render(drawing)
                    if data == nil && !item.caption.isEmpty { retry.append((output.count, drawing)) }
                }
            }
            if let bytes = data, bytes.count <= remaining { remaining -= bytes.count }
            else { data = nil }
            if data == nil && item.caption.isEmpty && item.link.fragment == nil { continue }
            output.append(Figure(anchor: item.anchor, caption: item.caption, alt: item.alt,
                                 image: data, link: item.link))
        }
        // A cold WebKit process can miss the first diagram even if the
        // following panels succeed. Retry in place to keep reading order.
        for (index, drawing) in retry.prefix(3) {
            try Task.checkCancellation()
            guard remaining > 0, ContinuousClock.now < deadline else { break }
            if let bytes = await renderer?.render(drawing), bytes.count <= remaining {
                output[index].image = bytes
                remaining -= bytes.count
            }
        }
        try Task.checkCancellation()
        return output
    }

    static func raster(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              ["public.png", "public.jpeg", "com.compuserve.gif", "org.webmproject.webp", "public.heic", "public.avif"].contains(type),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? Int,
              let h = properties[kCGImagePropertyPixelHeight] as? Int,
              (96...16000).contains(w), (64...16000).contains(h), w * h <= 40_000_000,
              let image = thumbnail(source, limit: 2048) else { return nil }
        return encoded(image, png: type == "public.png" && data.count < 1_000_000)
    }

    static func thumbnail(_ source: CGImageSource, limit: Int) -> CGImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: limit]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func encoded(_ image: CGImage, png: Bool) -> Data? {
        let buffer = NSMutableData()
        let type = png ? UTType.png : UTType.jpeg
        guard let writer = CGImageDestinationCreateWithData(buffer, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(writer) ? buffer as Data : nil
    }
}

/// Rebuild a small, static subset of SVG. Never pass the source page, script,
/// external references, CSS or event attributes to the snapshot renderer.
struct VectorDrawing {
    let markup: String
    let size: CGSize
    private static let tags: Set<String> = ["g","rect","line","path","polygon","polyline","circle","ellipse","text","tspan"]
    private static let attributes: Set<String> = [
        "x","y","width","height","x1","y1","x2","y2","rx","ry","cx","cy","r","d","points","dx","dy",
        "transform","fill","fill-rule","opacity","fill-opacity","stroke","stroke-width","stroke-opacity",
        "stroke-linejoin","stroke-linecap","stroke-dasharray","font-size","font-weight","text-anchor","dominant-baseline"
    ]

    static func file(_ data: Data) -> Self? {
        let options = HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue
        guard data.count <= 600_000, let doc = data.withUnsafeBytes({ bytes in
            htmlReadMemory(bytes.baseAddress?.assumingMemoryBound(to: CChar.self), Int32(data.count),
                           nil, "UTF-8", Int32(options))
        }) else { return nil }
        defer { xmlFreeDoc(doc) }
        func find(_ first: xmlNodePtr?) -> Self? {
            var next = first
            while let node = next {
                next = node.pointee.next
                guard node.pointee.type == XML_ELEMENT_NODE else { continue }
                if String(cString: node.pointee.name) == "svg" { return Self(node) }
                if let drawing = find(node.pointee.children) { return drawing }
            }
            return nil
        }
        return find(xmlDocGetRootElement(doc))
    }

    init?(_ root: xmlNodePtr) {
        guard let value = xmlGetProp(root, "viewbox") else { return nil }
        defer { xmlFree(value) }
        let box = String(cString: value).split { $0 == "," || $0.isWhitespace }.compactMap { Double($0) }
        guard box.count == 4, box.allSatisfy(\.isFinite), box[2] >= 48, box[3] >= 36,
              (0.12...8).contains(box[2] / box[3]) else { return nil }
        var output = ""
        var nodes = 0
        func escape(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
        }
        func write(_ parent: xmlNodePtr, text: Bool) {
            var next = parent.pointee.children
            while let node = next {
                nodes += 1
                guard nodes <= 6000, output.utf8.count <= 500_000 else { return }
                next = node.pointee.next
                if text, node.pointee.type == XML_TEXT_NODE, let content = node.pointee.content {
                    output += escape(String(cString: content))
                }
                guard node.pointee.type == XML_ELEMENT_NODE else { continue }
                let name = String(cString: node.pointee.name)
                guard Self.tags.contains(name) else { continue }
                output += "<" + name
                var property = node.pointee.properties
                while let attr = property {
                    property = attr.pointee.next
                    let key = String(cString: attr.pointee.name)
                    guard Self.attributes.contains(key), let raw = xmlGetProp(node, key) else { continue }
                    defer { xmlFree(raw) }
                    let string = String(cString: raw)
                    if !string.lowercased().contains("url") { output += " \(key)=\"\(escape(string))\"" }
                }
                output += ">"
                write(node, text: name == "text" || name == "tspan")
                output += "</\(name)>"
            }
        }
        write(root, text: false)
        guard nodes <= 6000, !output.isEmpty, output.utf8.count <= 500_000 else { return nil }
        let scale = 1680 / max(box[2], box[3])
        size = CGSize(width: (box[2] * scale).rounded(), height: (box[3] * scale).rounded())
        markup = """
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <body style="margin:0;background:white;font-family:Arial">
        <svg width="100%" viewBox="\(box.map { String($0) }.joined(separator: " "))">\(output)</svg></body>
        """
    }
}

@MainActor
private final class DrawingRenderer: NSObject, WKNavigationDelegate {
    private let view: WKWebView
    private var finished: WKNavigation?
    private var cold = true

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        view = WKWebView(frame: .zero, configuration: config)
        super.init()
        view.navigationDelegate = self
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finished = navigation
    }

    func render(_ drawing: VectorDrawing) async -> Data? {
        view.frame = CGRect(origin: .zero, size: drawing.size)
        finished = nil
        guard let request = view.loadHTMLString(drawing.markup, baseURL: nil) else { return nil }
        defer { view.stopLoading() }
        let deadline = ContinuousClock.now + .seconds(cold ? 25 : 8)
        while finished !== request {
            guard ContinuousClock.now < deadline, !Task.isCancelled else { return nil }
            try? await Task.sleep(for: .milliseconds(25))
        }
        cold = false
        let options = WKSnapshotConfiguration()
        #if os(iOS)
        options.snapshotWidth = NSNumber(value: drawing.size.width / max(1, UIScreen.main.scale))
        #endif
        for delay in [35, 150, 400] {
            try? await Task.sleep(for: .milliseconds(delay))
            if Task.isCancelled { return nil }
            #if os(iOS)
            guard let image = try? await view.takeSnapshot(configuration: options).cgImage else { continue }
            #else
            guard let snapshot = try? await view.takeSnapshot(configuration: options),
                  let image = snapshot.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
            #endif
            if visible(image) { return ArticleArt.encoded(image, png: true) }
        }
        return nil
    }

    private func visible(_ image: CGImage) -> Bool {
        guard let sample = CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 128,
                                     space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let pixels = sample.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        sample.draw(image, in: CGRect(x: 0, y: 0, width: 128, height: 128))
        let values = UnsafeBufferPointer(start: pixels, count: 128 * 128)
        return values.contains { $0 < 225 } && values.contains { $0 > 30 }
    }
}
