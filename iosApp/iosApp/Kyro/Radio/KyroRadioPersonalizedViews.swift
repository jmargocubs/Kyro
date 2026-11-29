#if os(iOS)
import SwiftUI

@MainActor
private enum KyroRadioPersonalizationInputs {
    static let library = KyroRadioLibrary.shared
    static let music = KyroIPTVMusicLibrary.shared
    private struct IPTVCacheKey: Equatable {
        let catalog: Int
        let music: Int
        let providers: [UUID]
        let genres: [KyroRadioGenre]
    }
    private static var iptvCache: (key: IPTVCacheKey, stations: [KyroRadioStation])?

    private static func iptvCacheKey(for genres: [KyroRadioGenre]) -> IPTVCacheKey {
        .init(catalog: LiveTVService.shared.channelCatalogRevision, music: music.revision,
              providers: music.activeIndexes.map(\.providerID), genres: Array(genres.prefix(2)))
    }

    static func cachedIPTV(for genres: [KyroRadioGenre]) -> [KyroRadioStation] {
        guard let iptvCache, iptvCache.key == iptvCacheKey(for: genres) else { return [] }
        return iptvCache.stations
    }

    static var recent: [KyroRadioStation] {
        let radio: [(Date, KyroRadioStation)] = library.history.map { ($0.date, $0.station) }
        let iptv: [(Date, KyroRadioStation)] = music.history.map { ($0.date, KyroRadioCollectionActions.station(for: $0)) }
        let newest = (radio + iptv).sorted { left, right in
            if left.0 == right.0 { return left.1.id < right.1.id }
            return left.0 > right.0
        }
        return newest.prefix(40).map { $0.1 }
    }

    /// Only resolve IDs actually needed by the shelf, through the catalog's
    /// indexed lookup. Never show a stale IPTV URL or a removed channel.
    static func resolveIPTV(_ ids: [String]) async -> [KyroRadioStation] {
        guard !ids.isEmpty else { return [] }
        await music.refresh()
        var result: [KyroRadioStation] = []
        for index in music.activeIndexes {
            let matching = ids.filter { KyroIPTVMusicLibrary.providerID(of: $0) == index.providerID }
            guard !matching.isEmpty else { continue }
            let channels = await LiveTVService.shared.musicChannels(providerID: index.providerID, ids: matching)
            for channel in channels {
                if let collection = music.collection(of: channel), let station = music.station(for: channel, collection: collection) {
                    result.append(station)
                }
            }
        }
        return result
    }

    static func iptvCandidates(for genres: [KyroRadioGenre]) async -> [KyroRadioStation] {
        await music.refresh()
        let key = iptvCacheKey(for: genres)
        if let iptvCache, iptvCache.key == key { return iptvCache.stations }
        let service = LiveTVService.shared
        var stations: [KyroRadioStation] = []
        for index in music.activeIndexes.prefix(4) {
            var channels: [LiveTVChannel] = []
            let terms = genres.prefix(2).compactMap { $0.catalogSearchTerms.first }
            for term in terms {
                channels += await service.channelPage(providerID: index.providerID, query: term, limit: 20)
                if Task.isCancelled { return [] }
            }
            if let category = index.categories.first(where: { $0.collection != nil && !$0.isHidden }) {
                channels += await service.channelPage(providerID: index.providerID, category: category.name, limit: 20)
            }
            let ids = KyroMusicCollection.allCases.flatMap { index.channels(in: $0).prefix(6).map(\.id) }
            if !ids.isEmpty { channels += await service.musicChannels(providerID: index.providerID, ids: ids) }
            stations += channels.compactMap { channel in
                guard let collection = music.collection(of: channel) else { return nil }
                return music.station(for: channel, collection: collection)
            }
        }
        if !Task.isCancelled, key == iptvCacheKey(for: genres) { iptvCache = (key, stations) }
        return stations
    }
}

struct KyroRadioPersonalizedDiscover: View {
    let query: KyroRadioQuery
    let open: (KyroRadioShelfLink) -> Void
    @State private var result = KyroRadioPersonalization.Result()
    @State private var lastKey: LoadKey?
    private let preferences = KyroRadioDiscoverPreferences.shared
    private let library = KyroRadioLibrary.shared
    private let music = KyroIPTVMusicLibrary.shared
    private let activity = KyroRadioActivityRecorder.shared

    private struct LoadKey: Equatable {
        let query: KyroRadioQuery
        let layout: KyroRadioDiscoverLayout
        let favorites: [String]
        let musicRevision: Int
        let catalog: Int
        let iptvFavorites: Set<String>
        let statisticsReset: Int
        let dismissalsReset: Int
        let customRevision: Int
    }

