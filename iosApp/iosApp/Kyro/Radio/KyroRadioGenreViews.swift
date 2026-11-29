#if os(iOS)
import Observation
import SwiftUI

// Build 156: genre browsing across Radio sources. Internet Radio comes from
// Radio Browser by tag (cached by the client, paged); IPTV music comes from
// bounded name-index searches and the provider's own music categories, run
// only when a genre page opens and kept in memory for the catalog revision.

/// Genre chips in Discover.
struct KyroRadioGenreChips: View {
    let open: (KyroRadioShelfLink) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Browse by Genre").font(.headline).padding(.horizontal, SiloTheme.padding)
                .accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(KyroRadioGenre.allCases) { genre in
                        Button { open(.genre(genre)) } label: {
                            HStack(spacing: 5) {
                                Image(systemName: genre.symbol)
                                Text(genre.title).lineLimit(1)
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(KyroTheme.textSecondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background { KyroControlSurface(selected: false, cornerRadius: 20) }
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens \(genre.title) stations from every source")
                    }
                }
                .padding(.horizontal, SiloTheme.padding)
            }
        }
        .padding(.vertical, 4)
    }
}

/// IPTV music channels for one genre. Each search is bounded (60 rows per
/// term and category, at most 120 results) and runs on the indexed catalog.
@MainActor @Observable
final class KyroIPTVGenreSearch {
    private(set) var stations: [KyroRadioStation] = []
    private(set) var isLoading = false
    private let music = KyroIPTVMusicLibrary.shared

    static let rowsPerQuery = 60
    static let maxResults = 120
    /// Results by genre and catalog revision, so reopening a genre costs nothing.
    private static var cache: [String: [KyroRadioStation]] = [:]

    func load(_ genre: KyroRadioGenre) async {
        await music.refresh()
        let key = "\(genre.rawValue)|\(LiveTVService.shared.channelCatalogRevision)|\(music.revision)|\(music.activeIndexes.map(\.providerID))"
        if let cached = Self.cache[key] { stations = cached; return }
        isLoading = true
        defer { isLoading = false }
        var found: [KyroRadioStation] = []
        var seen = Set<String>()
        func take(_ channels: [LiveTVChannel]) {
            for channel in channels where found.count < Self.maxResults && seen.insert(channel.id).inserted {
                guard let collection = music.collection(of: channel),
                      let station = music.station(for: channel, collection: collection), genre.matches(station) else { continue }
                found.append(station)
            }
        }
        for index in music.activeIndexes {
            // Music categories whose own name is the genre ("Music Choice | Country").
            for category in index.categories where category.collection != nil && !category.isHidden
                && KyroRadioGenre.genres(in: category.name).contains(genre) {
                take(await LiveTVService.shared.channelPage(providerID: index.providerID, category: category.name,
                                                            limit: Self.rowsPerQuery))
                guard !Task.isCancelled else { return }
            }
            for term in genre.catalogSearchTerms {
                take(await LiveTVService.shared.channelPage(providerID: index.providerID, query: term, limit: Self.rowsPerQuery))
                guard !Task.isCancelled else { return }
            }
        }
        found.sort {
            let a = KyroRadioChannelNumber.number(for: $0), b = KyroRadioChannelNumber.number(for: $1)
            if $0.iptv?.collection != $1.iptv?.collection {
                return ($0.iptv?.collection.sortIndex ?? 0) < ($1.iptv?.collection.sortIndex ?? 0)
            }
            switch (a, b) {
            case let (x?, y?) where x != y: return x < y
            default: return KyroRadioStationPresentation.title($0).localizedCaseInsensitiveCompare(KyroRadioStationPresentation.title($1)) == .orderedAscending
            }
        }
        if Self.cache.count > 30 { Self.cache.removeAll() }
        Self.cache[key] = found
        stations = found
    }
}

private extension KyroMusicCollection {
    var sortIndex: Int { KyroMusicCollection.allCases.firstIndex(of: self) ?? 0 }
}

