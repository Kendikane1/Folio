import PDFKit

enum Passage {
    case prose(String)
    case illustration(Figure)
}

/// Text selections and ink use PDF coordinates. Final crops follow the displayed page.
enum PageArt {
    struct Placement {
        let figure: Figure
        let lines: Set<Int>
    }
    static func lines(_ page: PDFPage) -> [Flow.Line] {
        let count = page.numberOfCharacters
        guard page.document?.allowsCopying == true, (1...60_000).contains(count),
              let selection = page.selection(for: NSRange(location: 0, length: count)) else { return [] }
        let lines: [Flow.Line] = selection.selectionsByLine().compactMap { item in
            guard let text = item.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            let box = item.bounds(for: page)
            return Flow.Line(text: text, box: box)
        }
        guard lines.count <= 2500, lines.reduce(0, { $0 + $1.text.utf16.count }) >= count * 3 / 4 else { return [] }
        // Check coverage before removing invisible metadata. The payload can
        // account for most of a page, which would otherwise force raw fallback.
        return visibleLines(lines)
    }

    static func visibleLines(_ lines: [Flow.Line]) -> [Flow.Line] {
        let markers = lines.filter { Flow.hasLaTeXiT($0.text) }
        guard !markers.isEmpty else { return lines }
        let origins = markers.filter { $0.height < 1 && $0.text.range(of: "sha1_base64", options: .caseInsensitive) != nil }.map(\.box)
        return lines.compactMap { line in
            let text = Flow.visibleText(line.text).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            // A clipped diagram can still contribute its short labels. Only
            // suppress labels paired with an invisible marker at their baseline.
            if text.count < 40, !text.contains(" "), origins.contains(where: {
                abs($0.minX - line.box.minX) < 2 && abs($0.midY - line.box.minY) < 3
            }) { return nil }
            return Flow.Line(text: text, box: line.box)
        }
    }

