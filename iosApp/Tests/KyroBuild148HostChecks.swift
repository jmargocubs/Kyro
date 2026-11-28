#if KYRO_PODCAST_HOST_TESTS
import Foundation

@main @MainActor
enum KyroBuild148HostChecks {
    static func main() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func candidate(_ id: String, _ genre: PodcastCategory, _ provider: Int64, feed: URL? = nil) -> PodcastRecommendationCandidate {
            .init(id: id, title: "Show \(id)", publisher: "Publisher \(provider)", provider: provider,
                  feed: feed ?? URL(string: "https://example.com/\(id).xml")!, artwork: nil, categories: [genre], latest: now)
        }
        let science = candidate("1", .technology, 10), news = candidate("2", .news, 20)
        let peer = candidate("3", .technology, 10), different = candidate("4", .technology, 30)
        let other = candidate("5", .news, 40), duplicate = candidate("6", .technology, 10, feed: peer.feed)
        let pool = [other, science, news, peer, duplicate, different]
        let shows = [science, news].map {
            PodcastShow(id: $0.id, feed: $0.feed, title: $0.title, publisher: $0.publisher, categories: $0.categories.map(\.title))
        }
        let input = PodcastRecommendationInput(shows: shows, history: [])
        let cold = PodcastRecommendationRanker.rank(pool, input: .init(shows: [shows[0]], history: []), activity: [:],
                                                    active: [.recommended, .favoriteCategories], dismissed: [], now: now, rotation: 0)
        precondition(cold.categories.first == .technology && cold.shelves[.recommended]?.first?.id == peer.id)
        let activity: [String: PodcastActivityAffinity] = ["1": .init(seconds: 8000, days: 4, completions: 3)]
        let ranked = PodcastRecommendationRanker.rank(pool, input: input, activity: activity,
                     active: [.recommended, .becauseYouListen, .favoriteNetworks, .discoverNew, .favoriteCategories],
                     dismissed: [], now: now, rotation: 0)
        precondition(ranked.categories.first == .technology && ranked.sourceTitle == science.title)
        precondition(ranked.shelves[.favoriteNetworks]?.first?.candidate.provider == 10)
        let items = ranked.shelves.values.flatMap { $0.map(\.candidate) }
        precondition(Set(items.map(\.feedKey)).count == items.count && Set(items.map(\.id)).isDisjoint(with: ["1", "2"]))
        precondition(Set(items.map(\.publisherKey)).count > 1)
        precondition(PodcastRecommendationService.sections(enabled: false, visible: [.recommended]).isEmpty)
        precondition(!PodcastRecommendationService.needsCandidates([.favoriteCategories], input: input, activity: activity))
        precondition(!PodcastRecommendationService.needsCandidates([.favoriteNetworks], input: input, activity: [:]))
        precondition(PodcastRecommendationService.needsCandidates([.favoriteNetworks], input: input, activity: activity))
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        KyroPodcastRecommendationControls(directory: folder).dismiss(peer)
        let controls = KyroPodcastRecommendationControls(directory: folder)
        controls.loadIfNeeded()
        precondition(!controls.dismissed.isDisjoint(with: duplicate.dismissalKeys))
        let filtered = PodcastRecommendationRanker.rank(pool, input: input, activity: activity,
                        active: [.recommended], dismissed: controls.dismissed, now: now, rotation: 0)
        precondition(filtered.shelves[.recommended]?.allSatisfy { $0.candidate.feedKey != peer.feedKey } == true)
        controls.reset()
        let reopened = KyroPodcastRecommendationControls(directory: folder)
        reopened.loadIfNeeded()
        precondition(reopened.dismissed.isEmpty)
        let request = PodcastRecommendationCatalog.lookupRequest(ids: ["1", "2"], country: "GB")
        precondition(request?.url?.absoluteString.contains("country=gb") == true)
        precondition(PodcastRecommendationCatalog.lookupRequest(ids: Array(repeating: "1", count: 46), country: "US") == nil)
        precondition(PodcastRecommendationCatalog.cohort(now: now).count + 1 == PodcastRecommendationCatalog.maxCharts)
        precondition(PodcastRecommendationCatalog.fresh(now, for: 60, now: now.addingTimeInterval(59)))
        precondition(!PodcastRecommendationCatalog.fresh(now, for: 60, now: now.addingTimeInterval(60)))
        var layout = PodcastDiscoverArrangement()
        layout.order = [.latest] + PodcastDiscoverArrangement.legacyOrder.filter { $0 != .latest }
        layout.hidden = [.popular]
        let restored = try JSONDecoder().decode(PodcastDiscoverArrangement.self, from: JSONEncoder().encode(layout))
        precondition(restored.order.prefix(layout.order.count).elementsEqual(layout.order) && restored.hidden == [.popular])
        precondition(restored.visible.contains(.recommended) && restored.order.count == PodcastDiscoverSection.allCases.count)
        let automation = KyroPodcastAutomation(defaults: UserDefaults(suiteName: "KyroBuild148.\(UUID())")!)
        let registry = KyroPodcastAutomationBackup.make(automation: automation,
                                                        library: KyroPodcastLibrary(base: folder.appendingPathComponent("Library")))
        let personalization = registry.first { $0.id == "podcasts.personalizedDiscover" }!
        try personalization.write(.bool(false))
        precondition(personalization.read() == .bool(false))
        precondition(KyroPodcastAutomationBackup.arrangement(KyroPodcastAutomationBackup.arrangementValue(restored)) == restored)
        precondition(!registry.contains { $0.id.lowercased().contains("dismiss") || $0.id.lowercased().contains("activity") })

