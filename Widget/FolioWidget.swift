import SwiftUI
import WidgetKit

struct ReadingEntry: TimelineEntry {
    let date = Date()
    let item: Bookmark?
}
struct ReadingProvider: TimelineProvider {
    func placeholder(in context: Context) -> ReadingEntry { ReadingEntry(item: .example) }
    func getSnapshot(in context: Context, completion: @escaping (ReadingEntry) -> Void) {
        completion(ReadingEntry(item: context.isPreview ? .example : Bridge.snapshot(at: Bridge.group)))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<ReadingEntry>) -> Void) {
        let entry = ReadingEntry(item: Bridge.snapshot(at: Bridge.group))
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(3600))))
    }
}
struct WidgetContent: View {
    let item: Bookmark?
    @Environment(\.widgetFamily) var family
    var body: some View {
        Group {
            if let item {
                switch family {
                case .accessoryRectangular:
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).font(.headline).lineLimit(2)
                        Label(item.compactProgress, systemImage: "bookmark.fill").font(.caption)
                    }.frame(maxWidth: .infinity, alignment: .leading).privacySensitive()
                case .accessoryInline:
                    Label(item.queued ? item.title : (item.articleProgress == nil ? "p. \(item.page)" : item.percent) + " · " + item.title, systemImage: "book").privacySensitive()
                case .accessoryCircular:
                    Gauge(value: item.queued ? 0 : item.fraction) {
                        Image(systemName: "book.closed")
                    } currentValueLabel: { Text(item.queued ? "→" : (item.articleProgress == nil ? "\(item.page)" : item.percent)) }
                    .gaugeStyle(.accessoryCircular)
                case .systemSmall:
                    VStack(alignment: .leading, spacing: 7) {
                        Image(systemName: "bookmark.fill").foregroundStyle(Color.saffron)
                        Text(item.title).font(.system(.headline, design: .serif)).lineLimit(3).minimumScaleFactor(0.8)
                        Spacer(minLength: 0)
                        if !item.queued { ProgressRule(value: item.fraction) }
                        Text(item.compactProgress).font(.caption2.weight(.semibold))
                    }.frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(Color.paper)
                default: Cover(item: item, compact: true)
                }
            } else {
                switch family {
                case .accessoryCircular: Image(systemName: "book.closed")
                case .accessoryRectangular, .accessoryInline: Label("Open Folio", systemImage: "book")
                default:
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Folio", systemImage: "book.closed").font(.system(.title2, design: .serif))
                        Text("Choose something to read").font(.subheadline)
                    }.foregroundStyle(Color.paper)
                }
            }
        }.containerBackground(for: .widget) { CoverBackground() }.widgetURL(Bridge.resumeURL)
    }
}
#if os(iOS)
@main
#endif
struct FolioWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Bridge.widgetKind, provider: ReadingProvider()) { WidgetContent(item: $0.item) }
            .configurationDisplayName("Continue reading")
            .description("Continue a paper or article where you left off.")
            #if os(iOS)
            .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular, .accessoryInline])
            #else
            .supportedFamilies([.systemSmall, .systemMedium])
            #endif
    }
}
