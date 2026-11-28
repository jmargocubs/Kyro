#if os(iOS)
import SwiftUI
import UIKit
import UserNotifications

// Build 151: one Notifications destination in Settings. Area pages share
// `KyroNotificationAreaSections`, which Podcast Settings also shows, so
// there is only one place each choice is stored.

struct KyroNotificationSettings: View {
    enum Page: Hashable { case area(KyroAlertArea), quietHours, manage, diagnostics }

    var initial: KyroAlertArea?
    @State private var opened: Page?
    private var center: KyroNotifications { .shared }

    var body: some View {
        Form {
            Section {
                LabeledContent("iOS Permission", value: center.authorizationLabel)
                if center.authorization == .denied {
                    Button("Open iOS Settings", systemImage: "gear") { center.openSystemSettings() }
                }
                Toggle("Allow Kyro Notifications", isOn: Binding(get: { center.preferences.enabled },
                                                                 set: { on in Task { await center.setEnabled(on) } }))
            } footer: {
                Text(center.authorization == .notDetermined
                     ? "Kyro asks iOS for permission only when you turn on an alert. New alert types start off."
                     : "Turning this off silences every Kyro alert, including podcasts, and keeps your choices.")
            }
            .kyroSettingsRowSurface()

            Section("Alerts") {
                ForEach(KyroAlertArea.allCases) { area in
                    NavigationLink(value: Page.area(area)) {
                        LabeledContent {
                            Text(summary(area)).foregroundStyle(.secondary)
                        } label: {
                            Label(area.title, systemImage: area.symbol)
                        }
                    }
                }
            }
            .kyroSettingsRowSurface()

            Section {
                NavigationLink(value: Page.quietHours) {
                    LabeledContent {
                        Text(center.preferences.quietHours.enabled
                             ? "\(KyroQuietHours.label(minute: center.preferences.quietHours.start))–\(KyroQuietHours.label(minute: center.preferences.quietHours.end))"
                             : "Off").foregroundStyle(.secondary)
                    } label: { Label("Quiet Hours", systemImage: "moon") }
                }
                NavigationLink(value: Page.manage) {
                    LabeledContent {
                        Text("\(center.preferences.teams.count + center.preferences.series.count + center.reminders.count)")
                            .foregroundStyle(.secondary)
                    } label: { Label("Selected Content & Reminders", systemImage: "checklist") }
                }
                NavigationLink(value: Page.diagnostics) {
                    Label("Delivery Status & Diagnostics", systemImage: "stethoscope")
                }
            }
            .kyroSettingsRowSurface()
        }
        .scrollContentBackground(.hidden)
        .background(SettingsBackdrop())
        .tint(KyroTheme.accentInk)
        .navigationTitle("Notifications").navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: Page.self) { page(for: $0) }
        .navigationDestination(item: $opened) { page(for: $0) }
        .modifier(KyroNotificationProblemAlert())
        .task { await center.refreshAuthorization() }
        .onAppear { if let initial, opened == nil { opened = .area(initial) } }
    }

    @ViewBuilder private func page(for page: Page) -> some View {
        switch page {
        case .area(let area): KyroNotificationAreaPage(area: area)
        case .quietHours: KyroQuietHoursPage()
        case .manage: KyroNotificationManagePage()
        case .diagnostics: KyroNotificationDiagnosticsPage()
        }
    }

    private func summary(_ area: KyroAlertArea) -> String {
        let prefs = center.preferences
        guard prefs.enabled else { return "Off" }
        var on = KyroAlertCategory.allCases.filter { $0.area == area && prefs.categories.contains($0) }.count
        if area == .podcasts, KyroPodcastAutomation.shared.automation.notifications { on += 1 }
        return on == 0 ? "Off" : "\(on) on"
    }
}

/// Shows a permission or limit problem from any notification control.
struct KyroNotificationProblemAlert: ViewModifier {
    @Bindable private var center = KyroNotifications.shared
    func body(content: Content) -> some View {
        content.alert("Notifications", isPresented: Binding(get: { center.problem != nil }, set: { if !$0 { center.problem = nil } })) {
            if center.authorization == .denied {
                Button("Open Settings") { center.problem = nil; center.openSystemSettings() }
            }
            Button("OK", role: .cancel) { center.problem = nil }
        } message: { Text(center.problem ?? "") }
    }
}

