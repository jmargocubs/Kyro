#if KYRO_LIVETV_HOST_TESTS
import Foundation

/// Build 162: Live TV and Sports. Runs the real paged channel model and the real SQLite catalog
/// store at the device's size (26,880 channels, one 5,000-channel category), the player-controls
/// state machine on a manual clock, the full-screen chrome policy, event-channel placeholder
/// handling, Sports stream failure classification and source contracts. No simulator.
@main @MainActor
enum KyroBuild162HostChecks {
    private static var count = 0
    private static func check(_ valid: Bool, _ message: String) {
        precondition(valid, message)
        count += 1
    }

    static func main() async throws {
        let fixture = try await CatalogFixture.make()
        try await categoryConsistency(fixture)
        try await rapidSwitching(fixture)
        try await paginationAndRestore(fixture)
        try await favoritesAndCancel(fixture)
        try await searchAndProvider(fixture)
        try await channelStepper(fixture)
        try await measurements(fixture)
        controlsVisibility()
        chromeLayout()
        eventChannels()
        sportsChecks()
        try contracts()
        print("Build 162: \(count) checks passed.")
    }

    // MARK: Category selection (device recording 3:42–4:12)

    private static func categoryConsistency(_ f: CatalogFixture) async throws {
        let source = f.source
        let model = LiveTVPagedChannelModel()
        reset(model, source, category: CatalogFixture.nfhs)
        await model.waitForCurrentQuery()
        check(model.channels.count == LiveTVPagedChannelModel.pageSize && model.totalCount == 5_000,
              "NFHS opens with one bounded page of its 5,000 channels")
        check(model.channels.allSatisfy { $0.category == CatalogFixture.nfhs }, "NFHS rows are NFHS channels")
        check(model.isShowingResults(providerID: f.providerID, catalogRevision: 1, category: CatalogFixture.nfhs,
                                     favoritesOnly: false), "rows answer the NFHS filter")
        check(!model.isShowingResults(providerID: f.providerID, catalogRevision: 1, category: CatalogFixture.movies,
                                      favoritesOnly: false),
              "NFHS rows never count as USA | Movies results (the Build 161 mismatch)")

        // The browser changes category: title and rows must agree as soon as the query lands,
        // and never show the previous category's rows in between.
        reset(model, source, category: CatalogFixture.movies)
        check(!model.isShowingResults(providerID: f.providerID, catalogRevision: 1, category: CatalogFixture.movies,
                                      favoritesOnly: false), "while Movies loads, NFHS rows are not presented as Movies")
        await model.waitForCurrentQuery()
        check(model.channels.allSatisfy { $0.category == CatalogFixture.movies } && model.totalCount == 89,
              "USA | Movies shows its 89 movie channels")
        reset(model, source, category: CatalogFixture.music)
        await model.waitForCurrentQuery()
        check(model.channels.allSatisfy { $0.category == CatalogFixture.music } && model.totalCount == 68,
              "USA | Music shows music channels, not TCM and Cinemax")
        check(model.isShowingResults(providerID: f.providerID, catalogRevision: 1, category: CatalogFixture.music,
                                     favoritesOnly: false), "Music rows answer the Music filter")
        reset(model, source, category: nil)
        await model.waitForCurrentQuery()
        check(model.totalCount == CatalogFixture.total && model.isShowingResults(
            providerID: f.providerID, catalogRevision: 1, category: nil, favoritesOnly: false),
              "All Channels counts all 26,880")
    }

