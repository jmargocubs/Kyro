#if os(tvOS)
import SwiftUI

enum TVLiveTVSection: String, CaseIterable, Hashable, Identifiable {
    /// The landing page: what is on now across the viewer's own channels.
    case onNow
    case channels
    case categories
    case favorites

    var id: Self { self }

    var title: String {
        switch self {
        case .onNow: "On Now"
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
    case browse, guide, hide

    var title: String {
        switch self {
        case .browse: "Browse Channels"
        case .guide: "Open TV Guide"
        case .hide: "Hide Category"
        }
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
    /// The last landing card focused: the hero's subject and the target for re-entry with Down.
    @State private var lastLandingTarget: TVLiveTVLandingTarget?
    @State private var categoryCounts: [String: Int] = [:]
    @State private var allChannelsCount = 0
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

    private var visibleCategories: [String] { policy.visibleCategories(service.categories) }
    /// Search runs only over `policy.visibleChannels`, and results from a superseded pass are
    /// dropped, so a hidden channel cannot come back through a cached or in-flight result.
    private var visibleMatches: [LiveTVChannel] { search.matches }

    var body: some View {
        ZStack {
            TVKyroAmbientBackdrop()

            VStack(alignment: .leading, spacing: TVScreenLayout.sectionSpacing) {
                if let progress = service.importProgress, !progress.isOnboarding, !progress.isTerminal {
                    TVCompactLiveRefreshLine(progress: progress)
                }
                controls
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
                TVLiveTVImportView(progress: progress, service: service,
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
        .task(id: service.selectedProviderID) {
            refreshVisibleCatalog()
            await service.prepareSelectedProvider()
            refreshVisibleCatalog()
        }
        .task(id: focusRequest) { claimEntryFocus() }
        .onAppear {
            service.presentation.surfaceAppeared(.list)
            if let saved = TVLiveTVBrowseMemory.restore(for: scope) { navigation = saved }
            rebuildPolicy()
            updateLanding()
            if let category = navigation.selectedCategory, policy.snapshot.categories.contains(category) {
                _ = navigation.back()
            }
            updateSearch()
            updateCategoryCounts()
        }
        .onDisappear {
            TVLiveTVBrowseMemory.save(navigation, for: scope)
            search.cancel()
            if !showsGuide && !showsProviders { service.presentation.surfaceDisappeared(.list) }
        }
        .onChange(of: query) {
            lastContentChannel = nil
            updateSearch()
        }
        .onChange(of: navigation) { old, value in
            TVLiveTVBrowseMemory.save(value, for: scope)
            if old.section != value.section || old.selectedCategory != value.selectedCategory {
                lastContentChannel = nil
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
            navigation = TVLiveTVBrowseMemory.restore(for: scope) ?? .landing
            refreshVisibleCatalog()
        }
        .onChange(of: profileID) {
            navigation = TVLiveTVBrowseMemory.restore(for: scope) ?? .landing
            refreshVisibleCatalog()
        }
        .onChange(of: focusedControl) { _, target in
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
            if case .landing(let landing)? = target { lastLandingTarget = landing }
        }
        .onChange(of: showsGuide) { _, presented in
            if !presented { guideCategory = nil; restoreAfterCover() }
        }
        .onChange(of: showsProviders) { _, presented in
            if !presented { restoreAfterCover() }
        }
    }

    /// The Live TV control row: one native focus section. Its children carry no direction
    /// handlers, so Down, Left and Right are the focus engine's alone.
    private var controls: some View {
        HStack(spacing: 14) {
            ForEach(TVLiveTVSection.allCases) { item in
                Button {
                    endChannelEntry()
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
                TextField("Search channels", text: $query)
                    .textFieldStyle(.plain)
                    .accessibilityLabel("Search channels")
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
        if showsLanding {
            return .landing(remembered: lastLandingTarget.flatMap { landingChannel(for: $0) == nil ? nil : $0 },
                            first: landingRows.first?.firstTarget)
        }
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

    /// Typing a search leaves the landing for the matching channels.
    private var showsLanding: Bool {
        navigation.section == .onNow && !landingRows.isEmpty
            && query.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func landingChannel(for target: TVLiveTVLandingTarget) -> LiveTVChannel? {
        landingRows.first { $0.id == target.rowID }?.channels.first { $0.id == target.channelID }
    }

    private func updateLanding() {
        landingRows = TVLiveTVLandingRow.rows(
            favorites: service.favoriteChannels.filter(policy.isVisible),
            recents: service.recentlyWatchedChannels.filter(policy.isVisible),
            visible: policy.visibleChannels(service.channels)
        )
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
        } else if showsCategoryGrid {
            categoryGrid
        } else {
            channelGrid
        }
    }

    private var categoryGrid: some View {
        ScrollViewReader { proxy in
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
        }
    }

    private func categoryButton(_ title: String, count: Int, category: String?) -> some View {
        Button {
            openCategory(category)
        } label: {
            TVLiveTVCategoryCardLabel(title: title, count: count)
        }
        .buttonStyle(TVKyroCardFocusStyle(cornerRadius: 20))
        .focused($focusedControl, equals: .category(category ?? TVLiveTVBrowseFocusPlanner.allChannelsCardID))
        .id(category ?? TVLiveTVBrowseFocusPlanner.allChannelsCardID)
        // A native tvOS context menu owns the long Select press; a short press still opens the
        // category, and dismissing the menu returns to this card.
        .contextMenu {
            Button(TVLiveTVCategoryMenuAction.browse.title, systemImage: "rectangle.stack") { openCategory(category) }
            Button(TVLiveTVCategoryMenuAction.guide.title, systemImage: "calendar.day.timeline.left") {
                guideCategory = category
                showsGuide = true
            }
            if let category {
                Button(TVLiveTVCategoryMenuAction.hide.title, systemImage: "eye.slash") {
                    hideCategory(category)
                }
            }
        }
    }

    /// The focused category card is about to be removed. Focus moves to the channel region's
    /// loading placeholder (or straight to the first channel if results are already in) once the
    /// card's teardown has committed; see `claimFocusAfterTeardown`.
    private func openCategory(_ category: String?) {
        channelResultsLanded = false
        pendingChannelEntry = true
        lastContentChannel = nil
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
                            }
                        }
                    }
                    .tvEdgeToEdgeScroll(horizontalBleed: TVScreenLayout.pageHorizontalInset)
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
    }

    private func refreshVisibleCatalog() {
        rebuildPolicy()
        updateLanding()
        updateSearch()
        updateCategoryCounts()
    }

    private func updateCategoryCounts() {
        let counts = policy.categoryCounts(service.channels)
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
        updateLanding()
        claimFocusAfterTeardown(.target(landingRows.first.map { .landing($0.firstTarget) } ?? .section(.onNow)))
    }

    private func hideCategory(_ category: String) {
        let next = navigation.hideCategory(category, visibleCategories: visibleCategories)
        visibility.hideCategory(category, in: scope)
        claimFocusAfterTeardown(.target(next.map(FocusTarget.category) ?? .section(.categories)))
    }

    private func updateSearch() {
        search.update(
            channels: policy.visibleChannels(service.channels),
            query: query,
            category: navigation.selectedCategory,
            favoritesOnly: navigation.section == .favorites,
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
            focusedControl = .section(navigation.section)
        }
    }

    private func restoreAfterCover() {
        guard !isTopMenuFocused, let target = focusBeforeCover else { return }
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
                Text(program.current?.title ?? channel.category)
                    .font(.system(size: 23))
                    .foregroundStyle(KyroTheme.textSecondary)
            }
            .lineLimit(1)
        }
    }
}

struct TVLiveTVProviderManagementView: View {
    @Bindable var service: LiveTVService
    let profileID: String?
    @Environment(\.dismiss) private var dismiss
    @State private var localError: String?
    @State private var providerToRemove: LiveTVProvider?
    @State private var showsPhoneSetup = false
    @State private var showsAddProvider = false
    @State private var showsHiddenManagement = false
    @State private var phoneSetupAfterAddSheet = false
    @State private var savedProviderID: UUID?
    @State private var startWatchingAfterPairing = false
    @State private var refresher = TVProviderRefreshCoordinator.shared
    @State private var vod = XtreamVODService.shared
    @FocusState private var focus: TVLiveTVProviderFocus?

    /// Only a first-time setup started from this page takes over the screen.
    private var onboardingProgress: LiveTVImportProgress? {
        guard let progress = service.importProgress, progress.isOnboarding,
              progress.providerID == service.selectedProviderID else { return nil }
        return progress
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                header
                providerList
                // Progress is below the focusable provider rows. Its changing
                // height/content must not move their frames during a refresh.
                TVProviderRefreshPanel(coordinator: refresher, service: service, vod: vod)
            }
            // The cover already sits inside the 80 pt side safe area; Build 98 added 120 pt more
            // (200 pt per side). Keep only the focus room for the rows' lift.
            .padding(.horizontal, TVScreenLayout.focusRoom)
        }
        .tvEdgeToEdgeScroll(topRoom: TVScreenLayout.sectionSpacing)
        .disabled(onboardingProgress != nil)
        .background(TVKyroAmbientBackdrop())
        .overlay {
            if let progress = onboardingProgress {
                TVLiveTVImportView(progress: progress, service: service,
                    onClose: { service.clearFinishedImport(); dismiss() },
                    onManage: { service.clearFinishedImport() })
            }
        }
        // Back/Menu always leaves the screen. While a text field is editing, the system keyboard
        // takes Menu first, so typing (and the nearby-iPhone keyboard) is unaffected.
        .onExitCommand { if onboardingProgress == nil { dismiss() } }
        .onAppear {
            if focus == nil { focus = TVLiveTVProviderFocusPlanner.initialFocus(providerIDs: service.providers.map(\.id)) }
        }
        .onChange(of: service.providers.map(\.id)) { _, ids in
            if let target = TVLiveTVProviderFocusPlanner.relocationIfRemoved(focus, providerIDs: ids) {
                focus = target
            }
        }
        .sheet(isPresented: $showsAddProvider, onDismiss: {
            if phoneSetupAfterAddSheet {
                phoneSetupAfterAddSheet = false
                showsPhoneSetup = true
                return
            }
            let saved = savedProviderID
            savedProviderID = nil
            restoreFocus(TVLiveTVProviderFocusPlanner.afterAddProvider(savedProviderID: saved))
            if let saved { Task { await service.startSetup(providerID: saved) } }
        }) {
            TVAddProviderSheet(service: service,
                onSaved: { id in savedProviderID = id; showsAddProvider = false },
                onCancel: { showsAddProvider = false },
                onPhoneSetup: {
                    phoneSetupAfterAddSheet = true
                    showsAddProvider = false
                })
        }
        .fullScreenCover(isPresented: $showsPhoneSetup, onDismiss: {
            if startWatchingAfterPairing {
                startWatchingAfterPairing = false
                dismiss()
            } else { restoreFocus(.phoneSetup) }
        }) {
            TVLiveTVPairingView(service: service,
                onStartWatching: { startWatchingAfterPairing = true })
        }
        .fullScreenCover(isPresented: $showsHiddenManagement, onDismiss: {
            restoreFocus(.hiddenManagement)
        }) {
            TVLiveTVHiddenManagementView(service: service, profileID: profileID)
        }
        .confirmationDialog(
            "Remove \(providerToRemove?.name ?? "provider")?",
            isPresented: Binding(get: { providerToRemove != nil }, set: { if !$0 { providerToRemove = nil } })
        ) {
            Button("Remove Provider", role: .destructive) {
                guard let provider = providerToRemove else { return }
                providerToRemove = nil
                let remaining = service.providers.map(\.id).filter { $0 != provider.id }
                Task {
                    await service.removeProvider(provider.id)
                    await XtreamVODService.shared.remove(providerID: provider.id)
                }
                restoreFocus(TVLiveTVProviderFocusPlanner.afterRemoval(remainingProviderIDs: remaining))
            }
            Button("Cancel", role: .cancel) {
                if let provider = providerToRemove { restoreFocus(.remove(provider.id)) }
                providerToRemove = nil
            }
        }
    }

    /// The screen's own Back control, directly above the list. A toolbar button in the top-right
    /// corner was the only thing above the content, so Up from the left-aligned controls found
    /// nothing until focus was moved sideways under it.
    private var header: some View {
        HStack(spacing: 24) {
            Button { dismiss() } label: { Label("Live TV", systemImage: "chevron.left") }
                .buttonStyle(TVKyroChipStyle())
                .focused($focus, equals: .back)
            VStack(alignment: .leading, spacing: 4) {
                Text("Live TV Providers").font(.system(size: 46, weight: .bold))
                Text(refreshStatus)
                    .font(.system(size: 23, weight: .medium))
                    .foregroundStyle(Color.siloSecondaryText)
                    .lineLimit(1)
                    .frame(height: 30, alignment: .leading)
                    .accessibilityIdentifier("providers.refreshStatus")
            }
            .frame(width: 510, alignment: .leading)
            Spacer()
            Button { showsPhoneSetup = true } label: {
                Label("Set up with iPhone", systemImage: "iphone.and.arrow.forward")
            }
            .buttonStyle(TVKyroChipStyle())
            .focused($focus, equals: .phoneSetup)
            Button { showsAddProvider = true } label: { Label("Add Provider", systemImage: "plus") }
                .buttonStyle(TVKyroChipStyle(isSelected: true, fontSize: 28, minHeight: 70))
                .focused($focus, equals: .addProvider)
                .accessibilityIdentifier("providers.add")
        }
        .focusSection()
    }

    private var refreshStatus: String {
        switch refresher.phase {
        case .idle: " "
        case .running: "Refreshing provider catalogs…"
        case .finished(_, _, let message): message
        }
    }

    private func restoreFocus(_ target: TVLiveTVProviderFocus) {
        // Called only after a modal dismisses or the user explicitly removes
        // a provider. Do not queue a write that can outlive the user's next move.
        focus = target
    }

    private var providerList: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("Connected Providers").font(.system(size: 34, weight: .bold))
                Spacer()
                Button("Manage Hidden Channels and Categories", systemImage: "eye.slash") {
                    showsHiddenManagement = true
                }
                .buttonStyle(TVKyroChipStyle())
                .focused($focus, equals: .hiddenManagement)
            }
            if service.providers.isEmpty {
                Text("No providers yet. Choose Add Provider, or Set up with iPhone to send one without typing. Credentials are stored in the Apple TV keychain.")
                    .font(.system(size: 28))
                    .foregroundStyle(Color.siloSecondaryText)
            } else {
                ForEach(service.providers) { provider in
                    HStack(spacing: 18) {
                        Button {
                            service.selectProvider(provider.id)
                            if provider.liveEnabled { Task { await service.prepareSelectedProvider() } }
                        } label: {
                            HStack(spacing: 18) {
                                Image(systemName: service.selectedProviderID == provider.id
                                      ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(.white)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(provider.name).font(.system(size: 26, weight: .semibold))
                                    Text(TVProviderSummary.line(for: provider))
                                        .font(.system(size: 23))
                                        .foregroundStyle(Color.siloSecondaryText)
                                }
                                Spacer()
                            }
                            .padding(20)
                            .background(Color.siloSurface, in: RoundedRectangle(cornerRadius: 16))
                        }
                        .buttonStyle(TVKyroCardFocusStyle(cornerRadius: 16))
                        .focused($focus, equals: .provider(provider.id))

                        Button {
                            service.selectProvider(provider.id)
                            startRefresh(provider.id, scope: .all)
                        } label: {
                            Label(refresher.isRunning(providerID: provider.id) ? "Refreshing…" : "Refresh",
                                  systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(TVKyroChipStyle())
                        .frame(width: 230)
                        .focused($focus, equals: .refresh(provider.id))
                        .accessibilityIdentifier("providers.refresh")

                        Button(role: .destructive) { providerToRemove = provider } label: {
                            Label("Remove", systemImage: "trash")
                        }
                        .buttonStyle(TVKyroChipStyle(isDestructive: true))
                        .focused($focus, equals: .remove(provider.id))
                    }
                    if provider.kind == .xtream {
                        TVProviderVODManagementView(provider: provider, service: service,
                            refresher: refresher, onRefresh: { startRefresh(provider.id, scope: $0) })
                    }
                }
            }

            if let message = localError ?? (refresher.isRunning ? nil : service.errorMessage) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(KyroTheme.live)
                    .font(.system(size: 23, weight: .medium))
            }
        }
        .focusSection()
    }

    /// Every manual refresh entry point on this page goes through one coordinator, so a press
    /// always produces visible feedback and never starts a second concurrent refresh.
    private func startRefresh(_ providerID: UUID, scope: TVProviderRefreshScope) {
        localError = nil
        switch refresher.refresh(providerID: providerID, scope: scope, liveTV: service, vod: vod) {
        case .started, .nothingToRefresh: break
        case .alreadyRunning: localError = "A refresh is already in progress. It will finish before another can start."
        }
    }
}

private enum TVAddProviderFocus: Hashable { case type, name, cancel, save, phone }

/// The typed provider form, shown only on request in a sheet so the Providers page leads with
/// connected providers instead of a permanently expanded form.
struct TVAddProviderSheet: View {
    @Bindable var service: LiveTVService
    let onSaved: (UUID) -> Void
    let onCancel: () -> Void
    let onPhoneSetup: () -> Void
    @State private var kind: LiveTVProviderKind = .m3u
    @State private var name = "My Provider"
    @State private var playlistURL = ""
    @State private var xmltvURL = ""
    @State private var serverURL = ""
    @State private var username = ""
    @State private var password = ""
    @State private var formStep = 1
    @State private var contentSelection = IPTVContentSelection.newProvider(for: .m3u)
    @State private var isSubmitting = false
    @State private var localError: String?
    @FocusState private var focus: TVAddProviderFocus?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                HStack(spacing: 24) {
                    Text("Add Provider").font(.system(size: 46, weight: .bold))
                    Spacer()
                    Button { onPhoneSetup() } label: {
                        Label("Set up with iPhone", systemImage: "iphone.and.arrow.forward")
                    }
                    .buttonStyle(TVKyroChipStyle())
                    .focused($focus, equals: .phone)
                    Button("Cancel", action: onCancel)
                        .buttonStyle(TVKyroChipStyle())
                        .focused($focus, equals: .cancel)
                        .accessibilityIdentifier("providers.add.cancel")
                }
                .focusSection()
                addProviderForm
                if let localError {
                    Label(localError, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(KyroTheme.live).font(.system(size: 23, weight: .medium))
                }
            }
            .padding(.horizontal, TVScreenLayout.focusRoom)
        }
        .tvEdgeToEdgeScroll(topRoom: TVScreenLayout.sectionSpacing)
        .background(TVKyroAmbientBackdrop())
        .onAppear { focus = .type }
        .onExitCommand { if formStep == 2 { formStep = 1 } else { onCancel() } }
        .accessibilityIdentifier("providers.add.sheet")
    }

