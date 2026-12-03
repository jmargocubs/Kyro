#if os(iOS)
import BackgroundTasks
import Foundation
import Observation
import OSLog
import UIKit
import UserNotifications

// Build 151: the runtime side of Kyro notifications. One store for every
// preference, one scheduler that owns every pending `kyro.alert.*` request,
// and one bounded refresh for alerts that depend on fresh data.

/// What Kyro remembers between refreshes. Device-local; never backed up.
struct KyroNotificationState: Codable, Equatable {
    var games: [KyroAlertGame] = []
    var gameStatuses: [String: KyroAlertGame.Status] = [:]
    var lastSportsFull: Date?
    var lastSportsQuick: Date?
    /// Followed series → known episode IDs, keyed by `KyroFollowedSeries.id`.
    var seriesKnown: [String: [String]] = [:]
    var lastSeries: Date?
    /// Scope → request ID → available.
    var requests: [String: [String: Bool]] = [:]
    /// Route token → library content ID for request alerts.
    var requestTargets: [String: String] = [:]
    var lastRequests: Date?
    var lastUpdateCheck: Date?
    var dedup = KyroAlertDedup()
    var lastRefresh: Date?
    var lastRefreshSummary: String?
}

@MainActor @Observable
final class KyroNotifications {
    static let shared = KyroNotifications()

    static let preferencesKey = "kyro.notifications.preferences.v1"
    static let remindersKey = "kyro.notifications.reminders.v1"
    static let stateKey = "kyro.notifications.state.v1"
    private static let logger = Logger(subsystem: "com.cubbiestream.kyro", category: "KyroNotifications")

    private(set) var preferences: KyroNotificationPreferences
    private(set) var reminders: [KyroReminder]
    @ObservationIgnored private(set) var state: KyroNotificationState
    private(set) var authorization: UNAuthorizationStatus = .notDetermined
    private(set) var pendingCount = 0
    private(set) var isRefreshing = false
    var problem: String?

