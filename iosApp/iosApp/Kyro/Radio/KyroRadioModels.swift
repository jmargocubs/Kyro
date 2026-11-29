#if os(iOS) || KYRO_STANDALONE_TESTS
import Foundation

// Build 128: Internet radio from the free Radio Browser directory
// (https://api.radio-browser.info). Field names below are the API's own,
// confirmed against live responses on 2026-11-25.

/// Build 139: where an IPTV music channel came from. Present only on stations
/// built from the listener's IPTV catalog; Radio Browser stations have none.
/// Such a station is never written to Radio's own favorites or history (its
/// stream address may carry provider credentials); Radio keeps a reference by
/// channel ID instead, and resolves the stream from the catalog when played.
struct KyroIPTVStationSource: Codable, Hashable, Sendable {
    let providerID: UUID
    let providerName: String
    let channelID: String
    let collection: KyroMusicCollection
    let category: String
    let guideID: String?
}

/// One Radio Browser station: only the fields Kyro shows or plays.
/// `id` is Radio Browser's `stationuuid`, the station's stable identity.
/// IPTV music channels (Build 139) use their catalog channel ID and `iptv`.
struct KyroRadioStation: Codable, Hashable, Identifiable, Sendable {
    let id: String
    var name: String
    var streamURL: URL?
    var resolvedURL: URL?
    var homepage: URL?
    var favicon: URL?
    var tags: [String]
    var country: String
    var countryCode: String
    var state: String
    var language: String
    var codec: String
    var bitrate: Int
    var isHLS: Bool
    var lastCheckOK: Bool
    /// Build 139: set for IPTV music channels only. Optional, so stations saved
    /// by earlier builds decode unchanged.
    var iptv: KyroIPTVStationSource? = nil
    var customSourceID: UUID? = nil
    var customSourceName: String? = nil
    var customGuideID: String? = nil
    var customGroup: String? = nil
    var streamHeaders: [String: String]? = nil

    /// Longest name, tag or place Kyro keeps from a directory row.
    static let maxTextLength = 200

    init(id: String, name: String, streamURL: URL?, resolvedURL: URL? = nil, homepage: URL? = nil,
         favicon: URL? = nil, tags: [String] = [], country: String = "", countryCode: String = "",
         state: String = "", language: String = "", codec: String = "", bitrate: Int = 0,
         isHLS: Bool = false, lastCheckOK: Bool = true) {
        self.id = id
        self.name = name
        self.streamURL = streamURL
        self.resolvedURL = resolvedURL
        self.homepage = homepage
        self.favicon = favicon
        self.tags = tags
        self.country = country
        self.countryCode = countryCode
        self.state = state
        self.language = language
        self.codec = codec
        self.bitrate = bitrate
        self.isHLS = isHLS
        self.lastCheckOK = lastCheckOK
    }

    /// A directory row, or nil when it has no stable UUID, no name or no
    /// usable http(s) stream.
    init?(payload: KyroRadioStationPayload) {
        guard let rawID = payload.stationuuid, let uuid = UUID(uuidString: rawID) else { return nil }
        let name = Self.clean(payload.name)
        guard !name.isEmpty else { return nil }
        let stream = Self.webURL(payload.url)
        let resolved = Self.webURL(payload.url_resolved)
        guard stream != nil || resolved != nil else { return nil }
        self.init(
            id: uuid.uuidString.lowercased(), name: name, streamURL: stream, resolvedURL: resolved,
            homepage: Self.webURL(payload.homepage), favicon: Self.webURL(payload.favicon),
            tags: Self.tags(payload.tags), country: Self.clean(payload.country),
            countryCode: Self.clean(payload.countrycode).uppercased(), state: Self.clean(payload.state),
            language: Self.clean(payload.language), codec: Self.clean(payload.codec),
            bitrate: max(0, min(payload.bitrate ?? 0, 10_000)), isHLS: payload.hls == 1,
            lastCheckOK: payload.lastcheckok.map { $0 == 1 } ?? true)
    }

