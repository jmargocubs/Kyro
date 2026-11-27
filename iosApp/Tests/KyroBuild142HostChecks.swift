#if KYRO_PODCAST_HOST_TESTS
import Foundation

/// Build 142: podcast discovery sources, networks, collections, region, Up Next,
/// playlists, smart filters, new-episode marks and Settings Backup.
/// `--live` adds bounded requests to Apple's public endpoints.
@main @MainActor
enum KyroBuild142HostChecks {
    private static var count = 0
    private static func check(_ valid: Bool, _ message: String) {
        precondition(valid, message)
        count += 1
    }

    static func main() async throws {
        try decoders()
        try await caching()
        region()
        queue()
        playlists()
        filters()
        newEpisodes()
        try backup()
        print("Build 142: \(count) discovery, network, region, queue, playlist and backup checks passed.")
        if CommandLine.arguments.contains("--live") { try await live() }
    }

    private static func hex(_ seed: String) -> String { PodcastAddress.fingerprint(seed) }

    // MARK: Decoders

    private static func decoders() throws {
        let episodes = try PodcastAppleChart.decodeEpisodes(Data("""
        {"feed":{"title":"Trending Episodes","results":[
        {"artistName":"NPR","id":"1000804368135","name":"Morning news","kind":"podcast-episodes",
         "artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/a.png/100x100bb.png","genres":[{"name":"Daily News"}],
         "url":"https://podcasts.apple.com/us/podcast/morning/id1222114325?i=1000804368135"},
        {"artistName":"Dup","id":"1000804368135","name":"Duplicate","url":"https://podcasts.apple.com/us/podcast/x/id1?i=1000804368135"},
        {"artistName":"Bad","id":"9","name":"Elsewhere","url":"https://example.com/podcast/id5?i=9"},
        {"artistName":"No episode","id":"8","name":"Show only","url":"https://podcasts.apple.com/us/podcast/x/id5"}]}}
        """.utf8))
        check(episodes.count == 1 && episodes[0].showID == "1222114325" && episodes[0].episodeID == "1000804368135",
              "trending episodes take show and episode IDs from Apple links only, without duplicates")
        check(episodes[0].artwork?.absoluteString.hasSuffix("/600x600bb.jpg") == true && episodes[0].opening.appleID == "1222114325"
              && episodes[0].opening.feed == nil, "trending artwork is enlarged and opens through Apple lookup")
        let shows = try PodcastAppleChart.decodeShows(Data("""
        {"feed":{"results":[{"artistName":"The New York Times","id":"1200361736","name":"The Daily","kind":"podcasts"},
        {"id":"x1","name":"Bad ID"},{"id":"1200361736","name":"Duplicate"}]}}
        """.utf8))
        check(shows.map(\.appleID) == ["1200361736"] && shows[0].creator == "The New York Times", "subscriber chart decodes in order")
        let request = PodcastAppleChart.request(.trendingEpisodes, country: "GB", limit: 30)
        check(request.url?.absoluteString == "https://rss.marketingtools.apple.com/api/v2/gb/podcasts/top/50/podcast-episodes.json",
              "trending request uses the storefront and a supported limit")
        check(PodcastAppleChart.request(.subscriberShows, country: "../x", limit: 5).url?.absoluteString
              == "https://rss.marketingtools.apple.com/api/v2/us/podcasts/top-subscriber/10/podcasts.json", "invalid storefront falls back")
        check(PodcastChartFeed.request(genre: 1497, limit: 25, country: "ca").url?.absoluteString
              == "https://itunes.apple.com/ca/rss/toppodcasts/limit=25/genre=1497/json", "subgenre charts use Apple genre IDs")
        check(PodcastChartFeed.key(category: .comedy, limit: 25, country: "us") == PodcastChartFeed.key(genre: 1303, limit: 25, country: "us"),
              "a category and its genre share a cache entry")

        // Networks: provider account must match, rows must belong to it.
        let crooked = PodcastNetworkCatalog.network("crooked")!
        let lookup = Data("""
        {"results":[{"wrapperType":"artist","artistId":1200975667,"artistName":"Crooked Media"},
        {"wrapperType":"track","kind":"podcast","artistId":1200975667,"collectionId":1192761536,"collectionName":"Pod Save America",
         "artistName":"Pod Save America","feedUrl":"https://feeds.simplecast.com/dxZsm5kX","artworkUrl600":"https://is1-ssl.mzstatic.com/a.jpg",
         "primaryGenreName":"Politics","releaseDate":"2026-11-28T08:00:00Z"},
        {"wrapperType":"track","kind":"podcast","artistId":1200975667,"collectionId":1464954218,"collectionName":"First America","artistName":"Pushkin Industries"},
        {"wrapperType":"track","kind":"podcast","artistId":42,"collectionId":7,"collectionName":"Other account","artistName":"Crooked Media"},
        {"wrapperType":"track","kind":"podcast","artistId":1200975667,"collectionId":1192761536,"collectionName":"Duplicate"}]}
        """.utf8)
        let members = try PodcastNetworkCatalog.decode(lookup, network: crooked, provider: 1_200_975_667)
        check(members.map(\.appleID) == ["1192761536"], "network keeps only its provider's rows, minus excluded brands and duplicates")
        check(members[0].feed != nil && members[0].latest != nil && members[0].opening.feed == members[0].feed,
              "network shows open their public feed directly")
        let impostor = Data(#"{"results":[{"wrapperType":"artist","artistId":1200975667,"artistName":"Someone Else"}]}"#.utf8)
        do { _ = try PodcastNetworkCatalog.decode(impostor, network: crooked, provider: 1_200_975_667); check(false, "account mismatch") }
        catch { check(true, "a provider whose account name does not match is rejected") }
        let npr = PodcastNetworkCatalog.network("npr")!
        let mixed = try PodcastNetworkCatalog.decode(Data("""
        {"results":[{"wrapperType":"artist","artistId":125443881,"artistName":"NPR"},
        {"wrapperType":"track","artistId":125443881,"collectionId":1,"collectionName":"Up First","artistName":"NPR"},
        {"wrapperType":"track","artistId":125443881,"collectionId":2,"collectionName":"Partner","artistName":"iHeartPodcasts"}]}
        """.utf8), network: npr, provider: 125_443_881)
        check(mixed.map(\.title) == ["Up First"], "publisher markers drop other brands on a shared account")
        check(Set(PodcastNetworkCatalog.all.map(\.id)).count == PodcastNetworkCatalog.all.count &&
              Set(PodcastNetworkCatalog.all.map(\.flagship)).count == PodcastNetworkCatalog.all.count, "network IDs and flagships are unique")
        for name in ["NPR", "TED", "Barstool Sports", "Crooked Media", "Pushkin Industries", "The New York Times"] {
            check(PodcastNetworkCatalog.all.contains { $0.name == name }, "\(name) is a network")
        }
        check(PodcastNetworkCatalog.artworkRequest().url!.absoluteString.count < 2_000, "one bounded artwork request covers every network")
        check(PodcastNetworkCatalog.merge([members, members]).count == 1, "merging providers removes duplicates")

        // Collections: interleave without inventing ranks.
        func entry(_ id: String) -> PodcastChartEntry {
            .init(appleID: id, title: id, creator: "", summary: "", artwork: nil, genre: "")
        }
        let merged = PodcastCollections.interleave([[entry("1"), entry("2"), entry("3")], [entry("9"), entry("2")], []])
        check(merged.map(\.appleID) == ["1", "9", "2", "3"], "collections round-robin each chart in rank order without duplicates")
        check(PodcastCollections.interleave([[entry("1"), entry("2")]], limit: 1).count == 1, "collections are bounded")
        let titles = Set(PodcastCollections.all.map(\.title))
        for title in ["Comedy", "Sports", "True Crime", "Faith and Spirituality", "History", "News", "Technology",
                      "Health and Fitness", "Business", "Society and Culture"] {
            check(titles.contains(title), "\(title) collection exists")
        }
        check(PodcastCollections.all.allSatisfy { (1...3).contains($0.genres.count) && $0.attribution.hasPrefix("From Apple Podcasts charts") },
              "each collection names its Apple sources and loads at most three charts")
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        check(PodcastCollections.spotlight(on: day) == PodcastCollections.spotlight(on: day.addingTimeInterval(60)),
              "spotlight is stable within a day")
    }

    // MARK: Caching

    private static func caching() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kyro142-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = LockedDate(Date(timeIntervalSince1970: 1_000))
        let calls = Counter()
        let body = Data(#"{"feed":{"results":[{"id":"1","name":"A","kind":"podcasts"}]}}"#.utf8)
        let charts = PodcastCharts(fetch: { _ in await calls.add(); return body }, directory: directory, now: { clock.value })
        let first = try await charts.subscriberShows(country: "us", limit: 10)
        let second = try await charts.subscriberShows(country: "us", limit: 10)
        check(first == second && first.count == 1, "cached document decodes")
        check(await calls.value == 1, "fresh document makes no second request")
        let reopened = PodcastCharts(fetch: { _ in throw URLError(.notConnectedToInternet) }, directory: directory, now: { clock.value + 99_999 })
        let stale = try await reopened.subscriberShows(country: "us", limit: 10)
        check(stale == first, "stale disk copy survives a failed refresh")
        check(await reopened.cachedNetworkArtwork() == nil, "unloaded documents are absent")
        check(!PodcastCharts.isDocumentKey("../bad") && PodcastCharts.isDocumentKey("network-npr-125443881"), "document keys are safe filenames")
    }

    // MARK: Region

    private static func region() {
        let defaults = UserDefaults(suiteName: "kyro.142.region.\(UUID())")!
        let store = PodcastRegionStore(defaults: defaults, deviceRegion: "ca")
        check(store.storefront == "ca" && store.selection == nil, "defaults to the existing device region")
        store.select("gb")
        check(PodcastRegionStore(defaults: defaults, deviceRegion: "ca").storefront == "gb", "region persists")
        store.select("zz")
        check(store.selection == nil, "unsupported regions fall back to device")
        defaults.set("../x", forKey: PodcastRegionStore.key)
        check(PodcastRegionStore(defaults: defaults, deviceRegion: "us").storefront == "us", "corrupt stored value is ignored")
        check(PodcastRegion.flag("us") == "🇺🇸" && PodcastRegion.supported.count == Set(PodcastRegion.supported).count, "flags and list")
    }

    // MARK: Up Next

    private static func show(_ name: String) -> PodcastShow {
        let feed = URL(string: "https://feeds.example.com/\(name).xml")!
        return PodcastShow(id: hex(feed.absoluteString), feed: feed, title: name, portableFeed: feed)
    }

    private static func entry(_ show: PodcastShow, _ n: Int, published: Date? = nil, duration: Double = 600) -> PodcastEntry {
        PodcastEntry(PodcastEpisode(id: show.id + ":" + hex("\(show.id)-\(n)"), showID: show.id, guid: "\(n)", title: "Episode \(n)",
                                    summary: "", media: URL(string: "https://cdn.example.com/\(n).mp3")!, published: published,
                                    duration: duration, artwork: nil, season: nil, number: n, explicit: false, chaptersURL: nil),
                     show: show)
    }

    private static func queue() {
        let a = show("a")
        let e = (0..<4).map { entry(a, $0) }
        var queue = PodcastQueue()
        queue.add(e[1], currentID: e[0].id)
        queue.add(e[2], currentID: e[0].id)
        queue.add(e[0], currentID: e[0].id)
        check(queue.entries.map(\.id) == [e[1].id, e[2].id], "Add to End skips the playing episode")
        queue.playNext(e[2], currentID: e[0].id)
        check(queue.entries.map(\.id) == [e[2].id, e[1].id], "Play Next moves a queued episode first without duplicating")
        queue.playNext(e[3], currentID: e[0].id)
        queue.playNext(e[0], currentID: e[0].id)
        check(queue.entries.first?.id == e[3].id && queue.entries.count == 3, "Play Next never queues the playing episode")
        queue.move(from: 0, to: 3)
        check(queue.entries.last?.id == e[3].id, "reorder to the end")
        queue.clear()
        check(queue.entries.isEmpty, "clear empties only upcoming episodes")

        let defaults = UserDefaults(suiteName: "kyro.142.queue.\(UUID())")!
        let library = KyroPodcastLibrary(defaults: defaults, base: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString))
        library.checkpoint(e[0], position: 300, duration: 600, played: false, publish: true)
        library.enqueue(e[1], currentID: e[0].id)
        library.playNext(e[2], currentID: e[0].id)
        let reloaded = KyroPodcastLibrary(defaults: defaults)
        check(reloaded.queue.entries.map(\.id) == [e[2].id, e[1].id] && reloaded.isQueued(e[1].id), "Up Next persists in the existing schema")
        library.clearQueue()
        check(KyroPodcastLibrary(defaults: defaults).queue.entries.isEmpty && library.resumePosition(for: e[0].id) == 300,
              "clearing Up Next keeps listening progress")
    }

