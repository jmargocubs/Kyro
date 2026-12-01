#if os(iOS) || KYRO_PODCAST_HOST_TESTS
import Foundation

// Build 153: the Library-first page's personalized sections. Pure logic, so
// ranking and layout run in the host checks.

enum PodcastLibrarySection: String, CaseIterable, Codable, Identifiable, Sendable {
    case recent, mostListened
    var id: String { rawValue }
    var title: String {
        switch self {
        // Keep the persisted keys: they identify the compact and artwork slots.
        case .recent: "Most Listened Shows"
        case .mostListened: "Continue Listening"
        }
    }
}

/// Which personalized Library sections show, and in what order. Portable.
struct PodcastLibraryLayout: Codable, Equatable, Sendable {
    static let key = "kyro.podcasts.libraryLayout.v1"
    var order: [PodcastLibrarySection] = PodcastLibrarySection.allCases
    var hidden: Set<PodcastLibrarySection> = []

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = (try? c.decode([String].self, forKey: .order)) ?? []
        order = Self.normalized(raw.compactMap(PodcastLibrarySection.init(rawValue:)))
        hidden = Set(((try? c.decode([String].self, forKey: .hidden)) ?? []).compactMap(PodcastLibrarySection.init(rawValue:)))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(order.map(\.rawValue), forKey: .order)
        try c.encode(hidden.map(\.rawValue).sorted(), forKey: .hidden)
    }

    private enum CodingKeys: String, CodingKey { case order, hidden }

    /// Every section exactly once, unknown or missing ones appended in default order.
    static func normalized(_ order: [PodcastLibrarySection]) -> [PodcastLibrarySection] {
        var seen = Set<PodcastLibrarySection>()
        let kept = order.filter { seen.insert($0).inserted }
        return kept + PodcastLibrarySection.allCases.filter { !seen.contains($0) }
    }

    var visible: [PodcastLibrarySection] { order.filter { !hidden.contains($0) } }

    mutating func move(_ section: PodcastLibrarySection, by offset: Int) {
        guard let index = order.firstIndex(of: section) else { return }
        let target = min(max(0, index + offset), order.count - 1)
        guard target != index else { return }
        order.remove(at: index)
        order.insert(section, at: target)
    }

    static func load(from defaults: UserDefaults) -> Self {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self()
    }

    func save(to defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }

    /// Settings Backup entry `podcasts.libraryLayout`: order and visibility only.
    var backupValue: BackupValue {
        .record(["order": .string(order.map(\.rawValue).joined(separator: ",")),
                 "hideRecent": .bool(hidden.contains(.recent)),
                 "hideMostListened": .bool(hidden.contains(.mostListened))])
    }

    init?(backup value: BackupValue) {
        guard case .record(let fields) = value, case .string(let text)? = fields["order"] else { return nil }
        let sections = text.split(separator: ",").map(String.init)
        guard sections.allSatisfy({ PodcastLibrarySection(rawValue: $0) != nil }) else { return nil }
        self.init()
        order = Self.normalized(sections.compactMap(PodcastLibrarySection.init(rawValue:)))
        if case .bool(true)? = fields["hideRecent"] { hidden.insert(.recent) }
        if case .bool(true)? = fields["hideMostListened"] { hidden.insert(.mostListened) }
    }
}

enum PodcastLibraryShelves {
    static let recentLimit = 8
    static let mostListenedLimit = 5

    /// Fill spare grid slots with subscriptions, newest first. This only
    /// changes the display; unplayed shows never enter the listening ranking.
    static func compactShows(ranked: [String], subscriptions: [String]) -> [String] {
        let available = Set(subscriptions)
        var seen = Set<String>()
        var result: [String] = []
        for id in ranked + Array(subscriptions.reversed()) where available.contains(id) && seen.insert(id).inserted {
            result.append(id)
            if result.count == recentLimit { break }
        }
        return result
    }

