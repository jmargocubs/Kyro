#if os(tvOS) || KYRO_STANDALONE_TESTS
// Marquee Experimental 4: ported from kyro/ios a0bca123 (iPhone). Keep behavior in step with the iPhone copy.
import Foundation

struct LetterboxdActivity: Identifiable, Sendable {
    let id: String
    let member: String
    let displayName: String
    let title: String
    let year: Int?
    let tmdbID: Int?
    let filmSlug: String
    let published: Date
    let watched: Date?
    let rewatched: Bool
    let rating: Double?
    let review: String?
    let poster: URL?
    let link: URL
    var avatar: URL? = nil
    var containsSpoilers = false

    var filmKey: String { tmdbID.map { "tmdb:\($0)" } ?? "letterboxd:\(filmSlug)" }

    static func timeline(_ entries: [Self]) -> [Self] {
        var seen: Set<String> = []
        return entries.sorted {
            $0.published == $1.published ? $0.id < $1.id : $0.published > $1.published
        }.filter { seen.insert($0.id).inserted }
    }
}

struct LetterboxdFilmSummary: Identifiable {
    let entry: LetterboxdActivity
    let members: Int
    let average: Double?
    var id: String { entry.filmKey }

    static func summarize(_ entries: [LetterboxdActivity]) -> [Self] {
        // Use an unambiguous slug-to-ID bridge only within this RSS snapshot.
        var ids: [String: Set<Int>] = [:]
        for entry in entries {
            if let id = entry.tmdbID { ids[entry.filmSlug, default: []].insert(id) }
        }
        let groups = Dictionary(grouping: LetterboxdActivity.timeline(entries)) { entry in
            if entry.tmdbID == nil, let matches = ids[entry.filmSlug], matches.count == 1,
               let id = matches.first { return "tmdb:\(id)" }
            return entry.filmKey
        }
        return groups.values.compactMap { group in
            guard let entry = group.first(where: { $0.tmdbID != nil }) ?? group.first else { return nil }
            var ratings: [String: Double] = [:]
            for event in group where ratings[event.member] == nil {
                ratings[event.member] = event.rating
            }
            let average = ratings.isEmpty ? nil : ratings.values.sorted().reduce(0, +) / Double(ratings.count)
            return Self(entry: entry, members: Set(group.map(\.member)).count, average: average)
        }
    }
}

enum LetterboxdFeedError: Error, Sendable {
    case unavailable, renamed(String), temporary, invalidFeed
}

/// Provider boundary: account authorization and credentials never belong to an activity view.
protocol LetterboxdActivitySource: Sendable {
    func activity(for member: String) async throws -> [LetterboxdActivity]
}

struct LetterboxdRSSSource: LetterboxdActivitySource {
    func activity(for member: String) async throws -> [LetterboxdActivity] {
        try await LetterboxdFeed.fetch(member)
    }
}

enum LetterboxdFeed {
    static let memberLimit = 24

    static func username(_ input: String) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let handle = value.hasPrefix("@") ? String(value.dropFirst()) : value
        guard handle.range(of: #"\A[A-Za-z0-9_]{1,30}\z"#, options: .regularExpression) != nil else { return nil }
        return handle.lowercased()
    }

    static func profileName(_ input: String) -> String? {
        if let name = username(input) { return name }
        let raw = input.contains("://") ? input : "https://\(input)"
        guard let url = safeURL(raw, host: "letterboxd.com") ?? safeURL(raw, host: "www.letterboxd.com"),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.percentEncodedPath.range(of: #"\A/[A-Za-z0-9_]{1,30}/?\z"#,
                                               options: .regularExpression) != nil,
              let segment = url.path.split(separator: "/").first else { return nil }
        return username(String(segment))
    }

