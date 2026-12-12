import SwiftUI

extension Color {
    static let spruce = Color(red: 0.045, green: 0.235, blue: 0.215)
    static let paper = Color(red: 0.973, green: 0.966, blue: 0.94)
    static let saffron = Color(red: 1.0, green: 0.73, blue: 0.43)
    static let foam = Color(red: 0.69, green: 0.86, blue: 0.78)
    static func surface(_ dark: Bool) -> Color { dark ? Color(red: 0.067, green: 0.094, blue: 0.09) : .paper }
    static func ink(_ dark: Bool) -> Color { dark ? .paper : Color(red: 0.07, green: 0.16, blue: 0.14) }
    static func accent(_ dark: Bool) -> Color { dark ? .foam : .spruce }
}

/// A fan of turning leaves, also used on the app icon.
struct Leaves: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            for i in 0...22 {
                let t = CGFloat(i) / 22
                var path = Path()
                path.move(to: CGPoint(x: -w * 0.1, y: h * 1.09))
                path.addCurve(to: CGPoint(x: w * (0.55 + 0.6 * t), y: h * (-0.1 + 0.6 * t)),
                              control1: CGPoint(x: w * (0.68 + 0.06 * t), y: h * (0.99 - 0.6 * t)),
                              control2: CGPoint(x: w * (0.05 + t), y: h * (0.25 + 0.85 * t)))
                context.stroke(path, with: .color(.foam.opacity(0.36)), lineWidth: 0.85)
            }
        }.accessibilityHidden(true)
    }
}
struct ProgressRule: View {
    let value: Double
    var body: some View {
        GeometryReader { bounds in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.22))
                Capsule().fill(Color.saffron).frame(width: bounds.size.width * max(0, min(1, value)))
            }
        }.frame(height: 4).accessibilityHidden(true)
    }
}
struct Kicker: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text.uppercased()).font(.system(.caption2, design: .rounded, weight: .bold)).tracking(1.6) }
}
struct Cover: View {
    let item: Bookmark
    var compact = false
    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 7 : 13) {
            HStack {
                Image(systemName: "bookmark.fill")
                Kicker(item.queued ? "Up next" : "Continue reading")
                Spacer()
                Image(systemName: "arrow.up.right").font(.callout.weight(.medium))
            }.foregroundStyle(Color.saffron)
            VStack(alignment: .leading, spacing: 5) {
                Text(item.title).font(.system(compact ? .title3 : .title, design: .serif, weight: .medium))
                    .lineLimit(compact ? 2 : 4).minimumScaleFactor(0.84).multilineTextAlignment(.leading)
                if !compact {
                    Text(item.byline).font(.subheadline).lineLimit(1).foregroundStyle(Color.foam)
                }
            }.padding(.trailing, compact ? 4 : 22)
            if compact { Spacer(minLength: 0) }
            VStack(spacing: 8) {
                if !item.queued { ProgressRule(value: item.fraction) }
                HStack {
                    Text(item.queued ? "\(item.count) pages" : "Page \(item.page) of \(item.count)")
                    Spacer()
                    Text(item.queued ? "Start reading" : item.fraction.formatted(.percent.precision(.fractionLength(0))))
                }.font(.system(.caption, design: .rounded, weight: .semibold)).monospacedDigit()
            }.padding(.top, compact ? 0 : 12)
        }.foregroundStyle(Color.paper).frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
    }
}
struct CoverBackground: View {
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .bottomTrailing) {
                Color.spruce
                Leaves().frame(width: proxy.size.width * 0.51, height: proxy.size.height * 0.87)
                    .opacity(0.65).offset(x: proxy.size.width * 0.12)
            }.clipped()
        }
    }
}
