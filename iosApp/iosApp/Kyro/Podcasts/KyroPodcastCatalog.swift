#if os(iOS) || KYRO_PODCAST_HOST_TESTS
import Foundation
import Observation

// Build 142: richer Podcast Discover from public, key-free Apple sources.
//
// - Apple Podcasts charts (legacy iTunes RSS, see `PodcastChartFeed`): Top Shows
//   overall, per genre and per subgenre, for any storefront.
// - Apple's marketing-tools RSS (`rss.marketingtools.apple.com`): Apple's own
//   "Trending Episodes" and "Top Subscriber Shows" charts.
// - Apple's lookup API by provider (artist) ID: the shows Apple lists under a
//   publisher account, which is how Networks are associated. A creator string is
//   never treated as a network on its own.
//
// Kyro Collections are Kyro's own themes, each built from named Apple genre
// charts. They are labeled as Kyro collections and never as Apple rankings.

// MARK: - Region

enum PodcastRegion {
    /// Storefronts verified on 2026-11-27 against both chart services.
    static let supported: [String] = [
        "us", "gb", "ca", "au", "nz", "ie", "in", "za", "de", "fr", "es", "it", "nl", "se", "no", "dk", "fi",
        "br", "mx", "ar", "co", "cl", "jp", "kr", "sg", "ph", "my", "ae", "sa", "pl", "pt", "at", "ch", "hk", "tw"
    ]

    static func device(_ locale: Locale = .current) -> String {
        PodcastChartFeed.storefront(locale.region?.identifier ?? "US")
    }

    static func name(_ code: String, locale: Locale = .current) -> String {
        locale.localizedString(forRegionCode: code.uppercased()) ?? code.uppercased()
    }

    static func flag(_ code: String) -> String {
        guard code.count == 2, code.allSatisfy({ $0.isASCII && $0.isLetter }) else { return "" }
        return String(String.UnicodeScalarView(code.uppercased().unicodeScalars.compactMap {
            Unicode.Scalar(127_397 + $0.value)
        }))
    }

    static func isValid(_ code: String) -> Bool { supported.contains(code) }
}

/// The podcast discovery storefront, chosen independently of the device region.
/// nil follows the device; that is the default and the pre-Build 142 behavior.
@MainActor @Observable
final class PodcastRegionStore {
    static let shared = PodcastRegionStore()
    static let key = "kyrox.podcasts.discoverRegion.v1"

    private(set) var selection: String?
    let deviceRegion: String
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, deviceRegion: String = PodcastRegion.device()) {
        self.defaults = defaults
        self.deviceRegion = deviceRegion
        let stored = defaults.string(forKey: Self.key)
        selection = stored.flatMap { PodcastRegion.isValid($0) ? $0 : nil }
    }

    /// The storefront every podcast discovery request uses.
    var storefront: String { selection ?? deviceRegion }
    var name: String { PodcastRegion.name(storefront) }

    func select(_ code: String?) {
        let value = code.flatMap { PodcastRegion.isValid($0) ? $0 : nil }
        guard value != selection else { return }
        selection = value
        if let value { defaults.set(value, forKey: Self.key) } else { defaults.removeObject(forKey: Self.key) }
    }
}

// MARK: - Apple marketing-tools charts

/// An episode on Apple's "Trending Episodes" chart.
struct PodcastTrendingEpisode: Codable, Identifiable, Hashable, Sendable {
    let episodeID: String
    let showID: String
    let title: String
    let publisher: String
    let artwork: URL?
    let genre: String
    var id: String { episodeID }

    var opening: PodcastShowOpeningRequest {
        .init(title: publisher.isEmpty ? "Podcast" : publisher, artwork: artwork, feed: nil, appleID: showID, fromDirectory: true)
    }
}

enum PodcastAppleChart: String, Sendable {
    case trendingEpisodes = "podcast-episodes"
    case subscriberShows = "podcasts"

    /// Apple's own titles for these charts.
    var title: String {
        switch self {
        case .trendingEpisodes: "Trending Episodes"
        case .subscriberShows: "Top Subscriber Shows"
        }
    }

    static let limits = [10, 25, 50, 100]
    static let maxAge: TimeInterval = 3 * 3600

    static func key(_ chart: Self, country: String, limit: Int) -> String {
        "\(chart == .trendingEpisodes ? "trending" : "subscriber")-\(PodcastChartFeed.storefront(country))-\(clamp(limit))"
    }

