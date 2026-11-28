#if KYRO_PODCAST_HOST_TESTS
import Foundation

/// Build 144: autoplay selection, per-show inheritance, automation settings,
/// download planning, notification deduplication, Discover arrangement,
/// backup and migration safety, and the player and system contracts.
@main @MainActor
enum KyroBuild144HostChecks {
    private static var count = 0
    private static func check(_ valid: Bool, _ message: String) {
        precondition(valid, message)
        count += 1
    }

    static func main() throws {
        sameShow()
        subscriptions()
        overridesAndRepeats()
        longRun()
        try settingsAndStore()
        planner()
        try backup()
        try contracts()
        print("Build 144: \(count) autoplay, automation, backup and lifecycle checks passed.")
    }

    // MARK: Fixtures

    static let now = Date(timeIntervalSince1970: 2_000_000_000)

    static func show(_ name: String) -> PodcastShow {
        let feed = URL(string: "https://feeds.example.com/\(name).xml")!
        return PodcastShow(id: PodcastAddress.fingerprint(feed.absoluteString), feed: feed, title: name, portableFeed: feed)
    }

    /// Newest first, days ago from `now`; nil = no date.
    static func episodes(_ show: PodcastShow, _ ages: [Double?], media: [Int: String] = [:]) -> [PodcastEpisode] {
        ages.enumerated().map { index, age in
            PodcastEpisode(id: show.id + ":" + PodcastAddress.fingerprint("\(show.title)-\(index)"), showID: show.id, guid: "\(index)",
                           title: "\(show.title) \(index)", summary: "",
                           media: URL(string: media[index] ?? "https://cdn.example.com/\(show.title)/\(index).mp3")!,
                           published: age.map { now.addingTimeInterval(-$0 * 86_400) }, duration: 600, artwork: nil,
                           season: nil, number: nil, explicit: false, chaptersURL: nil)
        }
    }

    static func engine(_ shows: [PodcastShow], _ lists: [String: [PodcastEpisode]], progress: [String: PodcastProgress] = [:],
                       excluded: Set<String> = [], settings: PodcastAutoplaySettings = .init(),
                       prefs: [String: PodcastShowPreferences] = [:]) -> PodcastAutoplayEngine {
        PodcastAutoplayEngine(shows: shows, episodes: lists, progress: progress, excluded: excluded, settings: settings,
                              showPreferences: prefs, now: now, seed: 42)
    }

    static func entry(_ episode: PodcastEpisode, _ show: PodcastShow) -> PodcastEntry { PodcastEntry(episode, show: show) }
    static let played = PodcastProgress(position: 600, duration: 600, played: true)

    // MARK: Same show

