#if os(tvOS)
import SwiftUI
import UIKit

/// Series page in the layout the viewer chose (`TVSeriesLayout`). The full-screen page has episodes in
/// a row under the actions, with cast and extras below. The split page has season tabs over a
/// vertical episode list on the right and never scrolls, so Left and Right always cross between its
/// halves. Resting on an episode makes it the one Play and the track menus act on; Select plays it.
struct TVSeriesDetailView: View {
    let detail: ItemDetail
    let isFavorite: Bool
    let inWatchlist: Bool
    /// Whole-series state for More's series entry.
    let isSeriesWatched: Bool
    /// The selected season's state for More's season entry.
    let isSeasonWatched: Bool
    let seasons: [Season]
    let selectedSeason: Season?
    let episodes: [EpisodeListItem]
    let episodeWindow: SeriesEpisodeWindow
    let activeEpisodeContentId: String?
    /// Non-zero changes move the episode row to `activeEpisodeContentId`,
    /// even while the row holds focus.
    var episodeSelectionRequest = 0
    let episodeFavoriteStates: [String: Bool]
    let episodeWatchlistStates: [String: Bool]
    let isLoadingEpisodes: Bool
    let hierarchyError: String?
    let onRetryHierarchy: () async -> Void
    let selectedNextUpFileId: Int?
    let selectedNextUpAudioTrackIndex: Int?
    let selectedNextUpSubtitleTrackIndex: Int?
    let nextUpPlaybackDetail: ItemDetail?
    var nextUpSubtitleOverrideCleared = false
    let trailerEntries: [TrailerRailEntry]
    let onSelectTrailer: (TrailerRailEntry) -> Void
    let supportsTrailerFetch: Bool
    let onFindTrailers: () -> Void
    let trailerFetchStatus: String?
    let isFetchingTrailers: Bool
    let onTrailerStatusShown: () -> Void
    let onSelectSeason: (Season) async -> String?
    let onSetSeasonWatched: (Season, Bool) async -> PersonalStateOutcome
    /// `nil` restores the show overview and its suggested next episode.
    let onActivateEpisode: (_ contentId: String?) -> Void
    let onPlayEpisode: (_ contentId: String, _ fileId: Int?, _ startFromBeginning: Bool) -> Void
    let onSetEpisodeWatched: (_ contentId: String, _ played: Bool) async -> PersonalStateOutcome
    let onSetEpisodeFavorite: (_ contentId: String, _ isFavorite: Bool) async -> PersonalStateOutcome
    let onSetEpisodeWatchlist: (_ contentId: String, _ inWatchlist: Bool) async -> PersonalStateOutcome
    let onSelectNextUpVersion: (Int?) -> Void
    let onSelectNextUpAudioTrack: (Int?) -> Void
    let onSelectNextUpSubtitleTrack: (Int?) -> Void
    let onToggleFavorite: () -> Void
    let onToggleWatchlist: () -> Void
    let onToggleSeriesWatched: () -> Void
    let onToggleSeasonWatched: () -> Void
    let onPersonTap: (String) -> Void
    let onNavigateToItem: (String) -> Void
    /// On-view translation status of the series overview, drawn inside the
    /// synopsis while the show overview is on screen.
    var synopsisStatus: DescriptionTranslationStatus? = nil
    /// True while the selected season's episode descriptions are translating.
    var isTranslatingEpisodes = false
    /// Translate Description in the More menu; nil hides it. A More-menu
    /// item keeps the action reachable without adding a focus stop to the
    /// hero, whose synopsis is deliberately not focusable.
    var onTranslateDescription: (() -> Void)? = nil

    @Namespace private var detailFocusNamespace
    @Namespace private var modeFocusNamespace
    @FocusState private var playFocused: Bool
    @FocusState private var actionRowFocused: Bool
    @FocusState private var focusedModeId: String?
    /// Cast or Extras, when one is open instead of the selected season.
    @State private var supportingPane: SupportingPane?
    @State private var userNavigated = false
    @State private var hierarchyRetryTask: Task<Void, Never>?
    @State private var isUpdatingSeasonWatched = false
    @State private var seasonWatchedUpdateFailed = false
    @State private var seasonWatchedNotice: PersonalStateNotice?
    @State private var modeActivationTask: Task<Void, Never>?
    @State private var modeFocusAppearanceTask: Task<Void, Never>?
    @State private var presentedFocusedModeId: String?
    @State private var hasPositionedModeRow = false
    @State private var seasonSelection = SeriesSeasonSelection()
    @State private var shuffleLauncher = ShuffleLauncher()
    @AppStorage(TVSeriesLayout.storageKey) private var layout = TVSeriesLayout.adaptive
    /// Adaptive: the episode browser is open beside the artwork.
    @State private var isExpanded = false
    /// The episode list takes focus once, when Episodes opens it.
    @State private var wantsEpisodeFocus = false
    /// The description follows the episode row while it has focus.
    @State private var isEpisodeRowFocused = false
    @State private var isBelowHero = false
    @FocusState private var episodesButtonFocused: Bool
    @FocusState private var heroFocused: Bool
    @ObservedObject private var profilePrefsStore = ProfilePrefsStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum SupportingPane: String, CaseIterable {
        case cast, extras
        var id: String { "series-pane-\(rawValue)" }
        var title: String { self == .cast ? "Cast" : "Extras" }
    }