    /// Streams to try, best first: Radio Browser's resolved URL is preferred
    /// (its integration guidance), and an https address before http. IPTV
    /// channels (Build 140) play their own address first, then the optional
    /// HLS fallback.
    var playbackCandidates: [URL] {
        var seen = Set<String>()
        if iptv != nil {
            return [streamURL, resolvedURL].compactMap { $0 }.filter { seen.insert($0.absoluteString).inserted }
        }
        let ordered = [resolvedURL, streamURL].compactMap { $0 }
        return (ordered.filter { $0.scheme == "https" } + ordered.filter { $0.scheme == "http" })
            .filter { seen.insert($0.absoluteString).inserted }
    }

    /// Formats the iOS audio stack plays: MP3, AAC and HLS. Streams the
    /// directory labels as unknown are tried; Ogg, Opus, FLAC and WMA are not.
    var isPlayable: Bool {
        guard !playbackCandidates.isEmpty else { return false }
        if isHLS { return true }
        let codec = codec.uppercased()
        if codec.isEmpty || codec == "UNKNOWN" { return true }
        return codec.contains("MP3") || codec.contains("AAC")
    }

    var location: String {
        if let customSourceName { return customSourceName }
        if let iptv { return [iptv.collection.title, iptv.providerName].filter { !$0.isEmpty }.joined(separator: " · ") }
        let parts = [state, country.isEmpty ? countryCode : country].filter { !$0.isEmpty }
        return parts.joined(separator: ", ")
    }

    /// Format and quality, e.g. "MP3 · 128 kbps" or "HLS".
    var formatLine: String? {
        var parts: [String] = []
        if isHLS { parts.append("HLS") } else if !codec.isEmpty, codec.uppercased() != "UNKNOWN" { parts.append(codec.uppercased()) }
        if bitrate > 0 { parts.append("\(bitrate) kbps") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Search across a saved station's own fields (Library search).
    func matches(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        return ([name, state, country, language] + tags).contains {
            $0.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    static func clean(_ value: String?) -> String {
        String((value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxTextLength))
    }

    /// An http(s) URL with a host, or nil. Every other scheme (file, rtsp,
    /// mms, javascript, data) is refused.
    static func webURL(_ raw: String?) -> URL? {
        let text = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 2048, let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    static func tags(_ raw: String?) -> [String] {
        var seen = Set<String>()
        return (raw ?? "").split(separator: ",")
            .map { clean(String($0)).lowercased() }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .prefix(12).map { $0 }
    }
}

/// Radio Browser's station JSON. Every field is optional so one odd row never
/// fails a whole page.
struct KyroRadioStationPayload: Decodable, Sendable {
    var stationuuid: String?
    var name: String?
    var url: String?
    var url_resolved: String?
    var homepage: String?
    var favicon: String?
    var tags: String?
    var country: String?
    var countrycode: String?
    var state: String?
    var language: String?
    var codec: String?
    var bitrate: Int?
    var hls: Int?
    var lastcheckok: Int?
}

/// Decodes each array element on its own, skipping the ones that don't fit.
struct KyroRadioLossyArray<Element: Decodable>: Decodable {
    var elements: [Element]
    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var result: [Element] = []
        while !container.isAtEnd {
            if let element = try? container.decode(Element.self) {
                result.append(element)
            } else {
                _ = try? container.decode(KyroRadioSkip.self)
            }
        }
        elements = result
    }
}

private struct KyroRadioSkip: Decodable {}

/// A country, state, language or genre with its station count, for filters
/// and browsing.
struct KyroRadioFacet: Codable, Hashable, Identifiable, Sendable {
    /// What the API filters on: a country's ISO code, a state's name, a
    /// language's name, a tag.
    let value: String
    let title: String
    let stationCount: Int
    var id: String { value }

    struct Payload: Decodable, Sendable {
        var name: String?
        var iso_3166_1: String?
        var iso_639: String?
        var stationcount: Int?
    }

    enum Kind: String, Sendable { case country, state, language, tag }

    init(value: String, title: String, stationCount: Int) {
        self.value = value
        self.title = title
        self.stationCount = stationCount
    }

    init?(payload: Payload, kind: Kind) {
        let name = KyroRadioStation.clean(payload.name)
        guard !name.isEmpty, (payload.stationcount ?? 0) > 0 else { return nil }
        switch kind {
        case .country:
            let code = KyroRadioStation.clean(payload.iso_3166_1).uppercased()
            guard code.count == 2, code.allSatisfy(\.isLetter) else { return nil }
            self.init(value: code, title: name, stationCount: payload.stationcount ?? 0)
        case .language:
            self.init(value: name.lowercased(), title: name.capitalized, stationCount: payload.stationcount ?? 0)
        case .state, .tag:
            self.init(value: name, title: kind == .tag ? name.capitalized : name, stationCount: payload.stationcount ?? 0)
        }
    }
}

/// One Discover request. Filters combine; the API matches `name`, `state` and
/// `tag` as substrings and `countrycode`/`language` exactly.
struct KyroRadioQuery: Hashable, Sendable {
    enum Ranking: String, Hashable, Sendable {
        case popularity = "clickcount"
        case communityVotes = "votes"
    }
    enum Field: String, CaseIterable, Hashable, Sendable {
        /// Station names; call signs are part of the name ("WGN 720").
        case name
        case genre
        case location

        var title: String {
            switch self {
            case .name: "Name"
            case .genre: "Genre"
            case .location: "Location"
            }
        }
    }

    var text = ""
    var field: Field = .name
    /// ISO 3166-1 code, nil for worldwide.
    var countryCode: String?
    var state: String?
    var language: String?
    var tag: String?
    var ranking: Ranking = .popularity

    static let pageSize = 40
    static let maxTextLength = 100

    var trimmedText: String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxTextLength))
    }

    /// Popular stations first; broken streams left out by the server.
    func queryItems(offset: Int, limit: Int = pageSize) -> [URLQueryItem] {
        var items: [URLQueryItem] = []
        let text = trimmedText
        var state = state
        var tag = tag
        var name: String?
        if !text.isEmpty {
            switch field {
            case .name: name = text
            case .genre: tag = text.lowercased()
            case .location: state = text
            }
        }
        if let name { items.append(.init(name: "name", value: name)) }
        if let tag, !tag.isEmpty { items.append(.init(name: "tag", value: tag)) }
        if let countryCode, !countryCode.isEmpty { items.append(.init(name: "countrycode", value: countryCode)) }
        if let state, !state.isEmpty { items.append(.init(name: "state", value: state)) }
        if let language, !language.isEmpty { items.append(.init(name: "language", value: language)) }
        items += [
            .init(name: "hidebroken", value: "true"),
            .init(name: "order", value: ranking.rawValue),
            .init(name: "reverse", value: "true"),
            .init(name: "offset", value: String(max(0, offset))),
            .init(name: "limit", value: String(max(1, min(limit, 100)))),
        ]
        return items
    }

    /// The usual starting points, without location permission.
    static func unitedStates() -> Self { .init(countryCode: "US") }
    static func illinois() -> Self { .init(countryCode: "US", state: "Illinois") }
    static func worldwide() -> Self { .init() }
}

/// `.pls` and `.m3u` playlists that some stations list instead of a stream.
enum KyroRadioPlaylist {
    static let maxBytes = 64 * 1024