    private static func sameShow() {
        let a = show("A")
        let list = episodes(a, [1, 2, 3, 4, nil])
        var settings = PodcastAutoplaySettings()
        check(settings.mode == .newer && settings.fallback == .newestSubscriptions && settings.windowDays == 14 && settings.skipCompleted,
              "defaults: Newer Episodes, then Newest From Subscriptions, 14 days, skip completed")
        let e = engine([a], [a.id: list])
        check(e.next(after: entry(list[2], a)) == .init(entry: entry(list[1], a), reason: .newer), "newer picks the next newer episode")
        settings.mode = .older
        let older = engine([a], [a.id: list], settings: settings)
        check(older.next(after: entry(list[1], a))?.entry.id == list[2].id, "older picks the next older episode")
        check(older.next(after: entry(list[3], a))?.entry.id == list[4].id, "an undated episode sorts oldest and stays reachable")
        let skip = engine([a], [a.id: list], progress: [list[1].id: played])
        check(skip.next(after: entry(list[2], a))?.entry.id == list[0].id, "completed episodes are skipped")
        var keep = PodcastAutoplaySettings()
        keep.skipCompleted = false
        check(engine([a], [a.id: list], progress: [list[1].id: played], settings: keep).next(after: entry(list[2], a))?.entry.id
              == list[1].id, "completed episodes play when skipping is off")
        // Duplicate items (same enclosure, new GUID) are one episode.
        let dup = episodes(a, [1, 1.5, 2], media: [1: "https://cdn.example.com/A/2.mp3"])
        check(engine([a], [a.id: dup]).next(after: entry(dup[2], a))?.entry.id == dup[0].id, "duplicate enclosures are skipped")
        // Exhausted same show: newest is current; fallback newest from subscriptions.
        let b = show("B")
        let other = episodes(b, [0.5, 20])
        let exhausted = engine([a, b], [a.id: list, b.id: other])
        check(exhausted.next(after: entry(list[0], a)) == .init(entry: entry(other[0], b), reason: .newest),
              "same-show exhaustion falls back to the newest from subscriptions")
        var stop = PodcastAutoplaySettings()
        stop.fallback = .stop
        check(engine([a, b], [a.id: list, b.id: other], settings: stop).next(after: entry(list[0], a)) == nil, "fallback Stop ends playback")
        var shuffle = PodcastAutoplaySettings()
        shuffle.fallback = .shuffleSubscriptions
        check(engine([a, b], [a.id: list, b.id: other], settings: shuffle).next(after: entry(list[0], a))?.reason == .shuffle,
              "fallback can shuffle")
        // An episode not in the cached feed (a preview) uses the fallback.
        let stranger = episodes(show("Z"), [0.1])[0]
        check(exhausted.next(after: entry(stranger, show("Z")))?.entry.id == other[0].id, "unknown shows fall back safely")
    }

    // MARK: Subscriptions

    private static func subscriptions() {
        let a = show("A"), b = show("B"), c = show("C")
        let la = episodes(a, [1, 40]), lb = episodes(b, [3.5, 13.9, 15]), lc = episodes(c, [0.2, nil])
        var settings = PodcastAutoplaySettings()
        settings.mode = .newestSubscriptions
        let e = engine([a, b, c], [a.id: la, b.id: lb, c.id: lc], settings: settings)
        check(e.next(after: entry(la[0], a))?.entry.id == lc[0].id, "newest picks the most recent eligible release")
        let windowed = engine([a, b, c], [a.id: la, b.id: lb, c.id: lc], progress: [lc[0].id: played], settings: settings)
        check(windowed.next(after: entry(la[0], a))?.entry.id == lb[0].id, "played releases are skipped")
        settings.windowDays = 3
        let narrow = engine([a, b], [a.id: la, b.id: lb], settings: settings)
        check(narrow.next(after: entry(la[0], a)) == nil, "nothing inside the release window stops playback")
        settings.windowDays = 14
        settings.mode = .shuffleSubscriptions
        let shuffled = engine([a, b, c], [a.id: la, b.id: lb, c.id: lc], settings: settings)
        let pick = shuffled.next(after: entry(la[0], a))
        check(pick?.reason == .shuffle && pick?.entry.episode.showID != a.id, "shuffle picks another followed show")
        check(shuffled.next(after: entry(la[0], a)) == pick, "shuffle is stable, so Up Next predictions match playback")
        let pool = Set([lb[0].id, lb[1].id, lc[0].id])
        check(pick.map { pool.contains($0.entry.id) } == true, "shuffle stays inside the window and skips undated episodes")
        check(engine([a], [a.id: la], settings: settings).next(after: entry(la[0], a)) == nil, "shuffle with no other show stops")
        var excluded = PodcastShowPreferences()
        excluded.includeInSubscriptionAutoplay = false
        settings.mode = .newestSubscriptions
        let optedOut = engine([a, b, c], [a.id: la, b.id: lb, c.id: lc], settings: settings, prefs: [c.id: excluded])
        check(optedOut.next(after: entry(la[0], a))?.entry.id == lb[0].id, "shows can opt out of subscription autoplay")
        let future = episodes(b, [-3])
        check(engine([a, b], [a.id: la, b.id: future], settings: settings).next(after: entry(la[0], a)) == nil,
              "far-future dates are ignored")
    }

