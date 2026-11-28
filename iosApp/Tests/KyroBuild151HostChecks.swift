#if KYRO_NOTIFICATION_HOST_TESTS
import Foundation

/// Build 151 notification checks. Foundation only; runs on the Mac host.
@main
enum KyroBuild151HostChecks {
    static var passed = 0
    static func check(_ condition: Bool, _ message: String, line: Int = #line) {
        guard condition else { fatalError("FAILED line \(line): \(message)") }
        passed += 1
    }

    static func main() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago")!
        let format: (Date) -> String = { date in
            let f = DateFormatter(); f.timeZone = calendar.timeZone; f.dateFormat = "HH:mm"; return f.string(from: date)
        }
        func at(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int = 0, zone: Calendar? = nil) -> Date {
            (zone ?? calendar).date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
        }

        // Preferences: defaults, migration and tolerant decoding.
        let fresh = KyroNotificationPreferences()
        check(fresh.enabled && fresh.categories == [.mediaDownloads], "only pre-151 download alerts default on")
        for category in KyroAlertCategory.allCases where category != .mediaDownloads {
            check(!fresh.isOn(category), "\(category) must be off by default")
        }
        let legacy = try JSONDecoder().decode(KyroNotificationPreferences.self, from: Data("{}".utf8))
        check(legacy == fresh, "empty record decodes to defaults")
        let odd = try JSONDecoder().decode(KyroNotificationPreferences.self, from: Data(#"{"categories":["sportsFinal","future"],"sportsLeadMinutes":99999,"preview":"x"}"#.utf8))
        check(odd.categories == [.sportsFinal] && odd.sportsLeadMinutes == 1440 && odd.preview == .full, "unknown values ignored, leads clamped")
        var round = fresh
        round.set(.liveTVReminders, true)
        round.quietHours = KyroQuietHours(enabled: true, start: 1380, end: 360, behavior: .skip)
        round.toggle(team: KyroFollowedTeam(league: "nfl", teamID: "3", name: "Bears", abbreviation: "CHI"))
        let decoded = try JSONDecoder().decode(KyroNotificationPreferences.self, from: JSONEncoder().encode(round))
        check(decoded == round, "preferences round-trip")
        var off = round; off.enabled = false
        check(!off.isOn(.liveTVReminders), "master switch overrides categories")

        // Per-content opt in / out.
        var teams = fresh
        let bears = KyroFollowedTeam(league: "nfl", teamID: "3", name: "Bears", abbreviation: "CHI")
        teams.toggle(team: bears)
        check(teams.follows(team: "3", league: "nfl") && !teams.follows(team: "3", league: "nba"), "team follow is league scoped")
        teams.mutedLeagues = ["nfl"]
        check(!teams.follows(team: "3", league: "nfl"), "muted competition silences followed team")
        teams.mutedLeagues = []
        teams.toggle(team: bears)
        check(teams.teams.isEmpty, "toggle unfollows")
        for i in 0..<40 { teams.toggle(team: KyroFollowedTeam(league: "nba", teamID: "\(i)", name: "T", abbreviation: "T")) }
        check(teams.teams.count == KyroNotificationPreferences.maxTeams, "team follows bounded")
        var series = fresh
        series.toggle(series: KyroFollowedSeries(scope: "a", contentID: "s1", title: "Show"))
        check(series.follows(series: "s1", scope: "a") && !series.follows(series: "s1", scope: "b") && !series.follows(series: "s1", scope: nil),
              "series follows are profile scoped")

        // Quiet hours: overnight and same-day ranges.
        let night = KyroQuietHours(enabled: true, start: 22 * 60, end: 7 * 60, behavior: .skip)
        check(night.contains(minute: 23 * 60) && night.contains(minute: 0) && night.contains(minute: 6 * 60 + 59), "overnight inside")
        check(!night.contains(minute: 7 * 60) && !night.contains(minute: 21 * 60 + 59), "overnight edges")
        let day = KyroQuietHours(enabled: true, start: 9 * 60, end: 17 * 60, behavior: .silent)
        check(day.contains(minute: 9 * 60) && !day.contains(minute: 17 * 60) && !day.contains(minute: 8 * 60), "same-day range")
        check(!KyroQuietHours(enabled: true, start: 300, end: 300).contains(minute: 300), "equal start and end means none")
        check(!KyroQuietHours(enabled: false).contains(minute: 23 * 60), "disabled")
        let late = at(2026, 12, 1, 23, 30)
        check(night.decision(at: late, calendar: calendar, userScheduled: true) == .silent, "user reminders are silent, never dropped")
        check(night.decision(at: late, calendar: calendar, userScheduled: false) == .skip, "automatic alerts follow behavior")
        check(day.decision(at: at(2026, 12, 1, 10), calendar: calendar, userScheduled: false) == .silent, "silent behavior")

        // Planning: lead times, expiry, start fallback, DST.
        let now = at(2026, 11, 28, 12)
        var prefs = fresh
        prefs.set(.liveTVReminders, true)
        func program(_ start: Date, lead: Int, id: String = UUID().uuidString) -> KyroReminder {
            KyroReminder(id: id, kind: .program, title: "News", subtitle: "Channel 5", start: start,
                         end: start.addingTimeInterval(3600), leadMinutes: lead, providerID: "p", channelID: "c",
                         gameID: nil, league: nil, stationID: nil, minuteOfDay: nil, repeatRule: nil, weekday: nil, created: now)
        }
        let soon = program(at(2026, 11, 28, 18), lead: 15, id: "A")
        var plan = KyroReminderPlanner.plan(reminders: [soon], games: [], preferences: prefs, now: now, calendar: calendar, format: format)
        check(plan.count == 1 && plan[0].fireDate == at(2026, 11, 28, 17, 45), "fires lead minutes early")
        check(plan[0].identifier == "kyro.alert.program.A" && plan[0].route == .program("A"), "stable identifier and route")
        check(!plan[0].body.contains("://"), "no addresses in payload")
        let tight = program(now.addingTimeInterval(300), lead: 15)
        plan = KyroReminderPlanner.plan(reminders: [tight], games: [], preferences: prefs, now: now, calendar: calendar, format: format)
        check(plan.first?.fireDate == tight.start, "lead already passed falls back to start time")
        let gone = program(now.addingTimeInterval(-60), lead: 5)
        check(KyroReminderPlanner.plan(reminders: [gone], games: [], preferences: prefs, now: now, calendar: calendar, format: format).isEmpty,
              "started program is not scheduled")
        check(gone.isExpired(at: now.addingTimeInterval(3600)), "ended program reminder expires")
        var categoryOff = prefs; categoryOff.set(.liveTVReminders, false)
        check(KyroReminderPlanner.plan(reminders: [soon], games: [], preferences: categoryOff, now: now, calendar: calendar, format: format).isEmpty,
              "category off cancels")
        // DST: US fall back 2026-11-01 02:00 CDT -> 01:00 CST. A 30-minute lead
        // is an absolute interval, so it stays 30 real minutes across the change.
        let dstStart = at(2026, 11, 1, 1, 15)
        let dstNow = at(2026, 10, 31, 12)
        let dst = KyroReminderPlanner.plan(reminders: [program(dstStart, lead: 30)], games: [], preferences: prefs,
                                           now: dstNow, calendar: calendar, format: format)
        check(dst.first?.fireDate == dstStart.addingTimeInterval(-1800), "absolute lead across DST")
        // Time zones: instants are absolute; travelling does not move a program.
        var tokyo = Calendar(identifier: .gregorian); tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let planTokyo = KyroReminderPlanner.plan(reminders: [soon], games: [], preferences: prefs, now: now, calendar: tokyo, format: format)
        check(planTokyo.first?.fireDate == plan.first.map { _ in at(2026, 11, 28, 17, 45) }, "time zone does not shift absolute reminders")

        // Quiet hours in planning.
        var quietPrefs = prefs
        quietPrefs.quietHours = KyroQuietHours(enabled: true, start: 17 * 60, end: 19 * 60, behavior: .skip)
        let quietPlan = KyroReminderPlanner.plan(reminders: [soon], games: [], preferences: quietPrefs, now: now, calendar: calendar, format: format)
        check(quietPlan.count == 1 && quietPlan[0].silent, "user reminder delivered silently in quiet hours")
        var generic = prefs; generic.preview = .generic
        let genericPlan = KyroReminderPlanner.plan(reminders: [soon], games: [], preferences: generic, now: now, calendar: calendar, format: format)
        check(genericPlan[0].title == "Kyro" && !genericPlan[0].body.contains("News"), "generic previews hide titles")

        // Sports: followed teams, postponement, reschedule, lead/start.
        var sports = fresh
        sports.toggle(team: bears)
        sports.set(.sportsUpcoming, true)
        sports.set(.sportsStart, true)
        sports.sportsLeadMinutes = 60
        func game(_ id: String, _ start: Date, _ status: KyroAlertGame.Status, tbd: Bool = false, home: String = "3") -> KyroAlertGame {
            KyroAlertGame(id: id, league: "nfl", title: "GB @ CHI", start: start, status: status, startTBD: tbd,
                          homeID: home, awayID: "9", score: nil)
        }
        let kickoff = at(2026, 11, 29, 12)
        var sportsPlan = KyroReminderPlanner.plan(reminders: [], games: [game("g1", kickoff, .scheduled)], preferences: sports,
                                                  now: now, calendar: calendar, format: format)
        check(sportsPlan.map(\.identifier) == ["kyro.alert.team.g1.lead", "kyro.alert.team.g1.start"], "lead and start reminders")
        check(sportsPlan[0].fireDate == kickoff.addingTimeInterval(-3600) && sportsPlan[1].body.contains("Not yet confirmed"),
              "start reminder labelled as scheduled")
        for status in [KyroAlertGame.Status.postponed, .canceled, .live, .final] {
            check(KyroReminderPlanner.plan(reminders: [], games: [game("g1", kickoff, status)], preferences: sports, now: now,
                                           calendar: calendar, format: format).isEmpty, "\(status) drops reminders")
        }
        check(KyroReminderPlanner.plan(reminders: [], games: [game("g1", kickoff, .scheduled, tbd: true)], preferences: sports, now: now,
                                       calendar: calendar, format: format).isEmpty, "TBD start has no reminder")
        check(KyroReminderPlanner.plan(reminders: [], games: [game("g1", kickoff, .scheduled, home: "77")], preferences: sports, now: now,
                                       calendar: calendar, format: format).isEmpty, "unfollowed teams ignored")
        // Explicit game reminder follows a reschedule and drops on postponement.
        var gameReminder = program(kickoff, lead: 15, id: "G")
        gameReminder.kind = .game; gameReminder.gameID = "g2"
        let moved = at(2026, 11, 29, 15)
        sportsPlan = KyroReminderPlanner.plan(reminders: [gameReminder], games: [game("g2", moved, .scheduled, home: "55")],
                                              preferences: sports, now: now, calendar: calendar, format: format)
        check(sportsPlan.count == 1 && sportsPlan[0].fireDate == moved.addingTimeInterval(-900), "reminder follows reschedule")
        check(KyroReminderPlanner.plan(reminders: [gameReminder], games: [game("g2", moved, .postponed, home: "55")], preferences: sports,
                                       now: now, calendar: calendar, format: format).isEmpty, "postponed game reminder dropped")

        // Radio: recurrence, weekday triggers, quiet minute.
        var radio = fresh
        radio.set(.radioReminders, true)
        radio.quietHours = KyroQuietHours(enabled: true, start: 6 * 60, end: 8 * 60, behavior: .skip)
        func station(_ rule: KyroReminder.Repeat, minute: Int, weekday: Int? = nil) -> KyroReminder {
            KyroReminder(id: "S\(rule.rawValue)", kind: .station, title: "Jazz FM", subtitle: "Internet Radio", start: nil, end: nil,
                         leadMinutes: 0, providerID: nil, channelID: nil, gameID: nil, league: nil, stationID: "st",
                         minuteOfDay: minute, repeatRule: rule, weekday: weekday, created: now)
        }
        let daily = KyroReminderPlanner.plan(reminders: [station(.daily, minute: 7 * 60)], games: [], preferences: radio, now: now,
                                             calendar: calendar, format: format)
        check(daily.count == 1 && daily[0].repeating?.hour == 7 && daily[0].repeating?.weekday == nil && daily[0].silent,
              "daily trigger, silent inside quiet hours")
        let weekdays = KyroReminderPlanner.plan(reminders: [station(.weekdays, minute: 18 * 60)], games: [], preferences: radio, now: now,
                                                calendar: calendar, format: format)
        check(weekdays.compactMap { $0.repeating?.weekday } == [2, 3, 4, 5, 6] && !weekdays[0].silent, "weekday triggers")
        let weekly = KyroReminderPlanner.plan(reminders: [station(.weekly, minute: 600, weekday: 7)], games: [], preferences: radio, now: now,
                                              calendar: calendar, format: format)
        check(weekly.count == 1 && weekly[0].repeating?.weekday == 7, "weekly trigger")
        check(station(.daily, minute: 1).expiry == nil, "recurring reminders never expire")

        // Bounded scheduling: nearest first, never more than the budget.
        let many = (0..<120).map { program(now.addingTimeInterval(Double($0 + 1) * 3600), lead: 0, id: "P\($0)") }
        let bounded = KyroReminderPlanner.plan(reminders: many.shuffled(), games: [], preferences: prefs, now: now, calendar: calendar, format: format)
        check(bounded.count == KyroReminderPlanner.budget && bounded.first?.identifier == "kyro.alert.program.P0", "bounded, nearest first")
        check(Set(bounded.map(\.identifier)).count == bounded.count, "identifiers unique")
        check(KyroReminderPlanner.plan(reminders: many, games: [], preferences: off, now: now, calendar: calendar, format: format).isEmpty,
              "master switch schedules nothing")

        // Routes: opaque, strict parsing, round trip.
        let routes: [KyroAlertRoute] = [.program("A-1"), .reminder("B"), .station("C"), .game(KyroAlertRoute.token("espn.nfl.1")),
                                        .series(KyroAlertRoute.token("s")), .request(KyroAlertRoute.token("r")), .update, .settings("sports")]
        for route in routes { check(KyroAlertRoute(route.url) == route, "route round-trip \(route)") }
        check(KyroAlertRoute(URL(string: "kyro://alert/v1/program/a?play=1")!) == nil, "query rejected")
        check(KyroAlertRoute(URL(string: "kyro://alert/v1/program/http:%2F%2Fx")!) == nil, "addresses rejected")
        check(KyroAlertRoute(URL(string: "kyro://alert/v1/settings/bogus")!) == nil, "unknown area rejected")
        check(KyroAlertRoute(URL(string: "kyro://widget/v1/program/a")!) == nil, "other hosts rejected")
        let requestToken = KyroAlertRoute.requestToken(scope: "profile-a", requestID: "request")
        let requestTargets = [requestToken: "library-item"]
        let requestScopes = ["profile-a": ["request": true], "profile-b": ["request": true]]
        check(KyroAlertRoute.requestContent(token: requestToken, scope: "profile-a", requests: requestScopes,
                                            targets: requestTargets) == "library-item", "matching profile opens a request")
        for scope in ["profile-b", nil] {
            check(KyroAlertRoute.requestContent(token: requestToken, scope: scope, requests: requestScopes,
                                                targets: requestTargets) == nil, "request tap requires its own profile")
        }
        check(KyroAlertRoute.requestContent(token: requestToken, scope: "profile-a", requests: ["profile-a": ["request": false]],
                                            targets: requestTargets) == nil, "stale unavailability blocks the tap")
        check(KyroAlertHash.hex("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "sha256 vector")
        check(KyroAlertHash.hex("") == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", "sha256 empty")

        // Event detection and deduplication.
        let baseline = KyroAlertDiff.newItems(known: nil, current: ["e1", "e2"])
        check(baseline.fresh.isEmpty && baseline.baseline == ["e1", "e2"], "first look is a baseline")
        let next = KyroAlertDiff.newItems(known: baseline.baseline, current: ["e1", "e2", "e3"])
        check(next.fresh == ["e3"], "only new episodes")
        let events = KyroAlertDiff.sportsEvents(previous: ["a": .scheduled, "b": .live, "c": .scheduled, "d": .final],
                                                current: [game("a", kickoff, .live), game("b", kickoff, .final),
                                                          game("c", kickoff, .postponed), game("d", kickoff, .final),
                                                          game("e", kickoff, .final)])
        check(events.map { "\($0.0.id):\($0.1.rawValue)" } == ["a:started", "b:final"], "status transitions only")
        check(KyroAlertDiff.becameAvailable(previous: nil, current: ["r": true]).isEmpty, "request baseline")
        check(KyroAlertDiff.becameAvailable(previous: ["r": false, "s": true], current: ["r": true, "s": true, "t": true]) == ["r"],
              "request became available once")
        var dedup = KyroAlertDedup()
        check(dedup.claim("x") && !dedup.claim("x"), "dedup claims once")
        for i in 0..<1000 { _ = dedup.claim("k\(i)") }
        check(dedup.keys.count == KyroAlertDedup.capacity && !dedup.contains("x"), "dedup bounded")

        // Update source parsing.
        let source = Data(#"{"apps":[{"bundleIdentifier":"com.cubbiestream.kyro","versions":[{"version":"1.0.152","buildVersion":"152"},{"version":"1.0.150","buildVersion":"150"}]},{"bundleIdentifier":"com.cubbiestream.kyro.tvos","versions":[{"version":"1.0.200","buildVersion":"200"}]}]}"#.utf8)
        let newer = KyroAlertDiff.newerBuild(in: source, bundleID: "com.cubbiestream.kyro", installed: 151)
        check(newer?.build == 152 && newer?.version == "1.0.152", "newer iOS build found, tvOS ignored")
        check(KyroAlertDiff.newerBuild(in: source, bundleID: "com.cubbiestream.kyro", installed: 152) == nil, "no alert when current")
        check(KyroAlertDiff.newerBuild(in: Data("nope".utf8), bundleID: "x", installed: 1) == nil, "malformed source ignored")

        // Categories describe their delivery honestly.
        for category in KyroAlertCategory.allCases {
            check(category.delivery != .remote, "\(category) is local; remote push is reported separately")
        }
        check(KyroAlertCategory.sportsLive.delivery == .refresh && KyroAlertCategory.sportsStart.delivery == .scheduled,
              "live alerts are refresh-based, start reminders scheduled")

        // Settings Backup: portable choices only, strict restore, nothing sensitive.
        var portable = fresh
        portable.enabled = true
        portable.categories = [.sportsFinal, .radioReminders]
        portable.preview = .generic
        portable.sportsLeadMinutes = 60
        portable.toggle(team: bears)
        portable.toggle(series: KyroFollowedSeries(scope: "srv-profile", contentID: "secret-series", title: "Private"))
        portable.quietHours = KyroQuietHours(enabled: true, start: 1320, end: 420, behavior: .skip)
        var restored = KyroNotificationPreferences()
        try KyroNotificationBackup.applyChoices(KyroNotificationBackup.choices(portable), to: &restored)
        restored.quietHours = try KyroNotificationBackup.applyQuiet(KyroNotificationBackup.quiet(portable.quietHours))
        restored.teams = try KyroNotificationBackup.applyTeams(KyroNotificationBackup.teams(portable.teams))
        check(restored.categories == portable.categories && restored.preview == .generic && restored.sportsLeadMinutes == 60,
              "choices restore")
        check(restored.quietHours == portable.quietHours, "quiet hours restore")
        check(restored.teams.map(\.id) == ["nfl.3"] && restored.teams[0].name == "Bears", "teams restore")
        check(restored.series.isEmpty, "followed series are never exported")
        let exported = [KyroNotificationBackup.choices(portable), KyroNotificationBackup.quiet(portable.quietHours),
                        KyroNotificationBackup.teams(portable.teams)]
        for value in exported {
            check(!SettingsBackupSafety.isSuspiciousValue(value), "backup values are safe")
            check(!"\(value)".contains("secret-series") && !"\(value)".contains("srv-profile"), "no server or profile data")
            if case .record(let fields) = value {
                for key in fields.keys { check(!SettingsBackupSafety.isSensitiveName(key), "field \(key) allowed") }
            }
        }
        for id in ["alerts.choices", "alerts.quietHours", "alerts.teams"] {
            check(!SettingsBackupSafety.isSensitiveName(id), "\(id) allowed")
        }
        check((try? KyroNotificationBackup.applyQuiet(.record(["enabled": .bool(true), "start": .int(5000), "end": .int(1)]))) == nil,
              "out-of-range quiet hours rejected")
        check((try? KyroNotificationBackup.applyTeams(.array([.string("nfl||x")]))) == nil, "malformed team rejected")
        var unchanged = KyroNotificationPreferences()
        check((try? KyroNotificationBackup.applyChoices(.string("x"), to: &unchanged)) == nil && unchanged == KyroNotificationPreferences(),
              "bad choices leave preferences untouched")
        check(!SettingsBackupGroup.notifications.isDeviceSpecific, "notification group is portable")

        print("Build 151 notification host checks passed: \(passed)")
    }
}
#endif
