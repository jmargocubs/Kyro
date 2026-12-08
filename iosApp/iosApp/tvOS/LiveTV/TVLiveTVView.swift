#if os(tvOS)
import SwiftUI

enum TVLiveTVSection: String, CaseIterable, Hashable, Identifiable {
    /// The landing page. Experimental 6: the guide-first page (`TVLiveGuideHomeView`).
    case onNow
    case channels
    case categories
    case favorites

    var id: Self { self }

    var title: String {
        switch self {
        case .onNow: "Guide"
        case .channels: "All Channels"
        case .categories: "Categories"
        case .favorites: "Favorites"
        }
    }
}

enum TVLiveTVChannelMenuAction: CaseIterable, Equatable {
    case watch, favorite, hide, information

    func title(isFavorite: Bool) -> String {
        switch self {
        case .watch: "Watch Channel"
        case .favorite: isFavorite ? "Remove from Favorites" : "Add to Favorites"
        case .hide: "Hide Channel"
        case .information: "Channel Information"
        }
    }
}

enum TVLiveTVCategoryMenuAction: CaseIterable, Equatable {
    case browse, guide, pin, unpin, moveEarlier, moveLater, hide

    /// Pinned categories come first in the grid and can be reordered among themselves.
    static func available(for category: String, pinned: [String]) -> [Self] {
        guard let index = pinned.firstIndex(of: category) else { return [.browse, .guide, .pin, .hide] }
        var actions: [Self] = [.browse, .guide, .unpin]
        if index > 0 { actions.append(.moveEarlier) }
        if index < pinned.count - 1 { actions.append(.moveLater) }
        return actions + [.hide]
    }

    var symbol: String {
        switch self {
        case .browse: "rectangle.stack"
        case .guide: "calendar.day.timeline.left"
        case .pin: "pin"
        case .unpin: "pin.slash"
        case .moveEarlier: "arrow.left"
        case .moveLater: "arrow.right"
        case .hide: "eye.slash"
        }
    }

    var title: String {
        switch self {
        case .browse: "Browse Channels"
        case .pin: "Pin to Top"
        case .unpin: "Unpin"
        case .moveEarlier: "Move Earlier"
        case .moveLater: "Move Later"
        case .guide: "Open TV Guide"
        case .hide: "Hide Category"
        }
    }
}

enum TVLiveTVCategoryOrder {
    /// Pinned categories in the viewer's order, then USA, English and the rest, each group in the
    /// provider's order (`TVLiveCategoryDefaultOrder`), filtered by name.
    static func arranged(_ categories: [String], pinned: [String], query: String) -> [String] {
        let words = LiveTVCategorySearch.tokens(query)
        return TVLiveCategoryDefaultOrder.arranged(categories, pinned: pinned)
            .filter { LiveTVCategorySearch.matches($0, query: words) }
    }
}

/// Play/Pause jumps through a long list: to the top, or from the top row to the bottom. Two quick
/// presses of Up or Down are how people scroll, so those cannot mean "jump".
enum TVLiveTVListJump {
    /// Lists this long are worth a shortcut.
    static let minimumCount = 24

    static func target(from focused: String?, in ids: [String], columns: Int) -> String? {
        guard ids.count >= minimumCount else { return nil }
        let isAtTop = focused.map(ids.prefix(max(columns, 1)).contains) ?? false
        return isAtTop ? ids.last : ids.first
    }
}

/// A selected category is a child of Categories, not a disguised All Channels tab.
struct TVLiveTVBrowseNavigation: Equatable {
    var section: TVLiveTVSection = .channels
    var selectedCategory: String?
    var focusedCategory: String?
    var scrollAnchor: String?

    /// The section Live TV opens on when nothing is remembered.
    #if DEBUG
    nonisolated(unsafe) static var landingSection: TVLiveTVSection = .onNow
    #else
    static let landingSection: TVLiveTVSection = .onNow
    #endif

    static var landing: TVLiveTVBrowseNavigation { TVLiveTVBrowseNavigation(section: landingSection) }

    mutating func select(_ next: TVLiveTVSection) {
        section = next
        selectedCategory = nil
    }

    mutating func openCategory(_ category: String?) {
        if let category {
            section = .categories
            selectedCategory = category
            focusedCategory = category
        } else {
            section = .channels
            selectedCategory = nil
        }
    }

    mutating func back() -> Bool {
        guard section == .categories, selectedCategory != nil else { return false }
        selectedCategory = nil
        return true
    }

    mutating func hideCategory(_ category: String, visibleCategories: [String]) -> String? {
        let next = visibleCategories.firstIndex(of: category).flatMap { index in
            visibleCategories.indices.contains(index + 1) ? visibleCategories[index + 1]
                : (index > 0 ? visibleCategories[index - 1] : nil)
        }
        if selectedCategory == category { _ = back() }
        if scrollAnchor == category { scrollAnchor = next }
        focusedCategory = next
        return next
    }
}

@MainActor enum TVLiveTVBrowseMemory {
    private static var states: [String: TVLiveTVBrowseNavigation] = [:]

    static func save(_ navigation: TVLiveTVBrowseNavigation, for scope: TVLiveTVVisibilityScope?) {
        guard let scope else { return }
        states[scope.storageKey] = navigation
    }

    static func restore(for scope: TVLiveTVVisibilityScope?) -> TVLiveTVBrowseNavigation? {
        guard let scope else { return nil }
        return states[scope.storageKey]
    }
}

/// Pure focus-restoration state used by the TV guide and its focused tests.
struct TVLiveTVGuideNavigationState: Equatable {
    private(set) var focusedChannelID: String?

    mutating func focus(channelID: String) { focusedChannelID = channelID }

    mutating func reconcile(visibleChannelIDs: [String]) {
        guard let focusedChannelID else { return }
        if !visibleChannelIDs.contains(focusedChannelID) {
            self.focusedChannelID = visibleChannelIDs.first
        }
    }
}

/// Kyro's native Apple TV Live TV root. Networking, secure provider storage,
/// catalogs, EPG matching, favorites, and the single playback session all
/// remain owned by `LiveTVService`; this view only supplies a TV focus graph.
///
/// Focus topology (docs/tvos-focus.md, "Live TV"): two native focus sections, the control row
/// and the content region. Each names where focus enters it with `defaultFocus` at
/// `.userInitiated` priority, so Down from every chip lands on the same content target and Up
/// from any card returns to the selected section's chip. The page has no directional handler:
/// Up from the row reaches the top menu natively, and Left/Right along the row are the engine's
/// alone. The shell keeps closed top-menu dropdowns out of the focus graph, because they lie over
/// this row (`TVTopMenuPanelFocusPolicy`). Focus is written programmatically only when the focused
/// control is removed (a category opens or closes, a channel is hidden) or a cover is dismissed.
struct TVLiveTVRootView: View {
    @Bindable var service: LiveTVService
    let profileID: String?
    let focusRequest: Int
    let isTopMenuFocused: Bool
    let onTopMenuFocusRequest: () -> Void
    var onGuideFocusChanged: (Bool) -> Void = { _ in }

    private var usesIntegratedGuide: Bool { AppEdition.current == .marqueeTV }

    typealias FocusTarget = TVLiveTVBrowseFocus

    @State private var navigation = TVLiveTVBrowseNavigation.landing
    @State private var visibility = TVLiveTVVisibilityStore.shared
    @State private var policy = TVLiveTVVisibilityPolicy(snapshot: .init(), catalog: [])
    @State private var query = ""
    @State private var search = LiveTVChannelSearchModel()
    @State private var showsGuide = false
    @State private var guideCategory: String?
    @State private var showsProviders = false
    @State private var infoChannel: LiveTVChannel?
    @State private var focusBeforeCover: FocusTarget?
    /// A category or All Channels was just opened from the grid; its placeholder holds focus
    /// until that category's own results land.
    @State private var pendingChannelEntry = false
    /// The pending category's own results have landed; see `channelEntryHoldsAnchor`.
    @State private var channelResultsLanded = false
    /// Back closed this category; the grid restores focus and scroll to it when it appears.
    @State private var pendingCategoryRestore: String?
    /// The last channel card focused in the current list, for re-entry with Down.
    @State private var lastContentChannel: String?
    @State private var landingRows: [TVLiveTVLandingRow] = []
    /// New shelves that would remove the focused card wait here until focus leaves the landing.
    @State private var pendingLandingRows: [TVLiveTVLandingRow]?
    @State private var landingRevision = 0
    /// The provider whose shelves are built; until then the landing shows a loading page.
    @State private var landingProviderID: UUID?
    /// The grid's categories: hidden ones out, pinned ones first, narrowed by the search field.
    @State private var visibleCategories: [String] = []
    @State private var categoryPreferences = LiveTVCategoryPreferences()
    /// The last landing card focused: the hero's subject and the target for re-entry with Down.
    @State private var lastLandingTarget: TVLiveTVLandingTarget?
    @State private var categoryCounts: [String: Int] = [:]
    @State private var allChannelsCount = 0
    /// The Guide page's list, focus memory and Back level (Experimental 6).
    @State private var guideState = TVLiveGuideHomeState()
    @State private var guideChannels: [LiveTVChannel] = []
    @Namespace private var controlsScope
    @Namespace private var contentScope
    @FocusState private var focusedControl: FocusTarget?