struct KyroNotificationAreaPage: View {
    let area: KyroAlertArea
    var body: some View {
        Form { KyroNotificationAreaSections(area: area) }
            .scrollContentBackground(.hidden)
            .background(SettingsBackdrop())
            .tint(KyroTheme.accentInk)
            .navigationTitle(area.title).navigationBarTitleDisplayMode(.inline)
            .modifier(KyroNotificationProblemAlert())
    }
}

struct KyroAlertToggle: View {
    let category: KyroAlertCategory
    private var center: KyroNotifications { .shared }

    var body: some View {
        Toggle(isOn: Binding(get: { center.preferences.isOn(category) },
                             set: { on in Task { await center.setCategory(category, on) } })) {
            VStack(alignment: .leading, spacing: 3) {
                Text(category.title)
                Text(category.detail).font(.caption).foregroundStyle(.secondary)
                Text(category.delivery.label).font(.caption2.weight(.semibold)).foregroundStyle(KyroTheme.accentInk)
            }
        }
    }
}

struct KyroNotificationAreaSections: View {
    let area: KyroAlertArea
    private var center: KyroNotifications { .shared }

    var body: some View {
        switch area {
        case .podcasts: podcasts
        case .sports: sports
        case .movies: movies
        case .series: series
        case .liveTV: liveTV
        case .radio: radio
        case .general: general
        }
    }

    private func toggles(_ categories: [KyroAlertCategory], footer: String) -> some View {
        Section {
            ForEach(categories) { KyroAlertToggle(category: $0) }
        } footer: { Text(footer) }
        .kyroSettingsRowSurface()
    }

    // MARK: Podcasts

    @ViewBuilder private var podcasts: some View {
        KyroPodcastNotificationSettingsSections()
        toggles([.podcastAutoDownloads, .podcastDownloads],
                footer: "New episodes are found when Kyro refreshes feeds: when you open Podcasts, pull to refresh, or when iOS grants background refresh time. iOS may delay or skip background refresh, so alerts can arrive late. Kyro never announces episodes that were already in a feed when you subscribed or imported it. Tapping an alert opens the episode's details without playing.")
    }

    // MARK: Sports

