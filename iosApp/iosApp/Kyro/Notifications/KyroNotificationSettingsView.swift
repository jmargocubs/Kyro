#if os(iOS)
import SwiftUI
import UIKit
import UserNotifications

// Build 151: one Notifications destination in Settings.
// Build 153: concise consumer pages. Every link pushes a view destination,
// never a value: Settings runs in the router's shared NavigationPath, and
// values pushed there outlived the page that pushed them (Back skipped the
// Notifications page or revealed a stale one). Long delivery explanations
// live in Delivery Status & Diagnostics.

struct KyroNotificationSettings: View {
    var initial: KyroAlertArea?
    @State private var opened: KyroAlertArea?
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
                Text(center.authorization == .notDetermined ? "Kyro asks for permission when you turn on an alert."
                     : "Off silences every Kyro alert and keeps your choices.")
            }
            .kyroSettingsRowSurface()

            Section("Alerts") {
                ForEach(KyroAlertArea.allCases) { area in
                    NavigationLink { KyroNotificationAreaPage(area: area) } label: {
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
                NavigationLink { KyroQuietHoursPage() } label: {
                    LabeledContent {
                        Text(quietSummary).foregroundStyle(.secondary)
                    } label: { Label("Quiet Hours", systemImage: "moon") }
                }
                NavigationLink { KyroNotificationManagePage() } label: {
                    LabeledContent {
                        Text("\(selectedCount)").foregroundStyle(.secondary)
                    } label: { Label("Selected Content & Reminders", systemImage: "checklist") }
                }
                NavigationLink { KyroNotificationDiagnosticsPage() } label: {
                    Label("Delivery Status & Diagnostics", systemImage: "stethoscope")
                }
            }
            .kyroSettingsRowSurface()
        }
        .scrollContentBackground(.hidden)
        .background(SettingsBackdrop())
        .tint(KyroTheme.accentInk)
        .navigationTitle("Notifications").navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $opened) { KyroNotificationAreaPage(area: $0) }
        .modifier(KyroNotificationProblemAlert())
        .task { await center.refreshAuthorization() }
        .onAppear { if let initial, opened == nil { opened = initial } }
    }

    private var quietSummary: String {
        let quiet = center.preferences.quietHours
        return quiet.enabled ? "\(KyroQuietHours.label(minute: quiet.start))–\(KyroQuietHours.label(minute: quiet.end))" : "Off"
    }

    private var selectedCount: Int {
        center.preferences.teams.count + center.preferences.series.filter { $0.scope == center.scope }.count + center.reminders.count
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

/// A compact switch: title, one short line, and the delivery tag.
struct KyroAlertToggle: View {
    let category: KyroAlertCategory
    private var center: KyroNotifications { .shared }

    var body: some View {
        Toggle(isOn: Binding(get: { center.preferences.isOn(category) },
                             set: { on in Task { await center.setCategory(category, on) } })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(category.title)
                HStack(spacing: 6) {
                    KyroDeliveryTag(delivery: category.delivery)
                    Text(category.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
    }
}

struct KyroDeliveryTag: View {
    let delivery: KyroAlertDelivery
    var body: some View {
        Text(delivery.label)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(KyroTheme.accentInk)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(KyroTheme.accentInk.opacity(0.14), in: Capsule())
            .fixedSize()
    }
}

struct KyroNotificationAreaSections: View {
    let area: KyroAlertArea
    private var center: KyroNotifications { .shared }

    var body: some View {
        switch area {
        case .podcasts: KyroPodcastAlertSections()
        case .sports: sports
        case .movies: movies
        case .series: series
        case .liveTV: liveTV
        case .radio: radio
        case .general: general
        }
    }

    private func section(_ title: String, _ categories: [KyroAlertCategory], footer: String? = nil) -> some View {
        Section {
            ForEach(categories) { KyroAlertToggle(category: $0) }
        } header: { Text(title) } footer: { if let footer { Text(footer) } }
        .kyroSettingsRowSurface()
    }

    // MARK: Sports

    @ViewBuilder private var sports: some View {
        Section {
            if center.preferences.teams.isEmpty {
                Text("Add teams to get game alerts.").foregroundStyle(.secondary)
            }
            ForEach(center.preferences.teams) { team in
                LabeledContent(team.name, value: KyroSportLeague(rawValue: team.league)?.shortName ?? team.league)
            }
            .onDelete { offsets in
                let removed = offsets.map { center.preferences.teams[$0] }
                center.update { prefs in prefs.teams.removeAll { removed.contains($0) } }
            }
            NavigationLink { KyroTeamPicker() } label: { Label("Add Team", systemImage: "plus") }
        } header: { Text("My Teams") }
        .kyroSettingsRowSurface()
        section("Reminders", [.sportsUpcoming, .sportsStart])
        Section {
            Picker("Remind Me", selection: Binding(get: { center.preferences.sportsLeadMinutes },
                                                   set: { value in center.update { $0.sportsLeadMinutes = value } })) {
                ForEach([15, 30, 60, 120, 1440], id: \.self) { Text(Self.lead($0)).tag($0) }
            }
        }
        .kyroSettingsRowSurface()
        section("Game Updates", [.sportsLive, .sportsFinal], footer: "Live score changes and team news aren't available.")
        let leagues = Array(Set(center.preferences.teams.map(\.league))).sorted()
        if !leagues.isEmpty {
            Section {
                ForEach(leagues, id: \.self) { league in
                    Toggle(KyroSportLeague(rawValue: league)?.displayName ?? league,
                           isOn: Binding(get: { !center.preferences.mutedLeagues.contains(league) },
                                         set: { on in center.update { if on { $0.mutedLeagues.remove(league) } else { $0.mutedLeagues.insert(league) } } }))
                }
            } header: { Text("Competitions") } footer: { Text("Off pauses alerts for that competition's teams.") }
            .kyroSettingsRowSurface()
        }
    }

    // MARK: Movies & Series

    @ViewBuilder private var movies: some View {
        section("Requests", [.requestAvailable],
                footer: "For titles someone else requested, use Notify Me on the request page.")
    }

    @ViewBuilder private var series: some View {
        section("New Episodes", [.seriesNewEpisodes])
        Section {
            let mine = center.preferences.series.filter { $0.scope == center.scope }
            if mine.isEmpty { Text("Follow a series from its More menu.").foregroundStyle(.secondary) }
            ForEach(mine) { Text($0.title) }
                .onDelete { offsets in
                    let removed = offsets.map { mine[$0] }
                    center.update { prefs in prefs.series.removeAll { removed.contains($0) } }
                }
        } header: { Text("Followed Series") }
        .kyroSettingsRowSurface()
    }

    // MARK: Live TV

    @ViewBuilder private var liveTV: some View {
        section("Alerts", [.liveTVReminders])
        Section {
            Picker("Default Reminder", selection: Binding(get: { center.preferences.liveTVLeadMinutes },
                                                          set: { value in center.update { $0.liveTVLeadMinutes = value } })) {
                ForEach([0, 5, 10, 15, 30, 60], id: \.self) { Text(Self.lead($0)).tag($0) }
            }
        }
        .kyroSettingsRowSurface()
        KyroReminderList(kind: .program, empty: "No program reminders.")
        Section {
            Button("Add Reminder", systemImage: "plus") {
                SiloDeepLinkCoordinator.shared.receive(KyroAlertRoute.guide.url)
            }
        } footer: { Text("Opens the TV Guide. Choose an upcoming program, then Remind Me.") }
        .kyroSettingsRowSurface()
    }

    // MARK: Radio

    @ViewBuilder private var radio: some View {
        section("Alerts", [.radioReminders])
        KyroReminderList(kind: .station, empty: "No listening reminders.")
        Section {
            NavigationLink { KyroStationPicker() } label: { Label("Add Reminder", systemImage: "plus") }
        }
        .kyroSettingsRowSurface()
    }

    // MARK: General

    @ViewBuilder private var general: some View {
        section("Alerts", [.mediaDownloads, .appUpdates])
        Section {
            Toggle("Sounds", isOn: Binding(get: { center.preferences.sound }, set: { on in center.update { $0.sound = on } }))
            Picker("Previews", selection: Binding(get: { center.preferences.preview }, set: { value in center.update { $0.preview = value } })) {
                ForEach(KyroAlertPreview.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        } header: { Text("Style") } footer: { Text("Hide Titles shows a general message instead of names.") }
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

// MARK: - Podcasts

/// The Podcasts page, also shown by Podcast Settings › Notifications. It
/// edits Build 144's switch and per-show choices; it adds no second store.
struct KyroPodcastAlertSections: View {
    private var center: KyroNotifications { .shared }
    private var automation: KyroPodcastAutomation { .shared }

    var body: some View {
        let on = automation.automation.notifications
        Section {
            Toggle(isOn: Binding(get: { on }, set: setNewEpisodes)) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("New Episodes")
                    HStack(spacing: 6) {
                        KyroDeliveryTag(delivery: .refresh)
                        Text("Only episodes released after you turn this on.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if on {
                Picker("Shows", selection: Binding(get: { center.preferences.podcastSelectedOnly },
                                                   set: { value in center.update { $0.podcastSelectedOnly = value } })) {
                    Text("All Shows").tag(false)
                    Text("Selected Shows").tag(true)
                }
                .pickerStyle(.segmented)
                NavigationLink { KyroPodcastShowPicker() } label: {
                    LabeledContent(center.preferences.podcastSelectedOnly ? "Selected Shows" : "Excluded Shows",
                                   value: "\(showCount)")
                }
            }
        } header: { Text("New Episodes") }
        .kyroSettingsRowSurface()
        Section {
            KyroAlertToggle(category: .podcastAutoDownloads)
            KyroAlertToggle(category: .podcastDownloads)
        } header: { Text("Downloads") }
        .kyroSettingsRowSurface()
    }

    private var showCount: Int {
        let selected = center.preferences.podcastSelectedOnly
        return KyroPodcastLibrary.shared.shows.filter {
            let choice = automation.preferences(for: $0.id).notify
            return selected ? choice == true : choice == false
        }.count
    }

    private func setNewEpisodes(_ on: Bool) {
        if on {
            Task {
                guard await KyroPodcastNotifications.requestPermission() else {
                    center.problem = "Notifications are off for Kyro in iOS Settings."
                    return
                }
                automation.updateAutomation { $0.notifications = true }
                center.update { $0.enabled = true }
            }
        } else {
            automation.updateAutomation { $0.notifications = false }
        }
    }
}

/// Searchable show choices. Selected Shows marks shows On; All Shows marks
/// excluded shows Off. Clearing a mark returns the show to the default.
struct KyroPodcastShowPicker: View {
    @State private var query = ""
    private var center: KyroNotifications { .shared }
    private var automation: KyroPodcastAutomation { .shared }

    var body: some View {
        let selectedOnly = center.preferences.podcastSelectedOnly
        let shows = KyroPodcastLibrary.shared.shows
            .filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        List {
            Section {
                if shows.isEmpty { Text(query.isEmpty ? "No subscriptions." : "No matches.").foregroundStyle(.secondary) }
                ForEach(shows) { show in
                    let choice = automation.preferences(for: show.id).notify
                    let alerts = center.preferences.podcastNotifies(master: true, show: choice)
                    Button {
                        automation.updateShow(show.id) { $0.notify = selectedOnly ? (choice == true ? nil : true) : (choice == false ? nil : false) }
                    } label: {
                        HStack(spacing: 10) {
                            KyroPodcastArtwork(url: show.artwork, size: 36)
                            Text(show.title).foregroundStyle(.primary).lineLimit(1)
                            Spacer()
                            Image(systemName: alerts ? "bell.fill" : "bell.slash")
                                .foregroundStyle(alerts ? KyroTheme.accentInk : .secondary)
                        }
                    }
                    .accessibilityValue(alerts ? "Alerts on" : "Alerts off")
                }
            } footer: {
                Text(selectedOnly ? "Only shows with a filled bell announce new episodes."
                     : "Every show announces new episodes except the ones you turn off.")
            }
            .kyroSettingsRowSurface()
        }
        .searchable(text: $query, prompt: "Search shows")
        .scrollContentBackground(.hidden)
        .background(SettingsBackdrop())
        .navigationTitle(selectedOnly ? "Selected Shows" : "Excluded Shows").navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Sports teams

/// Searchable ESPN team directory. One request per league, cached a day.
struct KyroTeamPicker: View {
    @State private var query = ""
    @State private var routeID = KyroSportsDirectoryRoute.all.first { $0.league == .nfl }?.id ?? ""
    private var directory: KyroSportsDirectory { .shared }
    private var center: KyroNotifications { .shared }
    private static let routes = KyroSportsDirectoryRoute.all.filter(\.hasTeamDirectory)

    var body: some View {
        let route = Self.routes.first { $0.id == routeID }
        let scope = KyroSportsDirectoryScope(sport: nil, routeID: routeID, level: nil)
        let entries = directory.results(in: scope, matching: query, schedules: [])
        List {
            Section {
                Picker("League", selection: $routeID) {
                    ForEach(Self.routes) { Text($0.title).tag($0.id) }
                }
            }
            .kyroSettingsRowSurface()
            let suggestions = favoriteSuggestions
            if query.isEmpty, !suggestions.isEmpty {
                Section("From Your Sports Favorites") {
                    ForEach(suggestions) { teamRow($0) }
                }
                .kyroSettingsRowSurface()
            }
            Section {
                if entries.isEmpty {
                    if directory.loading.contains(routeID) { ProgressView() }
                    else if directory.failures.contains(routeID) {
                        Button("Teams couldn't load. Try Again") { if let route { Task { await directory.load(route, force: true) } } }
                    } else { Text("No teams found.").foregroundStyle(.secondary) }
                }
                ForEach(entries.prefix(200)) { entry in
                    teamRow(KyroFollowedTeam(league: entry.league.rawValue, teamID: entry.id,
                                             name: String(entry.name.prefix(60)), abbreviation: String(entry.abbreviation.prefix(8))))
                }
            } header: { Text(route?.title ?? "Teams") }
            .kyroSettingsRowSurface()
        }
        .searchable(text: $query, prompt: "Search teams")
        .scrollContentBackground(.hidden)
        .background(SettingsBackdrop())
        .tint(KyroTheme.accentInk)
        .navigationTitle("Add Team").navigationBarTitleDisplayMode(.inline)
        .task(id: routeID) { if let route { await directory.load(route) } }
        .modifier(KyroNotificationProblemAlert())
    }

    private func teamRow(_ team: KyroFollowedTeam) -> some View {
        let following = center.preferences.teams.contains { $0.id == team.id }
        return Button {
            Task { await center.toggleTeam(team) }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(team.name).foregroundStyle(.primary)
                    Text(KyroSportLeague(rawValue: team.league)?.shortName ?? team.league).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: following ? "checkmark.circle.fill" : "plus.circle")
                    .foregroundStyle(following ? KyroTheme.accentInk : .secondary)
            }
        }
        .accessibilityValue(following ? "Following" : "Not following")
    }

    /// Sports favorites saved with an ESPN identity ("nfl|@3~Chicago Bears").
    /// Name-only favorites are never guessed into a team.
    private var favoriteSuggestions: [KyroFollowedTeam] {
        KyroSportsFavoritesStore.shared.preferences.teams.sorted().compactMap { key in
            let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2, parts[1].hasPrefix("@"), KyroSportLeague(rawValue: parts[0]) != nil else { return nil }
            let rest = parts[1].dropFirst().split(separator: "~", maxSplits: 1).map(String.init)
            guard rest.count == 2, !rest[0].isEmpty else { return nil }
            return KyroFollowedTeam(league: parts[0], teamID: "espn.\(parts[0]).\(rest[0])", name: rest[1], abbreviation: "")
        }
    }
}

// MARK: - Reminders

struct KyroReminderList: View {
    let kind: KyroReminder.Kind
    let empty: String
    private var center: KyroNotifications { .shared }

    var body: some View {
        let items = center.reminders.filter { $0.kind == kind }
            .sorted { ($0.start ?? .distantFuture, $0.minuteOfDay ?? 0) < ($1.start ?? .distantFuture, $1.minuteOfDay ?? 0) }
        Section("Scheduled") {
            if items.isEmpty { Text(empty).foregroundStyle(.secondary) }
            ForEach(items) { reminder in
                if kind == .station {
                    Button { center.stationDraft = .edit(reminder) } label: { KyroReminderRow(reminder: reminder) }
                } else {
                    Menu {
                        ForEach([0, 5, 15, 30, 60], id: \.self) { lead in
                            Button(KyroNotificationAreaSections.lead(lead)) {
                                center.updateReminder(reminder.id) { $0.leadMinutes = lead }
                            }
                        }
                        Button("Cancel Reminder", systemImage: "bell.slash", role: .destructive) { center.removeReminder(reminder.id) }
                    } label: { KyroReminderRow(reminder: reminder) }
                }
            }
            .onDelete { offsets in offsets.map { items[$0].id }.forEach(center.removeReminder) }
        }
        .kyroSettingsRowSurface()
    }
}

struct KyroReminderRow: View {
    let reminder: KyroReminder
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(reminder.title).foregroundStyle(.primary).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.tertiary)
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
                Text("Your own reminders still arrive, silently. Nothing is saved for later. iOS Focus still applies.")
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
                .kyroSettingsRowSurface()
            }
            if !series.isEmpty {
                Section("Series") {
                    ForEach(series) { Text($0.title) }
                        .onDelete { offsets in
                            let removed = offsets.map { series[$0] }
                            center.update { prefs in prefs.series.removeAll { removed.contains($0) } }
                        }
                }
                .kyroSettingsRowSurface()
            }
            if !reminders.isEmpty {
                Section("Reminders") {
                    ForEach(reminders) { KyroReminderRow(reminder: $0) }
                        .onDelete { offsets in offsets.map { reminders[$0].id }.forEach(center.removeReminder) }
                }
                .kyroSettingsRowSurface()
            }
            Section {
                Text("Swipe to remove. Removing never deletes a subscription, download or favorite.")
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

            Section("Kyro Alerts") {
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
            }
            .kyroSettingsRowSurface()

            Section("Silo Server Push") {
                LabeledContent("Signing Push Entitlement", value: KyroPushDiagnostics.entitlementLabel)
                LabeledContent("Bundle ID Matches Silo Topic", value: KyroPushDiagnostics.topicMatches ? "Yes" : "No")
                LabeledContent("Apple Push Token", value: KyroPushDiagnostics.shared.tokenLabel)
            }
            .kyroSettingsRowSurface()

            Section("How Delivery Works") {
                Self.explain("Scheduled Reminder", "Program, game and listening reminders are scheduled on this iPhone and fire even when Kyro is closed. Game reminders come from cached ESPN schedules; rescheduled games move and postponed or canceled games lose their reminders at the next schedule refresh. A start reminder is the scheduled time, not proof a game began.")
                Self.explain("Refresh-dependent", "New podcast episodes, game started, final scores, followed-series episodes, request availability and update checks are found when Kyro refreshes: while it's open, or in background time iOS chooses to grant. They are not real time and may arrive late or not at all while Kyro is suspended. Low Power Mode and Background App Refresh affect them. Kyro never polls continuously.")
                Self.explain("On Completion", "Download alerts are posted when Kyro finishes the download.")
                Self.explain("Remote Push", "Silo server alerts (including Notify Me) need a signing profile with the Push Notifications entitlement from a paid developer team, the com.cubbiestream.kyro bundle ID, and APNs credentials for that team on your Silo server. Sideloaded builds without the entitlement cannot receive them. Delivery is confirmed only by a real push arriving on a signed device.")
                Self.explain("Not Offered", "Live score changes and team news need a server that watches games and pushes changes. Kyro has none, so they aren't offered.")
                Self.explain("Quiet Hours", "Reminders you set yourself arrive silently. Automatic alerts arrive silently or not at all. Nothing is held for later. Kyro never uses critical alerts and doesn't override Focus.")
            }
            .kyroSettingsRowSurface()
        }
        .scrollContentBackground(.hidden)
        .background(SettingsBackdrop())
        .tint(KyroTheme.accentInk)
        .navigationTitle("Delivery Status").navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private static func explain(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(text).font(.footnote).foregroundStyle(.secondary)
        }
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

// MARK: - Radio

/// What the listening reminder editor is working on.
enum KyroStationDraft: Identifiable {
    case new(KyroRadioStation)
    case edit(KyroReminder)
    var id: String {
        switch self {
        case .new(let station): "new." + station.id
        case .edit(let reminder): "edit." + reminder.id
        }
    }
}

/// Display names for a station: "US: Music Choice Classic Christmas" becomes
/// "Classic Christmas" from "Music Choice". Identity and streams are untouched.
enum KyroStationNames {
    static func title(_ station: KyroRadioStation) -> String {
        let cleaned = KyroRadioStationPresentation.title(station)
        return String((cleaned.isEmpty ? KyroRadioStation.clean(station.name) : cleaned).prefix(100))
    }

    static func source(_ station: KyroRadioStation) -> String {
        String(KyroRadioStationPresentation.source(station).prefix(60))
    }
}

/// Radio station context menus.
struct KyroStationReminderButton: View {
    let station: KyroRadioStation
    var body: some View {
        Button("Listening Reminder…", systemImage: "alarm") { KyroNotifications.shared.stationDraft = .new(station) }
    }
}

struct KyroStationPicker: View {
    @State private var stations: [KyroRadioStation] = []
    @State private var query = ""
    var body: some View {
        let shown = stations.filter { query.isEmpty || KyroStationNames.title($0).localizedCaseInsensitiveContains(query) }
        List {
            if shown.isEmpty { Text(stations.isEmpty ? "Save stations to your Radio Library first." : "No matches.").foregroundStyle(.secondary) }
            ForEach(shown) { station in
                Button { KyroNotifications.shared.stationDraft = .new(station) } label: {
                    HStack(spacing: 10) {
                        KyroRadioArtwork(station: station, size: 36)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(KyroStationNames.title(station)).foregroundStyle(.primary).lineLimit(1)
                            Text(KyroStationNames.source(station)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .searchable(text: $query, prompt: "Search stations")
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
    let draft: KyroStationDraft
    @Environment(\.dismiss) private var dismiss
    @State private var time: Date
    @State private var rule: KyroReminder.Repeat
    @State private var weekday: Int
    private var center: KyroNotifications { .shared }

    init(draft: KyroStationDraft) {
        self.draft = draft
        let calendar = Calendar.current
        if case .edit(let reminder) = draft {
            let minute = reminder.minuteOfDay ?? 480
            _time = State(initialValue: calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: Date()) ?? Date())
            _rule = State(initialValue: reminder.repeatRule ?? .daily)
            _weekday = State(initialValue: reminder.weekday ?? calendar.component(.weekday, from: Date()))
        } else {
            _time = State(initialValue: calendar.date(bySettingHour: 8, minute: 0, second: 0, of: Date()) ?? Date())
            _rule = State(initialValue: .daily)
            _weekday = State(initialValue: calendar.component(.weekday, from: Date()))
        }
    }

    private var title: String {
        switch draft {
        case .new(let station): KyroStationNames.title(station)
        case .edit(let reminder): reminder.title
        }
    }

    private var source: String {
        switch draft {
        case .new(let station): KyroStationNames.source(station)
        case .edit(let reminder): reminder.subtitle
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.headline)
                        Text(source).font(.subheadline).foregroundStyle(.secondary)
                    }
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
                    Text("Tapping the reminder opens the station. It plays only when you press Play.")
                }
                .kyroSettingsRowSurface()
                if case .edit(let reminder) = draft {
                    Section {
                        Button("Delete Reminder", role: .destructive) {
                            center.removeReminder(reminder.id)
                            dismiss()
                        }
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
        var reminder: KyroReminder
        switch draft {
        case .edit(let existing):
            reminder = existing
        case .new(let station):
            reminder = KyroReminder(id: UUID().uuidString, kind: .station, title: KyroStationNames.title(station),
                                    subtitle: KyroStationNames.source(station), start: nil, end: nil, leadMinutes: 0,
                                    providerID: station.iptv?.providerID.uuidString, channelID: nil, gameID: nil, league: nil,
                                    stationID: station.id, minuteOfDay: nil, repeatRule: nil, weekday: nil, created: Date(),
                                    category: station.iptv?.category)
        }
        reminder.minuteOfDay = minute
        reminder.repeatRule = rule
        reminder.weekday = rule == .weekly ? weekday : nil
        reminder.start = once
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
                    Text(KyroStationNames.title(station)).font(.title2.weight(.bold)).multilineTextAlignment(.center)
                    Text(KyroStationNames.source(station)).foregroundStyle(.secondary)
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
            station = await KyroNotifications.shared.station(for: reminder)
            resolved = true
        }
    }
}

/// Root-level sheets for radio reminders.
struct KyroNotificationHost: ViewModifier {
    @Bindable private var center = KyroNotifications.shared
    func body(content: Content) -> some View {
        content
            .sheet(item: $center.stationDraft) { KyroStationReminderEditor(draft: $0) }
            .background {
                Color.clear.sheet(item: $center.pendingStation) { KyroStationAlertCard(reminder: $0) }
            }
    }
}
#endif
