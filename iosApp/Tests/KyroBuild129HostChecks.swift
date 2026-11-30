#if KYRO_STANDALONE_TESTS
import AppKit
import Foundation
import SwiftUI

struct EPGProgram {
    let id = ""
    let channelID = ""
    let title = ""
    let start = Date()
    let end = Date()
    let summary: String? = nil
}

enum KyroPerformanceDiagnostics {
    static func playbackBuffering(_ isBuffering: Bool) {}
}

final class LiveTVStartupTrace {
    enum Outcome { case incomplete }
    let id = UUID()
    func record(_ event: String, detail: String? = nil) {}
    func finish(_ outcome: Outcome) {}
}

final class AetherLiveTVEngine {
    func prepareRuntimeDiagnostics(sessionID: UUID, generation: Int, route: LiveTVStreamRoute) {}
}

private final class DummyRadioOwner {}

@MainActor
private final class IdleLiveTVScheduler: LiveTVScheduling {
    var now: Double { 0 }
    func schedule(after seconds: Double, _ action: @escaping @MainActor @Sendable () -> Void) -> LiveTVTimerHandle {
        LiveTVTimerHandle {}
    }
}

@MainActor
private final class RecordingLiveTVOutput: LiveTVPlaybackOutput {
    var pauses = 0
    var events: [String] = []
    func load(_ url: URL, generation: Int) { events.append("load") }
    func pause() { pauses += 1 }
    func resume() {}
    func clear(final: Bool) { events.append("clear") }
    func recoverLiveSource(_ url: URL, generation: Int) -> Bool { true }
}

@MainActor
private final class RecordingMusicEngine: LiveTVEngineDriving {
    var onPhase: ((LiveTVEnginePhase) -> Void)?
    var onLiveSourceReset: (() -> Void)?
    var onSystemInterruption: (() -> Void)?
    var onSystemInterruptionEnded: (() -> Void)?
    var onAudioRouteLost: (() -> Void)?
    private(set) var stops = 0
    private(set) var loads: [LiveTVStreamRoute] = []
    private let events = AsyncStream<LiveTVStreamRoute>.makeStream()
    var loadedRoutes: AsyncStream<LiveTVStreamRoute> { events.stream }

    func load(_ url: URL, route: LiveTVStreamRoute) async throws {
        loads.append(route)
        events.continuation.yield(route)
    }
    func recoverLiveSource() -> Bool { false }
    func play() {}
    func pause() {}
    func stop(final: Bool, releaseAudioSession: Bool) { stops += 1 }
}

private struct MoreMenuEnvKey: EnvironmentKey {
    static let defaultValue: [String]? = nil
}

private extension EnvironmentValues {
    var testMoreMenu: [String]? {
        get { self[MoreMenuEnvKey.self] }
        set { self[MoreMenuEnvKey.self] = newValue }
    }
}

private struct MoreMenuProbe: View {
    @Environment(\.testMoreMenu) private var items
    let onRead: ([String]?) -> Void

    var body: some View {
        let _ = onRead(items)
        Color.clear
    }
}

@main @MainActor
enum KyroBuild129HostChecks {
    static var count = 0
    static func check(_ condition: Bool, _ title: String) {
        precondition(condition, title)
        count += 1
    }

    static func main() async throws {
        moreMenuOverlayPropagation()
        fourthTabRadioAndPersistence()
        radioRouteAndHomeNavigationPolicies()
        liveTVPiPResumeYieldsRadio()
        liveTVMusicFallback()
        await liveTVMusicSessionTeardown()
        programmeSchedule()
        try sourceContracts()
        print("Build 129: \(count) navigation, reachability and PiP checks passed.")
    }

