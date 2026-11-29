#if os(iOS) || KYRO_PODCAST_HOST_TESTS
import Foundation

extension PodcastCategory {
    static func from(_ names: [String]) -> Set<Self> {
        let labels = Set(names.map(normalized))
        var result = Set(allCases.filter { labels.contains(normalized($0.title)) })
        // Build 153: feeds that list only an Apple subcategory still count toward its genre.
        for label in labels { if let parent = subcategories[label] { result.insert(parent) } }
        return result
    }

    /// Folded, with "and" spelled as "&" so "Society and Culture" matches.
    static func normalized(_ name: String) -> String {
        PodcastRecommendationIdentity.fold(name).replacingOccurrences(of: " and ", with: " & ")
    }

    /// Apple Podcasts subcategories (folded) mapped to the genres Kyro charts.
    static let subcategories: [String: Self] = {
        let table: [(Self, [String])] = [
            (.comedy, ["comedy interviews", "improv", "stand-up"]),
            (.sports, ["baseball", "basketball", "cricket", "fantasy sports", "football", "golf", "hockey", "rugby",
                       "running", "soccer", "swimming", "tennis", "volleyball", "wilderness", "wrestling", "sports news"]),
            (.news, ["business news", "daily news", "entertainment news", "news commentary", "politics", "tech news"]),
            (.society, ["documentary", "personal journals", "philosophy", "places & travel", "relationships"]),
            (.tvFilm, ["after shows", "film history", "film interviews", "film reviews", "tv reviews"]),
            (.business, ["careers", "entrepreneurship", "investing", "management", "marketing", "non-profit"]),
            (.health, ["alternative health", "fitness", "medicine", "mental health", "nutrition", "sexuality"]),
            (.music, ["music commentary", "music history", "music interviews"]),
            (.religion, ["buddhism", "christianity", "hinduism", "islam", "judaism", "religion", "spirituality"]),
            (.education, ["courses", "how to", "language learning", "self-improvement"]),
        ]
        var map: [String: Self] = [:]
        for (parent, names) in table { for name in names { map[name] = parent } }
        return map
    }()
}

enum PodcastRecommendationIdentity {
    static func fold(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    static func feed(_ url: URL) -> String {
        // Normalize HTTP/HTTPS and a trailing slash, but never discard a query:
        // multiple shows can share an endpoint with different parameters.
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let path = parts?.percentEncodedPath ?? url.path
        let normalized = path.hasSuffix("/") ? String(path.dropLast()) : path
        return (parts?.host?.lowercased() ?? "") + normalized + (parts?.percentEncodedQuery.map { "?" + $0 } ?? "")
    }

    // A conservative secondary exclusion for a subscribed show whose feed
    // moved or redirects: require both names, never use it as publisher proof.
    static func alias(title: String, publisher: String) -> String? {
        let creator = fold(publisher)
        return creator.isEmpty ? nil : fold(title) + "\u{1F}" + creator
    }
}

struct PodcastRecommendationCandidate: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let title: String
    let publisher: String
    let provider: Int64?
    let feed: URL
    let artwork: URL?
    let categories: Set<PodcastCategory>
    let latest: Date?

    var opening: PodcastShowOpeningRequest {
        .init(title: title, artwork: artwork, feed: feed, appleID: id, fromDirectory: true)
    }

    var feedKey: String { PodcastRecommendationIdentity.feed(feed) }
    var alias: String? { PodcastRecommendationIdentity.alias(title: title, publisher: publisher) }
    var publisherKey: String { provider.map { "apple-\($0)" } ?? PodcastRecommendationIdentity.fold(publisher) }
    var dismissalKeys: Set<String> { ["id:\(id)", "feed:\(PodcastAddress.fingerprint(feedKey))"] }
}

struct PodcastRecommendation: Identifiable, Sendable {
    let candidate: PodcastRecommendationCandidate
    let reason: String
    var id: String { candidate.id }
}

struct PodcastRecommendationInput: Equatable, Sendable {
    let shows: [PodcastShow]
    let history: [PodcastEntry]
}

struct PodcastRecommendationResult: Sendable {
    var shelves: [PodcastDiscoverSection: [PodcastRecommendation]] = [:]
    var categories: [PodcastCategory] = []
    var sourceTitle: String?
    var hasSignals = false
    var offline = false
    /// Build 153: no public candidates were available (still loading, or the
    /// catalogue could not be fetched). Never a reason to ask for more follows.
    var candidatesUnavailable = false