        let episode = PodcastEpisode(id: "entry", showID: science.id, guid: nil, title: "Episode", summary: "",
                                     media: URL(string: "https://example.com/audio.mp3")!, published: nil,
                                     duration: 600, artwork: nil, season: nil, number: nil, explicit: false)
        let tracked = PodcastActivityEpisode(PodcastEntry(episode, show: shows[0]))
        let store = PodcastActivityStore(directory: folder.appendingPathComponent("Activity"))
        var batch = PodcastActivityBatch()
        var amounts = PodcastActivityAmounts()
        amounts.elapsed = 42
        amounts.completions = 1
        let day = PodcastActivityDay.key(now, calendar: PodcastActivityDay.calendar())
        batch.add(amounts, day: day, episode: tracked, recorded: now)
        batch.add(amounts, day: day, episode: tracked, recorded: now)
        store.submit(batch)
        let measured = try await store.discoveryAffinity(now: now)
        precondition(measured == [science.id: .init(seconds: 84, days: 1, completions: 1)])
        let old = try await store.discoveryAffinity(now: now.addingTimeInterval(91 * 86400))
        precondition(old.isEmpty)
        let charts = PodcastCharts(fetch: { _ in throw PodcastError.unavailable }, directory: nil)
        let cacheFolder = folder.appendingPathComponent("PublicCache")
        let catalog = PodcastRecommendationCatalog(charts: charts, directory: cacheFolder, now: { now })
        _ = try await catalog.snapshot(country: "GB", allowRefresh: false)
        let hiddenCount = await charts.requestCount
        precondition(hiddenCount == 0)
        async let first = catalog.snapshot(country: "GB", allowRefresh: true)
        async let second = catalog.snapshot(country: "gb", allowRefresh: true)
        let (a, b) = try await (first, second)
        let onlineAttempts = await charts.requestCount
        precondition(a.offline && a == b && onlineAttempts == 1)
        let reopenedCatalog = PodcastRecommendationCatalog(charts: charts, directory: cacheFolder, now: { now })
        let cachedFailure = try await reopenedCatalog.snapshot(country: "GB", allowRefresh: true)
        let totalAttempts = await charts.requestCount
        precondition(cachedFailure.offline && totalAttempts == 1)

        let stats = try String(contentsOfFile: "iosApp/iosApp/Kyro/Podcasts/KyroPodcastStatisticsView.swift", encoding: .utf8)
        precondition(stats.contains("period == option ? KyroPodcastPalette.accent") &&
                     stats.contains(".task(id: Load(") && stats.contains(".onChange(of: player.isShowingNowPlaying)"))
        print("Build 148 recommendation, SQLite affinity, dismissal, catalogue policy, backup and layout checks passed.")
    }
}
#endif
