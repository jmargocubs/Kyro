#if os(tvOS) || KYRO_STANDALONE_TESTS
// Marquee Experimental 4: ported from kyro/ios a0bca123 (iPhone). Keep behavior in step with the iPhone copy.
import Foundation

/// Prefer WNUR's published progressive endpoint over the failing HLS entry
/// in the iHeart feed. Keep the feed URL as an alternative, and never rewrite
/// changed addresses, other source IDs, or streams with explicit headers.
enum KyroIHeartStreamOverride {
    static func playbackStation(_ station: KyroRadioStation, usesIHeartServices: Bool) -> KyroRadioStation {
        guard usesIHeartServices, station.customGuideID == "15286", station.streamHeaders == nil,
              station.streamURL?.absoluteString == "https://stream.rcs.revma.com/w4pmmfkdx4zuv/hls.m3u8",
              let official = URL(string: "https://stream.rcs.revma.com/w4pmmfkdx4zuv") else { return station }
        var copy = station
        copy.resolvedURL = official
        copy.codec = "MP3"
        copy.isHLS = false
        copy.homepage = copy.homepage ?? URL(string: "https://www.wnur.org/")
        return copy
    }
}

// Build 159: rules that make custom sources (iHeartRadio first) behave like
// Radio's built-in services. Pure, so the host checks cover them with the real
// 7,044-station feed and recorded provider responses.

// MARK: - Provider now playing (iHeartRadio)

/// One verified "now playing" answer from a provider's own metadata service.
struct KyroRadioProviderTrack: Equatable, Sendable {
    let track: KyroRadioTrack
    let start: Date?
    let end: Date?
    let artworkURL: URL?
}

/// iHeartRadio's live metadata, the service its own apps use:
/// `api.iheart.com/api/v3/live-meta/stream/<station id>/currentTrackMeta`.
/// The station ID is the playlist's numeric `tvg-id`. Only `status: match`
/// answers (Gracenote-identified recordings) are songs; anything else is
/// talk, an ad or a jingle.
enum KyroIHeartNowPlaying {
    static func url(stationID: String) -> URL? {
        guard !stationID.isEmpty, stationID.count <= 9, stationID.allSatisfy(\.isNumber) else { return nil }
        return URL(string: "https://api.iheart.com/api/v3/live-meta/stream/\(stationID)/currentTrackMeta")
    }

    private struct Payload: Decodable {
        let title: String?
        let artist: String?
        let album: String?
        let imagePath: String?
        let startTime: Double?
        let endTime: Double?
        let status: String?
    }

    /// nil when the answer isn't a matched song (or isn't valid JSON).
    static func parse(_ data: Data, stationName: String, now: Date = Date()) -> KyroRadioProviderTrack? {
        guard data.count <= 65_536, let payload = try? JSONDecoder().decode(Payload.self, from: data),
              payload.status?.lowercased() == "match",
              let parsed = KyroRadioTrackParser.timed(title: payload.title, artist: payload.artist, album: payload.album,
                                                      stationName: stationName),
              parsed.artist != nil else { return nil }
        func date(_ value: Double?) -> Date? {
            guard let value, value > 0 else { return nil }
            // currentTrackMeta answers in milliseconds, trackHistory in seconds.
            return Date(timeIntervalSince1970: value > 10_000_000_000 ? value / 1000 : value)
        }
        let end = date(payload.endTime)
        if let end, end < now.addingTimeInterval(-30) { return nil }   // a stale answer is no song
        var track = parsed
        track.source = .provider
        let artwork = payload.imagePath.flatMap(URL.init(string:)).flatMap { url -> URL? in
            guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let host = parts.host?.lowercased(), host == "image.iheart.com" || host.hasSuffix(".iheart.com") else { return nil }
            parts.scheme = "https"
            return parts.url
        }
        track.artworkURL = artwork
        return .init(track: track, start: date(payload.startTime), end: end, artworkURL: artwork)
    }

    /// When to ask again: just after the song's reported end, never sooner
    /// than 15 s or later than 4 minutes; 60 s when nothing was playing;
    /// growing back-off after errors. One request per song, not a fixed poll.
    static func nextCheck(after answer: KyroRadioProviderTrack?, failures: Int, now: Date = Date()) -> TimeInterval {
        if failures > 0 { return min(300, 30 * pow(2, Double(failures - 1))) }
        guard let end = answer?.end else { return 60 }
        return min(240, max(15, end.timeIntervalSince(now) + 3))
    }

    /// After this many failures in a row, Radio falls back to stream metadata.
    static let maxFailures = 4
}

// MARK: - Provider directory (iHeartRadio)

/// What iHeartRadio's own station directory says about one station, matched
/// by the same station ID the playlist carries. Never guessed from names.
struct KyroRadioStationDetails: Codable, Equatable, Sendable {
    var genres: [String]
    var city: String?
    var state: String?
    var callSign: String?
    var frequency: String?
}

enum KyroIHeartDirectory {
    static let batchSize = 500
    static let refreshInterval: TimeInterval = 7 * 86_400