    static func isPlaylist(_ url: URL) -> Bool {
        ["pls", "m3u"].contains(url.pathExtension.lowercased())
    }

    /// Stream URLs from a playlist, in order (http/https only, at most ten).
    static func entries(_ data: Data) -> [URL] {
        guard data.count <= maxBytes, let text = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1) else { return [] }
        var result: [URL] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix("[") else { continue }
            var candidate = line
            if let equals = line.firstIndex(of: "="), line.lowercased().hasPrefix("file") {
                candidate = String(line[line.index(after: equals)...])
            } else if line.contains("=") {
                continue
            }
            if let url = KyroRadioStation.webURL(candidate), !result.contains(url) {
                result.append(url)
            }
            if result.count == 10 { break }
        }
        return result
    }
}

/// Song, artist and album of what a station is playing now (Build 155 adds
/// album and source). Nothing is invented: every field comes from the
/// stream's own metadata or a guide entry that names a single song
/// (`KyroRadioTrackParser`). Parsing lives in KyroRadioTrackMetadata.swift.
struct KyroRadioTrack: Equatable, Sendable {
    /// Where the song details came from.
    enum Source: String, Codable, Equatable, Sendable {
        /// Shoutcast/Icecast `StreamTitle` (ICY in-band metadata).
        case icy
        /// Timed ID3 or other HLS metadata in the stream.
        case timedMetadata
        /// The provider's programme guide naming one song for a few minutes.
        case guide

