#if os(iOS) || KYRO_NOTIFICATION_HOST_TESTS
import Foundation

// Build 151: the pure part of Kyro's notification system. Everything here is
// Foundation-only so it runs in the host checks without a simulator.
//
// Delivery kinds (see `KyroAlertDelivery`):
// - scheduled: a local notification iOS fires at a fixed time, even while
//   Kyro is suspended or closed (program, game and station reminders).
// - refresh: Kyro notices the event while it refreshes data, in the
//   foreground or in background refresh time iOS chooses to grant. Never
//   real time; may be late or skipped.
// - inApp: posted at the moment Kyro itself finishes something (a download).
// - remote: Apple Push from the Silo server. Only the server decides what it
//   sends; Kyro registers for it but cannot verify delivery on its own.

enum KyroAlertArea: String, CaseIterable, Identifiable, Sendable {
    case podcasts, sports, movies, series, liveTV, radio, general
    var id: String { rawValue }

    var title: String {
        switch self {
        case .podcasts: "Podcasts"
        case .sports: "Sports"
        case .movies: "Movies"
        case .series: "Series"
        case .liveTV: "Live TV"
        case .radio: "Radio"
        case .general: "General"
        }
    }

    var symbol: String {
        switch self {
        case .podcasts: "headphones"
        case .sports: "sportscourt"
        case .movies: "film"
        case .series: "tv"
        case .liveTV: "play.tv"
        case .radio: "radio"
        case .general: "bell"
        }
    }
}

enum KyroAlertDelivery: String, Sendable {
    case scheduled, refresh, inApp, remote

    var label: String {
        switch self {
        case .scheduled: "Scheduled Reminder"
        case .refresh: "Refresh-dependent"
        case .inApp: "On Completion"
        case .remote: "Remote Push"
        }
    }
}

/// Categories Kyro stores itself. Podcast new-episode alerts keep their
/// Build 144 switch in `KyroPodcastAutomation`; this list never duplicates it.
enum KyroAlertCategory: String, CaseIterable, Codable, Identifiable, Sendable {
    case podcastAutoDownloads, podcastDownloads
    case sportsUpcoming, sportsStart, sportsLive, sportsFinal
    case requestAvailable
    case seriesNewEpisodes
    case liveTVReminders
    case radioReminders
    case mediaDownloads, appUpdates

    var id: String { rawValue }

    var area: KyroAlertArea {
        switch self {
        case .podcastAutoDownloads, .podcastDownloads: .podcasts
        case .sportsUpcoming, .sportsStart, .sportsLive, .sportsFinal: .sports
        case .requestAvailable: .movies
        case .seriesNewEpisodes: .series
        case .liveTVReminders: .liveTV
        case .radioReminders: .radio
        case .mediaDownloads, .appUpdates: .general
        }
    }

    var delivery: KyroAlertDelivery {
        switch self {
        case .sportsUpcoming, .sportsStart, .liveTVReminders, .radioReminders: .scheduled
        case .sportsLive, .sportsFinal, .requestAvailable, .seriesNewEpisodes, .appUpdates: .refresh
        case .podcastAutoDownloads, .podcastDownloads, .mediaDownloads: .inApp
        }
    }

    var title: String {
        switch self {
        case .podcastAutoDownloads: "Automatic Download Finished"
        case .podcastDownloads: "Any Episode Download Finished"
        case .sportsUpcoming: "Upcoming Game Reminders"
        case .sportsStart: "Scheduled Start Reminders"
        case .sportsLive: "Game Started"
        case .sportsFinal: "Final Scores"
        case .requestAvailable: "Requested Titles Available"
        case .seriesNewEpisodes: "New Episodes of Followed Series"
        case .liveTVReminders: "Program Reminders"
        case .radioReminders: "Listening Reminders"
        case .mediaDownloads: "Movie & Episode Downloads"
        case .appUpdates: "Kyro X Updates"
        }
    }

