#if os(tvOS) || KYRO_SMART_STREAM_HOST_CHECKS
import CryptoKit
import Foundation

/// Ranks only feeds the caller has independently matched to the same live event or programme.
/// No discovery, probing, network calls or displayed quality scores.
enum TVSmartStreamSelection {
    struct Weights {
        var reliability = 35.0
        var quality = 25.0
        var stability = 20.0
        var startup = 10.0
        var preference = 10.0
    }

    struct Feed {
        let id: String
        let url: URL
        let streamID: Int?
        let name: String
        let favorite: Bool
    }

    struct Sample: Codable {
        let date: Date
        let started: Bool
        var secondsToStart: Double?
        var stable: Bool?
        var height: Int?
    }

    enum Quality: Equatable {
        case measured(Int)
        case advertised(Int)
        case unknown
    }

    static let historyLifetime: TimeInterval = 30 * 86_400
    static let samplesPerFeed = 12
    static let defaultAlternateLimit = 5
    static let expandedAlternateLimit = 10
    static let expandedAlternatesKey = "kyro.tv.smartStream.expandedAlternates"

    static func rank(_ feeds: [Feed], excluding current: Feed? = nil, provider: UUID,
                     history: [String: [Sample]], now: Date, weights: Weights = .init()) -> [Feed] {
        func value(_ feed: Feed) -> Double {
            let samples = (history[feed.id] ?? []).compactMap { sample -> (Sample, Double)? in
                let age = now.timeIntervalSince(sample.date)
                guard age >= 0, age < historyLifetime else { return nil }
                return (sample, pow(0.5, age / (7 * 86_400)))
            }
            // The neutral comparison point isn't a score assigned to a stream. No observations
            // contribute no adjustment, and a single observation has less influence than several.
            func evidence(_ observation: (Sample) -> Double?) -> Double {
                var weight = 0.0
                var total = 0.0
                for (sample, recency) in samples {
                    guard let measured = observation(sample) else { continue }
                    weight += recency
                    total += (measured - 0.5) * recency
                }
                return total / (2 + weight)
            }
            let quality: Double
            if samples.contains(where: { ($0.0.height ?? 0) > 0 }) {
                quality = evidence { sample in sample.height.flatMap { $0 > 0 ? qualityValue($0) : nil } }
            } else if case .advertised(let height) = Self.quality(name: feed.name, measuredHeight: nil) {
                quality = (qualityValue(height) - 0.5) * 0.2
            } else {
                quality = 0
            }
            return weights.reliability * evidence { $0.started ? 1 : 0 }
                + weights.quality * quality
                + weights.stability * evidence { $0.stable.map { $0 ? 1 : 0 } }
                + weights.startup * evidence { $0.secondsToStart.map { 1 - min(max($0, 0) / 12, 1) } }
                + weights.preference * (feed.favorite ? 0.5 : 0)
        }
        let prefix = provider.uuidString + ":"
        var ids = Set([current?.id].compactMap { $0 })
        var addresses = Set([current?.url].compactMap { $0 })
        var streams = Set([current?.streamID].compactMap { $0 })
        return feeds.enumerated()
            .filter { $0.element.id.hasPrefix(prefix) }
            .map { (order: $0.offset, feed: $0.element, adjustment: value($0.element)) }
            .sorted {
                if $0.adjustment != $1.adjustment { return $0.adjustment > $1.adjustment }
                return $0.order < $1.order
            }
            .compactMap { candidate in
                let feed = candidate.feed
                guard !ids.contains(feed.id), !addresses.contains(feed.url),
                      feed.streamID.map({ !streams.contains($0) }) ?? true else { return nil }
                ids.insert(feed.id)
                addresses.insert(feed.url)
                if let stream = feed.streamID { streams.insert(stream) }
                return feed
            }
    }

    static func quality(name: String, measuredHeight: Int?) -> Quality {
        if let measuredHeight, measuredHeight > 0 { return .measured(measuredHeight) }
        let tokens = Set(words(name))
        if !tokens.isDisjoint(with: ["4k", "uhd", "2160p"]) { return .advertised(2160) }
        if !tokens.isDisjoint(with: ["fhd", "1080p"]) { return .advertised(1080) }
        if tokens.contains("720p") { return .advertised(720) }
        // "HD" and "SD" alone do not identify a resolution.
        return .unknown
    }

    private static func qualityValue(_ height: Int) -> Double {
        if height >= 2160 { return 1 }
        if height >= 1080 { return 0.7 }
        if height >= 720 { return 0.4 }
        return 0.15
    }

