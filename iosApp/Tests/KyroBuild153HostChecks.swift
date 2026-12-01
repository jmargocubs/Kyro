import Foundation

// Build 153 host checks. Two executables share this file:
// - KYRO_BUILD153_PODCAST: Discover recommendations (Build 148 sources).
// - KYRO_BUILD153_ALERTS: notification settings logic and widgets.

private var passed = 0
private func check(_ condition: Bool, _ message: String, line: Int = #line) {
    guard condition else { fatalError("FAILED line \(line): \(message)") }
    passed += 1
}

private func source(_ path: String) -> String {
    (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
}

#if KYRO_BUILD153_PODCAST
@main @MainActor
enum KyroBuild153PodcastChecks {
    static func main() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func candidate(_ id: String, _ genre: PodcastCategory, provider: Int64 = 1) -> PodcastRecommendationCandidate {
            .init(id: id, title: "Show \(id)", publisher: "Publisher \(id)", provider: provider,
                  feed: URL(string: "https://example.com/\(id).xml")!, artwork: nil, categories: [genre], latest: now)
        }
        func show(_ id: String, _ categories: [String]?) -> PodcastShow {
            PodcastShow(id: id, feed: URL(string: "https://feeds.example.org/\(id)")!, title: "Mine \(id)", categories: categories)
        }

        // Category normalization: "and" spelling and subcategory-only feeds.
        check(PodcastCategory.from(["Society and Culture"]) == [.society], "and spelled out")
        check(PodcastCategory.from(["Comedy Interviews"]) == [.comedy], "comedy subcategory")
        check(PodcastCategory.from(["Football", "Fantasy Sports"]) == [.sports], "sports subcategories")
        check(PodcastCategory.from(["TV & Film", "Film Reviews"]) == [.tvFilm], "parent and child count once")
        check(PodcastCategory.from(["Daily News"]) == [.news] && PodcastCategory.from(["Unknown Genre"]).isEmpty, "news, unknown")

        // An established library: 19 subscriptions, many saved without categories.
        var shows = (0..<19).map { show("s\($0)", nil) }
        shows[0].categories = ["Comedy"]; shows[1].categories = ["Comedy", "Comedy Interviews"]
        shows[2].categories = ["Sports", "Football"]; shows[3].categories = ["News"]; shows[4].categories = ["Society & Culture"]
        let input = PodcastRecommendationInput(shows: shows, history: [])
        let interests = PodcastRecommendationRanker.interests(input: input, activity: [:], now: now)
        check(Set(interests.prefix(4)) == [.comedy, .sports, .news, .society] && interests.first == .comedy,
              "interests come from local subscriptions, strongest first")
        let pool = [candidate("c1", .comedy), candidate("c2", .comedy), candidate("sp1", .sports),
                    candidate("t1", .technology), candidate("n1", .news)]
        let ranked = PodcastRecommendationRanker.rank(pool, input: input, activity: [:],
                                                      active: [.recommended, .favoriteCategories, .discoverNew],
                                                      dismissed: [], now: now, rotation: 0)
        check(ranked.hasShelves && !(ranked.shelves[.recommended] ?? []).isEmpty, "established library gets recommendations")
        let focused = PodcastRecommendationRanker.rank(pool, input: input, activity: [:], active: [.recommended],
                                                       dismissed: [], now: now, rotation: 0).shelves[.recommended] ?? []
        check(focused.first?.candidate.categories == [.comedy], "the strongest interest leads")
        check(focused.prefix(4).contains { $0.candidate.categories == [.sports] }, "Sports interest surfaces")
        check(focused.last?.candidate.categories == [.technology], "an unrelated genre ranks last")
        let all = ranked.shelves.values.flatMap { $0.map(\.id) }
        check(Set(all).count == all.count, "no duplicates across shelves")
        let subscribed = PodcastRecommendationRanker.rank([candidate("s0", .comedy)] + pool,
            input: .init(shows: [PodcastShow(id: "x", feed: URL(string: "https://example.com/s0.xml")!, title: "Show s0",
                                             publisher: "Publisher s0", categories: ["Comedy"])], history: []),
            activity: [:], active: [.recommended], dismissed: [], now: now)
        check(!(subscribed.shelves[.recommended] ?? []).contains { $0.id == "s0" }, "subscribed shows are excluded")
        let dismissed = PodcastRecommendationRanker.rank(pool, input: input, activity: [:], active: [.recommended],
                                                         dismissed: candidate("c1", .comedy).dismissalKeys, now: now)
        check(!(dismissed.shelves[.recommended] ?? []).contains { $0.id == "c1" }, "dismissals persist in ranking")
        let empty = PodcastRecommendationRanker.rank([], input: input, activity: [:], active: [.recommended, .favoriteCategories],
                                                     dismissed: [], now: now)
        check(!empty.hasShelves && !empty.categories.isEmpty, "no candidates: no shelves, categories still known")

        // Catalogue: preferred genres lead, rotation fills, request stays within Apple's lookup bound.
        let charts = PodcastRecommendationCatalog.charts(preferred: [.comedy, .sports, .news, .history], now: now)
        check(Array(charts.prefix(3)) == [.comedy, .sports, .news] && charts.count == PodcastRecommendationCatalog.maxCharts
              && Set(charts).count == charts.count, "preferred first, bounded, unique")
        check(15 + charts.count * 6 <= PodcastRecommendationCatalog.maxLookupIDs, "lookup stays within 45 IDs")
        check(PodcastRecommendationCatalog.cohort(now: now).count + 1 == PodcastRecommendationCatalog.maxCharts, "rotation size unchanged")

        // A cancelled screen no longer poisons the catalogue.
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let stub = PodcastCharts(fetch: { _ in
            try await Task.sleep(for: .milliseconds(150))
            throw PodcastError.unavailable
        }, directory: nil)
        let catalog = PodcastRecommendationCatalog(charts: stub, directory: folder.appendingPathComponent("Catalog153"), now: { now })
        let abandoned = Task { try await catalog.snapshot(country: "US", allowRefresh: true, preferred: [.comedy]) }
        try await Task.sleep(for: .milliseconds(20))
        abandoned.cancel()
        let shared = try await catalog.snapshot(country: "US", allowRefresh: true, preferred: [.comedy])
        let requests = await stub.requestCount
        check(shared.offline && requests == 1, "the refresh outlives a cancelled caller and is shared")

        // Discover hides empty shelves and never tells an established listener to follow more shows.
        let discover = source("iosApp/iosApp/Kyro/Podcasts/KyroPodcastDiscoverHome.swift")
        check(!discover.contains("Follow shows you enjoy") && !discover.contains("No matches yet"), "misleading empty message removed")
        check(discover.contains("library.shows.isEmpty") && discover.contains("library.history.isEmpty"), "hint only without a library")
        check(discover.contains("recommendationControls.latest(for:") && discover.contains("remember(result"), "shelves stay stable")
        check(discover.contains("await library.restoreAll()") && discover.contains("categorized:"), "categories restored before ranking")
        let library = source("iosApp/iosApp/Kyro/Podcasts/KyroPodcastLibrary.swift")
        check(library.contains("result.show.categories") && library.contains("categoriesRestored"), "cached categories restored")
        let catalogSource = source("iosApp/iosApp/Kyro/Podcasts/KyroPodcastRecommendationCatalog.swift")
        check(!catalogSource.contains("subscription") || catalogSource.contains("never shows"), "catalogue receives only genres")

        // MARK: Library-first Podcasts

        func entry(_ showID: String, _ n: Int) -> PodcastEntry {
            let episode = PodcastEpisode(id: "\(showID):\(n)", showID: showID, guid: nil, title: "E\(n)", summary: "",
                                         media: URL(string: "https://example.com/\(showID)/\(n).mp3")!, published: nil,
                                         duration: 600, artwork: nil, season: nil, number: nil, explicit: false)
            return PodcastEntry(episode, show: show(showID, ["Comedy"]))
        }
        // History is newest first.
        let history = [entry("a", 9), entry("b", 8), entry("a", 7), entry("c", 6), entry("gone", 5), entry("d", 4),
                       entry("e", 3), entry("f", 2), entry("g", 1), entry("h", 0), entry("i", 0)]
        let available: Set<String> = ["a", "b", "c", "d", "e", "f", "g", "h", "i", "never"]
        let recent = PodcastLibraryShelves.recent(history: history, available: available)
        check(recent == ["a", "b", "c", "d", "e", "f", "g", "h"], "recent: newest first, deduplicated, up to eight")
        check(!recent.contains("gone") && !recent.contains("never"), "only listened shows Kyro can open; nothing invented")
        check(PodcastLibraryShelves.recent(history: Array(history.prefix(2)), available: available) == ["a", "b"],
              "fewer than eight: only what was listened")
        let measured = [(id: "c", seconds: 9_000.0), (id: "a", seconds: 3_000.0), (id: "never", seconds: 30.0), (id: "gone", seconds: 99_000.0)]
        let most = PodcastLibraryShelves.mostListened(measured: measured, history: history, available: available)
        check(most.prefix(2) == ["c", "a"], "measured listening time ranks first")
        check(most.count == 5 && !most.contains("never") && !most.contains("gone"), "under a minute or unavailable is excluded")
        check(most[2] == "b", "history fills remaining places, most recent first on ties")
        check(PodcastLibraryShelves.mostListened(measured: [], history: [], available: available).isEmpty,
              "no listening means no Most Listened shows, never arbitrary subscriptions")
        let counts = PodcastLibraryShelves.newCounts([entry("a", 1), entry("a", 2), entry("b", 1)])
        check(counts == ["a": 2, "b": 1], "new-episode counts per show")
        let shelves = source("iosApp/iosApp/Kyro/Podcasts/KyroPodcastLibraryShelves.swift")
        let cell = shelves.components(separatedBy: "struct KyroPodcastRecentShowCell").dropFirst().first?
            .components(separatedBy: "struct KyroPodcastContinueListeningShelf").first ?? ""
        check(cell.contains("Color(hex: \"#30D158\")") && cell.contains(".foregroundStyle(.black)"),
              "one bright-green dot or a numbered badge with dark text")
        check(cell.contains("if newCount > 0") && cell.contains("if newCount > 1") && cell.contains("Circle()"),
              "no mark without new episodes; a dot for one; a count for more")
        check(!cell.contains("KyroModernStyle.crimson") && cell.contains(".frame(height: 52)"),
              "recent cards keep their height and leave crimson branding alone")
        check(shelves.contains("GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)"),
              "two-column grid unchanged")
        let status = source("iosApp/iosApp/Kyro/Podcasts/KyroPodcastEpisodeStatus.swift")
        check(status.contains("static let listenedColor") && !status.contains("#30D158"),
              "completed episodes stay on the quieter listened color")
        check(PodcastLibraryShelves.headline(categories: ["Comedy", "Comedy Interviews"], episodes: 695) == "Comedy · 695 Episodes"
              && PodcastLibraryShelves.headline(categories: nil, episodes: 1) == "1 Episode", "show headline")

        var layout = PodcastLibraryLayout()
        check(layout.visible == [.recent, .mostListened], "default layout")
        layout.move(.mostListened, by: -1); layout.hidden = [.recent]
        check(layout.order == [.mostListened, .recent] && layout.visible == [.mostListened], "reorder and hide")
        let restoredLayout = PodcastLibraryLayout(backup: layout.backupValue)
        check(restoredLayout == layout && !SettingsBackupSafety.isSuspiciousValue(layout.backupValue), "layout backup round-trip")
        check(PodcastLibraryLayout(backup: .record(["order": .string("recent,bogus")])) == nil, "unknown section rejected")
        let tolerant = try JSONDecoder().decode(PodcastLibraryLayout.self, from: Data(#"{"order":["mostListened","mostListened"]}"#.utf8))
        check(tolerant.order == [.mostListened, .recent], "stored order normalized")
        check(!SettingsBackupSafety.isSensitiveName("podcasts.libraryLayout"), "backup id allowed")

        let mine = show("mine", ["Comedy"])
        let relatedPool = [candidate("r1", .comedy), candidate("r2", .news), candidate("r1", .comedy),
                           PodcastRecommendationCandidate(id: "self", title: "Mine mine", publisher: "", provider: nil, feed: mine.feed,
                                                          artwork: nil, categories: [.comedy], latest: nil)]
        let related = PodcastLibraryShelves.related(pool: relatedPool, show: mine, subscribed: [], dismissed: [])
        check(related.map(\.id) == ["r1"], "More Like This: shared genre, unique, never the same show")
        check(PodcastLibraryShelves.related(pool: relatedPool, show: show("x", nil), subscribed: [], dismissed: []).isEmpty,
              "no genre, no tab")

        // Episode artwork from the feed.
        let rss = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd" xmlns:media="http://search.yahoo.com/mrss/" xmlns:podcast="https://podcastindex.org/namespace/1.0">
        <channel><title>Show</title><itunes:image href="https://cdn.example.com/show.jpg"/>
        <item><title>A</title><guid>a</guid><enclosure url="https://cdn.example.com/a.mp3" type="audio/mpeg"/>
          <media:thumbnail url="https://cdn.example.com/a-thumb.jpg"/><itunes:image href="https://cdn.example.com/a.jpg"/></item>
        <item><title>B</title><guid>b</guid><enclosure url="https://cdn.example.com/b.mp3" type="audio/mpeg"/>
          <podcast:images srcset="https://cdn.example.com/b-300.jpg 300w, https://cdn.example.com/b-1500.jpg 1500w"/></item>
        <item><title>C</title><guid>c</guid><enclosure url="https://cdn.example.com/c.mp3" type="audio/mpeg"/>
          <media:group><media:content url="https://cdn.example.com/c.mp4" type="video/mp4"/><media:content url="https://cdn.example.com/c.jpg" medium="image"/></media:group></item>
        <item><title>D</title><guid>d</guid><enclosure url="https://cdn.example.com/d.mp3" type="audio/mpeg"/>
          <media:thumbnail url="javascript:alert(1)"/></item>
        </channel></rss>
        """
        let parsed = try PodcastFeed.parse(Data(rss.utf8), at: URL(string: "https://feeds.example.com/s.xml")!, showID: "s")
        let art = parsed.episodes.map { $0.artwork?.absoluteString }
        check(art == ["https://cdn.example.com/a.jpg", "https://cdn.example.com/b-1500.jpg", "https://cdn.example.com/c.jpg", nil],
              "itunes:image wins, podcast:images largest, media:group image, unsafe scheme ignored")
        let reparsed = try PodcastFeed.parse(Data(rss.utf8), at: URL(string: "https://feeds.example.com/s.xml")!, showID: "s")
        check(parsed.episodes.map(\.id) == reparsed.episodes.map(\.id), "episode IDs are stable")
        check(PodcastFeedCache.notesFormat == 3, "older caches refetch once to pick up episode artwork")

        let cacheDir = folder.appendingPathComponent("Discover154")
        let controls = KyroPodcastRecommendationControls(directory: cacheDir)
        var stored = PodcastRecommendationResult()
        stored.shelves[.recommended] = [PodcastRecommendation(candidate: candidate("kept", .comedy), reason: "Matches your Comedy interests")]
        stored.categories = [.comedy]
        stored.hasSignals = true
        controls.remember(stored, region: "US")
        let reloaded = KyroPodcastRecommendationControls(directory: cacheDir)
        check(reloaded.latest(for: "US")?.shelves[.recommended]?.map(\.candidate.id) == ["kept"], "cold launch hydrates cached shelves")
        check(reloaded.latest(for: "GB") == nil, "another region is not invented")
        let rawCache = try String(contentsOf: cacheDir.appendingPathComponent("Recommendations.json"), encoding: .utf8)
        check(rawCache.contains("kept") && !rawCache.contains("\"history\""), "cache stores the public shelf")
        let discoverHome = source("iosApp/iosApp/Kyro/Podcasts/KyroPodcastDiscoverHome.swift")
        check(discoverHome.contains("allowCatalogueRefresh: false") && discoverHome.contains("latest(for: storefront)")
              && !discoverHome.contains("recommendations = nil"), "shelves are not cleared while a refresh runs")

        print("Build 153 Discover: \(passed) recommendation, catalogue and stability checks passed.")
    }
}
#endif

#if KYRO_BUILD153_ALERTS
@main
enum KyroBuild153AlertChecks {
    static func main() throws {
        let now = Date()
        // Podcasts: All Shows vs Selected Shows, with Build 144 inheritance.
        var prefs = KyroNotificationPreferences()
        check(prefs.podcastNotifies(master: true, show: nil) && !prefs.podcastNotifies(master: true, show: false), "all shows")
        check(!prefs.podcastNotifies(master: false, show: true), "master switch wins")
        prefs.podcastSelectedOnly = true
        check(prefs.podcastNotifies(master: true, show: true) && !prefs.podcastNotifies(master: true, show: nil), "selected shows")
        let decoded = try JSONDecoder().decode(KyroNotificationPreferences.self, from: JSONEncoder().encode(prefs))
        check(decoded.podcastSelectedOnly, "selected mode persists")
        check(try JSONDecoder().decode(KyroNotificationPreferences.self, from: Data("{}".utf8)).podcastSelectedOnly == false,
              "older preferences default to All Shows")
        var restored = KyroNotificationPreferences()
        try KyroNotificationBackup.applyChoices(KyroNotificationBackup.choices(prefs), to: &restored)
        check(restored.podcastSelectedOnly, "selected mode in Settings Backup")

        // Short delivery tags.
        check(KyroAlertCategory.radioReminders.delivery.label == "Scheduled Reminder"
              && KyroAlertCategory.sportsFinal.delivery.label == "Refresh-dependent"
              && KyroAlertDelivery.remote.label == "Remote Push", "delivery labels")
        check(KyroAlertCategory.allCases.allSatisfy { $0.detail.count <= 64 }, "short descriptions")

        // Station names in notifications: title is the cleaned name, body carries the source.
        let station = KyroReminder(id: "R", kind: .station, title: "Classic Christmas", subtitle: "Music Choice", start: nil, end: nil,
                                   leadMinutes: 0, providerID: nil, channelID: nil, gameID: nil, league: nil, stationID: "st",
                                   minuteOfDay: 600, repeatRule: .daily, weekday: nil, created: now)
        var radio = KyroNotificationPreferences(); radio.set(.radioReminders, true)
        let plan = KyroReminderPlanner.plan(reminders: [station], games: [], preferences: radio, now: now,
                                            calendar: .current, format: { _ in "" })
        check(plan.first?.title == "Classic Christmas" && plan.first?.body.hasPrefix("Music Choice · ") == true
              && plan.first?.route == .station("R"), "cleaned station title and source")

        // Live TV › Add Reminder route.
        check(KyroAlertRoute(KyroAlertRoute.guide.url) == .guide, "guide route round-trip")
        check(KyroAlertRoute(URL(string: "kyro://alert/v1/guide/play")!) == nil, "guide route is open-only")

        // Widgets: eight kinds, launchers, routes.
        check(KyroWidgetKind.allCases.count == 8 && KyroWidgetKind.podcastLauncher.isLauncher && KyroWidgetKind.radio.isLauncher
              && !KyroWidgetKind.continueListening.isLauncher, "eight widget kinds, two launchers")
        for section in KyroWidgetPodcastSection.allCases {
            check(KyroWidgetRoute(KyroWidgetRoute.podcasts(section).url) == .podcasts(section), "podcast route \(section)")
        }
        for bad in ["kyro://widget/v1/podcasts/play", "kyro://widget/v1/podcasts/discover?autoplay=1",
                    "kyro://widget/v1/podcasts/Discover"] {
            check(KyroWidgetRoute(URL(string: bad)!) == nil, "rejects \(bad)")
        }
        for kind in KyroWidgetKind.allCases { check(KyroWidgetRoute(KyroWidgetRoute.open(kind).url) == .open(kind), "open \(kind)") }

        // Widget diagnosis.
        let status = { (s: KyroWidgetStatus.Sharing) in KyroWidgetStatus(sharing: s, date: now) }
        typealias D = KyroWidgetDiagnosis
        check(D.resolve(containerAvailable: false, status: nil, snapshotDate: nil, readable: false, now: now) == .containerUnavailable, "no group")
        check(D.resolve(containerAvailable: true, status: status(.off), snapshotDate: nil, readable: false, now: now) == .sharingOff, "off")
        check(D.resolve(containerAvailable: true, status: status(.needsProfile), snapshotDate: nil, readable: false, now: now) == .needsProfile, "profile")
        check(D.resolve(containerAvailable: true, status: status(.on), snapshotDate: nil, readable: false, now: now) == .waiting, "waiting")
        check(D.resolve(containerAvailable: true, status: nil, snapshotDate: nil, readable: false, now: now) == .waiting, "no status yet")
        check(D.resolve(containerAvailable: true, status: status(.on), snapshotDate: now.addingTimeInterval(-KyroWidgetSnapshot.life),
                        readable: false, now: now) == .stale, "stale")
        check(D.resolve(containerAvailable: true, status: status(.on), snapshotDate: now, readable: true, now: now) == .ready, "ready")
        check(D.allMessages.allSatisfy { !$0.contains("://") && $0.count <= 24 }, "short labels, no addresses")
        check(D.containerUnavailable.label == "Sharing Unavailable" && D.containerUnavailable.opensSettings
              && D.containerUnavailable.actionTitle == "Widget Settings", "missing group opens settings")
        check(D.sharingOff.label == "Sharing Disabled" && D.sharingOff.opensSettings, "sharing off")
        check(D.needsProfile.label == "Sign In Required" && !D.needsProfile.opensSettings
              && D.needsProfile.actionTitle == "Open Kyro", "profile opens Kyro")
        check(D.waiting.label == "Waiting for Data" && D.stale.label == "Data Out of Date", "waiting and stale labels")
        check(KyroWidgetRoute(KyroWidgetRoute.settings.url) == .settings, "settings route")
        check(KyroWidgetRoute(URL(string: "kyro://widget/v1/settings/play")!) == nil, "settings route is exact")
        let remap = "group.AB.com.cubbiestream.kyro"
        let profile = Data("""
        <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>Entitlements</key><dict>\
        <key>com.apple.security.application-groups</key><array><string>group.com.other.app</string><string>\(remap)</string></array>\
        </dict></dict></plist>
        """.utf8)
        check(KyroWidgetContainer.groups(inProvisioningProfile: profile) == [remap], "foreign groups are ignored")
        check(KyroWidgetContainer.candidateGroups(profile: [remap], signature: nil) == [KyroWidgetContainer.canonical, remap],
              "an unknown signature may use the profile's Kyro group")
        check(KyroWidgetContainer.candidateGroups(profile: [remap], signature: []) == [KyroWidgetContainer.canonical],
              "a signature without a group does not borrow one")
        check(KyroWidgetContainer.candidateGroups(profile: [remap], signature: [remap]) == [KyroWidgetContainer.canonical, remap],
              "app and extension follow the signed group")
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>com.apple.security.application-groups</key><array><string>\(remap)</string></array></dict></plist>
        """
        let executable = signedExecutable(Data(xml.utf8))
        let blob = KyroWidgetContainer.entitlementsBlob(inExecutable: executable)
        check(blob != nil && KyroWidgetContainer.groups(inEntitlementsBlob: blob!) == [remap], "entitlements blob round-trip")
        check(KyroWidgetContainer.entitlementsBlob(inExecutable: Data([0, 1, 2, 3])) == nil, "unsigned bytes have no entitlement")
        let widgetView = source("iosApp/KyroWidgets/KyroWidgets.swift")
        check(widgetView.contains("No Recent Activity") && widgetView.contains("diagnosis.label")
              && !widgetView.contains("Shared widget storage"), "empty states stay short")
        check(widgetView.contains("kind != .podcastLauncher") && widgetView.contains("kind == .radio || kind == .podcastLauncher"),
              "launchers do not depend on the shared container")
        let project = source("iosApp/project.yml")
        check(project.components(separatedBy: "CURRENT_PROJECT_VERSION: 161").count == 5, "four iOS products are Build 161")
        check(project.components(separatedBy: "MARKETING_VERSION: \"1.0.161\"").count == 5, "version 1.0.161")

        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try status(.needsProfile).write(to: folder)
        check(KyroWidgetStatus.read(from: folder)?.sharing == .needsProfile, "status round-trip")
        let raw = try String(contentsOf: KyroWidgetStatus.url(in: folder), encoding: .utf8)
        check(!raw.contains("title") && raw.count < 200, "status holds no personal data")
        var snapshot = KyroWidgetSnapshot(date: now.addingTimeInterval(-KyroWidgetSnapshot.life - 10))
        snapshot.releaseCount = 3
        try snapshot.write(to: folder)
        check(KyroWidgetSnapshot.read(from: folder, now: now) == nil
              && KyroWidgetSnapshot.storedDate(in: folder).map { abs($0.timeIntervalSince(snapshot.date)) < 1 } == true,
              "expired snapshot is unreadable but dated")

        // Source contracts: navigation and widget privacy.
        let settings = source("iosApp/iosApp/Kyro/Notifications/KyroNotificationSettingsView.swift")
        let hub = source("iosApp/iosApp/Kyro/Podcasts/KyroPodcastSettingsHub.swift")
        check(!settings.contains("NavigationLink(value:") && !settings.contains("navigationDestination(for:"), "notifications push views")
        check(!hub.contains("NavigationLink(value:") && !hub.contains("navigationDestination(for:"), "podcast settings push views")
        check(settings.contains("KyroTeamPicker") && settings.contains("Add Team") && settings.contains("searchable"), "My Teams")
        check(settings.contains("KyroPodcastShowPicker") && settings.contains("Selected Shows"), "show selection")
        check(!settings.contains("Score Updates\", value") && settings.contains("isn't available") || settings.contains("aren't available"),
              "no live-score switch")
        let widget = source("iosApp/KyroWidgets/KyroWidgets.swift")
        check(widget.contains("KyroAudioWidget(kind: .podcastLauncher)") && widget.contains("kind != .podcastLauncher"),
              "launcher registered and never reads the snapshot")
        check(widget.contains("home && kind != .radio") && widget.contains(".privacySensitive()") && !widget.contains("URLSession"),
              "Build 149 privacy contracts kept")
        let root = source("iosApp/iosApp/ContentView.swift")
        check(root.contains("case .podcasts(let section):") && root.contains("case .podcastLauncher:")
              && root.contains("if case .podcasts = route { pendingDeepLink = url }"), "launcher routing waits for sign-in")
        let publisher = source("iosApp/iosApp/Kyro/Widgets/KyroWidgetPublisher.swift")
        check(publisher.contains("KyroStationNames.title(station)") && publisher.contains("func refreshNow()"), "widget names and refresh")

        print("Build 153 alerts and widgets: \(passed) checks passed.")
    }
}

private func signedExecutable(_ xml: Data) -> Data {
    func le(_ value: UInt32) -> [UInt8] {
        [UInt8(value & 0xff), UInt8((value >> 8) & 0xff), UInt8((value >> 16) & 0xff), UInt8(value >> 24)]
    }
    func be(_ value: UInt32) -> [UInt8] {
        [UInt8(value >> 24), UInt8((value >> 16) & 0xff), UInt8((value >> 8) & 0xff), UInt8(value & 0xff)]
    }
    let blobLength = UInt32(8 + xml.count)
    let superLength = 20 + blobLength
    var data = Data()
    data.append(contentsOf: le(0xFEEDFACF) + le(0x0100000C) + le(0) + le(2) + le(1) + le(16) + le(0) + le(0))
    data.append(contentsOf: le(0x1D) + le(16) + le(48) + le(superLength))
    data.append(contentsOf: be(0xFADE0CC0) + be(superLength) + be(1) + be(5) + be(20))
    data.append(contentsOf: be(0xFADE7171) + be(blobLength))
    data.append(xml)
    return data
}

extension KyroWidgetDiagnosis {
    static var allMessages: [String] {
        let all: [KyroWidgetDiagnosis] = [.containerUnavailable, .sharingOff, .needsProfile, .waiting, .stale]
        return all.map(\.message)
    }
}
#endif