    // MARK: Playlists

    private static func playlists() {
        let defaults = UserDefaults(suiteName: "kyro.142.playlists.\(UUID())")!
        let store = KyroPodcastPlaylists(defaults: defaults)
        let a = show("a")
        let e = (0..<3).map { entry(a, $0) }
        let id = store.create(name: "  Commute\u{0007}  ", kind: .manual)!
        check(store.playlist(id)?.name == "Commute", "names are cleaned")
        check(store.uniqueName("commute") == "commute 2", "names stay unique")
        check(KyroPodcastPlaylists.cleanName("https://x..y/z") == "https x.y/z" && KyroPodcastPlaylists.cleanName("/root") == "root",
              "names never carry addresses or paths")
        check(store.add(e[0], to: id) && store.add(e[1], to: id) && store.add(e[2], to: id) && !store.add(e[0], to: id),
              "episodes add once")
        store.moveItems(in: id, from: [2], to: 0)
        check(store.playlist(id)?.items == [e[2].id, e[0].id, e[1].id], "episodes reorder")
        store.remove(e[0].id, from: id)
        check(store.playlist(id)?.resolved.map(\.id) == [e[2].id, e[1].id], "episodes remove")
        let smart = store.create(name: "Fresh", kind: .smart)!
        store.updateRules(smart, filters: [.unplayed, .downloaded], shows: [a.id, a.id], days: 7)
        check(store.playlist(smart)?.shows == [a.id] && store.playlist(smart)?.days == 7, "smart rules dedupe and persist")
        store.updateRules(smart, filters: [], shows: [], days: 5)
        check(store.playlist(smart)?.days == 0, "invalid day windows reset")
        store.rename(id, to: "Fresh")
        check(store.playlist(id)?.name == "Fresh 2", "rename keeps names unique")
        store.movePlaylists(from: [1], to: 0)
        check(store.playlists.map(\.id) == [smart, id], "playlists reorder")
        let reloaded = KyroPodcastPlaylists(defaults: defaults)
        check(reloaded.playlists == store.playlists, "playlists persist")
        defaults.set(Data("{\"playlists\":7}".utf8), forKey: KyroPodcastPlaylists.key)
        check(KyroPodcastPlaylists(defaults: defaults).playlists.isEmpty, "corrupt playlist storage does not crash")
        reloaded.delete(id)
        check(reloaded.playlist(id) == nil && reloaded.playlists.count == 1, "delete")
    }

