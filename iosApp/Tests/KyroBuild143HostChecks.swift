#if KYRO_PODCAST_HOST_TESTS
import Foundation

/// Build 143: episode details text, show-page arrangement, Library routing,
/// Radio source titles, display names, station switching, the sleep timer and
/// system media contracts.
@main @MainActor
enum KyroBuild143HostChecks {
    private static var count = 0
    private static func check(_ valid: Bool, _ message: String) {
        precondition(valid, message)
        count += 1
    }

    static func main() async throws {
        text()
        try feed()
        arrangement()
        radioPresentation()
        stationContext()
        await sleepTimer()
        try contracts()
        print("Build 143: \(count) episode, Library, Radio and system media checks passed.")
    }

    // MARK: Episode text

    private static func text() {
        check(PodcastEpisodeText.preview("  One\n\ntwo   three ") == "One two three", "preview collapses whitespace")
        let long = String(repeating: "word ", count: 80)
        let preview = PodcastEpisodeText.preview(long, limit: 40)
        check(preview.hasSuffix("…") && preview.count <= 41 && !preview.contains("  "), "preview stops on a word with an ellipsis")
        check(PodcastEpisodeText.paragraphs("A\n\n\nB\n\n  \n\nC") == ["A", "B", "C"], "paragraphs drop blank blocks")

        let linked = PodcastEpisodeText.linked("Notes at https://example.com/show and mailto:a@b.com or javascript:alert(1)")
        let links = linked.runs.compactMap(\.link)
        check(links.map(\.absoluteString) == ["https://example.com/show"], "only http(s) links become tappable")
        check(String(linked.characters) == "Notes at https://example.com/show and mailto:a@b.com or javascript:alert(1)",
              "linking never changes the text")
        check(PodcastEpisodeText.safeLink(URL(string: "https://user:pw@example.com")!) == nil
              && PodcastEpisodeText.safeLink(URL(string: "file:///etc/passwd")!) == nil
              && PodcastEpisodeText.safeLink(URL(string: "http://example.com/a")!) != nil, "credentials and local files are refused")

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        check(PodcastEpisodeText.meta(published: now, duration: 3480, now: now, calendar: calendar) == "Today · 58 min", "today and minutes")
        check(PodcastEpisodeText.meta(published: now.addingTimeInterval(-86_400), duration: nil, now: now, calendar: calendar) == "Yesterday",
              "yesterday without length")
        check(PodcastEpisodeText.length(3840) == "1 hr 4 min" && PodcastEpisodeText.length(7200) == "2 hr"
              && PodcastEpisodeText.length(10) == "1 min", "lengths")
    }

    private static func feed() throws {
        let raw = """
        <p>First paragraph &amp; more.</p><p>Second<br/>line &#8217;s &#x2014; &quot;quoted&quot;</p>
        <ul><li>One</li><li>Two</li></ul><script>alert(1)</script><style>p{}</style>Visit https://example.com
        """
        let plain = PodcastFeed.plain(raw)
        let paragraphs = PodcastEpisodeText.paragraphs(plain)
        check(paragraphs.first == "First paragraph & more.", "paragraphs and entities survive cleanup")
        check(plain.contains("Second\nline ’s — \"quoted\"") && plain.contains("• One") && plain.contains("• Two"),
              "line breaks, numeric entities and list bullets")
        check(!plain.contains("<") && !plain.contains("alert(1)") && !plain.contains("p{}"), "no markup, scripts or styles remain")
        check(PodcastFeed.plain(String(repeating: "a", count: 20_000)).count == 10_000, "notes are bounded")
        check(PodcastFeed.decodeEntities("&bogus; & &#0; &#x110000;") == "&bogus; & &#0; &#x110000;", "unknown and control entities stay literal")

        // Identity: the same item with different notes keeps its episode ID.
        func parse(_ notes: String) throws -> String {
            let xml = """
            <rss version="2.0"><channel><title>Show</title><item><title>Episode</title><guid>stable-1</guid>
            <description><![CDATA[\(notes)]]></description>
            <enclosure url="https://cdn.example.com/a.mp3" type="audio/mpeg"/></item></channel></rss>
            """
            return try PodcastFeed.parse(Data(xml.utf8), at: URL(string: "https://feeds.example.com/s.xml")!, showID: "s").episodes[0].id
        }
        check(try parse("<p>Old notes</p>") == parse("<p>New</p><p>notes</p>"), "notes never change episode identity")
    }

    // MARK: Show page

