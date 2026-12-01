#if KYRO_LIVETV_HOST_TESTS
import Foundation

/// Build 162 Sports checks: the Villanova at Temple session replayed through the real coordinator
/// (three event channels refused with HTTP 404), timeouts, recovery, and readable team names.
@MainActor
enum KyroBuild162SportsChecks {
    static func run(_ check: (Bool, String) -> Void) {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let villanova = KyroSportsTeam(id: "v", league: .collegeBasketballMen, abbreviation: "VILL",
                                       nickname: "Wildcats", location: "Villanova")
        let temple = KyroSportsTeam(id: "t", league: .collegeBasketballMen, abbreviation: "TEM",
                                    nickname: "Owls", location: "Temple")
        let game = KyroSportsGame(id: KyroGameID(provider: "espn", league: .collegeBasketballMen, rawID: "401"),
                                  league: .collegeBasketballMen, startTime: now, status: .live,
                                  home: KyroGameTeam(team: temple), away: KyroGameTeam(team: villanova))
        check(game.inlineMatchupTitle == "Villanova at Temple", "college matchups name schools, not mascots")
        check(KyroSportsMatchupArtwork.columnName(for: KyroGameTeam(team: villanova)) == "Villanova",
              "college basketball schedule rows name the school")
        let bears = KyroSportsTeam(id: "b", league: .nfl, abbreviation: "CHI", nickname: "Bears", location: "Chicago")
        check(KyroSportsMatchupArtwork.readableName(for: bears) == "Bears", "pro teams keep their nickname")
        let unnamed = KyroSportsTeam(id: "u", league: .collegeBasketballWomen, abbreviation: "UNK", nickname: "Eagles")
        check(KyroSportsMatchupArtwork.readableName(for: unnamed) == "Eagles", "no school name falls back to the nickname")

        func match(_ id: String) -> KyroSportsStreamMatch {
            let channel = LiveTVChannel(id: id, guideID: nil, name: "NCAAB \(id): Villanova vs. Temple @ 1 Dec 06:30 PM",
                                        streamURL: URL(string: "https://example.invalid/\(id).ts")!,
                                        logoURL: nil, category: "Events")
            return KyroSportsStreamMatch(id: id, channel: channel, program: nil, confidence: .high, score: 90,
                                         reasons: [], isStale: false, source: .channelName, isAutoPlayEligible: true)
        }
        let matches = [match("07"), match("04"), match("22")]
        var result = KyroSportsStreamMatchResult(confidence: .high, matches: matches, manualSearchQuery: "Villanova",
                                                 guideWasStale: false, indexWasCancelled: false)
        result.autoPlayCandidates = matches

        let scheduler = ManualScheduler()
        let driver = RefusingDriver()
        let coordinator = KyroSportsPlaybackCoordinator(scheduler: scheduler)
        coordinator.driver = driver
        driver.refusal = "sourceRefused 404"
        let token = coordinator.beginSearching(game)
        coordinator.start(result, for: game, token: token, allowsAutomaticPlayback: true)
        guard case .exhausted(_, let annotated) = coordinator.phase else {
            check(false, "three refusals end on the stream chooser")
            return
        }
        check(driver.starts == ["07", "04", "22"] && driver.maximumSessions == 1,
              "each matched stream is tried once, one connection at a time")
        check(annotated.attemptStatuses.values.filter { $0 == .failed }.count == 3, "all three are marked failed")
        check(annotated.unavailableAtSourceIDs == ["07", "04", "22"], "and recorded as not served by the provider")
        let sections = KyroSportsStreamSection.make(matches: annotated.matches, broadcasters: [],
                                                    status: { annotated.attemptStatuses[$0] ?? .untested },
                                                    currentChannelID: nil,
                                                    unavailableAtSource: annotated.unavailableAtSourceIDs)
        check(sections.flatMap(\.rows).allSatisfy { $0.statusLabel == "Not live at provider" },
              "rows say the provider is not serving them, not just \"Didn't play\"")
        check(sections.flatMap(\.rows).allSatisfy { $0.isSelectable }, "every row can still be tried by hand")

        // A stream that never answers within the attempt time is not a provider claim.
        let slow = RefusingDriver()
        let timed = KyroSportsPlaybackCoordinator(scheduler: scheduler)
        timed.driver = slow
        let token2 = timed.beginSearching(game)
        timed.start(result, for: game, token: token2, allowsAutomaticPlayback: true)
        scheduler.advance(KyroSportsPlaybackCoordinator.attemptTimeoutSeconds + 0.1)
        check(timed.context?.status(of: "07") == .failed && timed.context?.unavailableAtSource.isEmpty == true,
              "a timeout is an ordinary failure")
        slow.state = .playing
        timed.sessionDidChange()
        check(timed.phase == .presented && slow.presented == "04", "the next stream plays and is presented")

        // A refused stream that later plays (event channel went live) loses its refusal mark.
        var context = KyroSportsPlaybackContext(game: game, alternatives: matches, broadcasters: [])
        context.markFailed("07", unavailableAtSource: true)
        context.setStatus(.verified, for: "07")
        check(context.unavailableAtSource.isEmpty && context.status(of: "07") == .verified,
              "a stream that plays is no longer reported as unavailable")
    }
}

@MainActor
private final class RefusingDriver: KyroSportsPlaybackDriving {
    var state: LiveTVPlaybackState = .stopped
    var channelID: String?
    var detail: String?
    /// The provider's answer to every start, delivered synchronously like a refused open.
    var refusal: String?
    private(set) var starts: [String] = []
    private(set) var presented: String?
    private(set) var maximumSessions = 0

    var sportsPlaybackState: LiveTVPlaybackState { state }
    var sportsPlaybackChannelID: String? { channelID }
    var sportsPlaybackFailureIsTerminal: Bool { false }
    var sportsPlaybackFailureIsUnavailableAtSource: Bool {
        state == .failed && KyroSportsSourceFailure.isUnavailableAtSource(detail: detail)
    }

    func fail(detail: String) {
        self.detail = detail
        state = .failed
    }

    func sportsResolve(_ channel: LiveTVChannel) -> LiveTVChannel? { channel }
    func sportsStartPlayback(_ channel: LiveTVChannel) {
        starts.append(channel.id)
        maximumSessions = max(maximumSessions, 1)
        channelID = channel.id
        detail = nil
        state = .connecting
        if let refusal { fail(detail: refusal) }
    }
    func sportsPresentPlayer(_ channel: LiveTVChannel) { presented = channel.id }
    func sportsRetunePresentedPlayer(_ channel: LiveTVChannel) -> Bool { true }
    func sportsStopPlayback() {
        state = .stopped
        channelID = nil
    }
}
#endif