    private var addProviderForm: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text(formStep == 1 ? "Step 1 · Enter Provider Information" : "Step 2 · Choose Content")
                .font(.system(size: 34, weight: .bold))
            if formStep == 1 {
            Picker("Provider Type", selection: $kind) {
                Text("M3U Playlist").tag(LiveTVProviderKind.m3u)
                Text("Xtream Codes").tag(LiveTVProviderKind.xtream)
            }
            .pickerStyle(.segmented)
            .font(.system(size: 30, weight: .semibold))
            .frame(minHeight: 76)
            .focused($focus, equals: .type)
            .accessibilityIdentifier("liveTV.providerType")

            TextField("Provider name", text: $name)
                .modifier(TVLiveTVProviderFieldStyle())
            if kind == .m3u {
                TextField("M3U playlist URL", text: $playlistURL)
                    .modifier(TVLiveTVProviderFieldStyle())
                TextField("XMLTV guide URL (optional)", text: $xmltvURL)
                    .modifier(TVLiveTVProviderFieldStyle())
            } else {
                TextField("Server URL", text: $serverURL)
                    .modifier(TVLiveTVProviderFieldStyle())
                TextField("Username", text: $username)
                    .modifier(TVLiveTVProviderFieldStyle())
                SecureField("Password", text: $password)
                    .modifier(TVLiveTVProviderFieldStyle())
            }

            Text("Kyro stores provider configuration in the device keychain. URLs and credentials are never written into the app bundle.")
                .font(.system(size: 27))
                .foregroundStyle(Color.siloSecondaryText)
            Button("Next · Choose Content") { formStep = 2 }
                .buttonStyle(TVKyroChipStyle(isSelected: true, fontSize: 29, minHeight: 76))
                .disabled(!canSave)
                .focused($focus, equals: .save)
            } else {
                TVIPTVContentSelectionView(selection: $contentSelection, kind: kind)
                HStack(spacing: 24) {
                    Button("Back to Provider Details") { formStep = 1 }
                        .buttonStyle(TVKyroChipStyle())
                    Button("Add Service") { saveProvider() }
                        .buttonStyle(TVKyroChipStyle(isSelected: true, fontSize: 29, minHeight: 76))
                        .disabled(!canSave || !contentSelection.isValid(for: kind) || isSubmitting)
                        .focused($focus, equals: .save)
                }
            }
        }
        .onChange(of: kind) { contentSelection = .newProvider(for: kind) }
        .focusSection()
    }

    private var canSave: Bool {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        switch kind {
        case .m3u:
            return !playlistURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .xtream:
            return !serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !password.isEmpty
        }
    }

    private func saveProvider() {
        guard !isSubmitting, contentSelection.isValid(for: kind), canSave else { return }
        isSubmitting = true
        do {
            let id: UUID
            switch kind {
            case .m3u:
                id = try service.saveConfiguration(name: name, playlistURL: playlistURL, xmltvURL: xmltvURL,
                                                   selection: contentSelection)
            case .xtream:
                id = try service.saveXtreamConfiguration(
                    name: name, serverURL: serverURL, username: username, password: password,
                    selection: contentSelection
                )
            }
            localError = nil
            password = ""
            isSubmitting = false
            // The Providers page starts first-time setup once the sheet has dismissed, then
            // lands focus on the new provider's row.
            onSaved(id)
        } catch {
            isSubmitting = false
            localError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

struct TVIPTVContentSelectionView: View {
    @Binding var selection: IPTVContentSelection
    let kind: LiveTVProviderKind

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Choose what you’d like to import from this service. You can change these options later.")
                .font(.system(size: 28)).foregroundStyle(Color.siloSecondaryText)
            HStack(spacing: 22) {
                card("Live TV", detail: "Live channels and TV Guide", symbol: "tv",
                     selected: selection.liveTV, available: true) {
                    selection.liveTV.toggle()
                }
                card("Movies", detail: kind == .xtream ? "On-demand movies" : "Unavailable for M3U playlists",
                     symbol: "film", selected: selection.movies, available: kind == .xtream) {
                    selection.movies.toggle()
                }
                card("Series", detail: kind == .xtream ? "Shows, seasons, and episodes" : "Unavailable for M3U playlists",
                     symbol: "tv.and.hifispeaker.fill", selected: selection.series, available: kind == .xtream) {
                    selection.series.toggle()
                }
            }
            if !selection.isValid(for: kind) {
                Text("Select at least one available content type to add this service.")
                    .font(.system(size: 24, weight: .semibold)).foregroundStyle(KyroTheme.live)
            }
        }
        .focusSection()
    }

    private func card(_ title: String, detail: String, symbol: String,
                      selected: Bool, available: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 17) {
                HStack {
                    Image(systemName: symbol).font(.system(size: 36))
                    Spacer()
                    Image(systemName: selected ? "checkmark.square.fill" : "square")
                        .font(.system(size: 38)).foregroundStyle(selected ? Color.white : Color.siloSecondaryText)
                }
                Text(title).font(.system(size: 30, weight: .bold))
                Text(detail).font(.system(size: 23)).foregroundStyle(Color.siloSecondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(26)
            .frame(maxWidth: .infinity, minHeight: 185, alignment: .leading)
            .background(Color.siloSurface, in: RoundedRectangle(cornerRadius: 20))
        }
        .buttonStyle(TVKyroCardFocusStyle(cornerRadius: 20))
        .disabled(!available)
        .accessibilityLabel("\(title), \(available ? (selected ? "selected" : "not selected") : "unavailable")")
    }
}