    var body: some View {
        let key = LoadKey(query: query, layout: preferences.layout, favorites: library.favorites.map(\.id),
                          musicRevision: music.revision, catalog: LiveTVService.shared.channelCatalogRevision,
                          iptvFavorites: LiveTVService.shared.favoriteChannelIDs,
                          statisticsReset: activity.resetRevision, dismissalsReset: preferences.dismissalResetRevision,
                          customRevision: KyroRadioCustomSources.shared.revision)
        // Keep the task on an actual list row even when all shelves are empty;
        // a Lazy List must not wait for a results row to start the load.
        Color.clear.frame(height: 0)
            .listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear)
            .accessibilityHidden(true)
            .task(id: key) { await load(key) }
        ForEach(preferences.layout.visible) { shelf in
            if shelf == .favoriteGenres, preferences.layout.personalized, resultIsValid(for: key) {
                KyroRadioFavoriteGenreShelf(genres: result.genres, open: open)
            } else if resultIsValid(for: key), let items = result.shelves[shelf] {
                let stations = items.filter { !preferences.dismissed.contains($0.id) }
                if !stations.isEmpty {
                    KyroRadioStationShelf(title: shelf.title, caption: shelf == .because ? result.anchorTitle : nil,
                                          stations: stations, dismiss: { preferences.dismiss($0.id) })
                }
            }
        }
    }

    private func resultIsValid(for key: LoadKey) -> Bool {
        guard let lastKey else { return false }
        return lastKey.query == key.query && lastKey.layout.personalized == key.layout.personalized
            && lastKey.musicRevision == key.musicRevision && lastKey.catalog == key.catalog
            && lastKey.statisticsReset == key.statisticsReset
            && lastKey.customRevision == key.customRevision
    }

    private func load(_ key: LoadKey) async {
        guard !key.layout.visible.isEmpty else { return }
        if !resultIsValid(for: key) { result = .init() }
        let showsStations = key.layout.visible.contains { $0 == .newStations || (key.layout.personalized && $0 != .favoriteGenres) }
        let cached = showsStations ? await KyroRadioBrowserClient.shared.recommendationPool(key.query, cachedOnly: true) : []
        let measured = try? await KyroRadioActivityRecorder.shared.report(.all)
        let recent = KyroRadioPersonalizationInputs.recent
        let favorites = library.favorites.map(\.station)
        let taste = KyroRadioTaste(report: measured, favorites: favorites, recent: recent)
        guard !Task.isCancelled else { return }
        if !resultIsValid(for: key) || result.shelves.values.allSatisfy(\.isEmpty) {
            let cachedIPTV = showsStations
                ? KyroRadioPersonalizationInputs.cachedIPTV(for: key.layout.personalized ? taste.genres : []) : []
            result = rank(cached + cachedIPTV, taste: taste, layout: key.layout)
            lastKey = key
        }

        async let directory = showsStations
            ? KyroRadioBrowserClient.shared.recommendationPool(key.query, cachedOnly: false) : []
        let iptvFavorites = await music.favoriteStations()
        let updatedTaste = KyroRadioTaste(report: measured, favorites: favorites + iptvFavorites, recent: recent)
        let iptv = showsStations
            ? await KyroRadioPersonalizationInputs.iptvCandidates(for: key.layout.personalized ? updatedTaste.genres : []) : []
        let fresh = await directory
        guard !Task.isCancelled else { return }
        result = rank((fresh.isEmpty ? cached : fresh) + iptv, taste: updatedTaste, layout: key.layout)
        lastKey = key
    }

    private func rank(_ candidates: [KyroRadioStation], taste: KyroRadioTaste,
                      layout: KyroRadioDiscoverLayout) -> KyroRadioPersonalization.Result {
        KyroRadioPersonalization.rank(candidates + KyroRadioCustomSources.shared.stations, taste: taste, dismissed: Set(preferences.dismissed), layout: layout)
    }
}

struct KyroRadioFavoriteGenreShelf: View {
    let genres: [KyroRadioGenre]
    let open: (KyroRadioShelfLink) -> Void