    var detail: String {
        switch self {
        case .podcastAutoDownloads: "Episodes Kyro downloads for you."
        case .podcastDownloads: "Episodes you download yourself."
        case .sportsUpcoming: "Before each game, using your lead time."
        case .sportsStart: "At the scheduled start time."
        case .sportsLive: "When Kyro sees the game has begun."
        case .sportsFinal: "When Kyro sees the final score."
        case .requestAvailable: "Your requests, once they're on your server."
        case .seriesNewEpisodes: "New episodes of series you follow."
        case .liveTVReminders: "Programs you choose in the TV Guide."
        case .radioReminders: "Stations at times you choose."
        case .mediaDownloads: "Silo downloads that finish or fail."
        case .appUpdates: "New Kyro X builds in Nullsign. Never installed automatically."
        }
    }

    /// Categories that existed before Build 151 and stay on for listeners who
    /// already had them (download notifications were always on).
    static let defaults: Set<KyroAlertCategory> = [.mediaDownloads]
}

enum KyroAlertPreview: String, Codable, CaseIterable, Sendable {
    case full, generic
    var title: String { self == .full ? "Show Titles" : "Hide Titles" }
}

// MARK: - Quiet hours

/// Quiet hours are a fixed local wall-clock range. An end before the start
/// spans midnight (22:00–07:00). Equal start and end means no quiet hours.
///
/// Behavior is decided when Kyro schedules or posts a notification:
/// - Reminders you set yourself (program, game, station) are always delivered,
///   silently (no sound, Notification Center only) inside quiet hours.
/// - Automatic alerts follow `behavior`: delivered silently, or not delivered.
///   Nothing is held and delivered later, so nothing arrives out of date.
struct KyroQuietHours: Codable, Equatable, Sendable {
    enum Behavior: String, Codable, CaseIterable, Sendable {
        case silent, skip
        var title: String { self == .silent ? "Deliver Silently" : "Don't Deliver" }
    }

    var enabled = false
    var start = 22 * 60
    var end = 7 * 60
    var behavior: Behavior = .silent

    func contains(minute: Int) -> Bool {
        guard enabled, start != end else { return false }
        let m = ((minute % 1440) + 1440) % 1440
        return start < end ? (m >= start && m < end) : (m >= start || m < end)
    }

    func contains(_ date: Date, calendar: Calendar) -> Bool {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return contains(minute: (parts.hour ?? 0) * 60 + (parts.minute ?? 0))
    }

    enum Decision: Equatable { case deliver, silent, skip }

    func decision(at date: Date, calendar: Calendar, userScheduled: Bool) -> Decision {
        guard contains(date, calendar: calendar) else { return .deliver }
        if userScheduled { return .silent }
        return behavior == .silent ? .silent : .skip
    }

    static func label(minute: Int) -> String {
        String(format: "%02d:%02d", minute / 60, minute % 60)
    }
}

// MARK: - Followed content

struct KyroFollowedTeam: Codable, Hashable, Identifiable, Sendable {
    let league: String
    let teamID: String
    var name: String
    var abbreviation: String
    var id: String { league + "." + teamID }
}

struct KyroFollowedSeries: Codable, Hashable, Identifiable, Sendable {
    /// The server and profile the series belongs to. Never exported.
    let scope: String
    let contentID: String
    var title: String
    var id: String { scope + "|" + contentID }
}

// MARK: - Preferences

struct KyroNotificationPreferences: Codable, Equatable, Sendable {
    static let currentVersion = 1
    static let leadChoices = [5, 10, 15, 30, 60, 120, 1440]

    var version = currentVersion
    /// Master switch for every Kyro notification, including podcasts.
    var enabled = true
    var categories: Set<KyroAlertCategory> = KyroAlertCategory.defaults
    var quietHours = KyroQuietHours()
    var sound = true
    var preview: KyroAlertPreview = .full
    var sportsLeadMinutes = 30
    var liveTVLeadMinutes = 5
    var teams: [KyroFollowedTeam] = []
    /// Competitions (leagues) whose followed teams are muted.
    var mutedLeagues: Set<String> = []
    var series: [KyroFollowedSeries] = []
    /// Set the first time Build 151 saves preferences. Before it, download
    /// notifications were on whenever iOS permission was granted.
    var migrated = false
    /// Build 153: new-episode alerts only for shows set to On, instead of every
    /// subscription not set to Off. Per-show choices are kept either way.
    var podcastSelectedOnly = false

