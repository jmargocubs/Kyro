#if os(tvOS)
import XCTest
@testable import Silo

/// Rules behind the Marquee redesign's pages, independent of any view.
@MainActor
final class KyroTVMarqueeTests: XCTestCase {
    private func channel(_ id: String, _ category: String = "News") -> LiveTVChannel {
        LiveTVChannel(id: id, guideID: id, name: id, streamURL: URL(string: "https://example.com/\(id)")!,
                      logoURL: nil, category: category)
    }

    // MARK: On Now and Home

    func testLandingRowsStayBoundedForALargeCatalog() {
        let visible = (0..<26_000).map { channel("c\($0)", "Category \($0 % 500)") }
        let rows = TVLiveTVLandingRow.rows(favorites: [visible[7]], recents: [], visible: visible, isAiring: nil)
        XCTAssertEqual(rows.first?.title, "Favorites")
        XCTAssertEqual(rows.count, 1 + TVLiveTVLandingRow.categoryLimit)
        XCTAssertTrue(rows.allSatisfy { !$0.channels.isEmpty && $0.channels.count <= TVLiveTVLandingRow.channelLimit })
        XCTAssertTrue(rows.contains { $0.title == "Category 7" }, "the viewer's own category comes first")
    }

    func testAnEmptyCatalogHasNoLandingRows() {
        XCTAssertTrue(TVLiveTVLandingRow.rows(favorites: [], recents: [], visible: [], isAiring: nil).isEmpty)
    }

    func testChannelsWithoutAGuideNeverLeadTheLanding() {
        let silent = (0..<30).map { channel("silent\($0)", "Silent") }
        let movies = (0..<6).map { channel("movie\($0)", "Movies") }
        let news = (0..<6).map { channel("news\($0)", "News") }
        let airing = Set(movies.map(\.id) + ["news5"])
        let rows = TVLiveTVLandingRow.rows(favorites: [], recents: [], pinned: ["News"],
                                           visible: silent + news + movies, isAiring: { airing.contains($0.id) })
        XCTAssertEqual(rows.map(\.title), ["News", "Movies"])
        XCTAssertEqual(rows[0].channels.first?.id, "news5", "what is on now comes first")
        XCTAssertEqual(rows[0].channels.count, 6, "the viewer's own category keeps every channel")
    }

    func testPinnedCategoriesCanBeReordered() {
        XCTAssertEqual(TVLiveTVCategoryMenuAction.available(for: "News", pinned: []), [.browse, .guide, .pin, .hide])
        XCTAssertEqual(TVLiveTVCategoryMenuAction.available(for: "News", pinned: ["News", "Movies"]),
                       [.browse, .guide, .unpin, .moveLater, .hide])
    }

    func testHomeLiveRowSkipsRepeatsAndHiddenChannels() {
        let a = channel("a"), b = channel("b"), c = channel("c", "Adult")
        let hidden = TVLiveTVVisibilitySnapshot(categories: ["Adult"])
        XCTAssertEqual(TVHomeLiveRow.channels(recents: [a, c], favorites: [b, a], hidden: hidden).map(\.id), ["a", "b"])
    }

    // MARK: My Stuff

    func testMyStuffHidesUnavailableDestinations() {
        let none = TVMyStuffDestination.sections(showsRequests: false, showsAudiobooks: false)
        XCTAssertFalse(none.contains(.audiobooks))
        XCTAssertFalse(none.contains(.requests))
        XCTAssertEqual(none.first, .watchlist)
        XCTAssertTrue(TVMyStuffDestination.sections(showsRequests: true, showsAudiobooks: true).contains(.audiobooks))
        XCTAssertTrue(TVRootDestination.calendar.belongsToMyStuff)
        XCTAssertFalse(TVRootDestination.liveTV.belongsToMyStuff)
        XCTAssertTrue(none.contains(.letterboxd))
        XCTAssertEqual(TVMyStuffDestination.letterboxd.title, "Letterboxd")
    }

    // MARK: Channel overlay

    private let noon = Date(timeIntervalSinceReferenceDate: 800_000_400)

    private func program(_ id: String, from start: TimeInterval, minutes: Double) -> EPGProgram {
        EPGProgram(channelID: "x", start: noon.addingTimeInterval(start),
                   end: noon.addingTimeInterval(start + minutes * 60), title: id)
    }

