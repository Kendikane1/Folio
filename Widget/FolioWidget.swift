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

private struct DiscoveryEntry: TimelineEntry {
    let date = Date()
    let snapshot: DiscoverSnapshot?
}

private struct DiscoveryProvider: TimelineProvider {
    func placeholder(in context: Context) -> DiscoveryEntry { DiscoveryEntry(snapshot: .example) }

    func getSnapshot(in context: Context, completion: @escaping (DiscoveryEntry) -> Void) {
        completion(DiscoveryEntry(snapshot: context.isPreview ? .example : Bridge.discoverSnapshot(at: Bridge.group)))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<DiscoveryEntry>) -> Void) {
        let entry = DiscoveryEntry(snapshot: Bridge.discoverSnapshot(at: Bridge.group))
        completion(Timeline(entries: [entry], policy: .never))
    }
}

private struct DiscoveryContent: View {
    let snapshot: DiscoverSnapshot?
    @Environment(\.widgetFamily) private var family
    private var picks: [DiscoverPick] { snapshot?.picks ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("Research picks", systemImage: "safari").font(.caption.weight(.semibold)).opacity(0.82)
            if let first = picks.first {
                if family == .systemSmall {
                    Spacer(minLength: 0)
                    Text(first.title).font(.system(.headline, design: .serif)).lineLimit(4).minimumScaleFactor(0.8)
                    Text(first.source).font(.caption).lineLimit(1)
                } else {
                    ForEach(picks) { pick in
                        Link(destination: Bridge.discoverURL(for: pick.id) ?? Bridge.discoverURL) {
                            Text(pick.title).font(.system(.subheadline, design: .serif, weight: .medium))
                                .lineLimit(1).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        }
                    }
                }
            } else {
                Spacer(minLength: 0)
                Text("Open Discover to refresh").font(.system(.headline, design: .serif))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .foregroundStyle(Color.paper)
        .containerBackground(for: .widget) { CoverBackground() }
        .widgetURL(family == .systemSmall ? picks.first.flatMap { Bridge.discoverURL(for: $0.id) } ?? Bridge.discoverURL : Bridge.discoverURL)
    }
}

struct DiscoveryWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Bridge.discoverWidgetKind, provider: DiscoveryProvider()) { DiscoveryContent(snapshot: $0.snapshot) }
            .configurationDisplayName("Research picks")
            .description("Recent papers from Folio Discover.")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

#if os(iOS)
@main
struct FolioWidgets: WidgetBundle {
    var body: some Widget {
        FolioWidget()
        DiscoveryWidget()
    }
}
#endif
