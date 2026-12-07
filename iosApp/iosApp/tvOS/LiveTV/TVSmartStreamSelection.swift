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
    /// Shared with `TVAlternateFeedLimit.storageKey` (main Settings since Experimental 6).
    static let expandedAlternatesKey = "kyro.tv.smartStream.expandedAlternates"

    static func rank(_ feeds: [Feed], excluding current: Feed? = nil, provider: UUID,
                     history: [String: [Sample]], now: Date, weights: Weights = .init()) -> [Feed] {
        func value(_ feed: Feed) -> Double {
            let samples = weightedSamples(history[feed.id] ?? [], now: now)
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

    /// Each observation with its weight: halved every 7 days, gone after 30. A failure from the
    /// last day counts double, so a feed that just failed drops at once and then recovers as the
    /// failure ages or new plays succeed. Samples are stored by day, so "the last day" is today
    /// or yesterday's bucket.
    static func weightedSamples(_ samples: [Sample], now: Date) -> [(Sample, Double)] {
        samples.compactMap { sample -> (Sample, Double)? in
            let age = now.timeIntervalSince(sample.date)
            guard age >= 0, age < historyLifetime else { return nil }
            let recency = pow(0.5, age / (7 * 86_400))
            return (sample, !sample.started && age < recentFailureWindow ? recency * 2 : recency)
        }
    }

    static let recentFailureWindow: TimeInterval = 86_400

    // MARK: Displayed scores

    /// What the Alternate Feeds overlay may say about one feed. A score appears only when real
    /// plays on this Apple TV support it; otherwise the feed is Not Measured or Learning.
    struct Summary: Equatable {
        enum Confidence: Equatable { case low, medium, high }
        enum State: Equatable {
            /// Never played on this Apple TV within 30 days.
            case notMeasured
            /// One play: shown, but not scored.
            case learning(plays: Int)
            /// 0-100 from the measured components only.
            case scored(Int, confidence: Confidence)
        }
        let state: State
        let quality: Quality
        let plays: Int
        let failures: Int
        /// Days since the newest play, nil when none.
        let lastPlayedDaysAgo: Int?
        /// Median seconds to first picture over successful plays, nil when none.
        let typicalStartSeconds: Double?
    }

    static let minimumScoredPlays = 2

    /// The card's headline: a score only when measured plays support one.
    static func scoreText(_ summary: Summary) -> String {
        switch summary.state {
        case .notMeasured: "Not measured"
        case .learning: "Learning"
        case .scored(let score, _): "Score \(score)"
        }
    }

    /// Measured and advertised quality are labelled as such; unknown says nothing.
    static func qualityText(_ quality: Quality) -> String? {
        switch quality {
        case .measured(let height): resolutionName(height).map { "Measured \($0)" }
        case .advertised(let height): resolutionName(height).map { "Advertised \($0)" }
        case .unknown: nil
        }
    }

    static func resolutionName(_ height: Int) -> String? {
        switch height {
        case ..<1: nil
        case 2000...: "4K"
        case 1000...: "1080p"
        case 700...: "720p"
        default: "\(height)p"
        }
    }

    static func summary(for feed: Feed, samples: [Sample], measuredHeight: Int? = nil, now: Date,
                        weights: Weights = .init()) -> Summary {
        let weighted = weightedSamples(samples, now: now)
        let plays = weighted.count
        let failures = weighted.filter { !$0.0.started }.count
        let heights = weighted.compactMap { $0.0.height }.filter { $0 > 0 }
        let quality = Self.quality(name: feed.name, measuredHeight: measuredHeight ?? heights.max())
        let starts = weighted.compactMap { $0.0.started ? $0.0.secondsToStart : nil }.sorted()
        let typical = starts.isEmpty ? nil : starts[starts.count / 2]
        let newest = weighted.map(\.0.date).max()
        let days = newest.map { max(0, Int(now.timeIntervalSince($0) / 86_400)) }
        guard plays > 0 else {
            return Summary(state: .notMeasured, quality: quality, plays: 0, failures: 0,
                           lastPlayedDaysAgo: nil, typicalStartSeconds: nil)
        }
        guard plays >= minimumScoredPlays else {
            return Summary(state: .learning(plays: plays), quality: quality, plays: plays, failures: failures,
                           lastPlayedDaysAgo: days, typicalStartSeconds: typical)
        }
        func average(_ value: (Sample) -> Double?) -> Double? {
            var total = 0.0, weight = 0.0
            for (sample, recency) in weighted {
                guard let measured = value(sample) else { continue }
                total += measured * recency
                weight += recency
            }
            return weight > 0 ? total / weight : nil
        }
        // Only components with measurements count; their weights are renormalised. Advertised
        // resolution never contributes to a displayed score.
        var parts: [(Double, Double)] = []
        if let value = average({ $0.started ? 1 : 0 }) { parts.append((value, weights.reliability)) }
        if case .measured(let height) = quality { parts.append((qualityValue(height), weights.quality)) }
        if let value = average({ $0.stable.map { $0 ? 1 : 0 } }) { parts.append((value, weights.stability)) }
        if let value = average({ $0.secondsToStart.map { 1 - min(max($0, 0) / 12, 1) } }) {
            parts.append((value, weights.startup))
        }
        parts.append((feed.favorite ? 1 : 0.5, weights.preference))
        let total = parts.reduce(0) { $0 + $1.1 }
        let score = Int((parts.reduce(0) { $0 + $1.0 * $1.1 } / max(total, 1) * 100).rounded())
        let confidence: Summary.Confidence = plays >= 6 ? .high : plays >= 3 ? .medium : .low
        return Summary(state: .scored(min(100, max(0, score)), confidence: confidence), quality: quality,
                       plays: plays, failures: failures, lastPlayedDaysAgo: days, typicalStartSeconds: typical)
    }

    // MARK: Event identity

    /// Words that name a feed's variant, not its station: "US: ESPN FHD" and "USA | ESPN HD" are
    /// one station; "AL: Birmingham NBC" and "AK: Anchorage NBC" are two.
    private static let variantWords: Set<String> = [
        "hd", "fhd", "uhd", "sd", "4k", "8k", "hevc", "h265", "h264", "1080p", "1080i", "720p", "2160p",
        "50fps", "60fps", "backup", "alt", "raw", "vip", "us", "usa", "uk", "ca", "en", "eng", "live",
    ]

    static func stationIdentity(_ name: String) -> String {
        words(name).filter { !variantWords.contains($0) }.joined(separator: " ")
    }

    /// True when one guide listing is attached to more than one station. Many IPTV catalogs give
    /// every regional affiliate of a network the same guide ID; that listing then shows one
    /// market's game while each affiliate airs its own, so it cannot prove which game a given
    /// affiliate carries. Quality and backup variants of one station do not count.
    static func listingIsShared(byStationsNamed names: [String]) -> Bool {
        Set(names.map(stationIdentity).filter { !$0.isEmpty }).count > 1
    }

    /// Experimental 6: which strict same-event matches may play or be offered. Channel-name matches
    /// (a dedicated event feed naming both teams, the league and the kickoff) stay. A guide match
    /// stays only when its listing belongs to one station, so a national network's quality
    /// variants (ESPN HD, ESPN FHD) stay while regional affiliates sharing one listing do not.
    /// `stationsOnListing` is nil when the provider's listing map is unavailable; then nothing
    /// shows the listing belongs to one station, and the guide match is left out.
    static func eligibleMatches<Match>(_ strict: [Match], isGuide: (Match) -> Bool, channelName: (Match) -> String,
                                       stationsOnListing: (Match) -> [String]?) -> (eligible: [Match], sharedRejected: Int) {
        var shared = 0
        let eligible = strict.filter { match in
            guard isGuide(match) else { return true }
            guard let stations = stationsOnListing(match) else { return false }
            if listingIsShared(byStationsNamed: stations + [channelName(match)]) {
                shared += 1
                return false
            }
            return true
        }
        return (eligible, shared)
    }

    /// The Watch Live queue: eligible matches ranked by this engine, best first, at most `limit`.
    /// The Sports coordinator tries them in this order, one at a time.
    static func watchLiveQueue<Match>(_ eligible: [Match], feed: (Match) -> Feed, provider: UUID,
                                      history: [String: [Sample]], now: Date, limit: Int) -> [Match] {
        var byID: [String: Match] = [:]
        let feeds = eligible.map { match -> Feed in
            let feed = feed(match)
            if byID[feed.id] == nil { byID[feed.id] = match }
            return feed
        }
        return rank(feeds, provider: provider, history: history, now: now).prefix(limit).compactMap { byID[$0.id] }
    }

    /// What a card can say about a feed's measured behaviour on this Apple TV, or nil before any
    /// play: "4 plays · starts in 2 s · 1 failed".
    static func statsText(_ summary: Summary) -> String? {
        guard summary.plays > 0 else { return nil }
        var parts = [summary.plays == 1 ? "1 play" : "\(summary.plays) plays"]
        if let start = summary.typicalStartSeconds { parts.append("starts in \(max(1, Int(start.rounded()))) s") }
        if summary.failures > 0 { parts.append("\(summary.failures) failed") }
        return parts.joined(separator: " · ")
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

    static func qualityValue(_ height: Int) -> Double {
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

/// Experimental 6: what Sports Watch Live considered, confirmed and ranked, for the lifecycle
/// journal (exported with Play/Pause-hold). Channel names only: never an address or account.
enum TVSmartStreamDiagnostics {
    static func selectionDetail(considered: Int, confirmed: Int, ranked: [String]) -> String {
        let order = ranked.isEmpty ? "none" : ranked.map { $0.replacingOccurrences(of: ">", with: " ") }.joined(separator: " > ")
        return "considered=\(considered) confirmed=\(confirmed) ranked=\(order)"
    }

    #if !KYRO_SMART_STREAM_HOST_CHECKS
    @MainActor static func recordSelection(considered: Int, confirmed: Int, ranked: [String]) {
        KyroLifecycleJournal.record("sports", "tv_stream_selection",
                                    selectionDetail(considered: considered, confirmed: confirmed, ranked: ranked))
    }

    @MainActor static func recordAttempt(_ name: String, outcome: String) {
        KyroLifecycleJournal.record("sports", "tv_stream_\(outcome)", "channel=\(name)")
    }
    #endif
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
