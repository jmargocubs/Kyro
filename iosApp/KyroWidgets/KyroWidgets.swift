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
        // Build 153: navigation only; reads no personal data or App Group.
        KyroAudioWidget(kind: .podcastLauncher)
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
        .description(description)
        .supportedFamilies(families)
    }

    private var description: String {
        switch kind {
        case .radio: "Open Kyro Radio or browse its music sources."
        case .podcastLauncher: "Open Kyro Podcasts: Discover, Library or Up Next."
        default: "See your on-device listening data and open Kyro."
        }
    }

    private var families: [WidgetFamily] {
        switch kind {
        case .continueListening: [.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular]
        case .newReleases: [.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular]
        case .upNext: [.systemMedium, .systemLarge, .accessoryRectangular]
        case .statistics: [.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular]
        case .favorites, .recentRadio: [.systemSmall, .systemMedium, .systemLarge]
        case .radio, .podcastLauncher: [.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline]
        }
    }
}

struct KyroWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: KyroWidgetSnapshot?
    var diagnosis: KyroWidgetDiagnosis = .waiting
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
                entries.append(.init(date: end, snapshot: next, diagnosis: .ready))
            }
            entries.append(.init(date: expiry, snapshot: nil, diagnosis: .stale))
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
        guard home && kind != .radio && kind != .podcastLauncher else { return .init(date: date, snapshot: nil, diagnosis: .ready) }
        let container = KyroWidgetSnapshot.container
        let data = container.flatMap { KyroWidgetSnapshot.read(from: $0, now: date) }
        let diagnosis = KyroWidgetDiagnosis.resolve(
            containerAvailable: container != nil, status: container.flatMap(KyroWidgetStatus.read),
            snapshotDate: container.flatMap(KyroWidgetSnapshot.storedDate), readable: data != nil, now: date)
        return .init(date: date, snapshot: data, diagnosis: diagnosis)
    }
}

private struct KyroWidgetContent: View {
    let kind: KyroWidgetKind
    let entry: KyroWidgetEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var rendering
    private let crimson = Color(red: 0.90, green: 0.18, blue: 0.32)
    private var highlight: Color { rendering == .fullColor ? crimson : .primary }
    private var openURL: URL {
        kind == .podcastLauncher ? KyroWidgetRoute.podcasts(.discover).url : KyroWidgetRoute.open(kind).url
    }
    private var small: Bool { family == .systemSmall }
    private var large: Bool { family == .systemLarge }
    private var snapshot: KyroWidgetSnapshot? { entry.snapshot }