    private static func filters() {
        let a = show("a"), b = show("b")
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let e = [entry(a, 0, published: now.addingTimeInterval(-3600)), entry(a, 1, published: now.addingTimeInterval(-10 * 86_400)),
                 entry(b, 2, published: now.addingTimeInterval(-7200)), entry(b, 3, published: now.addingTimeInterval(-60))]
        let facts: [String: PodcastEpisodeFacts] = [
            e[0].id: .init(progress: nil, downloaded: true),
            e[1].id: .init(progress: .init(position: 50, duration: 600, played: false), saved: true),
            e[2].id: .init(progress: .init(position: 600, duration: 600, played: true), downloaded: true),
            e[3].id: .init(progress: nil, isNew: true)
        ]
        var playlist = PodcastPlaylist(name: "x", kind: .smart)
        func run() -> [String] { playlist.evaluate(e + [e[0]], facts: { facts[$0.id]! }, now: now).map(\.id) }
        playlist.filters = [.unplayed]
        check(run() == [e[3].id, e[0].id], "unplayed excludes played and started episodes, newest first, no duplicates")
        playlist.filters = [.inProgress]
        check(run() == [e[1].id], "in progress")
        playlist.filters = [.unplayed, .inProgress]
        check(Set(run()) == [e[0].id, e[1].id, e[3].id], "status filters combine as either")
        playlist.filters = [.downloaded]
        check(Set(run()) == [e[0].id, e[2].id], "downloaded")
        playlist.filters = [.downloaded, .unplayed]
        check(run() == [e[0].id], "other rules must all match")
        playlist.filters = [.saved]
        check(run() == [e[1].id], "saved")
        playlist.filters = [.new]
        check(run() == [e[3].id], "new")
        playlist.filters = []
        playlist.shows = [b.id]
        playlist.days = 1
        check(run() == [e[3].id, e[2].id], "show and release-window rules")
    }