    private static let heroId = "series-hero"
    private static let railCardWidth: CGFloat = 330
    private static let railSpacing: CGFloat = 28
    private static let paneLeading: CGFloat = 820
    /// Room for a focused row's ring and lift before the pane is clipped.
    private static let paneRoom: CGFloat = 30
    private let noSeasonModeId = "series-season-none"

    var body: some View {
        TVDetailPageSurface(backdropURL: detail.backdropUrl) {
            ZStack(alignment: .topLeading) {
                TVSeriesArtwork(url: detail.backdropUrl, thumbhash: detail.backdropThumbhash, isSplit: isSplit)
                    .overlay {
                        Color.black.opacity(isBelowHero && !isSplit ? 0.78 : 0)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: isBelowHero)
                    }
                if isSplit { splitPage.transition(.opacity) } else { widePage.transition(.opacity) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .focusScope(detailFocusNamespace)
            .defaultFocus($playFocused, true, priority: .userInitiated)
            .tvActionPopoverHost()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIFocusSystem.didUpdateNotification)) { notification in
            // Any directional move ends the page-entry claim on Play.
            guard !userNavigated,
                  let context = notification.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey]
                    as? UIFocusUpdateContext,
                  context.previouslyFocusedView != nil, !context.focusHeading.isEmpty else { return }
            userNavigated = true
        }
        .onDisappear {
            userNavigated = true
            hierarchyRetryTask?.cancel()
            hierarchyRetryTask = nil
            modeActivationTask?.cancel()
            modeActivationTask = nil
            modeFocusAppearanceTask?.cancel()
            modeFocusAppearanceTask = nil
            presentedFocusedModeId = nil
            seasonSelection.cancel()
        }
        .alert("Couldn't Update Watched Status", isPresented: $seasonWatchedUpdateFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Please check your connection and try again.")
        }
        .personalStateNoticeAlert($seasonWatchedNotice)
        .shuffleFailureAlert(shuffleLauncher)
    }

    // MARK: - Layouts

    private var isSplit: Bool { layout.showsSplit(isExpanded: isExpanded) }

    private var splitPage: some View {
        ZStack(alignment: .topLeading) {
            summaryColumn
                .frame(width: TVSeriesArtwork.splitWidth, alignment: .leading)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .defaultFocus($playFocused, true, priority: .userInitiated)
                .focusSection()
            browser
                .padding(.leading, Self.paneLeading)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        // Nil leaves Back to the navigation stack, so only an opened browser closes first.
        .onExitCommand(perform: layout == .adaptive ? collapseEpisodes : nil)
    }

    private var widePage: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        summaryColumn
                            .defaultFocus($playFocused, true, priority: .userInitiated)
                        episodeStrip
                    }
                    .frame(maxWidth: .infinity, minHeight: TVScreenLayout.referenceScreen.height, alignment: .bottomLeading)
                    .focused($heroFocused)
                    .id(Self.heroId)
                    VStack(alignment: .leading, spacing: TVDetailLayout.bodySectionSpacing) {
                        if let cast = detail.cast, !cast.isEmpty {
                            VStack(alignment: .leading, spacing: TVDetailLayout.sectionHeaderSpacing) {
                                TVSectionHeader(title: "Cast")
                                TVDetailCastRail(cast: cast, onTap: onPersonTap)
                            }
                        }
                        extras
                    }
                    .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
                    .padding(.top, 20)
                    .padding(.bottom, TVDetailLayout.pageBottomPadding)
                }
            }
            .ignoresSafeArea()
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > 240 } action: { _, isBelow in
                isBelowHero = isBelow
            }
            .detailFocusScroll(proxy: proxy, actionRowFocused: heroFocused, heroId: Self.heroId)
        }
        .onDisappear { isBelowHero = false }
    }

    /// Seasons and their episodes along the bottom of the full-screen page.
    private var episodeStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 18) {
                if layout == .adaptive, !listedEpisodes.isEmpty {
                    Button(action: expandEpisodes) {
                        Label("Episodes", systemImage: "list.bullet")
                    }
                    .buttonStyle(TVKyroActionStyle())
                    .focused($episodesButtonFocused)
                    .accessibilityHint("Opens the full episode list")
                }
                modeRow(panes: [])
            }
            if listedEpisodes.isEmpty {
                episodeStripStatus
            } else {
                TVEpisodeRail(
                    episodes: listedEpisodes,
                    onSelect: quickPlayEpisode,
                    onFocusedEpisodeChange: { contentId in
                        isEpisodeRowFocused = contentId != nil
                        if let contentId { focusEpisode(contentId) }
                    },
                    currentContentId: displayedEpisode?.contentId,
                    baseCardWidth: Self.railCardWidth,
                    cardSpacing: Self.railSpacing,
                    selectionRequest: episodeSelectionRequest,
                    selectionTargetContentId: activeEpisodeContentId,
                    favoriteStates: episodeFavoriteStates,
                    watchlistStates: episodeWatchlistStates,
                    onPlay: quickPlayEpisode,
                    onSetWatched: onSetEpisodeWatched,
                    onSetFavorite: onSetEpisodeFavorite,
                    onSetWatchlist: onSetEpisodeWatchlist
                )
                .id(selectedSeason?.id ?? noSeasonModeId)
            }
        }
        .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
        .padding(.bottom, 44)
    }

    @ViewBuilder
    private var episodeStripStatus: some View {
        if let hierarchyError {
            HStack(spacing: 28) {
                Text(hierarchyError).font(.siloBody)
                Button("Try Again", action: retryHierarchy).buttonStyle(TVKyroActionStyle())
            }
            .frame(height: 200, alignment: .leading)
            .focusSection()
        } else if isLoadingEpisodes || (selectedSeason?.episodeCount ?? 0) > 0 {
            TVEpisodeRailPlaceholder(cardWidth: Self.railCardWidth, spacing: Self.railSpacing)
        } else {
            Text("No episodes available")
                .font(.siloBody)
                .foregroundStyle(KyroTheme.textSecondary)
                .frame(height: 200, alignment: .leading)
        }
    }

    private func expandEpisodes() {
        userNavigated = true
        wantsEpisodeFocus = true
        supportingPane = nil
        isEpisodeRowFocused = false
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.4)) { isExpanded = true }
    }

    private func collapseEpisodes() {
        wantsEpisodeFocus = false
        supportingPane = nil
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.4)) { isExpanded = false }
        // One turn later, after the focused row's teardown has settled (docs/tvos-focus.md).
        DispatchQueue.main.async { episodesButtonFocused = true }
    }

    // MARK: - Summary and actions

    private var summaryColumn: some View {
        VStack(alignment: .leading, spacing: 18) {
            TVDecodedLogoTitle(logoUrl: detail.logoUrl, accessibilityLabel: detail.title,
                               maxWidth: 560, maxHeight: 150) {
                Text(detail.title)
                    .font(.system(size: 66, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
            }
            Text(factsText)
                .font(.system(size: 27))
                .foregroundStyle(KyroTheme.textSecondary)
                .lineLimit(2)
            if isSplit {
                if let overview = detail.overview, !overview.isEmpty {
                    TVHeroSynopsis(overview: overview, status: synopsisStatus)
                }
            } else {
                wideSynopsis
            }
            actionRow.padding(.top, isSplit ? 8 : 0)
            TVPlaybackSelectionSummaryView(summary: playbackSummary)
                .opacity(isLoadingEpisodes || playbackEpisode != nil ? 1 : 0)
            if let trailerFetchStatus {
                TVTrailerStatusPill(message: trailerFetchStatus, isFetching: isFetchingTrailers,
                                    onAutoDismiss: onTrailerStatusShown)
            }
        }
        .padding(.leading, TVScreenLayout.overscan.leading)
        .padding(.trailing, 40)
        .padding(.bottom, isSplit ? TVScreenLayout.overscan.bottom : 22)
    }

    /// Fixed height, so moving along the episodes never moves the actions above them.
    private var wideSynopsis: some View {
        VStack(alignment: .leading, spacing: 6) {
            if isEpisodeRowFocused, let episode = displayedEpisode {
                Text(episode.tvRowTitle).font(.system(size: 29, weight: .semibold)).lineLimit(1)
                if let overview = episode.overview, !overview.isEmpty,
                   !EpisodeSpoilerPreferences.shared.settings.hidesOverview(for: EpisodeWatchState(episode.userData)) {
                    Text(overview)
                        .font(.system(size: 26))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineSpacing(4)
                        .lineLimit(2)
                }
            } else if let overview = detail.overview, !overview.isEmpty {
                TVHeroSynopsis(overview: overview, status: synopsisStatus)
            }
        }
        .frame(maxWidth: 980, alignment: .leading)
        .frame(height: 112, alignment: .topLeading)
    }

    private var factsText: String {
        var parts = TVHeroMetadata.seriesFactsLine(from: detail, seasons: seasons).map { token in
            switch token { case .text(let value): value }
        }
        parts += TVHeroMetadata.seriesSourceTokens(from: detail)
        if let rating = TVHeroMetadata.contentRatingChip(from: detail) { parts.append(rating) }
        return parts.joined(separator: " · ")
    }

    private var playbackSummary: TVPlaybackSelectionSummary {
        TVPlaybackSelectionSummary.make(
            currentVersion: effectiveNextUpVersion,
            selectedVersionFileId: selectedNextUpFileId,
            selectedAudioTrackIndex: selectedNextUpAudioTrackIndex,
            selectedSubtitleTrackIndex: selectedNextUpSubtitleTrackIndex,
            subtitleMode: nextUpSubtitleOverrideCleared ? nil : matchingPlaybackDetail?.effectiveSubtitleMode,
            subtitleSignature: nextUpSubtitleOverrideCleared
                ? nil : matchingPlaybackDetail?.effectiveSubtitleTrackSignature,
            preferredSubtitleLanguage: profilePrefsStore.preferredSubtitleLanguage,
            showForcedSubtitles: matchingPlaybackDetail?.showsForcedSubtitles ?? true
        )
    }

    private var actionRow: some View {
        TVDetailActionRow(
            playTitle: playbackEpisode.map(showPlayTitle(for:)),
            playSubtitle: nil,
            onPlay: {
                userNavigated = true
                guard let episode = playbackEpisode else { return }
                onPlayEpisode(episode.contentId, selectedFileId(for: episode), false)
            },
            onStartOver: playbackEpisode?.userData?.isInProgress == true
                ? {
                    userNavigated = true
                    guard let episode = playbackEpisode else { return }
                    onPlayEpisode(episode.contentId, selectedFileId(for: episode), true)
                }
                : nil,
            inWatchlist: inWatchlist,
            onToggleWatchlist: {
                userNavigated = true
                onToggleWatchlist()
            },
            focusResetKey: detail.contentId,
            initialFocusScope: .page,
            focusNamespace: detailFocusNamespace,
            playFocused: $playFocused,
            rowFocused: $actionRowFocused,
            stabilizesFocusMotion: true,
            primaryButtonWidth: 330,
            isPlaybackLoading: isLoadingEpisodes && playbackEpisode == nil,
            allowsInitialPlayFocus: !userNavigated,
            tracksInitialFocusNavigation: true,
            isStacked: isSplit,
            playbackSelectors: {
                // Keep all three triggers mounted while a newly focused episode's playback detail
                // loads, so nothing beside them moves.
                TVPlaybackActionSelectors(
                    versions: nextUpVersions,
                    currentVersion: effectiveNextUpVersion,
                    selectedVersionFileId: selectedNextUpFileId,
                    selectedAudioTrackIndex: selectedNextUpAudioTrackIndex,
                    selectedSubtitleTrackIndex: selectedNextUpSubtitleTrackIndex,
                    subtitleMode: nextUpSubtitleOverrideCleared
                        ? nil
                        : matchingPlaybackDetail?.effectiveSubtitleMode,
                    subtitleSignature: nextUpSubtitleOverrideCleared
                        ? nil
                        : matchingPlaybackDetail?.effectiveSubtitleTrackSignature,
                    showForcedSubtitles: matchingPlaybackDetail?.showsForcedSubtitles ?? true,
                    preferredSubtitleLanguage: profilePrefsStore.preferredSubtitleLanguage,
                    onSelectVersion: onSelectNextUpVersion,
                    onSelectAudioTrack: onSelectNextUpAudioTrack,
                    onSelectSubtitleTrack: onSelectNextUpSubtitleTrack
                )
            },
            moreMenu: { moreMenu }
        )
    }

    private func showPlayTitle(for episode: EpisodeListItem) -> String {
        let verb = episode.userData?.isInProgress == true ? "Resume" : "Play"
        return "\(verb) S\(episode.seasonNumber):E\(episode.episodeNumber)"
    }

    // MARK: - Right: season tabs and what they open

    private var browser: some View {
        VStack(alignment: .leading, spacing: 14) {
            modeRow(panes: supportingPanes)
            Group {
                switch supportingPane {
                case .cast: castPane
                case .extras: extrasPane
                case nil: episodeBody
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, Self.paneRoom)
            .clipped()
            .padding(.horizontal, -Self.paneRoom)
        }
        .padding(.top, TVScreenLayout.overscan.top)
        .padding(.trailing, TVScreenLayout.overscan.trailing)
    }

    private func modeRow(panes: [SupportingPane]) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(SeriesEpisodeWindow.orderedSeasons(seasons)) { season in
                        TVSeriesModeTab(
                            title: seasonLabel(season),
                            isSelected: selectedModeId == season.id,
                            rendersFocusedAppearance: presentedFocusedModeId == season.id,
                            action: {
                                userNavigated = true
                                activateSeason(season)
                            }
                        )
                        .id(season.id)
                        .focused($focusedModeId, equals: season.id)
                        .contextMenu {
                            Button {
                                setSeasonWatched(season)
                            } label: {
                                Label(
                                    season.userData?.played == true ? "Mark Season Unwatched" : "Mark Season Watched",
                                    systemImage: season.userData?.played == true ? "circle" : "checkmark.circle"
                                )
                            }
                            .disabled(isUpdatingSeasonWatched || season.episodeCount == 0)
                        }
                    }
                    ForEach(panes, id: \.id) { pane in
                        TVSeriesModeTab(
                            title: pane.title,
                            isSelected: selectedModeId == pane.id,
                            rendersFocusedAppearance: presentedFocusedModeId == pane.id,
                            action: {
                                userNavigated = true
                                supportingPane = pane
                            }
                        )
                        .id(pane.id)
                        .focused($focusedModeId, equals: pane.id)
                    }
                }
                .padding(.vertical, 4)
            }
            .scrollClipDisabled()
            .focusScope(modeFocusNamespace)
            .focusSection()
            .defaultFocus(
                $focusedModeId,
                selectedModeId,
                priority: .userInitiated
            )
            .onAppear {
                guard selectedSeason != nil else { return }
                proxy.scrollTo(selectedModeId, anchor: .center)
                hasPositionedModeRow = true
            }
            .onChange(of: selectedModeId) { _, newId in
                // A click activates immediately, before the focus-paint dwell
                // finishes. Promote that one focused tab without allowing an
                // independently cached highlight to survive on the old tab.
                if focusedModeId == newId {
                    modeFocusAppearanceTask?.cancel()
                    modeFocusAppearanceTask = nil
                    presentedFocusedModeId = newId
                }
                guard selectedSeason != nil else { return }
                if hasPositionedModeRow {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: SiloTheme.fastDuration)) {
                        proxy.scrollTo(newId, anchor: .center)
                    }
                } else {
                    proxy.scrollTo(newId, anchor: .center)
                    hasPositionedModeRow = true
                }
            }
            .onChange(of: focusedModeId) { _, focusedId in
                updateModeFocusAppearance(for: focusedId)
                guard let focusedId else {
                    modeActivationTask?.cancel()
                    modeActivationTask = nil
                    return
                }
                scheduleModeActivation(for: focusedId)
            }
        }
    }

    /// Own the row's focus paint in one place so rapid lateral input can show
    /// at most one white pill. The short dwell still filters the sub-frame
    /// focus offer produced by a downward gesture into the episode rail.
    private func updateModeFocusAppearance(for modeId: String?) {
        modeFocusAppearanceTask?.cancel()
        modeFocusAppearanceTask = nil
        presentedFocusedModeId = nil

        guard let modeId else { return }
        if modeId == selectedModeId {
            presentedFocusedModeId = modeId
            return
        }

        modeFocusAppearanceTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(70))
            guard !Task.isCancelled, focusedModeId == modeId else { return }
            presentedFocusedModeId = modeId
            modeFocusAppearanceTask = nil
        }
    }

    private var selectedModeId: String {
        supportingPane?.id ?? selectedSeason?.id ?? noSeasonModeId
    }

    private var supportingPanes: [SupportingPane] {
        SupportingPane.allCases.filter { $0 != .cast || !(detail.cast?.isEmpty ?? true) }
    }

    private func retryHierarchy() {
        userNavigated = true
        hierarchyRetryTask?.cancel()
        hierarchyRetryTask = Task { await onRetryHierarchy() }
    }

    private func setSeasonWatched(_ season: Season) {
        guard !isUpdatingSeasonWatched else { return }
        let played = !(season.userData?.played ?? false)
        isUpdatingSeasonWatched = true
        Task {
            defer { isUpdatingSeasonWatched = false }
            let outcome = await onSetSeasonWatched(season, played)
            // An update requirement uses the shared notice, which names the
            // update instead of asking the viewer to check the connection.
            if outcome == .failed(nil) {
                seasonWatchedUpdateFailed = true
            } else {
                seasonWatchedNotice = PersonalStateNotice(outcome)
            }
        }
    }

    private func activateSeason(_ season: Season) {
        modeActivationTask?.cancel()
        modeActivationTask = nil
        supportingPane = nil
        guard season.id != selectedSeason?.id || episodes.isEmpty else { return }
        onActivateEpisode(nil)
        seasonSelection.select(season, load: onSelectSeason) { contentId in
            onActivateEpisode(contentId)
        }
    }

    /// Season pills behave like tvOS tabs: resting focus activates one without
    /// requiring a second Select press. A short dwell prevents a fast sweep to
    /// Season 4 from loading Seasons 1–3 along the way; clicking remains instant.
    private func scheduleModeActivation(for modeId: String) {
        modeActivationTask?.cancel()
        modeActivationTask = nil
        guard modeId != selectedModeId else { return }

        modeActivationTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(70))
            guard !Task.isCancelled,
                  focusedModeId == modeId else { return }

            if let season = seasons.first(where: { $0.id == modeId }) {
                activateSeason(season)
            } else {
                supportingPane = supportingPanes.first { $0.id == modeId }
            }
        }
    }

    /// The selected season's episodes. Episodes still listed from the previous season are left out
    /// while the new one loads.
    private var listedEpisodes: [EpisodeListItem] {
        guard let selectedSeason else { return episodes }
        return episodes.filter { $0.seasonNumber == selectedSeason.seasonNumber }
    }

    @ViewBuilder
    private var episodeBody: some View {
        if let hierarchyError, listedEpisodes.isEmpty {
            VStack(alignment: .leading, spacing: 24) {
                Text(hierarchyError).font(.siloBody)
                Button("Try Again", action: retryHierarchy).buttonStyle(TVKyroActionStyle())
            }
            .padding(.top, 30)
            .focusSection()
        } else if listedEpisodes.isEmpty, isLoadingEpisodes || (selectedSeason?.episodeCount ?? 0) > 0 {
            TVEpisodeListPlaceholder()
        } else if listedEpisodes.isEmpty {
            Text("No episodes available")
                .font(.siloBody)
                .foregroundStyle(KyroTheme.textSecondary)
                .padding(.top, 30)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if isTranslatingEpisodes {
                    DescriptionTranslationStatusLabel(status: .translating, fontSize: 23)
                }
                TVEpisodeList(
                    episodes: listedEpisodes,
                    currentContentId: displayedEpisode?.contentId,
                    selectionRequest: episodeSelectionRequest,
                    selectionTargetContentId: activeEpisodeContentId,
                    favoriteStates: episodeFavoriteStates,
                    watchlistStates: episodeWatchlistStates,
                    takesFocusOnAppear: wantsEpisodeFocus,
                    onPlay: quickPlayEpisode,
                    onFocus: focusEpisode,
                    onSetWatched: onSetEpisodeWatched,
                    onSetFavorite: onSetEpisodeFavorite,
                    onSetWatchlist: onSetEpisodeWatchlist
                )
                // A season is its own list: its scroll position never carries over.
                .id(selectedSeason?.id ?? noSeasonModeId)
            }
        }
    }

    private func focusEpisode(_ contentId: String) {
        wantsEpisodeFocus = false
        seasonSelection.cancel()
        guard activeEpisodeContentId != contentId else { return }
        onActivateEpisode(contentId)
    }

    private func quickPlayEpisode(_ contentId: String) {
        seasonSelection.cancel()
        onActivateEpisode(contentId)
        let episode = episodeWindow.episodes.first(where: { $0.contentId == contentId })
        onPlayEpisode(
            contentId,
            episode.flatMap { selectedFileId(for: $0) },
            false
        )
    }

    private enum MoreAction: String {
        case shuffleSeason, shuffleSeries, watchParty, favorite, seriesWatched, watched, trailers, translate
    }

    private var canShuffleSeries: Bool {
        ShuffleFeatureStore.shared.supports(.series)
            && ShuffleAvailability.hasEnoughToShuffle(playableCount: seasons.reduce(0) { $0 + $1.episodeCount })
    }

    /// The season on screen, when it has at least two episodes with files.
    private var shuffleSeason: Season? {
        guard let selectedSeason,
              ShuffleFeatureStore.shared.supports(.season), !isLoadingEpisodes else { return nil }
        let playable = episodes.filter {
            $0.seasonNumber == selectedSeason.seasonNumber && !($0.files ?? []).isEmpty
        }
        return ShuffleAvailability.hasEnoughToShuffle(playableCount: playable.count) ? selectedSeason : nil
    }

    @Environment(AppRouter.self) private var partyRouter
    @Environment(\.browseLibraryId) private var partyLibraryId

    private var moreMenu: some View {
        TVCircleMenuButton(
            title: "More",
            accessibilityLabel: "More options",
            stabilizesFocusMotion: true,
            items: {
                var items: [TVActionPopoverItem] = []
                // Shuffle leads: the season's on a season, the series' otherwise.
                if let season = shuffleSeason {
                    items.append(TVActionPopoverItem(
                        id: MoreAction.shuffleSeason.rawValue,
                        title: "Shuffle \(season.downloadDisplayName)",
                        systemImage: "shuffle",
                        isEnabled: !shuffleLauncher.isStarting
                    ))
                }
                if canShuffleSeries {
                    items.append(TVActionPopoverItem(
                        id: MoreAction.shuffleSeries.rawValue,
                        title: "Shuffle Series",
                        systemImage: "shuffle",
                        isEnabled: !shuffleLauncher.isStarting
                    ))
                }
                items.append(TVActionPopoverItem(
                    id: MoreAction.favorite.rawValue,
                    title: isFavorite ? "Remove from Favorites" : "Add to Favorites",
                    systemImage: isFavorite ? "heart.fill" : "heart"
                ))
                items.append(TVActionPopoverItem(
                    id: MoreAction.seriesWatched.rawValue,
                    title: isSeriesWatched ? "Mark Series Unwatched" : "Mark Series Watched",
                    systemImage: isSeriesWatched ? "checkmark.circle.fill" : "checkmark.circle"
                ))
                if selectedSeason != nil {
                    items.append(TVActionPopoverItem(
                        id: MoreAction.watched.rawValue,
                        title: isSeasonWatched ? "Mark Season Unwatched" : "Mark Season Watched",
                        systemImage: isSeasonWatched ? "checkmark.circle.fill" : "checkmark.circle"
                    ))
                }
                if supportsTrailerFetch {
                    items.append(TVActionPopoverItem(
                        id: MoreAction.trailers.rawValue,
                        title: "Find Trailers",
                        systemImage: "film.stack"
                    ))
                }
                if onTranslateDescription != nil {
                    items.append(TVActionPopoverItem(
                        id: MoreAction.translate.rawValue,
                        title: "Translate Description",
                        systemImage: MachineTranslation.symbol
                    ))
                }
                if WatchPartyEntry.isAvailable && displayedEpisode != nil {
                    items.append(TVActionPopoverItem(id: MoreAction.watchParty.rawValue,
                        title: WatchPartyEntry.actionTitle, systemImage: "person.3"))
                }
                return items
            },
            onSelect: { item in
                switch MoreAction(rawValue: item.id) {
                case .shuffleSeason:
                    if let season = shuffleSeason {
                        shuffleLauncher.start(ShuffleScopeRequest(kind: .season, id: season.contentId), router: partyRouter)
                    }
                case .shuffleSeries:
                    shuffleLauncher.start(
                        ShuffleScopeRequest(kind: .series, id: detail.seriesId ?? detail.contentId),
                        router: partyRouter
                    )
                case .watchParty:
                    if let episode = displayedEpisode {
                        WatchPartyEntry.open(contentId: episode.contentId, title: episode.title ?? "Episode", type: "episode",
                            fileId: selectedFileId(for: episode), libraryId: partyLibraryId,
                            preview: WatchPartySelectedItem(previewing: episode, series: detail, seasons: seasons),
                            router: partyRouter)
                    }
                case .favorite: onToggleFavorite()
                case .seriesWatched: onToggleSeriesWatched()
                case .watched: onToggleSeasonWatched()
                case .trailers: onFindTrailers()
                case .translate: onTranslateDescription?()
                case .none: break
                }
            }
        )
    }

    // MARK: - Episode state and version selection

    private var suggestedEpisode: EpisodeListItem? {
        episodes.preferredResumeEpisode()
    }

    private var displayedEpisode: EpisodeListItem? {
        if let activeEpisodeContentId,
           let active = episodeWindow.episodes.first(where: { $0.contentId == activeEpisodeContentId }) {
            return active
        }
        return suggestedEpisode
    }

    private var playbackEpisode: EpisodeListItem? {
        displayedEpisode
    }

    private var matchingPlaybackDetail: ItemDetail? {
        guard let playbackEpisode,
              nextUpPlaybackDetail?.contentId == playbackEpisode.contentId else {
            return nil
        }
        return nextUpPlaybackDetail
    }

    private var nextUpVersions: [FileVersion] {
        matchingPlaybackDetail?.versions ?? []
    }

    private var effectiveNextUpVersion: FileVersion? {
        DetailVersionSelection.displayVersion(
            versions: nextUpVersions,
            selectedFileId: selectedNextUpFileId,
            lastFileId: matchingPlaybackDetail?.userData?.lastFileId,
            preferredQualityId: PlayerSettings.shared.preferredQuality
        )
    }

    private func selectedFileId(for episode: EpisodeListItem) -> Int? {
        // Never carry a file choice from the previously focused episode into
        // a quick Play that arrives before the new playback detail is ready.
        guard matchingPlaybackDetail?.contentId == episode.contentId,
              let selectedNextUpFileId else { return nil }
        return nextUpVersions.contains(where: { $0.fileId == selectedNextUpFileId })
            ? selectedNextUpFileId
            : nil
    }

    private func seasonLabel(_ season: Season) -> String {
        if let title = season.title, !title.isEmpty { return title }
        if season.seasonNumber == 0 { return "Specials" }
        return "Season \(season.seasonNumber)"
    }

    // MARK: - Cast and extras

    private var castPane: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 30, alignment: .top), count: 4),
                      spacing: 40) {
                ForEach((detail.cast ?? []).prefix(40)) { member in
                    TVCastCard(member: member, photoSize: TVDetailCastRail.photoSize, onTap: onPersonTap)
                }
            }
            .padding(.vertical, TVScreenLayout.focusRoom)
            .padding(.bottom, TVScreenLayout.overscan.bottom)
        }
        .scrollClipDisabled()
        .focusSection()
    }

    private var extrasPane: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 44) { extras }
            .padding(.vertical, TVScreenLayout.focusRoom)
            .padding(.bottom, TVScreenLayout.overscan.bottom)
        }
        .scrollClipDisabled()
        .focusSection()
    }

    @ViewBuilder
    private var extras: some View {
        TVTrailersRail(entries: trailerEntries, onSelect: onSelectTrailer, focusScale: 1.0)
        TVSimilarRail(contentId: detail.contentId, title: "More Like This", onSelect: onNavigateToItem)
        VStack(alignment: .leading, spacing: TVDetailLayout.sectionHeaderSpacing) {
            TVSectionHeader(title: "Details")
            TVDetailFactsSection(detail: detail)
        }
    }
}

