#if os(iOS)
import AppIntents

protocol KyroShortcutEntity: AppEntity where ID == String {
    var name: String { get }
    var detail: String { get }
    @MainActor static func choices(matching query: String, limit: Int) async -> [Self]
}

extension KyroShortcutEntity {
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(detail)")
    }

    static func matches(_ query: String, _ title: String, _ detail: String = "") -> Bool {
        query.isEmpty || title.localizedStandardContains(query) || detail.localizedStandardContains(query)
    }
}

@MainActor
private enum KyroShortcutEntityQueries {
    static func entities<Item: KyroShortcutEntity>(_ type: Item.Type, for identifiers: [String]) async -> [Item] {
        guard !identifiers.isEmpty else { return [] }
        let choices = await available(type, query: "", limit: .max)
        let byID = Dictionary(choices.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return identifiers.prefix(40).compactMap { byID[$0] }
    }

    static func entities<Item: KyroShortcutEntity>(_ type: Item.Type, matching string: String) async -> [Item] {
        await available(type, query: String(string.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100)), limit: 40)
    }

    static func suggestions<Item: KyroShortcutEntity>(_ type: Item.Type) async -> [Item] {
        await available(type, query: "", limit: 20)
    }

    private static func available<Item: KyroShortcutEntity>(_ type: Item.Type, query: String, limit: Int) async -> [Item] {
        let inbox = KyroShortcutInbox.shared
        guard inbox.canExposeChoices, let scope = inbox.scope else { return [] }
        let items = await Item.choices(matching: query, limit: limit)
        guard !Task.isCancelled, inbox.canExposeChoices, scope == inbox.scope else { return [] }
        return items
    }
}

// The App Intents metadata exporter requires concrete query records. Keep
// these four wrappers non-generic and share authorization and matching above.
struct KyroSubscribedPodcastQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [KyroSubscribedPodcastEntity] {
        await KyroShortcutEntityQueries.entities(KyroSubscribedPodcastEntity.self, for: identifiers)
    }
    func entities(matching string: String) async throws -> [KyroSubscribedPodcastEntity] {
        await KyroShortcutEntityQueries.entities(KyroSubscribedPodcastEntity.self, matching: string)
    }
    func suggestedEntities() async throws -> [KyroSubscribedPodcastEntity] {
        await KyroShortcutEntityQueries.suggestions(KyroSubscribedPodcastEntity.self)
    }
}

struct KyroPodcastEpisodeQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [KyroPodcastEpisodeEntity] {
        await KyroShortcutEntityQueries.entities(KyroPodcastEpisodeEntity.self, for: identifiers)
    }
    func entities(matching string: String) async throws -> [KyroPodcastEpisodeEntity] {
        await KyroShortcutEntityQueries.entities(KyroPodcastEpisodeEntity.self, matching: string)
    }
    func suggestedEntities() async throws -> [KyroPodcastEpisodeEntity] {
        await KyroShortcutEntityQueries.suggestions(KyroPodcastEpisodeEntity.self)
    }
}

struct KyroRadioStationQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [KyroRadioStationEntity] {
        await KyroShortcutEntityQueries.entities(KyroRadioStationEntity.self, for: identifiers)
    }
    func entities(matching string: String) async throws -> [KyroRadioStationEntity] {
        await KyroShortcutEntityQueries.entities(KyroRadioStationEntity.self, matching: string)
    }
    func suggestedEntities() async throws -> [KyroRadioStationEntity] {
        await KyroShortcutEntityQueries.suggestions(KyroRadioStationEntity.self)
    }
}

struct KyroFavoriteChannelQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [KyroFavoriteChannelEntity] {
        await KyroShortcutEntityQueries.entities(KyroFavoriteChannelEntity.self, for: identifiers)
    }
    func entities(matching string: String) async throws -> [KyroFavoriteChannelEntity] {
        await KyroShortcutEntityQueries.entities(KyroFavoriteChannelEntity.self, matching: string)
    }
    func suggestedEntities() async throws -> [KyroFavoriteChannelEntity] {
        await KyroShortcutEntityQueries.suggestions(KyroFavoriteChannelEntity.self)
    }
}

struct KyroSubscribedPodcastEntity: KyroShortcutEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Subscribed Podcast")
    static let defaultQuery = KyroSubscribedPodcastQuery()
    let id: String
    let name: String
    let detail: String

    @MainActor static func choices(matching query: String, limit: Int) async -> [Self] {
        KyroShortcutMedia.podcasts().lazy.filter { matches(query, $0.title, $0.publisher) }.prefix(limit).compactMap {
            guard let id = KyroShortcutMedia.id("show", $0.id) else { return nil }
            return Self(id: id, name: String($0.title.prefix(140)), detail: String($0.publisher.prefix(120)))
        }
    }
}

struct KyroPodcastEpisodeEntity: KyroShortcutEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Podcast Episode")
    static let defaultQuery = KyroPodcastEpisodeQuery()
    let id: String
    let name: String
    let detail: String

    @MainActor static func choices(matching query: String, limit: Int) async -> [Self] {
        KyroShortcutMedia.episodes().lazy.filter { matches(query, $0.episode.title, $0.showTitle) }.prefix(limit).compactMap {
            guard let id = KyroShortcutMedia.id("episode", $0.id) else { return nil }
            return Self(id: id, name: String($0.episode.title.prefix(140)), detail: String($0.showTitle.prefix(120)))
        }
    }
}

struct KyroRadioStationEntity: KyroShortcutEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Favorite or Recent Radio Station")
    static let defaultQuery = KyroRadioStationQuery()
    let id: String
    let name: String
    let detail: String

    @MainActor static func choices(matching query: String, limit: Int) async -> [Self] {
        let rows = await KyroShortcutMedia.radio()
        let favorites = Set(rows.favorites.map(\.id))
        var seen = Set<String>()
        var result: [Self] = []
        for station in rows.favorites + rows.recent where seen.insert(station.id).inserted {
            let name = KyroRadioStationPresentation.title(station)
            let source = KyroRadioStationPresentation.source(station)
            let group = favorites.contains(station.id) ? "Favorite" : "Recently played"
            let detail = "\(source) · \(group)"
            guard matches(query, name, detail), let id = KyroShortcutMedia.id("station", station.id) else { continue }
            result.append(.init(id: id, name: String(name.prefix(140)), detail: String(detail.prefix(120))))
            if result.count >= limit { break }
        }
        return result
    }
}

struct KyroFavoriteChannelEntity: KyroShortcutEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Favorite Live TV Channel")
    static let defaultQuery = KyroFavoriteChannelQuery()
    let id: String
    let name: String
    let detail: String

    @MainActor static func choices(matching query: String, limit: Int) async -> [Self] {
        let channels = await KyroShortcutMedia.liveFavorites()
        return channels.lazy.filter { matches(query, $0.name) }.prefix(limit).compactMap {
            guard let id = KyroShortcutMedia.id("channel", $0.id) else { return nil }
            return Self(id: id, name: String($0.name.prefix(140)), detail: "Live TV favorite")
        }
    }
}
#endif
