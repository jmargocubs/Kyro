#if os(tvOS)
import Foundation

// Pure presentation rules for the Apple TV Sports Hub. No SwiftUI here, so the
// feed filtering, playback banner and focus restoration are unit-testable. Data,
// provider fallback, caching, stream matching and playback stay in the shared
// `KyroSportsHubStore`, `KyroSportsStreamMatcher` and `KyroSportsPlaybackCoordinator`.

/// What the Sports landing page shows: one featured event, everything else that is live, then the
/// chosen day's schedule. An event appears once.
struct TVSportsPage: Equatable {
    let featured: KyroSportsGame?
    let live: [KyroSportsGame]
    let day: [KyroSportsGame]

    /// The featured event is live whenever anything is. Otherwise it is the day's next event, then
    /// its latest result, so the page never opens on an empty hero while the day has events.
    static func make(live: [KyroSportsGame], schedule: [KyroSportsGame]) -> TVSportsPage {
        let liveIDs = Set(live.map(\.id))
        let rest = schedule.filter { !liveIDs.contains($0.id) }
        let upcoming = rest.filter { $0.status.isScheduled }
        let other = rest.filter { !$0.status.isScheduled }
        let featured = live.first ?? upcoming.first ?? other.first
        return TVSportsPage(featured: featured,
                            live: live.filter { $0.id != featured?.id },
                            day: (upcoming + other).filter { $0.id != featured?.id })
    }

    var games: [KyroSportsGame] { (featured.map { [$0] } ?? []) + live + day }
}

enum TVSportsFeed {
    /// The day a feed opens on.
    static func defaultDay(now: Date, calendar: Calendar) -> Date { calendar.startOfDay(for: now) }

    /// The next browsable day after `day`, used to skip days without events on entry.
    static func nextDay(after day: Date, browseDays: [Date]) -> Date? {
        browseDays.sorted().first { $0 > day }
    }

    /// A live event starts playback on select. Everything else opens its details.
    static func selectionAction(for game: KyroSportsGame) -> SelectionAction {
        KyroSportsPlaybackEligibility.isInProgress(game) ? .play : .openDetails
    }

    enum SelectionAction: Equatable { case play, openDetails }
}

/// What the feed shows above the grid while a Sports event is being tuned.
struct TVSportsPlaybackBanner: Equatable {
    let message: String
    let isError: Bool
    /// Cancel is offered while a search or attempt is running; Retry once it has failed.
    let showsCancel: Bool
    let showsRetry: Bool

    static func make(for phase: KyroSportsPlaybackCoordinator.Phase) -> TVSportsPlaybackBanner? {
        switch phase {
        case .idle, .presented:
            return nil
        case .searching:
            return TVSportsPlaybackBanner(message: "Finding a stream…", isError: false, showsCancel: true, showsRetry: false)
        case .connecting(let channelName, let attempt, let total):
            let progress = total > 1 ? " (\(attempt) of \(total))" : ""
            return TVSportsPlaybackBanner(message: "Connecting to \(channelName)\(progress)…", isError: false,
                                          showsCancel: true, showsRetry: false)
        case .exhausted:
            return TVSportsPlaybackBanner(
                message: "None of the matching streams played. Open event details to choose another.",
                isError: true, showsCancel: false, showsRetry: true)
        case .unavailable(_, _, let message):
            return TVSportsPlaybackBanner(
                message: message.isEmpty ? "No matching stream is available for this event." : message,
                isError: true, showsCancel: false, showsRetry: true)
        }
    }
}

/// Remembers the focused event so returning from details or the player lands on the same card.
struct TVSportsFocusMemory: Equatable {
    private(set) var lastGameID: KyroGameID?

    mutating func remember(_ id: KyroGameID) { lastGameID = id }

    /// The remembered card if it is still in the list, otherwise the first.
    func restoreTarget(visible: [KyroGameID]) -> KyroGameID? {
        if let lastGameID, visible.contains(lastGameID) { return lastGameID }
        return visible.first
    }
}

/// Poll scheduling: score refreshes follow the shared refresh policy, pause while a player is
/// on screen, and never run from focus changes.
enum TVSportsPolling {
    static let idleCheckSeconds: TimeInterval = 60

    static func delay(storeInterval: TimeInterval?) -> TimeInterval {
        storeInterval.map { max($0, 10) } ?? idleCheckSeconds
    }

    static func shouldRefresh(playerIsPresented: Bool, isRefreshing: Bool) -> Bool {
        !playerIsPresented && !isRefreshing
    }
}
#endif