    /// Adaptive, so the column count follows the width instead of assuming 1080p.
    private let categoryColumns = TVLiveTVPageLayout.categoryColumns
    private let channelColumns = TVLiveTVPageLayout.channelColumns

    private var scope: TVLiveTVVisibilityScope? {
        guard let providerID = service.selectedProviderID else { return nil }
        return TVLiveTVVisibilityScope(profileID: profileID ?? "local", providerID: providerID)
    }

    /// Search runs only over `policy.visibleChannels`, and results from a superseded pass are
    /// dropped, so a hidden channel cannot come back through a cached or in-flight result.
    private var visibleMatches: [LiveTVChannel] { search.matches }

    var body: some View {
        catalogUpdates
        .onChange(of: service.favoriteChannelIDs) { updateSearch() }
        .onChange(of: service.favoriteChannels.map(\.id)) { updateLanding() }
        .onChange(of: service.recentlyWatchedChannels.map(\.id)) { updateLanding() }
        .onChange(of: service.channelCatalogRevision) { refreshVisibleCatalog() }
        .onChange(of: visibility.revision) {
            rebuildPolicy()
            updateLanding()
            if let category = navigation.selectedCategory, policy.snapshot.categories.contains(category) {
                _ = navigation.back()
            }
            updateSearch()
            updateCategoryCounts()
        }
        .onChange(of: service.selectedProviderID) {
            query = ""
            guideState = .init()
            navigation = TVLiveTVBrowseMemory.restore(for: scope) ?? .landing
            refreshVisibleCatalog()
        }
        .onChange(of: profileID) {
            if usesIntegratedGuide { query = ""; guideState = .init() }
            navigation = TVLiveTVBrowseMemory.restore(for: scope) ?? .landing
            refreshVisibleCatalog()
        }
        .onChange(of: focusedControl) { _, target in controlFocusChanged(target) }
        .onChange(of: showsGuide) { _, presented in
            if !presented { guideCategory = nil; restoreAfterCover() }
        }
        .onChange(of: showsProviders) { _, presented in
            if !presented { restoreAfterCover() }
        }
    }

    /// The page, its covers and Back.
    private var page: some View {
        ZStack {
            TVKyroAmbientBackdrop()

            VStack(alignment: .leading, spacing: TVScreenLayout.sectionSpacing) {
                if let progress = service.importProgress, !progress.isOnboarding, !progress.isTerminal {
                    TVCompactLiveRefreshLine(progress: progress)
                }
                if !usesIntegratedGuide { controls }
                contentRegion
            }
            // Text and controls sit inside the safe area; the grids' scroll views reach the
            // screen's side and bottom edges (`tvEdgeToEdgeScroll`).
            .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
            .padding(.top, TVTopMenuLayout.contentTopInset)
            .disabled(service.importProgress.map { $0.isOnboarding && !$0.isTerminal } ?? false)
            // Manual and automatic refreshes stay in place; only first-time setup is full screen.
            if let progress = service.importProgress, progress.isOnboarding,
               progress.providerID == service.selectedProviderID {
                TVProviderSetupView(progress: progress, service: service, isBelowTopBar: true,
                    onClose: { service.clearFinishedImport() },
                    onManage: { service.clearFinishedImport(); showsProviders = true })
            }
        }
        .modifier(LiveTVChannelCover(
            service: service,
            presenter: .list,
            isEnabled: !showsGuide && !showsProviders,
            channelFilter: policy.isVisible
        ))
        .fullScreenCover(isPresented: $showsGuide) {
            TVLiveTVGuideView(service: service, profileID: profileID,
                              initialCategory: guideCategory)
        }
        .fullScreenCover(isPresented: $showsProviders) {
            TVLiveTVProviderManagementView(service: service, profileID: profileID)
        }
        .sheet(item: $infoChannel, onDismiss: restoreAfterCover) { channel in
            TVLiveTVChannelInformationView(channel: channel, providerName: service.selectedProvider?.name)
        }
        // One Back press moves up one level. Covers, sheets and context menus own Back while
        // they are presented, so this runs only for the page itself.
        .onExitCommand(perform: handleBack)
        .tvObserveFocus("LiveTV", value: focusedControl)
        .onChange(of: contentEntryTarget, initial: true) { _, value in TVFocusDiagnostics.value("preference", "LiveTV", "contentDefaultFocus", value) }
        .onChange(of: navigation) { _, value in TVFocusDiagnostics.value("state", "LiveTV", "navigation", value) }
        .onChange(of: search.isSearching) { _, value in TVFocusDiagnostics.value("state", "LiveTV", "searching", value) }
        .onChange(of: showsGuide) { _, value in TVFocusDiagnostics.value("state", "LiveTV", "guideCover", value) }
        .onChange(of: showsProviders) { _, value in TVFocusDiagnostics.value("state", "LiveTV", "providersCover", value) }
    }

