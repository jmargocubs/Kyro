#if KYRO_WIDGET_HOST_TESTS
import Foundation

@main
enum KyroBuild149HostChecks {
    static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let now = Date()
        let privateID = "https://username:password@example.com/private/stream?token=not-public"
        let token = KyroWidgetRoute.token(privateID)
        precondition(token.count == 64 && !token.contains("example.com"))
        let actions = KyroWidgetKind.allCases.map(KyroWidgetRoute.open) +
            [.episode(token), .resume(token), .station(token), .collection("siriusXM")]
        precondition(actions.allSatisfy { KyroWidgetRoute($0.url) == $0 })
        for bad in ["https://widget/v1/open/radio", "kyro://elsewhere/v1/open/radio",
                    "kyro://widget/v1/open/radio?play=1", "kyro://widget/v1/station/raw",
                    "kyro://widget/v1/open/%72adio", "kyro://widget/v2/open/radio",
                    "kyro://widget:5/v1/open/radio", "kyro://widget/v1/open/RADIO"] {
            precondition(KyroWidgetRoute(URL(string: bad)!) == nil)
        }
        precondition(KyroWidgetSnapshot.read(from: directory, now: now) == nil)
        let item = KyroWidgetSnapshot.Item(id: token, title: "Episode", subtitle: "Show", progress: 0.25, remaining: 300)
        var snapshot = KyroWidgetSnapshot(date: now)
        snapshot.continuing = item
        snapshot.week = .init(listening: 600, completed: 2, saved: 60, days: [300, 300, 0, 0, 0, 0, 0],
                              ends: now.addingTimeInterval(2000))
        try snapshot.write(to: directory)
        precondition(KyroWidgetSnapshot.read(from: directory, now: now) == snapshot)
        let serialized = try String(contentsOf: KyroWidgetSnapshot.url(in: directory), encoding: .utf8)
        precondition(!serialized.contains("password") && !serialized.contains("stream") && !serialized.contains("example.com"))
        precondition(KyroWidgetSnapshot.read(from: directory, now: now.addingTimeInterval(2000))?.week == nil)
        precondition(KyroWidgetSnapshot.read(from: directory, now: now.addingTimeInterval(KyroWidgetSnapshot.life)) == nil)
        precondition(KyroWidgetSnapshot.read(from: directory, now: now.addingTimeInterval(-1)) == nil)
        snapshot.releaseCount = 11
        try snapshot.write(to: directory)
        precondition(KyroWidgetSnapshot.read(from: directory, now: now) == snapshot)
        var oversized = snapshot
        oversized.continuing?.artwork = Data(repeating: 1, count: KyroWidgetSnapshot.maximumBytes)
        do {
            try oversized.write(to: directory)
            preconditionFailure("oversized payload was accepted")
        } catch {
            precondition(KyroWidgetSnapshot.read(from: directory, now: now) == snapshot)
        }
        let widget = try String(contentsOfFile: "iosApp/KyroWidgets/KyroWidgets.swift", encoding: .utf8)
        let publisher = try String(contentsOfFile: "iosApp/iosApp/Kyro/Widgets/KyroWidgetPublisher.swift", encoding: .utf8)
        let root = try String(contentsOfFile: "iosApp/iosApp/ContentView.swift", encoding: .utf8)
        precondition(widget.contains("home && kind != .radio") && widget.contains(".privacySensitive()"))
        precondition(widget.contains("Open & Resume") && !widget.contains("AppIntent") && !widget.contains("URLSession"))
        precondition(publisher.contains("pending == nil") && publisher.contains("minimumPublishInterval") && publisher.contains("minimumReloadInterval"))
        precondition(publisher.contains("KyroPodcastEpisodePool.newEntries()") && publisher.contains("KyroPodcastAutoplayController.upcoming"))
        precondition(publisher.contains("hidden.contains(source.category)") && publisher.contains("excludedProviders"))
        precondition(root.contains("player.play(entry)") && root.contains("canCompletePlayDeepLink") &&
                     root.contains("stationState == player.state") && root.contains("KyroWidgetPublisher.isVisible"))
        print("Build 149 widget routes, allowlisted snapshots, expiry, bounded atomic writes and integration contracts passed.")
    }
}
#endif
