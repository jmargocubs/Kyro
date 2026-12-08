#if os(tvOS) || KYRO_STANDALONE_TESTS
// Marquee Experimental 4: ported from kyro/ios a0bca123 (iPhone). Keep behavior in step with the iPhone copy.
import Foundation

/// Public, cached broadcast listings, not evidence of what an IPTV relay is playing.
/// See https://xmplaylist.com/docs. No station URL or account data leaves the device.
enum KyroXMPlaylist {
    struct Channel: Decodable, Equatable, Sendable {
        let id: String
        let name: String
        let number: String
        let deeplink: String
        /// Experimental 11: the directory's genres ("holiday") and one-line description, read for
        /// Radio search. Optional, so an older or trimmed directory still decodes.
        var genres: [String]? = nil
        var shortDescription: String? = nil
    }
    struct Directory: Decodable { let results: [Channel] }
    struct Play: Decodable, Sendable {
        struct Track: Decodable, Sendable { let title: String; let artists: [String] }
        struct Artwork: Decodable, Sendable { let albumImageLarge: String? }
        let channelId: String?
        let timestamp: String
        let track: Track
        let spotify: Artwork?
    }
    struct StationPage: Decodable { let channel: Channel; let results: [Play] }
    struct Listing: Sendable {
        let track: KyroRadioTrack
        let start: Date
        let expires: Date
    }

    /// A channel name without the brand and the provider's decorations. Experimental 11: the owner's
    /// provider names SiriusXM channels "Radio: Jolly Christmas", which read "radiojollychristmas"
    /// against the directory's "jollychristmas", so no SiriusXM channel there ever resolved. "Radio"
    /// and "SXM" are dropped everywhere (no two of the 180 directory channels collide without them,
    /// checked 2026-12-08), a leading region ("US:", "USA |") and a trailing quality ("HD") too.
    static func key(_ value: String) -> String {
        var words = KyroMusicClassifier.tokens(value).filter { !brandWords.contains($0) }
        while words.count > 1, let first = words.first, regionWords.contains(first) { words.removeFirst() }
        while words.count > 1, let last = words.last, qualityWords.contains(last) { words.removeLast() }
        return words.joined()
    }

    static let brandWords: Set<String> = ["siriusxm", "sirius", "xm", "sxm", "radio"]
    static let regionWords: Set<String> = ["us", "usa", "ca", "uk", "en"]
    static let qualityWords: Set<String> = ["hd", "fhd", "sd", "uhd", "4k", "hevc"]

    /// Search words the directory gives a resolved channel: its genres and short description.
    static func searchMetadata(name: String, guideID: String?, directory: [Channel]) -> [String] {
        guard let channel = resolve(name: name, guideID: guideID, directory: directory) else { return [] }
        return (channel.genres ?? []) + [channel.shortDescription ?? ""].filter { !$0.isEmpty }
    }