    private var catalogUpdates: some View {
        page
        .task(id: service.selectedProviderID) {
            refreshVisibleCatalog()
            await service.prepareSelectedProvider()
            refreshVisibleCatalog()
        }
        .task(id: focusRequest) { claimEntryFocus() }
        .task(id: landingRevision) { await rebuildLanding() }
        // Live events already matched to channels, for the Live Sports shelf.
        .task(id: service.channelCatalogRevision) {
            await TVSportsStores.hub.loadIfNeeded()
            service.sportsLiveNow.update(games: TVSportsStores.hub.liveGames, now: .now)
        }
        .onChange(of: service.sportsLiveNow.items.map(\.id)) { updateLanding() }
        .onChange(of: service.selectedProviderID.flatMap { service.guideIndex(for: $0)?.fetchedAt }) { updateLanding() }
        .onAppear {
            service.presentation.surfaceAppeared(.list)
            if !usesIntegratedGuide, let saved = TVLiveTVBrowseMemory.restore(for: scope) { navigation = saved }
            rebuildPolicy()
            updateLanding()
            if let category = navigation.selectedCategory, policy.snapshot.categories.contains(category) {
                _ = navigation.back()
            }
            updateSearch()
            updateCategoryCounts()
        }
        .onDisappear {
            if !usesIntegratedGuide { TVLiveTVBrowseMemory.save(navigation, for: scope) }
            onGuideFocusChanged(false)
            search.cancel()
            if !showsGuide && !showsProviders { service.presentation.surfaceDisappeared(.list) }
        }
        .onChange(of: query) {
            if usesIntegratedGuide, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guideState.focusedSidebar(.all)
            }
            lastContentChannel = nil
            updateCategoryList()
            updateSearch()
        }
        .onChange(of: navigation) { old, value in
            TVLiveTVBrowseMemory.save(value, for: scope)
            if old.section != value.section || old.selectedCategory != value.selectedCategory {
                lastContentChannel = nil
                updateCategoryList()
                updateSearch()
            }
        }
        .onChange(of: search.isSearching) { _, searching in
            guard !searching, pendingChannelEntry, !channelResultsLanded else { return }
            // Results are in. With none, the page shows its empty state and nothing waits for focus.
            // With some, the placeholder stays as the anchor until focus has moved to the first card.
            // The binding can still report the category card that was just removed while
            // SwiftUI is reconciling the grid. Treat that stale category identity as part of
            // this handoff, not as proof that focus escaped. Only a real channel/control-row
            // destination is allowed to release the loading anchor; otherwise the engine may
            // repair the removed card directly to All Channels before our channel claim lands.
            let focusEscapedEntry = focusedControl.map(isStableEntryFocus) ?? false
            if visibleMatches.isEmpty || focusEscapedEntry {
                endChannelEntry()
            } else {
                channelResultsLanded = true
            }
        }
    }

    private func controlFocusChanged(_ target: FocusTarget?) {
        #if DEBUG
        // Observe the actual binding; nil clears stale evidence after focus leaves the row.
        if case .section(.categories)? = target {
            TVFocusHarnessProbe.shared.categoriesHasFocus = true
        } else {
            TVFocusHarnessProbe.shared.categoriesHasFocus = false
        }
        #endif
        channelEntryFocusChanged(target)
        if !showsGuide && !showsProviders, let target { focusBeforeCover = target }
        if case .channel(let id)? = target { lastContentChannel = id }
        switch target {
        case .guideFilter(let filter)?: guideState.focusedSidebar(filter)
        case .guideGrid?:
            // Marquee only. The binding can name the grid before or after real focus does; the
            // top menu follows the grid's own focus report instead (Experimental 10).
            guideState.choose(guideState.filter)
        case .guideRow(let id)?: guideState.focusedRow(id)
        case .guideProgram(let channelID, let programID)?: guideState.focusedProgram(programID, on: channelID)
        case let target? where target.isControlRow:
            // Leaving the guide upward shows the sidebar again, so Down re-enters on it.
            _ = guideState.back()
        default: break
        }
        if !usesIntegratedGuide, let target, target != .guideGrid { onGuideFocusChanged(false) }
        if case .landing(let landing)? = target {
            lastLandingTarget = landing
        } else if let rows = pendingLandingRows, target != nil {
            pendingLandingRows = nil
            landingRows = rows
        }
    }

    /// The Live TV control row: one native focus section. Its children carry no direction
    /// handlers, so Down, Left and Right are the focus engine's alone.
    private var controls: some View {
        HStack(spacing: 14) {
            ForEach(TVLiveTVSection.allCases) { item in
                Button {
                    endChannelEntry()
                    // The field searches names of categories there and names of channels elsewhere.
                    if item != navigation.section, item == .categories || navigation.section == .categories { query = "" }
                    navigation.select(item)
                } label: {
                    Text(item.title)
                }
                .buttonStyle(TVKyroChipStyle(isSelected: navigation.section == item, dimsWhenDisabled: false))
                .focused($focusedControl, equals: .section(item))
                .disabled(!controlAccepts(.section(item)))
            }

            Button { guideCategory = navigation.selectedCategory; showsGuide = true } label: {
                Text("TV Guide")
            }
            .buttonStyle(TVKyroChipStyle(dimsWhenDisabled: false))
            .focused($focusedControl, equals: .guide)
            .disabled(!controlAccepts(.guide))

            Button { showsProviders = true } label: {
                Text("Providers")
            }
            .buttonStyle(TVKyroChipStyle(isSelected: service.providers.isEmpty, dimsWhenDisabled: false))
            .focused($focusedControl, equals: .providers)
            .disabled(!controlAccepts(.providers))

            Spacer(minLength: 20)

            HStack(spacing: 10) {
                // Loading shows here so the page below never shifts.
                if service.isLoading || service.isGuideLoading {
                    ProgressView()
                        .accessibilityLabel(service.isLoading ? "Loading channels" : "Updating guide")
                } else {
                    Image(systemName: "magnifyingglass")
                }
                TextField(showsCategoryGrid ? "Search categories" : "Search channels", text: $query)
                    .textFieldStyle(.plain)
                    .accessibilityLabel(showsCategoryGrid ? "Search categories" : "Search channels")
            }
            .font(.system(size: 24))
            .padding(.horizontal, 20)
            .frame(width: 330, height: 54)
            .background(Color.white.opacity(0.08), in: Capsule())
            .focused($focusedControl, equals: .search)
            .disabled(!controlAccepts(.search))
        }
        .defaultFocus($focusedControl, TVLiveTVBrowseFocusPlanner.controlEntry(navigation),
                      priority: .userInitiated)
        .focusSection()
        .focusScope(controlsScope)
        // No directional handler: Up from the row reaches the top menu's
        // focus section natively, for clicks and swipes alike.
    }

    private func controlAccepts(_ target: FocusTarget) -> Bool {
        TVLiveTVBrowseFocusPlanner.controlAcceptsFocus(target, currentFocus: focusedControl, navigation: navigation)
    }

    /// The content region: the second native focus section. It always fills the width below the
    /// row and always contains a focus target, including on status and loading pages.
    private var contentRegion: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .defaultFocus($focusedControl, contentEntryTarget, priority: .userInitiated)
            .focusSection()
            .focusScope(contentScope)
    }

    private var browseContent: TVLiveTVBrowseContent {
        if service.providers.isEmpty { return .action }
        if service.channels.isEmpty { return service.isLoading ? .placeholder : .action }
        if showsGuideHome { return .guideHome(sidebar: guideState.sidebarFocus) }
        if showsLanding {
            return .landing(remembered: lastLandingTarget.flatMap { landingChannel(for: $0) == nil ? nil : $0 },
                            first: landingRows.first?.firstTarget)
        }
        if isLandingPending { return .placeholder }
        if showsCategoryGrid { return .categories(visible: visibleCategories) }
        if showsChannelLoading { return .placeholder }
        return .channels(firstID: visibleMatches.first?.id)
    }

    private var contentEntryTarget: FocusTarget {
        let remembered = lastContentChannel
        let listed = remembered.map { id in visibleMatches.contains { $0.id == id } } ?? false
        return TVLiveTVBrowseFocusPlanner.contentEntry(browseContent, navigation: navigation,
                                                       rememberedChannelID: remembered,
                                                       rememberedChannelIsListed: listed)
    }

    /// Experimental 6: the guide-first page replaces the On Now shelves. Typing a search still
    /// leaves it for the matching channels.
    private var showsGuideHome: Bool {
        if usesIntegratedGuide { return !service.channels.isEmpty }
        return navigation.section == .onNow && !service.channels.isEmpty
            && query.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Typing a search leaves the landing for the matching channels.
    private var showsLanding: Bool {
        navigation.section == .onNow && !landingRows.isEmpty
            && query.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var isLandingPending: Bool {
        navigation.section == .onNow && landingProviderID != service.selectedProviderID
            && query.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func landingChannel(for target: TVLiveTVLandingTarget) -> LiveTVChannel? {
        landingRows.first { $0.id == target.rowID }?.channels.first { $0.id == target.channelID }
    }

    private func updateLanding() { landingRevision += 1 }

    private func rebuildLanding() async {
        // The guide page has no shelves to build.
        guard !usesIntegratedGuide,
              navigation.section != .onNow || !query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        guard let providerID = service.selectedProviderID, !service.channels.isEmpty else {
            landingRows = []
            return
        }
        // Several sources can change at once; they share one rebuild.
        try? await Task.sleep(for: .milliseconds(landingRows.isEmpty ? 0 : 250))
        guard !Task.isCancelled else { return }
        let rows = await TVLiveTVLandingRequest(
            favorites: service.favoriteChannels,
            recents: service.recentlyWatchedChannels,
            sportsChannelIDs: service.sportsLiveNow.items.compactMap {
                service.sportsLiveNow.evidence(for: $0.id)?.strongChannelIDs.first
            },
            pinned: categoryPreferences.pinned,
            channels: service.channels,
            hidden: visibility.snapshot(for: scope),
            guide: service.guideIndex(for: providerID)
        ).build()
        guard !Task.isCancelled else { return }
        let wasPending = isLandingPending
        landingProviderID = providerID
        if wasPending, focusedControl == .placeholder {
            claimFocusAfterTeardown(.target(rows.first.map { .landing($0.firstTarget) } ?? .section(.onNow)))
        }
        guard rows != landingRows else { return }
        if case .landing(let target)? = focusedControl,
           !rows.contains(where: { $0.id == target.rowID && $0.channels.contains { $0.id == target.channelID } }) {
            pendingLandingRows = rows
        } else {
            pendingLandingRows = nil
            landingRows = rows
        }
    }

    private var showsCategoryGrid: Bool {
        navigation.section == .categories && navigation.selectedCategory == nil
    }

    private var showsChannelLoading: Bool {
        (pendingChannelEntry && !channelResultsLanded) || (search.isSearching && visibleMatches.isEmpty)
    }

    @ViewBuilder
    private var content: some View {
        if service.providers.isEmpty {
            statusPage(
                symbol: "antenna.radiowaves.left.and.right.slash",
                title: "Connect a Live TV provider",
                message: "Add an M3U playlist or Xtream Codes account to browse and watch channels.",
                buttonTitle: "Set Up Provider",
                action: { showsProviders = true }
            )
        } else if service.channels.isEmpty, service.isLoading {
            statusPage(symbol: "arrow.trianglehead.2.clockwise.rotate.90", title: "Loading channels",
                       message: "Kyro is securely connecting to \(service.selectedProvider?.name ?? "your provider").")
        } else if service.channels.isEmpty, let error = service.errorMessage {
            statusPage(symbol: "exclamationmark.triangle.fill", title: "Couldn’t load channels", message: error,
                       buttonTitle: "Retry", action: { Task { await service.refreshSelectedProvider() } })
        } else if service.channels.isEmpty {
            statusPage(symbol: "tv.slash", title: "No channels found",
                       message: "Refresh this provider or review its connection settings.",
                       buttonTitle: "Manage Providers", action: { showsProviders = true })
        } else if showsGuideHome {
            TVLiveGuideHomeView(
                service: service,
                channels: guideChannels,
                categories: visibleCategories,
                categoryCounts: categoryCounts,
                allCount: allChannelsCount,
                focus: $focusedControl,
                state: $guideState,
                showInformation: { infoChannel = $0 },
                query: $query,
                searchResults: usesIntegratedGuide && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? (search.isSearching ? [] : search.matches) : nil,
                isSearching: search.isSearching,
                categoryActions: { category in
                    TVLiveTVCategoryMenuAction.available(for: category, pinned: categoryPreferences.pinned)
                        .filter { $0 != .browse && $0 != .guide }
                },
                performCategoryAction: { action, category in
                    if action == .hide {
                        let next = navigation.hideCategory(category, visibleCategories: visibleCategories)
                        visibility.hideCategory(category, in: scope)
                        let filter = next.map(TVLiveGuideFilter.category) ?? .all
                        guideState.focusedSidebar(filter)
                        claimFocusAfterTeardown(.target(.guideFilter(filter)))
                    } else {
                        performCategoryAction(action, category: category)
                    }
                },
                hideGuideChannel: { visibility.hide($0, in: scope) },
                // Experimental 10: the top menu is inert exactly while the grid really holds focus.
                gridFocusChanged: { onGuideFocusChanged(TVLiveGuideSidebarFocus.guideOwnsDirections(gridHasFocus: $0)) }
            )
        } else if showsLanding {
            TVLiveTVLandingView(
                rows: landingRows,
                subject: lastLandingTarget.flatMap(landingChannel) ?? landingRows.first?.channels.first,
                service: service,
                focus: $focusedControl,
                play: { service.choose($0, from: .list) },
                hide: hideLandingChannel,
                showInformation: { infoChannel = $0 }
            )
        } else if isLandingPending {
            statusPage(symbol: "dot.radiowaves.left.and.right", title: "Finding what’s on", message: "Checking your TV guide")
        } else if showsCategoryGrid {
            categoryGrid
        } else {
            channelGrid
        }
    }

    /// The hint, and the shortcut it describes, appear only on lists long enough to need them.
    @ViewBuilder
    private func jumpHint(count: Int, noun: String) -> some View {
        if count >= TVLiveTVListJump.minimumCount {
            Label("\(count.formatted()) \(noun). Press Play/Pause to jump to the top or bottom.", systemImage: "playpause.fill")
                .font(.system(size: 23, weight: .medium))
                .foregroundStyle(KyroTheme.textSecondary)
        }
    }

    /// Scrolls first, because focus can only reach a card that is loaded, then moves focus there.
    private func jump(in ids: [String], columns: Int, proxy: ScrollViewProxy, focus target: @escaping (String) -> FocusTarget) {
        let current: String? = switch focusedControl {
        case .category(let id), .channel(let id): id
        default: nil
        }
        guard current != nil, let id = TVLiveTVListJump.target(from: current, in: ids, columns: columns) else { return }
        proxy.scrollTo(id, anchor: id == ids.first ? .top : .bottom)
        Task { @MainActor in
            for _ in 0..<8 {
                try? await Task.sleep(for: .milliseconds(50))
                guard !isTopMenuFocused, focusedControl != target(id) else { return }
                focusedControl = target(id)
            }
        }
    }

    private var categoryGrid: some View {
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 10) {
                jumpHint(count: visibleCategories.count, noun: "categories")
                ScrollView {
                    LazyVGrid(columns: categoryColumns, alignment: .leading, spacing: TVLiveTVPageLayout.rowSpacing) {
                        categoryButton("All Channels", count: allChannelsCount, category: nil)
                        ForEach(visibleCategories, id: \.self) { category in
                            categoryButton(category, count: categoryCounts[category, default: 0], category: category)
                        }
                    }
                    .scrollTargetLayout()
                }
                // Build 98 clipped this scroll view 98 pt above the screen edge with the last row cut
                // off. It now runs to the edges and its margins rest the last row inside the safe area.
                .tvEdgeToEdgeScroll(horizontalBleed: TVScreenLayout.pageHorizontalInset)
                .scrollPosition(id: Binding(
                    get: { navigation.scrollAnchor },
                    set: { navigation.scrollAnchor = $0 }
                ))
                .onAppear {
                    let visible = visibleCategories
                    let allID = TVLiveTVBrowseFocusPlanner.allChannelsCardID
                    let anchor = navigation.scrollAnchor.flatMap { $0 == allID || visible.contains($0) ? $0 : nil }
                        ?? pendingCategoryRestore.flatMap { visible.contains($0) ? $0 : nil }
                    if let anchor { proxy.scrollTo(anchor, anchor: .top) }
                    // Back from a category's channels removed the focused card; return to the
                    // category it came from. Showing the grid any other way leaves focus alone.
                    if let target = TVLiveTVBrowseFocusPlanner.categoryGridRestoration(
                        pending: pendingCategoryRestore, visible: visible) {
                        claimFocusAfterTeardown(.target(target))
                    }
                    pendingCategoryRestore = nil
                }
                .onPlayPauseCommand {
                    jump(in: [TVLiveTVBrowseFocusPlanner.allChannelsCardID] + visibleCategories,
                         columns: TVLiveTVPageLayout.pageColumnCount, proxy: proxy) { .category($0) }
                }
            }
        }
    }

    private func categoryButton(_ title: String, count: Int, category: String?) -> some View {
        Button {
            openCategory(category)
        } label: {
            TVLiveTVCategoryCardLabel(title: title, count: count,
                                      isPinned: category.map(categoryPreferences.pinned.contains) ?? false)
        }
        .buttonStyle(TVKyroCardFocusStyle(cornerRadius: 20))
        .focused($focusedControl, equals: .category(category ?? TVLiveTVBrowseFocusPlanner.allChannelsCardID))
        .id(category ?? TVLiveTVBrowseFocusPlanner.allChannelsCardID)
        // A native tvOS context menu owns the long Select press; a short press still opens the
        // category, and dismissing the menu returns to this card.
        .contextMenu {
            let actions = category.map { TVLiveTVCategoryMenuAction.available(for: $0, pinned: categoryPreferences.pinned) }
                ?? [.browse, .guide]
            ForEach(actions, id: \.self) { action in
                Button(action.title, systemImage: action.symbol) { performCategoryAction(action, category: category) }
            }
        }
    }

    private func performCategoryAction(_ action: TVLiveTVCategoryMenuAction, category: String?) {
        switch action {
        case .browse: openCategory(category)
        case .guide:
            guideCategory = category
            showsGuide = true
        case .pin, .unpin:
            guard let category else { return }
            changePins { $0.togglePin(category) }
        case .moveEarlier, .moveLater:
            guard let category, let index = categoryPreferences.pinned.firstIndex(of: category) else { return }
            let other = index + (action == .moveEarlier ? -1 : 1)
            guard categoryPreferences.pinned.indices.contains(other) else { return }
            changePins { $0.pinned.swapAt(index, other) }
        case .hide: if let category { hideCategory(category) }
        }
    }

    /// The same per-provider record iPhone uses, so a settings backup carries pins between them.
    private func changePins(_ change: (inout LiveTVCategoryPreferences) -> Void) {
        change(&categoryPreferences)
        categoryPreferences.save(providerID: service.selectedProviderID)
        updateCategoryList()
        updateLanding()
    }

    /// The focused category card is about to be removed. Focus moves to the channel region's
    /// loading placeholder (or straight to the first channel if results are already in) once the
    /// card's teardown has committed; see `claimFocusAfterTeardown`.
    private func openCategory(_ category: String?) {
        channelResultsLanded = false
        pendingChannelEntry = true
        lastContentChannel = nil
        query = ""
        navigation.openCategory(category)
        claimFocusAfterTeardown(.channelEntry)
    }

    private var channelGrid: some View {
        let matches = visibleMatches
        return VStack(alignment: .leading, spacing: 10) {
            if let notice = service.errorMessage ?? service.catalogNotice ?? service.guideMessage {
                Label(notice, systemImage: "info.circle")
                    .font(.system(size: 23, weight: .medium))
                    .foregroundStyle(Color.siloSecondaryText)
                    .lineLimit(2)
            }

            if navigation.selectedCategory != nil { jumpHint(count: matches.count, noun: "channels") }

            // The loading page keeps one position in this stack from the moment the category opens
            // until focus has left it, so the engine never sees the focused view replaced (see
            // `channelEntryHoldsAnchor`). Once results land it is invisible and the grid shows.
            ZStack {
                if !showsChannelLoading, matches.isEmpty {
                    statusPage(symbol: navigation.section == .favorites ? "star.slash" : "magnifyingglass",
                               title: navigation.section == .favorites ? "No favorite channels" : "No matching channels",
                               message: navigation.section == .favorites
                                   ? "Hold Select on a channel to add it to Favorites."
                                   : "Try a different search or category.")
                } else if !showsChannelLoading {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVGrid(columns: channelColumns, alignment: .leading, spacing: TVLiveTVPageLayout.channelRowSpacing) {
                                ForEach(matches) { channel in
                                    TVLiveTVChannelCard(
                                        channel: channel,
                                        target: .channel(channel.id),
                                        program: service.programPair(for: channel),
                                        isFavorite: service.isFavorite(channel),
                                        isPlaying: service.playerSession.activeChannelID == channel.id,
                                        focus: $focusedControl,
                                        play: { service.choose(channel, from: .list) },
                                        toggleFavorite: { service.toggleFavorite(channel) },
                                        hide: { hideChannel(channel) },
                                        showInformation: { infoChannel = channel }
                                    )
                                    .onAppear { channelCardMounted(channel.id) }
                                    .id(channel.id)
                                }
                            }
                        }
                        .tvEdgeToEdgeScroll(horizontalBleed: TVScreenLayout.pageHorizontalInset)
                        .onPlayPauseCommand {
                            jump(in: matches.map(\.id), columns: TVLiveTVPageLayout.pageColumnCount, proxy: proxy) { .channel($0) }
                        }
                    }
                }
                if showsChannelLoading || channelEntryHoldsAnchor {
                    statusPage(symbol: "line.3.horizontal.decrease.circle", title: "Loading channels",
                               message: navigation.selectedCategory ?? "Filtering channels…")
                        .opacity(channelEntryHoldsAnchor ? 0 : 1)
                }
            }
        }
    }

    /// A status page is always a focus target: its button when it has one, otherwise the page
    /// itself, so Down from the control row and Back/Up from content keep working.
    @ViewBuilder
    private func statusPage(
        symbol: String,
        title: String,
        message: String,
        buttonTitle: String? = nil,
        action: (() -> Void)? = nil
    ) -> some View {
        if let buttonTitle, let action {
            statusBody(symbol: symbol, title: title, message: message) {
                Button(buttonTitle, action: action)
                    .buttonStyle(TVKyroChipStyle(isSelected: true))
                    .focused($focusedControl, equals: .retry)
            }
        } else {
            TVLiveTVStatusPlaceholder {
                statusBody(symbol: symbol, title: title, message: message) { EmptyView() }
            }
            .focused($focusedControl, equals: .placeholder)
        }
    }

    private func statusBody<Action: View>(symbol: String, title: String, message: String,
                                          @ViewBuilder action: () -> Action) -> some View {
        VStack(spacing: 20) {
            Image(systemName: symbol)
                .font(.system(size: 64, weight: .semibold))
                .foregroundStyle(KyroTheme.textSecondary)
            Text(title).font(.system(size: 34, weight: .bold))
            Text(message)
                .font(.system(size: 23))
                .foregroundStyle(Color.siloSecondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 760)
            action()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Visibility

    private func rebuildPolicy() {
        policy = TVLiveTVVisibilityPolicy(snapshot: visibility.snapshot(for: scope), catalog: service.channels)
        categoryPreferences = .load(providerID: service.selectedProviderID)
        updateCategoryList()
    }

    private func updateCategoryList() {
        visibleCategories = TVLiveTVCategoryOrder.arranged(policy.visibleCategories(service.categories),
                                                           pinned: categoryPreferences.pinned,
                                                           query: showsCategoryGrid ? query : "")
    }

    private func refreshVisibleCatalog() {
        rebuildPolicy()
        updateLanding()
        updateSearch()
        updateCategoryCounts()
    }

    private func updateCategoryCounts() {
        let counts = policy.categoryCounts(service.channels)
        guideChannels = policy.visibleChannels(service.channels)
        categoryCounts = counts
        allChannelsCount = counts.values.reduce(0, +)
    }

    private func hideChannel(_ channel: LiveTVChannel) {
        let matches = visibleMatches
        let next = matches.firstIndex(where: { $0.id == channel.id }).flatMap { index in
            matches.indices.contains(index + 1) ? matches[index + 1].id
                : (index > 0 ? matches[index - 1].id : nil)
        }
        visibility.hide(channel, in: scope)
        claimFocusAfterTeardown(.target(next.map(FocusTarget.channel) ?? .section(navigation.section)))
    }

    /// The landing rows are rebuilt without the channel, so focus moves back to its row.
    private func hideLandingChannel(_ channel: LiveTVChannel) {
        visibility.hide(channel, in: scope)
        // Out of the shelves at once; the rebuild that follows refills them.
        landingRows = landingRows.compactMap { row in
            let channels = row.channels.filter { $0.id != channel.id }
            return channels.isEmpty ? nil : TVLiveTVLandingRow(id: row.id, title: row.title, channels: channels)
        }
        claimFocusAfterTeardown(.target(landingRows.first.map { .landing($0.firstTarget) } ?? .section(.onNow)))
    }

    private func hideCategory(_ category: String) {
        let next = navigation.hideCategory(category, visibleCategories: visibleCategories)
        visibility.hideCategory(category, in: scope)
        claimFocusAfterTeardown(.target(next.map(FocusTarget.category) ?? .section(.categories)))
    }

    private func updateSearch() {
        let searchingChannels = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if usesIntegratedGuide, !searchingChannels { search.cancel(); return }
        search.update(
            channels: policy.visibleChannels(service.channels),
            query: query,
            category: usesIntegratedGuide ? nil : navigation.selectedCategory,
            favoritesOnly: !usesIntegratedGuide && navigation.section == .favorites,
            favoriteIDs: service.favoriteChannelIDs,
            includeGroups: false
        )
    }

    // MARK: Focus

    private func isStableEntryFocus(_ target: FocusTarget) -> Bool {
        if target.isControlRow { return true }
        if case .channel = target { return true }
        return false
    }

    private func handleBack() {
        TVFocusDiagnostics.record("handler", "LiveTV", "back")
        if usesIntegratedGuide {
            if guideState.backToSidebar() {
                // Experimental 10: Back only changes state. The remembered entry's row makes the one
                // focus write once it is enabled (`TVLiveGuideHomeState.sidebarEntryReady`), and the
                // top menu stays inert until real focus has left the grid. No write is queued here:
                // a handler's next main-queue turn runs before SwiftUI commits the enabled sidebar.
                TVFocusDiagnostics.value("request", "LiveTV", "guideBackHandoff", guideState.sidebarFocus.title)
                KyroLifecycleJournal.record("livetv", "guide_focus",
                                            "event=back_handoff_owed to=\(guideState.sidebarFocus.journalName)")
            } else if !query.isEmpty {
                query = ""
                claimFocusAfterTeardown(.target(.guideFilter(guideState.sidebarFocus)))
            } else {
                onGuideFocusChanged(false)
                onTopMenuFocusRequest()
            }
            return
        }
        // Guide page: Back from the guide or the preview returns to the sidebar entry it came from.
        switch focusedControl {
        case .guideRow?, .guideProgram?, .guidePreview?:
            if guideState.back() {
                // The sidebar is collapsed while the guide has focus; claim its entry after it
                // is back in the tree, never in the same update.
                claimFocusAfterTeardown(.target(.guideFilter(guideState.sidebarFocus)))
                return
            }
        default: break
        }
        switch TVLiveTVBrowseFocusPlanner.back(from: focusedControl, navigation: navigation) {
        case .closeCategory(let category):
            endChannelEntry()
            pendingCategoryRestore = category
            _ = navigation.back()
        case .focusControls(let section):
            TVFocusDiagnostics.value("request", "LiveTV", "backToControls", FocusTarget.section(section))
            focusedControl = .section(section)
        case .topMenu:
            onTopMenuFocusRequest()
        }
    }

    /// Every focus write that replaces a removed, focused view (opening or closing a category,
    /// channel results replacing the loading placeholder, hiding a channel or category) runs one
    /// main-queue turn after the change.
    ///
    /// Build 100 root cause: these writes ran in the same update as the removal. The focus engine
    /// repairs from the resigning view first and fell back to the first control, All Channels; the
    /// write then lost, the planner read the chip as a user move, and the next Back from that chip
    /// went to the top menu. Reproduced with XCUIRemote in `KyroTVRemoteFocusUITests`. The same
    /// rule is applied by `TVPageFocusOwner` and the shell's `selectRoot`.
    private func claimFocusAfterTeardown(_ handoff: TVLiveTVFocusHandoff) {
        TVFocusDiagnostics.value("scheduled", "LiveTV", "afterTeardown", handoff)
        DispatchQueue.main.async {
            guard !isTopMenuFocused else { return }
            TVFocusDiagnostics.value("request", "LiveTV", "afterTeardownExecuted", handoff)
            switch handoff {
            case .target(let target):
                focusedControl = target
            case .channelEntry:
                // Results can land before this turn: then the channels are already showing.
                if showsChannelLoading {
                    focusedControl = .placeholder
                } else if let first = visibleMatches.first {
                    focusedControl = .channel(first.id)
                } else {
                    focusedControl = .section(navigation.section)
                }
            }
        }
    }

    // MARK: Category entry handoff

    /// Opening a category: its loading placeholder holds focus until the results land. The
    /// placeholder then stays in the tree, zero-sized and invisible, as the focus anchor while the
    /// channel grid mounts, and focus moves from it to the first channel in an ordinary move. The
    /// placeholder is removed only after focus has left it. Removing the focused placeholder first
    /// (the old order) made the engine repair focus onto a toolbar chip at the same instant as the
    /// app's own claim, and the repair won intermittently (hosted runs 44872081993, 44923768989
    /// and 44929375392).
    private var channelEntryHoldsAnchor: Bool { pendingChannelEntry && channelResultsLanded }

    private func endChannelEntry() {
        pendingChannelEntry = false
        channelResultsLanded = false
    }

    /// The first channel's card has mounted, so a focus move to it has a target.
    private func channelCardMounted(_ id: String) {
        guard channelEntryHoldsAnchor, id == visibleMatches.first?.id else { return }
        guard focusedControl == nil || focusedControl == .placeholder else { endChannelEntry(); return }
        DispatchQueue.main.async {
            guard channelEntryHoldsAnchor, focusedControl == nil || focusedControl == .placeholder,
                  visibleMatches.first?.id == id else { return }
            TVFocusDiagnostics.value("request", "LiveTV", "channelEntryHandoff", id)
            focusedControl = .channel(id)
        }
    }

    private func channelEntryFocusChanged(_ target: FocusTarget?) {
        guard channelEntryHoldsAnchor, let target else { return }
        // Focus reached a channel (done), or the user moved to the toolbar (leave them there).
        if case .channel = target { endChannelEntry() } else if target.isControlRow { endChannelEntry() }
    }

    private func claimEntryFocus() {
        guard !isTopMenuFocused else { return }
        Task { @MainActor in
            await Task.yield()
            guard !isTopMenuFocused else { return }
            TVFocusDiagnostics.value("request", "LiveTV", "entryAfterYield", FocusTarget.section(navigation.section))
            focusedControl = usesIntegratedGuide ? (guideState.isInGuide ? .guideGrid : contentEntryTarget)
                : .section(navigation.section)
        }
    }

    private func restoreAfterCover() {
        guard !isTopMenuFocused, let target = focusBeforeCover else { return }
        if usesIntegratedGuide {
            focusedControl = guideState.isInGuide && showsGuideHome ? .guideGrid : contentEntryTarget
            return
        }
        TVFocusDiagnostics.value("request", "LiveTV", "restoreAfterCover", target)
        focusedControl = Self.restorationTarget(target,
                                                channelIDs: Set(visibleMatches.map(\.id)),
                                                categories: Set(visibleCategories),
                                                section: navigation.section)
    }

    static func restorationTarget(_ target: FocusTarget, channelIDs: Set<String>,
                                  categories: Set<String>, section: TVLiveTVSection) -> FocusTarget {
        switch target {
        case .channel(let id):
            return channelIDs.contains(id) ? target : .section(section)
        case .category(let id):
            return id == TVLiveTVBrowseFocusPlanner.allChannelsCardID || categories.contains(id)
                ? target : .section(section)
        default:
            return target
        }
    }
}

/// A status page that is itself a focus target, with the Kyro focus ring when
/// focused. The ring must be clearly visible: a faint one read as lost focus.
private struct TVLiveTVStatusPlaceholder<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        TVLiveTVStatusPlaceholderRing { content }
            .focusable()
            .focusEffectDisabled()
            .accessibilityElement(children: .combine)
    }
}