    var body: some View {
        if !genres.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                KyroAudioShelfHeader(title: "Favorite Genres")
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(genres) { genre in
                            Button { open(.genre(genre)) } label: {
                                Text(genre.title).font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 12).frame(minHeight: 44)
                                    .background(KyroModernStyle.card(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .scrollIndicators(.hidden)
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        }
    }
}

struct KyroRadioLibraryPersonalization: View {
    let section: KyroRadioLibrarySection
    let report: KyroRadioActivityReport?
    let iptvFavorites: [KyroRadioStation]
    let open: (KyroRadioShelfLink) -> Void
    @State private var resolved: [KyroRadioStation] = []
    private let library = KyroRadioLibrary.shared

    var body: some View {
        switch section {
        case .favoriteGenres:
            let taste = KyroRadioTaste(report: report, favorites: library.favorites.map(\.station) + iptvFavorites,
                                     recent: KyroRadioPersonalizationInputs.recent)
            KyroRadioFavoriteGenreShelf(genres: Array(taste.genres.prefix(6)), open: open)
        case .mostListened:
            let ranks = report?.stations.prefix(20) ?? []
            let ids = ranks.map(\.id)
            let known = Dictionary((library.history + library.favorites).map { ($0.id, $0.station) }
                                   + resolved.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let stations = ranks.compactMap { rank -> KyroRadioStation? in
                if let station = known[rank.id] { return station }
                // A public directory record can outlast the station history.
                // Resolve on an explicit play, never send ranked IDs on entry.
                guard UUID(uuidString: rank.id) != nil else { return nil }
                return KyroRadioStation(id: rank.id, name: rank.title, streamURL: nil)
            }
            Group {
                if !stations.isEmpty {
                    KyroRadioStationShelf(title: section.title, stations: Array(stations.prefix(8)),
                                          seeAll: { open(.statistics) })
                } else {
                    Color.clear.frame(height: 0).listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
                        .listRowBackground(Color.clear).accessibilityHidden(true)
                }
            }
            .task(id: Resolution(ids: ids, catalog: LiveTVService.shared.channelCatalogRevision,
                                 music: KyroIPTVMusicLibrary.shared.revision)) {
                let stations = await KyroRadioPersonalizationInputs.resolveIPTV(ids.filter { UUID(uuidString: $0) == nil })
                if !Task.isCancelled { resolved = stations }
            }
        case .statistics:
            if let report, report.seconds > 0 {
                Button { open(.statistics) } label: { Label(section.title, systemImage: "chart.bar.xaxis") }
                    .listRowBackground(Color.clear)
            }
        default: EmptyView()
        }
    }

    private struct Resolution: Equatable { let ids: [String]; let catalog: Int; let music: Int }
}

struct KyroRadioDiscoverSettingsSection: View {
    private let store = KyroRadioDiscoverPreferences.shared

    var body: some View {
        Section {
            NavigationLink("Customize Discover") { KyroRadioDiscoverLayoutPage() }
        } header: { Text("Discover") } footer: {
            Text("Recommendations are ranked on this device. Dismiss stations from their menus.")
        }
        .kyroSettingsRowSurface()
    }
}

private struct KyroRadioDiscoverLayoutPage: View {
    private let store = KyroRadioDiscoverPreferences.shared

    var body: some View {
        Form {
            Section {
                Toggle("Personalized Recommendations", isOn: Binding(get: { store.layout.personalized },
                       set: { value in store.update { $0.personalized = value } }))
            } footer: {
                Text("Uses local listening time, favorites, and recent stations. Turning this off keeps Discover New Stations.")
            }
            Section("Shelves") {
                ForEach(Array(store.layout.order.enumerated()), id: \.element) { index, section in
                    HStack {
                        Toggle(section.title, isOn: Binding(get: { !store.layout.hidden.contains(section) }, set: { show in
                            store.update { if show { $0.hidden.remove(section) } else { $0.hidden.insert(section) } }
                        }))
                        move(section, by: -1, symbol: "chevron.up").disabled(index == 0)
                        move(section, by: 1, symbol: "chevron.down").disabled(index == store.layout.order.count - 1)
                    }
                }
                Button("Reset Discover Layout") { store.update { $0 = .init() } }
                Button("Show Dismissed Stations Again") { store.clearDismissals() }.disabled(store.dismissed.isEmpty)
            }
        }
        .scrollContentBackground(.hidden)
        .background(SettingsBackdrop())
        .navigationTitle("Customize Discover")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func move(_ section: KyroRadioDiscoverSection, by offset: Int, symbol: String) -> some View {
        Button { store.update { $0.move(section, by: offset) } } label: { Image(systemName: symbol).padding(6) }
            .buttonStyle(.borderless)
            .accessibilityLabel("Move \(section.title) \(offset < 0 ? "up" : "down")")
    }
}
#endif
