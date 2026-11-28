#if os(iOS) || KYRO_WIDGET_HOST_TESTS
import Foundation
import CryptoKit

enum KyroWidgetKind: String, CaseIterable {
    case continueListening, newReleases, upNext, statistics, favorites, recentRadio, radio

    var title: String {
        switch self {
        case .continueListening: "Continue Listening"
        case .newReleases: "New Releases"
        case .upNext: "Up Next"
        case .statistics: "Listening Statistics"
        case .favorites: "Favorite Stations"
        case .recentRadio: "Recently Played"
        case .radio: "Radio Launcher"
        }
    }

    var symbol: String {
        switch self {
        case .continueListening: "headphones"
        case .newReleases: "sparkles"
        case .upNext: "list.bullet"
        case .statistics: "chart.bar"
        case .favorites: "heart"
        case .recentRadio: "clock"
        case .radio: "radio"
        }
    }
}
/// Widget URLs carry only fixed commands and hashed identifiers, never media URLs.
enum KyroWidgetRoute: Equatable {
    case open(KyroWidgetKind), episode(String), resume(String), station(String), collection(String)

    static func token(_ id: String) -> String {
        SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    var url: URL {
        let path: String
        switch self {
        case .open(let kind): path = "open/" + kind.rawValue
        case .episode(let id): path = "episode/" + id
        case .resume(let id): path = "resume/" + id
        case .station(let id): path = "station/" + id
        case .collection(let value): path = "collection/" + value
        }
        return URL(string: "kyro://widget/v1/" + path)!
    }

    init?(_ url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "kyro", parts.host == "widget", parts.port == nil, parts.user == nil,
              parts.password == nil, parts.query == nil, parts.fragment == nil else { return nil }
        let path = parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
        guard path.count == 4, path[0].isEmpty, path[1] == "v1" else { return nil }
        let value = String(path[3])
        if path[2] == "open", let kind = KyroWidgetKind(rawValue: value) { self = .open(kind); return }
        if path[2] == "collection", (1...40).contains(value.count),
           value.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) }) {
            self = .collection(value); return
        }
        guard value.utf8.count == 64, value.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        switch path[2] {
        case "episode": self = .episode(value)
        case "resume": self = .resume(value)
        case "station": self = .station(value)
        default: return nil
        }
    }
}

struct KyroWidgetSnapshot: Codable, Equatable {
    struct Item: Codable, Equatable, Identifiable {
        let id: String
        let title: String
        let subtitle: String
        var badge: String? = nil
        var artwork: Data? = nil
        var progress: Double? = nil
        var remaining: Double? = nil
    }
    struct Week: Codable, Equatable {
        let listening: Double
        let completed: Int
        let saved: Double
        let days: [Double]
        let ends: Date
    }
    var date = Date()
    var continuing: Item?
    var releases: [Item] = []
    var releaseCount = 0
    var queue: [Item] = []
    var favorites: [Item] = []
    var recent: [Item] = []
    var week: Week?

    static let group = "group.com.cubbiestream.kyro"
    static let life: TimeInterval = 6 * 3600
    static let minimumPublishInterval: TimeInterval = 60
    static let minimumReloadInterval: TimeInterval = 15 * 60
    static let maximumBytes = 512 * 1024

    static func url(in directory: URL) -> URL { directory.appendingPathComponent("KyroWidgetSnapshot-v1.json") }

    static func read(from directory: URL, now: Date = Date()) -> Self? {
        let file = url(in: directory)
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= maximumBytes, let data = try? Data(contentsOf: file), data.count <= maximumBytes,
              var value = try? JSONDecoder().decode(Self.self, from: data),
              (0..<life).contains(now.timeIntervalSince(value.date)) else { return nil }
        if let week = value.week, now >= week.ends { value.week = nil }
        return value
    }

    func write(to directory: URL) throws {
        let data = try JSONEncoder().encode(self)
        guard data.count <= Self.maximumBytes else { throw CocoaError(.fileWriteOutOfSpace) }
        var file = Self.url(in: directory)
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: file, options: .atomic)
        #endif
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try file.setResourceValues(values)
    }

    #if os(iOS)
    static var container: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) }
    #endif
}
#endif