    /// Whether a show announces new episodes, given Build 144's master switch
    /// and per-show choice (nil inherits).
    func podcastNotifies(master: Bool, show choice: Bool?) -> Bool {
        guard master else { return false }
        return podcastSelectedOnly ? choice == true : (choice ?? true)
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decode(Int.self, forKey: .version)) ?? Self.currentVersion
        enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? true
        let raw = (try? c.decode([String].self, forKey: .categories)) ?? KyroAlertCategory.defaults.map(\.rawValue)
        categories = Set(raw.compactMap(KyroAlertCategory.init(rawValue:)))
        quietHours = (try? c.decode(KyroQuietHours.self, forKey: .quietHours)) ?? KyroQuietHours()
        sound = (try? c.decode(Bool.self, forKey: .sound)) ?? true
        preview = (try? c.decode(KyroAlertPreview.self, forKey: .preview)) ?? .full
        sportsLeadMinutes = Self.clampLead((try? c.decode(Int.self, forKey: .sportsLeadMinutes)) ?? 30)
        liveTVLeadMinutes = Self.clampLead((try? c.decode(Int.self, forKey: .liveTVLeadMinutes)) ?? 5)
        teams = Array(((try? c.decode([KyroFollowedTeam].self, forKey: .teams)) ?? []).prefix(Self.maxTeams))
        mutedLeagues = Set((try? c.decode([String].self, forKey: .mutedLeagues)) ?? [])
        series = Array(((try? c.decode([KyroFollowedSeries].self, forKey: .series)) ?? []).prefix(Self.maxSeries))
        migrated = (try? c.decode(Bool.self, forKey: .migrated)) ?? false
        podcastSelectedOnly = (try? c.decode(Bool.self, forKey: .podcastSelectedOnly)) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(categories.map(\.rawValue).sorted(), forKey: .categories)
        try c.encode(quietHours, forKey: .quietHours)
        try c.encode(sound, forKey: .sound)
        try c.encode(preview, forKey: .preview)
        try c.encode(sportsLeadMinutes, forKey: .sportsLeadMinutes)
        try c.encode(liveTVLeadMinutes, forKey: .liveTVLeadMinutes)
        try c.encode(teams, forKey: .teams)
        try c.encode(mutedLeagues.sorted(), forKey: .mutedLeagues)
        try c.encode(series, forKey: .series)
        try c.encode(migrated, forKey: .migrated)
        try c.encode(podcastSelectedOnly, forKey: .podcastSelectedOnly)
    }

    private enum CodingKeys: String, CodingKey {
        case version, enabled, categories, quietHours, sound, preview, sportsLeadMinutes, liveTVLeadMinutes
        case teams, mutedLeagues, series, migrated, podcastSelectedOnly
    }

    static let maxTeams = 24
    static let maxSeries = 20

    static func clampLead(_ value: Int) -> Int { min(max(value, 0), 1440) }

    func isOn(_ category: KyroAlertCategory) -> Bool { enabled && categories.contains(category) }

    mutating func set(_ category: KyroAlertCategory, _ on: Bool) {
        if on { categories.insert(category) } else { categories.remove(category) }
    }

    func follows(team: String, league: String) -> Bool {
        !mutedLeagues.contains(league) && teams.contains { $0.league == league && $0.teamID == team }
    }

    mutating func toggle(team: KyroFollowedTeam) {
        if let index = teams.firstIndex(where: { $0.id == team.id }) { teams.remove(at: index) }
        else if teams.count < Self.maxTeams { teams.append(team) }
    }

    func follows(series contentID: String, scope: String?) -> Bool {
        guard let scope else { return false }
        return series.contains { $0.scope == scope && $0.contentID == contentID }
    }

    mutating func toggle(series item: KyroFollowedSeries) {
        if let index = series.firstIndex(where: { $0.id == item.id }) { series.remove(at: index) }
        else if series.count < Self.maxSeries { series.append(item) }
    }
}

