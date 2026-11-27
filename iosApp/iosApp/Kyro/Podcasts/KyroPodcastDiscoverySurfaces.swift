#if os(iOS)
import Observation
import SwiftUI

// Build 142: card-level subscription, trending and ranked lists, networks,
// Kyro collections and the discovery region. Every list shows where its data
// comes from: Apple Podcasts charts, Apple's provider lookup, or a Kyro
// collection assembled from named Apple genre charts.

// MARK: - Quick subscribe

/// Subscribes from a card through the same opener as a show page (Build 137):
/// Apple lookup only when needed, then the public RSS feed.
@MainActor @Observable
final class KyroPodcastQuickSubscribe {
    static let shared = KyroPodcastQuickSubscribe()
    private(set) var busy: Set<String> = []
    private(set) var failed: Set<String> = []
    var message: String?
    @ObservationIgnored private let library = KyroPodcastLibrary.shared
    @ObservationIgnored private let playlists = KyroPodcastPlaylists.shared

    static func key(_ request: PodcastShowOpeningRequest) -> String {
        request.appleID ?? request.feed?.absoluteString ?? request.title
    }

    func subscribedShow(_ request: PodcastShowOpeningRequest) -> PodcastShow? {
        if let feed = request.feed, let show = library.subscribedShow(feed: feed) { return show }
        if let apple = request.appleID, let id = playlists.showID(forApple: apple) {
            return library.shows.first { $0.id == id }
        }
        return nil
    }

    func toggle(_ request: PodcastShowOpeningRequest) {
        let key = Self.key(request)
        guard !busy.contains(key) else { return }
        if let show = subscribedShow(request) {
            library.unsubscribe(show)
            playlists.reconcile(subscribed: library.shows.map(\.id))
            return
        }
        busy.insert(key)
        failed.remove(key)
        Task {
            defer { busy.remove(key) }
            do {
                let region = PodcastRegionStore.shared.storefront
                let show = try await request.resolve(lookup: {
                    try await PodcastCharts.shared.feed(appleID: $0, country: region)
                }, load: { address, fromDirectory in
                    try await KyroPodcastLibrary.shared.preview(address, fromDirectory: fromDirectory)
                })
                if let apple = request.appleID { playlists.remember(appleID: apple, showID: show.id) }
                if !library.isSubscribed(show) { try library.subscribe(show) }
                playlists.reconcile(subscribed: library.shows.map(\.id))
            } catch is CancellationError {
            } catch {
                failed.insert(key)
                message = "Couldn’t subscribe to \(request.title). \(error.localizedDescription)"
            }
        }
    }
}

struct KyroPodcastSubscribeButton: View {
    let request: PodcastShowOpeningRequest
    var size: CGFloat = 30
    private let quick = KyroPodcastQuickSubscribe.shared

    var body: some View {
        let key = KyroPodcastQuickSubscribe.key(request)
        let subscribed = quick.subscribedShow(request) != nil
        let busy = quick.busy.contains(key)
        let failed = quick.failed.contains(key)
        Button { quick.toggle(request) } label: {
            ZStack {
                if busy {
                    ProgressView().controlSize(.small).tint(.white)
                } else {
                    Image(systemName: failed ? "exclamationmark" : subscribed ? "checkmark" : "plus")
                        .font(.system(size: size * 0.46, weight: .bold))
                }
            }
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(subscribed ? AnyShapeStyle(KyroPodcastPalette.accent) : AnyShapeStyle(Color.black.opacity(0.6))))
            .overlay(Circle().strokeBorder(Color.white.opacity(subscribed ? 0 : 0.35)))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityLabel(failed ? "Retry subscribing" : subscribed ? "Unsubscribe" : "Subscribe")
        .accessibilityValue(request.title)
        .sensoryFeedback(.selection, trigger: subscribed)
    }
}

// MARK: - Ranked lists

struct KyroPodcastRankedItem: Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String
    let artwork: URL?
    let request: PodcastShowOpeningRequest

    init(_ entry: PodcastChartEntry) {
        id = entry.appleID
        title = entry.title
        subtitle = entry.creator
        artwork = entry.artwork
        request = .init(title: entry.title, artwork: entry.artwork, feed: nil, appleID: entry.appleID, fromDirectory: true)
    }

    init(_ episode: PodcastTrendingEpisode) {
        id = episode.episodeID
        title = episode.title
        subtitle = episode.publisher
        artwork = episode.artwork
        request = episode.opening
    }
}