/// Reads focus from the `.focusable()` it sits inside.
private struct TVLiveTVStatusPlaceholderRing<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        content
            .padding(24)
            .overlay {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(TVKyroFocus.ring, lineWidth: TVKyroFocus.ringWidth)
                    .opacity(isFocused ? 1 : 0)
            }
    }
}

/// A channel with its current programme. The face is the channel's own logo: providers send no
/// programme artwork, and Kyro never opens a stream to make a preview.
struct TVLiveTVChannelCard: View {
    let channel: LiveTVChannel
    let target: TVLiveTVBrowseFocus
    let program: LiveTVProgramPair
    let isFavorite: Bool
    let isPlaying: Bool
    let focus: FocusState<TVLiveTVBrowseFocus?>.Binding
    let play: () -> Void
    let toggleFavorite: () -> Void
    let hide: () -> Void
    let showInformation: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Button(action: play) {
                TVLiveTVChannelFace(channel: channel, progress: program.current?.progress())
                    .overlay(alignment: .topLeading) {
                        if isPlaying { TVKyroPlayingBadge().padding(14) }
                    }
                    .overlay(alignment: .topTrailing) {
                        if isFavorite {
                            Image(systemName: "star.fill")
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.85))
                                .padding(16)
                                .accessibilityHidden(true)
                        }
                    }
            }
            .buttonStyle(TVKyroCardFocusStyle(cornerRadius: SiloTheme.cornerRadius))
            .focused(focus, equals: target)
            .accessibilityLabel("Watch \(channel.name)")
            .accessibilityValue([program.current?.title, isFavorite ? "Favorite" : nil].compactMap { $0 }.joined(separator: ", "))
            // A native tvOS context menu owns the long Select press. It does not
            // also dispatch the Button's short-press action, and dismissing it
            // returns to this stable channel ID in the existing lazy grid.
            .contextMenu {
                Button(TVLiveTVChannelMenuAction.watch.title(isFavorite: isFavorite),
                       systemImage: "play.fill", action: play)
                Button(TVLiveTVChannelMenuAction.favorite.title(isFavorite: isFavorite),
                       systemImage: isFavorite ? "star.slash" : "star", action: toggleFavorite)
                Button(TVLiveTVChannelMenuAction.hide.title(isFavorite: isFavorite),
                       systemImage: "eye.slash", action: hide)
                Button(TVLiveTVChannelMenuAction.information.title(isFavorite: isFavorite),
                       systemImage: "info.circle", action: showInformation)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(channel.name)
                    .font(.system(size: 25, weight: .semibold))
                    .foregroundStyle(Color.siloOnSurface)
                    .lineLimit(2)
                if let title = program.current?.title {
                    Text(title)
                        .font(.system(size: 23))
                        .foregroundStyle(KyroTheme.textSecondary)
                        .lineLimit(1)
                }
            }
            .multilineTextAlignment(.leading)
        }
    }
}

