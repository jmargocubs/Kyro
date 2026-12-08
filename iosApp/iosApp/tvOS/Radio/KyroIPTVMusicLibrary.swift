#if os(tvOS) || KYRO_STANDALONE_TESTS
import Foundation

// Marquee Experimental 4: IPTV music in Radio on Apple TV.
//
// The iPhone (kyro/ios a0bca123, KyroIPTVMusic.swift) reads an SQLite channel index. The Apple TV
// keeps each provider's catalog in memory instead, so Radio builds a compact music index from that
// array once per catalog revision, off the main actor, and keeps only music channels: ID, name,
// category, logo and guide ID. Stream addresses (which can carry provider credentials) are read
// from Live TV at play time and never stored by Radio.

// MARK: - History

/// A played IPTV music channel: a reference by channel ID, never its stream address.
struct KyroIPTVHistoryEntry: Codable, Equatable, Identifiable, Sendable {
    let channelID: String
    let providerID: UUID
    let name: String
    let providerName: String
    let category: String
    let collection: KyroMusicCollection
    let logo: URL?
    let guideID: String?
    var date: Date
    var id: String { channelID }

    static let key = "kyrox.radio.iptvHistory.v1"
    static let limit = 50

    /// Logos are kept only when the address carries no query or credentials.
    static func safeLogo(_ url: URL?) -> URL? {
        guard let url, url.query == nil, url.user == nil, url.password == nil,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    /// A station without an address; playing it resolves the channel against the catalog.
    var station: KyroRadioStation {
        var station = KyroRadioStation(id: channelID, name: name, streamURL: nil, favicon: logo,
                                       tags: category.isEmpty ? [] : [category])
        station.iptv = KyroIPTVStationSource(providerID: providerID, providerName: providerName, channelID: channelID,
                                             collection: collection, category: category, guideID: guideID)
        return station
    }
}

// MARK: - Index

/// One music channel, without its stream address.
struct KyroTVMusicChannel: Equatable, Hashable, Sendable {
    let id: String
    let name: String
    let category: String
    let collection: KyroMusicCollection
    let logo: URL?
    let guideID: String?
}

/// The input the indexer reads from one Live TV channel. A plain value so the indexer can be
/// host-tested without Live TV.
struct KyroTVMusicCatalogEntry: Sendable {
    let id: String
    let name: String
    let category: String
    let logo: URL?
    let guideID: String?
}

/// One provider's music channels, grouped by collection, in catalog order.
struct KyroTVMusicIndex: Equatable, Sendable {
    let providerID: UUID
    let providerName: String
    let signature: String
    let channels: [KyroMusicCollection: [KyroTVMusicChannel]]
    /// Experimental 11: channels the rules left out whose name or category names music
    /// (`KyroMusicClassifier.isPossibleMusic`). Offered only in search, labelled apart; never in a
    /// collection, Home or counts. Bounded by `KyroTVMusicIndexer.possibleLimit`.
    var possible: [KyroTVMusicChannel] = []

    func channels(in collection: KyroMusicCollection) -> [KyroTVMusicChannel] { channels[collection] ?? [] }
    func count(_ collection: KyroMusicCollection) -> Int { channels[collection]?.count ?? 0 }
    var total: Int { channels.values.reduce(0) { $0 + $1.count } }
    /// Every classified channel, in collection order then catalog order: what search reads.
    var allChannels: [KyroTVMusicChannel] { KyroMusicCollection.allCases.flatMap { channels(in: $0) } }
}

enum KyroTVMusicIndexer {
    /// Classifies every channel once. About 27,000 names take a few tens of milliseconds; callers
    /// run it detached. Hidden Live TV categories are left out, as on iPhone.
    static func build(providerID: UUID, providerName: String, signature: String, entries: [KyroTVMusicCatalogEntry],
                      preferences: KyroIPTVMusicPreferences, hidden: Set<String>) -> KyroTVMusicIndex {
        var grouped: [KyroMusicCollection: [KyroTVMusicChannel]] = [:]
        var possible: [KyroTVMusicChannel] = []
        var seen = Set<String>()
        for entry in entries where !hidden.contains(entry.category) && seen.insert(entry.id).inserted {
            let logo = KyroIPTVHistoryEntry.safeLogo(entry.logo)
            guard let collection = KyroMusicClassifier.catalogCollection(channelID: entry.id, name: entry.name,
                                                                          category: entry.category, preferences: preferences)
            else {
                // A listener's exclusion is final; otherwise a channel that names music is kept for search.
                if preferences.channelOverrides[entry.id] != .excluded,
                   preferences.categoryAssignments[entry.category] != .excluded,
                   possible.count < possibleLimit,
                   KyroMusicClassifier.isPossibleMusic(name: entry.name, category: entry.category) {
                    possible.append(.init(id: entry.id, name: entry.name, category: entry.category, collection: .otherMusic,
                                          logo: logo, guideID: entry.guideID))
                }
                continue
            }
            grouped[collection, default: []].append(.init(id: entry.id, name: entry.name, category: entry.category,
                                                          collection: collection, logo: logo, guideID: entry.guideID))
        }
        return KyroTVMusicIndex(providerID: providerID, providerName: providerName, signature: signature, channels: grouped,
                                possible: possible)
    }