    /// Shows from listening history, most recent first, each once. Only shows
    /// Kyro can open (`available`); nothing is invented.
    static func recent(history: [PodcastEntry], available: Set<String>, limit: Int = recentLimit) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for entry in history where available.contains(entry.episode.showID) {
            guard seen.insert(entry.episode.showID).inserted else { continue }
            result.append(entry.episode.showID)
            if result.count == limit { break }
        }
        return result
    }

    /// Ranked by measured listening time (Listening Statistics). When fewer
    /// than `limit` shows have measured time, shows with listening history
    /// fill the rest by how many of their episodes were played, then recency.
    /// A subscription with no listening is never included.
    static func mostListened(measured: [(id: String, seconds: Double)], history: [PodcastEntry],
                             available: Set<String>, limit: Int = mostListenedLimit) -> [String] {
        var result = measured.filter { $0.seconds >= 60 && available.contains($0.id) }
            .sorted { $0.seconds == $1.seconds ? $0.id < $1.id : $0.seconds > $1.seconds }
            .map(\.id)
        var unique = Set<String>()
        result = result.filter { unique.insert($0).inserted }
        guard result.count < limit else { return Array(result.prefix(limit)) }
        var counts: [String: Int] = [:]
        var firstSeen: [String: Int] = [:]
        for (index, entry) in history.enumerated() where available.contains(entry.episode.showID) {
            counts[entry.episode.showID, default: 0] += 1
            if firstSeen[entry.episode.showID] == nil { firstSeen[entry.episode.showID] = index }
        }
        let fallback = counts.keys.filter { !unique.contains($0) }.sorted {
            counts[$0] == counts[$1] ? firstSeen[$0, default: .max] < firstSeen[$1, default: .max] : counts[$0, default: 0] > counts[$1, default: 0]
        }
        return Array((result + fallback).prefix(limit))
    }

    /// New-episode counts per show from the same eligible list as New Releases.
    static func newCounts(_ eligible: [PodcastEntry]) -> [String: Int] {
        Dictionary(grouping: eligible, by: \.episode.showID).mapValues(\.count)
    }

    /// "Comedy · 695 Episodes" for a show header.
    static func headline(categories: [String]?, episodes: Int) -> String {
        let genre = PodcastCategory.from(categories ?? []).sorted { $0.rawValue < $1.rawValue }
        let named = (categories ?? []).first { name in PodcastCategory.from([name]).count == 1 }
        let category = named.flatMap { PodcastCategory.from([$0]).first?.title } ?? genre.first?.title
        let count = episodes > 0 ? "\(episodes) Episode" + (episodes == 1 ? "" : "s") : nil
        return [category, count].compactMap { $0 }.joined(separator: " · ")
    }
}
#endif

#if os(iOS) || KYRO_PODCAST_HOST_TESTS
extension PodcastLibraryShelves {
    /// More Like This: public candidates sharing a genre with the show, never
    /// a subscribed, dismissed or same show. Empty means the tab is hidden.
    static func related(pool: [PodcastRecommendationCandidate], show: PodcastShow, subscribed: [PodcastShow],
                        dismissed: Set<String>, limit: Int = 12) -> [PodcastRecommendationCandidate] {
        let genres = PodcastCategory.from(show.categories ?? [])
        guard !genres.isEmpty else { return [] }
        let feeds = Set((subscribed + [show]).flatMap { [$0.feed, $0.portableFeed].compactMap { $0 } }.map(PodcastRecommendationIdentity.feed))
        let aliases = Set((subscribed + [show]).compactMap { PodcastRecommendationIdentity.alias(title: $0.title, publisher: $0.publisher) })
        var seen = Set<String>()
        return Array(pool.filter { item in
            !item.categories.isDisjoint(with: genres) && !feeds.contains(item.feedKey)
                && (item.alias.map { !aliases.contains($0) } ?? true)
                && dismissed.isDisjoint(with: item.dismissalKeys) && seen.insert(item.id).inserted
        }.prefix(limit))
    }
}
#endif