struct TVLiveTVGuideView: View {
    @Bindable var service: LiveTVService
    let profileID: String?
    let initialCategory: String?
    @Environment(\.dismiss) private var dismiss
    /// The timeline's anchor. Its scale comes from the viewport (`TVLiveTVGuideLayout.Metrics`).
    @State private var timelineAnchor = Date.now
    @State private var visibility = TVLiveTVVisibilityStore.shared
    @State private var policy = TVLiveTVVisibilityPolicy(snapshot: .init(), catalog: [])
    @State private var category: String?
    @State private var didSeedCategory = false
    @State private var favoritesOnly = false
    @State private var rows: [LiveTVChannel] = []
    @State private var rowIDs: [String] = []
    @State private var rowIndices: [String: Int] = [:]
    @State private var detail: TVLiveTVGuideDetail?
    @State private var navigationState = TVLiveTVGuideNavigationState()
    @State private var focusHistory = TVLiveTVGuideFocusHistory()
    @State private var activeListing: TVLiveTVGuideListingSnapshot?
    @State private var entryTarget: TVLiveTVGuideFocus?
    @State private var laidOutRows: Set<String> = []
    @Namespace private var headerScope
    @Namespace private var gridScope
    @FocusState private var focus: TVLiveTVGuideFocus?

    private var scope: TVLiveTVVisibilityScope? {
        guard let providerID = service.selectedProviderID else { return nil }
        return TVLiveTVVisibilityScope(profileID: profileID ?? "local", providerID: providerID)
    }
    private var hidden: TVLiveTVVisibilitySnapshot { visibility.snapshot(for: scope) }