struct KyroPodcastRankedRow: View {
    let item: KyroPodcastRankedItem
    let rank: Int?
    let open: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: open) {
                HStack(spacing: 12) {
                    if let rank {
                        Text("\(rank)").font(.subheadline.weight(.heavy).monospacedDigit())
                            .foregroundStyle(KyroModernStyle.secondary).frame(minWidth: 22)
                    }
                    KyroPodcastArtwork(url: item.artwork, size: 56, decodeSize: 112)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                        if !item.subtitle.isEmpty {
                            Text(item.subtitle).font(.caption).foregroundStyle(KyroModernStyle.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Opens the show")
            KyroPodcastSubscribeButton(request: item.request)
        }
        .frame(minHeight: 64)
    }
}

/// Pages of four ranked rows, swiped horizontally like a chart.
struct KyroPodcastRankedColumns: View {
    let items: [KyroPodcastRankedItem]
    var ranked = true
    let open: (KyroPodcastRankedItem) -> Void

    var body: some View {
        let pages: [[Int]] = stride(from: 0, to: items.count, by: 4).map { start in Array(start..<min(start + 4, items.count)) }
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 16) {
                ForEach(pages, id: \.self) { rows in
                    VStack(spacing: 6) {
                        ForEach(rows, id: \.self) { index in
                            KyroPodcastRankedRow(item: items[index], rank: ranked ? index + 1 : nil) { open(items[index]) }
                        }
                    }
                    .containerRelativeFrame(.horizontal) { width, _ in max(260, width - 56) }
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, 20, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
    }
}

/// A show tile whose artwork carries a subscribe button.
struct KyroPodcastSubscribableTile: View {
    let request: PodcastShowOpeningRequest
    let subtitle: String
    var size: CGFloat = 140
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            KyroPodcastShowTile(title: request.title, subtitle: subtitle, artwork: request.artwork, size: size)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topLeading) {
            KyroPodcastSubscribeButton(request: request, size: 28)
                .offset(x: size - 42, y: size - 42)
        }
    }
}

// MARK: - Trending

struct KyroPodcastTrendingPage: View {
    @Environment(\.nowPlayingShelfCoversPushedPages) private var shelfCoversPushedPages
    private let region = PodcastRegionStore.shared
    @State private var episodes: [PodcastTrendingEpisode] = []
    @State private var failed = false
    @State private var destination: PodcastShowOpeningRequest?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                Text("Apple Podcasts · \(PodcastAppleChart.trendingEpisodes.title) · \(region.name)")
                    .font(.caption).foregroundStyle(KyroModernStyle.tertiary)
                if episodes.isEmpty {
                    if failed {
                        Text("Trending episodes are unavailable right now.").foregroundStyle(KyroModernStyle.secondary).padding(.top, 30)
                    } else {
                        ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 40)
                    }
                }
                ForEach(Array(episodes.enumerated()), id: \.element.id) { index, episode in
                    KyroPodcastRankedRow(item: .init(episode), rank: index + 1) { destination = episode.opening }
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 24)
        }
        .siloPageBackground()
        .environment(\.colorScheme, .dark)
        .navigationTitle("Trending Episodes").navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .safeAreaInset(edge: .bottom, spacing: 0) { if !shelfCoversPushedPages { KyroRadioPageNowPlayingBar() } }
        .navigationDestination(item: $destination) { KyroPodcastOpeningPage(request: $0) }
        .task(id: region.storefront) {
            do { episodes = try await PodcastCharts.shared.trending(country: region.storefront, limit: 50); failed = false }
            catch { if !Task.isCancelled { failed = episodes.isEmpty } }
        }
    }
}

// MARK: - Networks

