#if KYRO_STANDALONE_TESTS
import Foundation

@main
struct KyroBuild157HostChecks {
    @MainActor private static var count = 0

    @MainActor static func main() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let calendar = UTC()
        meter()
        unifiedRecentOrdering()
        reports(calendar)
        try await persistence(directory, calendar)
        try await transportHandoff(directory)
        personalization(calendar)
        try backup()
        try await cache(directory)
        try sourceContracts()
        print("Build 157: \(count) Radio activity, personalization, real SQLite, cache and source checks passed.")
    }

    @MainActor private static func check(_ condition: Bool, _ message: String) {
        guard condition else { print("FAIL: \(message)"); exit(1) }
        count += 1
    }

    private static func UTC() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        cal.firstWeekday = 2
        return cal
    }

    private static func day(_ day: Int, _ cal: Calendar, month: Int = 11, year: Int = 2026) -> Date {
        cal.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private static func station(_ id: Int, _ tag: String, url: URL? = nil) -> KyroRadioStation {
        .init(id: String(format: "aa9282e9-1821-4b22-8b25-%012d", id), name: "Station \(id)",
              streamURL: url ?? URL(string: "https://radio.example.org/\(id)"), tags: [tag])
    }

    @MainActor private static func meter() {
        let station = station(1, "jazz")
        let verified = KyroRadioTrackParser.icy("Sam - Real Song", stationName: station.name)
        let unverified = KyroRadioTrackParser.timed(title: "Mystery Track", artist: nil, album: nil, stationName: station.name)
        let a = KyroRadioActivityIdentity(station: station, verifiedTrack: verified)
        let b = KyroRadioActivityIdentity(station: station, verifiedTrack: unverified)
        let date = Date(timeIntervalSince1970: 0)
        var meter = KyroRadioActivityMeter()
        check(a.song?.artist == "Sam" && b.song == nil, "attribution requires verified artist and title")
        check(KyroRadioTrackParser.icy(station.name, stationName: station.name) == nil, "station identity is not a song")
        check(meter.boundary(nil, uptime: 0, date: date) == nil, "connecting or failed startup records nothing")
        check(meter.boundary(a, uptime: 50, date: date) == nil, "playing starts the clock without counting startup")
        check(meter.boundary(a, uptime: 52, date: date) == nil, "duplicate playing or track events don't restart the clock")
        let first = meter.boundary(nil, uptime: 60, date: date)
        check(first?.seconds == 10 && first?.identity.song?.title == "Real Song", "buffering closes exact active interval")
        check(meter.boundary(nil, uptime: 66, date: date, checkpoint: true) == nil, "buffering checkpoints add nothing")
        check(meter.boundary(b, uptime: 68, date: date) == nil, "resume excludes wait")
        let periodic = meter.boundary(b, uptime: 83, date: date, checkpoint: true)
        check(periodic?.seconds == 15 && periodic?.identity.song == nil, "active checkpoint preserves unavailability")
        let transition = meter.boundary(a, uptime: 85, date: date)
        check(transition?.seconds == 2 && transition?.identity.song == nil, "new metadata is not applied retroactively")
        check(meter.boundary(nil, uptime: 88, date: date)?.seconds == 3, "pause or interruption closes last interval")
        check(meter.boundary(nil, uptime: 1_000, date: date) == nil, "time away is never attributed")
        _ = meter.boundary(a, uptime: 1_010, date: date)
        check(meter.boundary(a, uptime: 1_080, date: date, checkpoint: true) == nil, "discard missed checkpoint gap")
        check(meter.boundary(nil, uptime: 1_083, date: date)?.seconds == 3, "measurement recovers after a missed gap")
        _ = meter.boundary(a, uptime: 1_090, date: date)
        meter.reset()
        check(meter.boundary(nil, uptime: 1_094, date: date) == nil, "reset prevents old active interval reappearing")
    }

    @MainActor private static func transportHandoff(_ root: URL) async throws {
        let store = KyroRadioActivityStore(file: root.appendingPathComponent("transport.sqlite"))
        let recorder = KyroRadioActivityRecorder(store: store)
        let radio = KyroRadioActivityIdentity(station: station(11, "jazz"), verifiedTrack: nil)
        let tv = KyroRadioActivityIdentity(station: station(12, "country"), verifiedTrack: nil)
        let now = Date()
        recorder.update(radio, uptime: 100, date: now)
        recorder.update(tv, uptime: 105, date: now, transport: .liveTV)
        recorder.update(nil, uptime: 106, date: now)
        recorder.update(radio, uptime: 107, date: now, checkpoint: true)
        recorder.update(nil, uptime: 112, date: now, transport: .liveTV)
        let report = try await recorder.report(.all)
        check(report.seconds == 12, "Radio-to-Live-TV handoff counts time once")
        check(report.stations.first(where: { $0.id == tv.id })?.seconds == 7,
              "late Radio stops and checkpoints cannot change the Live TV interval")
    }

    @MainActor private static func unifiedRecentOrdering() {
        typealias Play = KyroRadioLibraryShelves.Played
        let now = Date()
        let radio = [Play(id: "browser", date: now.addingTimeInterval(-2)),
                     Play(id: "custom:iheart", date: now.addingTimeInterval(-4))]
        let iptv = [Play(id: "provider:sirius", date: now),
                    Play(id: "provider:music-choice", date: now.addingTimeInterval(-3)),
                    Play(id: "provider:sirius", date: .distantPast),
                    Play(id: "provider:legacy-radio", date: .distantPast)]
        check(KyroRadioLibraryShelves.recent(radio, iptv) ==
              ["provider:sirius", "browser", "provider:music-choice", "custom:iheart", "provider:legacy-radio"],
              "unified history uses actual time, deduplicates identities and puts undated legacy records last")
    }

    @MainActor private static func reports(_ cal: Calendar) {
        let now = day(29, cal).addingTimeInterval(300)
        let a = KyroRadioActivityIdentity(station: station(1, "jazz"), verifiedTrack: .init(title: "Tune", artist: "Band"))
        var iptv = station(2, "country")
        let provider = UUID()
        iptv.iptv = .init(providerID: provider, providerName: "Private", channelID: "2", collection: .musicChoice,
                          category: "Music Choice | Country", guideID: nil)
        let b = KyroRadioActivityIdentity(station: iptv, verifiedTrack: nil)
        var totals = KyroRadioActivityTotals()
        totals.add([
            .init(identity: a, end: day(29, cal).addingTimeInterval(4), seconds: 10),
            .init(identity: b, end: now, seconds: 20),
            .init(identity: a, end: day(27, cal).addingTimeInterval(60), seconds: 30),
            .init(identity: a, end: day(1, cal, month: 10).addingTimeInterval(60), seconds: 20),
            .init(identity: a, end: day(1, cal, month: 12, year: 2025).addingTimeInterval(60), seconds: 10),
        ], now: now, calendar: cal)
        let today = KyroRadioActivityReport(totals, period: .today, now: now, calendar: cal)
        check(today.seconds == 24 && today.verifiedSeconds == 4, "midnight splits only measured seconds")
        check(today.average == 24 && today.stations.map(\.id) == [iptv.id, a.id], "today's average and station order")
        check(today.sources.map(\.title) == ["Music Choice", "Internet Radio"], "measured source breakdown")
        check(today.genres.first?.id == "country" && today.genres.contains { $0.id == "jazz" }, "verified station genre ranking")
        check(today.songs.first?.seconds == 4 && today.artists.first?.title == "Band", "only verified artist and song ranked")
        check(today.currentStreak == 3 && today.longestStreak == 3, "midnight and adjacent days form streaks")
        let week = KyroRadioActivityReport(totals, period: .week, now: now, calendar: cal)
        let month = KyroRadioActivityReport(totals, period: .month, now: now, calendar: cal)
        let year = KyroRadioActivityReport(totals, period: .year, now: now, calendar: cal)
        let all = KyroRadioActivityReport(totals, period: .all, now: now, calendar: cal)
        check(week.seconds == 60 && abs(week.average - 60.0 / 7) < 0.0001, "week includes inactive elapsed days")
        check(month.seconds == 60 && year.seconds == 80 && all.seconds == 90, "calendar month/year/all ranges")
        check(KyroRadioActivityReport(.init(), period: .all, now: now, calendar: cal).since == nil, "no invented baseline")
        let later = day(3, cal, month: 12)
        let laterReport = KyroRadioActivityReport(totals, period: .all, now: later, calendar: cal)
        check(laterReport.currentStreak == 0 && laterReport.longestStreak == 3, "a gap breaks only the current streak")
        check(laterReport.seconds == 90 && laterReport.verifiedSeconds == 60, "older than a year retains station time, not song detail")
    }

    @MainActor private static func persistence(_ root: URL, _ cal: Calendar) async throws {
        let defaults = UserDefaults(suiteName: "kyro.build157.\(UUID())")!
        let library = KyroRadioLibrary(defaults: defaults)
        let publicStation = station(1, "jazz", url: URL(string: "https://user:password@example.org/live?private-credential=1"))
        library.recordPlay(publicStation)
        library.setFavorite(publicStation, true)
        let collections = KyroRadioCollectionsStore(defaults: defaults)
        _ = try collections.create("Mine")
        let songs = KyroRadioSongHistory(fileURL: nil)
        let song = KyroRadioTrack(title: "Tune", artist: "Band")
        _ = songs.record(song, stationID: publicStation.id, stationName: publicStation.name, sourceTitle: "Internet Radio")
        let dir = root.appendingPathComponent("activity", isDirectory: true)
        let file = dir.appendingPathComponent("radio.sqlite")
        let podcast = root.appendingPathComponent("podcast-test-sentinel")
        let sentinel = Data("untouched".utf8)
        try sentinel.write(to: podcast)
        let store = KyroRadioActivityStore(file: file)
        let now = day(29, cal).addingTimeInterval(80)
        let identity = KyroRadioActivityIdentity(station: publicStation, verifiedTrack: song)
        try await store.append([.init(identity: identity, end: now, seconds: 15)], now: now, calendar: cal)
        try await store.append([.init(identity: identity, end: now, seconds: 8)], now: now, calendar: cal)
        let reopened = KyroRadioActivityStore(file: file)
        let saved = try await reopened.report(.all, now: now, calendar: cal)
        check(saved.seconds == 23 && saved.songs[0].seconds == 23, "SQLite persists and merges per-day writes")
        let bytes = try Data(contentsOf: file)
        check(bytes.range(of: Data("private-credential".utf8)) == nil
              && bytes.range(of: Data("example.org".utf8)) == nil, "no stream URL or credential is in the database")
        try await reopened.reset()
        let after = try await KyroRadioActivityStore(file: file).report(.all, now: now, calendar: cal)
        check(after.seconds == 0 && after.songs.isEmpty && after.since == nil, "reopened reset is permanent and isolated")
        let podcastBytes = try Data(contentsOf: podcast)
        check(podcastBytes == sentinel && library.favorites.count == 1 && library.history.count == 1 &&
              songs.entries.count == 1 && collections.state.collections.count == 1, "reset leaves podcast, songs, collections, favorites and history alone")
        let recorder = KyroRadioActivityRecorder(store: .init(file: nil))
        let liveNow = Date()
        recorder.update(identity, uptime: 100, date: liveNow.addingTimeInterval(-4))
        recorder.update(identity, uptime: 102, date: liveNow.addingTimeInterval(-2), checkpoint: true)
        let reset = await recorder.reset(restart: identity, uptime: 103)
        recorder.update(nil, uptime: 104, date: liveNow)
        let postReset = try await recorder.report(.all)
        check(reset && postReset.seconds == 1 && recorder.resetRevision == 1, "reset is ordered after queued save; active audio starts fresh")
    }

    @MainActor private static func personalization(_ cal: Calendar) {
        let favored = station(1, "jazz")
        let heard = station(2, "classical")
        let now = day(29, cal).addingTimeInterval(3600)
        var totals = KyroRadioActivityTotals()
        totals.days[PodcastActivityDay.key(now, calendar: cal), default: .init()]
            .add(.init(station: heard, verifiedTrack: nil), seconds: 1_800)
        let report = KyroRadioActivityReport(totals, period: .all, now: now, calendar: cal)
        let taste = KyroRadioTaste(report: report, favorites: [favored], recent: [heard, favored])
        let classical = (12...16).map { station($0, "classical") }
        let jazz = (20...22).map { station($0, "jazz") }
        let other = station(30, "news")
        let clone = station(31, "classical", url: classical[0].streamURL)
        let candidates = [other, favored, heard] + classical + jazz + [clone, classical[0]]
        let layout = KyroRadioDiscoverLayout()
        let result = KyroRadioPersonalization.rank(candidates, taste: taste, dismissed: [jazz[2].id], layout: layout)
        let all = result.shelves.values.flatMap { $0 }
        check(taste.genres.first == .classical && result.anchorTitle == heard.name, "measured duration outweighs incidental favorites")
        check(result.shelves[.because]?.allSatisfy(KyroRadioGenre.classical.matches) == true, "Because shelf matches the known station")
        check(result.shelves[.recommended]?.contains(jazz[0]) == true, "favorite-station genre factors in")
        check(Set(all.map(\.id)).count == all.count && !all.contains(clone), "no cross-shelf or same-feed duplicates")
        check(!all.contains(favored) && !all.contains(heard) && !all.contains(jazz[2]), "new suggestions exclude played, saved and dismissed")
        var reordered = layout
        reordered.move(.newStations, by: -3)
        let replay = KyroRadioPersonalization.rank(candidates, taste: taste, dismissed: [jazz[2].id], layout: reordered)
        check(result.shelves == replay.shelves && reordered.visible.first == .newStations, "reordering does not reshuffle station assignment")
        reordered.hidden.insert(.because)
        reordered.personalized = false
        let neutral = KyroRadioPersonalization.rank(candidates, taste: taste, dismissed: [], layout: reordered)
        check(neutral.genres.isEmpty && Set(neutral.shelves.keys) == [.newStations], "personalization off leaves neutral discovery only")
    }

    @MainActor private static func backup() throws {
        let defaults = UserDefaults(suiteName: "kyro.build157.\(UUID())")!
        let prefs = KyroRadioDiscoverPreferences(defaults: defaults)
        prefs.update { $0.move(.favoriteGenres, by: -2); $0.hidden.insert(.because); $0.personalized = false }
        prefs.dismiss("private-provider:42")
        let fresh = KyroRadioDiscoverPreferences(defaults: defaults)
        check(fresh.layout == prefs.layout && fresh.dismissed == prefs.dismissed, "Discover preferences and dismissals persist locally")
        let settings = KyroRadioBackupSettings.make(library: KyroRadioLibrary(defaults: defaults), defaults: defaults, discover: prefs)
        let portable = settings.first { $0.id == "radio.discoverLayout" }!
        let value = portable.read()!
        check(portable.validate(value) && KyroRadioDiscoverLayout(backup: value) == prefs.layout, "portable Discover settings validate and round trip")
        check(!SettingsBackupSafety.isSuspiciousValue(value) && !String(describing: value).contains("private-provider")
              && !settings.contains { $0.id.contains("history") || $0.id.contains("activity") || $0.id.contains("statistics") },
              "no dismissal IDs, statistics, or history in Settings Backup")
        let oldLayout = prefs.layout
        prefs.update { $0 = .init() }
        try portable.write(value)
        check(prefs.layout == oldLayout && prefs.dismissed == ["private-provider:42"], "restore reapplies layout, not dismissals")
        let v156 = KyroRadioLibrarySection.allCases.filter { !KyroRadioLibrarySection.addedInBuild157.contains($0) }
        var legacy = Dictionary(uniqueKeysWithValues: v156.map { ($0.hideKey, BackupValue.bool($0 == .collections)) })
        legacy["order"] = .string(v156.map(\.rawValue).joined(separator: ","))
        let restored = KyroRadioLibraryLayout(backup: .record(legacy))
        check(restored?.order == KyroRadioLibrarySection.allCases && restored?.hidden == [.collections],
              "Build 156 Library backup gains new sections without losing visibility choices")
    }

    @MainActor private static func cache(_ root: URL) async throws {
        let defaults = UserDefaults(suiteName: "kyro.build157.\(UUID())")!
        let dir = root.appendingPathComponent("directory")
        let date = Date()
        let transport: KyroRadioBrowserClient.Transport = { request in
            let url = request.url!
            let data = url.path == "/json/servers"
                ? Data(#"[{"name":"de1.api.radio-browser.info"}]"#.utf8)
                : Data(#"[{"stationuuid":"aa9282e9-1821-4b22-8b25-000000000100","name":"Cached Jazz","url":"https://public.example/live","lastcheckok":1,"tags":"jazz"}]"#.utf8)
            return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let client = KyroRadioBrowserClient(transport: transport, defaults: defaults, cacheDirectory: dir, now: { date })
        let cold = await client.recommendationPool(.worldwide(), cachedOnly: true)
        check(cold.isEmpty, "cache miss does not fetch")
        let loaded = await client.recommendationPool(.worldwide(), cachedOnly: false)
        check(loaded.first?.name == "Cached Jazz", "refresh fills public recommendation cache")
        let offline: KyroRadioBrowserClient.Transport = { _ in throw URLError(.notConnectedToInternet) }
        let warm = KyroRadioBrowserClient(transport: offline, defaults: defaults, cacheDirectory: dir,
                                         now: { date.addingTimeInterval(900) })
        let cached = await warm.recommendationPool(.worldwide(), cachedOnly: true)
        let requests = await warm.sentRequests
        check(cached == loaded && requests.isEmpty, "disk cache renders before any refresh, even offline")
        let expired = KyroRadioBrowserClient(transport: offline, defaults: defaults, cacheDirectory: dir,
                                            now: { date.addingTimeInterval(8 * 86_400) })
        let stale = await expired.recommendationPool(.worldwide(), cachedOnly: true)
        check(stale.isEmpty, "expired cache isn't presented as valid")
    }

    @MainActor private static func sourceContracts() throws {
        let root = "iosApp/iosApp/Kyro/Radio/"
        let player = try String(contentsOfFile: root + "KyroRadioPlayer.swift", encoding: .utf8)
        let engine = try String(contentsOfFile: root + "KyroIPTVAudioEngine.swift", encoding: .utf8)
        let discover = try String(contentsOfFile: root + "KyroRadioPersonalizedViews.swift", encoding: .utf8)
        check(player.contains("setActivityPlaying(status == .playing") &&
              player.contains("case .waiting:\n            setActivityPlaying(false)") &&
              player.contains("private func tearDownPlayer() {\n        setActivityPlaying(false)"),
              "both transports meter real playing and stop at all teardown boundaries")
        check(engine.contains("audioOnly: plan.audioOnly") && engine.contains("\"iptv_metadata\"") &&
              engine.contains("case .idle, .paused: .inactive"), "IPTV audio-only transport and diagnostics remain in place")
        check(discover.contains("cachedOnly: true") && discover.contains("cachedOnly: false") &&
              discover.contains("channelPage(providerID: index.providerID") && discover.contains("activeIndexes.prefix(4)"),
              "cached then refreshed Discover with bounded indexed IPTV reads")
    }
}
#endif
