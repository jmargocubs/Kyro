#if KYRO_STANDALONE_TESTS
import Foundation

final class XMPlaylistProtocol: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    static var paths: [String] = []
    static var directory = Data()
    static var feed = Data()
    static var feedStatus = 200
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url!.path
        let (data, status) = Self.lock.withLock {
            Self.paths.append(path)
            precondition(request.url?.host == "xmplaylist.com" && request.url?.query == nil)
            precondition(request.value(forHTTPHeaderField: "User-Agent")?.contains("KyroX") == true)
            return (path == "/api/station" ? Self.directory : Self.feed, path == "/api/station" ? 200 : Self.feedStatus)
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
            headerFields: ["Date": f.string(from: Date()), "Cache-Control": "public, max-age=120", "Retry-After": status == 429 ? "1800" : "0"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main @MainActor
enum KyroXMPlaylistHostChecks {
    static var checks = 0
    static func check(_ value: Bool, _ label: String) {
        precondition(value, label)
        checks += 1
    }
    static func main() async throws {
        let directoryData = try Data(contentsOf: URL(fileURLWithPath: "iosApp/Tests/Fixtures/XMPlaylist/stations.json"))
        let directory = try JSONDecoder().decode(KyroXMPlaylist.Directory.self, from: directoryData).results
        let expected = [("SiriusXM Hits 1", "siriusxmhits1", "2"), ("The Pulse", "thepulse", "5"),
                        ("Classic Vinyl", "classicvinyl", "26"), ("The Highway", "thehighway", "56")]
        for (name, slug, number) in expected {
            let feed = try Data(contentsOf: URL(fileURLWithPath: "iosApp/Tests/Fixtures/XMPlaylist/" + slug + ".json"))
            let plays = try JSONDecoder().decode(KyroXMPlaylist.StationPage.self, from: feed).results
            let channel = try require(KyroXMPlaylist.resolve(name: name + " Channel " + number, guideID: slug + ".us", directory: directory))
            check(channel.deeplink == slug && channel.number == number, "exact directory identity and official channel number")
            check(KyroXMPlaylist.resolve(name: name + " Ch 999", guideID: slug, directory: directory) == nil, "conflicting number rejected")
            check(KyroXMPlaylist.resolve(name: name, guideID: "not-a-guide", directory: directory)?.deeplink == slug, "exact name may resolve an unrecognized provider guide ID")
            let latest = try require(plays.compactMap { KyroXMPlaylist.date($0.timestamp) }.max())
            let now = latest.addingTimeInterval(240)
            let listing = try require(KyroXMPlaylist.listing(feed, channel: channel, now: now))
            check(listing.track.artist != nil && !listing.track.title.isEmpty && listing.start == latest, "real listing title, artist, timestamp")
            check(listing.track.source == .providerListing && listing.expires <= now.addingTimeInterval(120), "unconfirmed and short-lived")
            check(KyroXMPlaylist.listing(feed, channel: channel, now: latest.addingTimeInterval(179)) == nil, "withhold during uncertain relay transition")
            check(KyroXMPlaylist.listing(feed, channel: channel, now: latest.addingTimeInterval(361)) == nil, "old listing rejected")
            check(KyroXMPlaylist.listing(feed, channel: channel, now: latest.addingTimeInterval(-1)) == nil, "future listing rejected")
            let wrongChannel = KyroXMPlaylist.Channel(id: "wrong", name: channel.name, number: channel.number, deeplink: channel.deeplink)
            check(KyroXMPlaylist.listing(feed, channel: wrongChannel, now: now) == nil, "response channel UUID must match the resolved identity")
            let history = KyroRadioSongHistory(fileURL: nil)
            check(history.record(listing.track, stationID: "test", stationName: name, sourceTitle: "SiriusXM") == nil
                  && history.entries.isEmpty, "listing cannot enter history even via a direct caller")
            var confirmed = listing.track
            confirmed.source = .recognized
            check(history.record(confirmed, stationID: "test", stationName: name, sourceTitle: "SiriusXM") != nil, "independent audio confirmation can enter history")
        }
        check(KyroXMPlaylist.resolve(name: "The Pulse", guideID: "classicvinyl", directory: directory) == nil, "conflicting identities rejected")
        check(KyroXMPlaylist.resolve(name: "Hits", guideID: nil, directory: directory) == nil, "no fuzzy name matching")
        check(KyroXMPlaylist.resolve(name: "The Pulse", guideID: nil, directory: directory + directory) == nil, "ambiguous directory rejected")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func response(_ status: Int, _ headers: [String: String]) -> HTTPURLResponse {
            HTTPURLResponse(url: URL(string: "https://xmplaylist.com/api/feed")!, statusCode: status, httpVersion: nil, headerFields: headers)!
        }
        check(KyroXMPlaylist.wait(response: response(200, ["Cache-Control": "public, max-age=120"]), now: now, floor: 120) == 120, "two-minute request floor")
        check(KyroXMPlaylist.wait(response: response(200, ["Cache-Control": "max-age=900", "Age": "100"]), now: now, floor: 120) == 800, "longer server caching respected")
        check(KyroXMPlaylist.wait(response: response(429, ["Retry-After": "1800"]), now: now, floor: 120) == 1800, "rate-limit backoff")
        check(KyroXMPlaylist.wait(response: nil, now: now, floor: 120) == 600, "network failure backoff")
        check(KyroXMPlaylist.freshness(response(200, ["Cache-Control": "max-age=45", "Age": "10"])) == 35, "short station cache lifetime respected")
        check(KyroRadioRecognitionServicePolicy.suspends("com.apple.ShazamCore-102"), "observed service refusal suspends repeat requests")
        check(!KyroRadioRecognitionServicePolicy.suspends("NSURLErrorDomain--1009"), "offline errors not mislabeled as service refusal")
        XMPlaylistProtocol.directory = directoryData
        XMPlaylistProtocol.feed = try Data(contentsOf: URL(fileURLWithPath: "iosApp/Tests/Fixtures/XMPlaylist/thepulse.json"))
        for status in [200, 429] {
            XMPlaylistProtocol.lock.withLock { XMPlaylistProtocol.paths = []; XMPlaylistProtocol.feedStatus = status }
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [XMPlaylistProtocol.self]
            let session = URLSession(configuration: config)
            let client = KyroXMPlaylistClient(session: session)
            let first = await client.current(name: "The Pulse", guideID: "thepulse")
            _ = await client.current(name: "Classic Vinyl", guideID: "classicvinyl")
            let paths = XMPlaylistProtocol.lock.withLock { XMPlaylistProtocol.paths }
            check(paths == ["/api/station", "/api/station/thepulse"], "station switch cannot bypass the global request deadline")
            check(first.delay >= (status == 429 ? 1799 : 119), "client enforces server not-before time")
            session.finishTasksAndInvalidate()
        }
        print("XMPlaylist: \(checks) checks passed; recorded public responses cover Hits 1, The Pulse, Classic Vinyl and The Highway. No audio/listing synchronization claimed.")
    }
    enum Failure: Error { case missingFixtureValue }
    static func require<T>(_ value: T?) throws -> T {
        guard let value else { throw Failure.missingFixtureValue }
        return value
    }
}
#endif