    private static func rapidSwitching(_ f: CatalogFixture) async throws {
        let source = f.source
        let model = LiveTVPagedChannelModel()
        // Slow NFHS and Movies, instant Music: the last choice wins whatever finishes first.
        source.delays = [CatalogFixture.nfhs: 0.25, CatalogFixture.movies: 0.15]
        for category in [CatalogFixture.nfhs, CatalogFixture.movies, CatalogFixture.nfhs, CatalogFixture.movies,
                         CatalogFixture.music] {
            reset(model, source, category: category)
        }
        await model.waitForCurrentQuery()
        check(model.channels.allSatisfy { $0.category == CatalogFixture.music }, "rapid switching ends on Music")
        try await Task.sleep(for: .milliseconds(400))
        check(model.channels.allSatisfy { $0.category == CatalogFixture.music } && model.totalCount == 68,
              "late NFHS and Movies completions are discarded")
        check(model.loadedIdentity?.category == CatalogFixture.music, "loaded identity names the last choice")
        source.delays = [:]

        // A catalog refresh mid-query: the old revision's answer is refused.
        source.delays = [CatalogFixture.movies: 0.15]
        reset(model, source, category: CatalogFixture.movies)
        source.channelCatalogRevision = 2
        await model.waitForCurrentQuery()
        check(model.loadedIdentity?.category == CatalogFixture.music,
              "a result for a superseded catalog revision never publishes")
        reset(model, source, category: CatalogFixture.movies, revision: 2)
        await model.waitForCurrentQuery()
        check(model.loadedIdentity?.category == CatalogFixture.movies && model.loadedIdentity?.catalogRevision == 2,
              "the refreshed revision loads")
        source.delays = [:]
        source.channelCatalogRevision = 1
    }

    private static func paginationAndRestore(_ f: CatalogFixture) async throws {
        let source = f.source
        let model = LiveTVPagedChannelModel()
        reset(model, source, category: CatalogFixture.nfhs)
        await model.waitForCurrentQuery()
        for _ in 0..<7 {
            guard let last = model.channels.last else { break }
            model.loadPageIfNeeded(around: last, service: source)
            await model.waitForCurrentQuery()
        }
        check(model.channels.count == LiveTVPagedChannelModel.maximumRetainedChannels,
              "scrolling NFHS keeps at most 1,000 channels in memory")
        check(model.hasMoreBefore && model.channels.allSatisfy { $0.category == CatalogFixture.nfhs },
              "the window slid forward inside NFHS")
        reset(model, source, category: CatalogFixture.movies)
        await model.waitForCurrentQuery()
        check(!model.hasMoreBefore && model.channels.first?.name == "US: Movies 1",
              "a category switch restarts at the new category's first channel")

        let anchorID = f.channelID(category: CatalogFixture.nfhs, index: 3_210)
        reset(model, source, category: CatalogFixture.nfhs)
        await model.waitForCurrentQuery()
        let restored = await model.restoreAnchor(channelID: anchorID, service: source)
        check(restored && model.channels.contains { $0.id == anchorID } && model.hasMoreBefore,
              "returning from playback restores NFHS channel 3,211 without walking earlier pages")
    }

    private static func favoritesAndCancel(_ f: CatalogFixture) async throws {
        let source = f.source
        let model = LiveTVPagedChannelModel()
        reset(model, source, category: CatalogFixture.nfhs)
        await model.waitForCurrentQuery()
        let before = source.queries
        let firstRows = model.channels
        source.favoriteChannelIDs.insert(firstRows[5].id)
        reset(model, source, category: CatalogFixture.nfhs)
        await model.waitForCurrentQuery()
        check(source.queries == before && model.channels == firstRows,
              "starring a channel does not reload or reset a category list")

        reset(model, source, category: nil, favoritesOnly: true)
        await model.waitForCurrentQuery()
        check(model.totalCount == 1, "Favorites lists the starred channel")
        source.favoriteChannelIDs.insert(firstRows[6].id)
        reset(model, source, category: nil, favoritesOnly: true)
        await model.waitForCurrentQuery()
        check(model.totalCount == 2, "Favorites reloads when a star changes")
        source.favoriteChannelIDs = []

        // A first page cancelled before it published must load on the next identical request.
        source.delays = [CatalogFixture.music: 0.1]
        reset(model, source, category: CatalogFixture.music)
        model.cancel()
        reset(model, source, category: CatalogFixture.music)
        await model.waitForCurrentQuery()
        check(model.loadedIdentity?.category == CatalogFixture.music && model.totalCount == 68,
              "a cancelled first page is fetched again (Build 161 left the list empty)")
        let queries = source.queries
        reset(model, source, category: CatalogFixture.music)
        check(source.queries == queries && !model.isLoading, "an unchanged loaded query is a no-op")
        source.delays = [:]
    }

