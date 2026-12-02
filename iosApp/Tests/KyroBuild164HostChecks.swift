#if KYRO_BUILD164_HOST_TESTS
import Foundation

/// Build 164 (version stays 1.0.163): sidebar performance and diagnostics, title-logo lookup,
/// landscape-first playback, destination roots, and the header clean-up. Behaviour checks run the
/// platform-neutral models; source contracts pin the SwiftUI and UIKit wiring host checks cannot run.
@main @MainActor
enum KyroBuild164HostChecks {
    private static var count = 0
    private static func check(_ valid: Bool, _ message: String) {
        precondition(valid, message)
        count += 1
    }

    static func main() throws {
        gestureTrace()
        logoLookup()
        try stage1Contracts()
        startOrientation()
        try stage2Contracts()
        destinationSlot()
        rootPolicy()
        try stage3Contracts()
        try stage4Contracts()
        try diagnosticsSidebarDeadlock()
        print("Build 164 navigation, playback orientation and logos: \(count) checks passed.")
    }

    // MARK: Stage 1 — sidebar trace

    private static func gestureTrace() {
        var trace = KyroSidebarGestureTrace()
        check(!trace.isActive, "idle until an opening starts")
        check(trace.ended(at: 1, opened: true, source: "edge", isFirstOpen: true) == nil,
              "ending with nothing in progress records nothing")

        trace.began(at: 10, prepareDuration: 0.004)
        // 60 smooth frames at 120 Hz, then one 3-second stall like the Build 163 recording.
        var t = 10.0
        for _ in 0..<60 { t += 1.0 / 120; check(trace.frame(at: t) == nil, "a normal frame is not a stall") }
        t += 3.0
        let gap = trace.frame(at: t)
        check(gap != nil && abs(gap! - 3.0) < 0.001, "a 3 s main-thread gap is reported as a stall")
        t += 1.0 / 120
        trace.frame(at: t)
        let summary = trace.ended(at: t + 0.01, opened: true, source: "edge", isFirstOpen: true)!
        check(summary.stalls == 1 && summary.maxGapMilliseconds == 3000 && summary.updates == 62,
              "the summary counts frames, stalls and the longest gap")
        check(summary.prepareMilliseconds == 4 && summary.isNotable, "build time recorded; a stall is notable")
        check(summary.journalState.contains("source=edge") && summary.journalState.contains("stalls=1")
              && summary.journalState.contains("first=true"), "the journal line names what happened")
        check(!trace.isActive, "ending resets the trace")

        trace.began(at: 0, prepareDuration: 0.001)
        for i in 1...30 { trace.frame(at: Double(i) / 60) }
        let smooth = trace.ended(at: 0.51, opened: true, source: "button", isFirstOpen: false)!
        check(smooth.stalls == 0 && !smooth.isNotable, "a smooth, quick later opening is not journaled")
        trace.began(at: 0, prepareDuration: 0.08)
        let slowBuild = trace.ended(at: 0.1, opened: false, source: "edge", isFirstOpen: false)!
        check(slowBuild.isNotable && !slowBuild.opened, "a slow menu build is journaled even when cancelled")
    }

    // MARK: Stage 1 — title logos

