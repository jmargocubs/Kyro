#if KYRO_SHORTCUT_HOST_TESTS
import Foundation

@main
enum KyroBuild150HostChecks {
    static func main() throws {
        let now = Date()
        let media = KyroShortcutTicket(id: UUID(), command: .episode("opaque"), scope: "profile-a", time: now)
        precondition(media.accepts(media.url, at: now))
        precondition(!media.accepts(media.url, at: now.addingTimeInterval(KyroShortcutTicket.life)))
        precondition(!media.accepts(media.url, at: now.addingTimeInterval(-1)))
        precondition(!media.accepts(URL(string: media.url.absoluteString + "?play=1")!, at: now))
        precondition(!media.accepts(KyroWidgetRoute.open(.continueListening).url, at: now))
        precondition(!media.accepts(KyroShortcutTicket(id: UUID(), command: .resumeRadio, scope: nil, time: now).url, at: now))
        precondition(!media.url.absoluteString.contains("opaque") && !media.url.absoluteString.contains("profile"))
        precondition(media.mayRun(in: "profile-a", authenticated: true, requiresSelection: false))
        precondition(!media.mayRun(in: "profile-a", authenticated: false, requiresSelection: false))
        precondition(!media.mayRun(in: "profile-a", authenticated: true, requiresSelection: true))
        precondition(!media.mayRun(in: "profile-b", authenticated: true, requiresSelection: false))
        precondition(!media.mayRun(in: nil, authenticated: true, requiresSelection: false))
        let nav = KyroShortcutTicket(id: UUID(), command: .open(.guide), scope: nil, time: now)
        precondition(!nav.mayRun(in: "profile-a", authenticated: false, requiresSelection: false))
        precondition(nav.mayRun(in: "profile-a", authenticated: true, requiresSelection: false))
        for destination in KyroShortcutDestination.allCases {
            precondition(KyroShortcutCommand.open(destination).navigationOnly)
        }
        for control in KyroShortcutTransport.allCases {
            precondition(!KyroShortcutCommand.transport(control).navigationOnly)
        }
        precondition(!KyroShortcutCommand.enqueue("episode").navigationOnly)
        precondition(!KyroShortcutCommand.sleep(15).navigationOnly)

        let root = "iosApp/iosApp"
        func source(_ path: String) throws -> String {
            try String(contentsOfFile: root + "/" + path, encoding: .utf8)
        }
        let intents = try source("Siri/KyroAppIntents.swift")
        let intentCount = intents.components(separatedBy: ": KyroForegroundIntent {").count - 1
        precondition(intentCount == 13)
        precondition(intents.components(separatedBy: "static let openAppWhenRun = true").count - 1 == intentCount)
        precondition(intents.components(separatedBy: ".requiresLocalDeviceAuthentication").count - 1 == intentCount)
        let registration = try source("Siri/SiloIntents.swift")
        for name in ["ResumeKyroPodcastIntent", "ResumeKyroRadioIntent", "OpenKyroSportsIntent", "OpenKyroNewReleasesIntent", "OpenKyroGuideIntent", "SearchInSiloIntent"] {
            precondition(registration.contains("intent: " + name + "()"))
        }
        let entities = try source("Siri/KyroShortcutEntities.swift")
        precondition(entities.contains("EntityStringQuery") && entities.contains("scope == inbox.scope"))
        precondition(!entities.contains("streamURL") && !entities.contains("feedURL") && !entities.contains("URLSession"))
        let runtime = try source("Siri/KyroShortcutRuntime.swift")
        precondition(runtime.contains("library.enqueue(item, currentID: podcast.current?.id)"))
        precondition(runtime.contains("arbiter.isCurrentClaimant(podcast)") && runtime.contains("arbiter.isCurrentClaimant(radio)"))
        precondition(runtime.contains("visibleLiveFavorite(channel)") && runtime.contains("hidden.contains(channel.category)"))
        precondition(runtime.contains("scope != nil && UIApplication.shared.isProtectedDataAvailable"))
        let router = try source("ContentView.swift")
        precondition(router.contains("canCompletePlayDeepLink(revision: revision, identity: identity) && scenePhase == .active"))
        precondition(router.contains("handleWidgetRoute(.open(.statistics)") && router.contains("handleShortcutTicket"))
        print("Build 150 one-shot admission, profile gating, intent registration, entities, navigation and player contracts passed.")
    }
}
#endif