    /// Shelves with at least one show, so empty personalized shelves are hidden.
    var hasShelves: Bool { shelves.values.contains { !$0.isEmpty } }
}

enum PodcastRecommendationRanker {
    /// The listener's genres, strongest first, from local subscriptions and activity only.
    static func interests(input: PodcastRecommendationInput, activity: [String: PodcastActivityAffinity],
                          now: Date) -> [PodcastCategory] {
        rank([], input: input, activity: activity, active: [.favoriteCategories], dismissed: [], now: now).categories
    }

    private struct Seed {
        let id: String
        let title: String
        let categories: Set<PodcastCategory>
        let provider: Int64?
        let weight: Double
        let repeated: Bool
    }

    static func rank(_ pool: [PodcastRecommendationCandidate], input: PodcastRecommendationInput,
                     activity: [String: PodcastActivityAffinity], active: Set<PodcastDiscoverSection>,
                     dismissed: Set<String>, now: Date, rotation: Int = 0) -> PodcastRecommendationResult {
        guard !active.isEmpty else { return .init() }
        var byFeed: [String: PodcastRecommendationCandidate] = [:]
        var byShowID: [String: PodcastRecommendationCandidate] = [:]
        for item in pool {
            if byFeed[item.feedKey] == nil { byFeed[item.feedKey] = item }
            let text = item.feed.absoluteString
            byShowID[PodcastAddress.fingerprint(text)] = item
        }
        var history: [String: [PodcastEntry]] = [:]
        for entry in input.history.prefix(150) { history[entry.episode.showID, default: []].append(entry) }
        var seeds: [Seed] = []
        var subscribedIDs = Set<String>()
        var subscribedFeeds = Set<String>()
        var subscribedAliases = Set<String>()

        func add(id: String, title: String, categories: Set<PodcastCategory>,
                 verified: PodcastRecommendationCandidate?, subscribed: Bool) {
            let use = activity[id]
            let seen = history[id]?.count ?? 0
            let repeated = (use?.days ?? 0) >= 2 || (use?.completions ?? 0) >= 2 || seen >= 3
            // A single episode or long session raises affinity only slightly.
            // Whole buckets keep small progression changes out of rankings.
            let hours = max(0, (use?.seconds ?? 0) / 3600)
            let observed = repeated
                ? min(6, floor(hours * 2) * 0.5 + Double(min(use?.days ?? 0, 5)) * 0.45
                      + Double(min(use?.completions ?? 0, 5)) * 0.45 + Double(min(seen, 5)) * 0.16)
                : min(0.7, floor(hours * 2) * 0.3 + Double(min(seen, 2)) * 0.15)
            let genres = categories.union(verified?.categories ?? [])
            if subscribed || observed > 0 {
                seeds.append(.init(id: id, title: title, categories: genres, provider: verified?.provider,
                                   weight: (subscribed ? 2 : 0) + observed, repeated: repeated))
            }
        }
        for show in input.shows {
            subscribedIDs.insert(show.id)
            let keys = [show.feed, show.portableFeed].compactMap { $0 }.map(PodcastRecommendationIdentity.feed)
            subscribedFeeds.formUnion(keys)
            if let alias = PodcastRecommendationIdentity.alias(title: show.title, publisher: show.publisher) {
                subscribedAliases.insert(alias)
            }
            add(id: show.id, title: show.title, categories: PodcastCategory.from(show.categories ?? []),
                verified: keys.lazy.compactMap { byFeed[$0] }.first, subscribed: true)
        }
        for id in Set(history.keys).union(activity.keys).sorted() where !subscribedIDs.contains(id) {
            let verified = byShowID[id]
            guard let title = history[id]?.first?.showTitle ?? verified?.title else { continue }
            let genres = PodcastCategory.from(history[id]?.flatMap { $0.showCategories ?? [] } ?? [])
            add(id: id, title: title, categories: genres, verified: verified, subscribed: false)
        }
        var weights: [PodcastCategory: Double] = [:]
        var providers: [Int64: Double] = [:]
        for seed in seeds {
            for category in seed.categories { weights[category, default: 0] += seed.weight / sqrt(Double(seed.categories.count)) }
            if seed.repeated, let provider = seed.provider { providers[provider, default: 0] += seed.weight }
        }
        var result = PodcastRecommendationResult()
        result.hasSignals = !weights.isEmpty || !providers.isEmpty
        if active.contains(.favoriteCategories) {
            result.categories = weights.keys.sorted {
                weights[$0] == weights[$1] ? $0.rawValue < $1.rawValue : weights[$0, default: 0] > weights[$1, default: 0]
            }
        }
        let wanted = active.subtracting([.favoriteCategories])
        guard !wanted.isEmpty else { return result }

        let eligible = pool.enumerated().filter { _, item in
            !subscribedFeeds.contains(item.feedKey) && !subscribedIDs.contains(PodcastAddress.fingerprint(item.feed.absoluteString))
                && (item.alias.map { !subscribedAliases.contains($0) } ?? true)
                && dismissed.isDisjoint(with: item.dismissalKeys)
        }
        let related = active.contains(.becauseYouListen) ? seeds.filter { seed in
            seed.repeated && !seed.categories.isEmpty && eligible.contains { !$0.element.categories.isDisjoint(with: seed.categories) }
        }.sorted { $0.weight == $1.weight ? $0.id < $1.id : $0.weight > $1.weight } : []
        let week = Int(now.timeIntervalSince1970 / (7 * 86400))
        let source = related.isEmpty ? nil : related[(max(0, week) + max(0, rotation)) % min(related.count, 6)]
        result.sourceTitle = source?.title

        typealias Scored = (item: PodcastRecommendationCandidate, score: Double, reason: String)
        var queues: [PodcastDiscoverSection: [Scored]] = [:]
        for (index, item) in eligible {
            let ordered = item.categories.sorted {
                weights[$0, default: 0] == weights[$1, default: 0]
                    ? $0.rawValue < $1.rawValue : weights[$0, default: 0] > weights[$1, default: 0]
            }
            let match = ordered.first { weights[$0, default: 0] > 0 }
            let categoryScore = min(15, ordered.prefix(2).reduce(0.0) { $0 + weights[$1, default: 0] })
            let age = item.latest.map { now.timeIntervalSince($0) / 86400 }
            let recent = age.map { (0...90).contains($0) } ?? false
            let providerScore = item.provider.flatMap { providers[$0] } ?? 0
            let base = categoryScore + min(3, providerScore * 0.25) + (recent ? 0.6 : 0) + 1.0 / Double(index + 4)
            let reason = match.map { "Matches your \($0.title) interests" } ?? (recent ? "Recently published an episode" : "In your Apple Podcasts region")
            if wanted.contains(.recommended) { queues[.recommended, default: []].append((item, base, reason)) }
            if wanted.contains(.discoverNew), recent, !result.hasSignals || match != nil || providerScore > 0 {
                let freshness = age.map { (90 - $0) / 90 * 2 } ?? 0
                queues[.discoverNew, default: []].append((item, base + freshness, "Recently published an episode"))
            }
            if wanted.contains(.favoriteNetworks), providerScore > 0, !item.publisher.isEmpty {
                queues[.favoriteNetworks, default: []].append((item, providerScore + base * 0.2, "Same Apple Podcasts publisher account"))
            }
            if let source, let genre = ordered.first(where: { source.categories.contains($0) }) {
                queues[.becauseYouListen, default: []].append((item, base + 2, "Shares \(genre.title)"))
            }
        }
        let order: [PodcastDiscoverSection] = [.favoriteNetworks, .becauseYouListen, .discoverNew, .recommended]
        var ids = Set<String>(), feeds = Set<String>(), aliases = Set<String>()
        for _ in 0..<12 {
            for shelf in order {
                let chosen = result.shelves[shelf] ?? []
                let publisherCounts = Dictionary(grouping: chosen, by: { $0.candidate.publisherKey }).mapValues(\.count)
                let categoryCounts = Dictionary(grouping: chosen.flatMap { $0.candidate.categories }, by: { $0 }).mapValues(\.count)
                let available = (queues[shelf] ?? []).filter {
                    !ids.contains($0.item.id) && !feeds.contains($0.item.feedKey) && ($0.item.alias.map { !aliases.contains($0) } ?? true)
                }
                func adjusted(_ pick: Scored) -> Double {
                    let crowding = pick.item.categories.compactMap { categoryCounts[$0] }.min() ?? 0
                    return pick.score - Double(publisherCounts[pick.item.publisherKey, default: 0]) * 3
                        - Double(crowding) * 1.15
                }
                guard let pick = available.max(by: {
                    let a = adjusted($0), b = adjusted($1)
                    return a == b ? $0.item.id > $1.item.id : a < b
                }) else { continue }
                ids.insert(pick.item.id)
                feeds.insert(pick.item.feedKey)
                if let alias = pick.item.alias { aliases.insert(alias) }
                result.shelves[shelf, default: []].append(.init(candidate: pick.item, reason: pick.reason))
            }
        }
        return result
    }
}
#endif