    static func clamp(_ limit: Int) -> Int { limits.first { $0 >= limit } ?? 100 }

    static func request(_ chart: Self, country: String, limit: Int) -> URLRequest {
        let feed = chart == .trendingEpisodes ? "top" : "top-subscriber"
        let url = URL(string: "https://rss.marketingtools.apple.com/api/v2/\(PodcastChartFeed.storefront(country))/podcasts/\(feed)/\(clamp(limit))/\(chart.rawValue).json")!
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        return request
    }

    private struct Envelope: Decodable {
        struct Feed: Decodable { let results: [Item]? }
        struct Item: Decodable {
            struct Genre: Decodable { let name: String? }
            let id: String
            let name: String?
            let artistName: String?
            let artworkUrl100: String?
            let url: String?
            let kind: String?
            let genres: [Genre]?
        }
        let feed: Feed
    }

    private static func items(_ data: Data) throws -> [Envelope.Item] {
        Array((try JSONDecoder().decode(Envelope.self, from: data).feed.results ?? []).prefix(100))
    }

    private static func numeric(_ text: String) -> Bool { (1...20).contains(text.count) && text.allSatisfy(\.isASCII) && text.allSatisfy(\.isNumber) }

    /// Episode IDs come from Apple's episode link: `/id<show>?i=<episode>`.
    static func decodeEpisodes(_ data: Data) throws -> [PodcastTrendingEpisode] {
        var seen = Set<String>()
        return try items(data).compactMap { item in
            guard item.kind == nil || item.kind == "podcast-episodes",
                  let link = item.url.flatMap(URLComponents.init(string:)),
                  link.host == "podcasts.apple.com",
                  let episode = link.queryItems?.first(where: { $0.name == "i" })?.value, numeric(episode),
                  let last = link.path.split(separator: "/").last, last.hasPrefix("id"),
                  case let show = String(last.dropFirst(2)), numeric(show),
                  let title = item.name?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
                  seen.insert(episode).inserted else { return nil }
            return .init(episodeID: episode, showID: show, title: String(title.prefix(200)),
                         publisher: String((item.artistName ?? "").prefix(200)),
                         artwork: PodcastChartFeed.largeArtwork(PodcastAddress.url(item.artworkUrl100)),
                         genre: item.genres?.first?.name ?? "")
        }
    }

    static func decodeShows(_ data: Data) throws -> [PodcastChartEntry] {
        var seen = Set<String>()
        return try items(data).compactMap { item in
            guard item.kind == nil || item.kind == "podcasts", numeric(item.id),
                  let title = item.name?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
                  seen.insert(item.id).inserted else { return nil }
            return PodcastChartEntry(appleID: item.id, title: String(title.prefix(200)),
                                     creator: String((item.artistName ?? "").prefix(200)), summary: "",
                                     artwork: PodcastChartFeed.largeArtwork(PodcastAddress.url(item.artworkUrl100)),
                                     genre: item.genres?.first?.name ?? "")
        }
    }
}

// MARK: - Networks

/// A publisher whose shows come from Apple's lookup of its provider account.
/// `markers`, when set, keep only shows whose Apple publisher name contains one
/// of them, because some provider accounts also distribute other brands.
struct PodcastNetwork: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let summary: String
    let providers: [Int64]
    /// The provider account's name, as Apple reports it, must contain this.
    let account: String
    var markers: [String] = []
    var excluded: [String] = []
    var storefront = "us"
    /// One show known to be in the account, used only for network artwork.
    let flagship: String
}

struct PodcastNetworkShow: Codable, Identifiable, Hashable, Sendable {
    let appleID: String
    let title: String
    let publisher: String
    let feed: URL?
    let artwork: URL?
    let genre: String
    let latest: Date?
    var id: String { appleID }

    var opening: PodcastShowOpeningRequest {
        .init(title: title, artwork: artwork, feed: feed, appleID: appleID, fromDirectory: true)
    }
}

enum PodcastNetworkCatalog {
    static let maxAge: TimeInterval = 24 * 3600
    static let artworkMaxAge: TimeInterval = 7 * 24 * 3600