    private static func newEpisodes() {
        let defaults = UserDefaults(suiteName: "kyro.142.new.\(UUID())")!
        let store = KyroPodcastPlaylists(defaults: defaults)
        let a = show("a"), b = show("b")
        let start = Date(timeIntervalSince1970: 2_000_000_000)
        store.reconcile(subscribed: [a.id], now: start)
        let older = entry(a, 0, published: start.addingTimeInterval(-60))
        let newer = entry(a, 1, published: start.addingTimeInterval(3600))
        let later = start.addingTimeInterval(7200)
        check(!store.isNew(older, progress: nil, now: later), "episodes before subscribing are not new")
        check(store.isNew(newer, progress: nil, now: later), "episodes after the baseline are new")
        check(!store.isNew(newer, progress: .init(position: 5, duration: 60, played: false), now: later), "starting an episode clears new")
        check(!store.isNew(newer, progress: nil, now: later.addingTimeInterval(40 * 86_400)), "new expires after 30 days")
        check(!store.isNew(entry(b, 2, published: later), progress: nil, now: later), "unsubscribed shows have no new episodes")
        store.markSeen([a.id], now: later)
        check(!store.isNew(newer, progress: nil, now: later), "mark seen")
        store.reconcile(subscribed: [b.id], now: later)
        check(store.baselines.keys.sorted() == [b.id], "unsubscribing drops the baseline")
        check(KyroPodcastPlaylists(defaults: defaults).baselines == store.baselines, "baselines persist")
        store.remember(appleID: "1200361736", showID: a.id)
        store.remember(appleID: "abc", showID: b.id)
        check(store.showID(forApple: "1200361736") == a.id && store.showID(forApple: "abc") == nil, "Apple IDs map to subscriptions")
    }