    func testSurfingStopsAtTheEndsAndReturnsToNow() {
        var surf = TVChannelSurf(channelCount: 26_000, row: 0, now: noon)
        surf.moveRow(by: -1)
        XCTAssertEqual(surf.row, 0)
        let listings = [program("a", from: -600, minutes: 30), program("b", from: 1200, minutes: 30)]
        surf.moveLater(in: listings)
        XCTAssertEqual(surf.selected(in: listings)?.title, "b")
        surf.moveLater(in: listings)
        XCTAssertEqual(surf.selected(in: listings)?.title, "b", "nothing later to move to")
        surf.moveEarlier(in: listings)
        XCTAssertEqual(surf.time, noon, "Left stops at what is on now")
        surf.moveLater(in: listings)
        surf.moveRow(by: 1)
        XCTAssertEqual(surf.time, noon, "a new channel opens on now")
        surf.moveRow(by: 99_999)
        XCTAssertEqual(surf.row, 25_999)
        XCTAssertEqual(surf.rows, 25_995..<26_000)
    }

    func testSurfingReachesThePastOnlyWithCatchUp() {
        let listings = [program("old", from: -4200, minutes: 60), program("now", from: -600, minutes: 30),
                        program("next", from: 1200, minutes: 30)]
        var surf = TVChannelSurf(channelCount: 5, row: 0, now: noon)
        surf.moveEarlier(in: listings)
        XCTAssertFalse(surf.isInPast, "no catch-up, no past")
        surf.moveEarlier(in: listings, earliest: noon.addingTimeInterval(-86_400))
        XCTAssertEqual(surf.selected(in: listings)?.title, "old")
        XCTAssertTrue(surf.isInPast)
        surf.moveLater(in: listings)
        XCTAssertEqual(surf.time, noon, "Right passes through now")
        surf.moveEarlier(in: listings, earliest: noon.addingTimeInterval(-60))
        XCTAssertFalse(surf.isInPast, "nothing older than the provider keeps")
    }

    func testCatchUpIsOfferedOnlyWhereItCanPlay() {
        let panel = LiveTVArchiveSupport(source: .xtream, days: 3)
        XCTAssertTrue(TVReplayRules(support: panel, panelZoneKnown: true).isOffered)
        XCTAssertFalse(TVReplayRules(support: panel, panelZoneKnown: false).isOffered)
        XCTAssertFalse(TVReplayRules(support: nil, panelZoneKnown: true).isOffered)
        XCTAssertFalse(TVReplayRules(support: .init(source: .xtream, days: nil), panelZoneKnown: true).isOffered)
        XCTAssertFalse(TVReplayRules(support: .init(source: .m3u, days: 3), panelZoneKnown: true).isOffered)
        XCTAssertEqual(TVReplayRules(support: panel, panelZoneKnown: true).earliest(now: noon),
                       noon.addingTimeInterval(-3 * 86_400))
    }

    func testReplayActionsReturnToLive() {
        func actions(isReplay: Bool) -> [TVLivePlayerAction] {
            TVLivePlayerAction.available(state: .playing, canRetry: false, isFavorite: false, hasPicture: true,
                                         isReplay: isReplay, canStartOver: true, hasCatchUp: true)
        }
        XCTAssertTrue(actions(isReplay: true).contains(.returnToLive))
        XCTAssertFalse(actions(isReplay: true).contains(.startOver))
        XCTAssertTrue(actions(isReplay: false).contains(.startOver))
        XCTAssertFalse(actions(isReplay: false).contains(.returnToLive))
    }

    func testSurfingAnEmptyListHasNoRows() {
        XCTAssertTrue(TVChannelSurf(channelCount: 0, row: 3, now: noon).rows.isEmpty)
    }

    func testBackClosesOnlyWhatTheViewerOpened() {
        XCTAssertTrue(TVLivePlayerLayer.guide.closesOnBack)
        XCTAssertTrue(TVLivePlayerLayer.controls.closesOnBack)
        XCTAssertFalse(TVLivePlayerLayer.banner.closesOnBack)
        XCTAssertFalse(TVLivePlayerLayer.none.closesOnBack)
    }