struct KyroPodcastNetworkBadge: View {
    let network: PodcastNetwork
    let artwork: URL?
    var size: CGFloat = 104

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle().fill(LinearGradient(colors: [KyroModernStyle.crimsonDeep, KyroModernStyle.night],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                Text(Self.monogram(network.name)).font(.system(size: size * 0.3, weight: .heavy)).foregroundStyle(.white)
                if artwork != nil {
                    KyroPodcastArtwork(url: artwork, size: size, decodeSize: size * 2).clipShape(Circle())
                }
            }
            .frame(width: size, height: size)
            .overlay(Circle().strokeBorder(Color.white.opacity(0.14)))
            .shadow(color: .black.opacity(0.4), radius: 8, y: 4)
            Text(network.name).font(.subheadline.weight(.semibold)).lineLimit(1)
            Text(network.summary).font(.caption2).foregroundStyle(KyroModernStyle.secondary)
                .lineLimit(2, reservesSpace: true).multilineTextAlignment(.center)
        }
        .frame(width: size + 24)
        .accessibilityElement(children: .combine)
    }

    static func monogram(_ name: String) -> String {
        let words = name.replacingOccurrences(of: "The ", with: "").split(separator: " ")
        return words.prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
    }
}

struct KyroPodcastNetworkDirectory: View {
    let artwork: [String: URL]
    @Environment(\.nowPlayingShelfCoversPushedPages) private var shelfCoversPushedPages

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Each network lists the shows Apple Podcasts associates with that publisher’s account.")
                    .font(.footnote).foregroundStyle(KyroModernStyle.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 12, alignment: .top)], spacing: 22) {
                    ForEach(PodcastNetworkCatalog.all) { network in
                        NavigationLink { KyroPodcastNetworkPage(network: network, artwork: artwork[network.flagship]) } label: {
                            KyroPodcastNetworkBadge(network: network, artwork: artwork[network.flagship], size: 116)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 24)
        }
        .siloPageBackground()
        .environment(\.colorScheme, .dark)
        .navigationTitle("Networks").navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .safeAreaInset(edge: .bottom, spacing: 0) { if !shelfCoversPushedPages { KyroRadioPageNowPlayingBar() } }
    }
}

struct KyroPodcastNetworkPage: View {
    let network: PodcastNetwork
    let artwork: URL?
    @Environment(\.nowPlayingShelfCoversPushedPages) private var shelfCoversPushedPages
    @State private var shows: [PodcastNetworkShow]?
    @State private var problem: String?
    @State private var attempt = 0
    @State private var destination: PodcastShowOpeningRequest?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                VStack(spacing: 10) {
                    KyroPodcastNetworkBadge(network: network, artwork: artwork, size: 132)
                    if let shows { Text("\(shows.count) shows").font(.caption).foregroundStyle(KyroModernStyle.tertiary) }
                }
                .frame(maxWidth: .infinity).padding(.bottom, 8)
                if let problem, shows == nil {
                    KyroAudioProblem(title: "Network Unavailable", message: problem) { self.problem = nil; attempt += 1 }
                } else if shows == nil {
                    ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 20)
                }
                ForEach(shows ?? []) { show in
                    KyroPodcastNetworkShowRow(show: show) { destination = show.opening }
                }
                Text("Shows listed under \(network.name)’s Apple Podcasts provider account.")
                    .font(.caption).foregroundStyle(KyroModernStyle.tertiary).padding(.top, 8)
            }
            .padding(.horizontal, 20).padding(.bottom, 24)
        }
        .siloPageBackground()
        .environment(\.colorScheme, .dark)
        .navigationTitle(network.name).navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .safeAreaInset(edge: .bottom, spacing: 0) { if !shelfCoversPushedPages { KyroRadioPageNowPlayingBar() } }
        .navigationDestination(item: $destination) { KyroPodcastOpeningPage(request: $0) }
        .task(id: attempt) {
            if shows == nil { shows = await PodcastCharts.shared.cachedNetworkShows(network) }
            do { shows = try await PodcastCharts.shared.networkShows(network) }
            catch { if !Task.isCancelled, shows == nil { problem = error.localizedDescription } }
        }
    }
}

