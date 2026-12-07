#if os(tvOS) || KYRO_STANDALONE_TESTS
import Foundation

/// How an Internet Radio or custom stream reaches AVPlayer on Apple TV. App Transport Security
/// allows only local networking, so a plain-HTTP stream is read through the loopback relay
/// (`LiveTVStreamRelay`). An HLS playlist can't be relayed: its relative segment addresses would
/// resolve against the relay and miss the station.
enum KyroRadioTransport: Equatable, Sendable {
    case direct
    case relay
    case refused

    static func plan(for url: URL, isHLS: Bool, requiresRelay: Bool) -> Self {
        guard requiresRelay else { return .direct }
        let hls = isHLS || ["m3u8"].contains(url.pathExtension.lowercased())
        return hls ? .refused : .relay
    }
}


/// Marquee Experimental 8: what choosing a station while browsing does. Every choice opens the
/// Modern Radio Lounge at once; only a station that is not already this session's starts a tune.
enum KyroRadioSelection: Equatable, Sendable {
    /// The station already holds the session (playing, connecting, paused or failed): open its
    /// player as it is. Never restart it; a failed station offers Retry there.
    case openPlayer
    /// This same station is still being looked up: open the player and start nothing new.
    case openPending
    /// Another station: tune it once and open the player in its tuning state.
    case tuneAndOpen

    static func decide(selected: String, sessionStationID: String?, hasSession: Bool,
                       pendingStationID: String?) -> Self {
        if pendingStationID == selected { return .openPending }
        // A look-up for another station is superseded by this choice.
        if pendingStationID == nil, hasSession, sessionStationID == selected { return .openPlayer }
        return .tuneAndOpen
    }

    var startsTune: Bool { self == .tuneAndOpen }
}

/// What the Lounge's status line says while a chosen station's address is still being looked up,
/// before the stream itself connects. Never "Playing".
enum KyroRadioTuningText {
    static let resolving = "Tuning…"
}

#if os(tvOS)
extension KyroRadioTransport {
    static func plan(for url: URL, isHLS: Bool) -> Self {
        plan(for: url, isHLS: isHLS, requiresRelay: LiveTVTransportPolicy.requiresRelay(url))
    }
}
#endif

/// Station logos and album art on Apple TV. A plain-HTTP image is refused by App Transport
/// Security, so it is asked for once over HTTPS (most hosts answer both); if that fails the view
/// falls back to the brand plate. Addresses with credentials are never loaded.
enum KyroRadioArtworkAddress {
    static func secure(_ url: URL) -> URL? {
        guard url.user == nil, url.password == nil, let scheme = url.scheme?.lowercased() else { return nil }
        switch scheme {
        case "https": return url
        case "http":
            guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
            components.scheme = "https"
            if components.port == 80 { components.port = nil }
            return components.url
        default: return nil
        }
    }
}

/// The Radio tab's text and grouping rules, kept out of the views so they can be host-tested.
enum KyroRadioTVText {
    /// "Playing", "Connecting…", "Reconnecting (2 of 3)…", "Paused", or the failure.
    static func status(_ state: KyroRadioPlaybackState, note: String? = nil) -> String {
        switch state {
        case .idle: "Not playing"
        case .connecting: "Connecting…"
        case .playing: "Playing"
        case .paused: "Paused"
        case .reconnecting(let attempt): "Reconnecting (\(attempt) of \(KyroRadioPlaybackMachine.maxReconnectAttempts))…"
        case .failed(let error): note ?? error.message
        }
    }

    /// "2 h 15 min", "45 min" or "Under a minute".
    static func duration(_ seconds: Double) -> String {
        let minutes = Int((seconds / 60).rounded(.down))
        guard minutes > 0 else { return seconds > 0 ? "Under a minute" : "0 min" }
        let hours = minutes / 60
        if hours == 0 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(hours) h" : "\(hours) h \(minutes % 60) min"
    }

    /// The activity calendar: `weeks` columns of seven days ending with the week of `end`, oldest
    /// first. Each cell is a civil-day key and its listening seconds; days after `end` are nil.
    static func activityGrid(daily: [Int: Double], end: Date, weeks: Int, calendar: Calendar) -> [[(key: Int, seconds: Double)?]] {
        let today = calendar.startOfDay(for: end)
        let weekStart = calendar.dateInterval(of: .weekOfYear, for: today)?.start ?? today
        guard let first = calendar.date(byAdding: .day, value: -7 * (weeks - 1), to: weekStart) else { return [] }
        return (0..<weeks).map { week in
            (0..<7).map { day -> (key: Int, seconds: Double)? in
                guard let date = calendar.date(byAdding: .day, value: week * 7 + day, to: first), date <= today else { return nil }
                let key = PodcastActivityDay.key(date, calendar: calendar)
                return (key, daily[key] ?? 0)
            }
        }
    }