    /// Title and time alone may describe unrelated episodes or two games on adjacent stations.
    /// Across distinct guide keys require corroborating episode, subtitle or descriptive text.
    static func sameProgramme(title: String, subtitle: String?, episode: String?, summary: String?,
                              otherTitle: String, otherSubtitle: String?, otherEpisode: String?, otherSummary: String?,
                              sameGuideKey: Bool, startDifference: TimeInterval, endDifference: TimeInterval) -> Bool {
        let titleWords = words(title)
        guard !titleWords.isEmpty, titleWords == words(otherTitle), abs(startDifference) <= 120,
              abs(endDifference) <= 300 else { return false }
        let evidence = [(episode, otherEpisode, 1), (subtitle, otherSubtitle, 2), (summary, otherSummary, 8)]
        let compare = evidence.map { (words($0.0 ?? ""), words($0.1 ?? ""), $0.2) }
        guard !compare.contains(where: { !$0.0.isEmpty && !$0.1.isEmpty && $0.0 != $0.1 }) else { return false }
        return sameGuideKey || compare.contains { $0.0.count >= $0.2 && $0.0 == $0.1 }
    }

    static func words(_ string: String) -> [String] {
        string.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    /// A date without a kickoff is insufficient (for example a same-day doubleheader).
    /// Undated/timeless names can still be shown by Sports' manual discovery.
    static func namesKickoff(_ name: String, at kickoff: Date) -> Bool {
        let formatter = ISO8601DateFormatter()
        let iso = name.matches(of: #/\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:Z|[+-]\d{2}:\d{2})/#)
            .compactMap { formatter.date(from: String($0.output)) }
        if iso.count == 1, let timestamp = iso.first {
            return abs(timestamp.timeIntervalSince(kickoff)) <= 5 * 60
        }
        guard iso.isEmpty else { return false }
        let matches = name.uppercased().matches(of:
            #/\b(\d{1,2})\/(\d{1,2})\s+@?\s*(\d{1,2}):(\d{2})\s*(AM|PM)\s+(ET|CT|MT|PT|UTC)\b/#)
        guard matches.count == 1, let groups = matches.first?.output,
              let month = Int(groups.1), let day = Int(groups.2), let hour = Int(groups.3),
              (1...12).contains(hour), let minute = Int(groups.4), (0...59).contains(minute),
              let zoneID = ["ET": "America/New_York", "CT": "America/Chicago", "MT": "America/Denver",
                            "PT": "America/Los_Angeles", "UTC": "UTC"][String(groups.6)],
              let zone = TimeZone(identifier: zoneID) else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let event = calendar.dateComponents([.month, .day, .hour, .minute], from: kickoff)
        return event.month == month && event.day == day
            && event.hour == hour % 12 + (groups.5 == "PM" ? 12 : 0) && event.minute == minute
    }
}

/// Device-local bounded observations. Keys are salted digests; no programmes, names, URLs,
/// account IDs, credentials or viewing timestamps beyond the sample's day are stored.
@MainActor
final class TVSmartStreamHistory {
    private static let dataKey = "kyro.tv.smartStream.history.v1"
    private static let saltKey = "kyro.tv.smartStream.salt.v1"
    private let defaults: UserDefaults
    private let salt: String
    private var values: [String: [TVSmartStreamSelection.Sample]]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        salt = defaults.string(forKey: Self.saltKey) ?? UUID().uuidString
        defaults.set(salt, forKey: Self.saltKey)
        values = defaults.data(forKey: Self.dataKey)
            .flatMap { try? JSONDecoder().decode([String: [TVSmartStreamSelection.Sample]].self, from: $0) } ?? [:]
    }

    func observations(for feeds: [TVSmartStreamSelection.Feed]) -> [String: [TVSmartStreamSelection.Sample]] {
        var observations: [String: [TVSmartStreamSelection.Sample]] = [:]
        for feed in feeds { observations[feed.id] = values[key(feed.id)] }
        return observations
    }

    func record(_ sample: TVSmartStreamSelection.Sample, for id: String) {
        let digest = key(id)
        let cutoff = sample.date.addingTimeInterval(-TVSmartStreamSelection.historyLifetime)
        values[digest] = Array(((values[digest] ?? []) + [sample]).suffix(TVSmartStreamSelection.samplesPerFeed))
        values = values.filter { $0.value.last.map { $0.date > cutoff } ?? false }
        if values.count > 256 {
            let recent = values.sorted { ($0.value.last?.date ?? .distantPast) > ($1.value.last?.date ?? .distantPast) }
            values = Dictionary(uniqueKeysWithValues: Array(recent.prefix(256)))
        }
        if let data = try? JSONEncoder().encode(values) { defaults.set(data, forKey: Self.dataKey) }
    }

    private func key(_ id: String) -> String {
        Data(SHA256.hash(data: Data((salt + ":" + id).utf8))).base64EncodedString()
    }
}
#endif