    private static func searchAndProvider(_ f: CatalogFixture) async throws {
        let source = f.source
        let model = LiveTVPagedChannelModel()
        reset(model, source, category: CatalogFixture.movies, query: "Cinemax")
        await model.waitForCurrentQuery()
        check(!model.channels.isEmpty && model.channels.allSatisfy {
            $0.category == CatalogFixture.movies && $0.name.contains("Cinemax") }, "search inside a category")
        check(model.isShowingResults(providerID: f.providerID, catalogRevision: 1, category: CatalogFixture.movies,
                                     favoritesOnly: false), "a search keeps the category consistent")
        model.reset(service: source, providerID: nil, catalogRevision: 1, query: "", category: nil, favoritesOnly: false)
        check(model.channels.isEmpty && model.loadedIdentity == nil && !model.isShowingResults(
            providerID: f.providerID, catalogRevision: 1, category: nil, favoritesOnly: false),
              "no provider shows nothing, not the last provider's rows")
    }

    // MARK: Channel up/down

    private static func channelStepper(_ f: CatalogFixture) async throws {
        let source = f.source
        let movies = await source.channelPage(providerID: f.providerID, query: "", category: CatalogFixture.movies,
                                              favoritesOnly: false, offset: 0, limit: 200)
        let next = await LiveTVChannelStepper.adjacent(to: movies[0], step: 1, source: source)
        check(next?.id == movies[1].id, "next channel follows provider order in the same category")
        let wrapped = await LiveTVChannelStepper.adjacent(to: movies[0], step: -1, source: source)
        check(wrapped?.id == movies.last?.id, "previous from the first channel wraps to the last")
        let single = await source.channelPage(providerID: f.providerID, query: "", category: CatalogFixture.solo,
                                              favoritesOnly: false, offset: 0, limit: 1)
        let none = await LiveTVChannelStepper.adjacent(to: single[0], step: 1, source: source)
        check(none == nil, "a one-channel category has nowhere to step")
        let foreign = LiveTVChannel(id: "\(UUID().uuidString):x", guideID: nil, name: "x",
                                    streamURL: URL(string: "http://example.invalid/x")!, logoURL: nil, category: "x")
        let rejected = await LiveTVChannelStepper.adjacent(to: foreign, step: 1, source: source)
        check(rejected == nil, "another provider's channel is never stepped")
    }

    // MARK: Measurements

