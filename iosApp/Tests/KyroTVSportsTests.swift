#if os(tvOS)
import XCTest
@testable import Silo

/// Apple TV Sports Hub: navigation, feed rules, data mapping, playback banner, focus restoration
/// and refresh policy. Stream matching and one-session playback coordination are covered by the
/// shared `KyroSportsStreamMatcherTests` and `KyroSportsPlaybackCoordinatorTests`, which this
/// target now compiles against the same Sports data layer the iPhone uses.
@MainActor
final class KyroTVSportsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func game(_ rawID: String, status: KyroGameStatus, league: KyroSportLeague = .nba,
                      home: Int? = 100, away: Int? = 98, tbd: Bool = false,
                      team: String = "Celtics") -> KyroSportsGame {
        let awayTeam = KyroSportsTeam(id: "a\(rawID)", league: league, abbreviation: "NYK", nickname: "Knicks", location: "New York")
        let homeTeam = KyroSportsTeam(id: "h\(rawID)", league: league, abbreviation: "BOS", nickname: team, location: "Boston")
        return KyroSportsGame(id: KyroGameID(provider: "espn", league: league, rawID: rawID), league: league,
                              startTime: now, status: status,
                              home: KyroGameTeam(team: homeTeam, score: home),
                              away: KyroGameTeam(team: awayTeam, score: away),
                              isStartTimeTBD: tbd)
    }

    // MARK: Navigation

    func testSportsIsATopLevelRootAfterLiveTV() {
        XCTAssertEqual(TVPrimaryMenuProjection.roots(for: [], libraries: []), [.home, .liveTV, .sports, .radio])
        XCTAssertEqual(TVRootDestination.sports.title, "Sports")
        XCTAssertNotEqual(TVRootDestination.sports, TVRootDestination.liveTV)
        XCTAssertNotEqual(TVRootDestination.sports.hashValue, TVRootDestination.liveTV.hashValue)
    }

    func testRadioIsATopLevelRootAfterSports() {
        XCTAssertEqual(TVRootDestination.radio.title, "Radio")
        XCTAssertFalse(TVRootDestination.radio.belongsToMyStuff)
        let all: [TVRootDestination] = [.home, .liveTV, .sports, .radio, .recommendations, .calendar, .requests, .myStuff]
        XCTAssertEqual(Set(all.map(\.hashValue)).count, all.count)
    }

    // MARK: Feeds and data mapping

    private func page(live: [KyroSportsGame], schedule: [KyroSportsGame], loaded: [KyroSportsGame]? = nil,
                      favorites: Set<String> = []) -> TVSportsPage {
        TVSportsPage.make(live: live, schedule: schedule, loaded: loaded ?? schedule, favorites: favorites,
                          isBrowsingToday: true, now: now.addingTimeInterval(-60))
    }

    func testHeroShowsLiveEventsWithFollowedTeamsFirst() {
        let live = game("1", status: .live)
        let second = game("6", status: .live, team: "Lakers")
        let scheduled = game("2", status: .scheduled, home: nil, away: nil)
        let final = game("4", status: .final)
        let followed = Set([TVSportsFavorites.key(second.home.team)])
        let result = page(live: [live, second], schedule: [live, second, final, scheduled], favorites: followed)
        XCTAssertEqual(result.hero.map(\.id), [second.id, live.id])
        XCTAssertEqual(result.favorites.map(\.id), [second.id])
        XCTAssertEqual(result.day.map(\.id), [scheduled.id])
        XCTAssertEqual(result.results.map(\.id), [final.id])
    }

    func testHeroNeverShowsAFinishedEvent() {
        let scheduled = game("2", status: .scheduled, home: nil, away: nil)
        let final = game("4", status: .final)
        XCTAssertEqual(page(live: [], schedule: [final, scheduled]).hero.map(\.id), [scheduled.id])
        XCTAssertTrue(page(live: [], schedule: [final]).hero.isEmpty)
    }

    func testCarouselKeepsItsEventAcrossRefreshes() {
        let ids = ["1", "2", "3", "4"].map { game($0, status: .live).id }
        var carousel = TVSportsCarousel()
        carousel.reconcile(with: ids)
        carousel.step(1, in: ids)
        XCTAssertEqual(carousel.current, ids[1])
        // A refresh that reorders the events leaves the one on show alone.
        carousel.reconcile(with: [ids[3], ids[2], ids[1], ids[0]])
        XCTAssertEqual(carousel.current, ids[1])
        // When it ends, the event that took its place is next.
        carousel.reconcile(with: [ids[3], ids[2], ids[0]])
        XCTAssertEqual(carousel.current, ids[0])
        carousel.step(1, in: [ids[3], ids[2], ids[0]])
        XCTAssertEqual(carousel.current, ids[3], "wraps around")
        carousel.reconcile(with: [])
        XCTAssertNil(carousel.current)
        XCTAssertFalse(TVSportsCarousel.rotates(count: 3, isFocused: true, isCovered: false))
        XCTAssertFalse(TVSportsCarousel.rotates(count: 1, isFocused: false, isCovered: false))
        XCTAssertTrue(TVSportsCarousel.rotates(count: 3, isFocused: false, isCovered: false))
    }

    func testEmptyDaysAdvanceThroughTheBrowsableDaysOnly() {
        let today = calendar.startOfDay(for: now)
        let days = (-3...3).map { calendar.date(byAdding: .day, value: $0, to: today)! }
        XCTAssertEqual(TVSportsFeed.defaultDay(now: now, calendar: calendar), today)
        XCTAssertEqual(TVSportsFeed.nextDay(after: today, browseDays: days), days[4])
        XCTAssertNil(TVSportsFeed.nextDay(after: days[6], browseDays: days))
    }

    func testTeamColorsStayDarkEnoughForWhiteText() {
        for hex in ["FFFFFF", "#FFB81C", "00205B", "FDB927"] {
            let color = TVTeamColor.components(hex)
            XCTAssertNotNil(color, hex)
            XCTAssertGreaterThanOrEqual(1.05 / (TVTeamColor.luminance(color!) + 0.05), 4.5, hex)
        }
        XCTAssertNil(TVTeamColor.components("nope"))
    }

    func testOnlyLiveEventsStartPlaybackOnSelect() {
        XCTAssertEqual(TVSportsFeed.selectionAction(for: game("1", status: .live)), .play)
        for status in [KyroGameStatus.scheduled, .final, .postponed, .canceled, .suspended] {
            XCTAssertEqual(TVSportsFeed.selectionAction(for: game("2", status: status)), .openDetails, "\(status)")
        }
    }

    func testStartTextNeverInventsAClockTime() {
        let timed = TVSportsFormat.startText(game("1", status: .scheduled))
        let tbd = TVSportsFormat.startText(game("2", status: .scheduled, tbd: true))
        XCTAssertFalse(timed.contains("TBD"))
        XCTAssertTrue(tbd.contains("Time TBD"))
        XCTAssertEqual(TVSportsFormat.statusText(game("3", status: .final)), "Final")
    }

    // MARK: Playback banner

    func testBannerShowsProgressAndOffersCancelWhileTuning() {
        let searching = TVSportsPlaybackBanner.make(for: .searching(game("1", status: .live).id))
        XCTAssertEqual(searching?.showsCancel, true)
        XCTAssertEqual(searching?.isError, false)
        let connecting = TVSportsPlaybackBanner.make(for: .connecting(channelName: "Arena 1", attempt: 2, total: 3))
        XCTAssertEqual(connecting?.message, "Connecting to Arena 1 (2 of 3)…")
        XCTAssertEqual(TVSportsPlaybackBanner.make(for: .connecting(channelName: "Arena 1", attempt: 1, total: 1))?.message,
                       "Connecting to Arena 1…")
    }

    func testBannerHidesWhenIdleOrPresentedAndOffersRetryWhenUnavailable() {
        XCTAssertNil(TVSportsPlaybackBanner.make(for: .idle))
        XCTAssertNil(TVSportsPlaybackBanner.make(for: .presented))
        let g = game("1", status: .live)
        let result = KyroSportsStreamMatchResult(confidence: .low, matches: [], manualSearchQuery: "", guideWasStale: false,
                                                 indexWasCancelled: false)
        let unavailable = TVSportsPlaybackBanner.make(for: .unavailable(g, result, message: ""))
        XCTAssertEqual(unavailable?.showsRetry, true)
        XCTAssertEqual(unavailable?.isError, true)
        XCTAssertEqual(unavailable?.message, "No matching stream is available for this event.")
        XCTAssertEqual(TVSportsPlaybackBanner.make(for: .exhausted(g, result))?.showsRetry, true)
    }

    // MARK: Refresh policy

    func testPollingNeverRunsFromFocusAndPausesWhilePlayerIsUp() {
        XCTAssertFalse(TVSportsPolling.shouldRefresh(playerIsPresented: true, isRefreshing: false))
        XCTAssertFalse(TVSportsPolling.shouldRefresh(playerIsPresented: false, isRefreshing: true))
        XCTAssertTrue(TVSportsPolling.shouldRefresh(playerIsPresented: false, isRefreshing: false))
        XCTAssertEqual(TVSportsPolling.delay(storeInterval: nil), TVSportsPolling.idleCheckSeconds)
        XCTAssertEqual(TVSportsPolling.delay(storeInterval: 1), 10, "never polls faster than every 10 seconds")
        XCTAssertEqual(TVSportsPolling.delay(storeInterval: 45), 45)
    }

    // MARK: Shared data layer on tvOS

    func testSharedStoreIsOneInstanceSoReentryReusesItsCache() {
        XCTAssertTrue(TVSportsStores.hub === TVSportsStores.hub)
        XCTAssertTrue(TVSportsStores.details === TVSportsStores.details)
    }

    func testAllLeaguesTheIPhoneOffersAreSelectableOnTV() {
        let ids = Set(KyroSportsCategory.filterOrder.map(\.rawValue))
        for league in ["nfl", "nba", "nhl", "mlb", "collegeFootball", "atp", "wta", "soccer"] {
            XCTAssertTrue(ids.contains(league), league)
        }
    }
}
#endif