    private static func entry(_ n: Int, title: String, published: TimeInterval?, duration: Double?, notes: String = "") -> PodcastEntry {
        let show = PodcastShow(id: "show", feed: URL(string: "https://feeds.example.com/s.xml")!, title: "Show")
        return PodcastEntry(PodcastEpisode(id: "show:\(n)", showID: "show", guid: nil, title: title, summary: notes,
                                           media: URL(string: "https://cdn.example.com/\(n).mp3")!,
                                           published: published.map(Date.init(timeIntervalSince1970:)), duration: duration,
                                           artwork: nil, season: nil, number: nil, explicit: false, chaptersURL: nil), show: show)
    }

    private static func arrangement() {
        let entries = [entry(0, title: "NASCAR Season Review", published: 300, duration: 3300, notes: "racing"),
                       entry(1, title: "Pit Stop", published: 200, duration: nil),
                       entry(2, title: "Qualifying", published: 100, duration: 600, notes: "NASCAR qualifying notes"),
                       entry(3, title: "Same Day", published: 300, duration: 900)]
        let facts: [String: PodcastEpisodeFacts] = [
            "show:0": .init(progress: .init(position: 60, duration: 3300, played: false)),
            "show:1": .init(progress: nil, saved: true),
            "show:2": .init(progress: .init(position: 600, duration: 600, played: true), downloaded: true),
            "show:3": .init()
        ]
        func run(_ query: String = "", _ sort: PodcastEpisodeSort = .newest, _ filter: PodcastEpisodeShowFilter = .all) -> [String] {
            PodcastEpisodeArrangement.arrange(entries, query: query, sort: sort, filter: filter, facts: { facts[$0.id]! }).map(\.id)
        }
        check(run() == ["show:0", "show:3", "show:1", "show:2"], "newest first, ties keep feed order")
        check(run("", .oldest) == ["show:2", "show:1", "show:0", "show:3"], "oldest first")
        check(run("", .longest) == ["show:0", "show:3", "show:2", "show:1"], "longest, unknown length last")
        check(run("", .shortest) == ["show:2", "show:3", "show:0", "show:1"], "shortest, unknown length last")
        check(run("nascar") == ["show:0", "show:2"], "search covers titles and notes")
        check(run("", .newest, .unplayed) == ["show:3", "show:1"] && run("", .newest, .inProgress) == ["show:0"]
              && run("", .newest, .downloaded) == ["show:2"] && run("", .newest, .saved) == ["show:1"], "filters")
        check(run("zzz").isEmpty, "no match")
    }

    // MARK: Radio presentation

    private static func iptv(_ name: String, _ collection: KyroMusicCollection, category: String = "Music", provider: String = "Provider") -> KyroRadioStation {
        var station = KyroRadioStation(id: "p:\(name)", name: name, streamURL: URL(string: "https://example.com/s.ts"))
        station.iptv = .init(providerID: UUID(), providerName: provider, channelID: "p:\(name)", collection: collection,
                             category: category, guideID: nil)
        return station
    }