    /// Each provider ID, account name and flagship was checked with Apple's
    /// lookup API on 2026-11-27. Summaries are Kyro's plain descriptions.
    static let all: [PodcastNetwork] = [
        .init(id: "npr", name: "NPR", summary: "Public radio news, culture and storytelling.",
              providers: [125_443_881], account: "NPR", markers: ["NPR"], flagship: "1222114325"),
        .init(id: "nyt", name: "The New York Times", summary: "Journalism and storytelling from The New York Times.",
              providers: [121_664_449], account: "New York Times", markers: ["New York Times"], flagship: "1200361736"),
        .init(id: "ted", name: "TED", summary: "Talks and conversations from TED.",
              providers: [204_040_224], account: "TED", markers: ["TED"], flagship: "160904630"),
        .init(id: "barstool", name: "Barstool Sports", summary: "Sports and comedy shows from Barstool Sports.",
              providers: [1_524_874_689], account: "Barstool", flagship: "1089022756"),
        .init(id: "crooked", name: "Crooked Media", summary: "Politics, news and culture podcasts.",
              providers: [1_200_975_667], account: "Crooked", excluded: ["Pushkin"], flagship: "1192761536"),
        .init(id: "pushkin", name: "Pushkin Industries", summary: "Narrative and ideas podcasts from Pushkin.",
              providers: [1_465_988_663], account: "Pushkin", markers: ["Pushkin"], flagship: "1119389968"),
        .init(id: "serial", name: "Serial Productions", summary: "Narrative journalism from the makers of Serial.",
              providers: [364_380_278, 121_664_449], account: "", markers: ["Serial Productions"], flagship: "917918570"),
        .init(id: "ringer", name: "The Ringer", summary: "Sports, pop culture and entertainment.",
              providers: [1_043_703_531], account: "Ringer", flagship: "1043699613"),
        .init(id: "wondery", name: "Wondery", summary: "Narrative history, crime and business series.",
              providers: [1_134_742_667], account: "Wondery", markers: ["Wondery"], flagship: "1081244497"),
        .init(id: "iheart", name: "iHeartPodcasts", summary: "Shows from iHeartMedia and its partner studios.",
              providers: [284_341_002], account: "iHeart", markers: ["iHeart"], flagship: "278981407"),
        .init(id: "wnyc", name: "WNYC Studios", summary: "Public radio podcasts from New York Public Radio.",
              providers: [127_981_066], account: "WNYC", markers: ["WNYC"], flagship: "152249110"),
        .init(id: "vox", name: "Vox Media", summary: "Shows from the Vox Media Podcast Network.",
              providers: [1_439_236_734], account: "Vox", markers: ["Vox Media"], flagship: "1498802610"),
        .init(id: "maxfun", name: "Maximum Fun", summary: "Listener-supported comedy and culture shows.",
              providers: [207_976_027], account: "Maximum", flagship: "367330921"),
        .init(id: "slate", name: "Slate", summary: "Podcasts from the online magazine Slate.",
              providers: [155_753_899], account: "Slate", flagship: "158004641"),
        .init(id: "audiochuck", name: "Audiochuck", summary: "True crime podcasts from Audiochuck.",
              providers: [1_485_045_052], account: "Audiochuck", flagship: "1322200189"),
        .init(id: "headgum", name: "Headgum", summary: "Comedy and conversation podcasts.",
              providers: [716_626_244], account: "Headgum", markers: ["Headgum"], flagship: "1344003690"),
        .init(id: "lemonada", name: "Lemonada Media", summary: "Podcasts from Lemonada Media.",
              providers: [1_514_644_376], account: "Lemonada", markers: ["Lemonada"], flagship: "1468896686"),
        .init(id: "atlantic", name: "The Atlantic", summary: "Ideas and journalism from The Atlantic.",
              providers: [1_281_628_543], account: "Atlantic", flagship: "1258635512"),
        .init(id: "wapo", name: "The Washington Post", summary: "News and analysis from The Washington Post.",
              providers: [947_623_948], account: "Washington Post", markers: ["Washington Post"], flagship: "1198238095"),
        .init(id: "cnn", name: "CNN", summary: "News podcasts from CNN.",
              providers: [148_813_963], account: "CNN", flagship: "1436719991"),
        .init(id: "abc", name: "ABC News", summary: "News podcasts from ABC News.",
              providers: [119_945_519], account: "ABC", flagship: "987967575"),
        .init(id: "nbc", name: "NBC News", summary: "News podcasts from NBC News.",
              providers: [119_945_391], account: "NBC", markers: ["NBC News"], flagship: "1464919521"),
        .init(id: "bloomberg", name: "Bloomberg", summary: "Business, markets and economics.",
              providers: [213_512_111], account: "Bloomberg", flagship: "1056200096"),
        .init(id: "economist", name: "The Economist", summary: "Global affairs, business and science.",
              providers: [272_651_214], account: "Economist", flagship: "151230264"),
        .init(id: "apm", name: "American Public Media", summary: "Public radio podcasts, including Marketplace.",
              providers: [127_439_791], account: "American Public Media", flagship: "201853034"),
        .init(id: "prx", name: "PRX", summary: "Independent public media podcasts.",
              providers: [127_975_106], account: "PRX", markers: ["PRX"], flagship: "283657561"),
        .init(id: "bbc", name: "BBC", summary: "Podcasts from BBC radio and the World Service.",
              providers: [121_676_617], account: "BBC", storefront: "gb", flagship: "135067274"),
        .init(id: "goalhanger", name: "Goalhanger", summary: "UK history, sport and conversation podcasts.",
              providers: [1_561_421_475], account: "Goalhanger", markers: ["Goalhanger"], storefront: "gb", flagship: "1537788786"),
        .init(id: "cbc", name: "CBC", summary: "Podcasts from Canada's public broadcaster.",
              providers: [127_441_387], account: "CBC", storefront: "ca", flagship: "1364665348")
    ]

