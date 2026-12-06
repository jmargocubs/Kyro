#if os(tvOS) || KYRO_STANDALONE_TESTS
// Marquee Experimental 4: ported from kyro/ios a0bca123 (iPhone). Keep behavior in step with the iPhone copy.
import Foundation
import Observation
#if os(tvOS)
import SwiftUI
#endif

// Build 143: Radio station switching, source titles and display names.
//
// Previous and Next move between stations in the list a station was started
// from (a collection, a shelf, favorites, search results, history). They never
// skip songs: live streams have no tracks to skip. Names are cleaned for
// display only; stored names, IDs, matching rules and stream addresses are
// never changed.

// MARK: - Presentation

enum KyroRadioStationPresentation {
    /// The player header: where the audio comes from.
    static func source(_ station: KyroRadioStation?) -> String {
        guard let station else { return "Radio" }
        if let source = station.customSourceName { return source }
        guard let iptv = station.iptv else { return "Internet Radio" }
        switch iptv.collection {
        case .siriusXM, .musicChoice, .stingray: return iptv.collection.title
        case .otherRadio, .otherMusic:
            // A recognisable brand in the provider's category, else the collection.
            if let brand = KyroMusicClassifier.brand(iptv.category) { return brand.title }
            let category = cleanCategory(iptv.category)
            let generic: Set<String> = ["radio", "radios", "music", "musica", "musique", "audio", "radio stations", "music channels"]
            if !category.isEmpty, category.count <= 28, !generic.contains(category.lowercased()) { return category }
            return iptv.collection.title
        }
    }

    /// A display title without provider prefixes, region tags or quality tags.
    static func title(_ station: KyroRadioStation?) -> String {
        guard let station else { return "" }
        // Build 159: custom sources show the station's name without the call sign and frequency tail.
        if station.customSourceID != nil { return KyroRadioStationName(station.name).title }
        return cleanName(station.name, collection: station.iptv?.collection)
    }