private struct TVProviderVODManagementView: View {
    let provider: LiveTVProvider
    @Bindable var service: LiveTVService
    let refresher: TVProviderRefreshCoordinator
    let onRefresh: (TVProviderRefreshScope) -> Void
    @State private var vod = XtreamVODService.shared
    @State private var movieCount = 0
    @State private var seriesCount = 0
    @State private var draftSelection = IPTVContentSelection.legacyLiveOnly

    private var currentProgress: XtreamVODImportProgress? {
        vod.progress?.providerID == provider.id ? vod.progress : nil
    }

    private var capability: String {
        guard provider.vodEnabled else { return "Movies and series are off" }
        guard let progress = currentProgress else {
            return vod.refreshedAt(providerID: provider.id) == nil ? "Not loaded yet" : "Ready"
        }
        switch progress.stage {
        case .ready: return movieCount + seriesCount > 0 ? "Ready" : "The provider has no movies or series"
        case .failed:
            if progress.failure == .unsupported { return "This provider does not offer movies or series" }
            if progress.failure == .authentication { return "The provider rejected the sign-in" }
            return "Failed: \(progress.message ?? "check connection and retry")"
        case .cancelled: return "Cancelled"
        default: return "Loading movies and series…"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text("What to import from \(provider.name)")
                .font(.system(size: 29, weight: .bold))
            Text(statusLine).foregroundStyle(KyroTheme.textSecondary)
            HStack(spacing: 18) {
                contentToggle("Live TV", count: provider.channelCount, isOn: draftSelection.liveTV) {
                    draftSelection.liveTV.toggle()
                }
                .disabled(draftSelection.liveTV && !draftSelection.movies && !draftSelection.series)
                contentToggle("Movies", count: movieCount, isOn: draftSelection.movies) {
                    draftSelection.movies.toggle()
                }
                .disabled(provider.kind != .xtream || (draftSelection.movies && !draftSelection.liveTV && !draftSelection.series))
                contentToggle("Series", count: seriesCount, isOn: draftSelection.series) {
                    draftSelection.series.toggle()
                }
                .disabled(provider.kind != .xtream || (draftSelection.series && !draftSelection.liveTV && !draftSelection.movies))
            }
            HStack(spacing: 18) {
                Button("Save and Refresh") {
                    guard !refresher.isRunning else { onRefresh(.all); return }
                    guard service.setContentSelection(draftSelection, for: provider.id) else { return }
                    onRefresh(.all)
                }
                .buttonStyle(TVKyroChipStyle(isSelected: true))
                .disabled(!draftSelection.isValid(for: provider.kind))
                // Stays focusable when Movies and Series are off so a press explains what to enable.
                Button(refresher.isRunning(providerID: provider.id) ? "Refreshing…" : "Refresh Movies & Series") {
                    onRefresh(.vodOnly)
                }
                .buttonStyle(TVKyroChipStyle())
                .accessibilityIdentifier("providers.refreshVOD")
                Button("Clear Movies & Series") {
                    guard vod.activeProviderID != provider.id else { return }
                    Task { await vod.clearCache(providerID: provider.id); await loadCounts() }
                }
                    .buttonStyle(TVKyroChipStyle(isDestructive: true))
            }
            Text("Changes take effect when you choose Save and Refresh.")
                .foregroundStyle(Color.siloSecondaryText)
        }
        .font(.system(size: 23))
        .padding(30)
        .background(Color.siloSurface.opacity(0.75), in: RoundedRectangle(cornerRadius: 20))
        .task(id: vod.revision) { await loadCounts() }
        .onAppear { draftSelection = provider.contentSelection }
        .focusSection()
    }

