#if os(tvOS)
import Foundation

// Pure presentation rules for the Apple TV Sports Hub. No SwiftUI here, so the
// feed filtering, playback banner and focus restoration are unit-testable. Data,
// provider fallback, caching, stream matching and playback stay in the shared
// `KyroSportsHubStore`, `KyroSportsStreamMatcher` and `KyroSportsPlaybackCoordinator`.

/// What the Sports page shows, in order: the rotating hero, everything live, the viewer's teams,
/// the chosen day and recent results.
struct TVSportsPage: Equatable {
    static let heroLimit = 8
    static let upcomingHeroLimit = 5
    static let resultLimit = 8
    static let resultAge: TimeInterval = 3 * 24 * 60 * 60

    var hero: [KyroSportsGame] = []
    var live: [KyroSportsGame] = []
    var favorites: [KyroSportsGame] = []
    var day: [KyroSportsGame] = []
    var results: [KyroSportsGame] = []

    /// `loaded` is every event of the chosen sport the store holds, whatever its day.
    static func make(live: [KyroSportsGame], schedule: [KyroSportsGame], loaded: [KyroSportsGame],
                     favorites: Set<String>, isBrowsingToday: Bool, now: Date) -> TVSportsPage {
        func follows(_ game: KyroSportsGame) -> Bool { TVSportsFavorites.includes(game, in: favorites) }
        /// The viewer's teams first, otherwise in the given order.
        func ranked(_ games: [KyroSportsGame]) -> [KyroSportsGame] {
            games.filter(follows) + games.filter { !follows($0) }
        }
        let started = { (game: KyroSportsGame) in game.startTime ?? .distantPast }
        let upcoming = loaded.filter { $0.status.isScheduled && started($0) > now }.sorted { started($0) < started($1) }
        let finals = loaded.filter { $0.status.isFinal && now.timeIntervalSince(started($0)) < resultAge }
            .sorted { started($0) > started($1) }
        let liveIDs = Set(live.map(\.id))
        let rest = schedule.filter { !liveIDs.contains($0.id) }

        var page = TVSportsPage()
        // Finished events never lead the page.
        page.hero = live.isEmpty ? Array(ranked(upcoming).prefix(upcomingHeroLimit)) : Array(ranked(live).prefix(heroLimit))
        page.live = live.count > 1 ? ranked(live) : []
        // One event per followed team: the one on now, the next one, or the last result.
        var shown = Set<KyroGameID>()
        var teams = Set<String>()
        for game in live + upcoming + finals where follows(game) {
            let keys = Set(TVSportsFavorites.keys(game)).intersection(favorites)
            guard !keys.isSubset(of: teams) else { continue }
            teams.formUnion(keys)
            if shown.insert(game.id).inserted { page.favorites.append(game) }
        }
        page.day = rest.filter { $0.status.isScheduled } + rest.filter { !$0.status.isScheduled && !(isBrowsingToday && $0.status.isFinal) }
        let dayIDs = Set(page.day.map(\.id))
        page.results = Array(ranked(finals).filter { !dayIDs.contains($0.id) }.prefix(resultLimit))
        return page
    }

    var games: [KyroSportsGame] { hero + live + favorites + day + results }
}

/// The hero's position. The event on show is remembered by identity, so a refresh that reorders,
/// adds or ends other events never swaps it.
struct TVSportsCarousel: Equatable {
    static let seconds: TimeInterval = 9

    private(set) var current: KyroGameID?
    private var index = 0

    func position(in ids: [KyroGameID]) -> Int? {
        if let current, let position = ids.firstIndex(of: current) { return position }
        return ids.isEmpty ? nil : min(index, ids.count - 1)
    }

    /// After a refresh. An event that ended gives its place to the one that followed it.
    mutating func reconcile(with ids: [KyroGameID]) {
        index = position(in: ids) ?? 0
        current = ids.indices.contains(index) ? ids[index] : nil
    }

    mutating func step(_ offset: Int, in ids: [KyroGameID]) {
        guard !ids.isEmpty else { return }
        let next = (position(in: ids) ?? 0) + offset
        index = ((next % ids.count) + ids.count) % ids.count
        current = ids[index]
    }

    static func rotates(count: Int, isFocused: Bool, isCovered: Bool) -> Bool {
        count > 1 && !isFocused && !isCovered
    }
}

/// Teams the viewer follows, by league and name, so a schedule from another provider still matches.
enum TVSportsFavorites {
    static let storageKey = "tv.sports.favoriteTeams.v1"

    static func key(_ team: KyroSportsTeam) -> String { "\(team.league.rawValue)|\(team.fullName.lowercased())" }
    static func keys(_ game: KyroSportsGame) -> [String] { [key(game.away.team), key(game.home.team)] }
    static func includes(_ game: KyroSportsGame, in favorites: Set<String>) -> Bool {
        !favorites.isEmpty && keys(game).contains(where: favorites.contains)
    }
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
        case .exhausted(_, let result):
            // Experimental 6: with no confident match nothing is started, and the banner says so
            // instead of implying that streams were tried.
            return TVSportsPlaybackBanner(
                message: result.autoPlayCandidates.isEmpty
                    ? "No channel is confirmed to carry this game. Open event details to choose one yourself."
                    : "None of the matching streams played. Open event details to choose another.",
                isError: true, showsCancel: false, showsRetry: true)
        case .unavailable(_, _, let message):
            return TVSportsPlaybackBanner(
                message: message.isEmpty ? "No matching stream is available for this event." : message,
                isError: true, showsCancel: false, showsRetry: true)
        }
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