    var body: some View {
        switch family {
        case .accessoryInline:
            Label(kind == .podcastLauncher ? "Open Kyro Podcasts" : "Open Kyro Radio", systemImage: kind.symbol).widgetURL(openURL)
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: kind.symbol).font(.title2).widgetAccentable()
            }.accessibilityLabel("Open \(kind.title)").widgetURL(openURL)
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Label(kind == .podcastLauncher ? "Podcasts" : kind.title, systemImage: kind.symbol)
                    .font(.headline).widgetAccentable()
                Text(kind == .podcastLauncher ? "Discover · Library · Up Next" : "Open Kyro").font(.caption)
            }.frame(maxWidth: .infinity, alignment: .leading).widgetURL(openURL)
        default:
            VStack(alignment: .leading, spacing: small ? 6 : 8) {
                header
                if kind == .radio { launcher }
                else if kind == .podcastLauncher { podcastLauncher }
                else if snapshot != nil { personal.privacySensitive() }
                else { emptyState(entry.diagnosis == .ready ? .waiting : entry.diagnosis) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .containerBackground(for: .widget) {
                LinearGradient(colors: [Color(red: 0.24, green: 0.04, blue: 0.10), .black],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            .environment(\.colorScheme, rendering == .fullColor ? .dark : .light)
            .widgetURL(openURL)
        }
    }

    private var header: some View {
        HStack(spacing: 5) {
            Image(systemName: kind.symbol).font(.caption.weight(.bold))
            Text(kind == .podcastLauncher ? "Kyro X" : kind.title).font(.caption.weight(.bold)).lineLimit(1)
            Spacer(minLength: 0)
        }
        .foregroundStyle(highlight).widgetAccentable().accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var personal: some View {
        switch kind {
        case .continueListening:
            if let item = snapshot?.continuing { continuing(item) } else { message("No unfinished episodes", symbol: "checkmark.circle") }
        case .newReleases:
            let count = snapshot?.releaseCount ?? 0
            if count > 0 {
                Text(count >= 300 ? "300+ unplayed" : "\(count) unplayed").font(.caption).foregroundStyle(.secondary)
                rows(snapshot?.releases ?? [], empty: "No new releases", route: KyroWidgetRoute.episode)
            } else { message("No new releases", symbol: "sparkles") }
        case .upNext:
            rows(snapshot?.queue ?? [], empty: "Queue is empty", route: nil)
        case .statistics:
            if let week = snapshot?.week {
                VStack(alignment: .leading, spacing: 6) {
                    Text(duration(week.listening)).font(small ? .title2.bold() : .title.bold()).minimumScaleFactor(0.6).lineLimit(1)
                    Text("This week · \(week.completed) completed").font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    chart(week.days)
                    if !small, week.saved > 0 { Text("\(duration(week.saved)) saved").font(.caption) }
                }
            } else { message("No listening this week yet", symbol: "chart.bar") }
        case .favorites:
            rows(snapshot?.favorites ?? [], empty: "No favorite stations", route: KyroWidgetRoute.station)
        case .recentRadio:
            rows(snapshot?.recent ?? [], empty: "No recently played stations", route: KyroWidgetRoute.station)
        case .radio, .podcastLauncher: EmptyView()
        }
    }

    @ViewBuilder private func continuing(_ item: KyroWidgetSnapshot.Item) -> some View {
        if small {
            artwork(item, size: 56)
            Spacer(minLength: 0)
            Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(2)
            progress(item)
        } else {
            HStack(alignment: .top, spacing: 12) {
                artwork(item, size: 92)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title).font(.headline).lineLimit(2)
                    Text(item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                    progress(item)
                    Link(destination: KyroWidgetRoute.resume(item.id).url) {
                        Label("Open & Resume", systemImage: "play.fill")
                            .font(.caption.bold()).foregroundStyle(rendering == .fullColor ? .white : .primary)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(highlight.opacity(rendering == .fullColor ? 0.9 : 0.2), in: Capsule())
                    }
                }
            }
        }
    }

    @ViewBuilder private func progress(_ item: KyroWidgetSnapshot.Item) -> some View {
        if let progress = item.progress { ProgressView(value: min(1, max(0, progress))).tint(highlight) }
        if let time = item.remaining { Text("\(duration(time)) left").font(.caption2).foregroundStyle(.secondary) }
    }

    private var launcher: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Open Radio", systemImage: "arrow.up.right").font(.headline)
            if small {
                Spacer(minLength: 0)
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

    /// Build 153: Podcast Launcher. Small opens Discover; medium links each section.
    @ViewBuilder private var podcastLauncher: some View {
        if small {
            Spacer(minLength: 0)
            Image(systemName: "headphones")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(rendering == .fullColor ? .white : .primary)
                .frame(width: 54, height: 54)
                .background(highlight.opacity(rendering == .fullColor ? 0.85 : 0.2), in: Circle())
                .widgetAccentable()
            Text("Podcasts").font(.headline)
            Text("Open Podcasts").font(.caption).foregroundStyle(.secondary)
        } else {
            Text("Podcasts").font(.headline)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                ForEach(KyroWidgetPodcastSection.allCases, id: \.self) { section in
                    Link(destination: KyroWidgetRoute.podcasts(section).url) {
                        VStack(spacing: 5) {
                            Image(systemName: section.symbol).font(.title3.weight(.semibold)).widgetAccentable()
                            Text(section.title).font(.caption.weight(.semibold)).lineLimit(1)
                        }
                        .foregroundStyle(rendering == .fullColor ? .white : .primary)
                        .frame(maxWidth: .infinity, minHeight: 58)
                        .background(highlight.opacity(rendering == .fullColor ? 0.35 : 0.15),
                                    in: RoundedRectangle(cornerRadius: 12))
                    }
                    .accessibilityLabel("Open \(section.title)")
                }
            }
        }
    }

    private func source(_ title: String, id: String) -> some View {
        Link(title, destination: KyroWidgetRoute.collection(id).url)
            .font(.caption.weight(.semibold)).foregroundStyle(highlight).lineLimit(1)
    }

    @ViewBuilder private func rows(_ items: [KyroWidgetSnapshot.Item], empty: String,
                                   route: ((String) -> KyroWidgetRoute)?) -> some View {
        if items.isEmpty { message(empty, symbol: kind.symbol) }
        VStack(alignment: .leading, spacing: large ? 10 : 7) {
            ForEach(items.prefix(large ? 4 : small ? 1 : 2)) { item in
                if !small, let route {
                    Link(destination: route(item.id).url) { row(item) }
                        .accessibilityHint(kind == .newReleases ? "Opens episode details in Kyro" : "Opens Kyro and plays this station")
                } else { row(item) }
            }
        }
    }

    private func row(_ item: KyroWidgetSnapshot.Item) -> some View {
        HStack(spacing: 9) {
            artwork(item, size: large ? 48 : small ? 40 : 38)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(small ? 2 : 1)
                Text(item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let badge = item.badge { Text(badge).font(.caption2.weight(.semibold)).foregroundStyle(highlight) }
        }
    }

    private func artwork(_ item: KyroWidgetSnapshot.Item, size: CGFloat) -> some View {
        Group {
            if let data = item.artwork, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().widgetAccentedRenderingMode(.desaturated).scaledToFill()
            } else {
                Image(systemName: kind.symbol).font(.body).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.secondary.opacity(0.18))
            }
        }
        .frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: size > 60 ? 10 : 7)).accessibilityHidden(true)
    }

    private func chart(_ values: [Double]) -> some View {
        let maxValue = max(1, values.max() ?? 0)
        let height: CGFloat = large ? 80 : small ? 28 : 36
        return HStack(alignment: .bottom, spacing: 4) {
            ForEach(Array(values.prefix(7).enumerated()), id: \.offset) { _, value in
                RoundedRectangle(cornerRadius: 2)
                    .fill(value == 0 ? .secondary.opacity(0.18) : highlight)
                    .frame(height: 3 + min(1, max(0, value / maxValue)) * (height - 3))
            }
        }
        .frame(height: height, alignment: .bottom)
        .accessibilityLabel("Daily listening: " + values.map(duration).joined(separator: ", "))
    }

    /// Build 153: says why there is no data, using the app's status marker.
    private func emptyState(_ diagnosis: KyroWidgetDiagnosis) -> some View {
        message(diagnosis.message, symbol: diagnosis == .containerUnavailable ? "exclamationmark.triangle" : "lock.open")
    }

    private func message(_ text: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Spacer(minLength: 0)
            Image(systemName: symbol).font(.title3).foregroundStyle(highlight.opacity(0.8))
            Text(text).font(.footnote).foregroundStyle(.secondary).lineLimit(small ? 4 : 3)
        }
    }

    private func duration(_ seconds: Double) -> String {
        let minutes = Int(min(604_800, max(0, seconds.isFinite ? seconds : 0))) / 60
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }
}