    static func url(ids: [String]) -> URL? {
        let clean = ids.filter { !$0.isEmpty && $0.count <= 9 && $0.allSatisfy(\.isNumber) }
        guard !clean.isEmpty, clean.count <= batchSize else { return nil }
        return URL(string: "https://api.iheart.com/api/v2/content/liveStations?id=\(clean.joined(separator: ","))&limit=\(clean.count)")
    }

    private struct Page: Decodable {
        struct Hit: Decodable {
            struct Genre: Decodable { let name: String? }
            struct Market: Decodable { let city: String?; let stateAbbreviation: String?; let primary: Bool? }
            let id: Int
            let callLetters: String?
            let freq: String?
            let band: String?
            let genres: [Genre]?
            let markets: [Market]?
        }
        let hits: [Hit]
    }

    /// Details by station ID, only for IDs that were asked for.
    static func parse(_ data: Data, requested: Set<String>) -> [String: KyroRadioStationDetails] {
        guard data.count <= 4_000_000, let page = try? JSONDecoder().decode(Page.self, from: data) else { return [:] }
        var result: [String: KyroRadioStationDetails] = [:]
        for hit in page.hits where requested.contains(String(hit.id)) {
            let market = hit.markets?.first { $0.primary == true } ?? hit.markets?.first
            let genres = (hit.genres ?? []).compactMap { $0.name?.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && $0.count <= 40 }.prefix(4)
            let frequency = [hit.freq, hit.band].compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            result[String(hit.id)] = .init(genres: Array(genres), city: market?.city.map { String($0.prefix(60)) },
                                           state: market?.stateAbbreviation.map { String($0.prefix(4)) },
                                           callSign: hit.callLetters.map { String($0.prefix(12)) },
                                           frequency: frequency.count == 2 ? frequency.joined(separator: " ") : nil)
        }
        return result
    }

    /// The station with directory details applied: genres become tags (so
    /// genre browsing, Favorite Genres and statistics see them), the market
    /// becomes the location.
    static func apply(_ details: KyroRadioStationDetails?, to station: KyroRadioStation) -> KyroRadioStation {
        guard let details else { return station }
        var copy = station
        if copy.tags.isEmpty { copy.tags = details.genres.map { $0.lowercased() } }
        if let state = details.state, copy.state.isEmpty { copy.state = state }
        if copy.countryCode.isEmpty, details.state != nil { copy.countryCode = "US"; copy.country = "United States" }
        copy.customCity = details.city
        return copy
    }
}

// MARK: - Scheduled programming

/// XMLTV entries worth showing. The iHeartRadio guide (checked 2026-11-29)
/// has 35,220 entries and every one is a 24-hour block titled with the
/// station's own name, so none says anything new; entries like that are
/// hidden instead of repeated under each station.
enum KyroRadioProgrammeFilter {
    static func informative(_ programme: KyroRadioProgramme, stationName: String) -> Bool {
        let title = KyroRadioTrackParser.fold(programme.title)
        guard title.count >= 2, programme.end.timeIntervalSince(programme.start) <= 6 * 3_600 else { return false }
        let name = KyroRadioTrackParser.fold(stationName)
        let clean = KyroRadioTrackParser.fold(KyroRadioStationName(stationName).title)
        return !(title == name || title == clean || name.contains(title) || title.contains(clean))
    }

    /// The entry on now and the next one, informative only, no duplicates.
    static func current(_ programmes: [KyroRadioProgramme], stationName: String, now: Date = Date())
        -> (now: KyroRadioProgramme?, next: KyroRadioProgramme?) {
        var seen = Set<String>()
        let useful = programmes.filter { $0.end > now && informative($0, stationName: stationName) }
            .sorted { $0.start < $1.start }
            .filter { seen.insert("\($0.start.timeIntervalSince1970)|\($0.title)").inserted }
        let current = useful.first { $0.start <= now }
        let next = useful.first { $0.start > now }
        return (current, next)
    }
}

// MARK: - Song recognition policy (ShazamKit fallback)

/// When an opt-in recognition window runs, and when a recognised song counts.
/// A match shows at once; it is recorded in Recently Played Songs and
/// listening statistics only when a second window confirms the same song.
enum KyroRadioRecognitionStatus: String, Equatable, Sendable {
    case waiting, listening, requesting, noTap, noSamples, invalidAudio, noResponse, serviceError, noMatch, identified, confirmed

    var message: String {
        switch self {
        case .waiting: "Waiting for station audio."
        case .listening: "Listening to the station."
        case .requesting: "Checking the audio with Shazam."
        case .noTap: "This playback route does not provide audio samples for song identification."
        case .noSamples: "The player did not deliver enough audio to identify a song."
        case .invalidAudio: "Shazam could not use the audio format supplied by the player."
        case .noResponse: "Shazam did not respond in time."
        case .serviceError: "Shazam could not complete the request. See playback diagnostics for the error code."
        case .noMatch: "No usable song match yet."
        case .identified: "Song identified. A second match is needed to record it in history."
        case .confirmed: "Song match confirmed."
        }
    }
}