    /// Exact directory identity only. IPTV channel indices are NOT SiriusXM channel numbers.
    /// An explicit "Channel 5" / "Ch 5" / "#5" in the name must agree with the directory.
    static func resolve(name: String, guideID: String?, directory: [Channel]) -> Channel? {
        let pattern = #"(?i)(?:\bch(?:annel)?\.?\s*|#)(\d{1,4})\b"#
        let regex = try? NSRegularExpression(pattern: pattern)
        let range = NSRange(name.startIndex..., in: name)
        let numbers = regex?.matches(in: name, range: range).compactMap { match -> Int? in
            Range(match.range(at: 1), in: name).flatMap { Int(name[$0]) }
        } ?? []
        guard Set(numbers).count <= 1 else { return nil }
        let cleanName = regex?.stringByReplacingMatches(in: name, range: range, withTemplate: "") ?? name
        let guide = guideID?.lowercased().replacingOccurrences(of: #"\.us$"#, with: "", options: .regularExpression)
        let byName = directory.filter { key($0.name) == key(cleanName) || key($0.deeplink) == key(cleanName) }
        let byGuide = directory.filter { $0.deeplink == guide || $0.id == guide }
        // Conflicting explicit identities are not resolved by preferring one guess.
        if let first = byGuide.first, !byName.isEmpty, !byName.contains(first) { return nil }
        let matches = byGuide.isEmpty ? byName : byGuide
        guard matches.count == 1, let channel = matches.first,
              !channel.id.isEmpty, !channel.deeplink.isEmpty, Int(channel.number) != nil,
              numbers.first == nil || numbers.first == Int(channel.number) else { return nil }
        return channel
    }

    static func date(_ value: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }

    struct Evaluation {
        let listing: Listing?
        let reason: String
        var age: Int? = nil
    }

    /// This is the broadcaster's latest listing, not a measurement of relay playback.
    static func evaluate(_ data: Data, channel: Channel, now: Date) -> Evaluation {
        guard data.count <= 4_000_000, let page = try? JSONDecoder().decode(StationPage.self, from: data) else {
            return .init(listing: nil, reason: "station_decode")
        }
        guard page.channel.id == channel.id, page.channel.deeplink.lowercased() == channel.deeplink.lowercased(),
              page.channel.number == channel.number else { return .init(listing: nil, reason: "channel_mismatch") }
        let plays = page.results.filter { $0.channelId == nil || $0.channelId?.lowercased() == channel.deeplink.lowercased() }.compactMap { play -> (Play, Date)? in
            guard let start = date(play.timestamp) else { return nil }
            return (play, start)
        }.sorted { $0.1 > $1.1 }
        guard let newest = plays.first else { return .init(listing: nil, reason: "no_channel_play") }
        let age = now.timeIntervalSince(newest.1)
        guard (0..<360).contains(age) else {
            return .init(listing: nil, reason: age < 0 ? "future" : "expired", age: Int(age.rounded(.down)))
        }
        guard var track = KyroRadioTrackParser.timed(title: newest.0.track.title,
                    artist: newest.0.track.artists.joined(separator: ", "), album: nil, stationName: channel.name),
              track.artist != nil else { return .init(listing: nil, reason: "invalid_track", age: Int(age)) }
        track.source = .providerListing
        track.artworkURL = newest.0.spotify?.albumImageLarge.flatMap(URL.init(string:)).flatMap {
            $0.scheme == "https" && $0.host == "i.scdn.co" ? $0 : nil
        }
        return .init(listing: Listing(track: track, start: newest.1,
                                     expires: min(newest.1.addingTimeInterval(360), now.addingTimeInterval(120))),
                     reason: "eligible", age: Int(age))
    }

    static func listing(_ data: Data, channel: Channel, now: Date) -> Listing? {
        evaluate(data, channel: channel, now: now).listing
    }

    /// Experimental 11: the shortest wait between two listing requests for the playing channel. The
    /// server's `Cache-Control: max-age` (45 s, measured 2026-12-08) still applies when it is longer.
    /// Experimental 10 waited 120 s, so a new song could take two minutes to appear. One channel,
    /// only while it plays: about 37 KB a minute, against 1.45 MB every two minutes for `/api/feed`.
    static let stationFloor: TimeInterval = 60

    static func httpDate(_ value: String?) -> Date? {
        guard let value else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f.date(from: value)
    }

    static func freshness(_ response: HTTPURLResponse) -> TimeInterval {
        let fields = (response.value(forHTTPHeaderField: "Cache-Control") ?? "").lowercased().split(separator: ",")
        let maxAge = fields.compactMap { field -> Double? in
            let pair = field.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
            guard pair.count == 2, pair[0] == "max-age",
                  let value = Double(pair[1].replacingOccurrences(of: "\"", with: "")), value.isFinite, value >= 0 else { return nil }
            return value
        }.max() ?? 0
        let age = Double(response.value(forHTTPHeaderField: "Age") ?? "0") ?? .infinity
        guard age.isFinite, age >= 0 else { return 0 }
        return max(0, maxAge - age)
    }

    /// Honor cache freshness and both Retry-After formats; failures never cause a tight loop.
    static func wait(response: HTTPURLResponse?, now: Date, floor: TimeInterval, accepted: Bool = true) -> TimeInterval {
        guard let response else { return 600 }
        func seconds(_ text: String?) -> Double? {
            guard let text, let value = Double(text), value.isFinite, value >= 0 else { return nil }
            return value
        }
        let cache = response.value(forHTTPHeaderField: "Cache-Control")?.lowercased() ?? ""
        let ages = cache.split(separator: ",").compactMap { field -> Double? in
            let parts = field.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
            guard parts.count == 2, parts[0] == "max-age" else { return nil }
            return seconds(parts[1].replacingOccurrences(of: "\"", with: ""))
        }
        let age = seconds(response.value(forHTTPHeaderField: "Age")) ?? 0
        let retry = response.value(forHTTPHeaderField: "Retry-After")
        let retrySeconds = seconds(retry) ?? httpDate(retry)?.timeIntervalSince(now) ?? 0
        return max(response.statusCode == 200 && accepted ? floor : 600, (ages.max() ?? 0) - age, retrySeconds)
    }
}

/// One current-station request, only while a SiriusXM station is playing. No background catalog scan,
/// older-page crawl, second IPTV reader, credentials, or persistent storage.
actor KyroXMPlaylistClient {
    #if os(tvOS)
    static let shared = KyroXMPlaylistClient(log: { event, details in
        KyroLifecycleJournal.record("radio", "xm_" + event, details)
    })
    #endif
    struct Result: Sendable {
        let listing: KyroXMPlaylist.Listing?
        let delay: TimeInterval
        let reason: String
    }
    private var directory: [KyroXMPlaylist.Channel]?
    private var directoryValidUntil = Date.distantPast
    private var directoryRetry = Date.distantPast
    private var directoryFallbackUntil = Date.distantPast
    private var directoryLoading = false
    private var stationCache: (path: String, data: Data, usableUntil: Date)?
    private var nextStationRequest = Date.distantPast
    private var stationLoading = false
    private let session: URLSession
    private let now: @Sendable () -> Date
    private let log: @Sendable (String, String) -> Void

    init(session: URLSession = .init(configuration: .ephemeral), now: @escaping @Sendable () -> Date = { Date() },
         log: @escaping @Sendable (String, String) -> Void = { _, _ in }) {
        self.session = session
        self.now = now
        self.log = log
    }

    func current(name: String, guideID: String?) async -> Result {
        guard !Task.isCancelled else { return .init(listing: nil, delay: 120, reason: "cancelled") }
        guard let channels = await readDirectory() else {
            return .init(listing: nil, delay: delay(until: directoryRetry), reason: "directory_unavailable")
        }
        guard !Task.isCancelled else { return .init(listing: nil, delay: 120, reason: "cancelled") }
        guard let channel = KyroXMPlaylist.resolve(name: name, guideID: guideID, directory: channels) else {
            log("identity", "unresolved")
            return .init(listing: nil, delay: 120, reason: "identity_unresolved")
        }
        guard channel.deeplink.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            return .init(listing: nil, delay: 600, reason: "invalid_slug")
        }
        log("identity", "slug=\(channel.deeplink) number=\(Int(channel.number) ?? 0)")
        let result = await readStation(channel)
        log("track", "reason=\(result.reason) age_s=\(result.age.map(String.init) ?? "unknown")")
        return .init(listing: result.listing, delay: delay(until: nextStationRequest), reason: result.reason)
    }