        var title: String {
            switch self {
            case .icy: "Stream metadata (ICY)"
            case .timedMetadata: "Stream metadata (ID3)"
            case .guide: "Programme guide"
            }
        }
    }

    let title: String
    let artist: String?
    var album: String? = nil
    var source: Source = .icy

    init(title: String, artist: String?, album: String? = nil, source: Source = .icy) {
        self.title = title
        self.artist = artist
        self.album = album
        self.source = source
    }

    /// The ICY `StreamTitle` reading kept from Build 128 ("Artist - Title").
    init?(streamTitle raw: String?, stationName: String) {
        guard let parsed = KyroRadioTrackParser.icy(raw, stationName: stationName) else { return nil }
        self = parsed
    }
}

/// Build 155: reads song details from what a stream or guide actually says.
/// Every reader refuses rather than guesses: an empty or generic value, the
/// station's or channel's own name, an address, or an announcement such as
/// "Commercial Break" is not a song.
enum KyroRadioTrackParser {
    /// Values stations send between songs, or as filler.
    static let genericValues: Set<String> = [
        "unknown", "unknown artist", "unknown title", "untitled", "n/a", "na", "none", "null", "-", "--",
        "live", "on air", "onair", "now playing", "advertisement", "advert", "commercial", "commercial break",
        "ad break", "ads", "station id", "station identification", "jingle", "promo", "news", "talk", "weather",
        "traffic", "sports", "music", "radio", "stream", "track", "audio", "song", "artist", "title",
        "listen live", "live stream", "streaming",
    ]
    static let maxLength = 160

    // MARK: ICY

    /// A Shoutcast/Icecast `StreamTitle`: "Artist - Title". Triton/iHeart
    /// style values (`Artist - text="Title" song_spot="M" …`) are read by
    /// their fields; one marked as a spot other than music (`song_spot` not
    /// "M") is not a song.
    static func icy(_ raw: String?, stationName: String) -> KyroRadioTrack? {
        let value = clean(raw)
        guard !value.isEmpty else { return nil }
        switch tagged(value, stationName: stationName) {
        case .song(let track): return track
        case .notSong: return nil
        case .untagged: break
        }
        guard acceptable(value, names: [stationName]) else { return nil }
        if let (artist, title) = split(value) {
            // "Station - Live" or "Station - Morning Show" is branding, not a song.
            guard acceptable(title, names: [stationName]), fold(artist) != fold(stationName) else { return nil }
            let artist = acceptable(artist, names: [stationName]) ? artist : nil
            return KyroRadioTrack(title: title, artist: artist, source: .icy)
        }
        return KyroRadioTrack(title: value, artist: nil, source: .icy)
    }

    private enum Tagged { case untagged, notSong, song(KyroRadioTrack) }

    /// Triton-style values that carry a `text="…"` field.
    private static func tagged(_ value: String, stationName: String) -> Tagged {
        let fields = attributes(value)
        guard let text = fields["text"] else { return .untagged }
        if let spot = fields["song_spot"]?.uppercased(), !spot.isEmpty, spot != "M" { return .notSong }
        let title = clean(text)
        guard acceptable(title, names: [stationName]) else { return .notSong }
        var artist = fields["artist"].map(clean)
        if artist == nil || artist?.isEmpty == true, let range = value.range(of: " - text=") {
            artist = clean(String(value[..<range.lowerBound]))
        }
        let album = fields["album"].map(clean).flatMap { acceptable($0, names: [stationName]) ? $0 : nil }
        let named = artist.flatMap { acceptable($0, names: [stationName, title]) ? $0 : nil }
        return .song(KyroRadioTrack(title: title, artist: named, album: album, source: .icy))
    }

    /// `key="value"` pairs, keys lowercased.
    static func attributes(_ value: String) -> [String: String] {
        var result: [String: String] = [:]
        var scanner = Substring(value)
        while let equals = scanner.range(of: "=\"") {
            let keyStart = scanner[..<equals.lowerBound].lastIndex(where: { $0 == " " }).map { scanner.index(after: $0) } ?? scanner.startIndex
            let key = scanner[keyStart..<equals.lowerBound].lowercased()
            let rest = scanner[equals.upperBound...]
            guard let close = rest.firstIndex(of: "\"") else { break }
            if !key.isEmpty, result[key] == nil { result[key] = String(rest[..<close]) }
            scanner = rest[rest.index(after: close)...]
        }
        return result
    }