    // PDFKit selection boxes and drawPDFPage both use the unrotated page.
    // A rotation tag can turn ordinary horizontal text sideways, or it can
    // make text written vertically in the PDF stream upright.
    private static func rotation(_ ref: CGPDFPage?) -> CGAffineTransform {
        switch ((ref?.rotationAngle ?? 0) % 360 + 360) % 360 {
        case 90: return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0)
        case 180: return CGAffineTransform(scaleX: -1, y: -1)
        case 270: return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0)
        default: return .identity
        }
    }

    static func layout(_ page: PDFPage, rows: [Flow.Line]) -> (rows: [Flow.Line], crop: CGRect, transform: CGAffineTransform) {
        let crop = page.bounds(for: .cropBox)
        let turn = rotation(page.pageRef)
        guard !turn.isIdentity else { return (rows, crop, .identity) }
        let lines = rows.filter { $0.text.count > 4 }
        let vertical = lines.filter { $0.box.height > $0.box.width }.count
        let reversed = turn.a == -1 && page.numberOfCharacters > 1 &&
            page.characterBounds(at: 0).midX > page.characterBounds(at: 1).midX
        guard reversed || (turn.a == 0 && vertical * 2 > lines.count) else { return (rows, crop, .identity) }
        return (rows.map { Flow.Line(text: $0.text, box: $0.box.applying(turn)) }, crop.applying(turn), turn)
    }

    static func passages(_ page: PDFPage, index: Int, focus: Bool) -> [Passage] {
        guard page.document?.allowsCopying == true else { return [] }
        let rows = lines(page)
        let placements = locate(page, index: index, rows: rows)
        guard !placements.isEmpty else {
            return (focus ? Flow.focusedBlocks(page, index: index) :
                Flow.blocks(page.string ?? "", pageNumber: index + 1)).map(Passage.prose)
        }
        let layout = layout(page, rows: rows)
        let filtered = focus ? Flow.focusedText(layout.rows, crop: layout.crop,
            first: index == 0, margins: Flow.margins(page, index: index)) : nil
        let keep = filtered.map { Set($0.components(separatedBy: "\n")) }
        var result: [Passage] = []
        var chunk: [String] = []
        func flush() {
            result += Flow.blocks(chunk.joined(separator: "\n"), pageNumber: index + 1).map(Passage.prose)
            chunk.removeAll()
        }
        // PDFKit can alternate columns underneath a spanning illustration.
        // Keep the caption first and preserve the original order within each column.
        var order = Array(rows.indices)
        if layout.transform.isIdentity,
           let last = placements.filter({ ($0.figure.region?.width ?? 0) > layout.crop.width * 0.6 })
               .flatMap(\.lines).max() {
            let tail = order.dropFirst(last + 1)
            let mid = layout.crop.midX
            let left = tail.filter { rows[$0].box.maxX <= mid }
            let right = tail.filter { rows[$0].box.minX >= mid }
            if left.count >= 4, right.count >= 4, left.count + right.count == tail.count {
                order = Array(order.prefix(last + 1)) + left + right
            }
        }
        for i in order {
            if let item = placements.first(where: { $0.lines.contains(i) }) {
                if item.lines.min() == i { flush(); result.append(.illustration(item.figure)) }
            } else if keep?.contains(rows[i].text) != false { chunk.append(rows[i].text) }
        }
        flush()
        return result
    }

    static func locate(_ page: PDFPage, index: Int, rows: [Flow.Line]) -> [Placement] {
        let (rows, crop, transform) = layout(page, rows: rows)
        let display = rotation(page.pageRef)
        func region(_ box: CGRect) -> CGRect {
            box.applying(transform.inverted()).applying(display)
        }
        guard crop.width > 0, crop.height > 0, crop.width < 5000, crop.height < 5000 else { return [] }
        var output: [Placement] = []
        let starts = rows.indices.filter { rows[$0].text.range(of: #"(?i)^fig(?:ure)?\.?\s*(?:[A-Z]?\d|$)"#, options: .regularExpression) != nil }
        // Join fragments on one baseline before classifying a caption. Some
        // PDFs even store the continuation lines in reverse reading order.
        func baseline(_ row: Flow.Line, left: CGFloat, right: CGFloat) -> [Int] {
            rows.indices.filter {
                abs(rows[$0].box.midY - row.box.midY) <= row.height * 0.32 &&
                rows[$0].box.midX >= left && rows[$0].box.midX <= right
            }.sorted { rows[$0].box.minX < rows[$1].box.minX }
        }
        let columns = rows.filter { $0.text.count >= 28 && $0.box.width < crop.width * 0.49 }
        let split = columns.filter { $0.box.maxX < crop.midX + 2 }.count >= 4 &&
            columns.filter { $0.box.minX > crop.midX - 2 }.count >= 4
        lazy var margins = Flow.margins(page, index: index)
        for i in starts.prefix(12) {
            let first = rows[i]
            let h = first.height
            guard h > 3 && h < 36 else { continue }
            // A full-width caption can break into two runs at the column gutter.
            let spansGutter = split && first.box.maxX <= crop.midX && rows.contains {
                $0.box.maxX > crop.midX && abs($0.box.minX - first.box.maxX) < h * 0.6 &&
                    abs($0.box.midY - first.box.midY) < h * 0.32
            }
            let single = split && !spansGutter && (first.box.maxX < crop.midX || first.box.minX > crop.midX)
            let left = single && first.box.minX > crop.midX ? crop.midX : crop.minX
            let right = single && first.box.maxX < crop.midX ? crop.midX : crop.maxX
            var ids = baseline(first, left: left, right: right)
            var caption = ids.map { rows[$0].text }.joined(separator: " ")
            guard ids.first == i, caption.range(of: #"(?i)^fig(?:ure)?\.?\s*[A-Z]?\d+[a-z]?\s*[:.\-–—|]"#,
                options: .regularExpression) != nil else { continue }
            var last = first
            for _ in 0..<9 {
                let below = rows.filter { line in
                    let delta = last.box.midY - line.box.midY
                    return delta > h * 0.65 && delta < h * 1.65 && abs(line.box.minX - first.box.minX) < h &&
                        abs(line.height - h) <= h * 0.35 && !line.text.hasPrefix("Figure ")
                }
                guard let next = below.max(by: { $0.box.midY < $1.box.midY }) else { break }
                let more = baseline(next, left: left, right: right)
                guard !more.isEmpty else { break }
                ids += more
                caption += " " + more.map { rows[$0].text }.joined(separator: " ")
                last = next
            }
            func artwork(above: Bool) -> (CGRect, CGRect)? {
                let edge = above ? first.box.maxY + 2 : last.box.minY - 2
                let boundaries = rows.filter { line in
                    (above ? line.box.minY > edge : line.box.maxY < edge) &&
                        line.box.midX >= left && line.box.midX <= right &&
                        (line.text.count >= 55 || Flow.isHeading(line.text) || line.text.hasPrefix("Figure ") ||
                         line.text.hasPrefix("Table ") || line.text.hasPrefix("Algorithm ") ||
                         (line.text.count >= 12 && line.text.hasSuffix(".") && (!above || line.height >= h * 0.9)))
                }
                let near = above ? edge : (boundaries.map { $0.box.maxY }.max() ?? crop.minY) + 2
                var far = above ? (boundaries.map { $0.box.minY }.min() ?? crop.maxY) - 2 : edge
                if above && far > crop.maxY - crop.height * 0.1 {
                    for row in rows where row.box.minY > crop.maxY - crop.height * 0.1 &&
                        row.box.maxX > left && row.box.minX < right && margins.contains(Flow.marginKey(row.text)) {
                        far = min(far, row.box.minY - row.height * 0.75)
                    }
                }
                guard far - near > 40 else { return nil }
                let area = CGRect(x: left, y: near, width: right - left, height: far - near)
                guard let ink = ink(page, inside: area.applying(transform.inverted())) else { return nil }
                let rect = ink.applying(transform)
                let gap = above ? rect.minY - edge : edge - rect.maxY
                guard rect.height >= 38, rect.width >= 58, gap < max(50, h * 6) else { return nil }
                return (area, rect)
            }
            guard let (area, rect) = artwork(above: true) ?? artwork(above: false) else { continue }
            let inside = rows.indices.filter { rect.contains(CGPoint(x: rows[$0].box.midX, y: rows[$0].box.midY)) }
            // Some exporters repeat invisible panel labels outside the ink.
            let labels = Set(inside.map { rows[$0].text })
            let duplicates = rows.indices.filter {
                let line = rows[$0]
                return line.height > h * 1.6 && line.text.count < 40 && labels.contains(line.text) &&
                    area.contains(CGPoint(x: line.box.midX, y: line.box.midY))
            }
            let consumed = Set(ids + inside + duplicates)
            let box = region(rect)
            guard !output.contains(where: { !$0.lines.isDisjoint(with: consumed) || $0.figure.region?.intersects(box) == true }) else { continue }
            output.append(Placement(figure: Figure(anchor: index, caption: caption, region: box), lines: consumed))
        }

        // Only promote isolated, numbered display equations with a visible
        // operator. Leave ambiguous formulae and inline maths in the prose.
        for line in rows {
            let left = split && line.box.minX >= crop.midX ? crop.midX : crop.minX
            let right = split && line.box.maxX <= crop.midX ? crop.midX : crop.maxX
            let width = right - left
            guard line.box.maxX > left + width * 0.72,
                  line.text.range(of: #"\(\d{1,3}[a-z]?\)$"#, options: .regularExpression) != nil else { continue }
            // A single line may include both the equation and its number.
            // A tall math font can otherwise pull the next paragraph into the crop.
            let radius = split && line.text.contains("=") ? max(line.height * 0.6, 6) : max(line.height * 1.2, 12)
            let band = rows.indices.filter {
                let box = rows[$0].box
                return box.midX >= left && box.midX < right &&
                    abs(box.midY - line.box.midY) <= radius
            }
            let bounds = band.reduce(CGRect.null) { $0.union(rows[$1].box) }
            let text = band.map { rows[$0].text }.joined()
            guard text.contains("="), text.count < 115, bounds.minX > left + width * 0.21,
                  bounds.height < 65, !output.contains(where: { !$0.lines.isDisjoint(with: band) }) else { continue }
            let column = CGRect(x: left, y: crop.minY, width: width, height: crop.height)
            let rect = region(bounds.insetBy(dx: -5, dy: -4).intersection(column))
            guard !rect.isEmpty else { continue }
            output.append(Placement(figure: Figure(anchor: index, caption: "", alt: text,
                                                   region: rect, equation: true), lines: Set(band)))
        }
        return output.sorted { ($0.lines.min() ?? 0) < ($1.lines.min() ?? 0) }
    }

    // Sample the page at low resolution to trim white margins. Rendering the
    // region again from the original PDF preserves vector diagrams and labels.
    static func ink(_ page: PDFPage, inside area: CGRect) -> CGRect? {
        let scale = min(1.5, 1200 / max(area.width, area.height))
        let width = Int(area.width * scale), height = Int(area.height * scale)
        guard let ref = page.pageRef, width > 0, height > 0,
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let bytes = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        paint(ref, ctx, area, scale)
        var x0 = width, y0 = height, x1 = 0, y1 = 0, count = 0
        for y in 0..<height {
            for x in 0..<width where bytes[y * width + x] < 232 {
                x0 = min(x0, x); x1 = max(x1, x)
                y0 = min(y0, y); y1 = max(y1, y)
                count += 1
            }
        }
        guard count > 150 else { return nil }
        return CGRect(x: area.minX + CGFloat(x0) / scale, y: area.minY + CGFloat(height - y1 - 1) / scale,
                      width: CGFloat(x1 - x0 + 1) / scale, height: CGFloat(y1 - y0 + 1) / scale)
            .insetBy(dx: -5, dy: -5).intersection(area)
    }

    static func render(_ ref: CGPDFPage, region: CGRect, pixels: Int) -> CGImage? {
        let scale = CGFloat(pixels) / max(region.width, region.height)
        guard scale.isFinite, scale > 0, let ctx = CGContext(data: nil,
            width: Int(ceil(region.width * scale)), height: Int(ceil(region.height * scale)),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        paint(ref, ctx, region, scale, transform: rotation(ref))
        return ctx.makeImage()
    }

    private static func paint(_ page: CGPDFPage, _ context: CGContext, _ rect: CGRect, _ scale: CGFloat, transform: CGAffineTransform = .identity) {
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -rect.minX, y: -rect.minY)
        context.concatenate(transform)
        context.drawPDFPage(page)
    }
}