    @ViewBuilder private var sports: some View {
        toggles([.sportsUpcoming, .sportsStart],
                footer: "Reminders are scheduled on this iPhone from cached ESPN schedules and fire even when Kyro is closed. A start reminder is the scheduled time, not proof the game began. Rescheduled games move their reminders, and postponed or canceled games lose them, the next time Kyro refreshes the schedule.")
        Section {
            Picker("Remind Me", selection: Binding(get: { center.preferences.sportsLeadMinutes },
                                                   set: { value in center.update { $0.sportsLeadMinutes = value } })) {
                ForEach([15, 30, 60, 120, 1440], id: \.self) { Text(Self.lead($0)).tag($0) }
            }
        }
        .kyroSettingsRowSurface()
        toggles([.sportsLive, .sportsFinal],
                footer: "These are found when Kyro refreshes scores: while Kyro is open, or in background refresh time iOS chooses to grant. They are not real time and can arrive late or not at all while Kyro is suspended. Kyro never polls scores continuously.")
        Section {
            if center.preferences.teams.isEmpty {
                Text("Open a game's Event Details and use the bell to follow a team or player.").foregroundStyle(.secondary)
            }
            ForEach(center.preferences.teams) { team in
                LabeledContent(team.name, value: KyroSportLeague(rawValue: team.league)?.shortName ?? team.league)
            }
            .onDelete { offsets in
                let removed = offsets.map { center.preferences.teams[$0] }
                center.update { prefs in prefs.teams.removeAll { team in removed.contains(team) } }
            }
        } header: { Text("Followed Teams") }
        .kyroSettingsRowSurface()
        let leagues = Array(Set(center.preferences.teams.map(\.league))).sorted()
        if !leagues.isEmpty {
            Section {
                ForEach(leagues, id: \.self) { league in
                    Toggle(KyroSportLeague(rawValue: league)?.displayName ?? league,
                           isOn: Binding(get: { !center.preferences.mutedLeagues.contains(league) },
                                         set: { on in center.update { if on { $0.mutedLeagues.remove(league) } else { $0.mutedLeagues.insert(league) } } }))
                }
            } header: { Text("Competitions") } footer: {
                Text("Turn a competition off to pause alerts for its followed teams without unfollowing them.")
            }
            .kyroSettingsRowSurface()
        }
        Section("Not Available") {
            LabeledContent("Score Updates", value: "Not offered")
            LabeledContent("Team News", value: "Not offered")
            Text("Play-by-play score changes and news need a push service that watches games for you. Kyro has no such server, and continuous polling would drain the battery, so these are not offered.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .kyroSettingsRowSurface()
    }

    // MARK: Movies & Series

    @ViewBuilder private var movies: some View {
        toggles([.requestAvailable],
                footer: "Kyro compares your Silo requests when it refreshes (at most hourly, and in background refresh time iOS grants). Only requests made by this profile are announced. Your first check records the current state without alerts.")
        Section("From Your Silo Server") {
            Text("To hear when a title someone else requested arrives, use Notify Me on its request page. Your Silo server sends those alerts by Apple Push when it is configured for push and this installation can receive it. See Delivery Status & Diagnostics.")
                .font(.footnote).foregroundStyle(.secondary)
            Text("Kyro never treats a theatrical or streaming release date as availability. Only titles on your server count.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .kyroSettingsRowSurface()
    }

    @ViewBuilder private var series: some View {
        toggles([.seriesNewEpisodes],
                footer: "Kyro checks only the series you follow, two small requests each, at most every three hours and in background refresh time iOS grants. Following a series records its existing episodes, so you are never alerted about old ones.")
        Section {
            let mine = center.preferences.series.filter { $0.scope == center.scope }
            if mine.isEmpty {
                Text("Open a series and choose More › Notify About New Episodes.").foregroundStyle(.secondary)
            }
            ForEach(mine) { item in Text(item.title) }
                .onDelete { offsets in
                    let removed = offsets.map { mine[$0] }
                    center.update { prefs in prefs.series.removeAll { removed.contains($0) } }
                }
        } header: { Text("Followed Series") } footer: {
            Text("Follows belong to the current profile and server.")
        }
        .kyroSettingsRowSurface()
    }

    // MARK: Live TV

    @ViewBuilder private var liveTV: some View {
        toggles([.liveTVReminders],
                footer: "Choose Remind Me on an upcoming program in the TV Guide. Reminders are scheduled on this iPhone and follow guide changes when Kyro refreshes the guide. Hidden channels and removed providers cancel their reminders. Tapping a reminder opens the program's details and never interrupts what is playing.")
        Section {
            Picker("Default Reminder", selection: Binding(get: { center.preferences.liveTVLeadMinutes },
                                                          set: { value in center.update { $0.liveTVLeadMinutes = value } })) {
                ForEach([0, 5, 10, 15, 30, 60], id: \.self) { Text(Self.lead($0)).tag($0) }
            }
        }
        .kyroSettingsRowSurface()
        KyroReminderList(kind: .program, empty: "No program reminders.")
    }

    // MARK: Radio

    @ViewBuilder private var radio: some View {
        toggles([.radioReminders],
                footer: "Long-press a station and choose Listening Reminder, or add one below. Reminders repeat at the local time you choose, including across daylight saving changes. Tapping one opens the station in Radio; nothing plays until you press Play.")
        KyroReminderList(kind: .station, empty: "No listening reminders.")
        Section {
            NavigationLink("Add Listening Reminder") { KyroStationPicker() }
        }
        .kyroSettingsRowSurface()
    }

    // MARK: General

    @ViewBuilder private var general: some View {
        toggles([.mediaDownloads, .appUpdates],
                footer: "Download alerts were already on before this version and stay on for you. Update alerts read the public Nullsign source at most once a day. Kyro never downloads or installs an update.")
        Section {
            Toggle("Sounds", isOn: Binding(get: { center.preferences.sound }, set: { on in center.update { $0.sound = on } }))
            Picker("Previews", selection: Binding(get: { center.preferences.preview }, set: { value in center.update { $0.preview = value } })) {
                ForEach(KyroAlertPreview.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        } footer: {
            Text("Hide Titles replaces show, team, program, station and title names with a general message. iOS Focus modes and the iOS Show Previews setting still apply on top of these choices.")
        }
        .kyroSettingsRowSurface()
    }

    static func lead(_ minutes: Int) -> String {
        switch minutes {
        case 0: "At Start Time"
        case 1440: "1 Day Before"
        case let m where m >= 60: "\(m / 60) hr Before"
        default: "\(minutes) min Before"
        }
    }
}

struct KyroReminderList: View {
    let kind: KyroReminder.Kind
    let empty: String
    private var center: KyroNotifications { .shared }

    var body: some View {
        let items = center.reminders.filter { $0.kind == kind }.sorted { ($0.start ?? .distantFuture) < ($1.start ?? .distantFuture) }
        Section("Scheduled") {
            if items.isEmpty { Text(empty).foregroundStyle(.secondary) }
            ForEach(items) { KyroReminderRow(reminder: $0) }
                .onDelete { offsets in offsets.map { items[$0].id }.forEach(center.removeReminder) }
        }
        .kyroSettingsRowSurface()
    }
}

struct KyroReminderRow: View {
    let reminder: KyroReminder
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(reminder.title).lineLimit(1)
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
    }

    private var detail: String {
        switch reminder.kind {
        case .station:
            let time = KyroQuietHours.label(minute: reminder.minuteOfDay ?? 0)
            var rule = (reminder.repeatRule ?? .once).title
            if reminder.repeatRule == .weekly, let day = reminder.weekday {
                rule = "Every " + Calendar.current.weekdaySymbols[(day - 1 + 7) % 7]
            }
            return "\(reminder.subtitle) · \(rule) at \(time)"
        case .program, .game:
            let when = reminder.start.map { KyroNotifications.format($0) } ?? "Time unknown"
            return "\(reminder.subtitle) · \(when) · \(KyroNotificationAreaSections.lead(reminder.leadMinutes))"
        }
    }
}

// MARK: - Quiet hours

struct KyroQuietHoursPage: View {
    private var center: KyroNotifications { .shared }

    var body: some View {
        let quiet = center.preferences.quietHours
        Form {
            Section {
                Toggle("Quiet Hours", isOn: Binding(get: { quiet.enabled }, set: { on in center.update { $0.quietHours.enabled = on } }))
                if quiet.enabled {
                    DatePicker("From", selection: binding(\.start), displayedComponents: .hourAndMinute)
                    DatePicker("Until", selection: binding(\.end), displayedComponents: .hourAndMinute)
                    Picker("Automatic Alerts", selection: Binding(get: { quiet.behavior },
                                                                  set: { value in center.update { $0.quietHours.behavior = value } })) {
                        ForEach(KyroQuietHours.Behavior.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
            } footer: {
                Text("A range that ends earlier than it starts runs overnight. Reminders you set yourself still arrive during quiet hours, silently in Notification Center. Automatic alerts (new episodes, scores, downloads, updates) arrive silently or not at all. Nothing is saved up and delivered later. iOS Focus modes still apply, and Kyro never uses critical alerts.")
            }
            .kyroSettingsRowSurface()
        }
        .scrollContentBackground(.hidden)
        .background(SettingsBackdrop())
        .tint(KyroTheme.accentInk)
        .navigationTitle("Quiet Hours").navigationBarTitleDisplayMode(.inline)
    }

    private func binding(_ key: WritableKeyPath<KyroQuietHours, Int>) -> Binding<Date> {
        Binding(get: {
            let minute = center.preferences.quietHours[keyPath: key]
            return Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: Date()) ?? Date()
        }, set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            center.update { $0.quietHours[keyPath: key] = (parts.hour ?? 0) * 60 + (parts.minute ?? 0) }
        })
    }
}

// MARK: - Management

struct KyroNotificationManagePage: View {
    @State private var query = ""
    private var center: KyroNotifications { .shared }

    private func matches(_ text: String) -> Bool { query.isEmpty || text.localizedCaseInsensitiveContains(query) }

    var body: some View {
        let teams = center.preferences.teams.filter { matches($0.name) }
        let series = center.preferences.series.filter { $0.scope == center.scope && matches($0.title) }
        let reminders = center.reminders.filter { matches($0.title) || matches($0.subtitle) }
        List {
            if teams.isEmpty && series.isEmpty && reminders.isEmpty {
                Text(query.isEmpty ? "Nothing selected yet." : "No matches.").foregroundStyle(.secondary)
            }
            if !teams.isEmpty {
                Section("Teams") {
                    ForEach(teams) { LabeledContent($0.name, value: KyroSportLeague(rawValue: $0.league)?.shortName ?? $0.league) }
                        .onDelete { offsets in
                            let removed = offsets.map { teams[$0] }
                            center.update { prefs in prefs.teams.removeAll { removed.contains($0) } }
                        }
                }
            }
            if !series.isEmpty {
                Section("Series") {
                    ForEach(series) { Text($0.title) }
                        .onDelete { offsets in
                            let removed = offsets.map { series[$0] }
                            center.update { prefs in prefs.series.removeAll { removed.contains($0) } }
                        }
                }
            }
            if !reminders.isEmpty {
                Section("Reminders") {
                    ForEach(reminders) { KyroReminderRow(reminder: $0) }
                        .onDelete { offsets in offsets.map { reminders[$0].id }.forEach(center.removeReminder) }
                }
            }
            Section {
                Text("Podcast shows are chosen in Podcasts › Shows. Swipe to remove anything here; removing never deletes a subscription, download or favorite.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .searchable(text: $query, prompt: "Teams, series, programs, stations")
        .scrollContentBackground(.hidden)
        .background(SettingsBackdrop())
        .navigationTitle("Selected Content").navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Diagnostics

struct KyroNotificationDiagnosticsPage: View {
    @State private var settings: UNNotificationSettings?
    @State private var pending: [UNNotificationRequest] = []
    private var center: KyroNotifications { .shared }

    var body: some View {
        Form {
            Section("This iPhone") {
                LabeledContent("Permission", value: center.authorizationLabel)
                if let settings {
                    LabeledContent("Banners", value: Self.label(settings.alertSetting))
                    LabeledContent("Sounds", value: Self.label(settings.soundSetting))
                    LabeledContent("Notification Center", value: Self.label(settings.notificationCenterSetting))
                    LabeledContent("Previews", value: Self.preview(settings.showPreviewsSetting))
                }
                LabeledContent("Background App Refresh", value: Self.refresh(UIApplication.shared.backgroundRefreshStatus))
                Button("Open iOS Notification Settings", systemImage: "gear") { center.openSystemSettings() }
            }
            .kyroSettingsRowSurface()

            Section {
                LabeledContent("Pending Reminders", value: "\(pending.count) of \(KyroReminderPlanner.budget)")
                ForEach(pending.prefix(12), id: \.identifier) { request in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(request.content.title).lineLimit(1)
                        Text(Self.when(request.trigger)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Last Refresh", value: center.lastRefresh.map { $0.formatted(.relative(presentation: .named)) } ?? "Never")
                if let summary = center.lastRefreshSummary { Text(summary).font(.caption).foregroundStyle(.secondary) }
                Button(center.isRefreshing ? "Refreshing…" : "Refresh Now", systemImage: "arrow.clockwise") {
                    Task { await center.refreshEvents(force: true); await load() }
                }
                .disabled(center.isRefreshing || !center.needsRefresh)
            } header: { Text("Kyro Alerts") } footer: {
                Text("Scheduled reminders fire from this iPhone even when Kyro is closed. Refresh alerts depend on Kyro running or on background refresh time iOS grants, which Low Power Mode and Background App Refresh settings can prevent.")
            }
            .kyroSettingsRowSurface()

            Section {
                LabeledContent("Signing Push Entitlement", value: KyroPushDiagnostics.entitlementLabel)
                LabeledContent("Bundle ID Matches Silo Topic", value: KyroPushDiagnostics.topicMatches ? "Yes" : "No")
                LabeledContent("Apple Push Token", value: KyroPushDiagnostics.shared.tokenLabel)
            } header: { Text("Silo Server Push") } footer: {
                Text("Silo server alerts need all three: a signing profile with the Push Notifications entitlement, the com.cubbiestream.kyro bundle ID the server sends to, and an APNs token from iOS. Your Silo server must also hold APNs credentials for the team that signed Kyro. Sideloaded builds signed without a paid developer team's push entitlement cannot receive server push. Kyro's local alerts above do not need any of this. Delivery is confirmed only by a real push arriving on a signed device.")
            }
            .kyroSettingsRowSurface()
        }
        .scrollContentBackground(.hidden)
        .background(SettingsBackdrop())
        .tint(KyroTheme.accentInk)
        .navigationTitle("Delivery Status").navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        await center.refreshAuthorization()
        settings = await UNUserNotificationCenter.current().notificationSettings()
        pending = await center.pendingRequests()
    }

    static func label(_ setting: UNNotificationSetting) -> String {
        switch setting {
        case .enabled: "On"
        case .disabled: "Off"
        case .notSupported: "Not Supported"
        @unknown default: "Unknown"
        }
    }

    static func preview(_ setting: UNShowPreviewsSetting) -> String {
        switch setting {
        case .always: "Always"
        case .whenAuthenticated: "When Unlocked"
        case .never: "Never"
        @unknown default: "Unknown"
        }
    }

    static func refresh(_ status: UIBackgroundRefreshStatus) -> String {
        switch status {
        case .available: "On"
        case .denied: "Off"
        case .restricted: "Restricted"
        @unknown default: "Unknown"
        }
    }

    static func when(_ trigger: UNNotificationTrigger?) -> String {
        if let calendar = trigger as? UNCalendarNotificationTrigger, calendar.repeats {
            return "Repeats · next " + (calendar.nextTriggerDate().map { KyroNotifications.format($0) } ?? "unknown")
        }
        if let interval = trigger as? UNTimeIntervalNotificationTrigger, let next = interval.nextTriggerDate() {
            return KyroNotifications.format(next)
        }
        return "Unknown"
    }
}

/// What the app can see about remote push, without contacting any server.
@MainActor @Observable
final class KyroPushDiagnostics {
    static let shared = KyroPushDiagnostics()
    enum Token: Equatable { case unknown, registered, failed(String) }
    var token: Token = .unknown

    var tokenLabel: String {
        switch token {
        case .unknown: "Not Requested Yet"
        case .registered: "Received"
        case .failed: "Refused by iOS"
        }
    }

    nonisolated static var entitlementLabel: String {
        #if targetEnvironment(simulator)
        return "Simulator"
        #else
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return "No Provisioning Profile" }
        return ApplePushRegistrationWire.apnsEnvironment(fromProvisioningProfile: data).map { $0 == "sandbox" ? "Development" : "Production" }
            ?? "Missing"
        #endif
    }

    nonisolated static var topicMatches: Bool {
        Bundle.main.bundleIdentifier == ApplePushRegistrationWire.defaultTopic
    }
}

// MARK: - Contextual actions

/// TV Guide program details: Remind Me with a lead time.
struct KyroProgramReminderMenu: View {
    let channel: LiveTVChannel
    let program: EPGProgram
    private var center: KyroNotifications { .shared }

    var body: some View {
        let existing = center.reminder(programChannel: channel.id, start: program.start)
        Menu {
            ForEach([0, 5, 15, 30, 60], id: \.self) { lead in
                Button(KyroNotificationAreaSections.lead(lead)) {
                    Task {
                        if let existing { center.removeReminder(existing.id) }
                        await center.addReminder(center.programReminder(channel: channel, program: program, lead: lead),
                                                 category: .liveTVReminders)
                    }
                }
            }
            if let existing {
                Button("Cancel Reminder", systemImage: "bell.slash", role: .destructive) { center.removeReminder(existing.id) }
            }
        } label: {
            Label(existing == nil ? "Remind Me" : "Reminder Set · \(KyroNotificationAreaSections.lead(existing?.leadMinutes ?? 0))",
                  systemImage: existing == nil ? "bell" : "bell.fill")
                .font(.headline).frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("kyroProgramRemindMe")
    }
}

/// Sports Event Details: follow either team, or set a reminder for this game.
struct KyroSportsAlertMenu: View {
    let game: KyroSportsGame
    private var center: KyroNotifications { .shared }

    private static func team(_ side: KyroGameTeam, league: KyroSportLeague) -> KyroFollowedTeam {
        KyroFollowedTeam(league: league.rawValue, teamID: side.team.id, name: String(side.team.fullName.prefix(60)),
                         abbreviation: String(side.team.abbreviation.prefix(8)))
    }

    var body: some View {
        let existing = center.reminder(game: game.id.stringValue)
        Menu {
            if game.status == .scheduled, !game.isStartTimeTBD, let start = game.startTime, start > Date() {
                Menu(existing == nil ? "Remind Me" : "Change Reminder", systemImage: "bell") {
                    ForEach([0, 15, 30, 60], id: \.self) { lead in
                        Button(KyroNotificationAreaSections.lead(lead)) {
                            Task {
                                if let existing { center.removeReminder(existing.id) }
                                await center.addReminder(center.gameReminder(game, lead: lead), category: .sportsUpcoming)
                            }
                        }
                    }
                }
                if let existing {
                    Button("Cancel Game Reminder", systemImage: "bell.slash", role: .destructive) { center.removeReminder(existing.id) }
                }
            }
            ForEach([game.away, game.home], id: \.team.id) { side in
                let team = Self.team(side, league: game.league)
                let following = center.preferences.teams.contains { $0.id == team.id }
                Button(following ? "Stop Following \(team.name)" : "Follow \(team.name)",
                       systemImage: following ? "star.slash" : "star") {
                    Task { await center.toggleTeam(team) }
                }
            }
        } label: {
            Image(systemName: existing == nil ? "bell" : "bell.fill")
        }
        .accessibilityLabel("Notifications for this event")
        .modifier(KyroNotificationProblemAlert())
    }
}

/// Series details › More: follow a series for new-episode alerts.
struct KyroSeriesNotifyButton: View {
    let contentID: String
    let title: String
    private var center: KyroNotifications { .shared }

    var body: some View {
        let following = center.isFollowing(series: contentID)
        Button {
            Task { await center.toggleSeries(contentID: contentID, title: title) }
        } label: {
            Label(following ? "Stop New Episode Alerts" : "Notify About New Episodes",
                  systemImage: following ? "bell.slash" : "bell.badge")
        }
    }
}

/// Radio station context menus.
struct KyroStationReminderButton: View {
    let station: KyroRadioStation
    var body: some View {
        Button("Listening Reminder…", systemImage: "alarm") { KyroNotifications.shared.stationDraft = station }
    }
}

struct KyroStationPicker: View {
    @State private var stations: [KyroRadioStation] = []
    var body: some View {
        List {
            if stations.isEmpty { Text("Save stations to your Radio Library first.").foregroundStyle(.secondary) }
            ForEach(stations) { station in
                Button(KyroRadioStation.clean(station.name)) { KyroNotifications.shared.stationDraft = station }
            }
        }
        .scrollContentBackground(.hidden)
        .background(SettingsBackdrop())
        .navigationTitle("Choose a Station").navigationBarTitleDisplayMode(.inline)
        .task {
            let iptv = await KyroIPTVMusicLibrary.shared.favoriteStations().filter(KyroWidgetPublisher.isVisible)
            stations = KyroRadioLibrary.shared.favorites.map(\.station) + iptv
        }
    }
}

struct KyroStationReminderEditor: View {
    let station: KyroRadioStation
    @Environment(\.dismiss) private var dismiss
    @State private var time = Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: Date()) ?? Date()
    @State private var rule: KyroReminder.Repeat = .daily
    @State private var weekday = Calendar.current.component(.weekday, from: Date())
    private var center: KyroNotifications { .shared }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(KyroRadioStation.clean(station.name)).font(.headline)
                    DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                    Picker("Repeat", selection: $rule) {
                        ForEach(KyroReminder.Repeat.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    if rule == .weekly {
                        Picker("Day", selection: $weekday) {
                            ForEach(1...7, id: \.self) { Text(Calendar.current.weekdaySymbols[$0 - 1]).tag($0) }
                        }
                    }
                } footer: {
                    Text("Kyro reminds you at this local time. Tapping the reminder opens the station; it starts only when you press Play.")
                }
                .kyroSettingsRowSurface()
                let existing = center.stationReminders(station.id)
                if !existing.isEmpty {
                    Section("Existing") {
                        ForEach(existing) { KyroReminderRow(reminder: $0) }
                            .onDelete { offsets in offsets.map { existing[$0].id }.forEach(center.removeReminder) }
                    }
                    .kyroSettingsRowSurface()
                }
            }
            .scrollContentBackground(.hidden)
            .background(SettingsBackdrop())
            .tint(KyroTheme.accentInk)
            .navigationTitle("Listening Reminder").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { Task { await save() } } }
            }
        }
        .modifier(KyroNotificationProblemAlert())
    }

    private func save() async {
        let calendar = Calendar.current
        let parts = calendar.dateComponents([.hour, .minute], from: time)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        var once: Date?
        if rule == .once {
            let today = calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: Date()) ?? Date()
            once = today > Date() ? today : calendar.date(byAdding: .day, value: 1, to: today)
        }
        let reminder = KyroReminder(id: UUID().uuidString, kind: .station, title: String(KyroRadioStation.clean(station.name).prefix(100)),
                                    subtitle: station.iptv == nil ? "Internet Radio" : "IPTV Music", start: once, end: nil,
                                    leadMinutes: 0, providerID: station.iptv?.providerID.uuidString, channelID: nil, gameID: nil,
                                    league: nil, stationID: station.id, minuteOfDay: minute, repeatRule: rule,
                                    weekday: rule == .weekly ? weekday : nil, created: Date(), category: station.iptv?.category)
        if await center.addReminder(reminder, category: .radioReminders) { dismiss() }
    }
}

/// The station a listening reminder opens: shown, never auto-played.
struct KyroStationAlertCard: View {
    let reminder: KyroReminder
    @Environment(\.dismiss) private var dismiss
    @State private var station: KyroRadioStation?
    @State private var resolved = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                if let station {
                    KyroRadioArtwork(station: station, size: 140)
                    Text(KyroRadioStation.clean(station.name)).font(.title2.weight(.bold)).multilineTextAlignment(.center)
                    Text(reminder.subtitle).foregroundStyle(.secondary)
                    Button {
                        KyroRadioPlayer.shared.play(station)
                        dismiss()
                    } label: {
                        Label("Play", systemImage: "play.fill").font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(KyroTheme.accent)
                } else if resolved {
                    ContentUnavailableView("Station Unavailable", systemImage: "radio",
                                           description: Text("\(reminder.title) is no longer saved, or its source is hidden."))
                } else {
                    ProgressView()
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(KyroTheme.background)
            .navigationTitle("Listening Reminder").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium])
        .task {
            let id = reminder.stationID
            if let saved = KyroRadioLibrary.shared.favorites.first(where: { $0.id == id }) {
                station = saved.station
            } else {
                station = await KyroIPTVMusicLibrary.shared.favoriteStations().first { $0.id == id && KyroWidgetPublisher.isVisible($0) }
            }
            resolved = true
        }
    }
}

/// Root-level sheets for radio reminders.
struct KyroNotificationHost: ViewModifier {
    @Bindable private var center = KyroNotifications.shared
    func body(content: Content) -> some View {
        content
            .sheet(item: $center.stationDraft) { KyroStationReminderEditor(station: $0) }
            .background {
                Color.clear.sheet(item: $center.pendingStation) { KyroStationAlertCard(reminder: $0) }
            }
    }
}
#endif
