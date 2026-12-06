#if KYRO_TV_RADIO_HOST_CHECKS
// Marquee Experimental 4 host checks: Apple TV Radio and Letterboxd rules that run on macOS
// without a simulator. Run with scripts/run-marquee-radio-social-host-checks.sh.
import Foundation

@main
struct KyroTVRadioSocialHostChecks {
    nonisolated(unsafe) static var failures = 0
    nonisolated(unsafe) static var passed = 0

    static func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
        if condition() { passed += 1 } else { failures += 1; print("FAIL line \(line): \(message)") }
    }

    @MainActor static func main() async throws {
        transport()
        artwork()
        sourceForm()
        text()
        activityGrid()
        musicIndex()
        homeRadioOrder()
        try letterboxdFeed()
        letterboxdText()
        await letterboxdFeedback()
        smartStreams()
        foregroundIntent()
        radioProviderRefusal()
        sportsFallback()
        print("\(passed) checks passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }

    @MainActor
    static func sportsFallback() {
        let scheduler = HostSportsScheduler()
        let driver = HostSportsDriver()
        let coordinator = KyroSportsPlaybackCoordinator(scheduler: scheduler)
        coordinator.driver = driver
        let game = KyroSportsGame(id: "fixture")
        let candidates = ["a", "b", "c"].map { KyroSportsStreamMatch(channel: .init(id: $0, name: $0)) }
        let result = KyroSportsStreamMatchResult(matches: candidates, autoPlayCandidates: candidates)
        func tap() {
            coordinator.start(result, for: game, token: coordinator.beginSearching(game), allowsAutomaticPlayback: true)
        }
        tap()
        check(driver.starts == ["a"], "only one candidate starts at a time")
        scheduler.now += KyroSportsPlaybackCoordinator.attemptTimeoutSeconds
        scheduler.pending[0]()
        check(driver.timedOut == ["a"] && driver.starts == ["a", "b"], "first deadline falls back exactly once")
        coordinator.cancel()
        scheduler.pending[1]()
        driver.sportsPlaybackState = .playing
        coordinator.sessionDidChange()
        check(driver.starts == ["a", "b"] && driver.stops == 1 && coordinator.phase == .idle,
              "cancel drops both a stale deadline and late playback")
        tap()
        coordinator.playChosen(candidates[2], game: game, result: result)
        scheduler.pending[2]()
        driver.sportsPlaybackState = .failed
        coordinator.sessionDidChange()
        check(driver.starts == ["a", "b", "a", "c"], "manual choice supersedes the automatic queue without fallback")
        tap()
        driver.sportsPlaybackFailureIsTerminal = true
        driver.sportsPlaybackState = .failed
        coordinator.sessionDidChange()
        check(driver.starts == ["a", "b", "a", "c", "a"], "terminal provider failure cannot cascade through feeds")
    }

    static func smartStreams() {
        typealias Selection = TVSmartStreamSelection
        let providerID = UUID()
        let otherProvider = UUID()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func feed(_ name: String, id: String, path: String? = nil, stream: Int? = nil,
                  provider: UUID? = nil, favorite: Bool = false) -> Selection.Feed {
            .init(id: "\((provider ?? providerID).uuidString):\(id)", url: URL(string: "https://example.test/\(path ?? id)")!,
                  streamID: stream, name: name, favorite: favorite)
        }
        let first = feed("Sports HD", id: "a", stream: 12)
        let second = feed("Sports Backup", id: "b")
        let aliasURL = feed("Duplicate link", id: "c", path: "a")
        let aliasID = feed("Duplicate stream", id: "d", stream: 12)
        let foreign = feed("Another provider", id: "e", provider: otherProvider, favorite: true)
        func rank(_ candidates: [Selection.Feed], _ samples: [String: [Selection.Sample]] = [:],
                  excluding: Selection.Feed? = nil) -> [String] {
            Selection.rank(candidates, excluding: excluding, provider: providerID, history: samples, now: now).map(\.id)
        }
        check(rank([first, aliasURL, aliasID, second, foreign]) == [first.id, second.id], "cold-start order, deduplication and provider isolation")
        check(rank([first, aliasURL, aliasID, second], excluding: first) == [second.id], "exclude playing feed and aliases")
        let timeout = Selection.Sample(date: now, started: false)
        let starts = Selection.Sample(date: now, started: true, secondsToStart: 2, stable: true, height: 1080)
        let stalls = Selection.Sample(date: now, started: true, secondsToStart: 11, stable: false, height: 1080)
        check(rank([first, second], [first.id: [timeout], second.id: [starts]]) == [second.id, first.id], "measured start beats recent failure")
        check(rank([first, second], [first.id: [stalls], second.id: [starts]]) == [second.id, first.id], "clean fast start beats a measured stall")
        let old = Selection.Sample(date: now.addingTimeInterval(-40 * 86_400), started: false)
        check(rank([first, second], [first.id: [old]]) == [first.id, second.id], "stale failure has no influence")
        check(rank([first, second], [first.id: [old, starts, starts]]) == [first.id, second.id], "a feed recovers through natural successes")
        check(Selection.quality(name: "Advertised 4K", measuredHeight: 720) == .measured(720), "measured dimensions override an advert")
        check(Selection.quality(name: "Advertised 4K", measuredHeight: nil) == .advertised(2160), "advertised dimensions are labeled")
        check(Selection.quality(name: "Sports HD", measuredHeight: nil) == .unknown, "HD does not invent a resolution")
        check(Selection.defaultAlternateLimit == 5 && Selection.expandedAlternateLimit == 10, "alternate limit choices")
        func same(_ lhs: String, _ rhs: String, subtitle: String? = nil, otherSubtitle: String? = nil,
                  key: Bool = false, shift: TimeInterval = 0) -> Bool {
            Selection.sameProgramme(title: lhs, subtitle: subtitle, episode: nil, summary: nil,
                                    otherTitle: rhs, otherSubtitle: otherSubtitle, otherEpisode: nil, otherSummary: nil,
                                    sameGuideKey: key, startDifference: shift, endDifference: shift)
        }
        check(!same("Cowboys vs Giants", "Cowboys vs Eagles", key: true), "wrong game fails even with the same guide key")
        check(!same("College Basketball", "College Basketball"), "generic label is ambiguous between guide keys")
        check(!same("College Basketball", "College Basketball", subtitle: "Duke vs Kansas", otherSubtitle: "Duke vs UCLA"),
              "different matchups in subtitles don't match")
        check(same("College Basketball", "College Basketball", subtitle: "Duke vs Kansas", otherSubtitle: "Duke vs Kansas"),
              "a corroborated listing can match across guide keys")
        check(!same("College Basketball", "College Basketball", subtitle: "Duke vs Kansas", otherSubtitle: "Duke vs Kansas", shift: 3600),
              "same teams don't identify a separate airing")
        let kickoff = ISO8601DateFormatter().date(from: "2026-11-09T01:20:00Z")!
        check(Selection.namesKickoff("Bears vs Buccaneers • 11/8 8:20 PM ET", at: kickoff), "exact named kickoff handles local date and zone")
        check(!Selection.namesKickoff("Bears vs Buccaneers • 11/8 1:00 PM ET", at: kickoff), "same-day different kickoff is rejected")
        check(!Selection.namesKickoff("Bears vs Buccaneers • 11/8", at: kickoff), "date alone is ambiguous")
    }

    static func foregroundIntent() {
        var intent = TVLiveForegroundIntent()
        intent.park(generation: 3, wasRequestedToPlay: true)
        check(intent.consume(generation: 3), "background playback gets a foreground tune")
        check(!intent.consume(generation: 3), "foreground retune is one shot")
        intent.park(generation: 4, wasRequestedToPlay: false)
        check(!intent.consume(generation: 4), "manual pause stays paused")
        intent.park(generation: 5, wasRequestedToPlay: true)
        check(!intent.consume(generation: 6), "another tune invalidates a stale generation")
        intent.park(generation: 7, wasRequestedToPlay: true)
        intent.invalidate()
        check(!intent.consume(generation: 7), "dismissal or source handoff clears the intent")
    }

    static func radioProviderRefusal() {
        var machine = KyroRadioPlaybackMachine()
        let station = KyroRadioStation(id: "station", name: "Station", streamURL: URL(string: "https://example.test/1.ts"))
        _ = machine.play(station)
        let generation = machine.generation
        check(machine.providerUnavailable(generation: generation - 1).isEmpty, "previous station cannot stop the new one")
        check(machine.providerUnavailable(generation: generation) == [.stopPlayer], "provider refusal stops without scheduling another connection")
        check(machine.state == .failed(.streamFailed), "provider refusal offers explicit retry")
    }

    @MainActor
    static func letterboxdFeedback() async {
        let suite = "test.kyro.letterboxd.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LetterboxdSocialStore(defaults: defaults, loader: { name in
            switch name {
            case "missing_user": throw LetterboxdFeedError.unavailable
            case "temp_user": throw URLError(.timedOut)
            default: return []
            }
        })
        store.update { $0.enabled = true }
        check(store.setOwnUsername("https://other.test/a") != nil, "invalid username format is rejected before save")
        check(store.setOwnUsername("valid_user") == nil, "a valid username is saved locally")
        check(store.add("missing_user temp_user") == nil, "saved members are not confused with successful loads")
        await store.refresh()
        check(store.feedStatus["valid_user"] == .loaded, "an empty but valid public feed loads successfully")
        check(store.feedStatus["missing_user"] == .unavailable, "unavailable public feed is distinct")
        check(store.feedStatus["temp_user"] == .temporaryError, "a timeout is not an invalid username")
        store.selectScope(.unavailable)
        check(store.feedStatus.isEmpty, "feedback cannot leak across profiles")
    }

    // MARK: Radio

    static func transport() {
        let https = URL(string: "https://example.test/stream.mp3")!
        let http = URL(string: "http://example.test/stream.mp3")!
        let hls = URL(string: "http://example.test/live/index.m3u8")!
        check(KyroRadioTransport.plan(for: https, isHLS: false, requiresRelay: false) == .direct, "HTTPS plays directly")
        check(KyroRadioTransport.plan(for: http, isHLS: false, requiresRelay: true) == .relay, "plain HTTP uses the relay")
        check(KyroRadioTransport.plan(for: hls, isHLS: false, requiresRelay: true) == .refused, "plain-HTTP HLS by extension is refused")
        check(KyroRadioTransport.plan(for: http, isHLS: true, requiresRelay: true) == .refused, "plain-HTTP HLS by flag is refused")
    }

    static func artwork() {
        check(KyroRadioArtworkAddress.secure(URL(string: "http://img.example.test:80/a.png")!)?.absoluteString
              == "https://img.example.test/a.png", "HTTP artwork is upgraded to HTTPS, dropping port 80")
        check(KyroRadioArtworkAddress.secure(URL(string: "https://img.example.test/a.png")!) != nil, "HTTPS artwork is kept")
        check(KyroRadioArtworkAddress.secure(URL(string: "https://user:pw@img.example.test/a.png")!) == nil, "credentials are refused")
        check(KyroRadioArtworkAddress.secure(URL(string: "file:///etc/hosts")!) == nil, "non-web schemes are refused")
    }

    static func sourceForm() {
        switch KyroRadioSourceFormInput.validate(name: "  Kitchen  ", playlist: "http://example.test/list.m3u", guide: "") {
        case .success(let value):
            check(value.name == "Kitchen" && value.guide == nil && value.playlist.scheme == "http", "valid form trims and accepts plain HTTP")
        case .failure: check(false, "valid form rejected")
        }
        check((try? KyroRadioSourceFormInput.validate(name: "", playlist: "https://a.test/x", guide: "").get()) == nil, "empty name rejected")
        check((try? KyroRadioSourceFormInput.validate(name: "A", playlist: "ftp://a.test/x", guide: "").get()) == nil, "ftp playlist rejected")
        check((try? KyroRadioSourceFormInput.validate(name: "A", playlist: "https://a.test/x", guide: "not a url").get()) == nil, "bad guide rejected")
        check((try? KyroRadioSourceFormInput.validate(name: String(repeating: "n", count: 65), playlist: "https://a.test/x", guide: "").get()) == nil,
              "long name rejected")
    }

    static func text() {
        check(KyroRadioTVText.duration(0) == "0 min", "zero duration")
        check(KyroRadioTVText.duration(30) == "Under a minute", "under a minute")
        check(KyroRadioTVText.duration(45 * 60) == "45 min", "minutes")
        check(KyroRadioTVText.duration(2 * 3600) == "2 h", "whole hours")
        check(KyroRadioTVText.duration(2 * 3600 + 15 * 60) == "2 h 15 min", "hours and minutes")
        check(KyroRadioTVText.status(.playing) == "Playing", "playing status")
        check(KyroRadioTVText.status(.failed(.noStream), note: "Relay unavailable") == "Relay unavailable", "failure note wins")
        check(KyroRadioTVText.status(.failed(.noStream)) == KyroRadioPlaybackError.noStream.message, "failure message")
        check(KyroRadioTVText.intensity(0, maximum: 100) == 0, "no listening is level 0")
        check(KyroRadioTVText.intensity(1, maximum: 100) == 1, "a little listening is level 1")
        check(KyroRadioTVText.intensity(100, maximum: 100) == 4, "the busiest day is level 4")
        var station = KyroRadioStation(id: "s", name: "S", streamURL: nil, country: "United States", codec: "aac", bitrate: 128)
        station.customSourceName = "Home Server"
        check(KyroRadioTVText.details(station) == "Home Server · 128 kbps AAC · United States", "details leave out the unknown")
    }

    static func activityGrid() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 1
        let end = calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 20))! // a Thursday
        let todayKey = PodcastActivityDay.key(end, calendar: calendar)
        let grid = KyroRadioTVText.activityGrid(daily: [todayKey: 600], end: end, weeks: 12, calendar: calendar)
        check(grid.count == 12 && grid.allSatisfy { $0.count == 7 }, "12 weeks of 7 days")
        let last = grid[11]
        check(last[4]?.key == todayKey && last[4]?.seconds == 600, "today is in the last column with its seconds")
        check(last[5] == nil && last[6] == nil, "days after today are empty")
        check(grid[0][0] != nil && grid[0][0]?.seconds == 0, "the first day is present with no listening")
    }

    static func musicIndex() {
        let provider = UUID()
        let entries = [
            KyroTVMusicCatalogEntry(id: "1", name: "SiriusXM Hits 1", category: "Music", logo: URL(string: "http://logo.test/1.png"), guideID: nil),
            KyroTVMusicCatalogEntry(id: "1", name: "SiriusXM Hits 1", category: "Music", logo: nil, guideID: nil),
            KyroTVMusicCatalogEntry(id: "2", name: "ESPN", category: "Sports", logo: nil, guideID: nil),
            KyroTVMusicCatalogEntry(id: "3", name: "SiriusXM Chill", category: "Hidden", logo: nil, guideID: nil),
        ]
        let index = KyroTVMusicIndexer.build(providerID: provider, providerName: "P", signature: "sig", entries: entries,
                                             preferences: .init(), hidden: ["Hidden"])
        check(index.count(.siriusXM) == 1, "a SiriusXM brand channel is indexed once; hidden categories are left out")
        check(index.total == 1, "a sports channel is not music")
        let channels = [
            KyroTVMusicChannel(id: "a", name: "Classic Rock Radio", category: "", collection: .otherRadio, logo: nil, guideID: nil),
            KyroTVMusicChannel(id: "b", name: "Rock Café", category: "", collection: .otherRadio, logo: nil, guideID: nil),
            KyroTVMusicChannel(id: "c", name: "Jazz", category: "", collection: .otherRadio, logo: nil, guideID: nil),
        ]
        check(KyroTVMusicIndexer.search("rock", in: channels, limit: 10).map(\.id) == ["b", "a"], "prefix matches come first")
        check(KyroTVMusicIndexer.search("cafe", in: channels, limit: 10).map(\.id) == ["b"], "diacritics are ignored")
        check(KyroTVMusicIndexer.search("r", in: channels, limit: 10).isEmpty, "one letter does not search")
        check(KyroTVMusicIndexer.search("ro", in: channels, limit: 1).count == 1, "the limit holds")
    }

    static func homeRadioOrder() {
        let a = KyroRadioStation(id: "a", name: "A", streamURL: nil)
        let b = KyroRadioStation(id: "b", name: "B", streamURL: nil)
        let c = KyroRadioStation(id: "c", name: "C", streamURL: nil)
        let order = TVHomeRadioOrder.stations(playing: b, favorites: [a, b], recents: [c, a], limit: 14)
        check(order.map(\.id) == ["b", "a", "c"], "playing, then favorites, then recents, each once")
        check(TVHomeRadioOrder.stations(playing: nil, favorites: [a, b, c], recents: [], limit: 2).count == 2, "the row limit holds")
    }

    // MARK: Letterboxd

    static func feed(_ items: String, member: String = "sample_member") throws -> [LetterboxdActivity] {
        let xml = """
        <rss xmlns:letterboxd="https://letterboxd.com" xmlns:tmdb="https://themoviedb.org"
          xmlns:dc="http://purl.org/dc/elements/1.1/"><channel>\(items)</channel></rss>
        """
        return try LetterboxdFeed.parse(Data(xml.utf8), member: member)
    }

    static func item(id: String, day: Int, rating: String = "3.5", tmdb: String = "42", description: String = "") -> String {
        """
        <item><guid>letterboxd-review-\(id)</guid><link>https://letterboxd.com/sample_member/film/example/</link>
        <pubDate>\(day == 1 ? "Wed" : "Thu"), \(day) Apr 2026 23:12:00 +1300</pubDate>
        <letterboxd:filmTitle>Example &amp; Film</letterboxd:filmTitle><letterboxd:filmYear>2025</letterboxd:filmYear>
        <letterboxd:memberRating>\(rating)</letterboxd:memberRating><tmdb:movieId>\(tmdb)</tmdb:movieId>
        <letterboxd:watchedDate>2026-03-30</letterboxd:watchedDate><letterboxd:rewatch>Yes</letterboxd:rewatch>
        <dc:creator>Sample Member</dc:creator><description><![CDATA[\(description)]]></description></item>
        """
    }

    static func letterboxdFeed() throws {
        let markup = """
        <p><img src="https://a.ltrbxd.com/resized/film-poster/example.jpg?v=2&amp;size=small"/></p>
        <p>It&#039;s good.</p><script>alert(1)</script><img src="https://example.test/tracker.png"/>
        """
        let entries = try feed(item(id: "older", day: 1) + item(id: "newer", day: 2, description: markup) + item(id: "older", day: 1))
        check(entries.map(\.id) == ["sample_member:letterboxd-review-newer", "sample_member:letterboxd-review-older"],
              "newest first, duplicates removed")
        let entry = entries[0]
        check(entry.title == "Example & Film" && entry.year == 2025 && entry.tmdbID == 42, "film identity parsed")
        check(entry.rating == 3.5 && entry.rewatched, "rating and rewatch parsed")
        check(entry.poster?.host == "a.ltrbxd.com", "poster only from Letterboxd's image host")
        check(entry.review?.contains("It's good.") == true, "review text decoded")
        check(entry.review?.contains("alert") == false && entry.review?.contains("tracker") == false, "scripts and foreign images dropped")
        check((try? LetterboxdFeed.parse(Data("<!DOCTYPE x [<!ENTITY x 'v'>]>".utf8), member: "m")) == nil, "DTDs are refused")
        let other = try feed(item(id: "other", day: 1, rating: "4.5").replacingOccurrences(of: "/sample_member/", with: "/other_member/"),
                             member: "other_member")
        let summary = LetterboxdFilmSummary.summarize(entries + other)
        check(summary.first?.members == 2 && summary.first?.average == 4, "summary counts members once and averages their latest ratings")
        check(LetterboxdFeed.profileName("https://letterboxd.com/Some_Member/") == "some_member", "profile addresses become usernames")
        check(LetterboxdFeed.profileName("https://evil.test/some_member/") == nil, "other hosts are refused")
    }

    static func letterboxdText() {
        check(TVLetterboxdText.stars(3.5) == "★★★½", "half stars")
        check(TVLetterboxdText.stars(5) == "★★★★★", "five stars")
        check(TVLetterboxdText.stars(0.5) == "½", "half a star")
        check(TVLetterboxdText.address(URL(string: "https://www.letterboxd.com/m/film/x/")!) == "letterboxd.com/m/film/x/", "address written out")
    }
}
#endif
