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
        let rows = TVLiveTVLandingRow.rows(favorites: [visible[7]], recents: [], visible: visible)
        XCTAssertEqual(rows.first?.title, "Favorites")
        XCTAssertEqual(rows.count, 1 + TVLiveTVLandingRow.categoryLimit)
        XCTAssertTrue(rows.allSatisfy { !$0.channels.isEmpty && $0.channels.count <= TVLiveTVLandingRow.channelLimit })
        XCTAssertTrue(rows.contains { $0.title == "Category 7" }, "the viewer's own category comes first")
    }

    func testAnEmptyCatalogHasNoLandingRows() {
        XCTAssertTrue(TVLiveTVLandingRow.rows(favorites: [], recents: [], visible: []).isEmpty)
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
        let failed = TVLivePlayerAction.available(state: .failed, canRetry: true, isFavorite: true, hasOptions: false)
        XCTAssertEqual(failed.first, .retry)
        XCTAssertTrue(failed.contains(.unfavorite))
        XCTAssertFalse(failed.contains(.options))
        XCTAssertFalse(TVLivePlayerAction.available(state: .playing, canRetry: true, isFavorite: false, hasOptions: true)
            .contains(.retry))
    }

    // MARK: Series page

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