    private static func radioPresentation() {
        let web = KyroRadioStation(id: "uuid", name: "  WNYC FM ", streamURL: URL(string: "https://example.com/s.mp3"),
                                   country: "United States", state: "New York")
        check(KyroRadioStationPresentation.source(web) == "Internet Radio", "Radio Browser stations are Internet Radio")
        check(KyroRadioStationPresentation.title(web) == "WNYC FM", "internet radio names are only trimmed")
        check(KyroRadioStationPresentation.source(iptv("Hits 1", .siriusXM)) == "SiriusXM"
              && KyroRadioStationPresentation.source(iptv("Pop", .musicChoice)) == "Music Choice"
              && KyroRadioStationPresentation.source(iptv("Jazz", .stingray)) == "Stingray Music", "branded sources")
        check(KyroRadioStationPresentation.source(iptv("Lounge", .otherMusic, category: "US| Calm Radio")) == "Calm Radio",
              "other sources use the provider's category name")
        check(KyroRadioStationPresentation.source(iptv("Lounge", .otherRadio, category: "RADIO")) == "IPTV Radio"
              && KyroRadioStationPresentation.source(iptv("X", .otherMusic, category: "Sirius Extras")) == "SiriusXM",
              "generic categories fall back; brands in categories are recognised")
        let cases: [(String, KyroMusicCollection, String)] = [
            ("SXM: Hits 1", .siriusXM, "Hits 1"),
            ("US| SiriusXM - The Pulse HD", .siriusXM, "The Pulse"),
            ("Sirius XM Octane", .siriusXM, "Octane"),
            ("[US] SXM | Pop2K (Audio)", .siriusXM, "Pop2K"),
            ("Music Choice: Hip-Hop and R&B", .musicChoice, "Hip-Hop and R&B"),
            ("MC - Today's Country", .musicChoice, "Today's Country"),
            ("Stingray Music - Classic Rock", .stingray, "Classic Rock"),
            ("Stingray Jazz Now", .stingray, "Jazz Now"),
            ("UK: Smooth Radio FHD", .otherRadio, "Smooth Radio"),
            ("SXM", .siriusXM, "SXM"),
            ("SiriusXM Hits 1", .musicChoice, "SiriusXM Hits 1")
        ]
        for (name, collection, expected) in cases {
            let cleaned = KyroRadioStationPresentation.cleanName(name, collection: collection)
            check(cleaned == expected, "display name \(name) → \(cleaned), expected \(expected)")
        }
        let station = iptv("SXM: Hits 1", .siriusXM, category: "SiriusXM", provider: "Acme IPTV")
        check(station.name == "SXM: Hits 1" && station.id == "p:SXM: Hits 1", "cleaning never changes the stored name or ID")
        check(KyroRadioStationPresentation.detail(station) == "Acme IPTV", "detail drops a category that repeats the source")
        check(KyroRadioStationPresentation.detail(iptv("Pop", .musicChoice, category: "Music Choice", provider: "")) == nil,
              "nothing left means no detail line")
        check(KyroRadioStationPresentation.detail(web) == "New York, United States", "internet radio keeps its place")
        check(KyroRadioStationPresentation.track(KyroRadioTrack(title: "Hits 1", artist: nil), station: station) == nil,
              "metadata that repeats the station is hidden")
        check(KyroRadioStationPresentation.track(KyroRadioTrack(title: "Song", artist: "SiriusXM"), station: station)
              == KyroRadioTrack(title: "Song", artist: nil), "an artist line that repeats the source is hidden")
        check(KyroRadioStationPresentation.track(KyroRadioTrack(title: "Song", artist: "Band"), station: station)
              == KyroRadioTrack(title: "Song", artist: "Band"), "real song metadata stays")
    }

    private static func stationContext() {
        let stations = (0..<4).map { KyroRadioStation(id: "s\($0)", name: "S\($0)", streamURL: nil) }
        let context = KyroRadioStationContext(title: "List", stations: stations + [stations[1]])
        check(context.stations.map(\.id) == ["s0", "s1", "s2", "s3"], "context keeps first occurrences in order")
        check(context.neighbor(of: "s1", offset: 1)?.id == "s2" && context.neighbor(of: "s1", offset: -1)?.id == "s0",
              "previous and next follow list order")
        check(context.neighbor(of: "s0", offset: -1) == nil && context.neighbor(of: "s3", offset: 1) == nil, "no wrap at either end")
        check(context.neighbor(of: "missing", offset: 1) == nil && context.neighbor(of: nil, offset: 1) == nil, "unknown stations go nowhere")
        let big = KyroRadioStationContext(title: "Big", stations: (0..<900).map { KyroRadioStation(id: "b\($0)", name: "B", streamURL: nil) })
        check(big.stations.count == KyroRadioStationContext.maxStations, "contexts are bounded")
        check(context == KyroRadioStationContext(title: "List", stations: stations), "equality is by title and order")
    }

    private static func sleepTimer() async {
        var expired = 0
        let timer = KyroRadioSleepTimer(expire: { expired += 1 }, sleep: { _ in await Task.yield() })
        timer.set(minutes: 15, now: Date(timeIntervalSince1970: 0))
        check(timer.deadline == Date(timeIntervalSince1970: 900), "deadline from the chosen minutes")
        for _ in 0..<20 where expired == 0 { await Task.yield() }
        check(expired == 1 && timer.deadline == nil, "expiry pauses once and clears the timer")
        let slow = KyroRadioSleepTimer(expire: { expired += 1 }, sleep: { _ in try await Task.sleep(for: .seconds(30)) })
        slow.set(minutes: 30)
        slow.cancel()
        for _ in 0..<10 { await Task.yield() }
        check(expired == 1 && !slow.isActive, "cancel prevents the pause")
        slow.set(minutes: 7)
        check(!slow.isActive, "only offered durations are accepted")
        check(KyroRadioSleepTimer.remaining(until: Date(timeIntervalSince1970: 125), now: Date(timeIntervalSince1970: 0)) == "2:05",
              "remaining time")
    }