    static func network(_ id: String) -> PodcastNetwork? { all.first { $0.id == id } }

    static func key(_ network: PodcastNetwork, provider: Int64) -> String { "network-\(network.id)-\(provider)" }

    static func lookupRequest(provider: Int64, storefront: String) -> URLRequest {
        var components = URLComponents(string: "https://itunes.apple.com/lookup")!
        components.queryItems = [.init(name: "id", value: String(provider)), .init(name: "entity", value: "podcast"),
                                 .init(name: "limit", value: "200"), .init(name: "country", value: PodcastChartFeed.storefront(storefront))]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 20
        return request
    }

    private struct Lookup: Decodable {
        struct Item: Decodable {
            let wrapperType, kind, artistName, collectionName, feedUrl, artworkUrl600, artworkUrl100, primaryGenreName, releaseDate: String?
            let artistId, collectionId: Int64?
        }
        let results: [Item]
    }

    /// A provider's shows. The provider row must name the expected account, and
    /// every show row must belong to that provider ID.
    static func decode(_ data: Data, network: PodcastNetwork, provider: Int64) throws -> [PodcastNetworkShow] {
        let rows = try JSONDecoder().decode(Lookup.self, from: data).results
        if !network.account.isEmpty {
            guard let account = rows.first(where: { $0.wrapperType == "artist" && $0.artistId == provider }),
                  account.artistName?.localizedCaseInsensitiveContains(network.account) == true else {
                throw PodcastError.unavailable
            }
        }
        let dates = ISO8601DateFormatter()
        var seen = Set<String>()
        return rows.prefix(201).compactMap { row in
            guard row.wrapperType == "track", row.kind == nil || row.kind == "podcast", row.artistId == provider,
                  let id = row.collectionId, id > 0, case let appleID = String(id),
                  let title = row.collectionName?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
            let publisher = row.artistName ?? ""
            if !network.markers.isEmpty, !network.markers.contains(where: { publisher.localizedCaseInsensitiveContains($0) }) { return nil }
            if network.excluded.contains(where: { publisher.localizedCaseInsensitiveContains($0) }) { return nil }
            guard seen.insert(appleID).inserted else { return nil }
            return .init(appleID: appleID, title: String(title.prefix(200)), publisher: String(publisher.prefix(200)),
                         feed: PodcastAddress.url(row.feedUrl),
                         artwork: PodcastAddress.url(row.artworkUrl600 ?? row.artworkUrl100),
                         genre: row.primaryGenreName ?? "", latest: row.releaseDate.flatMap { dates.date(from: $0) })
        }
    }

    /// Shows from several providers in provider order, without duplicates.
    static func merge(_ lists: [[PodcastNetworkShow]]) -> [PodcastNetworkShow] {
        var seen = Set<String>()
        return lists.joined().filter { seen.insert($0.appleID).inserted }
    }

    /// One request for every network's flagship artwork.
    static func artworkRequest() -> URLRequest {
        var components = URLComponents(string: "https://itunes.apple.com/lookup")!
        components.queryItems = [.init(name: "id", value: all.map(\.flagship).joined(separator: ",")),
                                 .init(name: "entity", value: "podcast")]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 20
        return request
    }