    /// Possible music channels kept per provider for search.
    static let possibleLimit = 5_000

    /// Names that match `term`, best match first (`KyroRadioSearch`), then catalog order. Used by a
    /// collection page's filter.
    static func search(_ term: String, in channels: [KyroTVMusicChannel], limit: Int) -> [KyroTVMusicChannel] {
        Array(KyroRadioSearch.rank(channels, query: KyroRadioSearchQuery(term), name: \.name).map(\.item).prefix(limit))
    }

    /// Both tiers of one search across provider indexes, best match first within each, classified
    /// stations ahead of possible ones. `extra` adds search words for a channel (SiriusXM genres).
    static func searchAll(_ query: KyroRadioSearchQuery, indexes: [KyroTVMusicIndex],
                          extra: (KyroTVMusicChannel) -> [String] = { _ in [] })
        -> (classified: [(KyroTVMusicChannel, UUID)], possible: [(KyroTVMusicChannel, UUID)]) {
        func ranked(_ pick: (KyroTVMusicIndex) -> [KyroTVMusicChannel]) -> [(KyroTVMusicChannel, UUID)] {
            let all = indexes.flatMap { index in pick(index).map { ($0, index.providerID) } }
            return KyroRadioSearch.rank(all, query: query, name: { $0.0.name },
                                        metadata: { [$0.0.category] + extra($0.0) }).map(\.item)
        }
        return (ranked(\.allChannels), ranked(\.possible))
    }

