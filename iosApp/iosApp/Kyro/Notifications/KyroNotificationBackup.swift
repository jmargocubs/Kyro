#if os(iOS) || KYRO_NOTIFICATION_HOST_TESTS
import Foundation

/// Settings Backup entries for notifications (Build 151), in their own group
/// so Build 150 and earlier skip them as unrecognized.
///
/// - `alerts.choices`: the master switch, categories, sounds, previews and
///   lead times.
/// - `alerts.quietHours`: the quiet-hours range and behavior.
/// - `alerts.teams`: followed teams as `"<league>|<team id>|<name>"` (public
///   schedule identifiers only).
///
/// Never included: APNs tokens, push registration, server or profile
/// identifiers, followed series (they belong to one server and profile),
/// scheduled reminders, delivery history or payloads. Restoring never asks
/// iOS for permission; alerts stay silent until permission is granted.
enum KyroNotificationBackup {
    private struct InvalidValue: Error {}

    static func choices(_ prefs: KyroNotificationPreferences) -> BackupValue {
        .record([
            "enabled": .bool(prefs.enabled),
            "categories": .array(prefs.categories.map(\.rawValue).sorted().map(BackupValue.string)),
            "sound": .bool(prefs.sound),
            "hideTitles": .bool(prefs.preview == .generic),
            "sportsLead": .int(prefs.sportsLeadMinutes),
            "guideLead": .int(prefs.liveTVLeadMinutes),
            "mutedLeagues": .array(prefs.mutedLeagues.sorted().prefix(16).map(BackupValue.string)),
            "podcastSelected": .bool(prefs.podcastSelectedOnly),
        ])
    }

    static func applyChoices(_ value: BackupValue, to prefs: inout KyroNotificationPreferences) throws {
        guard case .record(let fields) = value, case .bool(let enabled)? = fields["enabled"],
              case .array(let raw)? = fields["categories"] else { throw InvalidValue() }
        var categories: Set<KyroAlertCategory> = []
        for item in raw {
            guard case .string(let name) = item else { throw InvalidValue() }
            if let category = KyroAlertCategory(rawValue: name) { categories.insert(category) }
        }
        prefs.enabled = enabled
        prefs.categories = categories
        if case .bool(let sound)? = fields["sound"] { prefs.sound = sound }
        if case .bool(let hide)? = fields["hideTitles"] { prefs.preview = hide ? .generic : .full }
        if case .bool(let selected)? = fields["podcastSelected"] { prefs.podcastSelectedOnly = selected }
        if case .int(let lead)? = fields["sportsLead"] { prefs.sportsLeadMinutes = KyroNotificationPreferences.clampLead(lead) }
        if case .int(let lead)? = fields["guideLead"] { prefs.liveTVLeadMinutes = KyroNotificationPreferences.clampLead(lead) }
        if case .array(let leagues)? = fields["mutedLeagues"] {
            prefs.mutedLeagues = Set(leagues.compactMap { if case .string(let s) = $0 { s } else { nil } })
        }
    }

    static func quiet(_ quiet: KyroQuietHours) -> BackupValue {
        .record(["enabled": .bool(quiet.enabled), "start": .int(quiet.start), "end": .int(quiet.end),
                 "skip": .bool(quiet.behavior == .skip)])
    }

    static func applyQuiet(_ value: BackupValue) throws -> KyroQuietHours {
        guard case .record(let fields) = value, case .bool(let enabled)? = fields["enabled"],
              case .int(let start)? = fields["start"], case .int(let end)? = fields["end"],
              (0..<1440).contains(start), (0..<1440).contains(end) else { throw InvalidValue() }
        var skip = false
        if case .bool(let value)? = fields["skip"] { skip = value }
        return KyroQuietHours(enabled: enabled, start: start, end: end, behavior: skip ? .skip : .silent)
    }

    static func teams(_ teams: [KyroFollowedTeam]) -> BackupValue {
        .array(teams.prefix(KyroNotificationPreferences.maxTeams).map {
            .string(String("\($0.league)|\($0.teamID)|\($0.name)".prefix(64)))
        })
    }

    static func applyTeams(_ value: BackupValue) throws -> [KyroFollowedTeam] {
        guard case .array(let items) = value else { throw InvalidValue() }
        var teams: [KyroFollowedTeam] = []
        for item in items.prefix(KyroNotificationPreferences.maxTeams) {
            guard case .string(let text) = item else { throw InvalidValue() }
            let parts = text.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3, !parts[0].isEmpty, !parts[1].isEmpty else { throw InvalidValue() }
            teams.append(KyroFollowedTeam(league: parts[0], teamID: parts[1], name: parts[2], abbreviation: ""))
        }
        return teams
    }
}

#if os(iOS)
extension KyroNotificationBackup {
    @MainActor
    static func make(center: KyroNotifications) -> [BackupSetting] {
        [
            BackupSetting(id: "alerts.choices", group: .notifications, title: "Notification choices",
                validate: { value in var p = KyroNotificationPreferences(); return (try? applyChoices(value, to: &p)) != nil },
                read: { choices(center.preferences) },
                write: { value in
                    var prefs = center.preferences
                    try applyChoices(value, to: &prefs)
                    center.update { $0 = prefs }
                },
                label: { value in
                    var p = KyroNotificationPreferences()
                    guard (try? applyChoices(value, to: &p)) != nil else { return "Custom" }
                    return p.enabled ? "\(p.categories.count) alert types on" : "Off"
                }),
            BackupSetting(id: "alerts.quietHours", group: .notifications, title: "Quiet hours",
                validate: { (try? applyQuiet($0)) != nil },
                read: { quiet(center.preferences.quietHours) },
                write: { value in
                    let quiet = try applyQuiet(value)
                    center.update { $0.quietHours = quiet }
                },
                label: { value in
                    guard let q = try? applyQuiet(value) else { return "Custom" }
                    return q.enabled ? "\(KyroQuietHours.label(minute: q.start))–\(KyroQuietHours.label(minute: q.end))" : "Off"
                }),
            BackupSetting(id: "alerts.teams", group: .notifications, title: "Followed teams",
                validate: { (try? applyTeams($0)) != nil },
                read: { teams(center.preferences.teams) },
                write: { value in
                    let teams = try applyTeams(value)
                    center.update { $0.teams = teams }
                },
                label: { value in
                    let count = (try? applyTeams(value))?.count ?? 0
                    return count == 1 ? "1 team" : "\(count) teams"
                }),
        ]
    }
}
#endif
#endif
