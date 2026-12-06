#if os(tvOS) || KYRO_STANDALONE_TESTS
// Marquee Experimental 4: ported from kyro/ios a0bca123 (iPhone). Keep behavior in step with the iPhone copy.
import Foundation

/// Build 162: what Radio puts on the Lock Screen, Control Center and connected accessories.
///
/// The card is never blank while a station is selected: the station's name and its source fill
/// it until a song is known. A song comes only from `KyroRadioStationPresentation.track`, which
/// already drops guide text that merely repeats the station. There is no duration or position:
/// a live stream is published as live, so the system shows no scrubber or seek.
struct KyroRadioNowPlayingText: Equatable, Sendable {
    let title: String
    let artist: String
    let album: String?

    static func make(station: KyroRadioStation, track: KyroRadioTrack?) -> KyroRadioNowPlayingText {
        let stationTitle = nonEmpty(KyroRadioStationPresentation.title(station)) ?? nonEmpty(station.name) ?? "Radio"
        let source = KyroRadioStationPresentation.source(station)
        if let shown = KyroRadioStationPresentation.track(track, station: station), shown.source == .providerListing {
            // A public broadcast listing is not confirmed against this relay's audio. The station
            // stays the title; the listing is named as a listing, never as the song playing.
            let listing = [shown.title, nonEmpty(shown.artist)].compactMap { $0 }.joined(separator: " — ")
            return KyroRadioNowPlayingText(title: stationTitle, artist: "Listed: \(listing)", album: source)
        }
        if let shown = KyroRadioStationPresentation.track(track, station: station) {
            // The station stays on the album line, so a song is never mistaken for the station.
            let album = shown.source == .visual ? (shown.album ?? stationTitle) : stationTitle
            return KyroRadioNowPlayingText(title: shown.title, artist: nonEmpty(shown.artist) ?? stationTitle,
                                           album: album)
        }
        // "Music Choice · Provider" or "Internet Radio · Chicago, Illinois". An IPTV station's
        // location already starts with its collection, so a part is never repeated.
        var parts = [source]
        for part in (nonEmpty(station.location) ?? "").components(separatedBy: " · ") {
            guard let part = nonEmpty(part),
                  !parts.contains(where: { $0.caseInsensitiveCompare(part) == .orderedSame }) else { continue }
            parts.append(part)
        }
        return KyroRadioNowPlayingText(title: stationTitle, artist: parts.joined(separator: " · "), album: nil)
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

/// Where Radio's system media lives for the current route.
enum KyroRadioNowPlayingRoute: Equatable, Sendable {
    /// A bare AVPlayer: the process-wide info and command centers (`SharedNowPlayingArbiter`).
    case sharedCenters
    /// AetherEngine's audio AVPlayer (IPTV music) owns an `MPNowPlayingSession`, which iOS shows
    /// instead of the shared centers. Metadata goes to the engine (`setAudioNowPlayingInfo`) and
    /// commands to the session's own command center. Build 161 wrote the shared centers here,
    /// and the Lock Screen showed a blank card with the session's default transport.
    case engineSession

    static func resolve(isIPTV: Bool, hasEngineSession: Bool) -> KyroRadioNowPlayingRoute {
        isIPTV && hasEngineSession ? .engineSession : .sharedCenters
    }
}

/// The system transport Radio offers: play and pause always, previous and next station only when
/// the station's list has neighbours, never stop, seek or skip on a live stream.
struct KyroRadioRemoteCommands: Equatable, Sendable {
    let previousStation: Bool
    let nextStation: Bool
    let seek = false
    let skip = false

    init(hasPrevious: Bool, hasNext: Bool) {
        previousStation = hasPrevious
        nextStation = hasNext
    }
}
#endif
