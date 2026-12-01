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

    // MARK: Contracts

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
