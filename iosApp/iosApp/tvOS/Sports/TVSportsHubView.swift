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
    @State private var focusMemory = TVSportsFocusMemory()
    @State private var lastPlayedGame: KyroSportsGame?
    @FocusState private var focus: Focus?

    fileprivate enum Focus: Hashable {
        case category(KyroSportsCategory)
        case watch
        case details
        case day(Date)
        case game(KyroGameID)
        case bannerAction
        case retry
    }

    private let columns = [GridItem(.adaptive(minimum: TVSportsLayout.minimumCardWidth),
                                    spacing: TVSportsLayout.columnSpacing, alignment: .top)]

    private var page: TVSportsPage { TVSportsPage.make(live: store.liveGames, schedule: store.scheduleGames) }

    private var banner: TVSportsPlaybackBanner? {
        TVSportsPlaybackBanner.make(for: service.sportsPlayback.phase)
    }

    private var playerIsPresented: Bool { service.presentation.phase != .idle }

    var body: some View {
        ZStack {
            TVKyroAmbientBackdrop()
            if let game = detailGame {
                // The refreshed event, so the scoreboard keeps up while it is open.
                TVSportsEventDetailView(game: page.games.first { $0.id == game.id } ?? game, service: service, close: closeDetails)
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
        .task(id: focusRequest) { claimEntryFocus() }
        .onAppear { service.prewarmSportsMatching() }
        .tvObserveFocus("Sports", value: focus)
        .onChange(of: detailGame == nil) { _, value in TVFocusDiagnostics.value("state", "Sports", "detailClosed", value) }
    }

    private struct LoadKey: Hashable {
        let category: KyroSportsCategory
        let day: Date
    }

    // MARK: Feed

    private var feed: some View {
        let page = page
        return VStack(alignment: .leading, spacing: TVScreenLayout.sectionSpacing) {
            categoryRow
            if let banner { bannerView(banner) }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 40) {
                    if let featured = page.featured {
                        TVSportsHero(game: featured,
                                     isPlaying: service.sportsPlayback.isPlaying(featured.id)) {
                            heroActions(featured)
                        }
                    }
                    if !page.live.isEmpty { section("Live now", games: page.live) }
                    VStack(alignment: .leading, spacing: 22) {
                        dayRow
                        if page.day.isEmpty {
                            dayNotice(hasOtherEvents: !page.games.isEmpty)
                        } else {
                            grid(page.day)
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
        .onChange(of: focus) { _, newFocus in
            if case .game(let id) = newFocus { focusMemory.remember(id) }
        }
        // The featured event can leave the page while its button has focus (it ended and the next
        // one needs no Watch button). Move to the control that is still there.
        .onChange(of: page.featured.map(TVSportsFeed.selectionAction)) { _, action in
            guard focus == .watch, action != .play else { return }
            DispatchQueue.main.async { focus = entryFocus }
        }
    }

    private var entryFocus: Focus {
        guard let featured = page.featured else { return .category(store.selectedCategory) }
        return TVSportsFeed.selectionAction(for: featured) == .play ? .watch : .details
    }

    @ViewBuilder
    private func heroActions(_ game: KyroSportsGame) -> some View {
        if TVSportsFeed.selectionAction(for: game) == .play {
            Button { activate(game) } label: { Label("Watch Live", systemImage: "play.fill") }
                .buttonStyle(TVKyroActionStyle(isPrimary: true))
                .focused($focus, equals: .watch)
        }
        Button("Game Details") { openDetails(game) }
            .buttonStyle(TVKyroActionStyle())
            .focused($focus, equals: .details)
    }

    private func section(_ title: String, games: [KyroSportsGame]) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(title).font(.siloHeadline).foregroundStyle(Color.siloOnSurface)
            grid(games)
        }
    }

    private func grid(_ games: [KyroSportsGame]) -> some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: TVSportsLayout.columnSpacing) {
            ForEach(games) { game in
                TVSportsEventCard(game: game, isPlaying: service.sportsPlayback.isPlaying(game.id),
                                  select: { activate(game) }, openDetails: { openDetails(game) })
                    .focused($focus, equals: .game(game.id))
            }
        }
        .focusSection()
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
        guard !choseDay, page.featured == nil, store.scheduleCoverage == .empty, !store.isLoadingSelectedDay,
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
        focusMemory.remember(game.id)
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
            if let id = focusMemory.restoreTarget(visible: page.games.map(\.id)) {
                TVFocusDiagnostics.value("request", "Sports", "restoreAfterYieldExecuted", Focus.game(id))
                focus = id == page.featured?.id ? .details : .game(id)
            }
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

/// Sports feed grid geometry: four cards across a television.
enum TVSportsLayout {
    static let minimumCardWidth: CGFloat = 380
    static let columnSpacing: CGFloat = 32

    static func columnCount(width: CGFloat) -> Int {
        TVScreenLayout.adaptiveColumnCount(width: width, minimum: minimumCardWidth, spacing: columnSpacing)
    }
}
#endif