    private func timeline(_ metrics: TVLiveTVGuideLayout.Metrics) -> LiveTVGuideTimeline {
        Self.timeline(anchor: timelineAnchor, pointsPerMinute: metrics.pointsPerMinute)
    }

    static func timeline(anchor: Date, pointsPerMinute: CGFloat) -> LiveTVGuideTimeline {
        LiveTVGuideTimeline(now: anchor, timeZone: .current, lookBack: 30 * 60,
                            lookAhead: 6 * 60 * 60, pointsPerMinute: pointsPerMinute)
    }

    /// Listings are looked up by time, independent of the viewport's scale.
    private var guideInterval: DateInterval {
        Self.timeline(anchor: timelineAnchor, pointsPerMinute: 1).interval
    }

    var body: some View {
        // The reader takes the cover's safe-area size and is never resized by its content, so the
        // metrics cannot feed back on themselves (the Build 97 regression).
        //
        // Build 99: the reader also extends through the bottom safe area, so the grid's scroll view
        // runs to the screen edge. `bottomOverscan` gives that band back as the grid's bottom
        // content margin, so the last row rests inside the safe area instead of being clipped
        // 72 pt above the edge. Width and the timeline scale are unchanged.
        GeometryReader { proxy in
            let metrics = TVLiveTVGuideLayout.Metrics(
                viewport: proxy.size,
                bottomOverscan: max(proxy.safeAreaInsets.bottom, TVScreenLayout.overscan.bottom))
            ScrollViewReader { scrollProxy in
                VStack(alignment: .leading, spacing: TVLiveTVGuideLayout.rowSpacing) {
                    guideHeader
                    guideGrid(metrics)
                }
                .onChange(of: rowIDs) { _, _ in
                    revealEntryRow(scrollProxy, onlyIfNotLaidOut: false)
                }
                // The entry target is computed by the rows' tasks, often after
                // `rowIDs` changed; reveal it then too, so the remembered
                // channel's lazy row is mounted before the user presses Down.
                .onChange(of: entryTarget?.channelID) { _, _ in
                    revealEntryRow(scrollProxy, onlyIfNotLaidOut: true)
                }
            }
            .padding(.horizontal, metrics.horizontalInset)
            .padding(.top, metrics.verticalInset)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
        .ignoresSafeArea(.container, edges: .bottom)
        .background(TVKyroAmbientBackdrop().ignoresSafeArea())
        .defaultFocus($focus, focusHistory.isInGrid ? focusHistory.grid : focusHistory.header)
        .tvObserveFocus("Guide", value: focus)
        .onChange(of: entryTarget, initial: true) { _, value in TVFocusDiagnostics.value("preference", "Guide", "gridEntryTarget", value) }
        .onChange(of: category) { _, value in TVFocusDiagnostics.value("state", "Guide", "category", value) }
        .onChange(of: favoritesOnly) { _, value in TVFocusDiagnostics.value("state", "Guide", "favorites", value) }
        .modifier(LiveTVChannelCover(service: service, presenter: .guide, isEnabled: true,
                                     channelFilter: policy.isVisible))
        .onAppear {
            service.presentation.surfaceAppeared(.guide)
            if let last = TVLiveTVGuideMemory.lastChannelID { navigationState.focus(channelID: last) }
            if !didSeedCategory {
                category = initialCategory
                didSeedCategory = true
            }
            rebuildRows()
        }
        .onDisappear { service.presentation.surfaceDisappeared(.guide) }
        .onChange(of: category) { rebuildRows() }
        .onChange(of: favoritesOnly) { rebuildRows() }
        .onChange(of: service.favoriteChannelIDs) { if favoritesOnly { rebuildRows() } }
        .onChange(of: service.channelCatalogRevision) { rebuildRows() }
        .onChange(of: visibility.revision) { rebuildRows() }
        .onChange(of: focus) { _, newFocus in
            focusHistory.observe(newFocus)
            if let id = newFocus?.channelID {
                if activeListing?.channelID != id,
                   let index = rowIndices[id] {
                    activeListing = TVLiveTVGuideListingSnapshot(
                        channelID: id,
                        programs: service.guidePrograms(for: rows[index], overlapping: guideInterval))
                }
                navigationState.focus(channelID: id)
                TVLiveTVGuideMemory.lastChannelID = id
            } else if newFocus != nil {
                activeListing = nil
                prepareEntryTarget()
            }
        }
        .onExitCommand {
            TVFocusDiagnostics.record("handler", "Guide", "back")
            if focusHistory.returnToHeader() {
                TVFocusDiagnostics.value("request", "Guide", "returnToHeader", focusHistory.header)
                focus = focusHistory.header
            } else {
                dismiss()
            }
        }
        .sheet(item: $detail) { detail in
            TVLiveTVProgramDetail(detail: detail) {
                service.choose(detail.channel, from: .guide)
                self.detail = nil
            }
        }
    }

    // MARK: Header

    private var guideHeader: some View {
        TVLiveTVGuideToolbar(
            categoryTitle: category,
            categories: hidden.visibleCategories(service.categories),
            favoritesOnly: favoritesOnly,
            focus: $focus,
            onBack: { dismiss() },
            onSelectCategory: { category = $0 },
            onToggleFavorites: { favoritesOnly.toggle() },
            onRefresh: {
                guard !service.isLoading, !service.isGuideLoading else { return }
                Task { await service.refreshSelectedProvider() }
            }
        )
        .defaultFocus($focus, focusHistory.header, priority: .userInitiated)
        .focusScope(headerScope)
        .focusSection()
    }

    // MARK: Grid

    private func guideGrid(_ metrics: TVLiveTVGuideLayout.Metrics) -> some View {
        let guideTimeline = timeline(metrics)
        return TVLiveTVGuideGrid(metrics: metrics, timeline: guideTimeline, rows: rows) { channel in
            TVLiveTVGuideRow(
                channel: channel,
                programs: programs(for: channel),
                metrics: metrics,
                timeline: guideTimeline,
                isPlaying: service.playerSession.activeChannelID == channel.id,
                focus: $focus,
                onWatch: { service.choose(channel, from: .guide) },
                onProgram: { detail = TVLiveTVGuideDetail(channel: channel, program: $0) }
            )
            .id(channel.id)
            .onGeometryChange(for: Bool.self) { $0.size.height > 0 } action: { laidOut in
                if laidOut { laidOutRows.insert(channel.id) }
                else { laidOutRows.remove(channel.id) }
            }
            .onDisappear { laidOutRows.remove(channel.id) }
            .task {
                await service.refreshShortEPG(for: channel)
                prepareEntryTarget()
            }
        }
        // Never let geometry choose an arbitrary cell: entry is always a named
        // channel tile. While the preferred row is still being laid out, the
        // first laid-out row stands in, so an early Down is never dropped.
        .disabled(!focusHistory.allowsGridEntry(entryTarget, rowIDs: rowIDs, laidOutRows: laidOutRows))
        .defaultFocus($focus, focusHistory.entry(entryTarget, rowIDs: rowIDs, laidOutRows: laidOutRows),
                      priority: .userInitiated)
        .focusScope(gridScope)
        .focusSection()
        .overlay {
            if rows.isEmpty {
                ContentUnavailableView(
                    favoritesOnly ? "No Favorite Channels" : "No Guide Channels",
                    systemImage: favoritesOnly ? "star.slash" : "calendar.badge.exclamationmark",
                    description: Text("Choose another filter or refresh the provider.")
                )
            }
        }
    }

    private func programs(for channel: LiveTVChannel) -> [EPGProgram] {
        activeListing?.programs(for: channel.id) {
            service.guidePrograms(for: channel, overlapping: guideInterval)
        } ?? service.guidePrograms(for: channel, overlapping: guideInterval)
    }

    // MARK: Focus

    /// Initial/filter layout only. Never scroll on a focus move: Up must
    /// preserve the timeline's horizontal position.
    private func revealEntryRow(_ scrollProxy: ScrollViewProxy, onlyIfNotLaidOut: Bool) {
        guard !focusHistory.isInGrid, let channelID = entryTarget?.channelID else { return }
        if onlyIfNotLaidOut, laidOutRows.contains(channelID) { return }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            scrollProxy.scrollTo(channelID, anchor: .topLeading)
        }
    }