private struct KyroPodcastNetworkShowRow: View {
    let show: PodcastNetworkShow
    let open: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: open) {
                HStack(spacing: 12) {
                    KyroPodcastArtwork(url: show.artwork, size: 60, decodeSize: 120)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(show.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                        HStack(spacing: 4) {
                            if !show.genre.isEmpty { Text(show.genre) }
                            if let latest = show.latest {
                                if !show.genre.isEmpty { Text("·") }
                                Text(latest, format: .dateTime.month(.abbreviated).day().year())
                            }
                        }
                        .font(.caption).foregroundStyle(KyroModernStyle.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Opens the show")
            KyroPodcastSubscribeButton(request: show.opening)
        }
        .padding(8)
        .background(KyroModernStyle.card(cornerRadius: 14))
    }
}

// MARK: - Collections

struct KyroPodcastCollectionCard: View {
    let collection: PodcastCollection

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: collection.symbol).font(.title2.weight(.semibold)).foregroundStyle(.white)
                .frame(width: 44, height: 44).background(Circle().fill(KyroPodcastPalette.accent.opacity(0.35)))
            Text(collection.title).font(.subheadline.weight(.bold)).lineLimit(2, reservesSpace: true)
            Text(collection.summary).font(.caption2).foregroundStyle(KyroModernStyle.secondary).lineLimit(2, reservesSpace: true)
        }
        .padding(14)
        .frame(width: 168, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(LinearGradient(colors: [KyroModernStyle.crimsonDeep.opacity(0.85), KyroModernStyle.night],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(KyroPodcastPalette.chipStroke))
        }
        .accessibilityElement(children: .combine)
    }
}

struct KyroPodcastCollectionPage: View {
    let collection: PodcastCollection
    @Environment(\.nowPlayingShelfCoversPushedPages) private var shelfCoversPushedPages
    private let region = PodcastRegionStore.shared
    @State private var entries: [PodcastChartEntry]?
    @State private var failed = false
    @State private var destination: PodcastShowOpeningRequest?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Kyro Collection", systemImage: collection.symbol)
                        .font(.caption.weight(.heavy)).foregroundStyle(KyroPodcastPalette.accent)
                    Text(collection.summary).font(.subheadline).foregroundStyle(KyroModernStyle.secondary)
                    Text(collection.attribution + " · \(region.name). Interleaved by chart position; Kyro adds no ranking.")
                        .font(.caption).foregroundStyle(KyroModernStyle.tertiary)
                }
                .padding(.bottom, 8)
                if entries?.isEmpty ?? true {
                    if failed {
                        Text("This collection is unavailable right now.").foregroundStyle(KyroModernStyle.secondary).padding(.top, 20)
                    } else if entries == nil {
                        ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 30)
                    }
                }
                ForEach(entries ?? []) { entry in
                    KyroPodcastRankedRow(item: .init(entry), rank: nil) { destination = KyroPodcastRankedItem(entry).request }
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 24)
        }
        .siloPageBackground()
        .environment(\.colorScheme, .dark)
        .navigationTitle(collection.title).navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .safeAreaInset(edge: .bottom, spacing: 0) { if !shelfCoversPushedPages { KyroRadioPageNowPlayingBar() } }
        .navigationDestination(item: $destination) { KyroPodcastOpeningPage(request: $0) }
        .task(id: region.storefront) {
            entries = await PodcastCharts.shared.cachedCollection(collection, country: region.storefront)
            do { entries = try await PodcastCharts.shared.collection(collection, country: region.storefront); failed = false }
            catch { if !Task.isCancelled { failed = entries?.isEmpty ?? true } }
        }
    }
}

// MARK: - Region

struct KyroPodcastRegionPicker: View {
    private let region = PodcastRegionStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                row(code: nil, title: "Device Region", detail: PodcastRegion.name(region.deviceRegion))
            } footer: {
                Text("Charts, trending episodes, collections and search use this Apple Podcasts storefront. Subscriptions are not affected.")
            }
            Section("Storefronts") {
                ForEach(PodcastRegion.supported.sorted { PodcastRegion.name($0) < PodcastRegion.name($1) }, id: \.self) { code in
                    row(code: code, title: "\(PodcastRegion.flag(code))  \(PodcastRegion.name(code))", detail: nil)
                }
            }
        }
        .navigationTitle("Discovery Region").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
    }

    private func row(code: String?, title: String, detail: String?) -> some View {
        Button {
            region.select(code)
            dismiss()
        } label: {
            HStack {
                Text(title).foregroundStyle(.primary)
                Spacer()
                if let detail { Text(detail).foregroundStyle(.secondary) }
                if region.selection == code { Image(systemName: "checkmark").foregroundStyle(KyroPodcastPalette.accent) }
            }
        }
        .accessibilityAddTraits(region.selection == code ? .isSelected : [])
    }
}
#endif
