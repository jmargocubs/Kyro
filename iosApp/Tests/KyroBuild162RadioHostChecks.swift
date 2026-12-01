#if KYRO_RADIO162_HOST_TESTS
import Foundation

/// Build 162: Radio's system Now Playing text, route and commands, plus source contracts for the
/// engine-session routing that host checks cannot run (MPNowPlayingSession needs a device).
@main @MainActor
enum KyroBuild162RadioHostChecks {
    private static var count = 0
    private static func check(_ valid: Bool, _ message: String) {
        precondition(valid, message)
        count += 1
    }

    static func main() throws {
        text()
        routeAndCommands()
        try contracts()
        print("Build 162 Radio Now Playing: \(count) checks passed.")
    }

    private static func iptvStation(_ name: String, collection: KyroMusicCollection) -> KyroRadioStation {
        var station = KyroRadioStation(id: "p:\(name)", name: name, streamURL: URL(string: "http://example.invalid/a.ts"))
        station.iptv = KyroIPTVStationSource(providerID: UUID(), providerName: "Home IPTV", channelID: "c1",
                                             collection: collection, category: "Music", guideID: nil)
        return station
    }

    private static func text() {
        let choice = iptvStation("Music Choice: Hit List", collection: .musicChoice)
        let stationOnly = KyroRadioNowPlayingText.make(station: choice, track: nil)
        check(!stationOnly.title.isEmpty && stationOnly.title != "Radio", "station-only card has the station's name")
        check(stationOnly.artist == "Music Choice · Home IPTV", "source and provider, without repeating the collection")
        check(stationOnly.album == nil, "no album line without a song")

        let song = KyroRadioTrack(title: "Espresso", artist: "Sabrina Carpenter", source: .guide)
        let withSong = KyroRadioNowPlayingText.make(station: choice, track: song)
        check(withSong.title == "Espresso" && withSong.artist == "Sabrina Carpenter",
              "a verified song leads with title and artist")
        check(withSong.album == stationOnly.title, "the station stays on the album line")

        let noArtist = KyroRadioNowPlayingText.make(station: choice,
                                                    track: KyroRadioTrack(title: "Live Mix", artist: nil, source: .icy))
        check(noArtist.artist == stationOnly.title, "a song with no artist falls back to the station, never blank")

        let echo = KyroRadioNowPlayingText.make(station: choice,
                                                track: KyroRadioTrack(title: choice.name, artist: nil, source: .icy))
        check(echo == stationOnly, "metadata that only repeats the station is not shown as a song")

        let sirius = iptvStation("SiriusXM: Hits 1", collection: .siriusXM)
        let listing = KyroRadioNowPlayingText.make(
            station: sirius, track: KyroRadioTrack(title: "Song", artist: "Singer", source: .providerListing))
        check(listing.title != "Song" && listing.artist == "Listed: Song — Singer",
              "an unconfirmed broadcast listing is never presented as the playing song")

        let web = KyroRadioStation(id: "w", name: "WXRT", streamURL: URL(string: "https://example.invalid/w"),
                                   countryCode: "US", state: "Illinois")
        let webCard = KyroRadioNowPlayingText.make(station: web, track: nil)
        check(webCard.title == "WXRT" && webCard.artist.hasPrefix("Internet Radio"), "an internet station shows its source")

        let blank = KyroRadioStation(id: "b", name: "  ", streamURL: URL(string: "https://example.invalid/b"))
        check(!KyroRadioNowPlayingText.make(station: blank, track: nil).title.trimmingCharacters(in: .whitespaces).isEmpty,
              "even a nameless station has a title")
    }

    private static func routeAndCommands() {
        check(KyroRadioNowPlayingRoute.resolve(isIPTV: true, hasEngineSession: true) == .engineSession,
              "IPTV audio with an engine session publishes into that session (the Build 161 blank card)")
        check(KyroRadioNowPlayingRoute.resolve(isIPTV: true, hasEngineSession: false) == .sharedCenters,
              "before the session exists, the shared centers carry the station card")
        check(KyroRadioNowPlayingRoute.resolve(isIPTV: false, hasEngineSession: true) == .sharedCenters,
              "a bare-AVPlayer station never writes into a leftover IPTV session")
        let middle = KyroRadioRemoteCommands(hasPrevious: true, hasNext: true)
        check(middle.previousStation && middle.nextStation && !middle.seek && !middle.skip,
              "previous/next station, never seek or skip on live radio")
        let alone = KyroRadioRemoteCommands(hasPrevious: false, hasNext: false)
        check(!alone.previousStation && !alone.nextStation, "a station without a list offers no station skipping")
    }

    private static func contracts() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("iosApp/Kyro/Radio")
        let player = try String(contentsOf: root.appendingPathComponent("KyroRadioPlayer.swift"), encoding: .utf8)
        check(player.contains("iptvEngine?.setNowPlayingInfo(info)"), "engine route stages metadata on the engine")
        check(player.contains("iptvEngine?.nowPlayingSession?.remoteCommandCenter"), "engine route uses the session's commands")
        check(player.contains("if boundCommandCenter !== routeCommandCenter"), "commands follow the route when the session appears")
        check(!player.contains("MPNowPlayingInfoPropertyPlaybackRate: isPlayingAudio"),
              "the session's own rate is not overwritten")
        check(player.contains("iptvEngine?.setNowPlayingInfo([:])"), "stopping clears the session card")
        let engine = try String(contentsOf: root.appendingPathComponent("KyroIPTVAudioEngine.swift"), encoding: .utf8)
        check(engine.contains("engine?.audioNowPlayingSession") && engine.contains("setAudioNowPlayingInfo(nowPlayingInfo)"),
              "the IPTV engine exposes its session and replays staged metadata on a new engine")
        let artwork = player.range(of: "private func loadArtwork").map { String(player[$0.lowerBound...].prefix(900)) } ?? ""
        check(artwork.contains("self.station?.id == station.id"), "late artwork from a previous station is dropped")
    }
}
#endif