// MARK: - Reminders

struct KyroReminder: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case program, game, station }

    enum Repeat: String, Codable, CaseIterable, Sendable {
        case once, daily, weekdays, weekends, weekly
        var title: String {
            switch self {
            case .once: "Once"
            case .daily: "Every Day"
            case .weekdays: "Weekdays"
            case .weekends: "Weekends"
            case .weekly: "Every Week"
            }
        }
    }

    var id: String
    var kind: Kind
    var title: String
    var subtitle: String
    /// Program or game start. For a one-time station reminder, its time.
    var start: Date?
    var end: Date?
    var leadMinutes: Int
    // Program target
    var providerID: String?
    var channelID: String?
    // Game target
    var gameID: String?
    var league: String?
    // Station target (recurring)
    var stationID: String?
    var minuteOfDay: Int?
    var repeatRule: Repeat?
    /// 1 = Sunday … 7 = Saturday, for `.weekly`.
    var weekday: Int?
    var created: Date
    /// The provider category of an IPTV channel or station, so hiding the
    /// category silences the reminder. Not an address.
    var category: String? = nil

    static let maxStations = 10
    static let maxTotal = 60

    /// The latest moment the reminder can still matter. Recurring reminders never expire.
    var expiry: Date? {
        switch kind {
        case .station: repeatRule == .once ? start : nil
        case .program: end ?? start.map { $0.addingTimeInterval(3 * 3600) }
        case .game: start.map { $0.addingTimeInterval(4 * 3600) }
        }
    }

    func isExpired(at now: Date) -> Bool {
        guard let expiry else { return false }
        return expiry <= now
    }

    /// Weekdays a repeating station reminder fires on; nil for every day.
    var weekdays: [Int]? {
        switch repeatRule ?? .once {
        case .daily, .once: nil
        case .weekdays: [2, 3, 4, 5, 6]
        case .weekends: [1, 7]
        case .weekly: [weekday ?? 2]
        }
    }
}

// MARK: - Sports schedule snapshot

/// What Kyro keeps about a followed team's game between refreshes. Public
/// schedule data only.
struct KyroAlertGame: Codable, Equatable, Identifiable, Sendable {
    enum Status: String, Codable, Sendable { case scheduled, live, final, postponed, canceled, other }
    let id: String
    let league: String
    let title: String
    let start: Date?
    let status: Status
    let startTBD: Bool
    let homeID: String
    let awayID: String
    var score: String?

    func involves(_ preferences: KyroNotificationPreferences) -> Bool {
        preferences.follows(team: homeID, league: league) || preferences.follows(team: awayID, league: league)
    }
}

// MARK: - Planning

/// One local notification Kyro wants pending.
struct KyroPlannedAlert: Equatable, Sendable {
    let identifier: String
    /// One-time delivery instant.
    let fireDate: Date?
    /// Repeating wall-clock trigger: hour, minute and optional weekday.
    let repeating: DateComponents?
    let title: String
    let body: String
    let route: KyroAlertRoute
    let silent: Bool
    let category: KyroAlertCategory
    let thread: String
}

enum KyroReminderPlanner {
    /// iOS keeps at most 64 pending local notifications per app. Kyro uses
    /// at most 48 and leaves room for podcast and download alerts.
    static let budget = 48
    static let prefix = "kyro.alert."

    /// "Music Choice · Time to listen." The title carries the cleaned station name.
    static func stationBody(_ reminder: KyroReminder) -> String {
        let source = reminder.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return (source.isEmpty ? "" : source + " · ") + "Time to listen. Open Radio to start the station."
    }

