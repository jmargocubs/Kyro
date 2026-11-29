#if os(iOS) || KYRO_STANDALONE_TESTS
import Foundation

struct KyroRadioTaste: Sendable {
    let known: Set<String>
    let genreWeights: [KyroRadioGenre: Double]
    let sourceWeights: [String: Double]
    let anchor: KyroRadioStation?

    var genres: [KyroRadioGenre] {
        genreWeights.keys.sorted {
            let a = genreWeights[$0, default: 0], b = genreWeights[$1, default: 0]
            return a == b ? $0.rawValue < $1.rawValue : a > b
        }
    }

    init(report: KyroRadioActivityReport?, favorites: [KyroRadioStation], recent: [KyroRadioStation]) {
        known = Set((favorites + recent).map(\.id)).union(report?.stations.map(\.id) ?? [])
        func durationWeight(_ seconds: Double) -> Double { log1p(seconds / 60) * 3 }
        var genres: [KyroRadioGenre: Double] = [:]
        var sources: [String: Double] = [:]
        for rank in report?.genres ?? [] {
            if let genre = KyroRadioGenre(rawValue: rank.id) { genres[genre] = durationWeight(rank.seconds) }
        }
        for rank in report?.sources ?? [] { sources[rank.id] = durationWeight(rank.seconds) }
        let saved = Dictionary((favorites + recent).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        anchor = report?.stations.lazy.compactMap { saved[$0.id] }.first
            ?? recent.first(where: { !KyroRadioGenre.genres(for: $0).isEmpty })
            ?? favorites.first
        var counted = Set<String>()
        for (stations, weight) in [(favorites, 3.0), (recent, 1.0)] {
            for station in stations.prefix(20) where counted.insert(station.id).inserted {
                for genre in KyroRadioGenre.genres(for: station) { genres[genre, default: 0] += weight }
                sources[Self.source(station), default: 0] += weight
            }
        }
        genreWeights = genres
        sourceWeights = sources
    }

    static func source(_ station: KyroRadioStation) -> String { station.customSourceName ?? station.iptv?.collection.title ?? "Internet Radio" }
}

enum KyroRadioPersonalization {
    struct Result: Sendable {
        var shelves: [KyroRadioDiscoverSection: [KyroRadioStation]] = [:]
        var genres: [KyroRadioGenre] = []
        var anchorTitle: String?
    }

    static func rank(_ candidates: [KyroRadioStation], taste: KyroRadioTaste, dismissed: Set<String>,
                     layout: KyroRadioDiscoverLayout) -> Result {
        struct Candidate {
            let station: KyroRadioStation
            let genres: Set<KyroRadioGenre>
            let source: String
            let score: Double
        }
        let anchorGenres = taste.anchor.map(KyroRadioGenre.genres(for:)) ?? []
        let anchorSource = taste.anchor.map(KyroRadioTaste.source)
        var ids = taste.known.union(dismissed)
        var syndications = Set<String>()
        let pool = candidates.prefix(400).compactMap { station -> Candidate? in
            guard !station.playbackCandidates.isEmpty, ids.insert(station.id).inserted else { return nil }
            // Different directory records carrying the same feed aren't two
            // recommendations. URLs are compared only in memory.
            let stream = station.playbackCandidates.first?.absoluteString ?? ""
            guard syndications.insert(stream).inserted else { return nil }
            let genres = KyroRadioGenre.genres(for: station)
            let source = KyroRadioTaste.source(station)
            let match = genres.map { taste.genreWeights[$0, default: 0] }.max() ?? 0
            let score = match * 2 + min(12, taste.sourceWeights[source, default: 0]) * 0.25
            return .init(station: station, genres: genres, source: source, score: score)
        }
        var used = Set<String>()
        func pick(_ sorted: [Candidate], limit: Int) -> [KyroRadioStation] {
            var chosen: [KyroRadioStation] = []
            var sources: [String: Int] = [:]
            for pass in 0...1 {
                for item in sorted where chosen.count < limit && !used.contains(item.station.id) {
                    if pass == 0, sources[item.source, default: 0] >= 3 { continue }
                    used.insert(item.station.id)
                    sources[item.source, default: 0] += 1
                    chosen.append(item.station)
                }
            }
            return chosen
        }

        let visible = Set(layout.visible)
        var result = Result()
        if layout.personalized {
            let ranked = pool.sorted { $0.score == $1.score ? $0.station.id < $1.station.id : $0.score > $1.score }
            if visible.contains(.because), let anchor = taste.anchor, !anchorGenres.isEmpty {
                result.anchorTitle = KyroRadioStationPresentation.title(anchor)
                result.shelves[.because] = pick(ranked.filter { !$0.genres.isDisjoint(with: anchorGenres) }
                    .sorted {
                        let a = $0.genres.intersection(anchorGenres).count, b = $1.genres.intersection(anchorGenres).count
                        if a != b { return a > b }
                        if ($0.source == anchorSource) != ($1.source == anchorSource) { return $0.source == anchorSource }
                        return $0.score == $1.score ? $0.station.id < $1.station.id : $0.score > $1.score
                    }, limit: visible.contains(.recommended) ? 4 : 8)
            }
            if visible.contains(.recommended) {
                result.shelves[.recommended] = pick(ranked.filter { $0.score > 0 }, limit: 8)
            }
            result.genres = Array(taste.genres.prefix(6))
        }
        if visible.contains(.newStations) { result.shelves[.newStations] = pick(pool, limit: 8) }
        return result
    }
}
#endif