    private static func logoLookup() {
        let movieNoLogo = PlayerCinematicHint.make(contentId: "m1", isEpisode: false, title: "Out of the Ashes",
                                                   seriesTitle: nil, seasonNumber: nil, episodeNumber: nil,
                                                   logoURL: nil, backdropURL: "https://x/b.jpg", seriesBackdropURL: nil,
                                                   logoKnownAbsent: true)!
        check(movieNoLogo.logoLookupId == nil, "a movie's own detail without a logo has none: no lookup")

        let card = PlayerCinematicHint.make(contentId: "m2", isEpisode: false, title: "Heat", seriesTitle: nil,
                                            seasonNumber: nil, episodeNumber: nil, logoURL: nil,
                                            backdropURL: nil, seriesBackdropURL: nil)!
        check(card.logoLookupId == "m2", "a card without a logo looks the movie up")

        let episode = PlayerCinematicHint.make(contentId: "e1", isEpisode: true, title: "Pilot", seriesTitle: "Lost",
                                               seasonNumber: 1, episodeNumber: 1, logoURL: nil, backdropURL: nil,
                                               seriesBackdropURL: "https://x/s.jpg", seriesId: "s1")!
        check(episode.logoLookupId == "s1", "an episode without a logo uses its series' logo")
        let orphan = PlayerCinematicHint.make(contentId: "e2", isEpisode: true, title: "Pilot", seriesTitle: "Lost",
                                              seasonNumber: 1, episodeNumber: 1, logoURL: nil, backdropURL: nil,
                                              seriesBackdropURL: nil, seriesId: " ")!
        check(orphan.logoLookupId == "e2", "without a series id the episode itself is looked up (then its series)")
        let withLogo = PlayerCinematicHint.make(contentId: "e3", isEpisode: true, title: "Pilot", seriesTitle: "Lost",
                                                seasonNumber: 1, episodeNumber: 1, logoURL: "https://x/l.png",
                                                backdropURL: nil, seriesBackdropURL: nil, seriesId: "s1")!
        check(withLogo.logoLookupId == nil, "a known logo is never looked up")

        let tag: (Int, Int) -> String = { "S\($0) · E\($1)" }
        let fromHint = PlayerCinematicContent.resolve(
            hint: episode, presentedContentId: "e1", loadingContentId: "e1", metadataTitle: "", metadataSeries: nil,
            metadataEpisodeTag: nil, fallbackTitle: "", fallbackBackdropURL: nil, episodeTag: tag)
        check(fromHint.logoURL == nil && fromHint.logoLookupId == "s1", "the screen carries the series lookup")
        let nextUp = PlayerCinematicContent.resolve(
            hint: episode, presentedContentId: "e1", loadingContentId: "e9", metadataTitle: "Tabula Rasa",
            metadataSeries: "Lost", metadataEpisodeTag: "S1 · E3", fallbackTitle: "", fallbackBackdropURL: nil,
            episodeTag: tag)
        check(nextUp.logoLookupId == "e9", "Next Up looks up the item now loading, never the previous one")
        let deepLink = PlayerCinematicContent.resolve(
            hint: nil, presentedContentId: "m5", loadingContentId: nil, metadataTitle: "", metadataSeries: nil,
            metadataEpisodeTag: nil, fallbackTitle: "", fallbackBackdropURL: nil, episodeTag: tag)
        check(deepLink.logoLookupId == "m5", "a hint-less start looks up the presented item")
        let known = PlayerCinematicContent.resolve(
            hint: withLogo, presentedContentId: "e3", loadingContentId: "e3", metadataTitle: "", metadataSeries: nil,
            metadataEpisodeTag: nil, fallbackTitle: "", fallbackBackdropURL: nil, episodeTag: tag)
        check(known.logoLookupId == nil && known.logoURL == "https://x/l.png", "a passed logo needs no lookup")
    }

    // MARK: Stage 2 — start orientation