    private static func measurements(_ f: CatalogFixture) async throws {
        let source = f.source
        func time(_ label: String, _ body: () async -> Void) async -> Double {
            var samples: [Double] = []
            for _ in 0..<5 {
                let start = DispatchTime.now().uptimeNanoseconds
                await body()
                samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            }
            let median = samples.sorted()[2]
            print(String(format: "  measure %@: median %.1f ms (5 runs)", label, median))
            return median
        }
        let model = LiveTVPagedChannelModel()
        let firstNFHS = await time("first page + count, 5,000-channel category") {
            model.reset(service: source, providerID: nil, catalogRevision: 1, query: "", category: nil, favoritesOnly: false)
            reset(model, source, category: CatalogFixture.nfhs)
            await model.waitForCurrentQuery()
        }
        _ = await time("first page + count, 89-channel category") {
            model.reset(service: source, providerID: nil, catalogRevision: 1, query: "", category: nil, favoritesOnly: false)
            reset(model, source, category: CatalogFixture.movies)
            await model.waitForCurrentQuery()
        }
        _ = await time("first page + count, All Channels (26,880)") {
            model.reset(service: source, providerID: nil, catalogRevision: 1, query: "", category: nil, favoritesOnly: false)
            reset(model, source, category: nil)
            await model.waitForCurrentQuery()
        }
        _ = await time("search \"cinemax\" across 26,880 (excludes 180 ms debounce)") {
            _ = await source.channelPage(providerID: f.providerID, query: "cinemax", category: nil,
                                         favoritesOnly: false, offset: 0, limit: 200)
            _ = await source.channelCount(providerID: f.providerID, query: "cinemax", category: nil, favoritesOnly: false)
        }
        _ = await time("channel up (offset + count + 1-row page) in NFHS") {
            let channel = LiveTVChannel(id: f.channelID(category: CatalogFixture.nfhs, index: 4_000), guideID: nil,
                                        name: "", streamURL: URL(string: "http://example.invalid")!, logoURL: nil,
                                        category: CatalogFixture.nfhs)
            _ = await LiveTVChannelStepper.adjacent(to: channel, step: 1, source: source)
        }
        check(firstNFHS < 250, "a 5,000-channel category opens in under 250 ms on this Mac")

        // Before/after: a star toggled 600 channels into NFHS. Build 161's model (compiled from
        // HEAD as LegacyLiveTVPagedChannelModel) reloads and jumps to the top; Build 162 does not.
        let legacy = LegacyLiveTVPagedChannelModel()
        legacy.reset(service: source, providerID: f.providerID, catalogRevision: 1, query: "",
                     category: CatalogFixture.nfhs, favoritesOnly: false)
        await legacy.waitForCurrentQuery()
        for _ in 0..<3 { legacy.loadPageIfNeeded(around: legacy.channels.last!, service: source); await legacy.waitForCurrentQuery() }
        let current = LiveTVPagedChannelModel()
        reset(current, source, category: CatalogFixture.nfhs)
        await current.waitForCurrentQuery()
        for _ in 0..<3 { current.loadPageIfNeeded(around: current.channels.last!, service: source); await current.waitForCurrentQuery() }
        let starred = current.channels[600].id
        let q0 = source.queries
        source.favoriteChannelIDs.insert(starred)
        legacy.reset(service: source, providerID: f.providerID, catalogRevision: 1, query: "",
                     category: CatalogFixture.nfhs, favoritesOnly: false)
        await legacy.waitForCurrentQuery()
        let legacyQueries = source.queries - q0
        let legacyKeepsRow = legacy.channels.contains { $0.id == starred }
        let q1 = source.queries
        reset(current, source, category: CatalogFixture.nfhs)
        await current.waitForCurrentQuery()
        let currentQueries = source.queries - q1
        print("  measure star toggle at NFHS row 601: Build 161 \(legacyQueries) queries, window kept=\(legacyKeepsRow); "
              + "Build 162 \(currentQueries) queries, window kept=\(current.channels.contains { $0.id == starred })")
        check(legacyQueries == 2 && !legacyKeepsRow, "Build 161 reloaded the category and lost the scroll window")
        check(currentQueries == 0 && current.channels.contains { $0.id == starred }, "Build 162 keeps the window")
        source.favoriteChannelIDs = []
    }

    // MARK: Player controls

