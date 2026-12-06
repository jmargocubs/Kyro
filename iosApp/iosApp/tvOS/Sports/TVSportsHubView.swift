#if os(tvOS)
import SwiftUI
import NukeUI

/// One store pair per process, so leaving and re-entering Sports reuses the warm cache instead
/// of requesting the same days again.
@MainActor
enum TVSportsStores {
    static let hub = KyroSportsHubStore(calendar: .autoupdatingCurrent, preferences: .standard)
    static let details = KyroSportsEventDetailStore()
}

/// Kyro's native Apple TV Sports Hub. Schedules, scores, provider fallback and caching come from
/// the shared `KyroSportsHubStore`; stream matching and the one playback session come from
/// `LiveTVService`. This view only supplies a TV focus graph.
struct TVSportsHubView: View {
    @Bindable var service: LiveTVService
    let focusRequest: Int
    let isTopMenuFocused: Bool

    @State private var store = TVSportsStores.hub
    /// Entry skips days without events, until the viewer picks a day.
    @State private var choseDay = false
    @State private var detailGame: KyroSportsGame?
    @State private var shelfBeforeDetails: Focus?
    @State private var lastPlayedGame: KyroSportsGame?
    @State private var carousel = TVSportsCarousel()
    @State private var memo = TVSportsPageMemo()
    /// Live hero events with a channel in the viewer's provider.
    @State private var watchable = Set<KyroGameID>()
    @State private var news = TVSportsNewsStore.shared
    @State private var favorites = Set(UserDefaults.standard.stringArray(forKey: TVSportsFavorites.storageKey) ?? [])
    @FocusState private var focus: Focus?

    /// An event can be on more than one shelf, so focus names both.
    fileprivate enum Shelf: Hashable { case live, favorites, day, results }

    fileprivate enum Focus: Hashable {
        case category(KyroSportsCategory)
        case watch
        case details
        case previous
        case next
        case day(Date)
        case game(Shelf, KyroGameID)
        case bannerAction
        case retry
    }

    private let columns = [GridItem(.adaptive(minimum: TVSportsLayout.minimumCardWidth),
                                    spacing: TVSportsLayout.columnSpacing, alignment: .top)]

    private var page: TVSportsPage {
        memo.page(live: store.liveGames, schedule: store.scheduleGames, day: store.selectedDay, favorites: favorites,
                  isBrowsingToday: isBrowsingToday, now: store.clockNow) {
            KyroSportsDaySchedule.deduplicatedByLeagueAndProviderID(
                store.selectedCategory.leagues.flatMap { store.loadedGames(for: $0) })
        }
    }

    private var isBrowsingToday: Bool { store.browseCalendar.isDate(store.selectedDay, inSameDayAs: store.clockNow) }

    private var heroHasFocus: Bool {
        switch focus {
        case .watch, .details, .previous, .next: true
        default: false
        }
    }

    private var banner: TVSportsPlaybackBanner? {
        TVSportsPlaybackBanner.make(for: service.sportsPlayback.phase)
    }

    private var playerIsPresented: Bool { service.presentation.phase != .idle }

    var body: some View {
        ZStack {
            TVKyroAmbientBackdrop()
            if let game = detailGame {
                // The refreshed event, so the scoreboard keeps up while it is open.
                TVSportsEventDetailView(game: page.games.first { $0.id == game.id } ?? game, service: service, close: closeDetails,
                                        favorites: favorites, toggleFavorite: toggleFavorite)
            } else {
                feed
            }
        }
        // The one shared player cover. A verified Sports stream opens here, over the feed, and
        // Back returns to the same card.
        .modifier(LiveTVChannelCover(service: service, presenter: .shell, isEnabled: true))
        .task(id: LoadKey(category: store.selectedCategory, day: store.selectedDay)) {
            await store.loadIfNeeded()
            skipEmptyDay()
        }
        .task(id: store.selectedCategory) { await pollScores() }
        .task(id: NewsKey(category: store.selectedCategory, isPlaying: playerIsPresented)) {
            if !playerIsPresented { await news.load(newsLeagues) }
        }
        .task(id: focusRequest) { claimEntryFocus() }
        .onAppear { service.prewarmSportsMatching() }
        .onDisappear {
            if service.sportsPlayback.isBusy { service.cancelSportsPlayback() }
        }
        .tvObserveFocus("Sports", value: focus)
        .onChange(of: detailGame == nil) { _, value in TVFocusDiagnostics.value("state", "Sports", "detailClosed", value) }
    }

