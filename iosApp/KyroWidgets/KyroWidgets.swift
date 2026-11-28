import SwiftUI
import UIKit
import WidgetKit

@main
struct KyroWidgets: WidgetBundle {
    var body: some Widget {
        KyroAudioWidget(kind: .continueListening)
        KyroAudioWidget(kind: .newReleases)
        KyroAudioWidget(kind: .upNext)
        KyroAudioWidget(kind: .statistics)
        KyroAudioWidget(kind: .favorites)
        KyroAudioWidget(kind: .recentRadio)
        KyroAudioWidget(kind: .radio)
    }
}

struct KyroAudioWidget: Widget {
    let kind: KyroWidgetKind
    init() { kind = .continueListening }
    init(kind: KyroWidgetKind) { self.kind = kind }

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "kyro.audio." + kind.rawValue, provider: KyroWidgetProvider(kind: kind)) {
            KyroWidgetContent(kind: kind, entry: $0)
        }
        .configurationDisplayName(kind.title)
        .description(kind == .radio ? "Open Kyro Radio or browse its music sources." : "See your on-device listening data and open Kyro.")
        .supportedFamilies(families)
    }

    private var families: [WidgetFamily] {
        switch kind {
        case .continueListening: [.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular]
        case .newReleases: [.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular]
        case .upNext: [.systemMedium, .systemLarge, .accessoryRectangular]
        case .statistics: [.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular]
        case .favorites, .recentRadio: [.systemSmall, .systemMedium, .systemLarge]
        case .radio: [.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline]
        }
    }
}

struct KyroWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: KyroWidgetSnapshot?
}

struct KyroWidgetProvider: TimelineProvider {
    let kind: KyroWidgetKind

    func placeholder(in context: Context) -> KyroWidgetEntry { .init(date: Date(), snapshot: nil) }
    func getSnapshot(in context: Context, completion: @escaping (KyroWidgetEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : entry(context, at: Date()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<KyroWidgetEntry>) -> Void) {
        let now = Date()
        let current = entry(context, at: now)
        var entries = [current]
        if let snapshot = current.snapshot {
            let expiry = snapshot.date.addingTimeInterval(KyroWidgetSnapshot.life)
            if kind == .statistics, let end = snapshot.week?.ends, end > now, end < expiry {
                var next = snapshot
                next.week = nil
                entries.append(.init(date: end, snapshot: next))
            }
            entries.append(.init(date: expiry, snapshot: nil))
        }
        completion(.init(entries: entries, policy: .after(now.addingTimeInterval(30 * 60))))
    }
    private func entry(_ context: Context, at date: Date) -> KyroWidgetEntry {
        // Accessory families do not read personal data, even when unlocked.
        let home: Bool
        switch context.family {
        case .systemSmall, .systemMedium, .systemLarge: home = true
        default: home = false
        }
        let data = home && kind != .radio
            ? KyroWidgetSnapshot.container.flatMap { KyroWidgetSnapshot.read(from: $0, now: date) } : nil
        return .init(date: date, snapshot: data)
    }
}

private struct KyroWidgetContent: View {
    let kind: KyroWidgetKind
    let entry: KyroWidgetEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var rendering
    private let crimson = Color(red: 0.90, green: 0.18, blue: 0.32)
    private var highlight: Color { rendering == .fullColor ? crimson : .primary }
    private var openURL: URL { KyroWidgetRoute.open(kind).url }
    private var small: Bool { family == .systemSmall }
    private var large: Bool { family == .systemLarge }
    private var snapshot: KyroWidgetSnapshot? { entry.snapshot }

