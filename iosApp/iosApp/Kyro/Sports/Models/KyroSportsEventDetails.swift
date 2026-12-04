import Foundation

/// A provider-verified detail record for the exact event selected in Sports Hub.
/// Detail records never participate in playback; a failed request only changes
/// the Game/Stats/News content below the pinned player.
struct KyroSportsEventDetails: Equatable, Sendable {
    let gameID: KyroGameID
    let providerEventID: String
    let teamStatistics: [KyroSportsTeamBoxScore]
    let playerBoxScores: [KyroSportsPlayerTeamBoxScore]
    let matchEvents: [KyroSportsMatchEvent]
    let news: [KyroSportsNewsItem]
    /// Build 68: what `teamStatistics` and `playerBoxScores` describe, from the response's own
    /// status. Before the start both are empty and season figures live in `pregame`.
    var statisticsPhase: KyroSportsStatisticsPhase = .unknown
    /// Build 68: records, standings, recent form, meetings, leaders and season statistics, present
    /// only while the event has not started.
    var pregame: KyroSportsPregameContext? = nil

    var hasStatistics: Bool {
        teamStatistics.contains { !$0.statistics.isEmpty }
            || playerBoxScores.contains { $0.groups.contains { !$0.athletes.isEmpty } }
    }
}

struct KyroSportsMatchEvent: Identifiable, Equatable, Sendable {
    let id: String
    let clock: String?
    let kind: String
    let teamID: String?
    let playerNames: [String]
}

struct KyroSportsStatistic: Identifiable, Equatable, Sendable {
    let label: String
    let value: String

    var id: String { label }
}

struct KyroSportsTeamBoxScore: Identifiable, Equatable, Sendable {
    let providerTeamID: String
    let abbreviation: String
    let displayName: String
    let homeAway: String?
    let statistics: [KyroSportsStatistic]

    var id: String { providerTeamID }
}

struct KyroSportsPlayerTeamBoxScore: Identifiable, Equatable, Sendable {
    let providerTeamID: String
    let abbreviation: String
    let displayName: String
    let groups: [KyroSportsPlayerStatGroup]

    var id: String { providerTeamID }
}

struct KyroSportsPlayerStatGroup: Identifiable, Equatable, Sendable {
    let name: String
    let labels: [String]
    let athletes: [KyroSportsPlayerStatLine]

    var id: String { name }
}

/// A slice of a player group that fits one labelled table on a television.
struct KyroSportsPlayerStatTable: Identifiable, Equatable, Sendable {
    struct Row: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
        let values: [String]
    }

    let id: Int
    let labels: [String]
    let rows: [Row]
}

extension KyroSportsPlayerStatGroup {
    /// Every labelled column, split so no table is wider than `maximumColumns`. A number without
    /// a label means nothing, so an unlabelled group yields one table of names only.
    func tables(maximumColumns: Int) -> [KyroSportsPlayerStatTable] {
        let width = max(1, maximumColumns)
        let starts = labels.isEmpty ? [0] : Array(stride(from: 0, to: labels.count, by: width))
        return starts.map { start in
            let end = min(start + width, labels.count)
            return KyroSportsPlayerStatTable(
                id: start,
                labels: Array(labels[start..<end]),
                rows: athletes.map { athlete in
                    .init(id: athlete.id, name: athlete.displayName, values: (start..<end).map {
                        $0 < athlete.values.count ? athlete.values[$0] : "–"
                    })
                })
        }
    }
}

struct KyroSportsPlayerStatLine: Identifiable, Equatable, Sendable {
    let providerAthleteID: String
    let displayName: String
    let shortName: String?
    let position: String?
    let starter: Bool
    let values: [String]

    var id: String { providerAthleteID }
}

struct KyroSportsNewsItem: Identifiable, Equatable, Sendable {
    enum Relevance: Int, Equatable, Sendable {
        /// Build 64: names the event's tournament but neither player (tennis).
        case tournament = 0
        case team = 1
        case matchup = 2
        case event = 3
    }

    let id: String
    let headline: String
    let publishedAt: Date?
    let url: URL
    let source: String
    let relevance: Relevance
    /// Build 68: ESPN's own preview of this event (the summary's `article` before the start).
    var isPreview = false
}

enum KyroSportsEventDetailError: Error, Equatable, Sendable {
    case unsupportedLeague
    case eventNotMatched
    case unavailable
    /// The provider answered and declined (HTTP 401, 403 or 451), which a VPN can cause.
    case refused
    case malformedResponse
    case cancelled

    var userMessage: String {
        switch self {
        case .unsupportedLeague:
            "Detailed box scores are not available for this sport yet."
        case .eventNotMatched:
            "Kyro could not safely match details to this event."
        case .unavailable:
            "Event details are unavailable right now."
        case .refused:
            "ESPN refused this request. A VPN or network filter can cause that."
        case .malformedResponse:
            "The event details could not be read."
        case .cancelled:
            ""
        }
    }
}