    static func plan(reminders: [KyroReminder], games: [KyroAlertGame], preferences: KyroNotificationPreferences,
                     now: Date, calendar: Calendar, format: (Date) -> String) -> [KyroPlannedAlert] {
        guard preferences.enabled else { return [] }
        let quiet = preferences.quietHours
        let generic = preferences.preview == .generic
        var oneShot: [KyroPlannedAlert] = []
        var repeating: [KyroPlannedAlert] = []
        let gamesByID = Dictionary(games.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        func fire(start: Date, lead: Int) -> Date? {
            guard start > now else { return nil }
            let early = start.addingTimeInterval(-Double(lead) * 60)
            return early > now ? early : start
        }

        func add(_ id: String, _ date: Date, title: String, body: String, genericBody: String, route: KyroAlertRoute,
                 category: KyroAlertCategory, thread: String, userScheduled: Bool) {
            let decision = quiet.decision(at: date, calendar: calendar, userScheduled: userScheduled)
            guard decision != .skip else { return }
            oneShot.append(KyroPlannedAlert(identifier: prefix + id, fireDate: date, repeating: nil,
                                            title: generic ? "Kyro" : title, body: generic ? genericBody : body,
                                            route: route, silent: decision == .silent || !preferences.sound,
                                            category: category, thread: prefix + thread))
        }

        // Reminders the listener set.
        for reminder in reminders where !reminder.isExpired(at: now) {
            switch reminder.kind {
            case .program:
                guard preferences.isOn(.liveTVReminders), let start = reminder.start,
                      let date = fire(start: start, lead: reminder.leadMinutes) else { continue }
                let when = date >= start ? "Starting now" : "Starts at \(format(start))"
                add("program." + reminder.id, date, title: reminder.title, body: "\(when) on \(reminder.subtitle)",
                    genericBody: "A program you chose is about to start.", route: .program(reminder.id),
                    category: .liveTVReminders, thread: "livetv", userScheduled: true)
            case .game:
                // Setting a game reminder turns Upcoming Game Reminders on.
                guard preferences.isOn(.sportsUpcoming) else { continue }
                // A cached schedule overrides the saved start: reschedules move, and
                // postponed or canceled games drop their reminder.
                var start = reminder.start
                if let id = reminder.gameID, let game = gamesByID[id] {
                    guard game.status == .scheduled, !game.startTBD else { continue }
                    start = game.start
                }
                guard let start, let date = fire(start: start, lead: reminder.leadMinutes) else { continue }
                let when = date >= start ? "Scheduled to start now" : "Scheduled for \(format(start))"
                add("game." + reminder.id, date, title: reminder.title, body: when,
                    genericBody: "A game you chose is about to start.", route: .reminder(reminder.id),
                    category: .sportsUpcoming, thread: "sports", userScheduled: true)
            case .station:
                guard preferences.isOn(.radioReminders), let minute = reminder.minuteOfDay else { continue }
                let rule = reminder.repeatRule ?? .once
                if rule == .once {
                    guard let date = reminder.start, date > now else { continue }
                    add("station." + reminder.id, date, title: reminder.title, body: KyroReminderPlanner.stationBody(reminder),
                        genericBody: "Time for your radio reminder.", route: .station(reminder.id),
                        category: .radioReminders, thread: "radio", userScheduled: true)
                    continue
                }
                let title = generic ? "Kyro" : reminder.title
                let body = generic ? "Time for your radio reminder." : KyroReminderPlanner.stationBody(reminder)
                let silent = quiet.contains(minute: minute) || !preferences.sound
                let days: [Int?] = reminder.weekdays.map { $0.map(Optional.some) } ?? [nil]
                for day in days {
                    var parts = DateComponents()
                    parts.hour = minute / 60
                    parts.minute = minute % 60
                    parts.weekday = day
                    let suffix = day.map { ".d\($0)" } ?? ""
                    repeating.append(KyroPlannedAlert(identifier: prefix + "station." + reminder.id + suffix, fireDate: nil,
                                                      repeating: parts, title: title, body: body, route: .station(reminder.id),
                                                      silent: silent, category: .radioReminders, thread: prefix + "radio"))
                }
            }
        }

        // Followed teams' scheduled games.
        let explicit = Set(reminders.compactMap(\.gameID))
        for game in games where game.status == .scheduled && !game.startTBD && game.involves(preferences) {
            guard let start = game.start, start > now else { continue }
            if preferences.isOn(.sportsUpcoming), !explicit.contains(game.id), preferences.sportsLeadMinutes > 0 {
                let date = start.addingTimeInterval(-Double(preferences.sportsLeadMinutes) * 60)
                if date > now {
                    add("team.\(game.id).lead", date, title: game.title, body: "Scheduled for \(format(start))",
                        genericBody: "A followed team plays soon.", route: .game(KyroAlertRoute.token(game.id)),
                        category: .sportsUpcoming, thread: "sports", userScheduled: false)
                }
            }
            if preferences.isOn(.sportsStart) {
                add("team.\(game.id).start", start, title: game.title, body: "Scheduled start time. Not yet confirmed live.",
                    genericBody: "A followed team's game is scheduled to start.", route: .game(KyroAlertRoute.token(game.id)),
                    category: .sportsStart, thread: "sports", userScheduled: false)
            }
        }

        let ordered = oneShot.sorted { ($0.fireDate ?? .distantFuture, $0.identifier) < ($1.fireDate ?? .distantFuture, $1.identifier) }
        let fixed = Array(repeating.prefix(budget))
        return fixed + ordered.prefix(max(0, budget - fixed.count))
    }
}

// MARK: - Routes

/// A notification's tap target. Identifiers are local reminder IDs or
/// SHA-256 tokens, never feed, stream or server addresses.
enum KyroAlertRoute: Equatable, Sendable {
    case program(String)
    case reminder(String)
    case station(String)
    case game(String)
    case series(String)
    case request(String)
    case update
    case settings(String)
    /// Build 153: open the TV Guide to choose a program (Live TV › Add Reminder).
    case guide