/// Season tab shared by Series detail and the Watch Party picker. It changes
/// fill and outline on focus without scaling, so neighboring tabs never move.
struct TVSeriesModeTab: View {
    let title: String
    let isSelected: Bool
    let rendersFocusedAppearance: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 29, weight: .semibold))
                .padding(.horizontal, 22)
                .frame(height: 62)
        }
        .buttonStyle(
            TVSeriesModeTabStyle(
                isSelected: isSelected,
                rendersFocusedAppearance: rendersFocusedAppearance
            )
        )
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct TVSeriesModeTabStyle: ButtonStyle {
    let isSelected: Bool
    let rendersFocusedAppearance: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(rendersFocusedAppearance ? TVKyroFocus.focusedInk : (isSelected ? .white : KyroTheme.textSecondary))
            .background(
                Capsule().fill(
                    rendersFocusedAppearance
                        ? Color.white
                        : (isSelected ? Color.white.opacity(0.16) : Color.clear)
                )
            )
            .shadow(
                color: Color.black.opacity(rendersFocusedAppearance ? 0.28 : 0),
                radius: rendersFocusedAppearance ? 10 : 0,
                y: rendersFocusedAppearance ? 4 : 0
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .focusEffectDisabled()
            .animation(
                .easeOut(duration: SiloTheme.fastDuration),
                value: rendersFocusedAppearance
            )
            .animation(.easeOut(duration: SiloTheme.fastDuration), value: isSelected)
    }
}
#endif