    /// Display-only cleanup. Returns the original name when cleaning would
    /// leave nothing meaningful.
    static func cleanName(_ name: String, collection: KyroMusicCollection?) -> String {
        let original = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard collection != nil else { return original }
        var text = original
        let separators = #"\s*(?:[|:•\-–—]+)\s*"#
        // Region or language tags: "US| ", "[UK] ", "|US| ", "EN: ".
        let region = [#"^\|?\s*[A-Z]{2,3}\s*\|\s*"#, #"^\[[A-Z]{2,3}\]\s*"#, #"^\([A-Z]{2,3}\)\s*"#, #"^[A-Z]{2,3}\s*[:|]\s*"#]
        // Brand prefixes for the channel's own collection only.
        var brands: [String] = []
        switch collection {
        case .siriusXM: brands = [#"^Sirius\s*XM"# + separators, #"^SiriusXM\s+"#, #"^Sirius\s*XM\s+"#, #"^SXM"# + separators, #"^SXM\s+"#]
        case .musicChoice: brands = [#"^Music\s*Choice"# + separators, #"^Music\s*Choice\s+"#, #"^MC"# + separators]
        case .stingray: brands = [#"^Stingray(?:\s+Music)?"# + separators, #"^Stingray\s+Music\s+"#, #"^Stingray\s+"#]
        default: break
        }
        let quality = #"\s*(?:[\(\[]\s*)?(?:FHD|UHD|HD|SD|4K|HEVC|H\.?265|AUDIO(?:\s+ONLY)?|RADIO\s+ONLY|BACKUP)(?:\s*[\)\]])?\s*$"#
        for _ in 0..<3 {
            let before = text
            for pattern in region + brands {
                text = text.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
            }
            text = text.replacingOccurrences(of: quality, with: "", options: [.regularExpression, .caseInsensitive])
            text = text.trimmingCharacters(in: CharacterSet(charactersIn: " |:-–—•").union(.whitespaces))
            if text == before { break }
        }
        let meaningful = text.filter { $0.isLetter || $0.isNumber }.count >= 2
        return meaningful ? text : original
    }

    static func cleanCategory(_ category: String) -> String {
        cleanName(category, collection: .otherRadio)
    }

    /// The secondary line under the title: the IPTV provider or the station's
    /// place, never a repeat of the title or the header.
    static func detail(_ station: KyroRadioStation?) -> String? {
        guard let station else { return nil }
        let candidate: String
        if let iptv = station.iptv {
            let category = cleanCategory(iptv.category)
            candidate = [category, iptv.providerName].filter { !$0.isEmpty }.joined(separator: " · ")
        } else {
            candidate = station.location
        }
        return distinct(candidate, from: [title(station), source(station), station.name])
    }

    /// nil when `line` is empty or repeats any of `others` (ignoring case,
    /// spacing and punctuation), or every part of it already appears.
    static func distinct(_ line: String?, from others: [String]) -> String? {
        guard let line = line?.trimmingCharacters(in: .whitespacesAndNewlines), !line.isEmpty else { return nil }
        let known = Set(others.map(normalized).filter { !$0.isEmpty })
        let parts = line.components(separatedBy: " · ").filter { !known.contains(normalized($0)) }
        guard !parts.isEmpty, !known.contains(normalized(line)) else { return nil }
        return parts.joined(separator: " · ")
    }

    static func normalized(_ text: String) -> String {
        KyroMusicClassifier.tokens(text).joined(separator: " ")
    }

    /// Stream metadata worth showing: not a repeat of the station or source.
    static func track(_ track: KyroRadioTrack?, station: KyroRadioStation?) -> KyroRadioTrack? {
        guard let track, let station else { return nil }
        let names = [title(station), station.name, source(station)]
        guard distinct(track.title, from: names) != nil else { return nil }
        let artist = track.artist.flatMap { distinct($0, from: names + [track.title]) }
        let album = track.album.flatMap { distinct($0, from: names + [track.title]) }
        return KyroRadioTrack(title: track.title, artist: artist, album: album, source: track.source)
    }
}

// MARK: - Station context

/// The ordered list a station was started from.
struct KyroRadioStationContext: Equatable {
    static let maxStations = 500
    let title: String
    let stations: [KyroRadioStation]

    init(title: String, stations: [KyroRadioStation]) {
        self.title = title
        var seen = Set<String>()
        self.stations = Array(stations.filter { seen.insert($0.id).inserted }.prefix(Self.maxStations))
    }

    func index(of id: String?) -> Int? {
        guard let id else { return nil }
        return stations.firstIndex { $0.id == id }
    }

    func contains(_ id: String?) -> Bool { index(of: id) != nil }

    /// The neighbour `offset` places away. Never wraps past either end.
    func neighbor(of id: String?, offset: Int) -> KyroRadioStation? {
        guard let index = index(of: id) else { return nil }
        let target = index + offset
        return stations.indices.contains(target) ? stations[target] : nil
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.title == rhs.title && lhs.stations.map(\.id) == rhs.stations.map(\.id)
    }
}

// MARK: - Sleep timer

/// Pauses radio after a chosen time. Independent of the podcast sleep timer.
@MainActor @Observable
final class KyroRadioSleepTimer {
    static let options = [0, 15, 30, 45, 60, 90, 120]
    private(set) var deadline: Date?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let expire: @MainActor () -> Void
    @ObservationIgnored private let sleep: @Sendable (TimeInterval) async throws -> Void

    init(expire: @escaping @MainActor () -> Void,
         sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.expire = expire
        self.sleep = sleep
    }

    var isActive: Bool { deadline != nil }

    func set(minutes: Int, now: Date = Date()) {
        task?.cancel()
        task = nil
        guard minutes > 0, Self.options.contains(minutes) else { deadline = nil; return }
        let end = now.addingTimeInterval(Double(minutes) * 60)
        deadline = end
        let sleep = sleep
        task = Task { [weak self] in
            do { try await sleep(end.timeIntervalSince(now)) } catch { return }
            guard let self, !Task.isCancelled, self.deadline == end else { return }
            self.deadline = nil
            self.task = nil
            self.expire()
        }
    }

    func cancel() { set(minutes: 0) }

    static func label(_ minutes: Int) -> String { minutes == 0 ? "Off" : minutes < 60 ? "\(minutes) minutes" : minutes % 60 == 0 ? "\(minutes / 60) hour\(minutes == 60 ? "" : "s")" : "\(minutes) minutes" }

    static func remaining(until deadline: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(deadline.timeIntervalSince(now).rounded(.up)))
        return seconds >= 3600 ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    #if os(tvOS)
    static let shared = KyroRadioSleepTimer(expire: { KyroRadioPlayer.shared.pause() })
    #endif
}

#if os(tvOS)
// MARK: - Navigator

/// Plays stations with their list and moves to the previous or next one.
@MainActor @Observable
final class KyroRadioStationNavigator {
    static let shared = KyroRadioStationNavigator()
    private(set) var context: KyroRadioStationContext?
    private var player: KyroRadioPlayer { .shared }

    /// Starts `station` and remembers `context` for Previous and Next. Without
    /// a context, an older context that still contains the station is kept.
    func play(_ station: KyroRadioStation, in context: KyroRadioStationContext?) {
        if let context, context.contains(station.id) {
            if self.context != context { self.context = context }
        } else if self.context?.contains(station.id) != true {
            self.context = nil
        }
        player.play(station)
    }

    /// The list Previous and Next use for the current station: its own list,
    /// otherwise Favorites, otherwise Recently Played.
    var activeContext: KyroRadioStationContext? {
        let id = player.station?.id
        if let context, context.contains(id) { return context }
        let favorites = KyroRadioStationContext(title: "Favorites", stations: KyroIPTVMusicLibrary.shared.unifiedFavorites.map(\.station))
        if favorites.contains(id) { return favorites }
        let recent = KyroRadioStationContext(title: "Recently Played", stations: KyroIPTVMusicLibrary.shared.combinedRecentStations)
        return recent.contains(id) ? recent : nil
    }

    func neighbor(_ offset: Int) -> KyroRadioStation? {
        activeContext?.neighbor(of: player.station?.id, offset: offset)
    }

    func step(_ offset: Int) {
        guard let context = activeContext, let next = context.neighbor(of: player.station?.id, offset: offset) else { return }
        play(next, in: context)
    }

    /// "3 of 40 · SiriusXM"
    var positionText: String? {
        guard let context = activeContext, let index = context.index(of: player.station?.id) else { return nil }
        return "\(index + 1) of \(context.stations.count) · \(context.title)"
    }
}

private struct KyroRadioContextKey: EnvironmentKey {
    static let defaultValue: KyroRadioStationContext? = nil
}

extension EnvironmentValues {
    /// The station list a row or tile belongs to.
    var kyroRadioContext: KyroRadioStationContext? {
        get { self[KyroRadioContextKey.self] }
        set { self[KyroRadioContextKey.self] = newValue }
    }
}

extension View {
    func kyroRadioContext(_ title: String, _ stations: [KyroRadioStation]) -> some View {
        environment(\.kyroRadioContext, KyroRadioStationContext(title: title, stations: stations))
    }
}
#endif
#endif