    // MARK: Backup

    private static func backup() throws {
        let defaults = UserDefaults(suiteName: "kyro.142.backup.\(UUID())")!
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        let library = KyroPodcastLibrary(defaults: defaults, base: base)
        let public1 = show("public")
        try library.subscribe(public1)
        library.importFeeds([URL(string: "https://private.example.com/feed?token=secret")!])
        let privateShow = library.shows.first { $0.portableFeed == nil }!
        let store = KyroPodcastPlaylists(defaults: defaults)
        let region = PodcastRegionStore(defaults: defaults, deviceRegion: "us")
        region.select("gb")
        let manual = store.create(name: "Road Trip", kind: .manual)!
        let pub = entry(public1, 1), priv = entry(privateShow, 2)
        store.add(pub, to: manual)
        store.add(priv, to: manual)
        let smart = store.create(name: "Unplayed Downloads", kind: .smart)!
        store.updateRules(smart, filters: [.unplayed, .downloaded], shows: [public1.id, privateShow.id], days: 7)

        let settings = KyroPodcastDiscoveryBackup.make(playlists: store, region: region, library: library)
        check(settings.map(\.id) == ["podcasts.discoverRegion", "podcasts.playlists"] && settings.allSatisfy { $0.group == .podcasts },
              "two podcast settings")
        let values = settings.compactMap { setting in setting.read().map { (id: setting.id, group: setting.group, value: $0) } }
        let app = SettingsBackupAppInfo(version: "1.0.142", build: "142", platform: "iOS", idiom: "phone")
        let data = try SettingsBackupCodec.encode(values: values, app: app, now: Date())
        let text = String(decoding: data, as: UTF8.self)
        check(!text.contains("secret") && !text.contains("private.example") && !text.contains("cdn.example") && !text.contains(privateShow.id)
              && !text.contains("Episode 1"), "backup carries no addresses, private shows or episode text")
        check(text.contains("Road Trip") && text.contains("downloaded,unplayed|7"), "backup carries names and rules")
        let document = try SettingsBackupCodec.decode(data)

        // Restore onto a fresh device that already follows the public show.
        let other = UserDefaults(suiteName: "kyro.142.restore.\(UUID())")!
        let restoredLibrary = KyroPodcastLibrary(defaults: other, base: base.appendingPathComponent("r"))
        try restoredLibrary.subscribe(public1)
        let restoredStore = KyroPodcastPlaylists(defaults: other)
        restoredStore.create(name: "Old", kind: .manual)
        let restoredRegion = PodcastRegionStore(defaults: other, deviceRegion: "us")
        for setting in KyroPodcastDiscoveryBackup.make(playlists: restoredStore, region: restoredRegion, library: restoredLibrary) {
            guard let value = document.groups["podcasts"]?[setting.id] else { check(false, "missing \(setting.id)"); continue }
            check(setting.validate(value), "\(setting.id) validates")
            try setting.write(value)
            check(setting.read() == value, "\(setting.id) reads back exactly what was written")
        }
        check(restoredRegion.storefront == "gb", "region restores")
        check(restoredStore.playlists.map(\.name) == ["Road Trip", "Unplayed Downloads"], "playlists restore in order and replace")
        let road = restoredStore.playlists[0]
        check(road.items == [pub.id] && road.pendingCount == 1, "public references restore and wait for the feed")
        check(restoredStore.playlists[1].shows == [public1.id] && restoredStore.playlists[1].filters == [.unplayed, .downloaded],
              "smart rules map to local subscriptions")

        // Rollback writes the previous value and preserves private items in same-named playlists.
        let originalSettings = KyroPodcastDiscoveryBackup.make(playlists: store, region: region, library: library)
        let before = originalSettings[1].read()!
        try originalSettings[1].write(before)
        check(store.playlist(manual)?.items == [pub.id, priv.id], "private items survive a same-named restore")
        check(originalSettings[1].read() == before, "write is idempotent")

        // Strict validation.
        let bad: [BackupValue] = [
            .array([.record(["name": .string("x"), "kind": .string("manual"), "episodes": .array([.string("not-a-ref")])])]),
            .array([.record(["name": .string("a"), "kind": .string("manual")]), .record(["name": .string("A"), "kind": .string("manual")])]),
            .array([.record(["name": .string("s"), "kind": .string("smart"), "rules": .string("unplayed,downloaded|7")])]),
            .array([.record(["name": .string("s"), "kind": .string("smart"), "rules": .string("saved|9")])]),
            .array([.record(["name": .string("https://x"), "kind": .string("manual")])]),
            .array([.record(["name": .string("x"), "kind": .string("manual"), "extra": .bool(true)])]),
            .array(Array(repeating: .record(["name": .string("x"), "kind": .string("manual")]), count: 11)),
            .string("gb")
        ]
        check(bad.allSatisfy { KyroPodcastDiscoveryBackup.decode($0) == nil }, "malformed playlist values are rejected")
        check(KyroPodcastDiscoveryBackup.regionValue(.string("zz")) == nil && KyroPodcastDiscoveryBackup.regionValue(.string("device")) == "device",
              "region values are validated")
        let empty = KyroPodcastDiscoveryBackup.encode([], shows: [])
        check(KyroPodcastDiscoveryBackup.decode(empty)?.isEmpty == true, "no playlists round-trips")
        var many: [PodcastPlaylist] = []
        for index in 0..<10 {
            var playlist = PodcastPlaylist(name: "P\(index)", kind: .manual)
            playlist.items = (0..<64).map { public1.id + ":" + hex("\(index)-\($0)") }
            many.append(playlist)
        }
        let capped = KyroPodcastDiscoveryBackup.encode(many, shows: [public1])
        let decodedMany = KyroPodcastDiscoveryBackup.decode(capped)
        check(decodedMany?.flatMap(\.items).count == KyroPodcastDiscoveryBackup.maxReferences, "references are capped to fit the backup")
        let capData = try SettingsBackupCodec.encode(values: [(id: "podcasts.playlists", group: .podcasts, value: capped)], app: app, now: Date())
        check((try? SettingsBackupCodec.decode(capData)) != nil, "a full playlist backup passes the codec's safety limits")
    }

