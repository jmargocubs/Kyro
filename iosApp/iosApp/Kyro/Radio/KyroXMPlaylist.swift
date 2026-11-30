#if os(iOS) || KYRO_STANDALONE_TESTS
import Foundation

/// Public, cached broadcast listings, not evidence of what an IPTV relay is playing.
/// See https://xmplaylist.com/docs. No station URL or account data leaves the device.
enum KyroXMPlaylist {
    struct Channel: Decodable, Equatable, Sendable {
        let id: String
        let name: String
        let number: String
        let deeplink: String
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

    static func key(_ value: String) -> String {
        KyroMusicClassifier.tokens(value).filter { !["siriusxm", "sirius", "xm"].contains($0) }.joined()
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

    /// Unknown relay lag: withhold a listing across any transition in the last three minutes.
    /// Even a stable listing remains unconfirmed and must NEVER create a history/statistics entry.
    static func listing(_ data: Data, channel: Channel, now: Date) -> Listing? {
        guard data.count <= 4_000_000, let page = try? JSONDecoder().decode(StationPage.self, from: data),
              page.channel.id == channel.id, page.channel.deeplink.lowercased() == channel.deeplink.lowercased(),
              page.channel.number == channel.number else { return nil }
        let plays = page.results.filter { $0.channelId == nil || $0.channelId?.lowercased() == channel.deeplink.lowercased() }.compactMap { play -> (Play, Date)? in
            guard let start = date(play.timestamp) else { return nil }
            return (play, start)
        }.sorted { $0.1 > $1.1 }
        guard let newest = plays.first, newest.1 <= now.addingTimeInterval(-180),
              newest.1 > now.addingTimeInterval(-360),
              var track = KyroRadioTrackParser.timed(title: newest.0.track.title,
                    artist: newest.0.track.artists.joined(separator: ", "), album: nil, stationName: channel.name),
              track.artist != nil else { return nil }
        track.source = .providerListing
        track.artworkURL = newest.0.spotify?.albumImageLarge.flatMap(URL.init(string:)).flatMap {
            $0.scheme == "https" && $0.host == "i.scdn.co" ? $0 : nil
        }
        return Listing(track: track, start: newest.1,
                       expires: min(newest.1.addingTimeInterval(360), now.addingTimeInterval(120)))
    }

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
    static func wait(response: HTTPURLResponse?, now: Date, floor: TimeInterval) -> TimeInterval {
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
        return max(response.statusCode == 200 ? floor : 600, (ages.max() ?? 0) - age, retrySeconds)
    }
}

/// One current-station request, only while a SiriusXM station is playing. No background catalog scan,
/// older-page crawl, second IPTV reader, credentials, or persistent storage.
actor KyroXMPlaylistClient {
    static let shared = KyroXMPlaylistClient()
    struct Result: Sendable { let listing: KyroXMPlaylist.Listing?; let delay: TimeInterval }
    private struct Cached { let data: Data?; let expires: Date; let usableUntil: Date }
    private var cache: [String: Cached] = [:]
    private var nextStationRequest = Date.distantPast
    private let session: URLSession

    init(session: URLSession = .init(configuration: .ephemeral)) { self.session = session }

    func current(name: String, guideID: String?) async -> Result {
        guard let data = await read("/api/station", floor: 86_400),
              let directory = try? JSONDecoder().decode(KyroXMPlaylist.Directory.self, from: data),
              let channel = KyroXMPlaylist.resolve(name: name, guideID: guideID, directory: directory.results) else {
            return .init(listing: nil, delay: max(120, cache["/api/station"]?.expires.timeIntervalSinceNow ?? 600))
        }
        guard !Task.isCancelled else { return .init(listing: nil, delay: 120) }
        let path = "/api/station/" + channel.deeplink
        guard channel.deeplink.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            return .init(listing: nil, delay: 600)
        }
        let feed = await read(path, floor: 120)
        return .init(listing: feed.flatMap { KyroXMPlaylist.listing($0, channel: channel, now: Date()) },
                     delay: max(120, nextStationRequest.timeIntervalSinceNow))
    }

    private func read(_ path: String, floor: TimeInterval) async -> Data? {
        let now = Date()
        if let cached = cache[path], now < cached.expires { return now < cached.usableUntil ? cached.data : nil }
        let isStation = path != "/api/station"
        if isStation {
            guard now >= nextStationRequest else { return nil }
            nextStationRequest = now.addingTimeInterval(120)
            cache = cache.filter { $0.key == "/api/station" }
        }
        // Reentrant callers cannot start overlapping requests while this one awaits networking.
        cache[path] = Cached(data: nil, expires: now.addingTimeInterval(120), usableUntil: now)
        var request = URLRequest(url: URL(string: "https://xmplaylist.com" + path)!)
        request.timeoutInterval = 10
        request.setValue("KyroX-personal-radio/1.0 (xmplaylist integration)", forHTTPHeaderField: "User-Agent")
        let received = try? await session.data(for: request)
        if Task.isCancelled {
            cache[path] = nil
            return nil
        }
        let response = received?.1 as? HTTPURLResponse
        let receivedAt = Date()
        let wait = KyroXMPlaylist.wait(response: response, now: receivedAt, floor: floor)
        if isStation { nextStationRequest = max(nextStationRequest, receivedAt.addingTimeInterval(wait)) }
        let clockOK = response.flatMap { KyroXMPlaylist.httpDate($0.value(forHTTPHeaderField: "Date")) }
            .map { abs($0.timeIntervalSince(receivedAt)) <= 300 } ?? false
        let age = Double(response?.value(forHTTPHeaderField: "Age") ?? "0") ?? .infinity
        let freshness = response.map(KyroXMPlaylist.freshness) ?? 0
        let cacheControl = response?.value(forHTTPHeaderField: "Cache-Control")?.lowercased() ?? ""
        let data = response?.statusCode == 200 && clockOK && age <= 120 && (!isStation || freshness > 0)
            && (received?.0.count ?? .max) <= 4_000_000
            ? received?.0 : nil
        // Do not serve an old broadcast listing for the duration of a long server cache lifetime.
        cache[path] = Cached(data: cacheControl.contains("no-store") ? nil : data,
                             expires: receivedAt.addingTimeInterval(wait),
                             usableUntil: receivedAt.addingTimeInterval(isStation ? min(120, response.map(KyroXMPlaylist.freshness) ?? 0) : wait))
        return data
    }
}
#endif