    private static func startOrientation() {
        typealias O = KyroPlaybackStartOrientation
        typealias P = KyroPlaybackStartPlan
        check(O.standard == .landscape && O.allCases.map(\.rawValue) == ["landscape", "portrait", "followDevice"],
              "Landscape by default; three choices with stable stored values")
        let defaults = UserDefaults(suiteName: "kyro.build164.\(UUID().uuidString)")!
        check(O.load(from: defaults) == .landscape, "nothing stored reads as Landscape")
        O.portrait.save(to: defaults)
        check(O.load(from: defaults) == .portrait, "the choice persists")
        defaults.set("sideways", forKey: O.defaultsKey)
        check(O.load(from: defaults) == .landscape, "an unknown stored value falls back to Landscape")
        check(O.defaultsKey != "player.orientation_mode", "never the shared rotation-lock key")

        // The Build 163 recording: rotate-freely profile, phone upright.
        let recorded = P.make(preference: .landscape, isPhone: true, landscapeLockPersisted: false, deviceIsLandscape: false)
        check(recorded.target == .landscape && recorded.isPlayerRequested && !recorded.locksLandscape,
              "a rotate-freely profile still starts in landscape, turned by the player, without a user lock")
        let locked = P.make(preference: .landscape, isPhone: true, landscapeLockPersisted: true, deviceIsLandscape: false)
        check(locked.target == .landscape && locked.locksLandscape, "the user's landscape lock still applies")
        let portrait = P.make(preference: .portrait, isPhone: true, landscapeLockPersisted: true, deviceIsLandscape: true)
        check(portrait.target == .portrait && !portrait.locksLandscape && !portrait.isPlayerRequested,
              "Portrait starts portrait and unlocked, even with a landscape lock saved")
        let followUpright = P.make(preference: .followDevice, isPhone: true, landscapeLockPersisted: true, deviceIsLandscape: false)
        check(followUpright.target == .device && !followUpright.locksLandscape,
              "Follow Device follows an upright phone, not the saved lock")
        let followSideways = P.make(preference: .followDevice, isPhone: true, landscapeLockPersisted: true, deviceIsLandscape: true)
        check(followSideways.target == .device && followSideways.locksLandscape,
              "Follow Device sideways keeps the user's landscape lock")
        for preference in O.allCases {
            let pad = P.make(preference: preference, isPhone: false, landscapeLockPersisted: false, deviceIsLandscape: false)
            check(pad == P(target: .device, locksLandscape: false, isPlayerRequested: false), "iPad keeps its earlier rule")
            let padLocked = P.make(preference: preference, isPhone: false, landscapeLockPersisted: true, deviceIsLandscape: false)
            check(padLocked == P(target: .landscape, locksLandscape: true, isPlayerRequested: false),
                  "iPad with the lock keeps its earlier landscape start")
        }
    }

    private static func stage2Contracts() throws {
        let coordinator = try source("Screens/Player/iOS/PlayerOrientationCoordinator.swift")
        check(coordinator.contains("let preference = KyroPlaybackStartOrientation.load(from: .standard)"),
              "movies and episodes read the Kyro start preference")
        check(coordinator.contains("scene.requestGeometryUpdate(.iOS(interfaceOrientations: geometryMask))")
              && !coordinator.contains("setValue(") && !coordinator.contains("forKey: \"orientation\""),
              "only the public scene geometry API turns the screen")
        check(coordinator.contains("override func viewDidAppear(_ animated: Bool)")
              && coordinator.contains("rotationTransition.requested(.landscape, from: current)")
              && coordinator.contains("scene: scene, movieRequest: request"),
              "the movie cover requests its own scene after presentation using the existing rotation cut")
        check(coordinator.contains("if !hadStartupHold { persistRotationLock() }"),
              "the start's hold never rewrites the shared rotation lock")
        check(coordinator.contains("guard self.movieStartupRequest == movieRequest else { return }")
              && coordinator.contains("movie_geometry_rejected")
              && !coordinator.contains(".milliseconds(1200)"),
              "a refused or stale request cannot reveal portrait artwork")
        check(!coordinator.contains("releaseStartLandscapeHold")
              && coordinator.contains("rotationState.lockedOrientation ?? (isHoldingStartLandscape"),
              "physical orientation alone cannot release the startup hold")
        let liveTV = coordinator.components(separatedBy: "func activateLiveTVPlayer()")[1]
            .components(separatedBy: "func deactivatePlayer()")[0]
        check(!liveTV.contains("KyroPlaybackStartOrientation"), "Live TV and Sports keep their own orientation rules")

        let player = try source("Screens/Player/PlayerView.swift")
        check(player.contains("holdsArtwork: holdsStartupArtwork")
              && player.contains("MovieCoverAppearanceHost { scene in"),
              "the loading screen waits for landscape before showing art")
        check(player.contains("activeViewModel.applyArtworkURLHints(posterURL: posterURLHint, backdropURL: backdropURLHint)\n            activeViewModel.loadAndPlay("),
              "playback still starts at once; turning never reloads it")
        let loading = try source("Screens/Player/iOS/PlayerCinematicLoadingView.swift")
        check(loading.contains("if holdsArtwork {\n                Color.black.ignoresSafeArea()"),
              "only black shows until the turn lands")

        let registry = try source("Kyro/Settings/Backup/SettingsBackupLiveRegistry.swift")
        check(registry.contains("\"playback.startOrientation\", .general,"),
              "Settings Backup carries the preference in a portable group")
        let settings = try source("Screens/Settings/PlaybackSettingsView.swift")
        check(settings.contains("KyroPlaybackStartOrientationSection()"), "Settings › Playback offers it")
    }