struct KyroRadioGenrePage: View {
    let genre: KyroRadioGenre
    @Environment(\.nowPlayingShelfCoversPushedPages) private var shelfCoversPushedPages
    @State private var source: KyroRadioGenreSource = .all
    @State private var worldwide = false
    @State private var directory = KyroRadioDiscoverModel()
    @State private var iptv = KyroIPTVGenreSearch()
    private let library = KyroRadioLibrary.shared
    private let music = KyroIPTVMusicLibrary.shared

    /// Custom sources appear only when their stations carry verified genres
    /// (from the provider's directory or the playlist's own genre field).
    private var sources: [KyroRadioGenreSource] {
        let custom = KyroRadioCustomSources.shared
        let withGenres = custom.sources.filter { source in
            source.enabled && (custom.stationsBySource[source.id] ?? []).contains { !$0.tags.isEmpty }
        }
        return [.all, .internetRadio] + withGenres.map { .custom($0.id, name: $0.name) } + music.availableCollections.map { .music($0) }
    }

    private var query: KyroRadioQuery {
        var query = worldwide ? KyroRadioQuery() : library.preferences.discoveryQuery
        query.tag = genre.radioBrowserTag
        return query
    }

    var body: some View {
        List {
            Section {
                if sources.count > 2 {
                    Picker("Source", selection: $source) {
                        ForEach(sources) { Text($0.title).tag($0) }
                    }
                }
                if source.includesInternetRadio, library.preferences.countryCode != nil {
                    Toggle("Internet Radio Worldwide", isOn: $worldwide)
                }
            } footer: {
                Text(footer)
            }
            .listRowBackground(Color.clear)

            if source == .all { KyroRadioCustomGenreResults(genre: genre) }
            if case .custom(let id, _) = source { KyroRadioCustomGenreResults(genre: genre, only: id) }
            if source.includesIPTV {
                let channels = iptv.stations.filter(source.accepts)
                if !channels.isEmpty || iptv.isLoading {
                    Section("Music Channels") {
                        if iptv.isLoading && channels.isEmpty { ProgressView().listRowBackground(Color.clear) }
                        ForEach(channels) { station in
                            KyroRadioStationRow(station: station)
                                .contextMenu { KyroIPTVChannelActions(station: station) }
                        }
                        .kyroRadioContext(genre.title, channels)
                    }
                } else if source != .all {
                    Text("No \(source.title) channels are labeled \(genre.title).").foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                }
            }
            if source.includesInternetRadio {
                let stations = directory.stations.filter(genre.matches)
                Section(worldwide || library.preferences.countryCode == nil ? "Internet Radio · Worldwide"
                        : "Internet Radio · \(library.preferences.regionTitle)") {
                    switch directory.phase {
                    case .idle, .loading: ProgressView().listRowBackground(Color.clear)
                    case .failed(let message):
                        Button("Retry") { directory.retry() }.listRowBackground(Color.clear)
                        Text(message).font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear)
                    case .loaded:
                        if stations.isEmpty && !directory.canLoadMore {
                            Text("No playable stations tagged \(genre.title).").foregroundStyle(.secondary).listRowBackground(Color.clear)
                        }
                        ForEach(stations) { station in KyroRadioStationRow(station: station) }
                            .kyroRadioContext(genre.title, stations)
                        if directory.canLoadMore {
                            Button(directory.isLoadingMore ? "Loading…" : "Load More Stations") { directory.loadMore() }
                                .disabled(directory.isLoadingMore)
                                .listRowBackground(Color.clear)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .siloPageBackground()
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !shelfCoversPushedPages { KyroRadioPageNowPlayingBar() }
        }
        .navigationTitle(genre.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .tint(KyroTheme.accentInk)
        .task(id: query) { directory.update(query) }
        .task(id: "\(LiveTVService.shared.channelCatalogRevision)|\(music.revision)") {
            if !music.availableCollections.isEmpty || music.isBuilding { await iptv.load(genre) }
        }
    }

    private var footer: String {
        "Genres come from Radio Browser tags and your IPTV provider’s channel names and categories. Stations without a genre label aren’t guessed into one."
    }
}
#endif