    // MARK: Source contracts

    private static func source(_ path: String) throws -> String {
        try String(contentsOfFile: "iosApp/iosApp/Kyro/" + path, encoding: .utf8)
    }

    private static func contracts() throws {
        let browser = try source("Podcasts/KyroPodcastBrowser.swift")
        let discover = try source("Podcasts/KyroPodcastDiscoverHome.swift")
        let detail = try source("Podcasts/KyroPodcastEpisodeDetail.swift")
        let listening = try source("Podcasts/KyroPodcastListening.swift")
        let player = try source("Podcasts/KyroPodcastPlayer.swift")
        let modern = try source("Podcasts/KyroModernPlayers.swift")
        let turntable = try source("Radio/KyroRadioTurntable.swift")

        check(browser.contains("case library = \"Library\", discover = \"Discover\", upNext = \"Up Next\"")
              && !browser.contains("playlists = \"Playlists\""), "exactly three Podcast sections")
        check(discover.contains("case .playlists: KyroPodcastPlaylistsHome()")
              && discover.contains("static let shortcuts: [Shelf] = [.latest, .continueListening, .downloads, .saved, .playlists, .history, .statistics]"),
              "Playlists and the other shortcuts live in Library, with Statistics directly below History")
        for name in ["Shows", "Latest", "Saved", "Downloads", "History"] {
            check(discover.contains("\"\(name)\""), "Build 135 shelf name \(name) kept")
        }
        // Opening details never plays: the link only navigates.
        let link = detail.components(separatedBy: "struct KyroPodcastPlayButton").first ?? ""
        check(link.contains("NavigationLink { KyroPodcastEpisodeDetailPage(entry: entry) }") && !link.contains(".play("),
              "episode links only navigate")
        let page = detail.components(separatedBy: "struct KyroPodcastEpisodeDetailPage").last ?? ""
        check(page.components(separatedBy: "player.play(entry)").count == 2, "the details page plays only from its Play button")
        check(!page.contains(".checkpoint(") && !page.contains("recordStart") && !page.contains(".retain("),
              "opening details never writes progress or history")
        for (name, file) in [("show rows", browser), ("cards", discover), ("Up Next", listening)] {
            check(file.contains("KyroPodcastEpisodeLink(entry: entry)"), "\(name) open details from the row body")
        }
        check(browser.contains("PodcastEpisodeArrangement.arrange(") && browser.contains("\"Search episodes\""), "show search, sort and filter")

        check(player.contains("add(center.nextTrackCommand)") && player.contains("add(center.previousTrackCommand)")
              && player.contains("previousTrackCommand.isEnabled = false"), "headphone track buttons skip, and are disabled on release")
        for event in ["\"media_claimed\"", "\"media_suspended\"", "\"media_released\"", "\"remote\"", "\"app_background\"", "\"ended\"", "\"item_failed\""] {
            check(player.contains(event), "podcast journal records \(event)")
        }
        // Build 145: checked directly: the half-second tick and the trim timer never journal.
        let tick = player.components(separatedBy: "private func tick(").last?.components(separatedBy: "private func updateDuration").first ?? ""
        let trim = player.components(separatedBy: "private func trimTick()").dropFirst().first?
            .components(separatedBy: "// MARK: Device-local listening activity").first ?? ""
        check(!player.contains("Timer.publish") && !tick.contains("journal(") && !trim.contains("journal("),
              "diagnostics are per transition, never per tick")

        check(modern.contains("KyroRadioStationPresentation.source(player.station)") && !modern.contains("Text(\"Internet Radio\")"),
              "Modern Stream shows the real source")
        check(turntable.contains("KyroRadioStationPresentation.source(player.station).uppercased()"), "vinyl themes show the real source")
        for (name, file) in [("Modern Stream", modern), ("vinyl", turntable)] {
            check(file.contains("KyroRadioStepButton(offset: -1)") && file.contains("KyroRadioStepButton(offset: 1)")
                  && file.contains("KyroRadioPlayerActionBar("), "\(name) has previous, next and the action bar")
        }
        check(modern.contains("KyroIPTVNowPlayingExtras(") && turntable.contains("KyroIPTVNowPlayingExtras("), "Watch Video in Live TV stays")
        let actions = try source("Radio/KyroRadioPlayerActions.swift")
        check(!actions.lowercased().contains("equalizer(") && !actions.contains("nextTrackCommand") && !actions.contains("seek("),
              "no invented equalizer, song skipping or seeking")
    }
}
#endif
