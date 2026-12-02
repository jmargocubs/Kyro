#if KYRO_BUILD163_HOST_TESTS
import Foundation

/// Build 163: the universal sidebar's model (order, visibility, targets, saved stacks, edge
/// policy) and the cinematic loading screen's content and lifecycle, plus source contracts for
/// the SwiftUI and UIKit wiring that host checks cannot run.
@main @MainActor
enum KyroBuild163HostChecks {
    private static var count = 0
    private static func check(_ valid: Bool, _ message: String) {
        precondition(valid, message)
        count += 1
    }

    static func main() throws {
        preferences()
        try preferencesCoding()
        targets()
        highlight()
        stacks()
        edgePolicy()
        storePersistence()
        cinematicHint()
        cinematicContent()
        cinematicPhase()
        try contracts()
        print("Build 163 navigation and cinematic loading: \(count) checks passed.")
    }

    // MARK: Sidebar

    private static func preferences() {
        let standard = KyroSidebarPreferences.standard
        check(standard.order == KyroSidebarDestination.allCases, "default order lists every destination once")
        check(standard.order.first == .home && standard.order.last == .settings, "Home first, Settings last")
        let required = ["home", "movies", "series", "liveTV", "sports", "radio", "podcasts", "search",
                        "downloads", "favorites", "settings"]
        check(required.allSatisfy { KyroSidebarDestination(rawValue: $0) != nil },
              "every major destination the brief names has a row")
        check(KyroSidebarDestination.sports.title == "Sports Hub", "Sports reads as Sports Hub")

        var prefs = standard
        prefs.setHidden(.home, true)
        prefs.setHidden(.settings, true)
        check(!prefs.isHidden(.home) && !prefs.isHidden(.settings), "Home and Settings cannot be hidden")
        prefs.setHidden(.calendar, true)
        check(prefs.isHidden(.calendar), "an optional row hides")
        let visible = prefs.visible { $0 != .requests }
        check(!visible.contains(.calendar) && !visible.contains(.requests),
              "hidden and unavailable rows are left out")
        check(visible.contains(.downloads), "an available conditional row shows")

        prefs.move(.podcasts, by: -1)
        check(prefs.order.firstIndex(of: .podcasts)! < prefs.order.firstIndex(of: .radio)!, "move up swaps")
        let before = prefs.order
        prefs.move(.home, by: -1)
        check(prefs.order == before, "moving past the top changes nothing")

        // List.onMove: drag Settings (last) to the top.
        prefs.move(fromOffsets: IndexSet(integer: prefs.order.count - 1), toOffset: 0)
        check(prefs.order.first == .settings && prefs.order.count == KyroSidebarDestination.allCases.count,
              "onMove reorders without losing rows")
        var downward = KyroSidebarPreferences.standard
        downward.move(fromOffsets: IndexSet(integer: 0), toOffset: 3)
        check(downward.order[2] == .home && downward.order[0] == .movies, "onMove downward lands before the offset")
        downward.move(fromOffsets: IndexSet(integer: 99), toOffset: 0)
        check(downward.order[2] == .home, "out-of-range moves are ignored")
    }