    static func token(_ value: String) -> String { KyroAlertHash.hex(value) }

    // Retain Build 151's token format so valid delivered alerts still open.
    static func requestToken(scope: String, requestID: String) -> String { token(scope + requestID) }

    static func requestContent(token: String, scope: String?, requests: [String: [String: Bool]],
                               targets: [String: String]) -> String? {
        guard let scope, let target = targets[token],
              requests[scope]?.contains(where: {
                  $0.value && requestToken(scope: scope, requestID: $0.key) == token
              }) == true else { return nil }
        return target
    }

    var url: URL {
        let path: String
        switch self {
        case .program(let id): path = "program/" + id
        case .reminder(let id): path = "reminder/" + id
        case .station(let id): path = "station/" + id
        case .game(let id): path = "game/" + id
        case .series(let id): path = "series/" + id
        case .request(let id): path = "request/" + id
        case .update: path = "update/kyro"
        case .settings(let area): path = "settings/" + area
        case .guide: path = "guide/open"
        }
        return URL(string: "\(SiloURLScheme.current)://alert/v1/" + path)!
    }

    init?(_ url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == SiloURLScheme.current, parts.host == "alert", parts.port == nil, parts.user == nil,
              parts.password == nil, parts.query == nil, parts.fragment == nil else { return nil }
        let path = parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
        guard path.count == 4, path[0].isEmpty, path[1] == "v1" else { return nil }
        let value = String(path[3])
        guard (1...64).contains(value.utf8.count),
              value.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 })
        else { return nil }
        switch path[2] {
        case "program": self = .program(value)
        case "reminder": self = .reminder(value)
        case "station": self = .station(value)
        case "game": self = .game(value)
        case "series": self = .series(value)
        case "request": self = .request(value)
        case "update": self = .update
        case "guide":
            guard value == "open" else { return nil }
            self = .guide
        case "settings":
            guard KyroAlertArea(rawValue: value) != nil else { return nil }
            self = .settings(value)
        default: return nil
        }
    }
}