    private struct LoadKey: Hashable {
        let category: KyroSportsCategory
        let day: Date
    }

    private struct NewsKey: Hashable {
        let category: KyroSportsCategory
        let isPlaying: Bool
    }

    /// All Sports leads with the leagues of the teams the viewer follows.
    private var newsLeagues: [KyroSportLeague] {
        let leagues = store.selectedCategory.leagues
        let followed = leagues.filter { league in favorites.contains { $0.hasPrefix("\(league.rawValue)|") } }
        return followed + leagues.filter { !followed.contains($0) }
    }

    private struct RotationKey: Hashable {
        let current: KyroGameID?
        let rotates: Bool
    }

    /// Local channel matching for the hero's events, one at a time. No network and no playback.
    private func findWatchable(_ games: [KyroSportsGame]) async {
        var found = Set<KyroGameID>()
        for game in games where KyroSportsPlaybackEligibility.isInProgress(game) {
            let now = Date.now
            guard let result = await service.liveNowMatches(for: game, now: now) else { continue }
            if (result.matches + result.overflowMatches).contains(where: {
                KyroSportsStreamMatcher.hasStrictTVEventIdentity($0, game: game, now: now)
            }) { found.insert(game.id) }
        }
        if !Task.isCancelled { watchable = found }
    }

    // MARK: Feed