    private func delay(until deadline: Date) -> TimeInterval {
        max(KyroXMPlaylist.stationFloor, deadline.timeIntervalSince(now()))
    }

    /// The directory for Radio search: the cached copy, or one bounded read under the same
    /// once-a-day floor and back-off as playback. Nil when it is unavailable; search goes on.
    func directoryForSearch() async -> [KyroXMPlaylist.Channel]? {
        await readDirectory()
    }

    private func readDirectory() async -> [KyroXMPlaylist.Channel]? {
        let time = now()
        if let directory, time < directoryValidUntil {
            log("cache", "directory=hit")
            return directory
        }
        guard !directoryLoading, time >= directoryRetry else {
            let fallback = time < directoryFallbackUntil ? directory : nil
            log("cache", "directory=\(directoryLoading ? "in_flight" : "backoff") fallback=\(fallback != nil)")
            return fallback
        }
        directoryLoading = true
        defer { directoryLoading = false }
        let response = await fetch("/api/station", kind: "directory")
        guard !Task.isCancelled else { return nil }
        let accepted = response.reason == "ok"
            ? response.data.flatMap { try? JSONDecoder().decode(KyroXMPlaylist.Directory.self, from: $0) }?.results : nil
        let valid = accepted?.isEmpty == false
        let received = now()
        let wait = KyroXMPlaylist.wait(response: response.http, now: received, floor: 86_400, accepted: valid)
        directoryRetry = received.addingTimeInterval(wait)
        let fallback = received < directoryFallbackUntil ? directory : nil
        log("cache", "directory=\(valid ? "accepted" : response.reason == "ok" ? "directory_decode" : response.reason) delay_s=\(Int(min(wait, 86_400))) fallback=\(!valid && fallback != nil)")
        guard valid, let accepted else { return fallback }
        // Server no-store still wins; the current lookup can use the response.
        directory = response.noStore ? nil : accepted
        directoryValidUntil = directoryRetry
        directoryFallbackUntil = directoryValidUntil.addingTimeInterval(86_400)
        return accepted
    }