    func testPlayerOffersOnlyWorkingActions() {
        let failed = TVLivePlayerAction.available(state: .failed, canRetry: true, isFavorite: true, hasPicture: false)
        XCTAssertEqual(failed.first, .retry)
        XCTAssertTrue(failed.contains(.unfavorite))
        XCTAssertTrue(failed.contains(.options), "stream details help most when a channel fails")
        XCTAssertFalse(TVLivePlayerAction.available(state: .playing, canRetry: true, isFavorite: false, hasPicture: true)
            .contains(.retry))
    }

    func testEarlierProgramsListOneChannelsHistoryNewestFirst() {
        let hour: TimeInterval = 3600
        func program(_ title: String, hoursAgo: Double) -> EPGProgram {
            EPGProgram(channelID: "1", start: noon.addingTimeInterval(-hoursAgo * hour),
                       end: noon.addingTimeInterval((1 - hoursAgo) * hour), title: title)
        }
        let channel = LiveTVChannel(id: "1", guideID: "1", name: "News", streamURL: URL(string: "https://tv.example/1.ts")!,
                                    logoURL: nil, category: "News", streamID: 1,
                                    archive: LiveTVArchiveSupport(source: .xtream, days: 2))
        let guide = [program("Too old", hoursAgo: 60), program("Yesterday", hoursAgo: 26), program("Earlier", hoursAgo: 2),
                     program("Now", hoursAgo: 0.5), program("Later", hoursAgo: -2)]
        let days = TVArchiveHistory.days(channel: channel, guide: guide, archive: [], panelZoneKnown: true, now: noon)
        XCTAssertEqual(days.flatMap(\.entries).map(\.title), ["Now", "Earlier", "Yesterday"])
        XCTAssertGreaterThanOrEqual(days.count, 2, "each day has its own page")
        let noClock = TVArchiveHistory.days(channel: channel, guide: guide, archive: [], panelZoneKnown: false, now: noon)
        XCTAssertFalse(noClock.flatMap(\.entries).contains(where: \.isPlayable), "never marked replayable without a panel clock")
    }

    func testPlayPauseJumpsToTheTopThenTheBottom() {
        let ids = (0..<60).map(String.init)
        XCTAssertEqual(TVLiveTVListJump.target(from: "30", in: ids, columns: 5), "0")
        XCTAssertEqual(TVLiveTVListJump.target(from: "3", in: ids, columns: 5), "59")
        XCTAssertEqual(TVLiveTVListJump.target(from: "59", in: ids, columns: 5), "0")
        XCTAssertNil(TVLiveTVListJump.target(from: "0", in: Array(ids.prefix(10)), columns: 5), "short lists need no shortcut")
    }