/// SHA-256 without CryptoKit so the host checks stay Foundation-only.
enum KyroAlertHash {
    static func hex(_ string: String) -> String {
        var message = Array(string.utf8)
        let bitLength = UInt64(message.count) * 8
        message.append(0x80)
        while message.count % 64 != 56 { message.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) { message.append(UInt8((bitLength >> UInt64(shift)) & 0xff)) }
        var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        let k: [UInt32] = [
            0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
            0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
            0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
            0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
            0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
            0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
            0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
            0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
        ]
        func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
        for chunk in stride(from: 0, to: message.count, by: 64) {
            var w = [UInt32](repeating: 0, count: 64)
            for i in 0..<16 {
                let b = chunk + i * 4
                w[i] = UInt32(message[b]) << 24 | UInt32(message[b + 1]) << 16 | UInt32(message[b + 2]) << 8 | UInt32(message[b + 3])
            }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7]
            for i in 0..<64 {
                let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ (~e & g)
                let t1 = hh &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let t2 = s0 &+ maj
                hh = g; g = f; f = e; e = d &+ t1; d = c; c = b; b = a; a = t1 &+ t2
            }
            h[0] &+= a; h[1] &+= b; h[2] &+= c; h[3] &+= d; h[4] &+= e; h[5] &+= f; h[6] &+= g; h[7] &+= hh
        }
        return h.map { String(format: "%08x", $0) }.joined()
    }
}

// MARK: - Event detection

enum KyroAlertDiff {
    /// New IDs since the last look. The first look only records a baseline,
    /// so following a series never announces its existing episodes.
    static func newItems(known: Set<String>?, current: [String]) -> (fresh: [String], baseline: Set<String>) {
        let now = Set(current)
        guard let known else { return ([], now) }
        return (current.filter { !known.contains($0) }, known.union(now))
    }

    enum SportsEvent: String, Equatable { case started, final }

    /// Status changes between two refreshes. A game seen for the first time
    /// yields nothing: Kyro cannot tell when it changed.
    static func sportsEvents(previous: [String: KyroAlertGame.Status], current: [KyroAlertGame]) -> [(KyroAlertGame, SportsEvent)] {
        current.compactMap { game in
            guard let before = previous[game.id], before != game.status else { return nil }
            switch (before, game.status) {
            case (.scheduled, .live): return (game, .started)
            case (.scheduled, .final), (.live, .final): return (game, .final)
            default: return nil
            }
        }
    }

    /// Requests that became available since the last look. First look is a baseline.
    static func becameAvailable(previous: [String: Bool]?, current: [String: Bool]) -> [String] {
        guard let previous else { return [] }
        return current.filter { $0.value && previous[$0.key] == false }.map(\.key).sorted()
    }

    /// The newest Kyro build in an AltStore/Nullsign source, when newer than `installed`.
    static func newerBuild(in data: Data, bundleID: String, installed: Int) -> (version: String, build: Int)? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let apps = root["apps"] as? [[String: Any]] else { return nil }
        var best: (String, Int)?
        for app in apps where (app["bundleIdentifier"] as? String) == bundleID {
            for version in (app["versions"] as? [[String: Any]]) ?? [] {
                guard let name = version["version"] as? String,
                      let build = Int((version["buildVersion"] as? String) ?? "") else { continue }
                if build > (best?.1 ?? installed) { best = (name, build) }
            }
        }
        return best.map { (version: $0.0, build: $0.1) }
    }
}

/// Bounded memory of alerts already posted, so a refresh never repeats one.
struct KyroAlertDedup: Codable, Equatable, Sendable {
    static let capacity = 400
    private(set) var keys: [String] = []

    func contains(_ key: String) -> Bool { keys.contains(key) }

    /// Records `key`; false when it was already recorded.
    mutating func claim(_ key: String) -> Bool {
        guard !keys.contains(key) else { return false }
        keys.append(key)
        if keys.count > Self.capacity { keys.removeFirst(keys.count - Self.capacity) }
        return true
    }
}
#endif