    private func readStation(_ channel: KyroXMPlaylist.Channel) async -> KyroXMPlaylist.Evaluation {
        let path = "/api/station/" + channel.deeplink
        let time = now()
        if let stationCache, stationCache.path == path, time < stationCache.usableUntil {
            log("cache", "station=hit")
            return KyroXMPlaylist.evaluate(stationCache.data, channel: channel, now: time)
        }
        guard !stationLoading, time >= nextStationRequest else {
            let reason = stationLoading ? "in_flight" : "backoff"
            log("cache", "station=\(reason) delay_s=\(Int(min(delay(until: nextStationRequest), 86_400)))")
            return .init(listing: nil, reason: reason)
        }
        stationLoading = true
        defer { stationLoading = false }
        nextStationRequest = time.addingTimeInterval(KyroXMPlaylist.stationFloor)
        let response = await fetch(path, kind: "station")
        guard !Task.isCancelled else { return .init(listing: nil, reason: "cancelled") }
        let received = now()
        let result = response.reason == "ok" ? response.data.map { KyroXMPlaylist.evaluate($0, channel: channel, now: received) }
            ?? .init(listing: nil, reason: "station_decode") : .init(listing: nil, reason: response.reason)
        let accepted = response.reason == "ok" && !["station_decode", "channel_mismatch"].contains(result.reason)
        let wait = KyroXMPlaylist.wait(response: response.http, now: received, floor: KyroXMPlaylist.stationFloor, accepted: accepted)
        nextStationRequest = max(nextStationRequest, received.addingTimeInterval(wait))
        let freshness = response.http.map(KyroXMPlaylist.freshness) ?? 0
        if accepted, !response.noStore, freshness > 0, let data = response.data {
            stationCache = (path, data, received.addingTimeInterval(freshness))
        } else {
            stationCache = nil
        }
        log("cache", "station=\(stationCache == nil ? "not_stored" : "stored") delay_s=\(Int(min(wait, 86_400)))")
        return result
    }

    private struct Response {
        var data: Data? = nil
        var http: HTTPURLResponse? = nil
        var noStore = false
        let reason: String
    }

    private func fetch(_ path: String, kind: String) async -> Response {
        var request = URLRequest(url: URL(string: "https://xmplaylist.com" + path)!)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 10
        request.setValue("KyroX-personal-radio/1.0 (xmplaylist integration)", forHTTPHeaderField: "User-Agent")
        let received: (Data, URLResponse)
        do {
            received = try await session.data(for: request)
        } catch {
            let error = error as NSError
            log("http", "endpoint=\(kind) error=\(error.domain == NSURLErrorDomain ? "url" : "other"):\(error.code)")
            return .init(reason: Task.isCancelled ? "cancelled" : "transport")
        }
        guard let http = received.1 as? HTTPURLResponse else {
            log("http", "endpoint=\(kind) non_http")
            return .init(reason: "non_http")
        }
        let cacheControl = http.value(forHTTPHeaderField: "Cache-Control")?.lowercased() ?? ""
        let age = Double(http.value(forHTTPHeaderField: "Age") ?? "0") ?? .infinity
        let clockOK = KyroXMPlaylist.httpDate(http.value(forHTTPHeaderField: "Date"))
            .map { abs($0.timeIntervalSince(now())) <= 300 } ?? false
        let reason: String
        if http.statusCode != 200 { reason = "http_status" }
        else if !clockOK { reason = "server_clock" }
        else if received.0.count > 4_000_000 { reason = "body_size" }
        else if !age.isFinite || age < 0 ||
                    (kind == "directory" ? KyroXMPlaylist.freshness(http) <= 0 : age > 120) { reason = "response_age" }
        else { reason = "ok" }
        log("http", "endpoint=\(kind) status=\(http.statusCode) reason=\(reason)")
        return .init(data: reason == "ok" ? received.0 : nil, http: http,
                     noStore: cacheControl.contains("no-store"), reason: reason)
    }
}
#endif