    // MARK: Live

    private static func live() async throws {
        let charts = PodcastCharts(directory: nil)
        var failures: [String] = []
        func attempt(_ name: String, _ body: () async throws -> String) async {
            do { print("live \(name): " + (try await body())) }
            catch { failures.append(name); print("live \(name): FAILED \(error.localizedDescription)") }
        }
        await attempt("US trending episodes") {
            let items = try await charts.trending(country: "us", limit: 10)
            return "\(items.count); " + (items.first.map { "\($0.title) — \($0.publisher)" } ?? "-")
        }
        await attempt("GB top subscriber shows") {
            let items = try await charts.subscriberShows(country: "gb", limit: 10)
            return "\(items.count); \(items.prefix(3).map(\.title))"
        }
        for id in ["npr", "crooked", "pushkin", "barstool"] {
            let network = PodcastNetworkCatalog.network(id)!
            await attempt(network.name) {
                let shows = try await charts.networkShows(network)
                guard shows.count >= 3 else { throw PodcastError.unavailable }
                return "\(shows.count) shows, \(shows.filter { $0.feed != nil }.count) with RSS; \(shows.prefix(2).map(\.title))"
            }
        }
        await attempt("network artwork") {
            let art = try await charts.networkArtwork()
            guard art.count >= PodcastNetworkCatalog.all.count - 3 else { throw PodcastError.unavailable }
            return "\(art.count) of \(PodcastNetworkCatalog.all.count)"
        }
        await attempt("Comedy collection") {
            let items = try await charts.collection(PodcastCollections.collection("comedy")!, country: "us")
            guard items.count >= 20 else { throw PodcastError.unavailable }
            return "\(items.count); \(items.prefix(3).map(\.title))"
        }
        let requests = await charts.requestCount
        print("live requests: \(requests); failures: \(failures)")
        check(requests <= 10, "live validation stays bounded")
        check(failures.count <= 1, "public sources respond")
    }
}

private actor Counter {
    private(set) var value = 0
    func add() { value += 1 }
}

private final class LockedDate: @unchecked Sendable {
    let value: Date
    init(_ value: Date) { self.value = value }
    static func + (lhs: LockedDate, rhs: TimeInterval) -> Date { lhs.value.addingTimeInterval(rhs) }
}
#endif