    private static func preferencesCoding() throws {
        var prefs = KyroSidebarPreferences.standard
        prefs.move(.settings, by: -1)
        prefs.setHidden(.calendar, true)
        let data = try JSONEncoder().encode(prefs)
        let decoded = try JSONDecoder().decode(KyroSidebarPreferences.self, from: data)
        check(decoded == prefs, "preferences round-trip")

        // An earlier build's partial order, a later build's unknown row, a duplicate, a hidden Home.
        let legacy = Data(#"{"order":["radio","home","hologram","radio"],"hidden":["home","favorites","x"]}"#.utf8)
        let normalized = try JSONDecoder().decode(KyroSidebarPreferences.self, from: legacy)
        check(normalized.order.count == KyroSidebarDestination.allCases.count, "missing rows are restored")
        check(Array(normalized.order.prefix(2)) == [.radio, .home], "the saved order leads")
        check(Set(normalized.order) == Set(KyroSidebarDestination.allCases), "no duplicates or unknown rows")
        check(!normalized.isHidden(.home) && normalized.isHidden(.favorites), "hidden set is normalized")
        let garbage = try JSONDecoder().decode(KyroSidebarPreferences.self, from: Data("{}".utf8))
        check(garbage == .standard, "an empty record reads as the default")
    }

    private static func targets() {
        let tabs: [KyroGlobalDestination] = [.home, .movies, .series, .podcasts, .liveTV]
        check(KyroSidebarTarget.resolve(.destination(.podcasts), tabs: tabs) == .tab(.podcasts), "pinned → tab")
        // Build 164: an unpinned primary destination opens in the tab slot, not pushed.
        check(KyroSidebarTarget.resolve(.destination(.radio), tabs: tabs) == .slot(.radio),
              "unpinned → slot")
        check(KyroSidebarTarget.resolve(.destination(.home), tabs: []) == .tab(.home), "Home is always a tab")
        check(KyroSidebarTarget.resolve(.destination(.search), tabs: tabs) == .pushed(.destination(.search)),
              "Search is pushed")
        check(KyroSidebarTarget.resolve(.extra("library(7)"), tabs: tabs) == .pushed(.extra("library(7)")),
              "a library root is pushed")
        check(KyroSidebarDestination.allCases.filter { $0.global != nil }.count == KyroGlobalDestination.allCases.count,
              "every global destination has a sidebar row")
    }

    private static func highlight() {
        check(KyroSidebarHighlight.current(selectedTab: .series, pushedRoots: []) == .destination(.series),
              "the tab when nothing is pushed")
        check(KyroSidebarHighlight.current(selectedTab: .home, pushedRoots: [.destination(.radio), nil, nil])
              == .destination(.radio), "a pushed destination with pages on top of it")
        check(KyroSidebarHighlight.current(selectedTab: .home, pushedRoots: [nil, nil]) == .destination(.home),
              "detail pages pushed from a tab keep the tab")
        check(KyroSidebarHighlight.current(selectedTab: .home,
                                           pushedRoots: [.destination(.radio), nil, .destination(.downloads)])
              == .destination(.downloads), "the newest destination root wins")
    }

    private static func stacks() {
        typealias Stack = [String]
        var stacks = KyroSidebarStacks<Stack>()
        let tabs: [KyroGlobalDestination] = [.home, .movies, .series, .sports, .liveTV]
        func go(_ item: KyroSidebarItemID, from current: KyroSidebarItemID, stack: Stack?,
                owner: String = "s|p") -> KyroSidebarSwitch<Stack>? {
            stacks.switchTo(item, resolved: KyroSidebarTarget.resolve(item, tabs: tabs), from: current,
                            currentStack: stack, owner: owner)
        }

        // Home with a person page open → Radio (unpinned): Build 164 opens it in the tab slot.
        let toRadio = go(.destination(.radio), from: .destination(.home), stack: ["person"])!
        check(toRadio.selectTab == nil && toRadio.openSlot == .radio && toRadio.stack == nil && !toRadio.pushesRoot,
              "an unpinned destination opens fresh at its root")
        // Radio with a directory page → Movies (tab): Movies' empty stack, tab selected.
        let toMovies = go(.destination(.movies), from: .destination(.radio), stack: ["radio", "directory"])!
        check(toMovies.selectTab == .movies && toMovies.stack == nil && !toMovies.pushesRoot,
              "a pinned destination selects its tab")
        // Movies → Radio: the directory page comes back.
        let backToRadio = go(.destination(.radio), from: .destination(.movies), stack: nil)!
        check(backToRadio.stack == ["radio", "directory"] && !backToRadio.pushesRoot,
              "returning restores the destination's own stack")
        // Radio → Home: the person page comes back, on the Home tab.
        let backHome = go(.destination(.home), from: .destination(.radio), stack: ["radio", "directory"])!
        check(backHome.selectTab == .home && backHome.stack == ["person"], "Home's pushed page is preserved")
        check(go(.destination(.home), from: .destination(.home), stack: ["person"]) == nil,
              "selecting the current destination changes nothing")
        // A different profile never sees another profile's pages.
        let otherProfile = go(.destination(.radio), from: .destination(.home), stack: nil, owner: "s|q")!
        check(otherProfile.stack == nil && otherProfile.openSlot == .radio, "saved stacks are per profile")
        stacks.removeAll()
        check(stacks.saved.isEmpty, "saved stacks can be forgotten")
        // Leaving with an empty stack stores nothing for that destination.
        _ = go(.destination(.series), from: .destination(.home), stack: nil)
        check(stacks.saved.isEmpty, "an empty stack is not saved")
    }

    private static func edgePolicy() {
        check(KyroSidebarEdgePolicy.allowsEdgeSwipe(stackIsEmpty: true, isPresenting: false, isSuppressed: false,
                                                     touchIsInControl: false), "a tab root accepts the swipe")
        check(!KyroSidebarEdgePolicy.allowsEdgeSwipe(stackIsEmpty: false, isPresenting: false, isSuppressed: false,
                                                      touchIsInControl: false), "a pushed page keeps system Back")
        check(!KyroSidebarEdgePolicy.allowsEdgeSwipe(stackIsEmpty: true, isPresenting: true, isSuppressed: false,
                                                      touchIsInControl: false), "never over a presented player")
        check(!KyroSidebarEdgePolicy.allowsEdgeSwipe(stackIsEmpty: true, isPresenting: false, isSuppressed: true,
                                                      touchIsInControl: false), "an inline player suppresses it")
        check(KyroSidebarEdgePolicy.settlesOpen(progress: 0.2, velocity: 900, width: 300), "a flick opens")
        check(!KyroSidebarEdgePolicy.settlesOpen(progress: 0.8, velocity: -900, width: 300), "a reverse flick closes")
        check(KyroSidebarEdgePolicy.settlesOpen(progress: 0.6, velocity: 0, width: 300), "past halfway opens")
        check(!KyroSidebarEdgePolicy.settlesOpen(progress: 0.4, velocity: 0, width: 300), "short of halfway closes")
        check(KyroSidebarEdgePolicy.width(container: 430) <= 352.6 && KyroSidebarEdgePolicy.width(container: 430) >= 300,
              "portrait leaves the page edge visible")
        check(KyroSidebarEdgePolicy.width(container: 932) == 340, "landscape is capped")
        check(KyroSidebarEdgePolicy.width(container: 280) == 260, "narrow windows keep a usable width")
    }

    private static func storePersistence() {
        let suite = "kyro.build163.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = KyroSidebarStore(defaults: defaults)
        check(store.preferences == .standard && !store.isVisible, "a fresh store is closed with the default order")
        store.preferences.setHidden(.calendar, true)
        check(KyroSidebarStore(defaults: defaults).preferences.isHidden(.calendar), "changes persist")
        store.dragProgress = 0.4
        check(store.isVisible && store.presentedProgress == 0.4, "an edge drag draws the sidebar part-way")
        store.open()
        check(store.isOpen && store.dragProgress == nil && store.presentedProgress == 1, "open settles fully")
        store.close()
        check(!store.isVisible, "close hides it")
        let token = UUID()
        store.suppressEdgeSwipe(token)
        check(store.isEdgeSwipeSuppressed, "suppression registers")
        store.releaseEdgeSwipe(token)
        check(!store.isEdgeSwipeSuppressed, "suppression releases")
    }

    // MARK: Cinematic loading

    private static func cinematicHint() {
        let movie = PlayerCinematicHint.make(contentId: "m1", isEpisode: false, title: " Dune ", seriesTitle: nil,
                                             seasonNumber: nil, episodeNumber: nil, logoURL: "https://x/logo.png",
                                             backdropURL: "https://x/back.jpg", seriesBackdropURL: nil)!
        check(movie.title == "Dune" && !movie.isEpisode && movie.logoURL != nil, "a movie keeps its own title and art")

        let episode = PlayerCinematicHint.make(contentId: "e1", isEpisode: true, title: "1:23:45",
                                               seriesTitle: "Chernobyl", seasonNumber: 1, episodeNumber: 1,
                                               logoURL: nil, backdropURL: "https://x/still.jpg",
                                               seriesBackdropURL: "https://x/series.jpg")!
        check(episode.title == "Chernobyl" && episode.episodeTitle == "1:23:45", "an episode leads with its series")
        check(episode.backdropURL == "https://x/series.jpg", "the series backdrop before a spoiling still")

        let stillOnly = PlayerCinematicHint.make(contentId: "e2", isEpisode: true, title: "Pilot", seriesTitle: nil,
                                                 seasonNumber: 1, episodeNumber: 1, logoURL: " ",
                                                 backdropURL: "https://x/still.jpg", seriesBackdropURL: "")!
        check(stillOnly.title == "Pilot" && stillOnly.episodeTitle == nil && stillOnly.logoURL == nil,
              "without a series title the episode title leads; blank logos are dropped")
        check(stillOnly.backdropURL == "https://x/still.jpg", "a blank series backdrop falls back")
        check(PlayerCinematicHint.make(contentId: "m", isEpisode: false, title: "  ", seriesTitle: nil, seasonNumber: nil,
                                       episodeNumber: nil, logoURL: nil, backdropURL: nil, seriesBackdropURL: nil) == nil,
              "no title means no hint")
        check(movie.applies(to: nil) && movie.applies(to: "m1") && !movie.applies(to: "m2"),
              "a hint describes only its own item")
    }

    private static func cinematicContent() {
        let tag: (Int, Int) -> String = { "S\($0) · E\($1)" }
        let hint = PlayerCinematicHint.make(contentId: "e1", isEpisode: true, title: "Please Remain Calm",
                                            seriesTitle: "Chernobyl", seasonNumber: 1, episodeNumber: 2,
                                            logoURL: "https://x/logo.png", backdropURL: nil,
                                            seriesBackdropURL: "https://x/series.jpg")
        let presented = PlayerCinematicContent.resolve(
            hint: hint, presentedContentId: "e1", loadingContentId: "e1", metadataTitle: "", metadataSeries: nil,
            metadataEpisodeTag: nil, fallbackTitle: "", fallbackBackdropURL: nil, episodeTag: tag)
        check(presented.title == "Chernobyl" && presented.detail == "S1 · E2 · Please Remain Calm",
              "season, episode and name under the series")
        check(presented.logoURL == "https://x/logo.png" && presented.backdropURL == "https://x/series.jpg",
              "the hint's art")

        let nextUp = PlayerCinematicContent.resolve(
            hint: hint, presentedContentId: "e1", loadingContentId: "e2", metadataTitle: "Open Wide, O Earth",
            metadataSeries: "Chernobyl", metadataEpisodeTag: "S1 · E3", fallbackTitle: "x",
            fallbackBackdropURL: "https://x/e1.jpg", episodeTag: tag)
        check(nextUp.title == "Chernobyl" && nextUp.detail == "S1 · E3 · Open Wide, O Earth",
              "a Next Up load uses the player's own metadata")
        check(nextUp.logoURL == nil && nextUp.backdropURL == nil, "never the previous item's artwork")

        let deepLink = PlayerCinematicContent.resolve(
            hint: nil, presentedContentId: "m1", loadingContentId: nil, metadataTitle: "", metadataSeries: nil,
            metadataEpisodeTag: nil, fallbackTitle: "", fallbackBackdropURL: "https://x/m1.jpg", episodeTag: tag)
        check(deepLink.title.isEmpty && deepLink.backdropURL == "https://x/m1.jpg" && deepLink.detail == nil,
              "with nothing known yet: the presenter's backdrop and no invented title")
        let movie = PlayerCinematicContent.resolve(
            hint: nil, presentedContentId: "m1", loadingContentId: "m1", metadataTitle: "Heat", metadataSeries: nil,
            metadataEpisodeTag: nil, fallbackTitle: "", fallbackBackdropURL: nil, episodeTag: tag)
        check(movie.title == "Heat" && movie.detail == nil && movie.backdropURL == nil,
              "missing artwork leaves the title on Kyro's backdrop")
    }

    private static func cinematicPhase() {
        typealias P = PlayerCinematicPhase
        check(P.make(isStartingPlayback: true, hasError: false, hasStartedPlayback: false, showsNextUp: false) == .preparing,
              "shown from presentation until the first frame")
        check(P.make(isStartingPlayback: false, hasError: false, hasStartedPlayback: true, showsNextUp: false) == .hidden,
              "gone at the first frame")
        check(P.make(isStartingPlayback: false, hasError: true, hasStartedPlayback: false, showsNextUp: false) == .failed,
              "a failed start keeps the art behind the error")
        check(P.make(isStartingPlayback: false, hasError: true, hasStartedPlayback: true, showsNextUp: false) == .hidden,
              "a mid-play error does not bring the loading art back")
        check(P.make(isStartingPlayback: true, hasError: false, hasStartedPlayback: false, showsNextUp: true) == .hidden,
              "Next Up keeps its own screen")
    }

    // MARK: Contracts

    private static func source(_ path: String) throws -> String {
        try String(contentsOfFile: "iosApp/iosApp/" + path, encoding: .utf8)
    }

    private static func contracts() throws {
        let content = try source("ContentView.swift")
        // Build 164: only the root the sidebar pushed carries the menu button (in place of Back),
        // and the swipe works on any destination root with nothing presented.
        check(content.contains("KyroSidebarNavigator.shared.isDestinationRoot(route, router: router))"),
              "pushed destination roots carry the menu button")
        check(content.contains("KyroSidebarNavigator.shared.isAtDestinationRoot(router: router)\n                    && router.presentedItemDetail == nil && router.presentedPlayer == nil"),
              "the edge swipe needs a destination root with nothing presented")
        check(content.contains("case .downloads: DownloadManager.shared.downloadsEnabled")
              && content.contains("case .requests: RequestsFeatureStore.shared.isEnabled"),
              "conditional rows follow the existing capability gates")

        let view = try source("Kyro/Shell/KyroSidebarView.swift")
        check(view.contains("window.rootViewController?.presentedViewController != nil"),
              "nothing presented (players, sheets) may be under the swipe")
        check(view.contains("if current is UISlider { return false }"), "sliders keep their drags")
        // Build 164 keeps the panel mounted, so the trait applies only while it shows.
        check(view.contains(".accessibilityAddTraits(isShown ? .isModal : [])") && view.contains(".accessibilityAction(.escape)"),
              "VoiceOver treats the sidebar as modal and can escape it")
        check(view.contains(".onTapGesture { settle(open: false) }"), "tapping outside closes")
        check(!view.contains("stop(") && !view.contains("pause("), "the sidebar never controls playback")

        let navigator = try source("Kyro/Shell/KyroSidebarNavigator.swift")
        check(navigator.contains("transaction.disablesAnimations = true"), "a switch is not animated as a push")

        let header = try source("Kyro/Shell/KyroAppHeader.swift")
        check(header.contains("KyroSidebarMenuButton()"), "every tab's header shows the menu button")
        let sports = try source("Kyro/Sports/Playback/KyroSportsInlinePlayer.swift")
        check(sports.contains(".kyroSidebarEdgeSwipeSuppressed()"), "the inline Sports player suppresses the swipe")

        let player = try source("Screens/Player/PlayerView.swift")
        check(player.contains("PlayerCinematicLoadingView(content: cinematicContent, phase: cinematicPhase,"),
              "the player mounts the cinematic screen")
        check(player.contains("viewModel.isWaitingToPlay && !viewModel.showNextUpScreen && cinematicPhase != .preparing"),
              "one loading indicator at a time")
        check(player.contains("if cinematicPhase != .preparing { loadingCloseButton }"),
              "one way out while preparing")
        let loading = try source("Screens/Player/iOS/PlayerCinematicLoadingView.swift")
        check(loading.contains("priority: .low") && !loading.contains("priority: .high"),
              "artwork never outranks the stream")
        check(player.contains("activeViewModel.applyArtworkURLHints(posterURL: posterURLHint, backdropURL: backdropURLHint)\n            activeViewModel.loadAndPlay("),
              "playback still starts on appear, with no added delay")
        check(!loading.contains("loadAndPlay") && !loading.contains("viewModel"),
              "the loading screen only reflects the player; it never drives it")
        check(loading.contains("PosterImageCache.cachedVariant(of: url, for: pixels)")
              && loading.contains("PosterImageCache.cachedVariant(\n            of: url, for: CGSize(width: box.width")
              && loading.components(separatedBy: "PosterImageCache.displayRequest(").count == 3,
              "backdrop and logo come from the shared cache first, then one low-priority request each")
        check(!loading.contains("%"), "no percentage progress")

        let router = try source("Navigation/AppRouter.swift")
        check(router.contains("var cinematic: PlayerCinematicHint? = nil"), "presentations carry the hint")
        let detail = try source("Screens/Detail/ItemDetailView.swift")
        check(detail.contains("cinematic: .forDetail(viewModel.detail, playing: contentId,"), "detail plays pass a hint")
        let modifier = try source("Screens/Player/iOS/PlayerPresentationModifier.swift")
        check(modifier.contains("cinematicHint: presentation.cinematic,"), "the cover hands it to the player")

        // Playback engines and the Live TV player are untouched by this build.
        let engineDiff = try shell("git diff --stat 4744c4e3 -- Packages/AetherEngine iosApp/iosApp/LiveTV/LiveTVPlayerView.swift iosApp/iosApp/Screens/Player/PlayerViewModel.swift iosApp/iosApp/tvOS")
        check(engineDiff.isEmpty, "no engine, Live TV player, player model or tvOS changes")
    }

    private static func shell(_ command: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", command]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
#endif