    private var statusLine: String {
        guard let refreshed = vod.refreshedAt(providerID: provider.id) else { return capability }
        return "\(capability) · Updated \(refreshed.formatted(.relative(presentation: .named)))"
    }

    private func contentToggle(_ title: String, count: Int, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(count > 0 ? "\(title) · \(count.formatted())" : title,
                  systemImage: isOn ? "checkmark.circle.fill" : "circle")
        }
        .buttonStyle(TVKyroChipStyle(isSelected: isOn))
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }

    private func loadCounts() async {
        movieCount = await vod.count(providerID: provider.id, kind: .movie)
        seriesCount = await vod.count(providerID: provider.id, kind: .series)
    }
}

private struct TVLiveTVProviderFieldStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(.system(size: 30))
            .padding(.horizontal, 24)
            .frame(minHeight: 72)
            .background(Color.siloSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Stable, full-screen setup surface shared by typed and phone-paired providers.
/// Only source-record stages use a determinate bar; no overall percentage is invented.
enum TVProviderSetupState {
    static func isComplete(live: LiveTVImportStage, vodEnabled: Bool,
                           vod: XtreamVODImportStage?) -> Bool {
        isComplete(live: live, liveSelected: true, vodEnabled: vodEnabled, vod: vod)
    }

    static func isComplete(live: LiveTVImportStage, liveSelected: Bool, vodEnabled: Bool,
                           vod: XtreamVODImportStage?) -> Bool {
        guard !liveSelected || live == .ready || live == .failed || live == .cancelled else { return false }
        guard vodEnabled else { return true }
        return vod == .ready || vod == .failed || vod == .cancelled
    }
}

struct TVLiveTVImportView: View {
    let progress: LiveTVImportProgress
    @Bindable var service: LiveTVService
    let onClose: () -> Void
    let onManage: () -> Void
    @State private var vod = XtreamVODService.shared
    @State private var vodAttempted = false
    @State private var vodBlocked = false
    @State private var browseKind: XtreamVODKind?
    @State private var cachedMovieCount = 0
    @State private var cachedSeriesCount = 0
    @FocusState private var actionFocus: CompletionAction?
    private enum CompletionAction: Hashable { case start, movie, series, manage }

    private var provider: LiveTVProvider? { service.providers.first { $0.id == progress.providerID } }
    private var liveSelected: Bool { provider?.liveEnabled == true }
    private var vodEnabled: Bool { provider?.kind == .xtream && provider?.vodEnabled == true }
    private var vodProgress: XtreamVODImportProgress? {
        guard vodAttempted, vod.progress?.providerID == progress.providerID else { return nil }
        return vod.progress
    }
    private var complete: Bool {
        TVProviderSetupState.isComplete(live: progress.stage, liveSelected: liveSelected,
                                        vodEnabled: vodEnabled, vod: vodProgress?.stage)
    }
    private var liveFailed: Bool { liveSelected && (progress.stage == .failed || progress.stage == .cancelled) }
    private var vodFailed: Bool { vodProgress?.stage == .failed || vodProgress?.stage == .cancelled }
    private var hasIssues: Bool { liveFailed || vodFailed }

    private var stageTitle: String {
        if progress.isTerminal, vodEnabled, let stage = vodProgress?.stage {
            switch stage {
            case .connecting: return "Looking for movies and series"
            case .downloading(.movie): return "Loading Movies"
            case .importing(.movie): return "Importing Movies"
            case .downloading(.series): return "Loading Series"
            case .importing(.series): return "Importing Series"
            case .ready: return liveFailed ? "Setup finished with issues" : "Setup complete"
            case .failed: return "Movies and series failed to load"
            case .cancelled: return "Movies and series cancelled"
            }
        }
        switch progress.stage {
        case .connecting: return "Connecting to provider"
        case .downloading: return "Downloading channel catalog"
        case .importing: return "Importing Live TV"
        case .categories: return "Preparing channel categories"
        case .guide: return "Preparing TV Guide"
        case .saving: return "Saving and finalizing"
        case .ready: return vodBlocked ? "Another refresh is in progress" : vodEnabled ? "Looking for movies and series" : "Setup complete"
        case .failed: return vodEnabled ? "Looking for movies and series" : "Setup failed"
        case .cancelled: return "Setup cancelled"
        }
    }

    var body: some View {
        ZStack {
            TVKyroAmbientBackdrop()
            VStack(alignment: .leading, spacing: 34) {
                Text(complete ? (preferredAction == .manage ? "Setup needs attention" : hasIssues ? "Ready, with some problems" : "Ready to watch")
                              : "Setting up your provider")
                    .font(.system(size: 60, weight: .bold))
                Text(progress.providerName)
                    .font(.system(size: 32, weight: .semibold)).foregroundStyle(Color.siloSecondaryText)
                HStack(spacing: 18) {
                    Image(systemName: complete && !hasIssues ? "checkmark.circle.fill" : hasIssues ? "exclamationmark.triangle.fill" : "arrow.down.circle")
                        .foregroundStyle(.white)
                    Text(stageTitle).font(.system(size: 36, weight: .bold))
                    if progress.stage == .importing, let fraction = progress.count.fraction {
                        Text("\(Int((fraction * 100).rounded(.down)))%")
                            .font(.system(size: 32, weight: .bold).monospacedDigit())
                    }
                }
                .frame(height: 56)
                Group {
                    if progress.stage == .importing, let fraction = progress.count.fraction {
                        ProgressView(value: fraction)
                    } else if !complete {
                        ProgressView()
                    } else {
                        ProgressView(value: hasIssues ? 0 : 1)
                    }
                }
                .tint(KyroTheme.accent)
                .scaleEffect(x: 1, y: 2.5, anchor: .center)
                .frame(height: 24)
                HStack(spacing: 24) {
                    catalogCard("Live TV", count: liveSelected ? progress.count.accepted : nil,
                                status: liveStatus, detail: liveSelected ? recordLine : "Not selected")
                    catalogCard("Movies", count: displayedVODCount(.movie), status: vodStatus(.movie),
                                detail: vodRecordLine(.movie))
                    catalogCard("Series", count: displayedVODCount(.series), status: vodStatus(.series),
                                detail: vodRecordLine(.series))
                }
                if let message = vodProgress?.message, vodFailed {
                    Text(message).font(.system(size: 25)).foregroundStyle(KyroTheme.live)
                } else if let message = progress.message, liveFailed || complete {
                    Text(message).font(.system(size: 25))
                        .foregroundStyle(message.contains("could not") || liveFailed ? KyroTheme.live : Color.siloSecondaryText)
                } else if progress.count.rejected > 0 {
                    Text(skippedLine).font(.system(size: 23)).foregroundStyle(Color.siloSecondaryText)
                }
                actions
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 100).padding(.top, 64)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .task(id: progress.isTerminal) {
            guard progress.isTerminal, vodEnabled, !vodAttempted else { return }
            guard vod.activeProviderID == nil else { vodBlocked = true; return }
            vodBlocked = false
            vodAttempted = true
            await vod.refresh(providerID: progress.providerID, liveTV: service)
        }
        .task(id: vod.revision) {
            cachedMovieCount = await vod.count(providerID: progress.providerID, kind: .movie)
            cachedSeriesCount = await vod.count(providerID: progress.providerID, kind: .series)
        }
        .fullScreenCover(isPresented: Binding(get: { browseKind != nil }, set: { if !$0 { browseKind = nil } })) {
            if let kind = browseKind, let provider {
                TVXtreamVODView(provider: provider, kind: kind, focusRequest: 0,
                                isTopMenuFocused: false, topInset: TVScreenLayout.sectionSpacing,
                                horizontalInset: 0)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: progress.stage)
        .animation(.easeInOut(duration: 0.25), value: vodProgress?.stage)
        .onChange(of: complete) { if complete { actionFocus = preferredAction } }
        .onChange(of: cachedMovieCount) { if complete { actionFocus = preferredAction } }
        .onChange(of: cachedSeriesCount) { if complete { actionFocus = preferredAction } }
        .onChange(of: progress.stage) {
            if progress.stage == .connecting { vodAttempted = false; vodBlocked = false }
        }
        .accessibilityIdentifier("liveTV.importProgress")
    }

    private var liveStatus: String {
        guard liveSelected else { return "Not Selected" }
        if liveFailed { return "Failed" }
        return progress.stage == .ready ? "Ready" : "Loading"
    }

    private var preferredAction: CompletionAction {
        if liveStatus == "Ready" { return .start }
        if vodAvailable(.movie) { return .movie }
        if vodAvailable(.series) { return .series }
        return .manage
    }

    private func vodAvailable(_ kind: XtreamVODKind) -> Bool {
        guard (kind == .movie ? provider?.vodMoviesEnabled : provider?.vodSeriesEnabled) == true else { return false }
        return vodStatus(kind) == "Ready" || (kind == .movie ? cachedMovieCount : cachedSeriesCount) > 0
    }

    private func displayedVODCount(_ kind: XtreamVODKind) -> Int? {
        guard (kind == .movie ? provider?.vodMoviesEnabled : provider?.vodSeriesEnabled) == true else { return nil }
        if vodStatus(kind) == "Ready" || vodStatus(kind) == "Empty" {
            return kind == .movie ? vodProgress?.movies.accepted : vodProgress?.series.accepted
        }
        let count = kind == .movie ? cachedMovieCount : cachedSeriesCount
        return count > 0 ? count : nil
    }

    private func vodStatus(_ kind: XtreamVODKind) -> String {
        guard provider?.kind == .xtream else { return "Unsupported" }
        guard vodEnabled && (kind == .movie ? provider?.vodMoviesEnabled : provider?.vodSeriesEnabled) == true else { return "Not Selected" }
        guard let state = vodProgress else { return "Waiting" }
        switch kind == .movie ? state.movieResult : state.seriesResult {
        case .notSelected: return "Not Selected"
        case .waiting: return "Waiting"
        case .loading: return "Loading"
        case .ready: return "Ready"
        case .empty: return "Empty"
        case .unsupported: return "Unsupported"
        case .authentication: return "Authentication failed"
        case .failed: return "Failed"
        case .cancelled: return "Cancelled"
        }
    }

    private func vodRecordLine(_ kind: XtreamVODKind) -> String {
        guard (kind == .movie ? provider?.vodMoviesEnabled : provider?.vodSeriesEnabled) == true else { return "Not selected" }
        guard let state = vodProgress else { return vodEnabled ? "Catalog not loaded yet" : "Enable in Live TV Providers" }
        let count = kind == .movie ? state.movies : state.series
        if vodStatus(kind) == "Failed" || vodStatus(kind) == "Unsupported" || vodStatus(kind) == "Authentication failed" {
            let cached = kind == .movie ? cachedMovieCount : cachedSeriesCount
            return cached > 0 ? "Previous catalog retained · \(cached.formatted()) available" : "No catalog imported"
        }
        guard count.total > 0 else { return "\(count.accepted.formatted()) available" }
        if count.overLimit > 0, vodStatus(kind) == "Ready" {
            return "\(count.accepted.formatted()) imported · \(count.overLimit.formatted()) over the on-device limit"
        }
        let percentage = Int(((count.fraction ?? 0) * 100).rounded(.down))
        return "\(count.processed.formatted()) / \(count.total.formatted()) source records · \(percentage)%"
    }

    private func catalogCard(_ title: String, count: Int?, status: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.system(size: 27, weight: .bold))
            Text(count.map { $0.formatted() } ?? "—")
                .font(.system(size: 49, weight: .heavy).monospacedDigit())
            Text(status).font(.system(size: 25, weight: .semibold)).foregroundStyle(.white)
            Text(detail).font(.system(size: 23)).foregroundStyle(Color.siloSecondaryText)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, minHeight: 192, alignment: .leading)
        .padding(24)
        .background(Color.siloSurface.opacity(0.9), in: RoundedRectangle(cornerRadius: 22))
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 20) {
            if complete {
                if liveStatus == "Ready" {
                    Button("Start Watching", action: onClose)
                        .buttonStyle(TVKyroChipStyle(isSelected: true, fontSize: 28, minHeight: 70))
                        .focused($actionFocus, equals: .start)
                }
                if vodAvailable(.movie) {
                    Button("Browse Movies") { browseKind = .movie }
                        .buttonStyle(TVKyroChipStyle(isSelected: liveStatus != "Ready"))
                        .focused($actionFocus, equals: .movie)
                }
                if vodAvailable(.series) {
                    Button("Browse Series") { browseKind = .series }
                        .buttonStyle(TVKyroChipStyle(isSelected: liveStatus != "Ready" && !vodAvailable(.movie)))
                        .focused($actionFocus, equals: .series)
                }
                Button("Manage Provider", action: onManage).buttonStyle(TVKyroChipStyle())
                    .focused($actionFocus, equals: .manage)
                if liveFailed {
                    Button("Retry Live TV") { Task { await service.refresh(providerID: progress.providerID) } }
                        .buttonStyle(TVKyroChipStyle())
                }
                if vodFailed {
                    Button("Retry Movies & Series") { Task { await vod.refresh(providerID: progress.providerID, liveTV: service) } }
                        .buttonStyle(TVKyroChipStyle())
                }
            } else if [.connecting, .downloading, .importing, .categories].contains(progress.stage) {
                Button("Cancel Import") { service.cancelImport() }.buttonStyle(TVKyroChipStyle())
            } else if vodBlocked {
                Button("Retry Movies & Series") {
                    guard vod.activeProviderID == nil else { return }
                    vodBlocked = false
                    vodAttempted = true
                    Task { await vod.refresh(providerID: progress.providerID, liveTV: service) }
                }.buttonStyle(TVKyroChipStyle())
            } else if vodEnabled, progress.isTerminal {
                Button("Cancel Import") { vod.cancel() }.buttonStyle(TVKyroChipStyle())
            }
        }
        .focusSection()
        .onAppear { if complete { actionFocus = preferredAction } }
    }

    private var recordLine: String {
        if let total = progress.count.total {
            let percent = progress.count.fraction.map { " · \(Int(($0 * 100).rounded(.down)))%" } ?? ""
            return "\(progress.count.processed.formatted()) / \(total.formatted()) source records\(percent)"
        }
        return "\(progress.count.processed.formatted()) source records processed"
    }

    private var skippedLine: String {
        var parts: [String] = []
        if progress.count.malformed > 0 { parts.append("\(progress.count.malformed.formatted()) malformed") }
        if progress.count.duplicate > 0 { parts.append("\(progress.count.duplicate.formatted()) duplicate") }
        if progress.count.unsupported > 0 { parts.append("\(progress.count.unsupported.formatted()) unsupported") }
        if progress.count.limited > 0 { parts.append("\(progress.count.limited.formatted()) over limit") }
        return parts.isEmpty ? "\(progress.count.rejected.formatted()) records not imported" : parts.joined(separator: " · ") + " records not imported"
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
        case .current: Color(hex: "#33333B")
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