    private var feed: some View {
        let page = page
        return VStack(alignment: .leading, spacing: TVScreenLayout.sectionSpacing) {
            categoryRow
            if let banner { bannerView(banner) }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 48) {
                    hero(page)
                    if !page.live.isEmpty { section("Live Now", shelf: .live, games: page.live) }
                    if !page.favorites.isEmpty { section("Favorite Teams", shelf: .favorites, games: page.favorites) }
                    VStack(alignment: .leading, spacing: 22) {
                        heading(store.selectedDay < store.browseCalendar.startOfDay(for: store.clockNow)
                                ? "Results" : "Upcoming Games")
                        dayRow
                        if page.day.isEmpty {
                            dayNotice(hasOtherEvents: !page.games.isEmpty)
                        } else {
                            grid(page.day, shelf: .day)
                        }
                    }
                    if !page.results.isEmpty { section("Recent Results", shelf: .results, games: page.results) }
                    if !news.headlines.isEmpty {
                        VStack(alignment: .leading, spacing: 18) {
                            heading("Sports News")
                            LazyVGrid(columns: columns, alignment: .leading, spacing: TVSportsLayout.columnSpacing) {
                                ForEach(news.headlines) { TVSportsNewsCard(item: $0) }
                            }
                            .focusSection()
                        }
                    }
                }
            }
            .tvEdgeToEdgeScroll(horizontalBleed: TVScreenLayout.pageHorizontalInset, topRoom: 8)
        }
        .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
        .padding(.top, TVTopMenuLayout.contentTopInset)
        // Native entry: Down from the top menu lands on the featured event's main action, the same
        // target the shell's selection hand-off claims, instead of whatever sits under the tab.
        .defaultFocus($focus, entryFocus, priority: .userInitiated)
        .focusSection()
        .onChange(of: page.hero.map(\.id), initial: true) { _, ids in carousel.reconcile(with: ids) }
        .task(id: RotationKey(current: carousel.current,
                              rotates: TVSportsCarousel.rotates(count: page.hero.count, isFocused: heroHasFocus,
                                                                isCovered: playerIsPresented))) {
            guard TVSportsCarousel.rotates(count: page.hero.count, isFocused: heroHasFocus, isCovered: playerIsPresented)
            else { return }
            try? await Task.sleep(for: .seconds(TVSportsCarousel.seconds))
            guard !Task.isCancelled else { return }
            carousel.step(1, in: self.page.hero.map(\.id))
        }
        .task(id: MatchTaskKey(games: page.hero.filter(KyroSportsPlaybackEligibility.isInProgress).map(\.id),
                               isReady: isMatchingReady)) { await findWatchable(page.hero) }
        // Watch leaves when the event on show ends or has no channel. Focus moves to the control
        // beside it, which is always there.
        .onChange(of: heroGame.map(canWatch) ?? false) { _, canWatch in
            guard focus == .watch, !canWatch else { return }
            DispatchQueue.main.async { focus = entryFocus }
        }
    }

    /// Events in progress, so one that has just started is matched too.
    private struct MatchTaskKey: Hashable {
        let games: [KyroGameID]
        let isReady: Bool
    }

    private var isMatchingReady: Bool {
        if case .ready = service.liveNowAvailability { return true }
        return false
    }

    private var heroGame: KyroSportsGame? {
        let hero = page.hero
        return carousel.position(in: hero.map(\.id)).map { hero[$0] }
    }

    private func canWatch(_ game: KyroSportsGame) -> Bool {
        TVSportsFeed.selectionAction(for: game) == .play && watchable.contains(game.id)
    }

    @ViewBuilder
    private func hero(_ page: TVSportsPage) -> some View {
        if let game = heroGame, let position = carousel.position(in: page.hero.map(\.id)) {
            TVSportsHero(game: game, isPlaying: service.sportsPlayback.isPlaying(game.id),
                         position: position, count: page.hero.count) {
                heroActions(game, count: page.hero.count)
            }
        }
    }

    private var entryFocus: Focus {
        guard let heroGame else { return .category(store.selectedCategory) }
        return TVSportsFeed.selectionAction(for: heroGame) == .play ? .watch : .details
    }

    @ViewBuilder
    private func heroActions(_ game: KyroSportsGame, count: Int) -> some View {
        if count > 1 {
            Button { carousel.step(-1, in: page.hero.map(\.id)) } label: { Image(systemName: "chevron.left") }
                .buttonStyle(TVKyroActionStyle())
                .focused($focus, equals: .previous)
                .accessibilityLabel("Previous game")
        }
        if TVSportsFeed.selectionAction(for: game) == .play {
            Button { activate(game) } label: {
                Label(canWatch(game) ? "Watch Live" : "Find a Feed",
                      systemImage: canWatch(game) ? "play.fill" : "magnifyingglass")
            }
                .buttonStyle(TVKyroActionStyle(isPrimary: true))
                .focused($focus, equals: .watch)
        }
        Button("Game Details") { openDetails(game) }
            .buttonStyle(TVKyroActionStyle())
            .focused($focus, equals: .details)
        if count > 1 {
            Button { carousel.step(1, in: page.hero.map(\.id)) } label: { Image(systemName: "chevron.right") }
                .buttonStyle(TVKyroActionStyle())
                .focused($focus, equals: .next)
                .accessibilityLabel("Next game")
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.siloHeadline).foregroundStyle(Color.siloOnSurface)
    }

    private func section(_ title: String, shelf: Shelf, games: [KyroSportsGame]) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            heading(title)
            grid(games, shelf: shelf)
        }
    }

    private func grid(_ games: [KyroSportsGame], shelf: Shelf) -> some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: TVSportsLayout.columnSpacing) {
            ForEach(games) { game in
                TVSportsEventCard(game: game, isPlaying: service.sportsPlayback.isPlaying(game.id), favorites: favorites,
                                  select: { activate(game) }, openDetails: { openDetails(game) },
                                  toggleFavorite: toggleFavorite)
                    .focused($focus, equals: .game(shelf, game.id))
            }
        }
        .focusSection()
    }

    private func toggleFavorite(_ team: KyroSportsTeam) {
        let key = TVSportsFavorites.key(team)
        if favorites.remove(key) == nil { favorites.insert(key) }
        UserDefaults.standard.set(favorites.sorted(), forKey: TVSportsFavorites.storageKey)
    }

    private var categoryRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 18) {
                ForEach(KyroSportsCategory.filterOrder) { category in
                    chip(category.shortName, systemImage: category.symbolName,
                         selected: store.selectedCategory == category) {
                        store.selectCategory(category)
                        if !choseDay {
                            store.selectDay(TVSportsFeed.defaultDay(now: store.clockNow, calendar: store.browseCalendar))
                        }
                    }
                    .focused($focus, equals: .category(category))
                }
                // Never disabled: a disabled button loses focus, and polling runs a refresh every
                // 10-60 s. `refresh()` ignores repeat presses.
                Button { Task { await store.refresh() } } label: {
                    Image(systemName: "arrow.clockwise").opacity(store.isRefreshing ? 0.5 : 1)
                }
                .buttonStyle(TVKyroChipStyle())
                .accessibilityLabel("Refresh")
                .accessibilityValue(store.isRefreshing ? "Refreshing" : "")
            }
            .padding(.vertical, 8)
        }
        .scrollClipDisabled()
        .focusSection()
    }

    private var dayRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(store.browseDays, id: \.self) { day in
                    chip(Self.dayLabel(day, calendar: store.browseCalendar, now: store.clockNow), systemImage: nil,
                         selected: store.browseCalendar.isDate(day, inSameDayAs: store.selectedDay)) {
                        choseDay = true
                        store.selectDay(day)
                    }
                    .focused($focus, equals: .day(day))
                }
            }
            .padding(.vertical, 6)
        }
        .scrollClipDisabled()
        .focusSection()
    }

    private func chip(_ title: String, systemImage: String?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let systemImage { Image(systemName: systemImage) }
                Text(title)
            }
        }
        .buttonStyle(TVKyroChipStyle(isSelected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func bannerView(_ banner: TVSportsPlaybackBanner) -> some View {
        HStack(spacing: 20) {
            Image(systemName: banner.isError ? "exclamationmark.triangle.fill" : "antenna.radiowaves.left.and.right")
                .foregroundStyle(banner.isError ? KyroTheme.highlight : KyroTheme.accentInk)
            Text(banner.message)
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(Color.siloOnSurface)
            Spacer()
            if banner.showsCancel {
                Button("Cancel") { service.cancelSportsPlayback() }
                    .buttonStyle(TVKyroChipStyle())
                    .focused($focus, equals: .bannerAction)
            }
            if banner.showsRetry, let lastPlayedGame {
                Button("Retry") { service.playSportsEvent(lastPlayedGame) }
                    .buttonStyle(TVKyroChipStyle(isSelected: true))
                    .focused($focus, equals: .bannerAction)
            }
        }
        .padding(18)
        .background(Color.siloSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .focusSection()
    }

    /// What stands in for the day's games. "No games" appears only when every selected league
    /// answered for that day; a failed or unfinished load names its reason and can be retried.
    @ViewBuilder
    private func dayNotice(hasOtherEvents: Bool) -> some View {
        let notice = TVSportsDayNotice.make(coverage: store.scheduleCoverage, empty: store.noGamesState,
                                            isLoading: store.isLoadingSelectedDay || store.phase == .loading,
                                            hasOtherEvents: hasOtherEvents)
        HStack(spacing: 26) {
            if notice.isLoading {
                ProgressView()
            } else {
                Image(systemName: notice.symbol).font(.system(size: 44)).foregroundStyle(KyroTheme.textSecondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(notice.title).font(.system(size: 31, weight: .semibold)).foregroundStyle(.white)
                if let message = notice.message {
                    Text(message).font(.system(size: 26)).foregroundStyle(KyroTheme.textSecondary)
                }
            }
            Spacer(minLength: 20)
            if notice.canRetry {
                Button("Try Again") {
                    Task {
                        await store.refresh()
                        // The button leaves with the notice, so focus goes to the chosen day.
                        if focus == .retry || focus == nil, store.scheduleCoverage == .games || store.scheduleCoverage == .empty {
                            focus = .day(store.selectedDay)
                        }
                    }
                }
                .buttonStyle(TVKyroActionStyle())
                .focused($focus, equals: .retry)
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.siloSurface, in: RoundedRectangle(cornerRadius: SiloTheme.cornerRadius, style: .continuous))
        .focusSection()
    }

    // MARK: Actions

    private func skipEmptyDay() {
        // Only a day known to be empty is skipped. A day that failed to load stays, and says so.
        guard !choseDay, store.scheduleCoverage == .empty, !store.isLoadingSelectedDay,
              let next = TVSportsFeed.nextDay(after: store.selectedDay, browseDays: store.browseDays) else { return }
        store.selectDay(next)
    }

    /// A live event starts one-tap playback; every other event opens its details. A second select
    /// on the event already being tuned is ignored by the service, so rapid presses never stack
    /// playback sessions.
    private func activate(_ game: KyroSportsGame) {
        switch TVSportsFeed.selectionAction(for: game) {
        case .play:
            lastPlayedGame = game
            service.playSportsEvent(game)
        case .openDetails:
            openDetails(game)
        }
    }

    private func openDetails(_ game: KyroSportsGame) {
        // A context menu can hold focus here, so the event itself is enough to come back to.
        shelfBeforeDetails = focus ?? .game(.day, game.id)
        detailGame = game
    }

    private func closeDetails() {
        detailGame = nil
        restoreFocus()
    }

    private func restoreFocus() {
        TVFocusDiagnostics.record("scheduled", "Sports", "restoreAfterYield")
        Task { @MainActor in
            await Task.yield()
            // The same control, then the same event on another shelf, then the page's first control.
            let page = page
            let shelves: [(Shelf, [KyroSportsGame])] = [(.live, page.live), (.favorites, page.favorites),
                                                        (.day, page.day), (.results, page.results)]
            let cards = shelves.flatMap { shelf, games in games.map { Focus.game(shelf, $0.id) } }
            let target: Focus = switch shelfBeforeDetails {
            case .game(_, let id)?:
                cards.first { $0 == shelfBeforeDetails } ?? cards.first { if case .game(_, id) = $0 { true } else { false } }
                    ?? entryFocus
            default: entryFocus
            }
            TVFocusDiagnostics.value("request", "Sports", "restoreAfterYieldExecuted", target)
            focus = target
        }
    }

    private func claimEntryFocus() {
        guard !isTopMenuFocused else { return }
        Task { @MainActor in
            await Task.yield()
            guard !isTopMenuFocused else { return }
            TVFocusDiagnostics.value("request", "Sports", "entryAfterYield", entryFocus)
            focus = entryFocus
        }
    }

    /// Score refresh loop. It follows the shared refresh policy, pauses while the player is up,
    /// and is keyed on the sport only, so focus changes never trigger a request.
    private func pollScores() async {
        while !Task.isCancelled {
            let delay = TVSportsPolling.delay(storeInterval: store.refreshInterval)
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard TVSportsPolling.shouldRefresh(playerIsPresented: playerIsPresented, isRefreshing: store.isRefreshing) else { continue }
            await store.refresh()
        }
    }

    static func dayLabel(_ day: Date, calendar: Calendar, now: Date) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return "Today" }
        return day.formatted(.dateTime.weekday(.abbreviated).day())
    }
}

/// Rebuilds the page only when the store's lists, the day or the followed teams change. The body
/// reads it several times per focus move.
@MainActor
private final class TVSportsPageMemo {
    private struct Key: Equatable {
        let live: [KyroSportsGame]
        let schedule: [KyroSportsGame]
        let day: Date
        let favorites: Set<String>
        /// Upcoming events start and results age, so nothing is kept for more than a minute.
        let minute: Int
    }
    private var key: Key?
    private var value = TVSportsPage()

    func page(live: [KyroSportsGame], schedule: [KyroSportsGame], day: Date, favorites: Set<String>,
              isBrowsingToday: Bool, now: Date, loaded: () -> [KyroSportsGame]) -> TVSportsPage {
        let next = Key(live: live, schedule: schedule, day: day, favorites: favorites,
                       minute: Int(now.timeIntervalSince1970 / 60))
        if next != key {
            value = TVSportsPage.make(live: live, schedule: schedule, loaded: loaded(), favorites: favorites,
                                      isBrowsingToday: isBrowsingToday, now: now)
            key = next
        }
        return value
    }
}

/// Sports feed grid geometry: four cards across a television.
enum TVSportsLayout {
    static let minimumCardWidth: CGFloat = 380
    static let columnSpacing: CGFloat = 32

    static func columnCount(width: CGFloat) -> Int {
        TVScreenLayout.adaptiveColumnCount(width: width, minimum: minimumCardWidth, spacing: columnSpacing)
    }
}
#endif