    static func safeURL(_ raw: String, host: String) -> URL? {
        guard let components = URLComponents(string: raw), components.scheme == "https",
              components.host?.lowercased() == host, components.user == nil,
              components.password == nil, components.port == nil else { return nil }
        return components.url
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        configuration.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: configuration)
    }()

    static func fetch(_ member: String) async throws -> [LetterboxdActivity] {
        guard username(member) == member, let url = URL(string: "https://letterboxd.com/\(member)/rss/") else {
            throw LetterboxdFeedError.unavailable
        }
        let (bytes, response) = try await session.bytes(from: url, delegate: NoRedirect())
        guard let http = response as? HTTPURLResponse else { throw LetterboxdFeedError.temporary }
        if (300..<400).contains(http.statusCode) {
            if let location = http.value(forHTTPHeaderField: "Location"),
               let target = URL(string: location, relativeTo: url)?.absoluteURL,
               safeURL(target.absoluteString, host: "letterboxd.com") != nil {
                let parts = target.path.split(separator: "/")
                if parts.count == 2, parts[1] == "rss",
                   let new = username(String(parts[0])), new != member {
                    throw LetterboxdFeedError.renamed(new)
                }
            }
            throw LetterboxdFeedError.unavailable
        }
        switch http.statusCode {
        case 200: break
        case 401, 403, 404, 410: throw LetterboxdFeedError.unavailable
        default: throw LetterboxdFeedError.temporary
        }
        let data = try await collect(bytes, response: response, limit: 1_500_000)
        return try parse(data, member: member)
    }

    static func posterData(_ url: URL) async throws -> Data {
        guard posterURL(url.absoluteString) != nil else { throw LetterboxdFeedError.invalidFeed }
        return try await imageData(url)
    }

    static func avatarData(_ url: URL) async throws -> Data {
        guard avatarURL(url.absoluteString) != nil else { throw LetterboxdFeedError.invalidFeed }
        return try await imageData(url)
    }

    private static func imageData(_ url: URL) async throws -> Data {
        let (bytes, response) = try await session.bytes(from: url, delegate: NoRedirect())
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              ["image/jpeg", "image/png", "image/webp"].contains(response.mimeType ?? "") else {
            throw LetterboxdFeedError.unavailable
        }
        return try await collect(bytes, response: response, limit: 2_000_000)
    }

    fileprivate static func posterURL(_ raw: String) -> URL? {
        guard let url = safeURL(raw, host: "a.ltrbxd.com"),
              (url.path.hasPrefix("/resized/film-poster/") ||
               (url.path.hasPrefix("/resized/sm/upload/") && url.path.contains("-crop."))),
              ["jpg", "jpeg", "png", "webp"].contains(url.pathExtension.lowercased()) else { return nil }
        return url
    }

    fileprivate static func avatarURL(_ raw: String) -> URL? {
        guard let url = safeURL(raw, host: "a.ltrbxd.com"),
              url.path.hasPrefix("/resized/avatar/"),
              ["jpg", "jpeg", "png", "webp"].contains(url.pathExtension.lowercased()) else { return nil }
        return url
    }

    private static func collect(_ bytes: URLSession.AsyncBytes, response: URLResponse, limit: Int) async throws -> Data {
        guard response.expectedContentLength <= limit else { throw LetterboxdFeedError.invalidFeed }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw LetterboxdFeedError.invalidFeed }
            data.append(byte)
        }
        return data
    }

    static func parse(_ data: Data, member: String) throws -> [LetterboxdActivity] {
        // The official feed is UTF-8 and doesn't use DTDs. Reject them before XML parsing.
        guard data.count <= 1_500_000, let xml = String(data: data, encoding: .utf8),
              !xml.contains("\0"), !xml.contains("<!DOCTYPE"), !xml.contains("<!ENTITY") else {
            throw LetterboxdFeedError.invalidFeed
        }
        let delegate = FeedParser(member: member)
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), delegate.isRSS else { throw LetterboxdFeedError.invalidFeed }
        let avatar = delegate.avatar
        return LetterboxdActivity.timeline(delegate.entries.map {
            var entry = $0
            entry.avatar = avatar
            return entry
        })
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private final class FeedParser: NSObject, XMLParserDelegate {
    let member: String
    var entries: [LetterboxdActivity] = []
    var isRSS = false
    private var channelImage = ""
    var avatar: URL? {
        LetterboxdFeed.avatarURL(channelImage.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    private var path: [String] = []
    private var fields: [String: String] = [:]
    private let published = DateFormatter()
    private let watched = DateFormatter()

    init(member: String) {
        self.member = member
        super.init()
        for formatter in [published, watched] {
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
        }
        published.dateFormat = "EEE, d MMM yyyy HH:mm:ss Z"
        watched.dateFormat = "yyyy-MM-dd"
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        path.append(name)
        if path.count > 32 { parser.abortParsing() }
        if path == ["rss", "channel"] { isRSS = true }
        if path == ["rss", "channel", "item"] { fields = [:] }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { append(string) }
    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        if let string = String(data: data, encoding: .utf8) { append(string) }
    }

    private func append(_ text: String) {
        if path == ["rss", "channel", "image", "url"], channelImage.utf8.count < 4096 {
            channelImage += text
        }
        guard path.count == 4, path[0] == "rss", path[1] == "channel", path[2] == "item" else { return }
        let key = path[3]
        guard fields[key, default: ""].utf8.count < 64_000 else { return }
        fields[key, default: ""] += text
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if path == ["rss", "channel", "item"], entries.count < 200, let entry = activity() { entries.append(entry) }
        path.removeLast()
    }

    private func activity() -> LetterboxdActivity? {
        func value(_ key: String) -> String { fields[key, default: ""].trimmingCharacters(in: .whitespacesAndNewlines) }
        let title = value("letterboxd:filmTitle")
        let guid = value("guid")
        guard !title.isEmpty, !guid.isEmpty, guid.utf8.count < 200,
              let date = published.date(from: value("pubDate")),
              let link = LetterboxdFeed.safeURL(value("link"), host: "letterboxd.com") else { return nil }
        let parts = link.path.split(separator: "/")
        guard parts.count >= 3, parts[0].lowercased() == member, parts[1] == "film",
              parts[2].range(of: #"\A[a-z0-9-]+\z"#, options: .regularExpression) != nil else { return nil }
        let rating = Double(value("letterboxd:memberRating")).flatMap { (0.5...5).contains($0) ? $0 : nil }
        let description = value("description")
        // Only the feed's leading poster slot may initiate a resource load.
        let posterMarkup = description.range(of: #"(?is)\A<p>\s*<img\s+[^>]*?\bsrc\s*=\s*["'][^"']+["'][^>]*>\s*</p>"#,
                                             options: .regularExpression)
        let poster = posterMarkup.flatMap { range -> URL? in
            let markup = String(description[range])
            guard let match = markup.firstMatch(of: #/(?i)\ssrc\s*=\s*["']([^"']+)["']/#) else { return nil }
            return LetterboxdFeed.posterURL(decodeEntities(String(match.1)))
        }
        let review = guid.hasPrefix("letterboxd-review-") ? plainReview(description) : nil
        let name = value("dc:creator")
        return LetterboxdActivity(
            id: "\(member):\(guid)", member: member, displayName: name.isEmpty ? member : String(name.prefix(100)),
            title: String(title.prefix(300)), year: Int(value("letterboxd:filmYear")),
            tmdbID: Int(value("tmdb:movieId")).flatMap { $0 > 0 ? $0 : nil }, filmSlug: String(parts[2]),
            published: date, watched: watched.date(from: value("letterboxd:watchedDate")),
            rewatched: value("letterboxd:rewatch").lowercased() == "yes",
            rating: rating, review: review, poster: poster, link: link,
            containsSpoilers: ["yes", "true"].contains(value("letterboxd:spoiler").lowercased())
                || review?.lowercased().hasPrefix("this review may contain spoilers") == true
        )
    }

    private func plainReview(_ html: String) -> String? {
        let plain = html
            .replacingOccurrences(of: #"(?is)<!--.*?(?:-->|\z)|<(script|style|iframe|object|svg)\b[^>]*>.*?(?:</\1\s*>|\z)"#,
                                  with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)</p\s*>|<br\s*/?>"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
        let cleaned = decodeEntities(plain).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : String(cleaned.prefix(12_000))
    }

    private func decodeEntities(_ value: String) -> String {
        let names = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " "]
        let expression = #/&(#(?:[0-9]{1,7}|[xX][0-9A-Fa-f]{1,6})|[a-z]{2,5});/#
        return value.replacing(expression) { match in
            let token = match.1
            if let named = names[String(token)] { return named }
            if token.hasPrefix("#") {
                let number = token.dropFirst()
                let hex = number.first?.lowercased() == "x"
                if let code = UInt32(hex ? number.dropFirst() : number, radix: hex ? 16 : 10),
                   let scalar = Unicode.Scalar(code) { return String(scalar) }
            }
            return String(match.0)
        }
    }
}
#endif