    func testPlaybackOptionsPersistAndDefaultToFast() {
        let defaults = UserDefaults(suiteName: #function)!
        defaults.removePersistentDomain(forName: #function)
        XCTAssertEqual(TVLivePlaybackOptions.load(from: defaults), TVLivePlaybackOptions())
        let saved = TVLivePlaybackOptions(buffering: .steady, decoder: .software, scaling: .fill)
        saved.save(to: defaults)
        XCTAssertEqual(TVLivePlaybackOptions.load(from: defaults), saved)
    }

    func testCachedXtreamChannelsPlayWithoutStoringAnAddress() throws {
        let provider = UUID()
        let channel = LiveTVChannel(id: "\(provider.uuidString):\(String(repeating: "a", count: 64))", guideID: nil, name: "News",
                                    streamURL: URL(string: "https://panel.example/live/user/secret/7.ts")!,
                                    logoURL: nil, category: "News", streamID: 7)
        let snapshot = LiveTVChannelSnapshot(providerID: provider, channels: [channel])
        let stored = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
        XCTAssertFalse(stored.contains("secret") || stored.contains("panel.example"))
        XCTAssertEqual(snapshot.materialize().first?.streamURL.scheme, "about")
        let rebuilt = snapshot.materialize { URL(string: "https://panel.example/live/user/secret/\($0).ts") }
        XCTAssertEqual(rebuilt.first?.streamURL, channel.streamURL)
    }

    // MARK: Provider setup

    func testSetupNeverClaimsAGuideItDoesNotHave() {
        XCTAssertEqual(TVProviderSetupStep.channels.status(stage: .importing, guideReady: false), .active)
        XCTAssertEqual(TVProviderSetupStep.guide.status(stage: .importing, guideReady: false), .waiting)
        XCTAssertEqual(TVProviderSetupStep.guide.status(stage: .ready, guideReady: false), .unavailable)
        XCTAssertEqual(TVProviderSetupStep.guide.status(stage: .ready, guideReady: true), .done)
        XCTAssertEqual(TVProviderSetupAction.available(stage: .guide).first, .watchNow)
        XCTAssertEqual(TVProviderSetupAction.available(stage: .failed).first, .retry)
    }

    func testAProviderSavedWithMoviesAndSeriesStillLoads() throws {
        let json = """
        {"id":"8B0C2C9E-6A0E-4C0E-9F0B-0A2E5B1C7D11","name":"Home","channelCount":26878,"kind":"xtream",
         "content":["live","movies","series"],"vodEnabled":true,"movieCount":900,"seriesCount":80}
        """
        let provider = try JSONDecoder().decode(LiveTVProvider.self, from: Data(json.utf8))
        XCTAssertEqual(provider.channelCount, 26_878)
        XCTAssertEqual(provider.kind, .xtream)
    }

    // MARK: Sports

    func testAFailedDayNeverReadsAsEmpty() {
        let empty = KyroSportsDashboardEmptyState(symbolName: "wifi.slash", title: "Couldn’t load", message: "Try again.")
        func notice(_ coverage: KyroSportsDateCoverage, isLoading: Bool = false) -> TVSportsDayNotice {
            TVSportsDayNotice.make(coverage: coverage, empty: empty, isLoading: isLoading, hasOtherEvents: true)
        }
        XCTAssertTrue(notice(.offline).canRetry)
        XCTAssertEqual(notice(.offline).title, "Couldn’t load")
        XCTAssertFalse(notice(.empty).canRetry)
        XCTAssertTrue(notice(.empty, isLoading: true).isLoading)
    }

    func testEventTabsExplainWhyTheyAreEmpty() {
        func text(_ status: KyroGameStatus, _ phase: KyroSportsEventDetailStore.Phase,
                  hasDetails: Bool = false) -> TVSportsDetailNotice? {
            TVSportsDetailNotice.make(tab: .players, status: status, phase: phase, hasDetails: hasDetails)
        }
        XCTAssertEqual(text(.scheduled, .loaded, hasDetails: true)?.text, "Player statistics appear once the game starts.")
        XCTAssertEqual(text(.final, .loaded, hasDetails: true)?.text, "Player statistics aren’t published for this event.")
        XCTAssertEqual(text(.final, .failed(.refused))?.canRetry, true)
        XCTAssertEqual(text(.final, .loading)?.isLoading, true)
    }

    // MARK: Series page

    func testSeriesLayouts() {
        XCTAssertFalse(TVSeriesLayout.adaptive.showsSplit(isExpanded: false))
        XCTAssertTrue(TVSeriesLayout.adaptive.showsSplit(isExpanded: true))
        XCTAssertFalse(TVSeriesLayout.cinematic.showsSplit(isExpanded: true))
        XCTAssertTrue(TVSeriesLayout.split.showsSplit(isExpanded: false))
    }

    func testEpisodeListEntersOnTheCurrentEpisode() {
        XCTAssertEqual(TVEpisodeList.entryTarget(current: "e3", episodes: ["e1", "e2", "e3"]), "e3")
        XCTAssertEqual(TVEpisodeList.entryTarget(current: "other season", episodes: ["e1", "e2"]), "e1")
        XCTAssertNil(TVEpisodeList.entryTarget(current: "e1", episodes: []))
    }

    func testEpisodeRowStatus() {
        func status(_ position: Double?, _ duration: Double?, played: Bool = false) -> String? {
            TVEpisodeRowMetrics.status(position: position, duration: duration, isPlayed: played, runtime: "45m")
        }
        XCTAssertEqual(status(nil, nil), "45m")
        XCTAssertEqual(status(600, 1800), "20 min left")
        XCTAssertEqual(status(600, 1800, played: true), "Watched")
        XCTAssertEqual(status(1800, 1800), "45m")
        XCTAssertNil(TVEpisodeRowMetrics.progress(position: 5, duration: 0, isPlayed: false))
    }
}
#endif