    static func decodeArtwork(_ data: Data) throws -> [String: URL] {
        let wanted = Set(all.map(\.flagship))
        var result: [String: URL] = [:]
        for row in try JSONDecoder().decode(Lookup.self, from: data).results {
            guard let id = row.collectionId.map(String.init), wanted.contains(id),
                  let art = PodcastAddress.url(row.artworkUrl600 ?? row.artworkUrl100) else { continue }
            result[id] = art
        }
        return result
    }
}

// MARK: - Kyro Collections

struct PodcastGenre: Hashable, Sendable {
    let id: Int
    let name: String
}

/// A Kyro-curated theme. Its shows are the top shows of the named Apple
/// Podcasts genre charts, interleaved; Kyro adds no ranking of its own.
struct PodcastCollection: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let summary: String
    let symbol: String
    let genres: [PodcastGenre]

    var attribution: String { "From Apple Podcasts charts: " + genres.map(\.name).joined(separator: ", ") }
}

enum PodcastCollections {
    static let perGenre = 25

    /// Genre identifiers verified against Apple's charts on 2026-11-27.
    static let all: [PodcastCollection] = [
        .init(id: "comedy", title: "Comedy", summary: "Stand-up, improv and comedy conversations.", symbol: "face.smiling",
              genres: [.init(id: 1497, name: "Stand-Up"), .init(id: 1495, name: "Improv"), .init(id: 1496, name: "Comedy Interviews")]),
        .init(id: "sports", title: "Sports", summary: "Football, basketball and the day's sports news.", symbol: "sportscourt",
              genres: [.init(id: 1547, name: "Football"), .init(id: 1548, name: "Basketball"), .init(id: 1529, name: "Sports News")]),
        .init(id: "truecrime", title: "True Crime", summary: "Investigations, cases and documentary series.", symbol: "magnifyingglass",
              genres: [.init(id: 1488, name: "True Crime"), .init(id: 1543, name: "Documentary")]),
        .init(id: "faith", title: "Faith and Spirituality", summary: "Christianity, spirituality and religion.", symbol: "sparkles",
              genres: [.init(id: 1439, name: "Christianity"), .init(id: 1444, name: "Spirituality"), .init(id: 1532, name: "Religion")]),
        .init(id: "history", title: "History", summary: "History shows and documentary storytelling.", symbol: "building.columns",
              genres: [.init(id: 1487, name: "History"), .init(id: 1543, name: "Documentary")]),
        .init(id: "news", title: "News", summary: "Daily briefings, politics and commentary.", symbol: "newspaper",
              genres: [.init(id: 1526, name: "Daily News"), .init(id: 1527, name: "Politics"), .init(id: 1530, name: "News Commentary")]),
        .init(id: "technology", title: "Technology", summary: "Technology shows and tech news.", symbol: "cpu",
              genres: [.init(id: 1318, name: "Technology"), .init(id: 1528, name: "Tech News")]),
        .init(id: "health", title: "Health and Fitness", summary: "Fitness, mental health and nutrition.", symbol: "heart.text.square",
              genres: [.init(id: 1514, name: "Fitness"), .init(id: 1517, name: "Mental Health"), .init(id: 1515, name: "Nutrition")]),
        .init(id: "business", title: "Business", summary: "Investing, entrepreneurship and business news.", symbol: "chart.line.uptrend.xyaxis",
              genres: [.init(id: 1412, name: "Investing"), .init(id: 1493, name: "Entrepreneurship"), .init(id: 1490, name: "Business News")]),
        .init(id: "society", title: "Society and Culture", summary: "Relationships, philosophy and personal stories.", symbol: "person.3",
              genres: [.init(id: 1544, name: "Relationships"), .init(id: 1443, name: "Philosophy"), .init(id: 1302, name: "Personal Journals")]),
        .init(id: "science", title: "Science", summary: "Natural, life and social sciences.", symbol: "atom",
              genres: [.init(id: 1533, name: "Science")]),
        .init(id: "fiction", title: "Audio Fiction", summary: "Drama and serialized fiction.", symbol: "theatermasks",
              genres: [.init(id: 1484, name: "Drama"), .init(id: 1483, name: "Fiction")])
    ]

    static func collection(_ id: String) -> PodcastCollection? { all.first { $0.id == id } }

    /// Rotates daily, so Discover loads one collection's charts at most.
    static func spotlight(on date: Date = Date(), calendar: Calendar = .current) -> PodcastCollection {
        let day = calendar.ordinality(of: .day, in: .era, for: date) ?? 0
        return all[day % all.count]
    }