    /// Experimental 11: every channel that matches, by name first and then by its category or the
    /// given extra words (a SiriusXM channel's genres). Experimental 10 matched names only, by
    /// plain substring, and stopped at 40 across every provider.
    static func rank(_ query: KyroRadioSearchQuery, in channels: [KyroTVMusicChannel],
                     extra: (KyroTVMusicChannel) -> [String] = { _ in [] }) -> [KyroTVMusicChannel] {
        KyroRadioSearch.rank(channels, query: query, name: \.name, metadata: { [$0.category] + extra($0) }).map(\.item)
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
#endif

#if os(tvOS)
import Observation

// MARK: - Library

@MainActor @Observable
final class KyroIPTVMusicLibrary: KyroRadioExternalStations {
    static let shared = KyroIPTVMusicLibrary()

    private(set) var preferences: KyroIPTVMusicPreferences
    private(set) var history: [KyroIPTVHistoryEntry]
    /// One index per configured provider, including excluded ones (Manage lists them).
    private(set) var indexes: [KyroTVMusicIndex] = []
    private(set) var isBuilding = false
    /// Increases when the listener changes music settings, so open pages reload.
    private(set) var revision = 0
    private static let favoriteMetadataKey = "kyrox.radio.iptvFavoriteMetadata.v1"
    private var favoriteMetadata: [String: KyroRadioSavedStation] = [:]
    @ObservationIgnored private var builtSignatures: [UUID: String] = [:]
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        preferences = KyroIPTVMusicPreferences.load(from: defaults)
        history = defaults.data(forKey: KyroIPTVHistoryEntry.key)
            .flatMap { try? JSONDecoder().decode([KyroIPTVHistoryEntry].self, from: $0) } ?? []
        loadFavoriteMetadata()
        KyroRadioLibrary.shared.external = self
    }

    private var service: LiveTVService { .shared }

    /// Indexes Radio uses: music on, provider not excluded, provider still configured.
    var activeIndexes: [KyroTVMusicIndex] {
        guard preferences.enabled else { return [] }
        let configured = Set(service.providers.map(\.id))
        return indexes.filter { configured.contains($0.providerID) && !preferences.excludedProviders.contains($0.providerID) }
    }

    var availableCollections: [KyroMusicCollection] {
        KyroMusicCollection.allCases.filter { count($0) > 0 }
    }

    func count(_ collection: KyroMusicCollection) -> Int {
        activeIndexes.reduce(0) { $0 + $1.count(collection) }
    }

    func providerNames(_ collection: KyroMusicCollection) -> [String] {
        activeIndexes.filter { $0.count(collection) > 0 }.map(\.providerName)
    }

    // MARK: Index refresh

    /// Rebuilds a provider's index only when its catalog, hidden categories or Radio's music
    /// settings changed. Concurrent callers share one refresh.
    func refresh() async {
        if let refreshTask { return await refreshTask.value }
        let task = Task<Void, Never> { [weak self] in await self?.rebuild() }
        refreshTask = task
        await task.value
        refreshTask = nil
    }

    private func rebuild() async {
        let providers = service.providers
        guard !providers.isEmpty else {
            if !indexes.isEmpty { indexes = [] }
            return
        }
        let prefs = preferences
        var next: [KyroTVMusicIndex] = []
        for provider in providers {
            let hidden = LiveTVCategoryPreferences.load(providerID: provider.id).hidden
            guard let channels = await service.radioCatalog(providerID: provider.id), !Task.isCancelled else { continue }
            let signature = [String(service.channelCatalogRevision), String(channels.count), String(revision),
                             hidden.sorted().joined(separator: ",")].joined(separator: "|")
            if builtSignatures[provider.id] == signature, let current = indexes.first(where: { $0.providerID == provider.id }) {
                next.append(current)
                continue
            }
            isBuilding = true
            let id = provider.id, name = provider.name
            let index = await Task.detached(priority: .utility) {
                let entries = channels.map {
                    KyroTVMusicCatalogEntry(id: $0.id, name: $0.name, category: $0.category, logo: $0.logoURL, guideID: $0.guideID)
                }
                return KyroTVMusicIndexer.build(providerID: id, providerName: name, signature: signature, entries: entries,
                                                preferences: prefs, hidden: hidden)
            }.value
            guard !Task.isCancelled else { isBuilding = false; return }
            builtSignatures[provider.id] = signature
            next.append(index)
        }
        isBuilding = false
        if next != indexes { indexes = next }
    }

    // MARK: Stations

    static func providerID(of channelID: String) -> UUID? { KyroRadioStation.iptvProviderID(for: channelID) }

    func providerName(_ providerID: UUID) -> String {
        indexes.first { $0.providerID == providerID }?.providerName
            ?? service.providers.first { $0.id == providerID }?.name ?? "IPTV"
    }

    /// A station without an address. Playing it resolves the channel (`resolvePlayback`).
    func station(_ channel: KyroTVMusicChannel, providerID: UUID) -> KyroRadioStation {
        var station = KyroRadioStation(id: channel.id, name: channel.name, streamURL: nil, favicon: channel.logo,
                                       tags: channel.category.isEmpty ? [] : [channel.category])
        station.iptv = KyroIPTVStationSource(providerID: providerID, providerName: providerName(providerID),
                                             channelID: channel.id, collection: channel.collection,
                                             category: channel.category, guideID: channel.guideID)
        return station
    }

    /// A page of a collection's stations across providers, optionally filtered by name.
    func stations(in collection: KyroMusicCollection, matching query: String = "", limit: Int) -> [KyroRadioStation] {
        var result: [KyroRadioStation] = []
        for index in activeIndexes {
            let channels = index.channels(in: collection)
            let picked = query.isEmpty ? Array(channels.prefix(limit - result.count))
                : KyroTVMusicIndexer.search(query, in: channels, limit: limit - result.count)
            result += picked.map { station($0, providerID: index.providerID) }
            if result.count >= limit { break }
        }
        return result
    }

    /// Experimental 11: IPTV music across every enabled provider and collection, ranked
    /// (`KyroRadioSearch`), with full counts. SiriusXM channels the public directory identifies
    /// also match on its genres and description ("holiday"), when the directory is already loaded.
    /// Possible music channels come back separately.
    func search(_ term: String, limit: Int, siriusXMDirectory: [KyroXMPlaylist.Channel]? = nil)
        -> (classified: KyroRadioSearchPage<KyroRadioStation>, possible: KyroRadioSearchPage<KyroRadioStation>) {
        let query = KyroRadioSearchQuery(term)
        let found = KyroTVMusicIndexer.searchAll(query, indexes: activeIndexes, extra: { channel in
            guard channel.collection == .siriusXM, let directory = siriusXMDirectory else { return [] }
            return KyroXMPlaylist.searchMetadata(name: channel.name, guideID: channel.guideID, directory: directory)
        })
        func page(_ items: [(KyroTVMusicChannel, UUID)]) -> KyroRadioSearchPage<KyroRadioStation> {
            KyroRadioSearchPage(items: items.prefix(limit).map { station($0.0, providerID: $0.1) }, total: items.count)
        }
        return (page(found.classified), page(found.possible))
    }

    /// Whether any active provider has SiriusXM channels (search then reads the directory).
    var hasSiriusXM: Bool { count(.siriusXM) > 0 }

    /// The playable station for a saved channel: the catalog's current address, with the
    /// provider's HLS variant as a fallback. Nil when the channel is gone, isn't music any more,
    /// or its provider needs a refresh before it can play.
    func resolvePlayback(channelID: String) async -> KyroRadioStation? {
        guard let providerID = Self.providerID(of: channelID) else { return nil }
        if service.radioChannel(id: channelID) == nil { _ = await service.radioCatalog(providerID: providerID) }
        guard let channel = service.radioChannel(id: channelID), service.radioChannelIsPlayable(channel),
              let collection = playableCollection(channelID: channel.id, name: channel.name, category: channel.category)
        else { return nil }
        let options = service.radioStreamOptions(providerID: providerID)
        let candidates = KyroIPTVAudioRoute.candidates(for: channel.streamURL, isXtream: options.isXtream,
                                                       allowedFormats: options.formats)
        guard let original = candidates.first else { return nil }
        var station = KyroRadioStation(id: channel.id, name: channel.name, streamURL: original,
                                       resolvedURL: candidates.count > 1 ? candidates.last : nil,
                                       favicon: KyroIPTVHistoryEntry.safeLogo(channel.logoURL),
                                       tags: channel.category.isEmpty ? [] : [channel.category],
                                       isHLS: original.pathExtension.lowercased() == "m3u8")
        station.iptv = KyroIPTVStationSource(providerID: providerID, providerName: providerName(providerID),
                                             channelID: channel.id, collection: collection,
                                             category: channel.category, guideID: channel.guideID)
        return station
    }

    /// The collection a channel plays under: its classified collection, or Other Music for a
    /// possible music channel chosen from search (Experimental 11). Nil for anything else, and
    /// for a channel or category the listener excluded.
    private func playableCollection(channelID: String, name: String, category: String) -> KyroMusicCollection? {
        if let collection = KyroMusicClassifier.catalogCollection(channelID: channelID, name: name, category: category,
                                                                  preferences: preferences) {
            return collection
        }
        guard preferences.channelOverrides[channelID] != .excluded, preferences.categoryAssignments[category] != .excluded,
              KyroMusicClassifier.isPossibleMusic(name: name, category: category) else { return nil }
        return .otherMusic
    }

    /// The Live TV channel behind a station, for its guide entry.
    func liveChannel(for station: KyroRadioStation) -> LiveTVChannel? {
        guard let source = station.iptv else { return nil }
        return service.radioChannel(id: source.channelID)
    }

    // MARK: KyroRadioExternalStations

    func isFavorite(_ id: String) -> Bool { service.favoriteChannelIDs.contains(id) }

    func toggleFavorite(_ station: KyroRadioStation) {
        guard let source = station.iptv else { return }
        service.toggleRadioFavorite(channelID: source.channelID)
        if isFavorite(source.channelID), let safe = KyroUnifiedRadioFavorites.metadata(for: station) {
            favoriteMetadata[source.channelID] = .init(station: safe, date: .now)
        } else {
            favoriteMetadata.removeValue(forKey: source.channelID)
        }
        saveFavoriteMetadata()
    }

    func recordPlay(_ station: KyroRadioStation) {
        guard let source = station.iptv else { return }
        history.removeAll { $0.channelID == source.channelID }
        history.insert(KyroIPTVHistoryEntry(channelID: source.channelID, providerID: source.providerID, name: station.name,
                                            providerName: source.providerName, category: source.category,
                                            collection: source.collection, logo: KyroIPTVHistoryEntry.safeLogo(station.favicon),
                                            guideID: source.guideID, date: .now), at: 0)
        if history.count > KyroIPTVHistoryEntry.limit { history.removeLast(history.count - KyroIPTVHistoryEntry.limit) }
        saveHistory()
    }

    /// Internet Radio and IPTV music, most recent first.
    var combinedRecentStations: [KyroRadioStation] {
        let radio = KyroRadioLibrary.shared.history.map { ($0.station, $0.date) }
        let iptv = history.map { ($0.station, $0.date) }
        var seen = Set<String>()
        return (radio + iptv).sorted { $0.1 > $1.1 }.map(\.0).filter { seen.insert($0.id).inserted }
    }

    func removeFromHistory(_ id: String) { history.removeAll { $0.channelID == id }; saveHistory() }

    func clearHistory() {
        history = []
        saveHistory()
    }

    private func saveHistory() {
        if let data = try? JSONEncoder().encode(history) { defaults.set(data, forKey: KyroIPTVHistoryEntry.key) }
    }

    /// Radio Browser, custom and IPTV favorites, newest first. IPTV favorites come from Live TV's
    /// favorite store; a channel Live TV starred but Radio never saw is described from the index.
    var unifiedFavorites: [KyroRadioSavedStation] {
        let ids = service.favoriteChannelIDs.filter { preferences.channelOverrides[$0] != .excluded }
        var known = Array(favoriteMetadata.values)
        let missing = ids.filter { favoriteMetadata[$0] == nil }
        if !missing.isEmpty {
            for index in indexes {
                for collection in KyroMusicCollection.allCases {
                    for channel in index.channels(in: collection) where missing.contains(channel.id) {
                        known.append(.init(station: station(channel, providerID: index.providerID), date: .distantPast))
                    }
                }
            }
        }
        return KyroUnifiedRadioFavorites.entries(local: KyroRadioLibrary.shared.favorites, externalIDs: ids, metadata: known)
    }

    private func loadFavoriteMetadata() {
        let saved = defaults.data(forKey: Self.favoriteMetadataKey)
            .flatMap { try? JSONDecoder().decode([KyroRadioSavedStation].self, from: $0) } ?? []
        favoriteMetadata = Dictionary(saved.compactMap { entry -> (String, KyroRadioSavedStation)? in
            guard let safe = KyroUnifiedRadioFavorites.metadata(for: entry.station) else { return nil }
            return (entry.id, .init(station: safe, date: entry.date))
        }, uniquingKeysWith: { first, _ in first })
    }

    private func saveFavoriteMetadata() {
        if let data = try? JSONEncoder().encode(favoriteMetadata.values.sorted { $0.id < $1.id }) {
            defaults.set(data, forKey: Self.favoriteMetadataKey)
        }
    }

    // MARK: Settings

    private func update(_ change: (inout KyroIPTVMusicPreferences) -> Void) {
        var next = preferences
        change(&next)
        guard next != preferences else { return }
        preferences = next
        preferences.save(to: defaults)
        revision &+= 1
        builtSignatures = [:]
    }

    func setEnabled(_ enabled: Bool) { update { $0.enabled = enabled } }

    func setProvider(_ providerID: UUID, included: Bool) {
        update { if included { $0.excludedProviders.remove(providerID) } else { $0.excludedProviders.insert(providerID) } }
    }
}
#endif