    static func liveTVMusicSessionTeardown() async {
        let engine = RecordingMusicEngine()
        let session = LiveTVPlayerSession(scheduler: IdleLiveTVScheduler(), makeEngine: { engine }, isOtherVideoActive: { false })
        func channel(_ id: String, mode: LiveTVMusicPlayback = .standard) -> LiveTVChannel {
            LiveTVChannel(id: id, guideID: id, name: id, streamURL: URL(string: "https://tv.example/\(id).ts")!,
                          logoURL: nil, category: "Music", musicPlayback: mode)
        }
        session.play(channel("superseded"))
        session.play(channel("music", mode: .audioOnly))
        check(engine.stops == 2 && session.enginesCreated == 1, "the same engine is stopped before each replacement load")
        var routes = engine.loadedRoutes.makeAsyncIterator()
        let route = await routes.next()
        check(route == .audioOnly && engine.loads == [.audioOnly], "the cancelled tune never reaches the engine")
        session.stop()
        check(engine.stops == 3 && session.state == .stopped, "closing Live TV stops the audio engine")
    }

    static func liveTVMusicFallback() {
        let output = RecordingLiveTVOutput()
        let controller = LiveTVPlaybackController(scheduler: IdleLiveTVScheduler())
        controller.output = output
        let url = URL(string: "https://tv.example/live.ts")!
        controller.play(channelID: "music", url: url, musicPlayback: .videoWithAudioFallback)
        let first = controller.generation
        let failure = LiveTVEnginePhase.failed(.audioUnavailable, detail: "audioBridgeProducedNoOutput")
        controller.phaseChanged(failure, generation: first)
        check(controller.playsAudioOnly && controller.state == .connecting && controller.generation != first,
              "a music handoff retries the bridge failure on the audio route")
        check(output.events == ["load", "load"], "fallback requests one replacement load")
        controller.phaseChanged(failure, generation: first)
        check(controller.state == .connecting, "a stale bridge failure cannot fail the replacement")
        controller.phaseChanged(.playing, generation: controller.generation)
        check(controller.state == .playing, "the audio route becomes ready on audio motion")
        controller.phaseChanged(failure, generation: controller.generation)
        check(controller.state == .failed && output.events == ["load", "load", "clear"], "no second fallback")

        controller.play(channelID: "video", url: url)
        controller.phaseChanged(failure, generation: controller.generation)
        check(!controller.playsAudioOnly && controller.state == .failed, "ordinary video never falls back")
        controller.play(channelID: "other-music", url: url, musicPlayback: .videoWithAudioFallback)
        controller.phaseChanged(.failed(.audioUnavailable, detail: "audioSessionFailed"), generation: controller.generation)
        check(!controller.playsAudioOnly && controller.state == .failed, "a system audio-session failure does not force audio-only")
        controller.play(channelID: "listen", url: url, musicPlayback: .audioOnly)
        check(controller.playsAudioOnly, "explicit Listen starts directly in audio-only mode")
    }

    static func programmeSchedule() {
        let now = Date(timeIntervalSince1970: 1000)
        func show(_ title: String, _ start: Double, _ end: Double, summary: String? = nil) -> LiveTVProgram {
            LiveTVProgram(id: title, channelID: "example", title: title,
                          startsAt: now.addingTimeInterval(start), endsAt: now.addingTimeInterval(end), summary: summary)
        }
        let current = show("Hits 1 with Alex D.", -60, 60, summary: "Full provider description.")
        let next = show("The Weekend Countdown", 60, 120)
        let later = show("Verified with Davis Burleson", 120, 180)
        let schedule = LiveTVProgrammeSchedule(current: current, candidates: [later, next, current, next], at: now)
        check(schedule.current?.summary == "Full provider description." && current.progress(at: now) == 0.5,
              "description and progress come from the current EPG entry")
        check(schedule.upcoming == [next, later], "upcoming entries are ordered, deduplicated and exclude the current item")
        check(LiveTVProgrammeSchedule(current: current, candidates: [next], at: current.endsAt).current == nil,
              "a programme is not current at its end boundary")
    }

    /// Confirms the SwiftUI rule that caused Build 128's regression: `.environment`
    /// applied before `.overlay` does NOT reach the overlay, whereas `.environment`
    /// applied outside `.overlay` reaches both the wrapped content and the overlay.
    static func moreMenuOverlayPropagation() {
        var beforeOverlayValue: [String]? = ["sentinel"]
        var afterOverlayValue: [String]?
        var innerValue: [String]?

        let view = MoreMenuProbe(onRead: { innerValue = $0 })
            .overlay(alignment: .top) {
                MoreMenuProbe(onRead: { afterOverlayValue = $0 })
            }
            .environment(\.testMoreMenu, ["Calendar", "Radio"])
            .overlay(alignment: .bottom) {
                MoreMenuProbe(onRead: { beforeOverlayValue = $0 })
            }

        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 320, height: 200)
        host.layoutSubtreeIfNeeded()

