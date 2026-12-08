#if os(tvOS) || KYRO_STANDALONE_TESTS
// Marquee Experimental 11: one search rule for every Radio source on Apple TV.
import Foundation

/// How a station matched a search, best first. Results are ordered by this, then by their source's
/// own order, so an exact station name always leads and a category-only match never buries one.
enum KyroRadioSearchMatch: Int, Comparable, Sendable {
    /// The whole name, without the provider's decorations ("Radio:", "US:", "HD").
    case exact
    /// The name starts with the query.
    case prefix
    /// Every query word starts a word of the name, in any order ("christmas jolly").
    case words
    /// The name contains the query run together ("siriusxm" in "Sirius XM Hits").
    case contains
    /// A seasonal or spelling alias matches the name ("xmas", "holiday" for "christmas").
    case alias
    /// Only the station's category, genres or description match.
    case metadata

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// A prepared query: folded words, the words run together, and alias variants.
struct KyroRadioSearchQuery: Equatable, Sendable {
    let words: [String]
    let compact: String
    /// Each alias variant is the query with one word swapped for an alias.
    let aliasVariants: [[String]]

    init(_ text: String) {
        words = KyroRadioSearch.words(text)
        compact = words.joined()
        var variants: [[String]] = []
        for (index, word) in words.enumerated() {
            for alias in KyroRadioSearch.aliases(of: word) {
                var variant = words
                variant[index] = alias
                variants.append(variant)
            }
        }
        aliasVariants = variants
    }

    /// Two characters at least, as before.
    var isSearchable: Bool { compact.count >= 2 }
}

enum KyroRadioSearch {
    /// Folded, accent-free words; "&" reads "and". The same rule as the classifier.
    static func words(_ text: String) -> [String] { KyroMusicClassifier.tokens(text) }

    /// Region prefixes, provider prefixes and quality suffixes providers add to channel names.
    static let leadingDecorations: Set<String> = KyroMusicClassifier.regionWords.union(["radio", "sxm", "siriusxm", "xm"])
    static let trailingDecorations: Set<String> = ["hd", "fhd", "sd", "uhd", "4k", "hevc", "raw", "backup"]

    /// The name's words without leading region/provider words and trailing quality words. At least
    /// one word always remains.
    static func coreWords(_ name: String) -> [String] {
        var result = words(name)
        while result.count > 1, let first = result.first, leadingDecorations.contains(first) { result.removeFirst() }
        while result.count > 1, let last = result.last, trailingDecorations.contains(last) { result.removeLast() }
        return result
    }

    /// Seasonal and spelling groups. A query word matches any word of its group, ranked as `.alias`.
    /// Search vocabulary only: no station is named here, and nothing is added to any catalog.
    static let aliasGroups: [Set<String>] = [
        ["christmas", "xmas", "holiday", "holidays", "navidad", "noel", "yule", "yuletide"],
        ["rnb", "randb"],
        ["hiphop", "rap"],
    ]

    static func aliases(of word: String) -> [String] {
        guard let group = aliasGroups.first(where: { $0.contains(word) }) else { return [] }
        return group.subtracting([word]).sorted()
    }

    /// How `name` (and, failing that, `metadata`: category, genres, description) matches `query`,
    /// or nil.
    static func match(_ query: KyroRadioSearchQuery, name: String, metadata: [String] = []) -> KyroRadioSearchMatch? {
        guard query.isSearchable else { return nil }
        let full = words(name)
        let core = coreWords(name)
        let fullCompact = full.joined(), coreCompact = core.joined()
        if coreCompact == query.compact || fullCompact == query.compact { return .exact }
        if coreCompact.hasPrefix(query.compact) || fullCompact.hasPrefix(query.compact) { return .prefix }
        if allWordsStart(query.words, in: full) { return .words }
        if fullCompact.contains(query.compact) { return .contains }
        if query.aliasVariants.contains(where: { allWordsStart($0, in: full) }) { return .alias }
        let extra = metadata.flatMap(words)
        if !extra.isEmpty {
            let pool = full + extra
            if allWordsStart(query.words, in: pool) || query.aliasVariants.contains(where: { allWordsStart($0, in: pool) }) {
                return .metadata
            }
        }
        return nil
    }

    /// Every query word begins some word of `name`. A one-letter word must match a whole word.
    static func allWordsStart(_ queryWords: [String], in nameWords: [String]) -> Bool {
        guard !queryWords.isEmpty else { return false }
        return queryWords.allSatisfy { word in
            nameWords.contains { word.count == 1 ? $0 == word : $0.hasPrefix(word) }
        }
    }

    /// Ranks `items` against `query`: best match first, then the items' own order. Every match is
    /// returned; the caller pages. `name` and `metadata` read one item.
    static func rank<Item>(_ items: [Item], query: KyroRadioSearchQuery, name: (Item) -> String,
                           metadata: (Item) -> [String] = { _ in [] }) -> [(item: Item, match: KyroRadioSearchMatch)] {
        guard query.isSearchable else { return [] }
        var matched: [(item: Item, match: KyroRadioSearchMatch, order: Int)] = []
        for (order, item) in items.enumerated() {
            if let match = match(query, name: name(item), metadata: metadata(item)) {
                matched.append((item, match, order))
            }
        }
        matched.sort { $0.match != $1.match ? $0.match < $1.match : $0.order < $1.order }
        return matched.map { ($0.item, $0.match) }
    }
}

/// One source's results: what is shown and how many matched in all, so nothing is silently cut.
struct KyroRadioSearchPage<Item>: Sendable where Item: Sendable {
    let items: [Item]
    let total: Int

    init(items: [Item], total: Int) {
        self.items = items
        self.total = total
    }

    /// The first `limit` of `all`; `total` keeps the full count.
    init(_ all: [Item], limit: Int) {
        items = Array(all.prefix(limit))
        total = all.count
    }

    var hasMore: Bool { total > items.count }
}

/// What the public Radio Browser part of a search returned. Failures are never an empty success.
enum KyroRadioPublicSearchStatus: Equatable, Sendable {
    case idle
    case searching
    case results(count: Int)
    case noMatches
    /// Saved results from an earlier answer, shown while the service does not answer.
    case cached(count: Int, savedAt: Date)
    /// The service answered with server errors ("no available server", 5xx, 429) on every mirror.
    case serviceUnavailable
    /// No connection reached any mirror (offline, DNS, TLS or timeout).
    case unreachable

    var message: String? {
        switch self {
        case .idle, .searching, .results: nil
        case .noMatches: "No Internet Radio stations matched."
        case .cached: "Radio Browser isn’t answering. These Internet Radio results were saved earlier."
        case .serviceUnavailable: "Radio Browser’s servers are temporarily unavailable. Your own sources and IPTV music were still searched."
        case .unreachable: "Radio Browser couldn’t be reached. Your own sources and IPTV music were still searched."
        }
    }
}
#endif