    /// Prepare the native grid region's preference while the toolbar owns focus.
    /// No direction handlers or focus writes: the engine chooses it on entry.
    private func prepareEntryTarget() {
        guard !focusHistory.isInGrid else { return }
        entryTarget = TVLiveTVGuideFocusPlanner.entryTarget(
            rowIDs: rowIDs, remembered: navigationState.focusedChannelID)
    }

    /// Filters and catalog updates rebuild the rows without moving focus. Focus moves only when it
    /// sat on a row that is gone, and then to the filter it came from, never into the grid.
    private func rebuildRows() {
        if let category, hidden.categories.contains(category) { self.category = nil }
        policy = TVLiveTVVisibilityPolicy(snapshot: hidden, catalog: service.channels)
        rows = LiveTVChannelFiltering.filter(
            policy.visibleChannels(service.channels),
            query: "",
            category: category,
            favoritesOnly: favoritesOnly,
            favoriteIDs: service.favoriteChannelIDs
        )
        rowIDs = rows.map(\.id)
        rowIndices = Dictionary(rowIDs.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        navigationState.reconcile(visibleChannelIDs: rowIDs)
        let removedActiveRow = TVLiveTVGuideFocusPlanner.mustRelocate(focusHistory.grid, rowIDs: rowIDs)
        focusHistory.reconcile(rowIDs: rowIDs)
        if removedActiveRow {
            activeListing = nil
            // The sole exceptional write: the focused row was removed, not
            // merely refreshed. Return to the user's originating filter.
            if focus?.channelID != nil {
                TVFocusDiagnostics.value("request", "Guide", "removedRowToHeader", focusHistory.header)
                focus = focusHistory.header
            }
        }
        prepareEntryTarget()
    }
}

/// The guide's filter row. Data in, actions out, so the rendered-layout tests draw the real one.
struct TVLiveTVGuideToolbar: View {
    let categoryTitle: String?
    let categories: [String]
    let favoritesOnly: Bool
    let focus: FocusState<TVLiveTVGuideFocus?>.Binding
    let onBack: () -> Void
    let onSelectCategory: (String?) -> Void
    let onToggleFavorites: () -> Void
    let onRefresh: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onBack) { Label("Back", systemImage: "chevron.left") }
                .buttonStyle(TVKyroChipStyle())
                .focused(focus, equals: .back)
            Text("TV Guide").font(.system(size: 40, weight: .bold))
            Spacer()
            Menu {
                Button("All Categories") { onSelectCategory(nil) }
                ForEach(categories, id: \.self) { value in
                    Button(value) { onSelectCategory(value) }
                }
            } label: {
                Label(categoryTitle ?? "All Categories", systemImage: "line.3.horizontal.decrease.circle")
            }
            .buttonStyle(TVKyroChipStyle(isSelected: categoryTitle != nil))
            .focused(focus, equals: .category)
            Button(action: onToggleFavorites) {
                Label("Favorites", systemImage: favoritesOnly ? "star.fill" : "star")
            }
            .buttonStyle(TVKyroChipStyle(isSelected: favoritesOnly))
            .focused(focus, equals: .favorites)
            Button(action: onRefresh) { Label("Refresh", systemImage: "arrow.clockwise") }
                .buttonStyle(TVKyroChipStyle())
                .focused(focus, equals: .refresh)
        }
    }
}