    private static func overridesAndRepeats() {
        let a = show("A"), b = show("B")
        let la = episodes(a, [1, 2, 3]), lb = episodes(b, [0.5])
        var prefs = PodcastShowPreferences()
        prefs.autoplayMode = .older
        let e = engine([a, b], [a.id: la, b.id: lb], prefs: [a.id: prefs])
        check(e.next(after: entry(la[1], a))?.entry.id == la[2].id, "a show's own mode wins over the global mode")
        prefs.autoplayFallback = .stop
        check(engine([a, b], [a.id: la, b.id: lb], prefs: [a.id: prefs]).next(after: entry(la[2], a)) == nil, "a show's fallback wins")
        prefs = .init(); prefs.autoplayMode = .off
        check(engine([a, b], [a.id: la, b.id: lb], prefs: [a.id: prefs]).next(after: entry(la[1], a)) == nil, "Off for one show")
        var off = PodcastAutoplaySettings(); off.mode = .off
        check(engine([a, b], [a.id: la, b.id: lb], settings: off).next(after: entry(la[1], a)) == nil, "global Off")
        // Manual queue and history are excluded; predictions never repeat.
        let queued = engine([a, b], [a.id: la, b.id: lb], excluded: [la[0].id])
        check(queued.next(after: entry(la[1], a))?.entry.id == lb[0].id, "queued episodes are never also autoplayed")
        let upcoming = engine([a, b], [a.id: la, b.id: lb]).upcoming(after: entry(la[2], a), count: 5)
        check(upcoming.map(\.entry.id) == [la[1].id, la[0].id, lb[0].id], "predictions chain from each pick and stop when exhausted")
        check(Set(upcoming.map(\.entry.id)).count == upcoming.count && !upcoming.contains { $0.entry.id == la[2].id }, "no repeats")
    }

    /// Simulates many consecutive endings with the player's rules: the
    /// finished episode and each pick join history; it must end, never loop.
    private static func longRun() {
        let shows = (0..<4).map { show("S\($0)") }
        var lists: [String: [PodcastEpisode]] = [:]
        for (i, show) in shows.enumerated() { lists[show.id] = episodes(show, (0..<6).map { Double($0 + i) * 0.7 }) }
        for mode in [PodcastAutoplayMode.newer, .older, .newestSubscriptions, .shuffleSubscriptions] {
            var settings = PodcastAutoplaySettings()
            settings.mode = mode
            settings.skipCompleted = false
            var history = Set<String>()
            var current = entry(lists[shows[0].id]![3], shows[0])
            var played = [current.id]
            for _ in 0..<200 {
                history.insert(current.id)
                guard let next = engine(shows, lists, excluded: history, settings: settings).next(after: current) else { break }
                current = next.entry
                played.append(current.id)
            }
            check(Set(played).count == played.count, "\(mode.rawValue): no episode repeats")
            check(played.count < 200, "\(mode.rawValue): autoplay stops when nothing eligible remains")
        }
    }

    // MARK: Settings and store