    // MARK: Stage 3 — destination roots

    private static func destinationSlot() {
        let defaults = UserDefaults(suiteName: "kyro.build164.slot.\(UUID().uuidString)")!
        let store = KyroGlobalNavigationStore(defaults: defaults)
        let tabs = store.tabDestinations
        guard let unpinned = KyroGlobalDestination.allCases.first(where: { !tabs.contains($0) }),
              let pinned = tabs.first(where: { $0 != .home }) else {
            check(false, "the default bar leaves a destination unpinned")
            return
        }
        check(store.openDestination == nil && store.visibleDestination == .home, "launch shows Home")
        store.open(unpinned)
        check(store.openDestination == unpinned && store.selectedDestination == .home
              && store.visibleDestination == unpinned,
              "an unpinned destination shows in the selected tab's place; the bar keeps its tab")
        store.selectIfTab(.home)
        check(store.openDestination == nil && store.visibleDestination == .home,
              "tapping the tab under it, even already selected, shows that tab again")
        store.open(unpinned)
        store.open(pinned)
        check(store.openDestination == nil && store.selectedDestination == pinned, "a pinned destination is its tab")
        store.open(unpinned)
        store.selectedDestination = .home
        check(store.openDestination == nil, "any tab selection closes the open destination")
        store.open(.home)
        check(store.selectedDestination == .home && store.openDestination == nil, "Home is always its tab")

        let row = KyroSidebarDestination.allCases.first { $0.global == unpinned }!
        check(KyroSidebarTarget.resolve(.destination(row), tabs: tabs) == .slot(unpinned),
              "the sidebar opens unpinned destinations in the slot")
        check(KyroSidebarTarget.resolve(.destination(.forYou), tabs: [.home, .sports]) == .slot(.forYou)
              && KyroSidebarTarget.resolve(.destination(.forYou), tabs: [.home, .forYou]) == .tab(.forYou),
              "For You is a root in both tab arrangements")
        for utility in [KyroSidebarDestination.search, .downloads, .calendar, .requests, .watchParty, .settings] {
            check(KyroSidebarTarget.resolve(.destination(utility), tabs: tabs) == .utility(.destination(utility)),
                  "\(utility) is a tab-hosted utility root")
        }
        check(KyroSidebarHighlight.current(selectedTab: .home, openDestination: unpinned, pushedRoots: [nil])
              == .destination(row), "the open destination is highlighted, with its pages on top")
        check(KyroSidebarHighlight.current(selectedTab: .home, openDestination: unpinned,
                                           pushedRoots: [.destination(.settings)]) == .destination(.settings),
              "a pushed root over it is highlighted")

        var stacks = KyroSidebarStacks<[String]>()
        let toSlot = stacks.switchTo(.destination(row), resolved: .slot(unpinned), from: .destination(.home),
                                     currentStack: ["person"], owner: "s|p")!
        check(toSlot.openSlot == unpinned && toSlot.selectTab == nil && toSlot.utility == nil && toSlot.stack == nil,
              "switching to the slot installs its own (empty) stack")
        let back = stacks.switchTo(.destination(.home), resolved: .tab(.home), from: .destination(row),
                                   currentStack: ["station"], owner: "s|p")!
        check(back.selectTab == .home && back.stack == ["person"], "Home's pages come back")
        let again = stacks.switchTo(.destination(row), resolved: .slot(unpinned), from: .destination(.home),
                                    currentStack: nil, owner: "s|p")!
        check(again.stack == ["station"], "and the open destination's pages come back too")
        for utility in [KyroSidebarDestination.requests, .calendar, .search] {
            let item = KyroSidebarItemID.destination(utility)
            let opened = stacks.switchTo(item, resolved: .utility(item), from: .destination(row),
                                         currentStack: nil, owner: "s|p")!
            check(opened.utility == item && opened.stack == nil && opened.selectTab == nil,
                  "\(utility) first opens as a root without pushing a page")
            _ = stacks.switchTo(.destination(row), resolved: .slot(unpinned), from: item,
                                currentStack: ["deeper-page"], owner: "s|p")
            let resumed = stacks.switchTo(item, resolved: .utility(item), from: .destination(row),
                                          currentStack: nil, owner: "s|p")!
            check(resumed.stack == ["deeper-page"], "\(utility) restores its own deeper pages")
        }

        check(KyroSidebarDestination.watchParty.isConditional && !KyroSidebarDestination.watchParty.isRequired
              && KyroSidebarDestination.watchParty.title == "Watch Party",
              "Watch Party moved from the avatar menu to a conditional sidebar row")
        check(KyroSidebarPreferences.standard.order.last == .settings, "Settings stays last")
        let legacy = try! JSONDecoder().decode(KyroSidebarPreferences.self,
                                               from: Data(#"{"order":["settings","home"],"hidden":[]}"#.utf8))
        check(legacy.order.contains(.watchParty), "a Build 163 order gains the new row")
        check(KyroGlobalDestination.sports.presentation.title == "Sports Hub"
              && KyroSidebarDestination.sports.title == "Sports Hub", "Sports Hub everywhere")
    }

    private static func rootPolicy() {
        typealias R = KyroSidebarRootPolicy
        check(R.isAtDestinationRoot(stackRoutes: 0, bottomIsSidebarRoot: false), "a tab or open destination is a root")
        check(R.isAtDestinationRoot(stackRoutes: 1, bottomIsSidebarRoot: true), "a pushed sidebar root alone is a root")
        check(!R.isAtDestinationRoot(stackRoutes: 1, bottomIsSidebarRoot: false), "a page pushed from a tab is deeper")
        check(!R.isAtDestinationRoot(stackRoutes: 2, bottomIsSidebarRoot: true), "a page above the root is deeper")
        check(R.replacesBack(isSidebarRoot: true, positionInStack: 0), "the root shows the sidebar button")
        check(!R.replacesBack(isSidebarRoot: true, positionInStack: 1), "the same screen deeper keeps Back")
        check(!R.replacesBack(isSidebarRoot: false, positionInStack: 0), "header Search keeps Back")
    }

    private static func stage3Contracts() throws {
        let content = try source("ContentView.swift")
        check(content.contains("tabContent(forTab: destination)") && content.contains("destinationContent(for: .global(open))"),
              "the open destination is drawn in the selected tab's place, as when pinned")
        check(content.contains(".opacity(showsPinnedRoot ? 1 : 0)") && content.contains(".allowsHitTesting(showsPinnedRoot)"),
              "the tab underneath stays mounted, keeping its scroll position")
        check(content.contains("utilityRootContent(utility)") && content.contains("temporaryTabLabel(for: $0)"),
              "unpinning a root does not remove the native bar or mislabel its active slot")
        check(content.contains("!isSettingsUtilityOpen ? .automatic : .hidden")
              && content.contains("isSuppressed: isSettingsUtilityOpen"),
              "Settings alone suppresses the shell tab bar and its accessory")
        check(content.contains("case .watchParty: WatchPartyEntry.isAvailable"), "Watch Party follows its feature switch")
        let navigator = try source("Kyro/Shell/KyroSidebarNavigator.swift")
        check(navigator.contains("router.restoreStack(change.stack)") && !navigator.contains("router.navigate(to: rootRoute)"),
              "utility roots never use a synthetic Back and deeper pages restore on the normal stack")
        check(navigator.contains("if let slot = change.openSlot { navigation.open(slot) }"),
              "the sidebar opens the slot without touching playback")
        check(!navigator.contains("stop(") && !navigator.contains("pause("), "switching never controls playback")
        check(try source("Kyro/Radio/KyroRadioViews.swift")
            .contains("KyroSidebarNavigator.shared.open(choice.destination, router: router, navigation: navigation)"),
              "Radio and Podcast shortcuts switch away from a utility root without touching audio")
        let search = try source("Screens/Search/SearchView.swift")
        check(search.contains(".scrollDismissesKeyboard(.interactively)") && search.contains(".scrollBounceBehavior(.always)")
              && search.contains("TapGesture().onEnded { isSearchFieldFocused = false }"),
              "search can dismiss by a drag or tap even without results")
        check(search.contains(".onSubmit(of: .search)") && search.contains("Dismiss search keyboard")
              && search.contains(".onChange(of: sidebar.isOpen)")
              && !search.contains("isSearchFieldFocused = true"),
              "submit, Done and opening the sidebar dismiss without refocusing on return")
        check(content.contains("retainedCoordinator: searchCoordinator"), "switching roots retains the search model")
        check(content.contains("usesInlineSearchField: true") && search.contains(".safeAreaInset(edge: .top")
              && search.contains("text: query") && search.contains(".focused(focus)"),
              "the tab-hosted Search root lays out the shared query field without relying on the navigation drawer")
        for page in ["Screens/Search/SearchView.swift", "Screens/Requests/Hub/RequestsHubView.swift",
                     "Screens/Calendar/CalendarView.swift", "Screens/Recommendations/RecommendationsView.swift"] {
            check(try source(page).contains(".kyroRememberRootScroll()"), "\(page) participates in root scroll restoration")
        }

        let header = try source("Kyro/Shell/KyroAppHeader.swift")
        check(header.contains("let destination = store.visibleDestination") && header.contains("kyroPageMenuDestination: destination"),
              "the header follows the page on screen and ends with its page menu")
        let actions = try source("Components/TabTopBarActions.swift")
        check(actions.contains("if !isKyroUnifiedHeader { KyroMoreMenuButton() }"), "no More menu in Kyro's header")
        check(actions.contains("KyroPageMenuButton(destination: kyroPageMenuDestination)\n            } else {\n                profileMenu"),
              "no avatar menu in Kyro's header")
        check(actions.contains("SiloControlModeButton(controller: siloControl)") && actions.contains("systemImage: \"magnifyingglass\""),
              "Search and the TV remote stay")

        let pages: [(String, String, String)] = [
            ("Screens/Home/HomeView.swift", ".kyroPageMenu(.home, isActive: shellHeader != nil)", "Customize Home"),
            ("Kyro/Radio/KyroRadioViews.swift", ".kyroPageMenu(.radio, isActive: isHostedTab)", "Radio Settings"),
            ("Kyro/Podcasts/KyroPodcastBrowser.swift", ".kyroPageMenu(.podcasts, isActive: hosted)", "Podcast Settings"),
            ("Kyro/Sports/KyroSportsHubView.swift", ".kyroPageMenu(.sports, isActive: isShellHosted)", "Sports Settings"),
            ("LiveTV/LiveTVViews.swift", ".kyroPageMenu(.liveTV, isActive: hostedHeader != nil)", "Live TV Settings"),
        ]
        for (path, registration, title) in pages {
            let page = try source(path)
            check(page.contains(registration) && page.contains("title: \"\(title)\""), "\(title) is in the page menu")
        }
        check(try source("Kyro/Home/KyroHomeShelves.swift").contains("if let host, shellHeader == nil {"),
              "the Customize Home pill is gone under the shell")
        check(try source("Kyro/Radio/KyroRadioViews.swift").contains("KyroAudioHeader(title: \"Radio\") { EmptyView() }")
              && (try source("Kyro/Podcasts/KyroPodcastBrowser.swift")).contains("KyroAudioHeader(title: \"Podcasts\") { EmptyView() }"),
              "Radio and Podcasts keep their titles without a second settings button")
        for path in ["Kyro/Podcasts/KyroPodcastEpisodeDetail.swift", "Kyro/Radio/KyroRadioCollectionsViews.swift",
                     "Kyro/Radio/KyroRadioLibraryHome.swift", "Kyro/Podcasts/KyroPodcastListening.swift"] {
            check(try source(path).contains("KyroOpenSidebarMenuItem()"), "\(path): Open Sidebar in its overflow menu")
        }
    }

    // MARK: Stage 4 — visual consistency

    private static func stage4Contracts() throws {
        let sports = try source("Kyro/Sports/KyroSportsHubView.swift")
        check(!sports.contains("KyroSportsHubHeading") && sports.contains("accessibilityIdentifier(\"kyroSportsHub\")")
              && sports.contains("accessibilityLabel(\"Sports Hub\")")
              && sports.contains("KyroSportsLiveNowSection(model:"),
              "Sports retains its accessible root and Live Now without the duplicate heading")
        let loading = try source("Screens/Player/iOS/PlayerCinematicLoadingView.swift")
        check(loading.contains("PhoneDetailHeroLayout.compactTitleInset") && loading.contains("static let portraitLogoHeight: CGFloat = 138")
              && loading.contains("static let landscapeLogoHeight: CGFloat = 122"),
              "the loading logo uses the detail page's logo sizes")
        let hero = try source("Screens/Detail/Phone/PhoneDetailHero.swift")
        check(hero.contains("min(max(artworkHeight * 0.24, 104), 138)") && hero.contains("logoHeight: 122)"),
              "those sizes are still the detail page's")
        check(loading.contains("PhoneHeroMetadata.splitTitle(content.title)") && loading.contains(".frame(width: 44, height: 3)"),
              "a title without a logo uses the detail page's title type and a crimson rule")
        check(loading.contains("PosterImageCache.cachedVariant(\n            of: url, for: CGSize(width: box.width"),
              "logo decodes still come from the shared cache first")
        let pageMenu = try source("Kyro/Shell/KyroPageMenu.swift")
        let sidebarButton = try source("Kyro/Shell/KyroSidebarNavigator.swift")
        let actions = try source("Components/TabTopBarActions.swift")
        check(pageMenu.contains(".font(.system(size: 18, weight: .semibold))")
              && sidebarButton.contains(".font(.system(size: 18, weight: .semibold))")
              && actions.contains(".font(.system(size: 18, weight: .semibold))"),
              "every header glyph is 18 pt")
        check(pageMenu.contains("frame(width: SiloTheme.topBarIconHitSize, height: SiloTheme.topBarIconHitSize)"),
              "and every header control has the same 44 pt target")
    }

    // MARK: Contracts

    /// The physical Build 164 watchdog found the main thread recording a
    /// breadcrumb while the eligibility task held the context lock inside
    /// UserDefaults, synchronously notifying SwiftUI. Keep storage out of
    /// this publication and preserve the identity and generation guards.
    private static func diagnosticsSidebarDeadlock() throws {
        let diagnostics = try source("Shared/Diagnostics/DiagnosticsCoordinator.swift")
        let publish = diagnostics.components(separatedBy: "private static func publishActiveProfileBreadcrumbEligibility(")[1]
            .components(separatedBy: "/// The live capture gate")[0]
        check(publish.contains("generation == activeProfileEligibilityGeneration")
              && publish.contains("activeProfileBreadcrumbEligible = eligible\n        breadcrumbContextLock.unlock()"),
              "eligibility publication updates the generation-checked in-memory gate under its lock")
        check(!publish.contains("profileEligibilityStore") && !publish.contains(".store.record(")
              && !publish.contains("defaults."),
              "the breadcrumb lock never encloses profile-eligibility persistence")
        let refresh = diagnostics.components(separatedBy: "func reevaluateActiveProfileBreadcrumbEligibility(")[1]
            .components(separatedBy: "/// Start an async resolution")[0]
        check(refresh.contains("let profileID = AuthService.shared.profileId\n        let isChild = await")
              && refresh.contains("guard profileID == AuthService.shared.profileId,")
              && refresh.contains("binding == Self.currentDiagnosticsBinding"),
              "a delayed lookup cannot persist into a different profile or account")
        let afterPublish = refresh.components(separatedBy: "guard Self.publishActiveProfileBreadcrumbEligibility(")
        check(afterPublish.count == 2 && afterPublish[1].contains("profileEligibilityStore.record(")
              && !afterPublish[0].contains("profileEligibilityStore.record("),
              "the actor persists only after the generation-checked publication released its lock")
    }

    private static func source(_ path: String) throws -> String {
        try String(contentsOfFile: "iosApp/iosApp/" + path, encoding: .utf8)
    }

    private static func stage1Contracts() throws {
        let view = try source("Kyro/Shell/KyroSidebarView.swift")
        check(view.contains("KyroSidebarPanel(snapshot: content.snapshot, actions: content.actions, store: store,")
              && view.contains(".equatable()"), "the panel compares equal while it only moves")
        check(!view.contains("content()") , "the overlay never builds the menu while drawing")
        check(view.contains("case .began:\n                // The menu is built here, once, not on every update that follows.\n                let duration = host.prepareForOpening()"),
              "the edge swipe builds the menu once, when it begins")
        check(view.contains("let duration = host.prepareForOpening()\n                    host.beginTrace(source: \"button\""),
              "the menu button builds it once too")
        check(view.contains("host.prewarm()") && view.contains("try? await Task.sleep(for: .seconds(1.5))"),
              "the panel and accounts are prepared while idle after launch")
        check(!view.contains(".shadow("), "no live shadow redrawn during the swipe")
        check(view.contains("let scrollsHorizontally = scroll.contentSize.width > scroll.bounds.width + 1")
              && view.contains("frame.minX <= Self.edgeScrollerZone"),
              "only horizontal scrollers at the screen edge wait for the edge pan")
        check(view.contains("CADisplayLink(target: self, selector: #selector(tick(_:)))")
              && view.contains("KyroLifecycleJournal.record(\"sidebar\", \"open\", summary.journalState)"),
              "openings are timed by display-link frames and slow ones journaled")

        let content = try source("ContentView.swift")
        check(content.contains("let profileRow: ProfileMenuRow? = AccountDirectory.isLoaded"),
              "a swipe never creates the account directory (a keychain read)")
        check(content.contains("cinematic: .forDetail(resolvedDetail, playing: contentId, episodes: [])"),
              "the play deep link passes the title and logo it already read")
        let directory = try source("Screens/Accounts/AccountDirectory.swift")
        check(directory.contains("private(set) static var isLoaded = false"), "account loading is observable")

        let boxSet = try source("Screens/BoxSets/BoxSetDetailView.swift")
        check(boxSet.contains("cinematic: .forBrowseItem(movie)"), "collections pass a hint")
        let loading = try source("Screens/Player/iOS/PlayerCinematicLoadingView.swift")
        check(loading.contains("MetadataRequestPool.shared.itemDetail(contentId: contentId)")
              && loading.contains("MetadataRequestPool.shared.itemDetail(contentId: seriesId)"),
              "a missing logo is looked up through the shared metadata pool, then the series'")
        check(loading.contains("if content.logoURL == nil, let lookupId = content.logoLookupId"),
              "only when no logo was passed")
        check(!loading.contains("loadAndPlay") && !loading.contains("viewModel"), "the screen never drives playback")
    }
}
#endif