    private static func controlsVisibility() {
        let clock = ManualScheduler()
        let controls = LiveTVControlsVisibility(scheduler: clock)
        // Build 161 full screen: opened over a playing stream with no update call.
        controls.toggle()
        clock.advance(5)
        check(controls.isVisible && !controls.isHideTimerArmed,
              "an unsynchronized model never hides and ignores taps (the Build 161 full-screen fault)")
        controls.update(state: .playing, isOverlayPresented: false)
        check(controls.isHideTimerArmed, "syncing on appear arms the idle timer")
        clock.advance(2.9)
        check(controls.isVisible, "visible before three seconds")
        clock.advance(0.2)
        check(!controls.isVisible, "hidden after three seconds of playback")
        controls.toggle()
        check(controls.isVisible && controls.isHideTimerArmed, "a tap shows the controls and restarts the timer")
        controls.toggle()
        check(!controls.isVisible && !controls.isHideTimerArmed, "a second tap hides them at once")
        for _ in 0..<9 { controls.toggle() }
        check(controls.isVisible, "an odd number of rapid taps ends visible")
        clock.advance(2)
        controls.interact()
        clock.advance(2)
        check(controls.isVisible, "using a control restarts the idle period")
        clock.advance(1.1)
        check(!controls.isVisible, "and it still hides after a full idle period")

        for state in [LiveTVPlaybackState.paused, .buffering, .connecting, .failed] {
            controls.update(state: state, isOverlayPresented: false)
            clock.advance(10)
            check(controls.isVisible && !controls.isHideTimerArmed, "\(state) keeps the controls visible")
            controls.toggle()
            check(controls.isVisible, "a tap cannot hide them while \(state)")
        }
        controls.update(state: .playing, isOverlayPresented: true)
        clock.advance(10)
        check(controls.isVisible, "an open sheet keeps the controls visible")
        controls.update(state: .playing, isOverlayPresented: false)
        controls.interact()
        clock.advance(3.1)
        check(!controls.isVisible, "closing the sheet restores auto-hide")
        controls.setAccessibilityPinned(true)
        check(controls.isVisible && !controls.isHideTimerArmed, "VoiceOver brings the controls back and pins them")
        controls.toggle()
        clock.advance(10)
        check(controls.isVisible, "VoiceOver taps do not hide them")
        controls.setAccessibilityPinned(false)
        clock.advance(3.1)
        check(!controls.isVisible, "auto-hide resumes when VoiceOver stops")
        controls.channelChanged()
        check(controls.isVisible, "a channel change shows the controls")
        controls.cancel()
        check(!controls.isHideTimerArmed && clock.pending == 0, "closing the player leaves no timer behind")
        clock.advance(10)
        check(controls.isVisible, "a cancelled timer never fires")
        controls.interact()
        check(!controls.isHideTimerArmed, "a late interaction after close arms nothing")
    }

    private static func chromeLayout() {
        let live = LiveTVPlayerChromeLayout(context: .liveTV, state: .playing, canStepChannels: true,
                                            supportsPictureInPicture: true, showsRotate: false)
        check(live.showsChannelStep && live.showsTransport && !live.showsSeek, "Live TV: channel step and pause, no seek")
        check(live.bottomActions == [.channels, .pictureInPicture], "Live TV bottom row")
        let sports = LiveTVPlayerChromeLayout(context: .sports(streamCount: 3), state: .playing, canStepChannels: true,
                                              supportsPictureInPicture: true, showsRotate: true)
        check(!sports.showsChannelStep && !sports.showsSeek, "Sports never steps out of the event")
        check(sports.bottomActions == [.otherStreams, .channels, .pictureInPicture, .rotate], "Sports bottom row")
        let single = LiveTVPlayerChromeLayout(context: .sports(streamCount: 1), state: .connecting,
                                              canStepChannels: true, supportsPictureInPicture: false, showsRotate: false)
        check(!single.bottomActions.contains(.otherStreams) && !single.showsTransport,
              "one stream has no Other Streams; connecting has no transport")
        let failed = LiveTVPlayerChromeLayout(context: .liveTV, state: .failed, canStepChannels: false,
                                              supportsPictureInPicture: false, showsRotate: false)
        check(!failed.showsTransport && !failed.showsChannelStep, "a failure shows Retry (status), not a fake pause")
    }

    // MARK: Event channels