        check(innerValue == ["Calendar", "Radio"], "wrapped shell content reads More menu environment")
        check(afterOverlayValue == ["Calendar", "Radio"], "overlay inside .environment reads More menu")
        check(beforeOverlayValue == nil, "overlay outside .environment reads nil (regression explanation)")
    }

    static func fourthTabRadioAndPersistence() {
        let suite = "kyro.build129.nav.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        check(KyroFourthTab.default == .sports, "Sports remains the default fourth tab")
        check(KyroFourthTab.allCases == [.sports, .forYou, .favorites, .radio, .podcasts],
              "the fourth slot offers Radio and Podcasts independently")

        let fiveTabs = KyroGlobalDestination.tabDestinations(fourthTab: .radio)
        check(fiveTabs == [.home, .movies, .series, .radio, .liveTV] && fiveTabs.count == 5,
              "five-tab layout preserved when Radio is the fourth tab")

        let store = KyroGlobalNavigationStore(defaults: defaults)
        check(store.preferences.fourthTab == .sports, "fresh store defaults to Sports")
        check(!store.selectIfTab(.radio), "cannot select Radio tab while Sports is the fourth tab")

        store.preferences.fourthTab = .radio
        check(store.selectIfTab(.radio) && store.selectedDestination == .radio,
              "selecting Radio as fourth tab makes it selectable")

        let reloaded = KyroGlobalNavigationStore(defaults: defaults)
        check(reloaded.preferences.fourthTab == .radio, "fourthTab = .radio persists in UserDefaults")
        check(reloaded.tabDestinations == [.home, .movies, .series, .radio, .liveTV],
              "reloaded store keeps five tabs with Radio")

        // Switching away from Radio while on Radio keeps selection on the new 4th tab.
        reloaded.selectIfTab(.radio)
        reloaded.preferences.fourthTab = .sports
        check(reloaded.selectedDestination == .sports, "switching fourth tab updates hidden selection safely")

        let oldData = Data(#"{"schemaVersion":1,"style":"glassDock","fourthTab":"radio","autoCollapse":false}"#.utf8)
        let old = try! JSONDecoder().decode(KyroGlobalNavigationPreferences.self, from: oldData)
        check(old.fourthTab == .radio && old.style == .glassDock && !old.autoCollapse,
              "the Build 137 radio choice migrates without changing presentation preferences")
        reloaded.preferences.fourthTab = .podcasts
        check(KyroGlobalNavigationStore(defaults: defaults).preferences.fourthTab == .podcasts,
              "the independent Podcasts choice survives relaunch")

        // Existing primary destinations stay intact.
        for choice in KyroFourthTab.allCases {
            let tabs = KyroGlobalDestination.tabDestinations(fourthTab: choice)
            check(tabs.count == 5 && tabs[0] == .home && tabs[1] == .movies && tabs[2] == .series && tabs[4] == .liveTV,
                  "five-tab frame intact for \(choice.rawValue)")
        }
    }

    static func radioRouteAndHomeNavigationPolicies() {
        let defaultTabs = KyroGlobalDestination.tabDestinations(fourthTab: .sports)
        let radioTabs = KyroGlobalDestination.tabDestinations(fourthTab: .radio)

        // More menu visibility for Radio.
        check(KyroAudioDestination.moreEntries(unifiedShell: true, tabDestinations: defaultTabs).contains(.radio),
              "More includes Radio when Sports is the fourth tab")
        check(!KyroAudioDestination.moreEntries(unifiedShell: true, tabDestinations: radioTabs).contains(.radio),
              "More omits Radio when Radio is already the fourth tab")
        check(KyroAudioDestination.moreEntries(unifiedShell: false, tabDestinations: defaultTabs).isEmpty,
              "legacy/iPad shell uses profile/sidebar entries rather than unified More menu")

        // Profile menu visibility for iPad and legacy iPhone shell.
        check(KyroAudioDestination.legacyProfileEntries(unifiedShell: true).isEmpty,
              "unified iPhone profile menu does not duplicate More/tab Radio")
        check(KyroAudioDestination.legacyProfileEntries(unifiedShell: false).contains(.radio),
              "iPad and legacy iPhone profile menu expose Radio")

        // Home Radio shelf header & entry-point routing.
        check(KyroAudioDestination.radio.openTarget(unifiedShell: true, tabDestinations: radioTabs) == .tab,
              "Home shelf header selects Radio tab when Radio is the fourth tab")
        check(KyroAudioDestination.radio.openTarget(unifiedShell: true, tabDestinations: defaultTabs) == .secondaryRoute,
              "Home shelf header pushes secondary Radio route when Sports is the fourth tab")
        check(KyroAudioDestination.radio.openTarget(unifiedShell: false, tabDestinations: radioTabs) == .secondaryRoute,
              "iPad and legacy shell push secondary Radio route")

        check(KyroAudioDestination.moreEntries(unifiedShell: true, tabDestinations: defaultTabs) == [.radio, .podcasts],
              "Sports default leaves both audio destinations in More, once each")
        let podcastTabs = KyroGlobalDestination.tabDestinations(fourthTab: .podcasts)
        check(podcastTabs == [.home, .movies, .series, .podcasts, .liveTV], "Podcasts occupies only the fourth slot")
        check(KyroAudioDestination.moreEntries(unifiedShell: true, tabDestinations: podcastTabs) == [.radio] &&
              KyroAudioDestination.moreEntries(unifiedShell: true, tabDestinations: radioTabs) == [.podcasts],
              "More omits the audio destination that already has a main tab")
        check(KyroAudioDestination.legacyProfileEntries(unifiedShell: false) == [.radio, .podcasts],
              "legacy profile/sidebar routes expose both pages")
        check(KyroAudioDestination.podcasts.openTarget(unifiedShell: true, tabDestinations: podcastTabs) == .tab &&
              KyroAudioDestination.podcasts.openTarget(unifiedShell: true, tabDestinations: radioTabs) == .secondaryRoute,
              "Podcasts Home headers use the correct tab or pushed destination")
    }

    static func liveTVPiPResumeYieldsRadio() {
        let exclusivity = KyroPlaybackExclusivity.shared
        let radioOwner = DummyRadioOwner()
        var radioYields = 0
        exclusivity.register(radioOwner, source: .radio) { radioYields += 1 }
        defer { exclusivity.unregister(radioOwner) }

        var isInPiP = true
        let output = RecordingLiveTVOutput()
        let controller = LiveTVPlaybackController(scheduler: IdleLiveTVScheduler())
        controller.output = output
        controller.isTransportInPictureInPicture = { isInPiP }
        let url = URL(string: "https://tv.example/live.m3u8")!

        controller.play(channelID: "ch1", url: url)
        check(radioYields == 1, "starting Live TV yields active radio")
        controller.phaseChanged(.playing, generation: controller.generation)
        controller.togglePlayback()
        check(controller.state == .paused, "Live TV pauses")

        // Start Radio while Live TV PiP is paused, then resume Live TV directly via AVKit PiP Play.
        exclusivity.begin(radioOwner, source: .radio)
        controller.phaseChanged(.playing, generation: controller.generation)
        check(controller.state == .playing, "PiP Play transitions paused Live TV back to playing")
        check(radioYields == 2, "resuming Live TV from PiP invokes playback exclusivity and yields radio")

        // Outside PiP without system resume permission, automatic engine `.playing` is rejected and does NOT yield radio.
        controller.togglePlayback()
        isInPiP = false
        controller.phaseChanged(.playing, generation: controller.generation)
        check(controller.state == .paused && output.pauses == 3, "viewer pause stands outside PiP")
        check(radioYields == 2, "rejected engine resume never yields radio")

        // System interruption resume also yields radio.
        controller.togglePlayback() // -> playing
        check(radioYields == 3, "manual resume yields radio")
        controller.pauseForSystemInterruption(canResumeAutomatically: true)
        controller.resumeAfterSystemInterruption()
        check(radioYields == 4, "system interruption resume yields radio")
    }

    static func sourceContracts() throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        func source(_ path: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        }

        let content = try source("iosApp/iosApp/ContentView.swift")
        let headerOverlayRange = content.range(of: "KyroAppHeader(router: router, scrollStates: kyroShellScrollStates, store: kyroNavigation)")!.lowerBound
        let statusOverlayRange = content.range(of: "statusColumnBar(statusColumn)")!.lowerBound
        let moreEnvRange = content.range(of: ".environment(\\.kyroMoreMenu, moreMenuContext)")!.lowerBound
        check(moreEnvRange > headerOverlayRange && moreEnvRange > statusOverlayRange,
              "ContentView places .environment(\\.kyroMoreMenu, moreMenuContext) outside KyroAppHeader and statusColumnBar overlays")
        check(content.contains("KyroGlobalDestination.moreDestinations(primary: kyroNavigation.tabDestinations)"),
              "More menu checks whether Radio is already the fourth tab")
        check(content.contains("kyroSidebarRadio"),
              "iPad sidebar exposes Radio")
        check(content.contains("KyroRadioView(isSecondaryDestination: true, browsing: radioBrowsing())"),
              "secondary Radio route pushes its own page with isSecondaryDestination")
        // Build 153 reconciliation: since Build 149 the dedicated pages share
        // the app-wide browsing state, so widget and Shortcut routes reach it.
        check(content.contains("KyroPodcastBrowser(isSecondaryDestination: true, browsing: podcastBrowsing())") &&
              content.contains("func radioBrowsing() -> KyroRadioBrowsing { .shared }") &&
              content.contains("func podcastBrowsing() -> KyroPodcastBrowsing { .shared }"),
              "the shell supplies the shared browsing state to the dedicated pages")
        let podcast = try source("iosApp/iosApp/Kyro/Podcasts/KyroPodcastBrowser.swift")
        let rail = try source("iosApp/iosApp/Kyro/Podcasts/KyroHomePodcastRail.swift")
        check(rail.contains("KyroAudioDestination.podcasts.open(router: router)") && rail.contains("openHeader: openPodcasts"),
              "Podcast Home shelf headers navigate independently")
        check(!podcast.contains("KyroAudioSelector") && podcast.contains("scrollState(for: .podcasts)") &&
              podcast.contains(".navigationDestination(item: $discovery.destination)"),
              "Podcasts retains inline show navigation and its own shell scroll state without a cross-page selector")

        let debugShell = try source("iosApp/iosApp/Kyro/KyroDebugLiveTVFixtureRoute.swift")
        let debugOverlay = debugShell.range(of: "KyroAppHeader(router: router, scrollStates: scrollStates, store: store)")!.lowerBound
        let debugMoreEnv = debugShell.range(of: ".environment(\\.kyroMoreMenu, moreMenu)")!.lowerBound
        check(debugMoreEnv > debugOverlay,
              "debug unified shell places .environment(\\.kyroMoreMenu, moreMenu) outside KyroAppHeader overlay")

        let radioViews = try source("iosApp/iosApp/Kyro/Radio/KyroRadioViews.swift")
        check(radioViews.contains("KyroAudioDestination.radio.open(router: router)") && radioViews.contains("kyroHomeRadioHeader-"),
              "Radio Home shelf headers open Radio via the shared audio routing policy")
        check(radioViews.contains("var isHostedTab: Bool") && radioViews.contains("KyroRadioSettingsForm"),
              "KyroRadioView adapts to fourth-tab hosting and shares KyroRadioSettingsForm")

        let settings = try source("iosApp/iosApp/Screens/Settings/IOSSettingsOverview.swift")
        check(settings.contains("KyroRadioSettingsRow()"), "Settings overview includes Radio Settings row")

        let topBar = try source("iosApp/iosApp/Components/TabTopBarActions.swift")
        check(topBar.contains("KyroAudioDestination.legacyProfileEntries") && topBar.contains("audio.open(router: router)"),
              "Profile menu offers Radio on iPad and legacy shell")

    }
}
#endif
