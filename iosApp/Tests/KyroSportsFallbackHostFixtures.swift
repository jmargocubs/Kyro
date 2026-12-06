#if KYRO_SMART_STREAM_HOST_CHECKS
// Minimal app-boundary types so the standalone runner can exercise the real Sports coordinator
// without linking the tvOS engine or guide backends. SiloTVTests use the full production types.
import Foundation

struct LiveTVChannel: Equatable, Sendable {
    let id: String
    let name: String
}

enum LiveTVPlaybackState { case stopped, connecting, playing, buffering, paused, failed }

struct KyroSportsStreamMatch: Equatable, Sendable {
    let channel: LiveTVChannel
}

struct KyroSportsStreamMatchResult: Equatable, Sendable {
    let matches: [KyroSportsStreamMatch]
    var overflowMatches: [KyroSportsStreamMatch] = []
    var possibleBroadcasters: [KyroSportsStreamMatch] = []
    var autoPlayCandidates: [KyroSportsStreamMatch] = []
    var attemptStatuses: [String: KyroSportsStreamStatus] = [:]
    var choiceDidNotPlay = false
}

enum KyroSportsStreamMatcher {
    static let maximumAutoPlayCandidates = 3
    static let maximumOverflowMatches = 50
}

typealias KyroGameID = String
struct KyroSportsGame: Equatable, Sendable { let id: KyroGameID }
enum KyroSportsPlaybackEligibility { static func isInProgress(_ game: KyroSportsGame) -> Bool { true } }

@MainActor
protocol LiveTVScheduling {
    var now: Double { get }
    func schedule(after seconds: Double, _ action: @escaping @MainActor @Sendable () -> Void) -> LiveTVTimerHandle
}

@MainActor
struct LiveTVTimerHandle { func cancel() {} }

@MainActor
final class HostSportsScheduler: LiveTVScheduling {
    var now = 0.0
    // Deliberately keeps canceled callbacks so tests can deliver one after the generation changes.
    var pending: [@MainActor @Sendable () -> Void] = []
    func schedule(after seconds: Double, _ action: @escaping @MainActor @Sendable () -> Void) -> LiveTVTimerHandle {
        pending.append(action)
        return LiveTVTimerHandle()
    }
}

@MainActor
final class HostSportsDriver: KyroSportsPlaybackDriving {
    var sportsPlaybackState = LiveTVPlaybackState.stopped
    var sportsPlaybackChannelID: String?
    var sportsPlaybackFailureIsTerminal = false
    var starts: [String] = []
    var timedOut: [String] = []
    var stops = 0

    func sportsResolve(_ channel: LiveTVChannel) -> LiveTVChannel? { channel }
    func sportsStartPlayback(_ channel: LiveTVChannel) {
        starts.append(channel.id)
        sportsPlaybackState = .connecting
        sportsPlaybackChannelID = channel.id
    }
    func sportsPresentPlayer(_ channel: LiveTVChannel) {}
    func sportsRetunePresentedPlayer(_ channel: LiveTVChannel) -> Bool { false }
    func sportsStopPlayback() { stops += 1; sportsPlaybackState = .stopped }
    func sportsStartupTimedOut(channelID: String) { timedOut.append(channelID) }
}
#endif