    // Tap routing, consumed by the destination screens.
    var pendingProgram: KyroReminder?
    var pendingGame: KyroAlertGame?
    var pendingStation: KyroReminder?
    /// A station the listener wants a reminder for (root sheet).
    var stationDraft: KyroStationDraft?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var rescheduleTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        preferences = Self.decode(KyroNotificationPreferences.self, defaults.data(forKey: Self.preferencesKey)) ?? KyroNotificationPreferences()
        reminders = Self.decode([KyroReminder].self, defaults.data(forKey: Self.remindersKey)) ?? []
        state = Self.decode(KyroNotificationState.self, defaults.data(forKey: Self.stateKey)) ?? KyroNotificationState()
        if !preferences.migrated {
            // Pre-151 download alerts were on whenever iOS permission allowed them; keep that.
            preferences.migrated = true
            save()
        }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { KyroNotifications.shared.appBecameActive() }
        })
        observers.append(center.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { KyroNotifications.shared.scheduleSoon() }
        })
        observers.append(center.addObserver(forName: UIApplication.significantTimeChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { KyroNotifications.shared.scheduleSoon() }
        })
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ data: Data?) -> T? {
        guard let data else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(preferences), forKey: Self.preferencesKey)
    }

    private func saveReminders() {
        defaults.set(try? JSONEncoder().encode(reminders), forKey: Self.remindersKey)
    }

    private func saveState() {
        defaults.set(try? JSONEncoder().encode(state), forKey: Self.stateKey)
    }

    // MARK: Scope

    /// The active server and profile, or nil without one.
    var scope: String? {
        KyroShortcutInbox.identity(server: ServerRegistry.shared.activeServerId, profile: ServerRegistry.shared.activeProfileId)
    }

    // MARK: Permission

    var isAuthorized: Bool {
        authorization == .authorized || authorization == .provisional || authorization == .ephemeral
    }

    var authorizationLabel: String {
        switch authorization {
        case .authorized: "Allowed"
        case .provisional: "Delivered Quietly"
        case .ephemeral: "Temporary"
        case .denied: "Off in iOS Settings"
        case .notDetermined: "Not Asked Yet"
        @unknown default: "Unknown"
        }
    }

    func refreshAuthorization() async {
        authorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    /// Asks iOS only when permission was never requested. Returns whether Kyro may notify.
    func requestPermissionIfNeeded() async -> Bool {
        await refreshAuthorization()
        if authorization == .notDetermined {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            await refreshAuthorization()
        }
        if !isAuthorized { problem = "Notifications are off for Kyro in iOS Settings. Open Settings to allow them." }
        return isAuthorized
    }

    func openSystemSettings() {
        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
    }

    // MARK: Preferences

    func update(_ change: (inout KyroNotificationPreferences) -> Void) {
        var next = preferences
        change(&next)
        guard next != preferences else { return }
        preferences = next
        save()
        scheduleSoon()
        KyroNotificationBackgroundRefresh.schedule()
    }

    /// Turns a category on after permission, or off at once.
    func setCategory(_ category: KyroAlertCategory, _ on: Bool) async {
        if on {
            guard await requestPermissionIfNeeded() else { return }
            problem = nil
            update { $0.enabled = true; $0.set(category, true) }
            if category.delivery == .refresh { await refreshEvents(force: true) }
        } else {
            update { $0.set(category, false) }
        }
    }

    func setEnabled(_ on: Bool) async {
        if on, !(await requestPermissionIfNeeded()) { return }
        update { $0.enabled = on }
    }

    func toggleTeam(_ team: KyroFollowedTeam) async {
        let following = preferences.teams.contains { $0.id == team.id }
        if !following {
            guard await requestPermissionIfNeeded() else { return }
            if preferences.teams.count >= KyroNotificationPreferences.maxTeams {
                problem = "You can follow up to \(KyroNotificationPreferences.maxTeams) teams."
                return
            }
        }
        update { prefs in
            prefs.toggle(team: team)
            if !following, prefs.teams.count == 1, !prefs.categories.contains(where: { $0.area == .sports }) {
                prefs.enabled = true
                prefs.set(.sportsUpcoming, true)
            }
        }
        if !following { await refreshEvents(force: true) }
    }

    func isFollowing(series contentID: String) -> Bool { preferences.follows(series: contentID, scope: scope) }

    func toggleSeries(contentID: String, title: String) async {
        guard let scope else { problem = "Select a profile first."; return }
        let following = preferences.follows(series: contentID, scope: scope)
        if !following {
            guard await requestPermissionIfNeeded() else { return }
            if preferences.series.count >= KyroNotificationPreferences.maxSeries {
                problem = "You can follow up to \(KyroNotificationPreferences.maxSeries) series."
                return
            }
        }
        let item = KyroFollowedSeries(scope: scope, contentID: contentID, title: String(title.prefix(120)))
        update { prefs in
            prefs.toggle(series: item)
            if !following { prefs.enabled = true; prefs.set(.seriesNewEpisodes, true) }
        }
        if following { state.seriesKnown[item.id] = nil; saveState() }
        else { await checkSeries(force: true) }
    }

    // MARK: Reminders

    func reminder(programChannel channelID: String, start: Date) -> KyroReminder? {
        reminders.first { $0.kind == .program && $0.channelID == channelID && $0.start == start }
    }

    func reminder(game id: String) -> KyroReminder? { reminders.first { $0.kind == .game && $0.gameID == id } }

    func stationReminders(_ stationID: String) -> [KyroReminder] { reminders.filter { $0.kind == .station && $0.stationID == stationID } }

    @discardableResult
    func addReminder(_ reminder: KyroReminder, category: KyroAlertCategory) async -> Bool {
        guard await requestPermissionIfNeeded() else { return false }
        if reminder.kind == .station, reminders.filter({ $0.kind == .station }).count >= KyroReminder.maxStations {
            problem = "You can keep up to \(KyroReminder.maxStations) listening reminders."
            return false
        }
        reminders.removeAll { $0.id == reminder.id }
        reminders.append(reminder)
        pruneReminders()
        saveReminders()
        if !preferences.isOn(category) { update { $0.enabled = true; $0.set(category, true) } }
        else { scheduleSoon() }
        return true
    }

    /// Build 153: edit a reminder in place (lead time); its identifier stays, so iOS replaces it.
    func updateReminder(_ id: String, _ change: (inout KyroReminder) -> Void) {
        guard let index = reminders.firstIndex(where: { $0.id == id }) else { return }
        change(&reminders[index])
        saveReminders()
        scheduleSoon()
    }

    /// The saved, visible station a listening reminder names, or nil.
    func station(for reminder: KyroReminder) async -> KyroRadioStation? {
        guard let id = reminder.stationID else { return nil }
        if let saved = KyroRadioLibrary.shared.favorites.first(where: { $0.id == id }) { return saved.station }
        return await KyroIPTVMusicLibrary.shared.favoriteStations().first { $0.id == id && KyroWidgetPublisher.isVisible($0) }
    }

    /// Build 153: reminders saved with a raw channel name ("US: Music Choice
    /// Classic Christmas") take the cleaned display name and source. Favorites
    /// only; identities and streams are untouched.
    func refreshStationNames() async {
        let stations = reminders.filter { $0.kind == .station }
        guard !stations.isEmpty else { return }
        var changed = false
        for reminder in stations {
            guard let station = await station(for: reminder) else { continue }
            let title = KyroStationNames.title(station), source = KyroStationNames.source(station)
            guard let index = reminders.firstIndex(where: { $0.id == reminder.id }),
                  reminders[index].title != title || reminders[index].subtitle != source else { continue }
            reminders[index].title = title
            reminders[index].subtitle = source
            changed = true
        }
        if changed { saveReminders(); scheduleSoon() }
    }

    func removeReminder(_ id: String) {
        reminders.removeAll { $0.id == id }
        saveReminders()
        scheduleSoon()
    }

    private func pruneReminders(now: Date = Date()) {
        reminders.removeAll { $0.isExpired(at: now) }
        if reminders.count > KyroReminder.maxTotal {
            reminders = Array(reminders.sorted { $0.created > $1.created }.prefix(KyroReminder.maxTotal))
        }
    }

    func programReminder(channel: LiveTVChannel, program: EPGProgram, lead: Int) -> KyroReminder {
        KyroReminder(id: UUID().uuidString, kind: .program, title: String(program.title.prefix(120)),
                     subtitle: String(channel.name.prefix(80)), start: program.start, end: program.end, leadMinutes: lead,
                     providerID: String(channel.id.prefix(36)), channelID: channel.id, gameID: nil, league: nil,
                     stationID: nil, minuteOfDay: nil, repeatRule: nil, weekday: nil, created: Date(),
                     category: channel.category)
    }

    func gameReminder(_ game: KyroSportsGame, lead: Int) -> KyroReminder {
        KyroReminder(id: UUID().uuidString, kind: .game, title: Self.title(game), subtitle: game.league.displayName,
                     start: game.startTime, end: nil, leadMinutes: lead, providerID: nil, channelID: nil,
                     gameID: game.id.stringValue, league: game.league.rawValue, stationID: nil, minuteOfDay: nil,
                     repeatRule: nil, weekday: nil, created: Date())
    }

    // MARK: Scheduling

    /// Coalesces bursts of changes into one pass.
    func scheduleSoon() {
        rescheduleTask?.cancel()
        rescheduleTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await reschedule()
        }
    }

    private func visibleReminders() -> [KyroReminder] {
        let service = LiveTVService.shared
        return reminders.filter { reminder in
            guard let provider = reminder.providerID else { return true }
            // Removed providers and hidden categories never alert.
            guard let id = UUID(uuidString: provider) else { return false }
            // Before providers load, nothing is known: keep the reminder.
            guard !service.providers.isEmpty else { return true }
            guard service.providers.contains(where: { $0.id == id }) else { return false }
            if let category = reminder.category, LiveTVCategoryPreferences.load(providerID: id).hidden.contains(category) { return false }
            if reminder.kind == .station {
                let music = KyroIPTVMusicLibrary.shared.preferences
                return music.enabled && !music.excludedProviders.contains(id)
            }
            return true
        }
    }

    static func format(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    func plannedAlerts(now: Date = Date()) -> [KyroPlannedAlert] {
        KyroReminderPlanner.plan(reminders: visibleReminders(), games: state.games, preferences: preferences,
                                 now: now, calendar: .current, format: Self.format)
    }

    /// Makes iOS's pending `kyro.alert.*` requests match the plan exactly.
    func reschedule() async {
        let center = UNUserNotificationCenter.current()
        await refreshAuthorization()
        pruneReminders()
        let plan = isAuthorized ? plannedAlerts() : []
        let pending = await center.pendingNotificationRequests().filter { $0.identifier.hasPrefix(KyroReminderPlanner.prefix) }
        let wanted = Dictionary(plan.map { ($0.identifier, $0) }, uniquingKeysWith: { a, _ in a })
        var stale: [String] = []
        var existing: Set<String> = []
        for request in pending {
            if let alert = wanted[request.identifier], Self.matches(request, alert) { existing.insert(request.identifier) }
            else { stale.append(request.identifier) }
        }
        if !stale.isEmpty { center.removePendingNotificationRequests(withIdentifiers: stale) }
        for alert in plan where !existing.contains(alert.identifier) {
            try? await center.add(Self.request(for: alert))
        }
        pendingCount = plan.count
        Self.logger.info("Rescheduled Kyro alerts: \(plan.count, privacy: .public) planned, \(stale.count, privacy: .public) removed")
    }

    private static func trigger(for alert: KyroPlannedAlert) -> UNNotificationTrigger? {
        if let parts = alert.repeating { return UNCalendarNotificationTrigger(dateMatching: parts, repeats: true) }
        guard let date = alert.fireDate else { return nil }
        return UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSinceNow), repeats: false)
    }

    private static func matches(_ request: UNNotificationRequest, _ alert: KyroPlannedAlert) -> Bool {
        guard request.content.title == alert.title, request.content.body == alert.body,
              (request.content.sound == nil) == alert.silent else { return false }
        if let parts = alert.repeating {
            return (request.trigger as? UNCalendarNotificationTrigger)?.dateComponents == parts
        }
        guard let date = alert.fireDate, let next = request.trigger.flatMap({ ($0 as? UNTimeIntervalNotificationTrigger)?.nextTriggerDate() })
        else { return false }
        return abs(next.timeIntervalSince(date)) < 60
    }

    static func content(title: String, body: String, route: KyroAlertRoute, silent: Bool, thread: String) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = silent ? nil : .default
        content.interruptionLevel = silent ? .passive : .active
        content.threadIdentifier = thread
        content.userInfo = [ApplePushDisplayWire.urlUserInfoKey: route.url.absoluteString]
        return content
    }

    private static func request(for alert: KyroPlannedAlert) -> UNNotificationRequest {
        UNNotificationRequest(identifier: alert.identifier,
                              content: content(title: alert.title, body: alert.body, route: alert.route,
                                               silent: alert.silent, thread: alert.thread),
                              trigger: trigger(for: alert))
    }

    // MARK: Immediate alerts

    /// The gate every immediate Kyro alert passes: master switch, category,
    /// permission, deduplication and quiet hours.
    @discardableResult
    func post(_ category: KyroAlertCategory?, key: String, title: String, body: String, genericBody: String,
              route: KyroAlertRoute?, thread: String, extraInfo: [String: String] = [:],
              expectedScope: String? = nil) async -> Bool {
        guard preferences.enabled, category.map(preferences.isOn) ?? true else { return false }
        await refreshAuthorization()
        guard isAuthorized, preferences.enabled, category.map(preferences.isOn) ?? true,
              expectedScope.map({ $0 == scope }) ?? true else { return false }
        let decision = preferences.quietHours.decision(at: Date(), calendar: .current, userScheduled: false)
        guard decision != .skip else { return false }
        guard state.dedup.claim(key) else { return false }
        saveState()
        let generic = preferences.preview == .generic
        let silent = decision == .silent || !preferences.sound
        let content = Self.content(title: generic ? "Kyro" : title, body: generic ? genericBody : body,
                                   route: route ?? .settings("general"), silent: silent, thread: KyroReminderPlanner.prefix + thread)
        if route == nil { content.userInfo = [:] }
        for (key, value) in extraInfo { content.userInfo[key] = value }
        let id = KyroReminderPlanner.prefix + "event." + KyroAlertHash.hex(key).prefix(24)
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        return true
    }

    /// How a non-Kyro-category alert (podcasts, Silo downloads) should look,
    /// or nil when quiet hours or the master switch hold it back.
    func presentation(forAutomaticAlertAt date: Date = Date()) -> (silent: Bool, generic: Bool)? {
        guard preferences.enabled else { return nil }
        let decision = preferences.quietHours.decision(at: date, calendar: .current, userScheduled: false)
        guard decision != .skip else { return nil }
        return (decision == .silent || !preferences.sound, preferences.preview == .generic)
    }

    // MARK: Lifecycle

    private var lastActive: Date?

    func appBecameActive() {
        Task { @MainActor in
            await refreshAuthorization()
            await refreshStationNames()
            await removeStaleDelivered()
            await reconcileLiveTV()
            await reschedule()
            if lastActive.map({ Date().timeIntervalSince($0) > 600 }) ?? true {
                lastActive = Date()
                await refreshEvents(force: false)
            }
        }
    }

    /// Removes delivered reminders for events that already ended, so the
    /// Notification Center never keeps an out-of-date reminder.
    private func removeStaleDelivered() async {
        let center = UNUserNotificationCenter.current()
        let delivered = await center.deliveredNotifications()
        let cutoff = Date().addingTimeInterval(-4 * 3600)
        let stale = delivered.filter {
            let id = $0.request.identifier
            return id.hasPrefix(KyroReminderPlanner.prefix) && !id.contains(".station.") && !id.contains(".event.") && $0.date < cutoff
        }.map(\.request.identifier)
        if !stale.isEmpty { center.removeDeliveredNotifications(withIdentifiers: stale) }
    }

    @ObservationIgnored private var lastScope: String??

    /// Profile changes drop delivered Silo alerts for another profile and
    /// clear any tap waiting to open under the old one.
    func scopeChanged(to scope: String?) {
        guard lastScope != .some(scope) else { return }
        let previous = lastScope ?? nil
        lastScope = .some(scope)
        // Arriving at a profile keeps a tap that is waiting for it.
        guard previous != nil else { return }
        pendingGame = nil
        pendingProgram = nil
        pendingStation = nil
        let center = UNUserNotificationCenter.current()
        Task {
            let silo = await center.deliveredNotifications()
                .filter { $0.request.content.threadIdentifier == KyroReminderPlanner.prefix + "silo" }
                .map(\.request.identifier)
            if !silo.isEmpty { center.removeDeliveredNotifications(withIdentifiers: silo) }
        }
    }

    // MARK: Live TV reconciliation

    /// Follows guide changes: a moved program moves its reminder, a removed
    /// program, channel or provider drops it. Only reminders are checked,
    /// never the whole catalogue.
    func reconcileLiveTV() async {
        let service = LiveTVService.shared
        var changed = false
        for reminder in reminders where reminder.kind == .program {
            guard let providerText = reminder.providerID, let providerID = UUID(uuidString: providerText),
                  let channelID = reminder.channelID, let start = reminder.start else { continue }
            guard !service.providers.isEmpty else { continue }
            guard service.providers.contains(where: { $0.id == providerID }) else {
                reminders.removeAll { $0.id == reminder.id }; changed = true; continue
            }
            guard let channel = await service.channel(providerID: providerID, id: channelID) else {
                reminders.removeAll { $0.id == reminder.id }; changed = true; continue
            }
            guard !service.isGuideStale, service.isGuideChannelSettled(channel) else { continue }
            let window = DateInterval(start: start.addingTimeInterval(-6 * 3600), duration: 12 * 3600)
            let listings = service.guidePrograms(for: channel, overlapping: window)
            guard !listings.isEmpty else { continue }
            if listings.contains(where: { $0.start == start && $0.title == reminder.title }) { continue }
            if let moved = listings.filter({ $0.title == reminder.title })
                .min(by: { abs($0.start.timeIntervalSince(start)) < abs($1.start.timeIntervalSince(start)) }),
               let index = reminders.firstIndex(where: { $0.id == reminder.id }) {
                reminders[index].start = moved.start
                reminders[index].end = moved.end
            } else {
                reminders.removeAll { $0.id == reminder.id }
            }
            changed = true
        }
        if changed { saveReminders() }
    }

    // MARK: Refresh-based alerts

    var needsRefresh: Bool {
        guard preferences.enabled else { return false }
        let sports = !preferences.teams.isEmpty &&
            [.sportsUpcoming, .sportsStart, .sportsLive, .sportsFinal].contains(where: preferences.isOn)
        return sports || preferences.isOn(.seriesNewEpisodes) || preferences.isOn(.requestAvailable) || preferences.isOn(.appUpdates)
    }

    var lastRefreshSummary: String? { state.lastRefreshSummary }
    var lastRefresh: Date? { state.lastRefresh }

    /// One bounded pass. Each source has its own minimum interval, so a
    /// foreground return or background wake never repeats a fresh request.
    func refreshEvents(force: Bool) async {
        guard needsRefresh, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        var parts: [String] = []
        if let sports = await refreshSports(force: force) { parts.append(sports) }
        if let series = await checkSeries(force: force) { parts.append(series) }
        if let requests = await checkRequests(force: force) { parts.append(requests) }
        if let update = await checkUpdate(force: force) { parts.append(update) }
        state.lastRefresh = Date()
        if !parts.isEmpty { state.lastRefreshSummary = parts.joined(separator: " · ") }
        saveState()
        await reschedule()
    }

    static func title(_ game: KyroSportsGame) -> String {
        if game.league == .atp || game.league == .wta {
            return "\(game.away.team.shortName) vs \(game.home.team.shortName)"
        }
        return "\(game.away.team.abbreviation) @ \(game.home.team.abbreviation)"
    }

    static func alertGame(_ game: KyroSportsGame) -> KyroAlertGame {
        let status: KyroAlertGame.Status = switch game.status {
        case .scheduled: .scheduled
        case .live: .live
        case .final: .final
        case .postponed: .postponed
        case .canceled: .canceled
        default: .other
        }
        let score = game.hasScore ? "\(game.away.team.abbreviation) \(game.away.score ?? 0) – \(game.home.team.abbreviation) \(game.home.score ?? 0)" : nil
        return KyroAlertGame(id: game.id.stringValue, league: game.league.rawValue, title: title(game), start: game.startTime,
                             status: status, startTBD: game.isStartTimeTBD, homeID: game.home.team.id,
                             awayID: game.away.team.id, score: score)
    }

    @discardableResult
    private func refreshSports(force: Bool) async -> String? {
        let leagues = Set(preferences.teams.map(\.league)).subtracting(preferences.mutedLeagues)
            .compactMap(KyroSportLeague.init(rawValue:)).sorted { $0.rawValue < $1.rawValue }
        let wanted: [KyroAlertCategory] = [.sportsUpcoming, .sportsStart, .sportsLive, .sportsFinal]
        guard !leagues.isEmpty, wanted.contains(where: preferences.isOn) else { return nil }
        let now = Date()
        let full = force || state.lastSportsFull.map { now.timeIntervalSince($0) > 6 * 3600 } ?? true
        let quick = full || state.lastSportsQuick.map { now.timeIntervalSince($0) > 10 * 60 } ?? true
        guard quick else { return nil }
        let calendar = Calendar.current
        // Today (and yesterday for late games) always; the coming week on a full pass.
        let offsets = full ? Array(-1...7) : [-1, 0]
        let provider = ESPNSportsProvider(client: ESPNAPIClient(), calendar: calendar)
        var fetched: [String: KyroAlertGame] = [:]
        var failedLeagues: Set<String> = []
        for league in leagues.prefix(6) {
            for offset in offsets {
                guard !Task.isCancelled, let day = calendar.date(byAdding: .day, value: offset, to: now) else { continue }
                do {
                    for game in try await provider.fetchScoreboard(league: league, on: day) {
                        let alert = Self.alertGame(game)
                        if alert.involves(preferences) { fetched[alert.id] = alert }
                    }
                } catch {
                    failedLeagues.insert(league.rawValue)
                }
            }
        }
        let current = Array(fetched.values)
        var started = 0, finals = 0
        for (game, event) in KyroAlertDiff.sportsEvents(previous: state.gameStatuses, current: current) {
            switch event {
            case .started:
                if await post(.sportsLive, key: "sports.\(game.id).started", title: game.title, body: "The game has started.",
                              genericBody: "A followed team's game has started.", route: .game(KyroAlertRoute.token(game.id)),
                              thread: "sports") { started += 1 }
            case .final:
                let body = game.score.map { "Final: \($0)" } ?? "The game has finished."
                if await post(.sportsFinal, key: "sports.\(game.id).final", title: game.title, body: body,
                              genericBody: "A followed team's game has finished.", route: .game(KyroAlertRoute.token(game.id)),
                              thread: "sports") { finals += 1 }
            }
        }
        // Keep statuses for games seen now; drop leagues that failed only when nothing new came back.
        var statuses = state.gameStatuses.filter { id, _ in
            state.games.first { $0.id == id }.map { failedLeagues.contains($0.league) } ?? false
        }
        for game in current { statuses[game.id] = game.status }
        state.gameStatuses = statuses
        var games = state.games.filter { failedLeagues.contains($0.league) && fetched[$0.id] == nil }
        games += current
        state.games = Array(games.filter { ($0.start ?? now) > now.addingTimeInterval(-2 * 86400) }
            .sorted { ($0.start ?? .distantFuture) < ($1.start ?? .distantFuture) }.prefix(120))
        state.lastSportsQuick = now
        if full { state.lastSportsFull = now }
        let upcoming = state.games.filter { $0.status == .scheduled }.count
        return "Sports: \(upcoming) upcoming games" + (started + finals > 0 ? ", \(started + finals) alerts" : "")
            + (failedLeagues.isEmpty ? "" : ", \(failedLeagues.count) leagues unavailable")
    }

    @discardableResult
    func checkSeries(force: Bool) async -> String? {
        guard preferences.isOn(.seriesNewEpisodes), let scope else { return nil }
        let follows = preferences.series.filter { $0.scope == scope }
        guard !follows.isEmpty else { return nil }
        let now = Date()
        guard force || state.lastSeries.map({ now.timeIntervalSince($0) > 3 * 3600 }) ?? true else { return nil }
        var alerts = 0, failures = 0
        for item in follows.prefix(KyroNotificationPreferences.maxSeries) where !Task.isCancelled {
            do {
                let seasons = try await SiloAPI.shared.seasons(seriesId: item.contentID).seasons
                guard self.scope == scope else { return nil }
                guard let latest = seasons.filter({ $0.isSpecials != true }).max(by: { $0.seasonNumber < $1.seasonNumber }) else { continue }
                let episodes = try await SiloAPI.shared.episodes(seriesId: item.contentID, seasonNumber: latest.seasonNumber).episodes
                guard self.scope == scope else { return nil }
                let known = state.seriesKnown[item.id].map(Set.init)
                let diff = KyroAlertDiff.newItems(known: known, current: episodes.map(\.contentId))
                state.seriesKnown[item.id] = Array(diff.baseline.sorted().suffix(300))
                let fresh = episodes.filter { diff.fresh.contains($0.contentId) }
                guard let first = fresh.first else { continue }
                let label = "S\(first.seasonNumber) E\(first.episodeNumber)" + (first.title.map { " · \($0)" } ?? "")
                let body = fresh.count == 1 ? label : "\(label) and \(fresh.count - 1) more"
                if await post(.seriesNewEpisodes, key: "series.\(scope).\(first.contentId)", title: item.title, body: body,
                              genericBody: "A series you follow has a new episode.",
                              route: .series(KyroAlertRoute.token(item.contentID)), thread: "silo", expectedScope: scope) { alerts += 1 }
                guard self.scope == scope else { return nil }
            } catch {
                failures += 1
            }
        }
        state.lastSeries = now
        return "Series: \(follows.count) followed" + (alerts > 0 ? ", \(alerts) alerts" : "") + (failures > 0 ? ", \(failures) unavailable" : "")
    }

    private func checkRequests(force: Bool) async -> String? {
        guard preferences.isOn(.requestAvailable), let scope else { return nil }
        let now = Date()
        guard force || state.lastRequests.map({ now.timeIntervalSince($0) > 3600 }) ?? true else { return nil }
        do {
            let status = try await SiloAPI.shared.requestsStatus()
            guard self.scope == scope else { return nil }
            guard status.requestsEnabled, status.allowed == true else { return "Requests: not available on this server" }
            let profile = ServerRegistry.shared.activeProfileId
            let mine = try await SiloAPI.shared.myRequests().filter { $0.requestedByProfileId == nil || $0.requestedByProfileId == profile }
            guard self.scope == scope else { return nil }
            var current: [String: Bool] = [:]
            for request in mine.prefix(200) {
                let available = request.state == .available || (request.state == nil && request.status == .completed && request.libraryContentId != nil)
                current[request.id] = available
            }
            var alerts = 0
            for id in KyroAlertDiff.becameAvailable(previous: state.requests[scope], current: current) {
                guard let request = mine.first(where: { $0.id == id }) else { continue }
                let token = KyroAlertRoute.requestToken(scope: scope, requestID: request.id)
                if let content = request.libraryContentId { state.requestTargets[token] = content }
                if await post(.requestAvailable, key: "request.\(scope).\(id)", title: "Now Available",
                              body: request.title + (request.year.map { " (\($0))" } ?? ""),
                              genericBody: "A title you requested is ready to watch.",
                              route: .request(token), thread: "silo", expectedScope: scope) { alerts += 1 }
                guard self.scope == scope else { return nil }
            }
            state.requests[scope] = current
            if state.requestTargets.count > 200 { state.requestTargets = [:] }
            state.lastRequests = now
            return "Requests: \(current.count) tracked" + (alerts > 0 ? ", \(alerts) alerts" : "")
        } catch {
            return "Requests: unavailable"
        }
    }

    static let releaseSource = URL(string: "https://jmargocubs.github.io/feather-apps/source.json")!

    private func checkUpdate(force: Bool) async -> String? {
        guard preferences.isOn(.appUpdates) else { return nil }
        let now = Date()
        guard force || state.lastUpdateCheck.map({ now.timeIntervalSince($0) > 86400 }) ?? true else { return nil }
        state.lastUpdateCheck = now
        let installed = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
        var request = URLRequest(url: Self.releaseSource, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("Kyro", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count < 2_000_000 else { return "Updates: source unavailable" }
        guard let newer = KyroAlertDiff.newerBuild(in: data, bundleID: "com.cubbiestream.kyro", installed: installed) else {
            return "Updates: current"
        }
        await post(.appUpdates, key: "update.\(newer.build)", title: "Kyro X \(newer.version) Is Available",
                   body: "Build \(newer.build) is listed in Nullsign. Install it there when you're ready.",
                   genericBody: "A Kyro X update is available in Nullsign.", route: .update, thread: "general")
        return "Updates: Build \(newer.build) available"
    }

    // MARK: Statistics for diagnostics

    func pendingRequests() async -> [UNNotificationRequest] {
        await UNUserNotificationCenter.current().pendingNotificationRequests()
            .filter { $0.identifier.hasPrefix(KyroReminderPlanner.prefix) }
    }

    // MARK: Tap routing

    func game(token: String) -> KyroAlertGame? { state.games.first { KyroAlertRoute.token($0.id) == token } }

    func requestContent(token: String) -> String? {
        KyroAlertRoute.requestContent(token: token, scope: scope, requests: state.requests,
                                      targets: state.requestTargets)
    }

    func seriesContent(token: String) -> String? {
        guard let scope else { return nil }
        return preferences.series.first { $0.scope == scope && KyroAlertRoute.token($0.contentID) == token }?.contentID
    }
}

// MARK: - Background refresh

/// iOS decides when, or whether, this runs. Never real time.
enum KyroNotificationBackgroundRefresh {
    static let identifier = KyroInstallationIdentity.keychainService + ".notifications-refresh"

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            guard let refresh = task as? BGAppRefreshTask else { task.setTaskCompleted(success: false); return }
            MainActor.assumeIsolated { handle(refresh) }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { schedule() }
        }
    }

    @MainActor
    static func schedule() {
        guard KyroNotifications.shared.needsRefresh else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    @MainActor
    private static func handle(_ task: BGAppRefreshTask) {
        schedule()
        let work = Task { @MainActor in
            if let serverId = ServerRegistry.shared.activeServerId, !serverId.isEmpty {
                await TokenStore.shared.retargetActiveServer(serverId: serverId)
            }
            await KyroNotifications.shared.refreshEvents(force: false)
        }
        task.expirationHandler = { work.cancel() }
        Task { @MainActor in
            await work.value
            KyroLifecycleJournal.record("notifications", "refresh", "background")
            task.setTaskCompleted(success: !work.isCancelled)
        }
    }
}
#endif