    /// Round-robin through each chart in rank order, without duplicates.
    static func interleave(_ charts: [[PodcastChartEntry]], limit: Int = 60) -> [PodcastChartEntry] {
        var seen = Set<String>()
        var result: [PodcastChartEntry] = []
        let depth = charts.map(\.count).max() ?? 0
        for index in 0..<depth {
            for chart in charts where chart.indices.contains(index) {
                if result.count >= limit { return result }
                if seen.insert(chart[index].appleID).inserted { result.append(chart[index]) }
            }
        }
        return result
    }
}

// MARK: - Fetching

extension PodcastCharts {
    func trending(country: String, limit: Int) async throws -> [PodcastTrendingEpisode] {
        try await document([PodcastTrendingEpisode].self, key: PodcastAppleChart.key(.trendingEpisodes, country: country, limit: limit),
                           request: PodcastAppleChart.request(.trendingEpisodes, country: country, limit: limit),
                           maxAge: PodcastAppleChart.maxAge) { try PodcastAppleChart.decodeEpisodes($0) }
    }

    func cachedTrending(country: String, limit: Int) -> [PodcastTrendingEpisode]? {
        cachedDocument([PodcastTrendingEpisode].self, key: PodcastAppleChart.key(.trendingEpisodes, country: country, limit: limit))
    }

    func subscriberShows(country: String, limit: Int) async throws -> [PodcastChartEntry] {
        try await document([PodcastChartEntry].self, key: PodcastAppleChart.key(.subscriberShows, country: country, limit: limit),
                           request: PodcastAppleChart.request(.subscriberShows, country: country, limit: limit),
                           maxAge: PodcastAppleChart.maxAge) { try PodcastAppleChart.decodeShows($0) }
    }

    func networkShows(_ network: PodcastNetwork) async throws -> [PodcastNetworkShow] {
        var lists: [[PodcastNetworkShow]] = []
        var failure: Error?
        for provider in network.providers.prefix(3) {
            do {
                lists.append(try await document([PodcastNetworkShow].self, key: PodcastNetworkCatalog.key(network, provider: provider),
                    request: PodcastNetworkCatalog.lookupRequest(provider: provider, storefront: network.storefront),
                    maxAge: PodcastNetworkCatalog.maxAge) { try PodcastNetworkCatalog.decode($0, network: network, provider: provider) })
            } catch is CancellationError { throw CancellationError() }
            catch { failure = error }
        }
        let shows = PodcastNetworkCatalog.merge(lists)
        if shows.isEmpty, let failure { throw failure }
        return shows
    }

    func cachedNetworkShows(_ network: PodcastNetwork) -> [PodcastNetworkShow]? {
        let lists = network.providers.prefix(3).compactMap {
            cachedDocument([PodcastNetworkShow].self, key: PodcastNetworkCatalog.key(network, provider: $0))
        }
        return lists.isEmpty ? nil : PodcastNetworkCatalog.merge(lists)
    }

    func networkArtwork() async throws -> [String: URL] {
        try await document([String: URL].self, key: "network-artwork-v1", request: PodcastNetworkCatalog.artworkRequest(),
                           maxAge: PodcastNetworkCatalog.artworkMaxAge) { try PodcastNetworkCatalog.decodeArtwork($0) }
    }

    func cachedNetworkArtwork() -> [String: URL]? { cachedDocument([String: URL].self, key: "network-artwork-v1") }

    /// A collection's charts, one genre request at a time. Failed genres are
    /// skipped; the collection fails only when none load.
    func collection(_ collection: PodcastCollection, country: String) async throws -> [PodcastChartEntry] {
        var charts: [[PodcastChartEntry]] = []
        var failure: Error?
        for genre in collection.genres.prefix(3) {
            do { charts.append(try await chart(genre: genre.id, limit: PodcastCollections.perGenre, country: country).entries) }
            catch is CancellationError { throw CancellationError() }
            catch { failure = error }
        }
        let entries = PodcastCollections.interleave(charts)
        if entries.isEmpty, let failure { throw failure }
        return entries
    }

    func cachedCollection(_ collection: PodcastCollection, country: String) -> [PodcastChartEntry]? {
        let charts = collection.genres.prefix(3).compactMap { cached(genre: $0.id, limit: PodcastCollections.perGenre, country: country)?.entries }
        return charts.isEmpty ? nil : PodcastCollections.interleave(charts)
    }
}
#endif