    private static func eventChannels() {
        for title in ["No EVENT Today", "no event", "No Events Scheduled", "NO EVENT - CHECK BACK LATER",
                      "Event not started", "No Program Information"] {
            check(LiveTVEventChannel.isPlaceholderTitle(title), "placeholder: \(title)")
        }
        for title in ["Wildcard Kitchen", "Noeventful Day", "Events Tonight", "College Basketball: Villanova vs Temple",
                      "The Event", "No Reservations"] {
            check(!LiveTVEventChannel.isPlaceholderTitle(title), "real programme: \(title)")
        }
        let villanova = "NCAAB 07: Villanova vs. Temple @ 1 Dec 06:30 PM"
        check(LiveTVEventChannel.isEventChannel(name: villanova), "event channel name")
        check(!LiveTVEventChannel.isEventChannel(name: "US: Food Network East"), "ordinary channel name")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let dec1 = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 10))!
        let day = LiveTVEventChannel.eventDay(inName: villanova, reference: dec1, calendar: calendar)
        check(day?.day == 1 && day?.month == 12 && day?.year == 2026, "event day parsed")
        check(LiveTVEventChannel.eventDay(inName: "NFL 03: Bears @ Packers", reference: dec1, calendar: calendar) == nil,
              "a team after @ is not a date")
        let newYear = calendar.date(from: DateComponents(year: 2027, month: 1, day: 2, hour: 10))!
        check(LiveTVEventChannel.eventDay(inName: "X vs Y @ 30 Dec 1:00 PM", reference: newYear, calendar: calendar)?.year == 2026,
              "a late-December event seen in January is last year's")
        check(!LiveTVEventChannel.isPastEvent(name: villanova, now: dec1, calendar: calendar), "today's event is current")
        let dec2 = calendar.date(byAdding: .day, value: 1, to: dec1)!
        check(!LiveTVEventChannel.isPastEvent(name: villanova, now: dec2, calendar: calendar),
              "yesterday's event is kept (provider time zone unknown)")
        let dec3 = calendar.date(byAdding: .day, value: 2, to: dec1)!
        check(LiveTVEventChannel.isPastEvent(name: villanova, now: dec3, calendar: calendar), "two days later it is over")
        check(!LiveTVEventChannel.isPastEvent(name: "US: ESPN", now: dec3, calendar: calendar), "undated channels never expire")

        let provider = UUID()
        func channel(_ name: String) -> LiveTVChannel {
            LiveTVChannel(id: "\(provider.uuidString):\(name)", guideID: nil, name: name,
                          streamURL: URL(string: "http://example.invalid/\(abs(name.hashValue))")!, logoURL: nil, category: "Events")
        }
        let old = channel("NCAAB 03: Southern Indiana vs West Georgia @ 28 Nov 1:00 PM")
        let today = channel(villanova)
        let food = channel("US: Food Network East")
        let cnn = channel("US: CNN")
        let fox = channel("US: FOX")
        let sections = LiveTVHomeSections(recents: [old, today, food, cnn, fox], favorites: [], isPlayable: { _ in true },
                                          now: Date(timeIntervalSince1970: dec1.timeIntervalSince1970))
        check(sections.continueWatching.map(\.channel) == [today, food, cnn],
              "an event that is over leaves Continue Watching; today's event stays")
        check(sections.recentlyWatched.map(\.channel) == [old, fox], "it stays in Recently Watched, in history order")
        check(!sections.featured.contains { $0.channel == old }, "and out of the hero")
        let undated = LiveTVHomeSections(recents: [food, cnn], favorites: [], isPlayable: { _ in true })
        check(undated.continueWatching.count == 2 && undated.recentlyWatched.isEmpty, "ordinary recents are unchanged")
    }

    // MARK: Sports

    private static func sportsChecks() {
        check(KyroSportsSourceFailure.isUnavailableAtSource(detail: "sourceRefused 404"), "404 is not live at provider")
        check(KyroSportsSourceFailure.isUnavailableAtSource(detail: "sourceRefused 410"), "410 is not live at provider")
        check(!KyroSportsSourceFailure.isUnavailableAtSource(detail: "sourceRefused 403"), "403 is an account refusal")
        check(!KyroSportsSourceFailure.isUnavailableAtSource(detail: "sourceOpenFailed 404"), "only refusals count")
        check(!KyroSportsSourceFailure.isUnavailableAtSource(detail: nil), "no detail, no claim")
        KyroBuild162SportsChecks.run(check)
    }

    // MARK: Source contracts (SwiftUI wiring that host checks cannot render)

    private static func contracts() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("iosApp")
        func source(_ path: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        }
        let browse = try source("LiveTV/LiveTVBrowseModel.swift")
        check(browse.contains(".task(id: browse.browserQueryKey) { browse.updateSearch() }"),
              "the visible channel browser owns its reload")
        let choice = browse.range(of: "func applyBrowserCategoryChoice").map { String(browse[$0.lowerBound...].prefix(1_400)) } ?? ""
        check(choice.contains("updateSearch()"), "choosing a category reloads at once")
        check(browse.contains("guard browserShowsCurrentResults else { return result }"),
              "rows are drawn only for the selected filters")
        let player = try source("LiveTV/LiveTVPlayerView.swift")
        check(player.contains("syncControls()\n        }\n        #if os(iOS)\n        .onChange(of: isVoiceOverEnabled)"),
              "the full-screen player reads the session when it appears")
        check(player.contains("fullScreenChrome") && player.contains("LiveTVChannelStepper.adjacent"),
              "full screen uses the shared chrome and bounded channel step")
        let watch = try source("LiveTV/LiveTVWatchView.swift")
        check(watch.contains("isOverlayPresented: isShowingPlayerSettings"), "watch screen respects open settings")
        let views = try source("LiveTV/LiveTVViews.swift")
        check(views.contains("!LiveTVEventChannel.isPlaceholderTitle(current.title)"), "Home never shows placeholder titles")
    }

    private static func reset(_ model: LiveTVPagedChannelModel, _ source: StoreSource, category: String?,
                              query: String = "", favoritesOnly: Bool = false, revision: Int = 1) {
        model.reset(service: source, providerID: source.selectedProviderID, catalogRevision: revision,
                    query: query, category: category, favoritesOnly: favoritesOnly)
    }
}

