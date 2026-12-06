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

    static func main() throws {
        transport()
        artwork()
        sourceForm()
        text()
        activityGrid()
        musicIndex()
        homeRadioOrder()
        try letterboxdFeed()
        letterboxdText()
        print("\(passed) checks passed, \(failures) failed")
        if failures > 0 { exit(1) }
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