    /// 0 for no listening, then four steps relative to the busiest day shown.
    static func intensity(_ seconds: Double, maximum: Double) -> Int {
        guard seconds > 0, maximum > 0 else { return 0 }
        return min(4, max(1, Int((seconds / maximum * 4).rounded(.up))))
    }

    /// "SiriusXM · 128 kbps AAC · Chicago, United States", leaving out what isn't known.
    static func details(_ station: KyroRadioStation) -> String {
        var parts: [String] = []
        if let iptv = station.iptv {
            parts.append(iptv.collection.title)
            if !iptv.providerName.isEmpty { parts.append(iptv.providerName) }
        } else if let source = station.customSourceName {
            parts.append(source)
        }
        let format = [station.bitrate > 0 ? "\(station.bitrate) kbps" : nil,
                      station.codec.isEmpty ? nil : station.codec.uppercased()].compactMap { $0 }.joined(separator: " ")
        if !format.isEmpty { parts.append(format) }
        let place = [station.customCity ?? (station.state.isEmpty ? nil : station.state),
                     station.country.isEmpty ? nil : station.country].compactMap { $0 }.joined(separator: ", ")
        if !place.isEmpty { parts.append(place) }
        return parts.joined(separator: " · ")
    }
}
/// The custom source form's rules: a name, an http or https playlist address and an optional
/// guide address. Plain http is accepted (Apple TV reads it through the loopback relay).
enum KyroRadioSourceFormInput {
    struct Value: Equatable {
        let name: String
        let playlist: URL
        let guide: URL?
    }

    static func validate(name: String, playlist: String, guide: String) -> Result<Value, Failure> {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return .failure(.init("Enter a name for this source.")) }
        guard name.count <= 64 else { return .failure(.init("Use a name of 64 characters or fewer.")) }
        guard let playlistURL = webAddress(playlist) else {
            return .failure(.init("Enter the playlist’s full web address, starting with https:// or http://."))
        }
        let guideText = guide.trimmingCharacters(in: .whitespacesAndNewlines)
        var guideURL: URL?
        if !guideText.isEmpty {
            guard let parsed = webAddress(guideText) else {
                return .failure(.init("Enter the guide’s full web address, or leave it empty."))
            }
            guideURL = parsed
        }
        return .success(.init(name: name, playlist: playlistURL, guide: guideURL))
    }

    struct Failure: Error, Equatable {
        let message: String
        init(_ message: String) { self.message = message }
    }

    static func webAddress(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count <= 2_048, let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = url.host, !host.isEmpty else { return nil }
        return url
    }
}

/// Radio page focus targets, free of SwiftUI so the host checks cover them. Each focus section
/// names a default inside itself; the page entry is a programmatic write only.
enum TVRadioFocusPlan {
    static let heroEntry = "hero.open"
    static let controlsEntry = "control.search"

    static func pageEntry(hasSession: Bool) -> String { hasSession ? heroEntry : controlsEntry }

    /// The section a focus ID belongs to: everything before its first dot.
    static func section(of id: String) -> String { String(id.prefix { $0 != "." }) }

    /// A section's default must name one of its own controls, or the focus engine returns focus
    /// to wherever that target lives.
    static func defaultStaysInside(section: String, target: String) -> Bool { Self.section(of: target) == section }
}

enum TVRadioLoungeShelf {
    static let title = "Favorites & Recently Played"

    /// Start with favorites followed by recents. Keep existing cards in place while the
    /// lounge is open: starting a station updates history and must not move a focused card.
    /// Use the latest station data, rather than snapshotting stream or logo addresses.
    static func stations(favorites: [KyroRadioStation], recents: [KyroRadioStation],
                         preserving order: [String]) -> [KyroRadioStation] {
        var byID: [String: KyroRadioStation] = [:]
        var incoming: [String] = []
        for station in favorites + recents where byID[station.id] == nil {
            incoming.append(station.id)
            byID[station.id] = station
        }
        return (order + incoming).compactMap { byID.removeValue(forKey: $0) }
    }

    /// Even a selection deep in a very large shelf needs its nearby Previous/Next stations.
    static func context(for id: String, in stations: [KyroRadioStation]) -> KyroRadioStationContext {
        let limit = KyroRadioStationContext.maxStations
        guard stations.count > limit, let index = stations.firstIndex(where: { $0.id == id }) else {
            return KyroRadioStationContext(title: title, stations: stations)
        }
        let start = max(0, min(index - limit / 2, stations.count - limit))
        return KyroRadioStationContext(title: title, stations: Array(stations[start..<(start + limit)]))
    }
}

#endif