struct KyroRadioRecognitionPolicy: Equatable, Sendable {
    enum Outcome: Equatable, Sendable { case match(String), noMatch, failed(permanent: Bool) }

    /// Seconds of audio one window may use before giving up.
    // Both Shazam catalogs cap query signatures at 12 seconds. Leave headroom
    // for differences between submitted PCM duration and fingerprint duration.
    static let windowSeconds: Double = 10
    private(set) var misses = 0
    private(set) var lastIdentity: String?
    private(set) var confirmations = 0
    private(set) var disabled = false

    /// Records `outcome`; returns the delay before the next window, or nil to stop.
    mutating func record(_ outcome: Outcome) -> TimeInterval? {
        switch outcome {
        case .match(let identity):
            misses = 0
            confirmations = identity == lastIdentity ? confirmations + 1 : 1
            lastIdentity = identity
            // Songs run ~3–4 minutes: check again in 75 s, a little longer once confirmed.
            return confirmations >= 2 ? 120 : 75
        case .noMatch:
            misses += 1
            lastIdentity = nil
            confirmations = 0
            return [45.0, 90, 180, 300][min(misses - 1, 3)]
        case .failed(let permanent):
            lastIdentity = nil
            confirmations = 0
            if permanent { disabled = true; return nil }
            misses += 1
            return 300
        }
    }

    var isConfirmed: Bool { confirmations >= 2 }
}

// MARK: - Custom source browsing

/// One prepared list for a source page: built off the main thread once per
/// feed refresh, then filtered without re-reading the feed.
struct KyroRadioCustomSourceIndex: Sendable {
    enum Sort: String, CaseIterable, Identifiable, Sendable {
        case name, frequency, callSign
        var id: String { rawValue }
        var title: String {
            switch self {
            case .name: "Name"
            case .frequency: "Frequency"
            case .callSign: "Call Sign"
            }
        }
    }

    struct Entry: Sendable {
        let station: KyroRadioStation
        let name: KyroRadioStationName
        let search: String
        let genres: Set<KyroRadioGenre>
        let state: String?
    }

    let entries: [Entry]
    let genres: [KyroRadioGenre]
    let states: [String]
    let groups: [String]

    init(_ stations: [KyroRadioStation]) {
        entries = stations.map { station in
            let name = KyroRadioStationName(station.name)
            let search = KyroRadioTrackParser.fold([station.name, station.state, KyroRadioGeography.regionName(station.state), station.customCity ?? ""]
                .joined(separator: " ") + " " + station.tags.joined(separator: " ")).lowercased()
            return Entry(station: station, name: name, search: search, genres: KyroRadioGenre.genres(tags: station.tags),
                         state: station.state.isEmpty ? nil : station.state)
        }
        let genreCounts = entries.reduce(into: [KyroRadioGenre: Int]()) { counts, entry in entry.genres.forEach { counts[$0, default: 0] += 1 } }
        genres = KyroRadioGenre.allCases.filter { genreCounts[$0, default: 0] > 0 }
        states = Array(Set(entries.compactMap(\.state))).sorted()
        // Only categories that actually divide the list.
        let groupSet = Set(stations.compactMap(\.customGroup).filter { !$0.isEmpty })
        groups = groupSet.count > 1 ? groupSet.sorted() : []
    }

    struct Filter: Equatable, Sendable {
        var text = ""
        var genre: KyroRadioGenre?
        var state: String?
        var group: String?
        var sort: Sort = .name
        /// nil: every station; otherwise only these IDs (favorites, recent), in this order.
        var only: [String]?
    }

    func stations(_ filter: Filter) -> [KyroRadioStation] {
        let needle = KyroRadioTrackParser.fold(filter.text.trimmingCharacters(in: .whitespacesAndNewlines)).lowercased()
        var pool = entries
        if let only = filter.only {
            let byID = Dictionary(entries.map { ($0.station.id, $0) }, uniquingKeysWith: { a, _ in a })
            pool = only.compactMap { byID[$0] }
        }
        let matching = pool.filter { entry in
            (needle.isEmpty || entry.search.contains(needle))
                && (filter.genre == nil || entry.genres.contains(filter.genre!))
                && (filter.state == nil || entry.state == filter.state)
                && (filter.group == nil || entry.station.customGroup == filter.group)
        }
        guard filter.only == nil else { return matching.map(\.station) }
        let sorted: [Entry]
        switch filter.sort {
        case .name:
            sorted = matching.sorted { $0.name.title.localizedStandardCompare($1.name.title) == .orderedAscending }
        case .frequency:
            sorted = matching.sorted {
                switch ($0.name.sortKey, $1.name.sortKey) {
                case let (a?, b?) where a != b: return a < b
                case (.some, nil): return true
                case (nil, .some): return false
                default: return $0.name.title.localizedStandardCompare($1.name.title) == .orderedAscending
                }
            }
        case .callSign:
            sorted = matching.sorted { ($0.name.callSign ?? "~" + $0.name.title) < ($1.name.callSign ?? "~" + $1.name.title) }
        }
        return sorted.map(\.station)
    }
}
#endif
