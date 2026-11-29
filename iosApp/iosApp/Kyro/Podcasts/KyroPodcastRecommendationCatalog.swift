#if os(iOS) || KYRO_PODCAST_HOST_TESTS
import Foundation

/// A public, region-specific catalogue shared by all taste profiles. Neither
/// this API nor its network closures accept a subscription or listening input.
actor PodcastRecommendationCatalog {
    static let shared = PodcastRecommendationCatalog()
    static let age: TimeInterval = 22 * 3600
    static let retry: TimeInterval = 6 * 3600
    static let maxCharts = 5
    static let maxLookupIDs = 45

    struct Snapshot: Equatable, Sendable {
        let candidates: [PodcastRecommendationCandidate]
        let offline: Bool
    }

    private struct Slice: Codable {
        let fetched: Date
        let shows: [PodcastRecommendationCandidate]
    }

    private struct Store: Codable {
        var attempted: Date?
        var refreshed: Date?
        var slices: [String: Slice] = [:]
        var offline = false
    }

    private let charts: PodcastCharts
    private let directory: URL?
    private let now: @Sendable () -> Date
    private var stores: [String: Store] = [:]

    init(charts: PodcastCharts = .shared, directory: URL? = PodcastRecommendationCatalog.directory,
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.charts = charts
        self.directory = directory
        self.now = now
    }

    static var directory: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("KyroPublicPodcastCandidates", isDirectory: true)
    }

    static func cohort(now: Date) -> [PodcastCategory] {
        let all = PodcastCategory.allCases
        let day = Int(max(0, now.timeIntervalSince1970 / 86400))
        let start = (day % all.count) * (maxCharts - 1) % all.count
        return (0..<(maxCharts - 1)).map { all[(start + $0) % all.count] }
    }

    static func lookupRequest(ids: [String], country: String) -> URLRequest? {
        guard !ids.isEmpty, ids.count <= maxLookupIDs,
              ids.allSatisfy({ (1...20).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        var parts = URLComponents(string: "https://itunes.apple.com/lookup")!
        parts.queryItems = [.init(name: "id", value: ids.joined(separator: ",")), .init(name: "entity", value: "podcast"),
                            .init(name: "country", value: PodcastChartFeed.storefront(country))]
        var request = URLRequest(url: parts.url!)
        request.timeoutInterval = 15
        return request
    }

    private struct Lookup: Decodable {
        struct Row: Decodable {
            let kind, collectionName, artistName, feedUrl, artworkUrl600, artworkUrl100: String?
            let primaryGenreName, releaseDate: String?
            let genres, genreIds: [String]?
            let collectionId, trackId, artistId: Int64?
            let trackCount: Int?
        }
        let results: [Row]
    }

    static func decode(_ data: Data, allowed: Set<String>) throws -> [PodcastRecommendationCandidate] {
        let envelope = try JSONDecoder().decode(Lookup.self, from: data)
        let dates = ISO8601DateFormatter()
        var seen = Set<String>()
        return envelope.results.prefix(maxLookupIDs * 2).compactMap { row in
            guard row.kind == "podcast", let id = (row.collectionId ?? row.trackId).map(String.init), allowed.contains(id),
                  let count = row.trackCount, count > 0,
                  let feed = PodcastAddress.url(row.feedUrl), feed.scheme == "https", feed.query == nil,
                  let title = row.collectionName?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
                  seen.insert(id).inserted else { return nil }
            let genreIDs = Set((row.genreIds ?? []).compactMap { Int($0) })
            let categories = PodcastCategory.from((row.genres ?? []) + [row.primaryGenreName].compactMap { $0 })
                .union(PodcastCategory.allCases.filter { genreIDs.contains($0.genreID) })
            return .init(id: id, title: String(title.prefix(200)), publisher: String((row.artistName ?? "").prefix(200)),
                         provider: row.artistId.flatMap { $0 > 0 ? $0 : nil }, feed: feed,
                         artwork: PodcastAddress.url(row.artworkUrl600 ?? row.artworkUrl100), categories: categories,
                         latest: row.releaseDate.flatMap { dates.date(from: $0) })
        }
    }

    /// Build 153: a refresh is owned by the catalogue, not the screen that
    /// asked. Before, a Discover task restarting while subscriptions restored
    /// cancelled the shared request, and the cancellation blocked retries for
    /// ten minutes, so Discover showed an empty (not offline) pool.
    private var inflight: [String: Task<Snapshot, Error>] = [:]

    /// `preferred` are genre charts worth sampling: the listener's strongest
    /// local categories. Only category names reach Apple, never shows,
    /// subscriptions or listening activity.
    func snapshot(country: String, allowRefresh: Bool, preferred: [PodcastCategory] = []) async throws -> Snapshot {
        let region = PodcastChartFeed.storefront(country)
        guard allowRefresh else { return snapshot(load(region), now: now()) }
        let wanted = Array(preferred.prefix(Self.maxPreferred))
        let task = inflight[region] ?? Task { [self] in
            defer { clear(region) }
            return try await refresh(region, preferred: wanted)
        }
        inflight[region] = task
        // A cancelled caller stops waiting; the shared refresh still finishes and caches.
        return try await withTaskCancellationHandler { try await task.value } onCancel: {}
    }

    private func clear(_ region: String) { inflight[region] = nil }

    static let maxPreferred = 3

    /// Charts for one refresh: preferred genres first, then the daily rotation, bounded.
    static func charts(preferred: [PodcastCategory], now: Date) -> [PodcastCategory] {
        var seen = Set<PodcastCategory>()
        return (preferred.prefix(maxPreferred) + cohort(now: now)).filter { seen.insert($0).inserted }.prefix(maxCharts).map { $0 }
    }

    /// True when a preferred genre has no fresh sample yet, so a refresh is worth it.
    private func missing(_ preferred: [PodcastCategory], in store: Store, now: Date) -> Bool {
        preferred.prefix(Self.maxPreferred).contains { category in
            store.slices[category.rawValue].map { !Self.fresh($0.fetched, for: Self.age, now: now) } ?? true
        }
    }

    static func fresh(_ timestamp: Date?, for age: TimeInterval, now: Date) -> Bool {
        guard let timestamp else { return false }
        return (0..<age).contains(now.timeIntervalSince(timestamp))
    }

    private func refresh(_ region: String, preferred: [PodcastCategory]) async throws -> Snapshot {
        var store = load(region)
        let date = now()
        let needed = missing(preferred, in: store, now: date)
        // A new interest may refresh sooner than the daily cycle, but never more than every 30 minutes.
        let stale = !Self.fresh(store.refreshed, for: Self.age, now: date)
            || (needed && !Self.fresh(store.attempted, for: 30 * 60, now: date))
        guard stale, !Self.fresh(store.attempted, for: needed ? 30 * 60 : Self.retry, now: date) else {
            return snapshot(store, now: date)
        }
        // Record attempts before networking, including interrupted or offline
        // launches. Existing public candidates remain usable across restarts.
        store.attempted = date
        save(store, region: region)
        do {
            var slices: [(String, [String])] = []
            let top = try await charts.chart(category: nil, limit: 25, country: region)
            guard top.isFresh(maxAge: PodcastCharts.maxAge, now: now()) else { throw PodcastError.unavailable }
            var partial = false
            slices.append(("overall", top.entries.prefix(15).map(\.id)))
            for category in Self.charts(preferred: preferred, now: date) where !partial {
                try Task.checkCancellation()
                do {
                    let chart = try await charts.chart(category: category, limit: 25, country: region)
                    if chart.isFresh(maxAge: PodcastCharts.maxAge, now: now()) {
                        slices.append((category.rawValue, chart.entries.prefix(6).map(\.id)))
                    } else { partial = true }
                } catch is CancellationError { throw CancellationError() }
                catch { partial = true }
            }
            try Task.checkCancellation()
            var seen = Set<String>()
            let ids = slices.flatMap(\.1).filter { seen.insert($0).inserted }
            guard let request = Self.lookupRequest(ids: ids, country: region) else { throw PodcastError.unavailable }
            let key = "recommend-\(region)-" + PodcastAddress.fingerprint(ids.joined(separator: ",")).prefix(24)
            let found = try await charts.document([PodcastRecommendationCandidate].self, key: key, request: request,
                                                  maxAge: Self.age, fallbackToStale: false) {
                try Self.decode($0, allowed: Set(ids))
            }
            try Task.checkCancellation()
            guard !found.isEmpty else { throw PodcastError.unavailable }
            let indexed = Dictionary(uniqueKeysWithValues: found.map { ($0.id, $0) })
            for (slice, ids) in slices { store.slices[slice] = .init(fetched: date, shows: ids.compactMap { indexed[$0] }) }
            store.slices = store.slices.filter { Self.fresh($0.value.fetched, for: 21 * 86400, now: date) }
            store.refreshed = date
            store.offline = false
        } catch is CancellationError {
            // A disappearing view should stop immediately, without burning the
            // full retry window. Still prevent immediate request churn.
            store.attempted = date.addingTimeInterval(-Self.retry + 10 * 60)
            save(store, region: region)
            throw CancellationError()
        } catch {
            store.offline = true
        }
        save(store, region: region)
        return snapshot(store, now: date)
    }

    private func snapshot(_ store: Store, now: Date) -> Snapshot {
        var seen = Set<String>()
        let keys = ["overall"] + PodcastCategory.allCases.map(\.rawValue)
        let candidates = keys.flatMap { key in
            guard let slice = store.slices[key], Self.fresh(slice.fetched, for: 21 * 86400, now: now) else { return [] as [PodcastRecommendationCandidate] }
            return slice.shows
        }.filter { seen.insert($0.id).inserted }
        return .init(candidates: candidates, offline: store.offline)
    }

    private func load(_ region: String) -> Store {
        if let cached = stores[region] { return cached }
        let file = directory?.appendingPathComponent("\(region).json")
        let store = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Store.self, from: $0) } ?? Store()
        if stores.count >= 8 { stores.removeAll(keepingCapacity: true) }
        stores[region] = store
        return store
    }

    private func save(_ store: Store, region: String) {
        stores[region] = store
        guard let directory, let data = try? JSONEncoder().encode(store) else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appendingPathComponent("\(region).json"), options: .atomic)
        } catch { /* The in-memory public cache remains usable. */ }
    }
}
#endif
