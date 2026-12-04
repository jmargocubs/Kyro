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

/// What replaces the day's games when there are none to show.
struct TVSportsDayNotice: Equatable {
    var title: String
    var message: String?
    var symbol = "calendar"
    var isLoading = false
    var canRetry = false

    static func make(coverage: KyroSportsDateCoverage, empty: KyroSportsDashboardEmptyState,
                     isLoading: Bool, hasOtherEvents: Bool) -> TVSportsDayNotice {
        if isLoading { return TVSportsDayNotice(title: "Loading events", isLoading: true) }
        switch coverage {
        case .games:
            return TVSportsDayNotice(title: "Nothing else is scheduled for this day")
        case .empty where hasOtherEvents:
            return TVSportsDayNotice(title: "Nothing is scheduled for this day")
        case .empty, .outsideFeed:
            return TVSportsDayNotice(title: empty.title, message: empty.message, symbol: empty.symbolName)
        case .unavailable, .failed, .offline:
            return TVSportsDayNotice(title: empty.title, message: empty.message, symbol: empty.symbolName, canRetry: true)
        }
    }
}

/// Why an event tab is empty. A failed request never reads as missing statistics.
struct TVSportsDetailNotice: Equatable {
    let text: String
    var isLoading = false
    var canRetry = false

    static func make(tab: TVSportsDetailTab, status: KyroGameStatus, phase: KyroSportsEventDetailStore.Phase,
                     hasDetails: Bool) -> TVSportsDetailNotice? {
        switch phase {
        case .idle, .loading:
            if !hasDetails { return TVSportsDetailNotice(text: "Loading event details", isLoading: true) }
        case .failed(.unsupportedLeague):
            return tab == .overview ? nil : TVSportsDetailNotice(text: KyroSportsEventDetailError.unsupportedLeague.userMessage)
        case .failed(let error):
            if !hasDetails { return TVSportsDetailNotice(text: error.userMessage, canRetry: true) }
        case .loaded: break
        }
        switch tab {
        case .overview, .streams: return nil
        case .news: return TVSportsDetailNotice(text: "There is no news for this event.")
        case .stats, .players:
            let kind = tab == .stats ? "Team" : "Player"
            return TVSportsDetailNotice(text: status.isScheduled
                ? "\(kind) statistics appear once the game starts."
                : "\(kind) statistics aren’t published for this event.")
        }
    }
}

/// Two teams' figures matched by label, in the away team's order, then what only the home team has.
enum TVSportsComparison {
    struct Row: Identifiable, Equatable {
        let label: String
        let left: String
        let right: String
        var id: String { label }
    }

    static func rows(_ left: [KyroSportsStatistic], _ right: [KyroSportsStatistic]) -> [Row] {
        let leftValues = Dictionary(left.map { ($0.label, $0.value) }, uniquingKeysWith: { first, _ in first })
        let rightValues = Dictionary(right.map { ($0.label, $0.value) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        return (left + right).compactMap { statistic in
            guard seen.insert(statistic.label).inserted else { return nil }
            return Row(label: statistic.label, left: leftValues[statistic.label] ?? "–",
                       right: rightValues[statistic.label] ?? "–")
        }
    }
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
