#if KYRO_PODCAST_HOST_TESTS
import Foundation

@main @MainActor
enum KyroBuild147HostChecks {
    private static var checks = 0

    private static func check(_ valid: Bool, _ message: String) {
        precondition(valid, message)
        checks += 1
    }

    private static func near(_ lhs: Double, _ rhs: Double, _ message: String) {
        check(abs(lhs - rhs) < 0.00001, message)
    }

    static func main() async throws {
        let base = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        meter()
        skips()
        try await reportsAndStorage(base)
        try sourceWiring()
        print("Build 147: \(checks) activity, SQLite, history and lifecycle checks passed.")
    }

    private static func meter() {
        var meter = PodcastActivityMeter()
        func take(_ wall: Double, _ media: Double, base: Double = 1, rate: Double? = nil,
                  trim: Bool = false, advancing: Bool = true) -> PodcastActivityMeter.Sample? {
            meter.sample(uptime: wall, position: media, rate: rate ?? base, base: base, trimming: trim, advancing: advancing)
        }
        check(take(0, 0) == nil, "first sample anchors, not a second of listening")
        let one = take(1, 1)!
        near(one.elapsed, 1, "1× wall time")
        near(one.media, 1, "1× media consumed")
        check(one.speed == 0 && one.silence == 0, "no savings at 1×")
        check(take(1, 1) == nil, "duplicate callbacks cannot double count")

        meter.reset()
        _ = take(2, 1, base: 2)
        let fast = take(3, 3, base: 2)!
        near(fast.elapsed, 1, "2× has one actual second")
        near(fast.media, 2, "2× consumes two media seconds")
        near(fast.speed, 1, "2× saves one second")

        meter.reset()
        _ = take(3.1, 3, base: 2, rate: 1)
        near(take(3.6, 3.5, base: 2, rate: 1)!.speed, 0, "a configured rate above actual playback is not savings")

        meter.reset()
        _ = take(4, 3, base: 1.5, rate: 3, trim: true)
        let trim = take(5, 6, base: 1.5, rate: 3, trim: true)!
        near(trim.elapsed, 1, "trim does not subtract time from actual listening")
        near(trim.speed, 1, "base rate is credited separately")
        near(trim.silence, 1, "trim measures only incremental savings")
        near(trim.speed + trim.silence, trim.media - trim.elapsed, "speed and trim do not double count")
        meter.reset()
        _ = take(6, 6, base: 0.5)
        let slow = take(7, 6.5, base: 0.5)!
        near(slow.elapsed, 1, "slower playback still measures real elapsed time")
        near(slow.speed, 0, "slower playback is not time saved")

        check(take(10, 6.5, advancing: false) == nil, "pause/buffering clears the anchor")
        check(take(16, 6.5) == nil, "playback after buffering opens a new anchor")
        check(take(17, 6.5) == nil, "stationary cursor never counts, even when transport reports playing")
        let partial = take(18, 7)!
        near(partial.elapsed, 0.5, "partial buffering can only credit actual media motion")

        meter.discontinuity()
        check(take(19, 200) == nil && !meter.reachedEnd(at: 200), "seek to end cannot count as playback or completion")
        check(take(20, 100) == nil && take(21, 160) == nil, "unexpected backward or forward jumps are discarded")
        check(take(27, 166) == nil, "unobserved time is not inferred from a long callback gap")
        check(take(27.5, 166.5) != nil && meter.reachedEnd(at: 166.5), "observed playback can finish an episode")
        check(!meter.reachedEnd(at: 300), "an unrelated terminal cursor cannot count")
        meter.discontinuity()
        check(take(28, 0) == nil && take(28.5, 0.5) != nil, "autoplay/source change starts an independent clock")
    }

    private static func skips() {
        var ledger = PodcastActivitySkipLedger()
        let intro = UUID(), ad = UUID(), followup = UUID()
        near(ledger.claim(intro, from: 0, to: 30), 30, "completed intro jump owns its media")
        near(ledger.claim(ad, from: 20, to: 45), 15, "overlapping ad only owns its new media")
        near(ledger.claim(ad, from: 20, to: 45), 0, "same jump cannot be credited twice")
        near(ledger.claim(UUID(), from: 80, to: 60), 0, "backwards jump earns no savings")
        ledger.undo(ad)
        near(ledger.claim(followup, from: 15, to: 40), 10, "Undo releases only the applicable credit")
    }

    private static func entry(_ id: String, showID: String, title: String, showTitle: String) -> PodcastEntry {
        let feed = URL(string: "https://example.com/feed")!
        let show = PodcastShow(id: showID, feed: feed, title: showTitle, artwork: feed, portableFeed: feed)
        return PodcastEntry(PodcastEpisode(id: id, showID: showID, title: title, summary: "",
                                           media: feed, duration: 800, explicit: false), show: show)
    }

