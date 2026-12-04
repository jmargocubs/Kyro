import XCTest
@testable import Silo

/// tvOS redesign Phase 1: the confirmed Sports Hub faults.
final class KyroSportsPhase1Tests: XCTestCase {
    private let nflPath = "/apis/site/v2/sports/football/nfl/scoreboard"
    private var emptyDay: Data { Data(#"{"leagues":[],"events":[]}"#.utf8) }

    private func fixture(_ name: String) throws -> Data {
        let bundled = Bundle(for: Self.self).url(forResource: name, withExtension: "json")
        let sourceRelative = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/ESPN/\(name).json")
        return try Data(contentsOf: try XCTUnwrap(bundled ?? sourceRelative))
    }

    private func date(_ iso: String) throws -> Date {
        try XCTUnwrap(ISO8601DateFormatter().date(from: iso))
    }

    private func centralCalendar() throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Chicago"))
        return calendar
    }

    private func provider(gameDayData: Data) throws -> ESPNSportsProvider {
        let transport = StubESPNTransport()
        transport.set(.init(data: try fixture("espn_nfl_schedule_week8_9")), leaguePath: nflPath, dates: "2026")
        transport.set(.init(data: gameDayData), leaguePath: nflPath, dates: "20261101")
        transport.set(.init(data: emptyDay), leaguePath: nflPath, dates: "20261102")
        return ESPNSportsProvider(client: ESPNAPIClient(transport: transport), calendar: try centralCalendar())
    }

    /// 11:30 PM Central on game day is already tomorrow in ESPN's Eastern calendar.
    func testLateNightKeepsESPNWhenEasternHasRolledOver() async throws {
        let provider = try provider(gameDayData: fixture("espn_nfl_finals_week8"))
        let output = try await provider.fetchNFLWindow(now: date("2026-11-02T05:30:00Z"), force: false)
        XCTAssertEqual(output.provider, "espn")
        XCTAssertNil(output.refreshError)
        XCTAssertTrue(output.games.contains { $0.id.rawID == "401873026" && $0.status == .final })
    }

    func testAnEmptyResponseForAKnownGameDayStillFallsBack() async throws {
        let provider = try provider(gameDayData: emptyDay)
        do {
            _ = try await provider.fetchNFLWindow(now: date("2026-11-02T05:30:00Z"), force: false)
            XCTFail("an empty game day is not authoritative")
        } catch {
            XCTAssertEqual(error as? KyroSportsDataError, .malformedResponse)
        }
    }

    private func sleeperGame() throws -> KyroSportsGame {
        func team(_ abbreviation: String) -> KyroGameTeam {
            KyroGameTeam(team: KyroSportsTeam(id: "sleeper.\(abbreviation)", league: .nfl,
                                              abbreviation: abbreviation, nickname: abbreviation))
        }
        return KyroSportsGame(id: KyroGameID(provider: "sleeper", league: .nfl, rawID: "s1"), league: .nfl,
                              startTime: try date("2026-11-01T18:00:00Z"), status: .final,
                              home: team("BUF"), away: team("MIA"))
    }

    private func detailError(_ transport: StubESPNTransport) async throws -> KyroSportsEventDetailError? {
        do {
            _ = try await ESPNEventDetailClient(transport: transport).fetchDetails(for: sleeperGame())
            return nil
        } catch {
            return error as? KyroSportsEventDetailError
        }
    }

    func testAFailedLookupIsNotReportedAsAMismatch() async throws {
        let transport = StubESPNTransport()
        transport.setFailure(KyroSportsDataError.offline)
        let offline = try await detailError(transport)
        XCTAssertEqual(offline, .unavailable)
        transport.setFailure(KyroSportsDataError.cancelled)
        let cancelled = try await detailError(transport)
        XCTAssertEqual(cancelled, .cancelled)
    }

    func testAScoreboardWithoutTheEventIsStillRejected() async throws {
        let transport = StubESPNTransport()
        transport.set(.init(data: emptyDay))
        let error = try await detailError(transport)
        XCTAssertEqual(error, .eventNotMatched)
    }

    func testCancellingOneCallerLeavesTheSharedRequestForTheOther() async throws {
        let transport = StubESPNTransport()
        transport.set(.init(data: emptyDay, delay: .milliseconds(300)))
        let client = ESPNAPIClient(transport: transport)
        let first = Task { try await client.fetchScoreboard(league: .nfl, dates: "20261101", policy: .today) }
        let second = Task { try await client.fetchScoreboard(league: .nfl, dates: "20261101", policy: .today) }
        try await Task.sleep(for: .milliseconds(100))
        first.cancel()
        let payload = try await second.value
        XCTAssertTrue(payload.response.events.isEmpty)
        XCTAssertEqual(transport.requestCount(), 1)
    }

    private func group(labels: [String], values: [String]) -> KyroSportsPlayerStatGroup {
        KyroSportsPlayerStatGroup(name: "Skaters", labels: labels, athletes: [
            KyroSportsPlayerStatLine(providerAthleteID: "1", displayName: "A", shortName: nil,
                                     position: nil, starter: true, values: values)
        ])
    }

    func testEveryColumnKeepsItsLabelAcrossTables() {
        let tables = group(labels: ["G", "A", "SOG", "TOI", "PIM"], values: ["1", "2", "3", "4"])
            .tables(maximumColumns: 2)
        XCTAssertEqual(tables.map(\.labels), [["G", "A"], ["SOG", "TOI"], ["PIM"]])
        XCTAssertEqual(tables.map { $0.rows[0].values }, [["1", "2"], ["3", "4"], ["–"]])
    }

    func testUnlabelledNumbersAreNotShown() {
        let tables = group(labels: [], values: ["31", "23"]).tables(maximumColumns: 12)
        XCTAssertEqual(tables.count, 1)
        XCTAssertEqual(tables[0].rows[0].values, [])
    }
}
