import SwiftUI
#if os(iOS)
import SwiftMath

/// Render only the formula, so surrounding text can wrap, retain links and
/// follow the reader's typography. Template images inherit the current ink.
@MainActor
private final class MathGlyph {
    let image: UIImage
    let descent: CGFloat
    private static let cache: NSCache<NSString, MathGlyph> = {
        let cache = NSCache<NSString, MathGlyph>()
        cache.totalCostLimit = 12_000_000
        cache.countLimit = 256
        return cache
    }()

    static func make(_ item: MathSource.Formula, size: CGFloat) -> MathGlyph? {
        let key = "\(size):\(item.display):\(item.latex)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let glyph = MathGlyph(item, size: size) else { return nil }
        let bytes = glyph.image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        cache.setObject(glyph, forKey: key, cost: bytes)
        return glyph
    }

    private init?(_ item: MathSource.Formula, size: CGFloat) {
        guard MathSource.supportsLayout(item.latex) else { return nil }
        let label = MTMathUILabel(frame: .zero)
        label.displayErrorInline = false
        label.fontSize = size
        label.labelMode = item.display ? .display : .text
        label.textColor = .black
        label.latex = MathSource.nativeLaTeX(item.latex)
        guard label.error == nil else { return nil }
        let natural = label.intrinsicContentSize
        guard natural.width > 0, natural.height > 0, natural.width <= 3200, natural.height <= 800,
              natural.width * natural.height < 360_000 else { return nil }
        let bounds = CGSize(width: ceil(natural.width) + 4, height: ceil(natural.height) + 4)
        label.frame = CGRect(origin: .zero, size: bounds)
        label.setNeedsLayout()
        label.layoutIfNeeded()
        guard let list = label.displayList else { return nil }
        descent = list.descent + (bounds.height - list.ascent - list.descent) / 2
        image = UIGraphicsImageRenderer(size: bounds).image { canvas in
            canvas.cgContext.translateBy(x: 0, y: bounds.height)
            canvas.cgContext.scaleBy(x: 1, y: -1)
            list.draw(canvas.cgContext)
        }
    }
}
#endif

struct MathText: View {
    let value: AttributedString
    let size: CGFloat
    let literal: Bool
    let formula: MathSource.Formula?

    init(_ value: AttributedString, size: CGFloat, literal: Bool = false, formula: MathSource.Formula? = nil) {
        self.value = value
        self.size = size
        self.literal = literal
        self.formula = formula
    }

    var body: some View {
        #if os(iOS)
        if literal || (formula == nil && !value.characters.contains(where: { $0 == "$" || $0 == "\\" || $0 == "_" || MathSource.hasScript($0) })) {
            Text(value)
        } else {
            let rows = layout()
            VStack(alignment: .leading, spacing: 10) {
                ForEach(rows.indices, id: \.self) { i in
                    switch rows[i] {
                    case .line(let text): text
                    case .symbols(let text, let source):
                        text.lineSpacing(6).multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity).padding(.vertical, 4)
                            .accessibilityLabel(Text(source))
                    case .formula(let image, let source):
                        // Let a small overflow fit. Keep large expressions legible
                        // and scrollable, including at larger reader sizes.
                        let minimum = image.size.width * (size > 21 ? 0.9 : 0.75)
                        let glyph = Image(uiImage: image).renderingMode(.template)
                        ViewThatFits(in: .horizontal) {
                            glyph.resizable().scaledToFit()
                                .frame(minWidth: minimum, idealWidth: minimum, maxWidth: image.size.width)
                                .accessibilityLabel(Text(source))
                                .accessibilityIdentifier("Display equation")
                            ScrollView(.horizontal) {
                                glyph.fixedSize().padding(.bottom, 5)
                                    .accessibilityLabel(Text(source))
                                    .accessibilityIdentifier("Display equation")
                            }.accessibilityHint("Scroll horizontally for the rest of the equation")
                        }.frame(maxWidth: .infinity).padding(.vertical, 4)
                    }
                }
            }
        }
        #else
        Text(value)
        #endif
    }

    #if os(iOS)
    private enum Row {
        case line(Text)
        case formula(UIImage, String)
        case symbols(Text, String)
    }

    // Spaced symbol lists in a reference sheet can wrap between entries.
    // Keep display math, relations and nested spacing commands intact.
    private func symbols(_ item: MathSource.Formula) -> Text? {
        guard !item.display, !item.latex.contains("="), !item.latex.contains(#"\text"#) else { return nil }
        let entries = item.latex.split(separator: #/\\(?:quad\b| )/#)
        guard (6...48).contains(entries.count) else { return nil }
        var result = Text("")
        for (index, entry) in entries.enumerated() {
            let token = entry.trimmingCharacters(in: .whitespaces)
            guard token.count <= 24,
                  let glyph = MathGlyph.make(.init(source: token, latex: token, display: false), size: size),
                  glyph.image.size.width <= size * 5 else { return nil }
            let label = Text(Image(uiImage: glyph.image).renderingMode(.template)).baselineOffset(-glyph.descent)
            result = index == 0 ? label : Text("\(result) \(label)")
        }
        return result
    }

    private func layout() -> [Row] {
        var rows: [Row] = []
        var line = Text("")
        var filled = false
        func flush() {
            if filled { rows.append(.line(line)) }
            line = Text("")
            filled = false
        }
        let parts: [MathSource.Part] = formula.map { [.equation($0)] } ?? MathSource.parts(value)
        for part in parts {
            switch part {
            case .prose(let span):
                line = Text("\(line)\(Text(span))")
                filled = filled || span.characters.contains { !$0.isWhitespace }
            case .equation(let item):
                guard let glyph = MathGlyph.make(item, size: size * (item.display ? 1.08 : 1)) else {
                    line = Text("\(line)\(Text(verbatim: item.source))")
                    filled = true
                    continue
                }
                if glyph.image.size.width > 300, let list = symbols(item) {
                    flush()
                    rows.append(.symbols(list, item.latex))
                } else if item.display || glyph.image.size.width > 230 {
                    flush()
                    rows.append(.formula(glyph.image, item.latex))
                } else {
                    let icon = Image(uiImage: glyph.image).renderingMode(.template)
                    let inline = Text(icon).baselineOffset(-glyph.descent).accessibilityLabel(Text(item.latex))
                    line = Text("\(line)\(inline)")
                    filled = true
                }
            }
        }
        flush()
        return rows
    }
    #endif
}