/// The grid's horizontal scroll position, read only by the timeline header. Keeping it out of the
/// guide's own state means a scroll redraws the header strip, never the rows.
@MainActor @Observable
final class TVLiveTVGuideScrollOffset {
    var x: CGFloat = 0
}

/// Timeline header and program grid in one coordinate system. The rows scroll in both directions
/// in a single lazy scroll view (one focus graph, unchanged from Build 89). The header follows the
/// grid's horizontal offset inside a frame clipped to the guide's content width, so its ticks
/// always sit over the program blocks they label and never run past the viewport.
struct TVLiveTVGuideGrid<Row: View>: View {
    let metrics: TVLiveTVGuideLayout.Metrics
    let timeline: LiveTVGuideTimeline
    let rows: [LiveTVChannel]
    @ViewBuilder let row: (LiveTVChannel) -> Row
    @State private var offset = TVLiveTVGuideScrollOffset()

    var body: some View {
        VStack(alignment: .leading, spacing: TVLiveTVGuideLayout.rowSpacing) {
            TVLiveTVGuideTimelineHeader(metrics: metrics, timeline: timeline, offset: offset)
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: TVLiveTVGuideLayout.rowSpacing) {
                    ForEach(rows) { channel in row(channel) }
                }
            }
            // Only the vertical axis gets a margin: the horizontal origin stays at 0 so the header
            // offset and the program cells keep one coordinate system.
            .contentMargins(.bottom, metrics.gridBottomMargin, for: .scrollContent)
            .frame(width: metrics.contentWidth, alignment: .topLeading)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.x + geometry.contentInsets.leading
            } action: { _, x in
                offset.x = x
            }
        }
        .frame(width: metrics.contentWidth, alignment: .topLeading)
    }
}

struct TVLiveTVGuideTimelineHeader: View {
    let metrics: TVLiveTVGuideLayout.Metrics
    let timeline: LiveTVGuideTimeline
    let offset: TVLiveTVGuideScrollOffset

    var body: some View {
        HStack(spacing: 0) {
            Text("Channel")
                .font(.system(size: 23, weight: .bold))
                .foregroundStyle(Color.siloSecondaryText)
                .padding(.leading, 14)
                .frame(width: metrics.channelWidth, alignment: .leading)
            ForEach(timeline.ticks) { tick in
                Text(tick.date.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: tick.isHour ? 21 : 18, weight: tick.isHour ? .bold : .medium))
                    .foregroundStyle(tick.isHour ? Color.white : Color.siloSecondaryText)
                    .lineLimit(1)
                    .padding(.leading, 8)
                    .frame(width: CGFloat(LiveTVGuideTimeline.slot / 60) * timeline.pointsPerMinute,
                           alignment: .leading)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(Color.white.opacity(tick.isHour ? 0.35 : 0.18)).frame(width: 2, height: 18)
                    }
            }
        }
        .fixedSize()
        // Not focusable, so `.offset` is safe here; focusable rows are placed by layout.
        .offset(x: -offset.x)
        .frame(width: metrics.contentWidth, height: TVLiveTVGuideLayout.timelineHeaderHeight, alignment: .leading)
        .clipped()
        .accessibilityHidden(true)
    }
}

/// One guide row: the channel tile, then its listings positioned on the shared timeline.
struct TVLiveTVGuideRow: View {
    let channel: LiveTVChannel
    let programs: [EPGProgram]
    let metrics: TVLiveTVGuideLayout.Metrics
    let timeline: LiveTVGuideTimeline
    let isPlaying: Bool
    let focus: FocusState<TVLiveTVGuideFocus?>.Binding
    let onWatch: () -> Void
    let onProgram: (EPGProgram) -> Void

    private var rowHeight: CGFloat { metrics.rowHeight }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onWatch) {
                HStack(spacing: 16) {
                    LiveTVChannelLogo(channel: channel, size: CGSize(width: 96, height: 64))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(channel.name).font(.system(size: 26, weight: .semibold)).lineLimit(2)
                        if isPlaying {
                            TVKyroPlayingBadge()
                        } else {
                            Text(channel.category).font(.system(size: 23)).foregroundStyle(Color.siloSecondaryText).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .frame(width: metrics.channelWidth - TVLiveTVGuideLayout.cellGap, height: rowHeight)
                .background(Color.siloSurface, in: RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(TVKyroCardFocusStyle(cornerRadius: 14, ringIsInset: true))
            .focused(focus, equals: .channel(channel.id))
            .frame(width: metrics.channelWidth, alignment: .leading)

            programTimeline
        }
    }

    @ViewBuilder
    private var programTimeline: some View {
        let cells = LiveTVGuideCell.cells(for: programs, in: timeline)
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 14).fill(Color.black.opacity(0.22))
            if cells.isEmpty {
                Button(action: onWatch) {
                    Text("No guide information · Watch channel")
                        .font(.system(size: 23, weight: .medium))
                        .foregroundStyle(Color.siloSecondaryText)
                        .frame(width: min(520, max(0, metrics.programViewportWidth - 36)),
                               height: rowHeight - 8, alignment: .leading)
                        .padding(.horizontal, 18)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(TVKyroCardFocusStyle(cornerRadius: 12, ringIsInset: true))
                .focused(focus, equals: .noGuide(channel.id))
            } else {
                ForEach(cells) { cell in
                    let target = TVLiveTVGuideFocus.program(channelID: channel.id, programID: cell.program.id)
                    Button {
                        if LiveTVGuideAction(cell.program, at: .now) == .tune {
                            onWatch()
                        } else {
                            onProgram(cell.program)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(cell.program.title)
                                .font(.system(size: 24, weight: .semibold))
                                .lineLimit(2)
                            Text("\(cell.program.start.formatted(date: .omitted, time: .shortened))–\(cell.program.end.formatted(date: .omitted, time: .shortened))")
                                .font(.system(size: 23))
                                .foregroundStyle(Color.siloSecondaryText)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 15)
                        .frame(width: TVLiveTVGuideLayout.programCellWidth(cell.width),
                               height: rowHeight - 8, alignment: .leading)
                        .clipped()
                        .background(programColor(cell.program), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(TVKyroCardFocusStyle(cornerRadius: 12, ringIsInset: true))
                    // The first Right from a channel must reach live (or the next upcoming
                    // listing), never an earlier program in the look-back window.
                    .disabled(!TVLiveTVGuideFocusPlanner.canFocusProgram(
                        cell.program, at: .now, isFocused: focus.wrappedValue == target))
                    .focused(focus, equals: target)
                    // Placed by layout, not `.offset`: the focus engine then searches from where
                    // the cell is actually drawn, so Down/Right/Left pick the visible neighbour.
                    .padding(.leading, cell.x)
                }
            }

            TimelineView(.periodic(from: .now, by: 60)) { context in
                if timeline.interval.contains(context.date) {
                    Rectangle()
                        .fill(KyroTheme.live)
                        .frame(width: 3, height: rowHeight)
                        .offset(x: timeline.x(for: context.date))
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(width: timeline.width, height: rowHeight, alignment: .leading)
    }

    private func programColor(_ program: EPGProgram) -> Color {
        switch LiveTVGuideProgramState(program, at: .now) {
        case .past: LiveTVSurface.pastProgram
        case .current: Color(hex: "#333335")
        case .upcoming: LiveTVSurface.upcomingProgram
        }
    }
}

private struct TVLiveTVGuideDetail: Identifiable {
    let channel: LiveTVChannel
    let program: EPGProgram
    var id: String { program.id }
}

private struct TVLiveTVProgramDetail: View {
    let detail: TVLiveTVGuideDetail
    let watch: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text(detail.program.title).font(.system(size: 42, weight: .bold))
            Text(detail.channel.name).font(.system(size: 24, weight: .semibold)).foregroundStyle(KyroTheme.accentInk)
            Text("\(detail.program.start.formatted(date: .omitted, time: .shortened))–\(detail.program.end.formatted(date: .omitted, time: .shortened))")
                .font(.system(size: 23)).foregroundStyle(Color.siloSecondaryText)
            if let summary = detail.program.summary, !summary.isEmpty {
                Text(summary).font(.system(size: 23)).foregroundStyle(Color.siloSecondaryText).lineLimit(8)
            }
            HStack(spacing: 18) {
                Button("Watch Channel", action: watch).buttonStyle(.borderedProminent)
                Button("Close") { dismiss() }.buttonStyle(.bordered)
            }
        }
        .padding(70)
        .frame(minWidth: 900, minHeight: 520, alignment: .topLeading)
        .background(TVKyroAmbientBackdrop())
    }
}
#endif