    private static func settingsAndStore() throws {
        let decoded = try JSONDecoder().decode(PodcastAutoplaySettings.self, from: Data(#"{"mode":"bogus","windowDays":9}"#.utf8))
        check(decoded.mode == .newer && decoded.windowDays == 14 && decoded.skipCompleted, "unknown values fall back to defaults")
        let arrangement = try JSONDecoder().decode(PodcastDiscoverArrangement.self,
            from: Data(#"{"order":["latest","latest","future"],"hidden":["trending","nope"]}"#.utf8))
        check(arrangement.order.first == .latest && arrangement.order.count == PodcastDiscoverSection.allCases.count
              && arrangement.hidden == [.trending] && !arrangement.visible.contains(.trending), "Discover order normalizes; hidden stays hidden")
        var prefs = PodcastShowPreferences()
        prefs.speed = 7; prefs.back = 13; prefs.sort = "Random"; prefs.keepDownloads = 4
        check(prefs.normalized.isDefault, "invalid show values inherit")

        let defaults = UserDefaults(suiteName: "kyro.144.store.\(UUID())")!
        let store = KyroPodcastAutomation(defaults: defaults, seed: 1)
        store.updateAutoplay { $0.mode = .older }
        store.setAutoplay(on: false)
        check(store.autoplay.mode == .off && !store.isAutoplayOn, "autoplay off")
        store.setAutoplay(on: true)
        check(store.autoplay.mode == .older, "turning autoplay on restores the last mode")
        store.updateShow("show") { $0.speed = 1.5; $0.autoDownload = true }
        check(store.preferences(for: "show").speed == 1.5 && store.autoDownload(for: "show") && !store.autoDownload(for: "other"),
              "per-show values override, others inherit")
        store.updateAutomation({ $0.notifications = true }, now: now)
        check(store.automation.notificationsSince == now && store.notifies(for: "other"), "enabling notifications records when")
        store.updateAutomation({ $0.keepPerShow = 7 })
        check(store.automation.keepPerShow == 3, "invalid keep counts are rejected")
        check(store.claimNotifications(["e1", "e2"]) == ["e1", "e2"] && store.claimNotifications(["e2", "e3"]) == ["e3"],
              "notifications are never repeated")
        store.refreshStarted(now: now)
        store.refreshFinished(attempted: 4, failures: ["x": "Timed out"], now: now)
        check(store.refresh.lastSuccess == now && store.refresh.failures.count == 1 && !store.refresh.running, "refresh status")
        store.refreshFinished(attempted: 1, failures: ["x": "Timed out"], now: now.addingTimeInterval(60))
        check(store.refresh.lastSuccess == now, "an all-failed refresh keeps the last success time")
        store.updateDiscover { $0.hidden.insert(.networks) }
        let reloaded = KyroPodcastAutomation(defaults: defaults, seed: 1)
        check(reloaded.autoplay.mode == .older && reloaded.preferences(for: "show").speed == 1.5
              && !reloaded.discover.isVisible(.networks) && reloaded.claimNotifications(["e1"]).isEmpty, "everything persists")
        store.resetShow("show")
        store.resetDiscover()
        check(store.preferences(for: "show").isDefault && store.discover == .standard, "reset to defaults")
        store.noteAutoplayed("h"); store.dismissSuggestion("d")
        let e = store.engine(shows: [], episodes: [:], progress: [:], queue: ["q"])
        check(e.excluded == ["h", "d", "q"], "history, skipped suggestions and the queue are excluded")
        defaults.set(Data("{\"autoplay\":5}".utf8), forKey: KyroPodcastAutomation.key)
        check(KyroPodcastAutomation(defaults: defaults).autoplay == PodcastAutoplaySettings(), "corrupt storage falls back to defaults")
        // Notes format: older caches are no longer fresh, so they refetch once.
        let show = show("N")
        let old = PodcastFeedCache(address: show.feed, fetched: now, etag: "x", modified: nil, show: show, episodes: [])
        var current = old
        current.notesFormat = PodcastFeedCache.notesFormat
        check(old.isFresh(for: show.feed, maxAge: 3_600, now: now) && !old.isUsable(for: show.feed, maxAge: 3_600, now: now)
              && current.isUsable(for: show.feed, maxAge: 3_600, now: now),
              "pre-Build 144 caches stay fresh by age but refetch once to adopt formatted notes")
        let legacy = try JSONDecoder().decode(PodcastFeedCache.self, from: JSONEncoder().encode(old))
        check(legacy.notesFormat == nil && legacy.show.id == show.id, "old cache files still decode")
    }

    // MARK: Downloads

    private static func planner() {
        let a = show("A")
        let list = episodes(a, [0.1, 1, 2, 3, 4]).map { entry($0, a) }
        let plan = PodcastDownloadPlanner.toDownload(list, keep: 3, downloaded: { $0.id == list[1].id }, busy: { $0.id == list[2].id })
        check(plan.map(\.id) == [list[0].id], "downloads the newest, skipping downloaded and in-progress episodes")
        let automatic = Set(list.map(\.id))
        let remove = PodcastDownloadPlanner.toRemove(list, keep: 1, automatic: automatic.subtracting([list[4].id]),
                                                     saved: [list[3].id], playing: list[0].id, played: { $0.id == list[1].id })
        check(remove.map(\.id) == [list[1].id, list[2].id],
              "removes played and over-limit automatic downloads; never saved, playing or manual ones")
    }

    // MARK: Backup

    private static func backup() throws {
        var autoplay = PodcastAutoplaySettings()
        autoplay.mode = .shuffleSubscriptions; autoplay.fallback = .stop; autoplay.windowDays = 30; autoplay.skipCompleted = false
        let autoplayValue = KyroPodcastAutomationBackup.autoplayValue(autoplay)
        check(KyroPodcastAutomationBackup.autoplay(autoplayValue).map(KyroPodcastAutomationBackup.autoplayValue) == autoplayValue,
              "autoplay round-trips")
        check(KyroPodcastAutomationBackup.autoplay(.record(["mode": .string("x"), "fallback": .string("stop"), "window": .int(30),
                                                            "skip": .bool(true)])) == nil, "unknown autoplay modes are rejected")
        var automation = PodcastAutomationSettings()
        automation.autoDownload = true; automation.storageLimitMB = 5_120; automation.notifications = true
        automation.notificationsSince = now
        let automationValue = KyroPodcastAutomationBackup.automationValue(automation)
        check(KyroPodcastAutomationBackup.automationSettings(automationValue).map(KyroPodcastAutomationBackup.automationValue)
              == automationValue, "automation round-trips")
        var arrangement = PodcastDiscoverArrangement()
        arrangement.order.swapAt(0, 3); arrangement.hidden = [.trending, .networks]
        let layout = KyroPodcastAutomationBackup.arrangementValue(arrangement)
        check(KyroPodcastAutomationBackup.arrangement(layout) == arrangement, "Discover layout round-trips")
        check(KyroPodcastAutomationBackup.arrangement(.array([.string("featured")])) == nil, "partial layouts are rejected")

        let a = show("A"), privateShow = PodcastShow(id: "private-id", feed: URL(string: "https://example.com/p?token=1")!, title: "P")
        var prefs = PodcastShowPreferences()
        prefs.autoplayMode = .older; prefs.speed = 1.25; prefs.notify = true; prefs.keepDownloads = 5; prefs.sort = "Oldest"
        let value = KyroPodcastAutomationBackup.showValue([a.id: prefs, privateShow.id: prefs], shows: [a, privateShow])
        guard case .array(let rows) = value else { check(false, "array"); return }
        check(rows.count == 1, "private feeds' preferences stay on the device")
        let parsed = KyroPodcastAutomationBackup.showRows(value)
        check(parsed?.first?.0 == KyroPodcastDiscoveryBackup.identity(a) && parsed?.first?.1 == prefs, "show preferences round-trip")
        check(KyroPodcastAutomationBackup.showRows(.array([.string("bad|older|||||||||")])) == nil, "malformed rows are rejected")

        // The whole set passes the codec's safety limits and older readers.
        let app = SettingsBackupAppInfo(version: "1.0.144", build: "144", platform: "iOS", idiom: "phone")
        let data = try SettingsBackupCodec.encode(values: [
            (id: "podcasts.autoplay", group: .podcasts, value: autoplayValue),
            (id: "podcasts.automation", group: .podcasts, value: automationValue),
            (id: "podcasts.discoverLayout", group: .podcasts, value: layout),
            (id: "podcasts.showPreferences", group: .podcasts, value: value)
        ], app: app, now: now)
        let text = String(decoding: data, as: UTF8.self)
        check(!text.contains("token") && !text.contains("example.com") && !text.contains(".mp3"),
              "no addresses, credentials or audio in the backup")
        check((try? SettingsBackupCodec.decode(data)) != nil, "the codec accepts the new settings")
    }

    // MARK: Contracts

    private static func source(_ path: String) throws -> String {
        try String(contentsOfFile: "iosApp/iosApp/" + path, encoding: .utf8)
    }

    private static func contracts() throws {
        let player = try source("Kyro/Podcasts/KyroPodcastPlayer.swift")
        let ended = player.components(separatedBy: "private func ended(outroFrom:").dropFirst().first ?? ""
        func position(_ text: String, in body: String) -> Int { body.range(of: text).map { body.distance(from: body.startIndex, to: $0.lowerBound) } ?? -1 }
        check(position("save(publish: true)", in: ended) < position("sleep.shouldPause", in: ended)
              && position("sleep.shouldPause", in: ended) < position("advance(after: current", in: ended),
              "an ending saves completion, then honors the sleep timer, then advances")
        let advance = player.components(separatedBy: "private func advance(after").last ?? ""
        check(position("library.nextInQueue()", in: advance) >= 0
              && position("library.nextInQueue()", in: advance) < position("KyroPodcastAutoplayController.next", in: advance),
              "Up Next always plays before autoplay")
        check(!advance.contains("refresh(") && !advance.contains("PodcastFeedService"), "advancing never fetches feeds")
        let stop = player.components(separatedBy: "func stop()").last?.components(separatedBy: "func seek(").first ?? ""
        check(stop.contains("current = nil") && !stop.contains("advance("), "an explicit stop never starts another episode")
        check(ended.contains("guard let current, hasSession, !didReachEnd, !clock.seeking else { return }")
              && player.contains("static let maxAutomaticFailures = 3")
              && player.contains("startedAutomatically, hasSession"), "yielded or stopped sessions never advance; recovery is bounded")
        check(player.contains("var effectiveSpeed: Double { showPreferences.speed ?? library.preferences.speed }"),
              "playback speed inherits per show")

        let plist = try source("Info.plist")
        let delegate = try source("Notifications/SiloAppDelegate+Push.swift")
        check(plist.contains("com.cubbiestream.kyro.podcasts-refresh") && delegate.contains("KyroPodcastBackgroundRefresh.register()"),
              "background refresh is permitted and registered at launch")
        check(delegate.contains("KyroPodcastNotifications.handleTap(userInfo)"), "notification taps open the episode")
        let service = try source("Kyro/Podcasts/KyroPodcastAutomationService.swift")
        // Build 145: the notification toggle moved to the unified Podcast Settings.
        let views = try source("Kyro/Podcasts/KyroPodcastSettingsHub.swift")
        check(service.components(separatedBy: "requestAuthorization").count == 2
              && views.contains("await KyroPodcastNotifications.requestPermission()"), "permission is asked only when enabling")
        check(service.contains("if let task { await task.value; return }"), "refreshes are coalesced")
        let library = try source("Kyro/Podcasts/KyroPodcastLibrary.swift")
        check(library.contains(".prefix(8)") && library.contains("by: 3"), "automatic refresh stays in small bounded batches")

        let browser = try source("Kyro/Podcasts/KyroPodcastBrowser.swift")
        let actions = browser.components(separatedBy: "private var actions: some View").last?.components(separatedBy: "\n    }\n").first ?? ""
        check(!actions.contains("magnifyingglass") && actions.contains("showSettings = true"),  // Build 145: Customize Discover lives in Podcast Settings
              "one podcast search (Discover's field); the header keeps settings only")
        check(browser.contains("case discover = \"Discover\", library = \"Library\", upNext = \"Up Next\""), "three sections unchanged")
        let discover = try source("Kyro/Podcasts/KyroPodcastDiscoverHome.swift")
        check(discover.contains("ForEach(automation.discover.visible)") && discover.contains("if needsTopChart { await charts.loadTop() }"),
              "hidden Discover sections are never built or loaded")
        let listening = try source("Kyro/Podcasts/KyroPodcastListening.swift")
        check(listening.contains("KyroPodcastAutoplayComingUp()"), "Up Next shows Autoplay — Coming Up")
        let radio = try source("Kyro/Radio/KyroRadioPlayer.swift")
        check(!radio.contains("Autoplay"), "Radio playback is untouched")
    }
}
#endif