// MARK: - Fixtures

/// The device's catalog shape: 26,880 channels, NFHS at 5,000, Movies 89, Music 68.
@MainActor
struct CatalogFixture {
    static let nfhs = "USA | NFHS Network"
    static let movies = "USA | Movies"
    static let music = "USA | Music"
    static let solo = "USA | Solo"
    static let total = 26_880

    let providerID: UUID
    let source: StoreSource

    func channelID(category: String, index: Int) -> String {
        "\(providerID.uuidString):\(category.filter { $0.isLetter || $0.isNumber })-\(index)"
    }

    static func make() async throws -> CatalogFixture {
        let providerID = UUID()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kyro-b162-\(UUID().uuidString)", isDirectory: true)
        let store = try LiveTVChannelCatalogStore(directory: directory)
        var layout: [(String, Int)] = [(nfhs, 5_000), (movies, 89), (music, 68), (solo, 1)]
        var remaining = total - layout.reduce(0) { $0 + $1.1 }
        var index = 0
        while remaining > 0 {
            let size = min(remaining, [30, 120, 216, 353, 695, 740][index % 6])
            layout.append(("Category \(index)", size))
            remaining -= size
            index += 1
        }
        var channels: [LiveTVChannel] = []
        channels.reserveCapacity(total)
        for (category, size) in layout {
            for i in 0..<size {
                let name: String
                switch category {
                case movies: name = i % 3 == 0 ? "US: Cinemax \(i)" : "US: Movies \(i + 1)"
                case music: name = "US: Music \(i + 1)"
                case nfhs: name = "NFHS Network \(i + 1)"
                default: name = "\(category) Channel \(i + 1)"
                }
                let id = "\(providerID.uuidString):\(category.filter { $0.isLetter || $0.isNumber })-\(i)"
                channels.append(LiveTVChannel(id: id, guideID: nil, name: name,
                                              streamURL: URL(string: "http://example.invalid/\(channels.count)")!,
                                              logoURL: nil, category: category))
            }
        }
        // Movies' first channel is "US: Movies 1": the Cinemax rows sort by provider order.
        if let first = channels.firstIndex(where: { $0.category == movies }) {
            channels[first] = LiveTVChannel(id: channels[first].id, guideID: nil, name: "US: Movies 1",
                                            streamURL: channels[first].streamURL, logoURL: nil, category: movies)
        }
        var ordinal = 0
        for start in stride(from: 0, to: channels.count, by: 1_000) {
            let batch = Array(channels[start..<min(start + 1_000, channels.count)])
            ordinal += try await store.stage(batch, providerID: providerID, generation: "g1", startingOrdinal: ordinal)
        }
        try await store.promote(providerID: providerID, generation: "g1", expectedCount: channels.count)
        return CatalogFixture(providerID: providerID, source: StoreSource(store: store, providerID: providerID))
    }
}