    private static func reportsAndStorage(_ base: URL) async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago")!
        calendar.firstWeekday = 2
        func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
        }
        let jan1 = date(2025, 1, 1)
        let march8 = date(2025, 3, 8)
        let march9 = date(2025, 3, 9)
        let march10 = date(2025, 3, 10)
        let now = date(2025, 3, 10, hour: 9)
        let portions = PodcastActivityDay.portions(ending: march10.addingTimeInterval(0.25), elapsed: 1, calendar: calendar)
        check(portions.map(\.0) == [20250309, 20250310], "midnight samples are allocated to local civil days")
        near(portions[0].1, 0.75, "includes the previous day’s time over DST")
        near(portions[1].1, 0.25, "includes the current day’s time over DST")
        check(march10.timeIntervalSince(march9) == 23 * 3600, "fixture crosses spring DST")

        let alpine = entry("alpine", showID: "outdoors", title: "Alpine routes", showTitle: "Trail Talk")
        let forest = entry("forest", showID: "outdoors", title: "Forest routes", showTitle: "Trail Talk")
        let sea = entry("sea", showID: "biology", title: "An ocean of life", showTitle: "Science Today")
        let root = base.appendingPathComponent("Activity")
        let store = PodcastActivityStore(directory: root)
        var batch = PodcastActivityBatch()
        func add(_ entry: PodcastEntry, _ day: Date, _ seconds: Double, end: Bool = false) {
            var a = PodcastActivityAmounts()
            a.elapsed = seconds
            a.media = 2 * seconds
            a.speed = seconds
            a.completions = end ? 1 : 0
            batch.add(a, day: PodcastActivityDay.key(day, calendar: calendar), episode: PodcastActivityEpisode(entry), recorded: day)
        }
        add(sea, date(2024, 12, 31), 9)
        add(alpine, jan1, 7)
        add(alpine, march8, 20, end: true)
        add(alpine, march9, 30, end: true)
        add(forest, march10, 40)
        add(sea, march10, 10)
        let info = PodcastActivityEpisode(alpine)
        batch.add(.init(skip: .ad, seconds: 22), day: 20250309, episode: info)
        batch.add(.init(skip: .intro, seconds: 5), day: 20250309, episode: info)
        batch.add(.init(skip: .outro, seconds: 4), day: 20250309, episode: info)
        store.submit(batch)
        let all = try await store.report(.all, now: now, calendar: calendar)
        near(all.totals.elapsed, 116, "all-time elapsed includes previous year")
        near(all.totals.media, 232, "media duration is stored separately")
        near(all.totals.saved, 147, "combined is sum of disjoint measured categories")
        check(all.completed == 1 && all.shows == 2, "unique completed episodes and shows")
        check(all.currentStreak == 3 && all.longestStreak == 3, "three local dates including DST")
        check(all.topEpisodes.map(\.id) == ["alpine", "forest", "sea"] &&
              all.topShows.map(\.id) == ["outdoors", "biology"], "rank by actual listening")
        check(all.daily[20250309] == 30 && all.daily[20250310] == 50, "daily chart data is actual measured time")

        let reopened = PodcastActivityStore(directory: root)
        var undo = PodcastActivityBatch()
        undo.add(.init(skip: .ad, seconds: -22), day: 20250309, episode: info)
        reopened.submit(undo)
        let month = try await reopened.report(.month, now: now, calendar: calendar)
        check(month.start == date(2025, 3, 1) && month.dayCount == 10, "month average includes unlistened days")
        near(month.average, 10, "average elapsed per calendar day")
        check(month.totals.ad == 0 && month.totals.intro == 5 && month.totals.outro == 4,
              "reopened SQLite reconciles the exact ad amount and original day")
        let week = try await reopened.report(.week, now: now, calendar: calendar)
        let today = try await reopened.report(.today, now: now, calendar: calendar)
        let year = try await reopened.report(.year, now: now, calendar: calendar)
        check(week.start == march10 && week.totals.elapsed == 50, "week starts on configured weekday")
        check(today.start == march10 && today.totals.elapsed == 50, "Today uses local midnight")
        check(year.start == jan1 && year.totals.elapsed == 107, "year begins January 1")
        let yesterday = try await reopened.report(.today, now: date(2025, 3, 11), calendar: calendar)
        check(yesterday.totals.elapsed == 0 && yesterday.currentStreak == 3, "yesterday keeps the streak active")
        let gap = try await reopened.report(.all, now: date(2025, 3, 12), calendar: calendar)
        check(gap.currentStreak == 0 && gap.longestStreak == 3, "a missed day resets only the current streak")

        let library = try await history(base, alpine: alpine, forest: forest, sea: sea, today: now, yesterday: march9, calendar: calendar)
        let libraryBefore = library.snapshot()
        try await reopened.clear(now: now)
        let cleared = try await PodcastActivityStore(directory: root).report(.all, now: now, calendar: calendar)
        check(cleared.since == now && cleared.totals == .init() && cleared.longestStreak == 0 &&
              cleared.completed == 0 && cleared.topShows.isEmpty, "reset clears all statistics and updates coverage across restart")
        check(library.snapshot().shows == libraryBefore.shows && library.snapshot().progress == libraryBefore.progress &&
              library.snapshot().saved == libraryBefore.saved && library.history == libraryBefore.history,
              "clearing statistics does not touch legacy library or progress")
    }

    private static func history(_ base: URL, alpine: PodcastEntry, forest: PodcastEntry, sea: PodcastEntry,
                                today: Date, yesterday: Date, calendar: Calendar) async throws -> KyroPodcastLibrary {
        let defaults = UserDefaults(suiteName: "kyro.147.library.\(UUID())")!
        var legacy = KyroPodcastLibrary.State()
        legacy.history = [sea]
        defaults.set(try JSONEncoder().encode(legacy), forKey: "kyrox.podcasts.library.v1")
        let library = KyroPodcastLibrary(defaults: defaults, base: base)
        check(library.history == [sea] && library.historyDate(for: sea.id) == nil, "legacy history decodes with unknown dates")
        library.recordStart(alpine, at: yesterday)
        library.recordStart(forest, at: today.addingTimeInterval(-10))
        library.recordStart(alpine, at: today)
        library.mark(alpine, played: true)
        library.checkpoint(forest, position: 325, duration: 800, played: false, publish: true)
        library.toggleSaved(forest)
        await library.flushProgressWrites()
        let reopened = KyroPodcastLibrary(defaults: defaults, base: base)
        check(reopened.history == [alpine, forest, sea] && reopened.historyDate(for: alpine.id) == today,
              "recent playback updates order and date, without duplicate rows across restarts")
        func groups(_ filter: PodcastHistoryFilter) -> [PodcastHistoryFilter.Group] {
            filter.groups(entries: reopened.history, progress: reopened.progress, calendar: calendar, date: reopened.historyDate)
        }
        check(groups(.init()).map(\.entries) == [[alpine, forest], [sea]], "dated and undated grouping preserves recent order")
        check(groups(.init(query: " trail TALK ")).first?.entries == [alpine, forest], "search matches podcast title")
        check(groups(.init(query: "Alpine")).first?.entries == [alpine], "search matches episode title")
        check(groups(.init(showID: "biology")).first?.entries == [sea], "show filter")
        check(groups(.init(status: .completed)).first?.entries == [alpine], "Listened filter uses existing status")
        check(groups(.init(status: .partial)).first?.entries == [forest], "partial filter uses existing resume position")
        check(groups(.init(dates: yesterday..<today)).first?.entries == [forest], "date range is half-open and excludes undated rows")
        reopened.removeHistory(forest.id)
        check(!reopened.history.contains(forest) && reopened.historyDate(for: forest.id) == nil &&
              reopened.saved.contains(forest.id) && reopened.progress[forest.id]?.position == 325 &&
              reopened.retainedEntries.contains(forest), "history removal preserves saved items, progress and retained metadata")
        return reopened
    }

    private static func sourceWiring() throws {
        let root = URL(fileURLWithPath: "iosApp/iosApp/Kyro/Podcasts", isDirectory: true)
        func read(_ name: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent("KyroPodcast\(name).swift"), encoding: .utf8)
        }
        let player = try read("Player")
        check(player.contains("engine.timeControlStatus == .playing") && player.contains("if leftPlayback { self.activityMeter.reset() }"),
              "real AVPlayer buffering/playing state gates the meter")
        check(player.contains("if finished, actual.isFinite { completed?(actual) }") &&
              player.contains("seconds: -credit.seconds"), "failed seek/Undo does not change the skip ledger")
        check(player.contains("let itemDuration = engine.currentItem?.duration.seconds, itemDuration.isFinite") &&
              player.contains("from: outroFrom, to: itemDuration"), "outro savings require a verified item duration")
        check(player.contains("self.flushActivity()\n                    self.journal(\"app_background\"") &&
              player.contains("disposeItem()") && player.contains("activityMeter.discontinuity()"),
              "background and source transitions flush and partition playback")
        let history = try read("History")
        check(history.contains("KyroPodcastEpisodeLink(entry: entry)") && history.contains("playbackButton") &&
              history.contains("KyroPodcastStatusProgress(entry: entry)"), "details, playback action and history progress stay separate")
        let backup = try read("Backup")
        check(!backup.contains("PodcastActivity") && !backup.contains("historyDates"), "portable backup has no activity or history dates")
    }
}
#endif