    var body: some View {
        switch family {
        case .accessoryInline: Label("Open Kyro Radio", systemImage: kind.symbol).widgetURL(openURL)
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: kind.symbol).font(.title2).widgetAccentable()
            }.accessibilityLabel("Open \(kind.title)").widgetURL(openURL)
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 3) {
                Label(kind.title, systemImage: kind.symbol).font(.headline).widgetAccentable()
                Text("Open Kyro").font(.caption)
            }.frame(maxWidth: .infinity, alignment: .leading).widgetURL(openURL)
        default:
            VStack(alignment: .leading, spacing: small ? 5 : 8) {
                Label(kind.title, systemImage: kind.symbol)
                    .font(.caption.weight(.bold)).foregroundStyle(highlight).widgetAccentable()
                    .lineLimit(small ? 2 : 1).accessibilityAddTraits(.isHeader)
                if kind == .radio { launcher }
                else if snapshot != nil { personal.privacySensitive() }
                else { fallback("Open Kyro to update listening data") }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .containerBackground(for: .widget) {
                LinearGradient(colors: [Color(red: 0.22, green: 0.035, blue: 0.09), .black],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            .environment(\.colorScheme, rendering == .fullColor ? .dark : .light)
            .widgetURL(openURL)
        }
    }

    @ViewBuilder private var personal: some View {
        switch kind {
        case .continueListening:
            if let item = snapshot?.continuing {
                HStack(spacing: 8) {
                    artwork(item, size: small ? 27 : 48)
                    titles(item)
                }
                if let progress = item.progress { ProgressView(value: min(1, max(0, progress))).tint(highlight) }
                if let time = item.remaining { Text("\(duration(time)) left").font(.caption2).foregroundStyle(.secondary) }
                if !small {
                    Link(destination: KyroWidgetRoute.resume(item.id).url) {
                        Label("Open & Resume", systemImage: "play.fill").font(.caption.bold()).foregroundStyle(highlight)
                    }
                }
            } else { fallback("No unfinished episodes") }
        case .newReleases:
            let count = snapshot?.releaseCount ?? 0
            if count > 0 {
                Text(count >= 300 ? "300+ unplayed" : "\(count) unplayed").font(.caption2).foregroundStyle(.secondary)
                rows(snapshot?.releases ?? [], empty: "No new releases", route: KyroWidgetRoute.episode)
            } else { fallback("No new releases") }
        case .upNext:
            rows(snapshot?.queue ?? [], empty: "Queue is empty", route: nil)
        case .statistics:
            if let week = snapshot?.week {
                VStack(alignment: .leading, spacing: 5) {
                    Text(duration(week.listening)).font(.title2.bold()).minimumScaleFactor(0.65).lineLimit(1)
                    Text("This week · \(week.completed) completed").font(.caption2).foregroundStyle(.secondary)
                    chart(week.days)
                    if !small, week.saved > 0 { Text("\(duration(week.saved)) saved").font(.caption2) }
                }
            } else { fallback("Weekly activity unavailable") }
        case .favorites:
            rows(snapshot?.favorites ?? [], empty: "No favorite stations", route: KyroWidgetRoute.station)
        case .recentRadio:
            rows(snapshot?.recent ?? [], empty: "No recently played stations", route: KyroWidgetRoute.station)
        case .radio: EmptyView()
        }
    }

    private var launcher: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("Open Radio", systemImage: "arrow.up.right").font(.headline)
            if small {
                Text("Internet Radio & IPTV Music").font(.caption).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 12) {
                    source("SiriusXM", id: "siriusXM")
                    source("Music Choice", id: "musicChoice")
                    source("Stingray", id: "stingray")
                }
                HStack(spacing: 12) {
                    source("IPTV Radio", id: "otherRadio")
                    source("IPTV Music", id: "otherMusic")
                }
            }
        }
    }

    private func source(_ title: String, id: String) -> some View {
        Link(title, destination: KyroWidgetRoute.collection(id).url)
            .font(.caption2.weight(.semibold)).foregroundStyle(highlight).lineLimit(1)
    }

    @ViewBuilder private func rows(_ items: [KyroWidgetSnapshot.Item], empty: String,
                                   route: ((String) -> KyroWidgetRoute)?) -> some View {
        if items.isEmpty { fallback(empty) }
        ForEach(items.prefix(large ? 4 : small ? 1 : 2)) { item in
            if !small, let route {
                Link(destination: route(item.id).url) { row(item) }
                    .accessibilityHint(kind == .newReleases ? "Opens episode details in Kyro" : "Opens Kyro and plays this station")
            } else { row(item) }
        }
    }

    private func row(_ item: KyroWidgetSnapshot.Item) -> some View {
        HStack(spacing: 7) {
            artwork(item, size: large ? 36 : 24)
            titles(item)
            Spacer(minLength: 0)
            if let badge = item.badge { Text(badge).font(.caption2).foregroundStyle(highlight) }
        }
    }

    private func titles(_ item: KyroWidgetSnapshot.Item) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.title).font(.caption.weight(.semibold)).lineLimit(small ? 2 : 1)
            Text(item.subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private func artwork(_ item: KyroWidgetSnapshot.Item, size: CGFloat) -> some View {
        Group {
            if let data = item.artwork, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().widgetAccentedRenderingMode(.desaturated).scaledToFill()
            } else {
                Image(systemName: kind.symbol).font(.caption).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.secondary.opacity(0.15))
            }
        }
        .frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: 5)).accessibilityHidden(true)
    }

    private func chart(_ values: [Double]) -> some View {
        let maxValue = max(1, values.max() ?? 0)
        return HStack(alignment: .bottom, spacing: 4) {
            ForEach(Array(values.prefix(7).enumerated()), id: \.offset) { _, value in
                RoundedRectangle(cornerRadius: 2)
                    .fill(value == 0 ? .secondary.opacity(0.15) : highlight)
                    .frame(height: 2 + min(1, max(0, value / maxValue)) * (large ? 68 : 22))
            }
        }
        .frame(height: large ? 70 : 24, alignment: .bottom)
        .accessibilityLabel("Daily listening: " + values.map(duration).joined(separator: ", "))
    }

    private func fallback(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(3)
    }

    private func duration(_ seconds: Double) -> String {
        let minutes = Int(min(604_800, max(0, seconds.isFinite ? seconds : 0))) / 60
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }
}