    // MARK: Timed metadata (HLS ID3, common keys)

    /// Title, artist and album items from timed metadata. A title that holds
    /// "Artist - Title" on its own is split like ICY.
    static func timed(title: String?, artist: String?, album: String?, stationName: String) -> KyroRadioTrack? {
        let names = [stationName]
        let title = clean(title)
        guard acceptable(title, names: names) else { return nil }
        let artist = clean(artist)
        let album = clean(album)
        let albumValue = acceptable(album, names: names + [title]) ? album : nil
        if acceptable(artist, names: names + [title]) {
            return KyroRadioTrack(title: title, artist: artist, album: albumValue, source: .timedMetadata)
        }
        if let (splitArtist, splitTitle) = split(title), acceptable(splitTitle, names: names),
           acceptable(splitArtist, names: names) {
            return KyroRadioTrack(title: splitTitle, artist: splitArtist, album: albumValue, source: .timedMetadata)
        }
        // Build 156: a bare title that is part of the station's own name
        // ("Hits 1" on "SiriusXM Hits 1", "KEXP" on "KEXP 90.3") is branding.
        guard !isPart(of: names, title) else { return nil }
        return KyroRadioTrack(title: title, artist: nil, album: albumValue, source: .timedMetadata)
    }

    /// `value` appears as whole words inside one of `names`.
    static func isPart(of names: [String], _ value: String) -> Bool {
        func words(_ text: String) -> String {
            " " + fold(text).lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ") + " "
        }
        let needle = words(value)
        guard needle.count > 2 else { return false }
        return names.contains { !$0.isEmpty && words($0).contains(needle) }
    }

    // MARK: Programme guide

    /// Longest guide entry read as one song. Music channel guides that list
    /// songs give each a few minutes; a generic block ("Today's Hits") runs
    /// half an hour or more and is never a song.
    static let guideSongRange: ClosedRange<TimeInterval> = 60...(15 * 60)

    /// A guide entry that names one song: short, and "A - B" with both sides
    /// real. Guides disagree on whether the artist comes first, so the whole
    /// line is kept as the title and no artist is assumed; artwork matching
    /// (`KyroRadioArtworkMatcher`) accepts either order.
    static func guide(title raw: String, duration: TimeInterval, channelNames: [String]) -> KyroRadioTrack? {
        guard guideSongRange.contains(duration) else { return nil }
        let value = clean(raw)
        guard acceptable(value, names: channelNames), let (left, right) = split(value),
              acceptable(left, names: channelNames), acceptable(right, names: channelNames) else { return nil }
        let lowered = fold(value)
        // A block named after the channel ("Hits 1 - Today's Hits") is not a song.
        guard !channelNames.map(fold).contains(where: { !$0.isEmpty && lowered.contains($0) }) else { return nil }
        return KyroRadioTrack(title: left + " - " + right, artist: nil, source: .guide)
    }

    // MARK: Shared rules

    static func split(_ value: String) -> (String, String)? {
        for separator in [" - ", " – ", " — "] {
            let parts = value.components(separatedBy: separator)
            guard parts.count >= 2 else { continue }
            let left = clean(parts[0])
            let right = clean(parts.dropFirst().joined(separator: separator))
            if !left.isEmpty, !right.isEmpty { return (left, right) }
        }
        return nil
    }

    static func acceptable(_ value: String, names: [String]) -> Bool {
        guard value.count >= 2, value.count <= maxLength else { return false }
        let folded = fold(value)
        guard !folded.isEmpty, !genericValues.contains(folded),
              folded.unicodeScalars.contains(where: CharacterSet.letters.contains),
              !folded.contains("://"), !folded.hasPrefix("www."), !folded.hasPrefix("http") else { return false }
        return !names.contains { !$0.isEmpty && fold($0) == folded }
    }

    static func clean(_ raw: String?) -> String {
        let scalars = (raw ?? "").unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }
        let text = String(String.UnicodeScalarView(scalars))
            .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        return String(text.prefix(maxLength + 1))
    }

    /// Lowercased, accents removed, outer punctuation trimmed.
    static func fold(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }
}
#endif