/// The production SQLite store behind the page-source interface, with per-category latency to
/// reproduce slow and out-of-order answers, and a query counter for the before/after numbers.
@MainActor
final class StoreSource: LiveTVChannelPageSource {
    let store: LiveTVChannelCatalogStore
    let providerID: UUID
    var selectedProviderID: UUID? { providerID }
    var channelCatalogRevision = 1
    var favoriteChannelIDs = Set<String>()
    private var storedFavorites = Set<String>()
    var delays: [String: Double] = [:]
    private(set) var queries = 0

    /// Mirrors `LiveTVService.synchronizeFavoritesIfNeeded`: the store is written only on change.
    private func syncFavorites() async {
        guard storedFavorites != favoriteChannelIDs else { return }
        storedFavorites = favoriteChannelIDs
        try? await store.replaceFavorites(favoriteChannelIDs, providerID: providerID)
    }

    init(store: LiveTVChannelCatalogStore, providerID: UUID) {
        self.store = store
        self.providerID = providerID
    }

    private func wait(_ category: String?) async {
        if let delay = category.flatMap({ delays[$0] }) { try? await Task.sleep(for: .seconds(delay)) }
    }

    func channelPage(providerID: UUID, query: String, category: String?, favoritesOnly: Bool,
                     offset: Int, limit: Int) async -> [LiveTVChannel] {
        queries += 1
        await wait(category)
        await syncFavorites()
        return await store.page(providerID: providerID, query: query, category: category,
                                favoritesOnly: favoritesOnly, offset: offset, limit: limit)
    }

    func channelCount(providerID: UUID, query: String, category: String?, favoritesOnly: Bool) async -> Int {
        queries += 1
        await wait(category)
        await syncFavorites()
        return await store.count(providerID: providerID, query: query, category: category, favoritesOnly: favoritesOnly)
    }

    func channelOffset(providerID: UUID, channelID: String, query: String, category: String?,
                       favoritesOnly: Bool) async -> Int? {
        queries += 1
        return await store.offset(providerID: providerID, channelID: channelID, query: query,
                                  category: category, favoritesOnly: favoritesOnly)
    }
}

/// A clock that only moves when told to.
@MainActor
final class ManualScheduler: LiveTVScheduling {
    private(set) var now: Double = 0
    private var timers: [(id: Int, due: Double, action: @MainActor @Sendable () -> Void)] = []
    private var nextID = 0
    var pending: Int { timers.count }

    func schedule(after seconds: Double, _ action: @escaping @MainActor @Sendable () -> Void) -> LiveTVTimerHandle {
        nextID += 1
        let id = nextID
        timers.append((id, now + seconds, action))
        return LiveTVTimerHandle { [weak self] in self?.timers.removeAll { $0.id == id } }
    }

    func advance(_ seconds: Double) {
        now += seconds
        while let index = timers.indices.filter({ timers[$0].due <= now }).min(by: { timers[$0].due < timers[$1].due }) {
            let timer = timers.remove(at: index)
            timer.action()
        }
    }
}
#endif
