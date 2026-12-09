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
        radioLoungeShelf()
        try letterboxdFeed()
        letterboxdText()
        await letterboxdFeedback()
        smartStreams()
        foregroundIntent()
        radioProviderRefusal()
        sportsFallback()
        experimental6Radio()
        experimental6Guide()
        experimental7Guide()
        experimental6Streams()
        experimental6WatchLiveChain()
        experimental6Letterboxd()
        experimental8Measurement()
        experimental8Scoring()
        experimental8Radio()
        experimental8SidebarFocus()
        experimental10GuideBack()
        experimental9Dropdowns()
        experimental9Cards()
        experimental9SharedScore()
        experimental11GuideBack()
        experimental11Classification()
        experimental11Search()
        experimental11SiriusXM()
        await experimental11RadioBrowser()
        experimental11Exclusivity()
        experimental11Metadata()
        print("\(passed) checks passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }

    static func experimental7Guide() {
        let eventAlias = TVLiveGuideShortIdentity.streamAlias(guideID: nil, streamID: 42)
        check(eventAlias != nil && eventAlias != "42" &&
              eventAlias != TVLiveGuideShortIdentity.streamAlias(guideID: nil, streamID: 43),
              "an event's stream-specific short guide does not masquerade as a numeric XMLTV ID")
        check(TVLiveGuideShortIdentity.streamAlias(guideID: "news.example", streamID: 42) == nil &&
              TVLiveGuideShortIdentity.streamAlias(guideID: nil, streamID: nil) == nil,
              "no alias for a channel with an explicit XMLTV ID or no provider stream ID")
        let epoch = Date(timeIntervalSince1970: 1_800_000_000)
        func at(_ minute: Double) -> Date { epoch.addingTimeInterval(minute * 60) }
        func interval(_ first: Double, _ last: Double) -> DateInterval {
            DateInterval(start: at(first), end: at(last))
        }
        let window = interval(-180, 360)
        let incomplete = TVLiveGuideSpan.row([interval(-240, 30), interval(60, 65), interval(63, 90),
                                              interval(63, 91), interval(355, 410)], in: window)
        check(incomplete.count == 6, "row tiles both partial gaps and partial listings")
        check(incomplete.first?.visible(in: interval(-15, 45)) == interval(-15, 30),
              "a block starting before the guide gets a fresh label frame at the viewport edge")
        check(incomplete.first?.visible(in: interval(30, 45)) == nil, "touching is not visible")
        check(incomplete.last?.visible(in: interval(300, 410)) == interval(355, 360), "trailing cell clips to the data window")
        check(incomplete.first { $0.contains(at(45)) }?.listing == nil, "missing intervals are not labelled with adjacent metadata")
        check(incomplete.first { $0.contains(at(62)) }?.listing == 1 &&
              incomplete.first { $0.contains(at(63)) }?.listing == 2, "overlap trims at the exact boundary; duplicate start keeps first")
        check(zip(incomplete, incomplete.dropFirst()).allSatisfy { $0.end == $1.start },
              "alignment uses adjacent absolute boundaries with no overlap or unrepresented time")

        let missing = TVLiveGuideSpan.row([], in: window)
        let shifted = TVLiveGuideSpan.row([interval(-120, -10), interval(-10, 20)], in: window)
        var cursor = TVLiveGuideTime.live
        check(shifted.first { $0.contains(cursor.instant(now: at(0))) }?.listing == 1,
              "changing channel while live resolves independently at now")
        check(missing.count == 1 && missing[0].contains(cursor.instant(now: at(0))),
              "an event channel with no listing still has a selectable current slot")
        check(cursor.move(-1, through: shifted, now: at(0)) && cursor.instant(now: at(5)) == at(-11),
              "left deliberately chooses the preceding listing and preserves an absolute instant")
        let refreshed = TVLiveGuideSpan.row([interval(-15, 25)], in: window)
        check(refreshed.first { $0.contains(cursor.instant(now: at(5))) }?.listing == 0 &&
              cursor.instant(now: at(5)) == at(-11), "asynchronous replacement changes the listing, not the cursor")
        check(cursor.move(1, through: shifted, now: at(5)) && cursor == .live,
              "moving into the current listing can return to live")
        check(cursor.move(1, through: missing, now: at(0)) && cursor == .browsing(at(30)),
              "horizontal movement can browse time on a completely unlisted channel")
        check(cursor.move(-1, through: missing, now: at(0)) && cursor == .live, "stepping back across now returns to live")

        let iso = ISO8601DateFormatter()
        let firstFold = iso.date(from: "2026-11-01T01:30:00-05:00")!
        let secondFold = iso.date(from: "2026-11-01T01:30:00-06:00")!
        let fold = DateInterval(start: firstFold, end: secondFold)
        check(fold.duration == 3600 && TVLiveGuideSpan.row([fold], in: fold).first?.visible(in: fold) == fold,
              "the repeated DST wall-clock time is one real hour, not a zero-width block")
        let offsetStart = iso.date(from: "2026-12-08T00:00:00+05:45")!
        let offsetEnd = iso.date(from: "2026-12-07T18:30:00Z")!
        check(offsetEnd.timeIntervalSince(offsetStart) == 900 &&
              TVLiveGuideSpan.row([DateInterval(start: offsetStart, end: offsetEnd)],
                                  in: DateInterval(start: offsetStart, end: offsetEnd)).count == 1,
              "an offset day boundary remains a single 15-minute listing")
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

    static func radioLoungeShelf() {
        typealias Shelf = TVRadioLoungeShelf
        let provider = UUID()
        func iptv(_ id: String, _ collection: KyroMusicCollection) -> KyroRadioStation {
            var station = KyroRadioStation(id: id, name: collection.title, streamURL: nil)
            station.iptv = .init(providerID: provider, providerName: "Fixture", channelID: id,
                                 collection: collection, category: "", guideID: nil)
            return station
        }
        let sirius = iptv("sxm", .siriusXM)
        let music = iptv("mc", .musicChoice)
        let stingray = iptv("stingray", .stingray)
        let publicRadio = KyroRadioStation(id: "public", name: "Public Radio", streamURL: nil)
        let initial = Shelf.stations(favorites: [sirius, publicRadio], recents: [publicRadio, music, stingray],
                                     preserving: [])
        check(initial.map(\.id) == ["sxm", "public", "mc", "stingray"],
              "the lounge merges favorite and recent stations across all radio sources without duplicates")
        let context = Shelf.context(for: music.id, in: initial)
        check(context.neighbor(of: music.id, offset: -1)?.id == publicRadio.id &&
              context.neighbor(of: music.id, offset: 1)?.id == stingray.id,
              "a selection uses the visible cross-provider shelf as its tuning context")
        check(context.neighbor(of: sirius.id, offset: -1) == nil &&
              context.neighbor(of: stingray.id, offset: 1) == nil,
              "shelf tuning does not wrap at the ends")

        var fresh = music
        fresh.favicon = URL(string: "https://example.test/current-logo.png")
        let newcomer = KyroRadioStation(id: "new", name: "New Station", streamURL: nil)
        let refreshed = Shelf.stations(favorites: [publicRadio, sirius], recents: [newcomer, stingray, fresh],
                                       preserving: initial.map(\.id))
        check(refreshed.map(\.id) == ["sxm", "public", "mc", "stingray", "new"],
              "a listening event or favorite reorder does not move existing cards during a session")
        check(refreshed.first(where: { $0.id == music.id })?.favicon == fresh.favicon,
              "retaining card order does not freeze station data")
        check(Shelf.stations(favorites: [], recents: [stingray], preserving: initial.map(\.id)) == [stingray],
              "removed stations are not kept in the carousel and history works without favorites")
        check(Shelf.stations(favorites: [publicRadio], recents: [], preserving: []) == [publicRadio] &&
              Shelf.stations(favorites: [], recents: [], preserving: initial.map(\.id)).isEmpty,
              "the shelf also supports favorites only and a completely empty library")
        let large = (0..<600).map { KyroRadioStation(id: String($0), name: "Station \($0)", streamURL: nil) }
        let deep = Shelf.context(for: "550", in: large)
        check(deep.neighbor(of: "550", offset: -1)?.id == "549" &&
              deep.neighbor(of: "550", offset: 1)?.id == "551",
              "a selection beyond the context capacity still includes its nearby stations")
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

    // MARK: Experimental 6

    static func experimental6Radio() {
        let ts = KyroIPTVAudioLoadPlan(url: URL(string: "https://example.test/live/1/2/3.ts")!)
        let hls = KyroIPTVAudioLoadPlan(url: URL(string: "https://example.test/live/1/2/3.m3u8")!)
        check(!ts.audioOnly && !hls.audioOnly, "IPTV music never takes the AVPlayer audio-only path")
        check(ts.route == .transportStream && hls.route == .hls, "route follows the address")
        check(ts.isLive && ts.suppressDisplayCriteria, "loads as live, without switching the TV's display mode")
        check(ts.pipeline == .liveTV && ts.fallback?.pipeline == .liveTVSoftware, "one Compatibility fallback")
        check(ts.fallback?.fallback == nil, "never a second fallback")
        check(ts.fallback?.route == .transportStream, "the fallback keeps the route")

        var motion = KyroIPTVAudioMotionCheck()
        check(motion.sample(clock: 5, at: 1) == .waiting, "no verdict before the check begins")
        motion.begin(clock: nil, at: 0)
        check(motion.sample(clock: nil, at: 2) == .waiting, "no clock yet is still waiting")
        check(motion.sample(clock: 3, at: 3) == .waiting, "the first clock is adopted, not counted as motion")
        check(motion.sample(clock: 3.5, at: 4) == .waiting, "under the required advance")
        check(motion.sample(clock: 3.8, at: 4.5) == .clockAdvancing, "a clock that advances counts as playing (not proof of audible audio)")
        var frozen = KyroIPTVAudioMotionCheck()
        frozen.begin(clock: 12, at: 100)
        check(frozen.sample(clock: 12, at: 105) == .waiting, "a frozen clock waits until the deadline")
        check(frozen.sample(clock: 12, at: 110) == .stalled, "a frozen clock at the deadline is a failure, not Playing")

        check(TVRadioFocusPlan.pageEntry(hasSession: true) == TVRadioFocusPlan.heroEntry, "with a session, entry is Now Playing")
        check(TVRadioFocusPlan.pageEntry(hasSession: false) == TVRadioFocusPlan.controlsEntry, "without one, entry is the controls")
        check(TVRadioFocusPlan.defaultStaysInside(section: "control", target: TVRadioFocusPlan.controlsEntry),
              "the controls row's default is inside the controls row")
        check(TVRadioFocusPlan.defaultStaysInside(section: "hero", target: TVRadioFocusPlan.heroEntry),
              "the hero's default is inside the hero")
        check(!TVRadioFocusPlan.defaultStaysInside(section: "control", target: TVRadioFocusPlan.heroEntry),
              "the Experimental 5 trap (controls defaulting to the hero) is detectable")
    }

    static func experimental6Guide() {
        typealias Order = TVLiveCategoryDefaultOrder
        let provider = ["SE | Sport", "UK | News", "Replay | USA Network", "USA | Sports", "EN | 4K UHD",
                        "US: Locals", "FR | Cinéma", "🇺🇸 Kids", "🇬🇧 Drama", "US Open Tennis", "Music"]
        let arranged = Order.arranged(provider, pinned: ["Music"])
        check(arranged.first == "Music", "pinned categories lead")
        check(Array(arranged.dropFirst().prefix(3)) == ["USA | Sports", "US: Locals", "🇺🇸 Kids"],
              "USA next, in provider order")
        check(Array(arranged.dropFirst(4).prefix(3)) == ["UK | News", "EN | 4K UHD", "🇬🇧 Drama"],
              "English next, in provider order")
        check(arranged.suffix(4) == ["SE | Sport", "Replay | USA Network", "FR | Cinéma", "US Open Tennis"],
              "everything else keeps provider order; a word elsewhere in the name never counts")
        check(Set(arranged) == Set(provider) && arranged.count == provider.count, "no category is hidden or duplicated")
        check(LiveTVCategoryRegion.classify("Replay | USA Network") == .other, "a later USA is not a region code")
        check(LiveTVCategoryRegion.classify("US Open Tennis") == .other, "US Open is not a code")
        check(LiveTVCategoryRegion.classify("[US] Sports") == .usa, "bracketed codes count")
        check(Order.providerOrder(of: ["b", "a", "b", "c"]) == ["b", "a", "c"], "first appearance order, once each")

        check(TVLiveChannelHistory.previous(current: "a", recent: ["a", "b", "c"]) == "b", "previous skips the playing channel")
        check(TVLiveChannelHistory.previous(current: "b", recent: ["b", "a"]) == "a", "pressing again toggles back")
        check(TVLiveChannelHistory.previous(current: "a", recent: ["a"]) == nil, "no previous without a second channel")
        check(TVLiveChannelHistory.label(previousName: "ESPN") == "Last · ESPN", "focus label names the channel")

        var mute = TVLiveMuteState()
        check(mute.toggle(currentVolume: 0.6) == 0 && mute.isMuted, "mute silences without stopping")
        check(mute.volumeForNewSession == 0, "a reload stays muted")
        check(mute.toggle(currentVolume: 0) == 0.6 && !mute.isMuted, "unmute restores the earlier level")

        var state = TVLiveGuideHomeState()
        state.focusedSidebar(.category("USA | Sports"))
        check(state.filter == .category("USA | Sports") && !state.isInGuide, "browsing the sidebar changes the list only")
        state.choose(.category("USA | Sports"))
        state.focusedRow("ch2")
        check(state.restoredRow(in: ["ch1", "ch2"]) == "ch2", "the guide restores its row")
        check(state.restoredRow(in: ["ch1"]) == "ch1", "a removed row falls back to the first")
        check(state.back() && state.sidebarFocus == .category("USA | Sports"), "Back returns to the sidebar entry")
        check(!state.back(), "Back from the sidebar leaves the page")
        state.focusedSidebar(.all)
        check(state.restoredRow(in: ["x", "y"]) == "x", "row memory is per list")
        check(TVLiveGuideHomeState.resumeChannel(recent: ["gone", "b", "c"], available: ["b", "c"]) == "b",
              "resume the last channel that played and still exists")
        check(TVLiveGuideHomeState.resumeChannel(recent: [], available: ["b"]) == nil, "no history starts nothing")

        // Program cells: the focused program and its row come back after Back or full screen.
        var cells = TVLiveGuideHomeState()
        cells.choose(.all)
        cells.focusedProgram("p-past", on: "ch3")
        check(cells.isInGuide && cells.restoredProgramID == "p-past" && cells.restoredRow(in: ["ch1", "ch3"]) == "ch3",
              "a focused program cell is remembered with its channel")
        check(cells.back() && cells.sidebarFocus == .all, "Back from a program cell returns to the category")
        check(cells.restoredProgramID == "p-past", "the program survives Back for re-entry")
        cells.focusedSidebar(.favorites)
        check(cells.restoredProgramID == nil, "program memory is per list")
        cells.focusedSidebar(.all)
        check(cells.restoredProgramID == "p-past", "returning to the list restores its program")
        cells.focusedRow("ch1")
        check(cells.restoredProgramID == nil && cells.restoredRow(in: ["ch1", "ch3"]) == "ch1",
              "a row-level target (no listings) clears the stale program")

        check(TVAlternateFeedLimit.storageKey == TVSmartStreamSelection.expandedAlternatesKey,
              "Settings keeps the Player Settings key, so the stored value is preserved")
        check(TVAlternateFeedLimit.limit(expanded: false) == 5 && TVAlternateFeedLimit.limit(expanded: true) == 10,
              "five by default, ten when expanded")
        let defaults = UserDefaults(suiteName: "kyro.host.\(UUID().uuidString)")!
        defaults.set(true, forKey: TVSmartStreamSelection.expandedAlternatesKey)
        check(TVAlternateFeedLimit.limit(in: defaults) == 10, "an existing expanded choice carries over")

        var facts = TVLiveStreamFacts()
        check(facts.chips.isEmpty && facts.rows.isEmpty, "nothing measured, nothing shown")
        facts.height = 1080; facts.width = 1920; facts.audioCodec = "eac3"; facts.audioChannels = 6; facts.engine = "Apple TV"
        check(facts.chips == ["Apple TV", "1080p", "Dolby Digital Plus", "5.1"], "chips show only measured facts")
    }

    static func experimental6Streams() {
        typealias Selection = TVSmartStreamSelection
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let feed = Selection.Feed(id: "p:a", url: URL(string: "https://example.test/a")!, streamID: 1,
                                  name: "ESPN 4K", favorite: false)
        let cold = Selection.summary(for: feed, samples: [], now: now)
        // Experimental 8: an advertised resolution with no play is an explicit estimate, never a number.
        check(cold.state == .estimated && Selection.scoreText(cold) == "Estimated", "cold start is honest")
        check(Selection.qualityText(cold.quality) == "Advertised 4K", "an advertised quality is labeled advertised")
        let one = Selection.summary(for: feed, samples: [.init(date: now, started: true, secondsToStart: 2, stable: true, height: 1080)], now: now)
        check(Selection.scoreText(one).hasPrefix("Preliminary "), "one real play gives a labelled preliminary score")
        check(Selection.qualityText(one.quality) == "Measured 1080p", "a measured height wins over the name")
        let good = Selection.Sample(date: now, started: true, secondsToStart: 2, stable: true, height: 1080)
        let scored = Selection.summary(for: feed, samples: [good, good, good], now: now)
        if case .scored(let score, _) = scored.state {
            check(score > 50 && score <= 100, "repeated clean plays score well")
        } else {
            check(false, "enough plays produce a score")
        }
        let failed = Selection.summary(for: feed, samples: [.init(date: now, started: false), .init(date: now, started: false)], now: now)
        if case .scored(let low, _) = failed.state, case .scored(let high, _) = scored.state {
            check(low < high, "failures score lower")
        } else {
            check(false, "failures are scored once measured")
        }
        check(Selection.listingIsShared(byStationsNamed: ["FOX 5 New York", "FOX 11 Los Angeles"]),
              "a listing shared by different affiliates is not proof of the event")
        check(!Selection.listingIsShared(byStationsNamed: ["ESPN HD", "ESPN FHD", "US: ESPN"]),
              "variants of one station are the same station")
    }

    static func experimental6Letterboxd() {
        check(TVLetterboxdNotice.saved("Saved").kind == .saved, "saving is its own state")
        check(TVLetterboxdNotice.feed(nil, isRefreshing: false).kind == .pending, "saved but not yet loaded says so")
        check(TVLetterboxdNotice.feed(.loaded, isRefreshing: false).kind == .loaded, "loaded is distinct from saved")
        check(TVLetterboxdNotice.feed(.unavailable, isRefreshing: false).message.contains("not found"),
              "an unknown username is named as such")
        check(TVLetterboxdNotice.feed(.temporaryError, isRefreshing: false).symbol == "wifi.exclamationmark",
              "a network failure is not reported as a bad username")
        check(TVLetterboxdNotice.feed(.loaded, isRefreshing: true).kind == .pending, "a refresh in flight shows as checking")
    }

    /// The production Watch Live composition, end to end on the host: the same eligibility and
    /// queue functions `LiveTVService.playSportsEvent` calls, then the real Sports coordinator.
    @MainActor
    static func experimental6WatchLiveChain() {
        typealias Selection = TVSmartStreamSelection
        struct Candidate { let id: String; let name: String; let isGuide: Bool; let listing: [String]? }
        let provider = UUID()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let strict = [
            Candidate(id: "fox-ny", name: "FOX 5 New York", isGuide: true, listing: ["FOX 5 New York", "FOX 11 Los Angeles"]),
            Candidate(id: "espn-hd", name: "ESPN HD", isGuide: true, listing: ["ESPN HD", "ESPN FHD", "US: ESPN"]),
            Candidate(id: "espn-fhd", name: "ESPN FHD", isGuide: true, listing: ["ESPN HD", "ESPN FHD", "US: ESPN"]),
            Candidate(id: "event", name: "NFL 01: Bills vs Jets 8:20 PM", isGuide: false, listing: nil),
            Candidate(id: "unmapped", name: "CBS 2", isGuide: true, listing: nil),
        ]
        let picked = Selection.eligibleMatches(strict, isGuide: \.isGuide, channelName: \.name, stationsOnListing: \.listing)
        check(picked.eligible.map(\.id) == ["espn-hd", "espn-fhd", "event"],
              "national variants and dedicated event feeds stay; shared affiliates and unmapped listings go")
        check(picked.sharedRejected == 1, "the shared affiliate listing is counted for the journal")

        func feed(_ candidate: Candidate) -> Selection.Feed {
            .init(id: "\(provider.uuidString):\(candidate.id)", url: URL(string: "https://example.test/\(candidate.id)")!,
                  streamID: nil, name: candidate.name, favorite: false)
        }
        let fail = Selection.Sample(date: now, started: false)
        let good = Selection.Sample(date: now, started: true, secondsToStart: 2, stable: true, height: 1080)
        let history = ["\(provider.uuidString):espn-hd": [fail, fail], "\(provider.uuidString):event": [good, good]]
        let queue = Selection.watchLiveQueue(picked.eligible, feed: feed, provider: provider, history: history,
                                             now: now, limit: KyroSportsStreamMatcher.maximumAutoPlayCandidates)
        check(queue.map(\.id) == ["event", "espn-fhd", "espn-hd"], "measured reliability orders the queue")
        let cold = Selection.watchLiveQueue(picked.eligible, feed: feed, provider: provider, history: [:],
                                            now: now, limit: 3)
        // No history: nothing is scored. Only the advertised resolution breaks ties (FHD before HD),
        // and an unlabeled feed stays in the queue.
        check(cold.map(\.id) == ["espn-fhd", "espn-hd", "event"], "cold start: advertised quality as tie-break only; got \(cold.map(\.id))")

        let scheduler = HostSportsScheduler()
        let driver = HostSportsDriver()
        let coordinator = KyroSportsPlaybackCoordinator(scheduler: scheduler)
        coordinator.driver = driver
        let game = KyroSportsGame(id: "chain")
        let matches = queue.map { KyroSportsStreamMatch(channel: .init(id: $0.id, name: $0.name)) }
        let result = KyroSportsStreamMatchResult(matches: matches, autoPlayCandidates: matches)
        coordinator.start(result, for: game, token: coordinator.beginSearching(game), allowsAutomaticPlayback: true)
        check(driver.starts == ["event"], "the coordinator starts the highest-ranked eligible feed, alone")
        scheduler.now += KyroSportsPlaybackCoordinator.attemptTimeoutSeconds
        scheduler.pending[0]()
        check(driver.starts == ["event", "espn-fhd"], "then the next one, sequentially")
        coordinator.cancel()

        let summary = Selection.summary(for: feed(strict[1]), samples: [good, good, fail], now: now)
        check(Selection.statsText(summary) == "3 plays · starts in 2 s · 1 failed", "cards show measured statistics")
        check(Selection.statsText(Selection.summary(for: feed(strict[1]), samples: [], now: now)) == nil,
              "no statistics before a play")
    }

    // MARK: Experimental 8

    @MainActor static func experimental8Measurement() {
        typealias Observation = TVSmartStreamObservation
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        let hd = Observation.Measurement(height: 720, frameRate: 59.94)

        // The playing feed is measured while it plays (IMG_9167: 720p, 59.94 fps, yet "Not measured").
        var play = Observation(channelID: "p:nhl", requestedAt: 100)
        let first = play.firstPicture(at: 102.5, measurement: nil, day: day)
        check(first?.replacing == nil && first?.sample.started == true && first?.sample.secondsToStart == 2.5
              && first?.sample.height == nil && first?.sample.stable == nil,
              "first picture stores a provisional start with its startup time; unknown height stays unknown")
        check(play.firstPicture(at: 103, measurement: hd, day: day) == nil, "a second picture event adds nothing")
        check(play.refine(.init(height: 0, frameRate: 30), day: day) == nil, "zero dimensions are not a measurement")
        let refined = play.refine(hd, day: day)
        check(refined?.replacing == first?.sample && refined?.sample.height == 720 && refined?.sample.frameRate == 59.94,
              "a later engine measurement refines the same sample")
        check(play.refine(hd, day: day) == nil, "an unchanged measurement writes nothing")
        check(play.checkpoint(at: 120, day: day) == nil, "no stability verdict before 30 seconds")
        play.bufferAt = 131
        check(play.checkpoint(at: 133, day: day) == nil, "no verdict during a stall")
        play.bufferAt = nil
        let verdict = play.checkpoint(at: 133, day: day)
        check(verdict?.sample.stable == true && verdict?.replacing == refined?.sample, "a clean 30 s earns a stable verdict")
        let background = play.finish(at: 200, failure: false, includeStability: false, measurement: nil, day: day)
        check(background?.sample.stable == true && background?.sample.height == 720 && background?.replacing == verdict?.sample,
              "leaving for the background keeps the earned verdict and measurement")

        var zap = Observation(channelID: "p:a", requestedAt: 0)
        check(zap.finish(at: 4, failure: false, includeStability: true, measurement: nil, day: day) == nil,
              "zapping before the first picture is not a failure")
        var refused = Observation(channelID: "p:a", requestedAt: 0)
        let failed = refused.finish(at: 15, failure: true, includeStability: true, measurement: nil, day: day)
        check(failed?.sample.started == false && failed?.sample.stable == nil && failed?.sample.height == nil,
              "a failed start is recorded as a failure with no invented metrics")
        var stalled = Observation(channelID: "p:a", requestedAt: 0)
        _ = stalled.firstPicture(at: 3, measurement: hd, day: day)
        stalled.bufferAt = 10
        check(stalled.finish(at: 14, failure: false, includeStability: true, measurement: nil, day: day)?.sample.stable == false,
              "a long stall makes the play unstable")

        // Persistence: one play is one observation, and it survives a relaunch.
        let suite = "kyro.hostchecks.smartStream.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let feed = TVSmartStreamSelection.Feed(id: "p:nhl", url: URL(string: "https://example.test/nhl")!,
                                               streamID: 1, name: "NHL Network HD", favorite: false)
        let other = TVSmartStreamSelection.Feed(id: "q:nhl", url: URL(string: "https://example.test/q")!,
                                                streamID: 1, name: "NHL Network HD", favorite: false)
        let history = TVSmartStreamHistory(defaults: defaults)
        var writes = Observation(channelID: feed.id, requestedAt: 0)
        for write in [writes.firstPicture(at: 2, measurement: nil, day: day), writes.refine(hd, day: day),
                      writes.finish(at: 40, failure: false, includeStability: true, measurement: nil, day: day)]
            .compactMap({ $0 }) {
            history.record(write.sample, for: feed.id, replacing: write.replacing)
        }
        let relaunched = TVSmartStreamHistory(defaults: defaults).observations(for: [feed, other])
        check(relaunched[feed.id]?.count == 1 && relaunched[feed.id]?.first?.height == 720
              && relaunched[feed.id]?.first?.stable == true, "one play persists as one complete observation across launches")
        check(relaunched[other.id] == nil, "another provider's channel never shares the observation")
        let stranger = TVSmartStreamSelection.Sample(date: day, started: false)
        history.record(.init(date: day, started: true, secondsToStart: 1), for: feed.id, replacing: stranger)
        check(TVSmartStreamHistory(defaults: defaults).observations(for: [feed])[feed.id]?.count == 2,
              "a write never replaces a sample it did not write")
        let old = TVSmartStreamSelection.Sample(date: day, started: true, secondsToStart: 1, stable: true, height: 1080)
        let legacy = try? JSONDecoder().decode(TVSmartStreamSelection.Sample.self,
                                               from: JSONEncoder().encode(old).replacingFrameRate())
        check(legacy?.frameRate == nil && legacy?.height == 1080, "Experimental 7 samples still decode")
    }

    static func experimental8Scoring() {
        typealias Selection = TVSmartStreamSelection
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let provider = UUID()
        func feed(_ name: String, _ id: String, favorite: Bool = false) -> Selection.Feed {
            .init(id: "\(provider.uuidString):\(id)", url: URL(string: "https://example.test/\(id)")!,
                  streamID: nil, name: name, favorite: favorite)
        }
        let plain = feed("NHL Network HD", "nhl")
        let cold = Selection.summary(for: plain, samples: [], now: now)
        check(cold.state == .notMeasured && cold.factors.isEmpty && Selection.statsText(cold) == nil
              && Selection.qualityText(cold.quality) == nil, "no evidence: nothing scored, nothing invented")
        let estimate = Selection.summary(for: feed("ESPN FHD", "espn"), samples: [], now: now)
        check(estimate.state == .estimated && Selection.qualityText(estimate.quality) == "Advertised 1080p"
              && Selection.basisText(estimate) == nil, "an advertised resolution is an estimate with no number")

        let firstPlay = Selection.Sample(date: now, started: true, secondsToStart: 2, height: 720, frameRate: 59.94)
        let preliminary = Selection.summary(for: plain, samples: [firstPlay], now: now)
        guard case .scored(let first, .preliminary) = preliminary.state else {
            return check(false, "the first legitimate playback gives a preliminary score")
        }
        check(preliminary.factors == [.reliability, .quality, .startup], "stability is unknown, not assumed")
        check(Selection.basisText(preliminary) == "3 of 4 factors measured", "the card says what the score rests on")
        check(Selection.qualityText(preliminary.quality, frameRate: preliminary.frameRate) == "Measured 720p · 59.94 fps",
              "measured resolution and frame rate are shown as measured")
        check(Selection.cardLine(preliminary).hasPrefix("Preliminary \(first) · Measured 720p"), "Sports rows read the same line")
        let noStartup = Selection.summary(for: plain, samples: [.init(date: now, started: true)], now: now)
        check(noStartup.factors == [.reliability], "missing metrics are left out, not zero")

        let failure = Selection.summary(for: plain, samples: [.init(date: now, started: false)], now: now)
        if case .scored(let low, .preliminary) = failure.state {
            check(low < first && failure.failures == 1, "a failure is a measured, lower, preliminary score")
        } else { check(false, "a failure to start is evidence") }

        let clean = Selection.Sample(date: now, started: true, secondsToStart: 2, stable: true, height: 1080)
        let verified = Selection.summary(for: plain, samples: Array(repeating: clean, count: 4), now: now)
        if case .scored(let score, .verified) = verified.state {
            check(score > 60 && verified.factors.count == 4 && Selection.basisText(verified) == nil,
                  "four fresh, measured, stable plays are verified")
        } else { check(false, "enough evidence verifies") }
        let unverifiedStability = Selection.summary(
            for: plain, samples: Array(repeating: Selection.Sample(date: now, started: true, secondsToStart: 2, height: 1080), count: 5), now: now)
        if case .scored(_, .preliminary) = unverifiedStability.state {} else {
            check(false, "plays without stability verdicts stay preliminary")
        }
        let stale = now.addingTimeInterval(-20 * 86_400)
        let staleSummary = Selection.summary(
            for: plain, samples: Array(repeating: Selection.Sample(date: stale, started: true, secondsToStart: 2, stable: true, height: 1080),
                                       count: 6), now: now)
        if case .scored(_, .preliminary) = staleSummary.state {
            check(staleSummary.lastPlayedDaysAgo == 20, "stale evidence is not verified")
        } else { check(false, "stale evidence is not verified") }
        let expired = Selection.summary(for: plain, samples: [.init(date: now.addingTimeInterval(-40 * 86_400), started: false)], now: now)
        check(expired.state == .notMeasured, "observations older than 30 days no longer count")
        check(Selection.qualityValue(720, frameRate: 59.94) > Selection.qualityValue(720, frameRate: nil)
              && Selection.qualityValue(720, frameRate: 59.94) < Selection.qualityValue(1080, frameRate: nil),
              "60 fps helps a little, never past the next resolution; unknown adds nothing")

        // Sports' Watch Live queue and Alternate Feeds read one engine and one history.
        let a = feed("NHL Network HD", "a"), b = feed("US: NHL Network", "b"), c = feed("US: MSGSN", "c")
        let history = [a.id: [Selection.Sample(date: now, started: false)], b.id: [clean, clean], c.id: [firstPlay]]
        let alternates = Selection.rank([a, b, c], provider: provider, history: history, now: now).map(\.id)
        let sports = Selection.watchLiveQueue([a, b, c], feed: { $0 }, provider: provider, history: history, now: now, limit: 3).map(\.id)
        check(alternates == sports && alternates.first == b.id && alternates.last == a.id,
              "Sports and Alternate Feeds rank identically from shared measurements; got \(alternates)")
        let duplicate = Selection.Feed(id: "\(provider.uuidString):dup", url: b.url, streamID: nil, name: "copy", favorite: true)
        check(Selection.rank([b, duplicate], provider: provider, history: [:], now: now).count == 1,
              "one address is offered once: no duplicate connections")
    }

    static func experimental8Radio() {
        typealias Choice = KyroRadioSelection
        check(Choice.decide(selected: "sxm", sessionStationID: "mc", hasSession: true, pendingStationID: nil) == .tuneAndOpen,
              "another station tunes and opens the Lounge in one action")
        check(Choice.decide(selected: "sxm", sessionStationID: nil, hasSession: false, pendingStationID: nil) == .tuneAndOpen,
              "the first station tunes and opens")
        check(Choice.decide(selected: "sxm", sessionStationID: "sxm", hasSession: true, pendingStationID: nil) == .openPlayer
              && !Choice.openPlayer.startsTune, "the current station opens without restarting")
        check(Choice.decide(selected: "sxm", sessionStationID: "mc", hasSession: true, pendingStationID: "sxm") == .openPending
              && !Choice.openPending.startsTune, "choosing it again while it tunes starts no second look-up or connection")
        check(Choice.decide(selected: "mc", sessionStationID: "mc", hasSession: true, pendingStationID: "sxm") == .tuneAndOpen,
              "a newer choice supersedes a look-up in progress")
        check(KyroRadioTuningText.resolving == "Tuning…" && KyroRadioTVText.status(.connecting) != "Playing",
              "tuning is never described as playing")
    }

    static func experimental8SidebarFocus() {
        typealias Sidebar = TVLiveGuideSidebarFocus
        let entries = Sidebar.entries(categories: ["USA | NFL", "USA | NHL", "UK | Sports"])
        let nhl = TVLiveGuideFilter.category("USA | NHL")
        check(entries.first == .favorites && entries[1] == .all && entries.count == 5, "sidebar order")
        check(Sidebar.route(.down, gridHasFocus: true, isInGuide: true, current: nhl, entries: entries) == .guide,
              "inside the guide, Down moves channels as before")
        check(Sidebar.route(.down, gridHasFocus: false, isInGuide: false, current: nhl, entries: entries) == .guide,
              "nothing is redirected when the sidebar really has focus")
        check(Sidebar.route(.down, gridHasFocus: true, isInGuide: false, current: nhl, entries: entries)
              == .focusSidebar(.category("UK | Sports")), "after Back, Down moves to the next category, not a channel")
        check(Sidebar.route(.up, gridHasFocus: true, isInGuide: false, current: nhl, entries: entries)
              == .focusSidebar(.category("USA | NFL")), "after Back, Up moves to the previous category")
        check(Sidebar.route(.left, gridHasFocus: true, isInGuide: false, current: nhl, entries: entries) == .focusSidebar(nhl),
              "Left lands on the category the guide came from")
        check(Sidebar.route(.right, gridHasFocus: true, isInGuide: false, current: nhl, entries: entries) == .enterGuide
              && Sidebar.route(.select, gridHasFocus: true, isInGuide: false, current: nhl, entries: entries) == .enterGuide,
              "Right or Select re-enters the guide")
        check(Sidebar.neighbor(of: .favorites, offset: -1, in: entries) == .favorites
              && Sidebar.neighbor(of: .category("UK | Sports"), offset: 1, in: entries) == .category("UK | Sports"),
              "held at either end")
        check(Sidebar.neighbor(of: .category("Hidden"), offset: 1, in: entries) == .favorites, "a list no longer shown goes to the first")

        var state = TVLiveGuideHomeState()
        state.choose(nhl)
        state.focusedRow("p:7")
        check(state.back() && !state.isInGuide && state.sidebarFocus == nhl && state.rowFocus[nhl] == "p:7",
              "Back returns to the chosen category and keeps the guide row for re-entry")
        check(!state.back(), "a second Back leaves Live TV")
    }

    // MARK: Experimental 9

    // MARK: Experimental 10

    /// The Live TV Back contract after IMG_9207: one owner, one write, no timers.
    static func experimental10GuideBack() {
        typealias Sidebar = TVLiveGuideSidebarFocus
        let nfl = TVLiveGuideFilter.category("USA | NFL")
        let nhl = TVLiveGuideFilter.category("USA | NHL")
        let uk = TVLiveGuideFilter.category("UK | Sports")
        let entries = Sidebar.entries(categories: ["USA | NFL", "USA | NHL", "UK | Sports"])

        // Entering: Select on a category enters the guide; the grid draws white only with real focus.
        var state = TVLiveGuideHomeState()
        state.focusedSidebar(nhl)
        state.choose(nhl)
        state.focusedProgram("prog:1", on: "p:7")
        check(Sidebar.gridDrawsSelection(gridHasFocus: true, isInGuide: state.isInGuide),
              "the entered guide draws its white selection with real focus")
        check(!Sidebar.gridDrawsSelection(gridHasFocus: false, isInGuide: state.isInGuide),
              "a binding alone never draws the grid's white selection")
        check(Sidebar.guideOwnsDirections(gridHasFocus: true), "the top menu is inert while the grid has real focus")

        // Back: state only. The entry is owed focus; nothing is written until its row is enabled.
        check(state.backToSidebar() && !state.isInGuide && state.sidebarFocus == nhl && state.sidebarHandoff == nhl,
              "Back returns to the category the guide came from and owes it real focus")
        check(Sidebar.guideOwnsDirections(gridHasFocus: true),
              "Back alone does not release the top menu: Up from a grid that still has focus cannot leave the page")
        check(!Sidebar.gridDrawsSelection(gridHasFocus: true, isInGuide: state.isInGuide),
              "after Back the grid draws no selection even while it still holds focus")
        check(!state.sidebarEntryReady(nhl, isEnabled: false), "a disabled row never receives the write")
        check(!state.sidebarEntryReady(nfl, isEnabled: true) && state.sidebarHandoff == nhl,
              "another row becoming enabled does not take the handoff")
        check(state.sidebarEntryReady(nhl, isEnabled: true) && state.sidebarHandoff == nil,
              "the remembered row, once enabled, gets exactly one write")
        check(!state.sidebarEntryReady(nhl, isEnabled: true), "the write is never repeated")
        check(!Sidebar.guideOwnsDirections(gridHasFocus: false),
              "once real focus has left the grid the top menu is reachable from the sidebar's top")

        // Real focus in the sidebar: native Up and Down change the list only; playback is untouched.
        state.focusedSidebar(nfl)
        check(state.filter == nfl && !state.isInGuide, "Up from the category moves to the previous category")
        state.focusedSidebar(uk)
        check(state.filter == uk && !state.isInGuide, "Down moves to the next category")
        state.focusedSidebar(nhl)
        state.choose(nhl)
        check(state.isInGuide && state.restoredRow(in: ["p:1", "p:7"]) == "p:7" && state.restoredProgramID == "prog:1",
              "Right or Select re-enters the guide on the same channel and programme")

        // A stale handoff never fires later.
        var reentered = TVLiveGuideHomeState()
        reentered.choose(nhl)
        _ = reentered.backToSidebar()
        reentered.choose(nhl)
        check(reentered.sidebarHandoff == nil && !reentered.sidebarEntryReady(nhl, isEnabled: true),
              "re-entering the guide before the write cancels the handoff")
        var routed = TVLiveGuideHomeState()
        routed.choose(nhl)
        _ = routed.backToSidebar()
        routed.focusedSidebar(uk)
        check(routed.sidebarHandoff == nil && !routed.sidebarEntryReady(nhl, isEnabled: true),
              "focus reaching any entry by another route cancels the handoff")
        var plain = TVLiveGuideHomeState()
        plain.choose(nhl)
        check(plain.back() && plain.sidebarHandoff == nil, "the shared back() owes nothing (other editions)")
        var outside = TVLiveGuideHomeState()
        check(!outside.backToSidebar() && outside.sidebarHandoff == nil, "Back outside the guide owes nothing and leaves Live TV")

        // Rapid and repeated sequences: ten round trips through top, middle and bottom entries.
        var trips = TVLiveGuideHomeState()
        var landed = 0
        for (index, entry) in ([.favorites, nhl, uk, .all, nfl, uk, .favorites, nhl, uk, .all] as [TVLiveGuideFilter]).enumerated() {
            trips.focusedSidebar(entry)
            trips.choose(entry)
            trips.focusedRow("p:\(index)")
            guard trips.backToSidebar() else { break }
            // Rows report in any order; only the remembered one takes the write.
            for other in entries where other != entry { _ = trips.sidebarEntryReady(other, isEnabled: true) }
            if trips.sidebarEntryReady(entry, isEnabled: true) { landed += 1 }
        }
        check(landed == 10 && trips.sidebarHandoff == nil, "every round trip makes exactly one write to its own entry")

        // Fallback when the write did not land: each press makes one write, never a timer.
        check(Sidebar.route(.up, gridHasFocus: true, isInGuide: false, current: nhl, entries: entries) == .focusSidebar(nfl)
              && Sidebar.route(.down, gridHasFocus: true, isInGuide: false, current: nhl, entries: entries) == .focusSidebar(uk),
              "a press that still reaches the grid moves real focus to the neighbouring category")
        check(Sidebar.route(.up, gridHasFocus: false, isInGuide: false, current: nhl, entries: entries) == .guide,
              "with real focus in the sidebar nothing is routed: the engine moves focus")
        check(TVLiveGuideFilter.category("USA | NHL").journalName == "category:USA_|_NHL"
              && TVLiveGuideFilter.favorites.journalName == "favorites", "journal names are single tokens")
    }

    static func experimental9Dropdowns() {
        typealias Policy = TVTopMenuPanelFocusPolicy
        let movies = "movies", series = "series"

        // Movies preview open, then bar focus moves to Series: the bar reports Series, then the stale
        // Movies preview closes. Experimental 8 cleared the report here.
        var focusedBarPanel: String? = series
        var openPanel: String? = movies
        check(Policy.closesStalePreview(openPanel: openPanel, panelEntered: false, focusedElementPanel: series),
              "moving to Series closes the Movies preview")
        check(!Policy.isEligible(series, focusedBarPanel: nil, openPanel: series, panelEntered: false),
              "root cause: with the report erased, the open Series dropdown is not a focus target")
        openPanel = nil
        focusedBarPanel = Policy.focusedBarPanelAfterClose(focusedBarPanel, closesForAction: false)
        openPanel = series // the Series dwell
        check(focusedBarPanel == series && Policy.isEligible(series, focusedBarPanel: focusedBarPanel,
                                                             openPanel: openPanel, panelEntered: false),
              "after switching tabs, the open Series dropdown is the native Down destination")
        check(!Policy.participatesInFocus(movies, focusedBarPanel: focusedBarPanel, openPanel: openPanel, panelEntered: false),
              "the closed Movies dropdown is out of the focus graph")

        // Repeated entry, Back and re-entry, alternating tabs: no stale state.
        var entered = false
        for round in 0..<12 {
            let tab = round.isMultiple(of: 2) ? movies : series
            focusedBarPanel = tab          // bar focus on the tab
            openPanel = tab                // dwell preview
            check(Policy.isEligible(tab, focusedBarPanel: focusedBarPanel, openPanel: openPanel, panelEntered: entered),
                  "round \(round): Down enters \(tab) on the first press")
            check(Policy.panelReportedFocus(hasFocus: true, panelEntered: entered) == .enter, "round \(round): arrival enters")
            entered = true
            let other = tab == movies ? series : movies
            check(!Policy.participatesInFocus(other, focusedBarPanel: focusedBarPanel, openPanel: openPanel, panelEntered: entered),
                  "round \(round): only the entered dropdown takes focus")
            check(Policy.panelReportedFocus(hasFocus: true, panelEntered: entered) == .none,
                  "round \(round): a repeated report while entered changes nothing")
            // Back (or Up past the first row): close with no follow-up action, focus returns to the tab.
            openPanel = nil
            entered = false
            focusedBarPanel = Policy.focusedBarPanelAfterClose(focusedBarPanel, closesForAction: false)
            check(Policy.isEligible(tab, focusedBarPanel: focusedBarPanel, openPanel: openPanel, panelEntered: entered),
                  "round \(round): after Back, Down re-enters \(tab) without a dwell")
        }
        check(Policy.focusedBarPanelAfterClose(movies, closesForAction: true) == nil,
              "a selection that leaves the bar clears eligibility, so no dropdown sits over the page")
        check(Policy.focusedBarPanelAfterClose(String?.none, closesForAction: false) == nil,
              "nothing becomes eligible without bar focus")
    }

    static func experimental9Cards() {
        typealias Selection = TVSmartStreamSelection
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let provider = UUID()
        func feed(_ name: String) -> Selection.Feed {
            .init(id: "\(provider.uuidString):\(name)", url: URL(string: "https://example.test/\(name.count)")!,
                  streamID: nil, name: name, favorite: false)
        }
        // ABC East from the physical test: Preliminary, 720p, 59.94 fps, one play, 2 s, 3 of 4.
        let abc = Selection.summary(for: feed("ABC East"),
                                    samples: [.init(date: now, started: true, secondsToStart: 2, height: 720, frameRate: 59.94)],
                                    now: now)
        let card = Selection.cardContent(abc)
        check(card.score.hasPrefix("Preliminary ") && Int(card.score.dropFirst("Preliminary ".count)) != nil,
              "the card shows the number with its confidence word; got \(card.score)")
        check(card.quality == "Measured 720p · 59.94 fps", "resolution and frame rate have their own line")
        check(card.evidence == "1 play · starts in 2 s · 3/4 factors", "compact evidence; got \(card.evidence ?? "nil")")
        check(!card.score.contains("…") && !(card.quality ?? "").contains("Preliminary"),
              "score and measurement never share a truncating line")

        // Maximum length: a long channel name, 4K at 59.94 fps, twelve plays with failures.
        let name = "USA | ESPN 4K UHD HEVC Alternate Broadcast Feed (Backup 2)"
        var samples: [Selection.Sample] = []
        for index in 0..<12 {
            samples.append(.init(date: now, started: index % 3 != 0, secondsToStart: index % 3 != 0 ? 11.6 : nil,
                                 height: index % 3 != 0 ? 2160 : nil, frameRate: index % 3 != 0 ? 59.94 : nil))
        }
        let long = Selection.cardContent(Selection.summary(for: feed(name), samples: samples, now: now))
        check(long.score.hasPrefix("Preliminary ") && long.score.count <= "Preliminary 100".count,
              "the score label is bounded whatever the name or history; got \(long.score)")
        check(long.quality == "Measured 4K · 59.94 fps", "4K and its frame rate are stated in full")
        check(long.evidence == "12 plays · starts in 12 s · 4 failed · 3/4 factors",
              "the longest evidence line stays compact; got \(long.evidence ?? "nil")")

        // Missing measurements and every confidence state.
        let cold = Selection.cardContent(Selection.summary(for: feed("Local 4"), samples: [], now: now))
        check(cold == .init(score: "Not measured", quality: nil, evidence: nil), "no evidence: no number, no measurement")
        let estimate = Selection.cardContent(Selection.summary(for: feed("ESPN FHD"), samples: [], now: now))
        check(estimate.score == "Estimated" && estimate.quality == "Advertised 1080p" && estimate.evidence == nil
              && !estimate.score.contains(where: \.isNumber), "an estimate shows no number")
        let clean = Selection.Sample(date: now, started: true, secondsToStart: 2, stable: true, height: 1080)
        let verified = Selection.cardContent(Selection.summary(for: feed("NBC"), samples: Array(repeating: clean, count: 4), now: now))
        check(verified.score.hasPrefix("Verified ") && verified.evidence == "4 plays · starts in 2 s",
              "a verified card needs no factor count")
        let failedOnly = Selection.cardContent(Selection.summary(for: feed("Fox"), samples: [.init(date: now, started: false)], now: now))
        check(failedOnly.score.hasPrefix("Preliminary ") && failedOnly.quality == nil
              && failedOnly.evidence == "1 play · 1 failed · 1/4 factors", "a failure is evidence; unknown quality stays unknown")
    }

    @MainActor static func experimental9SharedScore() {
        typealias Observation = TVSmartStreamObservation
        typealias Selection = TVSmartStreamSelection
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        let uhd = Observation.Measurement(height: 2160, frameRate: 59.94)

        // The measurement arrives late and the 30 s checkpoint meets a stall (the data gap).
        var late = Observation(channelID: "p:espn4k", requestedAt: 0)
        let first = late.firstPicture(at: 3, measurement: nil, day: day)
        check(late.refine(nil, day: day) == nil, "6 s: the engine has no dimensions yet, nothing is written")
        late.bufferAt = 30
        let checkpoint = late.checkpoint(at: 33.5, measurement: uhd, day: day)
        check(checkpoint?.sample.height == 2160 && checkpoint?.sample.frameRate == 59.94 && checkpoint?.sample.stable == nil
              && checkpoint?.replacing == first?.sample,
              "a measurement taken at a deferred checkpoint is stored, without inventing a verdict")
        check(late.checkpoint(at: 34, measurement: uhd, day: day) == nil, "an unchanged measurement writes nothing")
        late.bufferAt = nil
        check(late.checkpoint(at: 40, measurement: uhd, day: day)?.sample.stable == true, "the verdict still follows")
        check(Observation.lateMeasurementDelaySeconds > Observation.measurementDelaySeconds
              && Observation.lateMeasurementDelaySeconds < Observation.stableAfterSeconds,
              "the late read sits between the first read and the checkpoint")

        // Every write changes what playback, Sports and Alternate Feeds read: one history, one summary.
        let suite = "kyro.hostchecks.e9.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = TVSmartStreamHistory(defaults: defaults)
        let feed = Selection.Feed(id: "p:espn4k", url: URL(string: "https://example.test/e")!, streamID: 4,
                                  name: "ESPN 4K", favorite: false)
        func shown() -> Selection.Summary {
            Selection.summary(for: feed, samples: history.observations(for: [feed])[feed.id] ?? [], now: day)
        }
        check(shown().state == .estimated, "before the first picture the playing feed is only an estimate")
        var play = Observation(channelID: feed.id, requestedAt: 0)
        var seen: [Selection.Summary] = []
        for write in [play.firstPicture(at: 2, measurement: nil, day: day), play.refine(uhd, day: day),
                      play.checkpoint(at: 33, measurement: uhd, day: day)].compactMap({ $0 }) {
            history.record(write.sample, for: feed.id, replacing: write.replacing)
            seen.append(shown())
        }
        check(seen.count == 3 && Set(seen.map(\.factors.count)) == [2, 3, 4],
              "each legitimate measurement adds a factor to the shared summary; got \(seen.map(\.factors.count))")
        check(seen.allSatisfy { if case .scored(_, .preliminary) = $0.state { true } else { false } },
              "one play stays preliminary")
        check(Selection.cardContent(seen[0]).quality == "Advertised 4K" && Selection.cardContent(seen[1]).quality == "Measured 4K · 59.94 fps",
              "measured replaces advertised as soon as the engine reports it")
        check(history.observations(for: [feed])[feed.id]?.count == 1, "one play is still one observation")
    }
}

private extension Data {
    /// An Experimental 7 sample: the same JSON without the frame rate key.
    func replacingFrameRate() -> Data {
        guard var object = (try? JSONSerialization.jsonObject(with: self)) as? [String: Any] else { return self }
        object["frameRate"] = nil
        return (try? JSONSerialization.data(withJSONObject: object)) ?? self
    }
}

// MARK: - Experimental 11

/// The station names and categories visible in the owner's Experimental 11 evidence (Kyro's
/// IMG_9223 and the Aether recording on the same IPTV service), plus television that must stay
/// out. A fixture, not the provider's catalog: the live catalog is not available on this Mac.
private enum Experimental11Fixture {
    static let entries: [(category: String, name: String)] = [
        ("USA | SiriusXM", "Radio: Christmas Spirit"),
        ("USA | SiriusXM", "Radio: Country Christmas"),
        ("USA | SiriusXM", "Radio: Jolly Christmas"),
        ("USA | SiriusXM", "Radio: Hits 1"),
        // Assumed event title: the evidence crops the name after "Christmas…". The year and the
        // AM time are what made Experimental 10 read it as radio.
        ("USA | Flo Sports", "Flo Sports 101: Varsity: 2026 Spirit Celebration Christmas Classic | Sat 12/6 10:00 AM"),
        ("USA | Flo Sports", "Flo Sports 127: Varsity: 2026 Spirit Celebration Christmas Classic | Sat 12/6 11:30 AM"),
        ("USA | Amazon Prime", "Amazon US: Always Christmas"),
        ("USA | Music", "US: Music Choice Classic Christmas"),
        ("UK | Music", "Thats Christmas SD"),
        ("CA | Radio Canada", "MIX 107.9 Edmonton's OFFICIAL Christmas Station"),
        ("24/7 | Kids & Family", "24/7 CoComelon and Friends Holiday and Christmas"),
        ("24/7 | Christmas OnePlay", "OnePlay Ambient 1"),
        ("24/7 | Christmas OnePlay", "OnePlay Ambient 2"),
        ("24/7 | Christmas OnePlay", "OnePlay Ambient 3"),
        ("24/7 | Christmas OnePlay", "OnePlay Ambient 5"),
        ("24/7 | Relaxation", "Christmas Jazz"),
        ("24/7 | Relaxation", "Deep House Christmas Mix"),
        ("24/7 | Relaxation", "Christmas Classics"),
        ("🎄 Christmas", "EN - CHRISTMAS 1 HD"),
        ("USA | NFL Backup", "NFL REDZONE"),
        ("USA | Movies", "US: Cinemax Christmas Movies"),
    ]

    static func index(_ preferences: KyroIPTVMusicPreferences = .init()) -> KyroTVMusicIndex {
        let catalog = entries.enumerated().map { offset, entry in
            KyroTVMusicCatalogEntry(id: "fixture:\(offset)", name: entry.name, category: entry.category, logo: nil, guideID: nil)
        }
        return KyroTVMusicIndexer.build(providerID: UUID(), providerName: "My Playlist", signature: "e11", entries: catalog,
                                        preferences: preferences, hidden: [])
    }
}

extension KyroTVRadioSocialHostChecks {
    static func experimental11GuideBack() {
        typealias Sidebar = TVLiveGuideSidebarFocus
        let movies = TVLiveGuideFilter.category("USA | Movies")
        let nfhs = TVLiveGuideFilter.category("USA | NFHS Network")
        // The one handoff runs a turn after the entry reported ready, only if still wanted.
        check(Sidebar.handoffStillWanted(isInGuide: false, sidebarFocus: movies, entry: movies),
              "Back's handoff runs while the page is still in sidebar mode on that entry")
        check(!Sidebar.handoffStillWanted(isInGuide: true, sidebarFocus: movies, entry: movies),
              "re-entering the guide first drops the late handoff (no focus pulled back)")
        check(!Sidebar.handoffStillWanted(isInGuide: false, sidebarFocus: nfhs, entry: movies),
              "moving to another entry first drops the late handoff")
        // Experimental 10 protections stay: one write per Back, owed only after Back from the guide.
        var state = TVLiveGuideHomeState()
        state.choose(movies)
        state.focusedProgram("p", on: "c")
        check(state.backToSidebar() && state.sidebarHandoff == movies, "Back from the guide owes focus to the category it came from")
        check(state.sidebarEntryReady(movies, isEnabled: true) && !state.sidebarEntryReady(movies, isEnabled: true),
              "the ready report grants exactly one handoff")
        check(!state.backToSidebar(), "a second Back in sidebar mode leaves Live TV instead of owing another handoff")
        let entries = Sidebar.entries(categories: ["USA | Movies", "USA | NFHS Network"])
        check(Sidebar.route(.up, gridHasFocus: true, isInGuide: false, current: movies, entries: entries) == .focusSidebar(.all),
              "the user-driven fallback still moves Up from the remembered category")
        check(Sidebar.route(.up, gridHasFocus: true, isInGuide: true, current: movies, entries: entries) == .guide,
              "inside the guide Up stays the guide's (no upward escape)")
    }

    static func experimental11Classification() {
        typealias Rules = KyroMusicClassifier
        // Flo Sports: a year and an AM time are not an AM frequency.
        check(!Rules.isRadio("Flo Sports 101: Varsity: 2026 Spirit Celebration Christmas Classic | Sat 12/6 10:00 AM"),
              "an event title with a year and an AM time is not radio")
        check(Rules.isRadio("WGN 720 AM") && Rules.isRadio("AM 1010 WINS") && !Rules.isRadio("Game Day 2026 at 1:00 am"),
              "AM counts only beside an AM-band frequency")
        check(Rules.isRadio("MIX 107.9 Edmonton's OFFICIAL Christmas Station") && Rules.isRadio("Hot 97.1") &&
              !Rules.isRadio("Channel 101") && !Rules.isRadio("Version 2.0") && !Rules.isRadio("ESPN 4.5 Live"),
              "an FM-band decimal frequency reads as radio; channel numbers and versions do not")
        check(Rules.category("UK | Music") == .otherMusic && Rules.category("USA | Music") == .otherMusic &&
              Rules.category("Música") == .otherMusic, "a category named only for music is music")
        check(Rules.category("UK | Music TV") == nil && Rules.category("USA | Music Videos") == nil &&
              Rules.category("Music Documentaries") == nil, "music television and other music-themed TV categories are not")
        check(Rules.category("USA | Flo Sports") == nil && Rules.category("24/7 | Kids & Family") == nil,
              "sports and children's categories are not music")
        // A channel in a music category is not rejected because it carries video, only for music TV.
        check(Rules.channel(name: "Thats Christmas SD", categoryCollection: .otherMusic) == .otherMusic,
              "a music-category channel stays music even though its stream has video")
        check(Rules.channel(name: "MTV Hits", categoryCollection: .otherMusic) == nil, "music television stays out")

        let index = Experimental11Fixture.index()
        let classified = Set(index.allChannels.map(\.name))
        let possible = Set(index.possible.map(\.name))
        check(!classified.contains { $0.hasPrefix("Flo Sports") } && !possible.contains { $0.hasPrefix("Flo Sports") },
              "Flo Sports event channels are no longer IPTV music")
        check(index.channels(in: .siriusXM).count == 4, "every SiriusXM channel is imported")
        check(classified.isSuperset(of: ["Thats Christmas SD", "US: Music Choice Classic Christmas",
                                         "MIX 107.9 Edmonton's OFFICIAL Christmas Station"]),
              "That's Christmas, Music Choice and MIX 107.9 are imported")
        check(possible == ["OnePlay Ambient 1", "OnePlay Ambient 2", "OnePlay Ambient 3", "OnePlay Ambient 5",
                           "Christmas Jazz", "Deep House Christmas Mix", "Christmas Classics"],
              "24/7 ambient and relaxation music are offered as possible music, nothing else: \(possible.sorted())")
        check(!classified.contains("24/7 CoComelon and Friends Holiday and Christmas") &&
              !possible.contains("24/7 CoComelon and Friends Holiday and Christmas") &&
              !classified.contains("EN - CHRISTMAS 1 HD") && !possible.contains("US: Cinemax Christmas Movies") &&
              !possible.contains("NFL REDZONE"),
              "children's, film and sports television stay out of Radio")
        // The listener's exclusion is final, also for possible music.
        var prefs = KyroIPTVMusicPreferences()
        prefs.categoryAssignments["24/7 | Relaxation"] = .excluded
        check(!Experimental11Fixture.index(prefs).possible.contains { $0.category == "24/7 | Relaxation" },
              "an excluded category is not offered as possible music")
        check(KyroTVMusicIndex(providerID: UUID(), providerName: "", signature: "", channels: [:]).possible.isEmpty,
              "an index without possible channels still builds (older call sites)")
    }

    static func experimental11Search() {
        typealias Search = KyroRadioSearch
        let q = { KyroRadioSearchQuery($0) }
        check(Search.match(q("jolly christmas"), name: "Radio: Jolly Christmas") == .exact,
              "the provider's 'Radio:' prefix does not stop an exact match")
        check(Search.match(q("Sirius XM Hits"), name: "SiriusXM Hits 1") == .prefix &&
              Search.match(q("siriusxm"), name: "Sirius XM Hits 1") == .prefix,
              "spacing and case are ignored")
        check(Search.match(q("R&B"), name: "Heart and Soul R and B") == .contains || Search.match(q("R&B"), name: "Heart and Soul R and B") == .words,
              "'&' reads 'and'")
        check(Search.match(q("christmas jolly"), name: "Radio: Jolly Christmas") == .words, "word order does not matter")
        check(Search.match(q("noël"), name: "Noel Classics") == .exact || Search.match(q("noël"), name: "Noel Classics") == .prefix,
              "accents are ignored")
        check(Search.match(q("christmas"), name: "Radio: Holiday Pops") == .alias &&
              Search.match(q("xmas"), name: "Radio: Christmas Spirit") == .alias,
              "seasonal aliases match, ranked below direct matches")
        check(Search.match(q("christmas"), name: "OnePlay Ambient 1", metadata: ["24/7 | Christmas OnePlay"]) == .metadata,
              "a category match is found, ranked last")
        check(Search.match(q("christmas"), name: "Radio: Holly", metadata: ["holiday", "Holiday favorites"]) == .metadata,
              "a SiriusXM directory genre makes a seasonal channel findable")
        check(Search.match(q("c"), name: "Country") == nil, "one character never searches")
        let ranked = Search.rank(["Classic Christmas Hits", "Radio: Holiday Pops", "Christmas", "Christmas Spirit", "Jolly Christmas"],
                                 query: q("christmas"), name: { $0 })
        check(ranked.map(\.item) == ["Christmas", "Christmas Spirit", "Classic Christmas Hits", "Jolly Christmas", "Radio: Holiday Pops"],
              "exact, then prefix, then word matches, then aliases: \(ranked.map(\.item))")
        let page = KyroRadioSearchPage(Array(0..<350), limit: 300)
        check(page.items.count == 300 && page.total == 350 && page.hasMore, "a long result says how many more matched")

        // The owner's Christmas search on the fixture.
        let index = Experimental11Fixture.index()
        let found = KyroTVMusicIndexer.searchAll(q("christmas"), indexes: [index])
        let names = found.classified.map(\.0.name)
        check(Array(names.prefix(3)) == ["Radio: Christmas Spirit", "Radio: Country Christmas", "Radio: Jolly Christmas"] ||
              Set(names.prefix(4)).isSuperset(of: ["Radio: Christmas Spirit"]),
              "SiriusXM Christmas channels lead: \(names)")
        check(Set(names) == ["Radio: Christmas Spirit", "Radio: Country Christmas", "Radio: Jolly Christmas",
                             "US: Music Choice Classic Christmas", "Thats Christmas SD",
                             "MIX 107.9 Edmonton's OFFICIAL Christmas Station"],
              "Christmas finds six classified stations, no Flo Sports: \(names)")
        check(Set(found.possible.map(\.0.name)) == ["OnePlay Ambient 1", "OnePlay Ambient 2", "OnePlay Ambient 3",
                                                    "OnePlay Ambient 5", "Christmas Jazz", "Deep House Christmas Mix",
                                                    "Christmas Classics"],
              "and seven possible music channels, by name or category")
        check(KyroTVMusicIndexer.searchAll(q("country"), indexes: [index]).classified.first?.0.name == "Radio: Country Christmas",
              "a genre word finds its station")
        check(KyroTVMusicIndexer.searchAll(q("hits 1"), indexes: [index]).classified.first?.0.name == "Radio: Hits 1",
              "a station name with a number is found")
        check(KyroTVMusicIndexer.search("Christ", in: index.allChannels, limit: 2).count == 2,
              "a collection page's filter still pages by name")
        // Distinct stations with the same name on two providers both stay.
        let twice = KyroTVMusicIndexer.searchAll(q("jolly"), indexes: [index, Experimental11Fixture.index()])
        check(twice.classified.count == 2 && Set(twice.classified.map(\.1)).count == 2,
              "the same channel name on two providers is two results")
    }

    static func experimental11SiriusXM() {
        typealias XM = KyroXMPlaylist
        let directory = [
            XM.Channel(id: "b529697a", name: "Jolly Christmas", number: "608", deeplink: "jollychristmas",
                       genres: ["holiday"], shortDescription: "Upbeat feel-good holiday hits"),
            XM.Channel(id: "ba107a8d", name: "Holly", number: "144", deeplink: "holly", genres: ["holiday"]),
            XM.Channel(id: "194adbca", name: "SiriusXM Hits 1", number: "2", deeplink: "siriusxmhits1", genres: ["pop"]),
            XM.Channel(id: "aaaa", name: "Yacht Rock Radio", number: "15", deeplink: "yachtrockradio"),
        ]
        check(XM.resolve(name: "Radio: Jolly Christmas", guideID: nil, directory: directory)?.deeplink == "jollychristmas",
              "the provider's 'Radio:' name resolves to the directory channel (Experimental 10 never did)")
        check(XM.resolve(name: "USA | SXM: Hits 1 HD", guideID: nil, directory: directory)?.deeplink == "siriusxmhits1" &&
              XM.resolve(name: "Radio: Yacht Rock Radio", guideID: nil, directory: directory)?.deeplink == "yachtrockradio",
              "region, brand and quality decorations are ignored")
        check(XM.resolve(name: "Radio: Holly Jolly", guideID: nil, directory: directory) == nil &&
              XM.resolve(name: "Radio: Jolly Christmas Channel 5", guideID: nil, directory: directory) == nil,
              "a different name or a disagreeing channel number still resolves to nothing")
        check(XM.searchMetadata(name: "Radio: Holly", guideID: nil, directory: directory) == ["holiday"] &&
              XM.searchMetadata(name: "Radio: Unknown", guideID: nil, directory: directory).isEmpty,
              "directory genres are search words for an identified channel only")
        check(XM.stationFloor == 60, "a playing channel's listing is read at most once a minute")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func page(_ secondsAgo: Double, title: String = "Boogie Woogie Santa Claus", artist: String = "Brian Setzer Orchestra") -> Data {
            let stamp = ISO8601DateFormatter().string(from: now.addingTimeInterval(-secondsAgo))
            return Data("""
            {"channel":{"id":"b529697a","name":"Jolly Christmas","number":"608","deeplink":"jollychristmas"},
             "results":[{"channelId":"jollychristmas","timestamp":"\(stamp)","track":{"title":"\(title)","artists":["\(artist)"]},
                         "spotify":{"albumImageLarge":"https://i.scdn.co/image/abc"}}]}
            """.utf8)
        }
        let fresh = XM.evaluate(page(30), channel: directory[0], now: now)
        check(fresh.listing?.track.title == "Boogie Woogie Santa Claus" && fresh.listing?.track.artist == "Brian Setzer Orchestra" &&
              fresh.listing?.track.source == .providerListing && fresh.listing?.track.artworkURL?.host == "i.scdn.co",
              "a fresh listing gives song, artist and its artwork, marked unconfirmed")
        check(XM.evaluate(page(400), channel: directory[0], now: now).listing == nil, "a listing over six minutes old is not shown")
        check(XM.evaluate(page(30, title: "Jolly Christmas", artist: ""), channel: directory[0], now: now).listing == nil,
              "a station name without an artist is not a song")
        check(XM.evaluate(page(30), channel: directory[1], now: now).reason == "channel_mismatch",
              "another channel's page is never shown")
    }

    static func experimental11RadioBrowser() async {
        final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_800_000_000) }
        final class Log: @unchecked Sendable { var hosts: [String] = []; var mode = "503" }
        let clock = Clock(), log = Log()
        let defaults = UserDefaults(suiteName: "kyro.e11.rb.\(UUID().uuidString)")!
        let client = KyroRadioBrowserClient(transport: { request in
            log.hosts.append(request.url?.host ?? "")
            switch log.mode {
            case "offline": throw URLError(.notConnectedToInternet)
            case "ok":
                let body = #"[{"stationuuid":"6a3b0f44-0000-4000-8000-000000000001","name":"Christmas FM","url_resolved":"https://a.example/christmas.mp3","url":"https://a.example/christmas.mp3"}]"#
                return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            default:
                return (Data("no available server".utf8), HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!)
            }
        }, defaults: defaults, cacheDirectory: nil, userAgent: "KyroX/test", now: { clock.now }, shuffle: { $0 })
        var query = KyroRadioQuery()
        query.text = "christmas"
        query.field = .name

        // The 2026-12-08 outage: every host answered 503 "no available server".
        let down = try? await client.searchStations(query, limit: 40)
        check(down?.status == .serviceUnavailable && down?.stations.isEmpty == true,
              "a 503 outage is reported as the service being unavailable, not as no matches")
        let sentDuringOutage = log.hosts.count
        let held = try? await client.searchStations(query, limit: 40)
        check(held?.status == .serviceUnavailable && log.hosts.count == sentDuringOutage,
              "during the outage hold a new search answers at once without another request")
        check(sentDuringOutage <= 1 + KyroRadioBrowserClient.maxAttempts, "one search sends a bounded number of requests")

        clock.now = clock.now.addingTimeInterval(KyroRadioBrowserClient.searchOutageHold + 1)
        log.mode = "ok"
        let up = try? await client.searchStations(query, limit: 40)
        check(up?.status == .results(count: 1) && up?.stations.first?.name == "Christmas FM", "results return once the service answers")

        clock.now = clock.now.addingTimeInterval(KyroRadioBrowserClient.responseLifetime + 1)
        log.mode = "offline"
        let offline = try? await client.searchStations(query, limit: 40)
        if case .cached(let count, _)? = offline?.status {
            check(count == 1 && offline?.stations.first?.name == "Christmas FM", "offline, the earlier answer is offered as saved")
        } else {
            check(false, "offline with an earlier answer offers it as saved: \(String(describing: offline?.status))")
        }
        var other = query
        other.text = "jazz"
        clock.now = clock.now.addingTimeInterval(KyroRadioBrowserClient.searchOutageHold + 1)
        let unreachable = try? await client.searchStations(other, limit: 40)
        check(unreachable?.status == .unreachable, "no connection at all is reported as unreachable, distinct from an outage")
        check(KyroRadioPublicSearchStatus.serviceUnavailable.message?.contains("temporarily unavailable") == true &&
              KyroRadioPublicSearchStatus.noMatches.message != KyroRadioPublicSearchStatus.unreachable.message,
              "each state has its own wording")
    }

    @MainActor static func experimental11Exclusivity() {
        final class Owner {
            let name: String
            var yielded = 0
            init(_ name: String) { self.name = name }
        }
        let center = KyroPlaybackExclusivity()
        let radio = Owner("radio"), movie = Owner("movie"), live = Owner("live"), book = Owner("book")
        center.register(radio, source: .radio) { radio.yielded += 1 }
        center.register(movie, source: .video) { movie.yielded += 1 }
        center.register(live, source: .liveTV) { live.yielded += 1 }
        center.register(book, source: .audiobook) { book.yielded += 1 }
        check(center.begin(movie, source: .video) == [.radio] && radio.yielded == 1 && live.yielded == 0,
              "a movie or episode starting (any presentation) stops Radio and nothing else")
        check(center.begin(radio, source: .radio).count == 3 && movie.yielded == 1 && live.yielded == 1 && book.yielded == 1,
              "Radio starting takes ownership from video, Live TV and audiobooks")
        check(center.begin(live, source: .liveTV) == [.radio] && radio.yielded == 2, "Live TV or a preview starting stops Radio")
        center.unregister(movie)
        _ = center.begin(radio, source: .radio)
        check(movie.yielded == 1, "a closed player is never asked again")
        // Radio's own machine: yielding closes the connection and old callbacks no longer count.
        var machine = KyroRadioPlaybackMachine()
        let station = KyroRadioStation(id: "s", name: "Jolly", streamURL: URL(string: "https://a.example/s.mp3"))
        _ = machine.play(station)
        let generation = machine.generation
        machine.playerStarted(generation: generation)
        let effects = machine.yieldToOtherPlayback()
        check(effects.contains(.pausePlayer) && machine.state == .paused && machine.generation != generation,
              "yielding tears the stream down, and late callbacks of the old session are rejected")
        check(!machine.isActive, "a yielded station is not resumed when the video ends")
    }

    static func experimental11Metadata() {
        typealias Parse = KyroRadioTrackParser
        // Owner decision before publication: no unlicensed album covers, including covers saved earlier.
        check(!KyroRadioAlbumArtPolicy.isEnabled && KyroRadioAlbumArtPolicy.displayable(URL(string: "https://i.scdn.co/image/x")) == nil,
              "album covers stay off until a licensed source is approved")
        // AVPlayer delivers the StreamTitle value (`icyMetadataStreamTitle`), not the raw block.
        let icy = Parse.icy("Brian Setzer Orchestra - Boogie Woogie Santa Claus", stationName: "Jolly")
        check(icy?.artist == "Brian Setzer Orchestra" && icy?.title == "Boogie Woogie Santa Claus", "ICY StreamTitle gives artist and title")
        check(Parse.icy("Jolly Christmas", stationName: "Jolly Christmas") == nil && Parse.icy("", stationName: "Jolly") == nil &&
              Parse.icy("Commercial Break", stationName: "Jolly") == nil,
              "a station name, an empty title or an ad break is not a song")
        let id3 = Parse.timed(title: "Marshmallow World", artist: "Francesca Battistelli", album: "Christmas", stationName: "Jolly")
        check(id3?.title == "Marshmallow World" && id3?.album == "Christmas", "HLS timed ID3 title, artist and album")
        let a = KyroRadioTrack(title: "Marshmallow World", artist: "Francesca Battistelli")
        let b = KyroRadioTrack(title: "marshmallow world ", artist: "FRANCESCA BATTISTELLI")
        let c = KyroRadioTrack(title: "Here Comes Santa Claus", artist: "Gene Autry")
        check(a.identity == b.identity && a.identity != c.identity, "a track change is a new identity; repeats and case are not")
        let songs = [KyroITunesSong(artistName: "Gene Autry", trackName: "Here Comes Santa Claus (Right Down Santa Claus Lane)",
                                    collectionName: "Christmas", artworkUrl100: "https://is1-ssl.mzstatic.com/a/100x100bb.jpg"),
                     KyroITunesSong(artistName: "Someone Else", trackName: "Here Comes Santa Claus",
                                    collectionName: "X", artworkUrl100: "https://is1-ssl.mzstatic.com/b/100x100bb.jpg")]
        check(KyroRadioArtworkMatcher.best(songs, for: c)?.artwork.absoluteString.contains("/a/") == true,
              "artwork comes only from the matching artist")
        check(KyroRadioArtworkMatcher.best([songs[1]], for: c) == nil, "an unrelated cover is never shown (station artwork stays)")
    }
}
#endif
