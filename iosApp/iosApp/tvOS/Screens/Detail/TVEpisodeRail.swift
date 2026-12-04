#if os(tvOS)
import SwiftUI

/// Horizontal rail of episode cards with native focus, used by full-screen Series pages and the Watch
/// Party picker. The split Series page lists episodes vertically in `TVEpisodeList`.
struct TVEpisodeRail: View {
    let episodes: [EpisodeListItem]
    let onSelect: (String) -> Void
    var onFocusedEpisodeChange: ((String?) -> Void)? = nil
    /// The matching card is highlighted and centered at first appearance.
    var currentContentId: String? = nil
    /// Card width before the poster-size scale.
    var baseCardWidth: CGFloat = 480
    var cardSpacing: CGFloat = 54
    /// Non-zero changes move the rail, and focus if the rail has it, to the target episode.
    var selectionRequest = 0
    var selectionTargetContentId: String? = nil
    var favoriteStates: [String: Bool] = [:]
    var watchlistStates: [String: Bool] = [:]
    var onPlay: ((String) -> Void)? = nil
    var onSetWatched: ((_ contentId: String, _ played: Bool) async -> PersonalStateOutcome)? = nil
    var onSetFavorite: ((_ contentId: String, _ isFavorite: Bool) async -> PersonalStateOutcome)? = nil
    var onSetWatchlist: ((_ contentId: String, _ inWatchlist: Bool) async -> PersonalStateOutcome)? = nil

    @FocusState private var focusedCardId: String?
    /// The rail centers the current card once. Returning from a pushed page re-runs onAppear and
    /// must not scroll away from the focused card.
    @State private var hasCenteredCurrent = false
    /// Re-entering the rail returns to the card the viewer last focused.
    @State private var lastFocusedCardId: String?
    @State private var uiCustomization = UICustomizationPreferences.shared

    private var entryContentId: String? {
        if let lastFocusedCardId, episodes.contains(where: { $0.contentId == lastFocusedCardId }) {
            return lastFocusedCardId
        }
        return currentContentId
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: cardSpacing) {
                    ForEach(episodes) { episode in
                        TVEpisodeCard(
                            episode: episode,
                            isCurrent: currentContentId == episode.contentId,
                            baseCardWidth: baseCardWidth,
                            posterSize: uiCustomization.cardPresentation.posterSize,
                            onSelect: { onSelect(episode.contentId) },
                            onPlay: onPlay,
                            onSetWatched: onSetWatched,
                            initialIsFavorite: favoriteStates[episode.contentId] ?? false,
                            onSetFavorite: onSetFavorite,
                            onSetWatchlist: onSetWatchlist,
                            initialInWatchlist: watchlistStates[episode.contentId] ?? false
                        )
                        .id(episode.contentId)
                        .focused($focusedCardId, equals: episode.contentId)
                    }
                }
                .padding(.vertical, 12)
            }
            .focusSection()
            // Entering the row lands on the last focused card, else the current episode.
            .defaultFocus($focusedCardId, entryContentId, priority: .userInitiated)
            .scrollClipDisabled()
            .onChange(of: focusedCardId) { _, contentId in
                if let contentId { lastFocusedCardId = contentId }
                onFocusedEpisodeChange?(contentId)
            }
            .onChange(of: selectionRequest) { _, request in
                guard request > 0, let target = selectionTargetContentId,
                      episodes.contains(where: { $0.contentId == target }) else { return }
                let hadFocus = focusedCardId != nil
                proxy.scrollTo(target, anchor: .center)
                if hadFocus { DispatchQueue.main.async { focusedCardId = target } }
            }
            .onDisappear {
                onFocusedEpisodeChange?(nil)
            }
            .onAppear {
                guard !hasCenteredCurrent, let id = currentContentId else { return }
                hasCenteredCurrent = true
                // Next tick, so the LazyHStack has made the card first.
                DispatchQueue.main.async {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
        }
    }
}

private extension View {
    @ViewBuilder
    func episodeButtonStyle(isRow: Bool) -> some View {
        if isRow {
            buttonStyle(TVEpisodeRowButtonStyle())
        } else {
            buttonStyle(TVCardFocusButtonStyle())
        }
    }
}

/// The row draws its own white focus fill.
struct TVEpisodeRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.9 : 1)
            .focusEffectDisabled()
    }
}

/// An episode with its context actions, as a card or as a row of the Series page's list.
struct TVEpisodeCard: View {
    let episode: EpisodeListItem
    var isCurrent: Bool = false
    var baseCardWidth: CGFloat = 480
    var posterSize: CardPosterSize = .standard
    let onSelect: () -> Void
    var onPlay: ((String) -> Void)? = nil
    var onSetWatched: ((_ contentId: String, _ played: Bool) async -> PersonalStateOutcome)? = nil
    var initialIsFavorite = false
    var onSetFavorite: ((_ contentId: String, _ isFavorite: Bool) async -> PersonalStateOutcome)? = nil
    var onSetWatchlist: ((_ contentId: String, _ inWatchlist: Bool) async -> PersonalStateOutcome)? = nil

    var initialInWatchlist = false
    var isRow = false

    @State private var actionFeedback = MediaActionFeedback()
    @State private var playedOverride: Bool?
    @State private var favoriteOverride: Bool?
    @State private var watchlistOverride: Bool?

    private var cardWidth: CGFloat { baseCardWidth * posterSize.scale }
    private var stillHeight: CGFloat { cardWidth * 9 / 16 }
    private let stillCornerRadius = SiloTheme.cornerRadius

    var body: some View {
        let button = Button(action: onSelect) {
            if isRow {
                TVEpisodeRowLabel(
                    title: episode.tvRowTitle,
                    overview: EpisodeSpoilerPreferences.shared.settings.hidesOverview(for: watchState)
                        ? nil : episode.overview,
                    status: TVEpisodeRowMetrics.status(
                        position: episode.userData?.positionSeconds, duration: episode.userData?.durationSeconds,
                        isPlayed: isPlayed, runtime: MediaTextFormatting.runtime(minutes: episode.runtime)
                    ),
                    progress: TVEpisodeRowMetrics.progress(
                        position: episode.userData?.positionSeconds, duration: episode.userData?.durationSeconds,
                        isPlayed: isPlayed
                    ),
                    still: AsyncImageView(
                        url: episode.stillUrl ?? "", thumbhash: episode.stillThumbhash,
                        targetSize: TVEpisodeRowMetrics.still, contentMode: .fill,
                        placeholderStyle: .artwork, placeholderSymbol: ArtworkPlaceholderSymbol.television
                    )
                    .episodeSpoilerBlur(hidesStill)
                )
            } else {
                EpisodeCardLabel(
                    episode: episode,
                    isPlayed: isPlayed,
                    hidesStill: hidesStill,
                    isCurrent: isCurrent,
                    cardWidth: cardWidth,
                    stillHeight: stillHeight,
                    stillCornerRadius: stillCornerRadius
                )
            }
        }
        .episodeButtonStyle(isRow: isRow)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityDescription)

        Group {
            if onPlay != nil || onSetWatched != nil || onSetFavorite != nil || onSetWatchlist != nil {
                button.contextMenu { contextActions }
            } else {
                button
            }
        }
        .mediaActionFeedback(actionFeedback)
        .onChange(of: episode.userData?.played) { _, refreshedValue in
            guard let playedOverride, refreshedValue == playedOverride else { return }
            self.playedOverride = nil
        }
        .onChange(of: initialIsFavorite) { _, refreshedValue in
            guard let favoriteOverride, refreshedValue == favoriteOverride else { return }
            self.favoriteOverride = nil
        }
        .onChange(of: initialInWatchlist) { _, refreshedValue in
            guard let watchlistOverride, refreshedValue == watchlistOverride else { return }
            self.watchlistOverride = nil
        }
    }

    private var watchState: EpisodeWatchState {
        EpisodeWatchState(episode.userData, playedOverride: playedOverride)
    }

    private var hidesStill: Bool {
        EpisodeSpoilerPreferences.shared.settings.hidesImage(
            for: watchState, isEpisodeStill: episode.stillIsEpisodeStill
        )
    }

    private var inWatchlist: Bool {
        watchlistOverride ?? initialInWatchlist
    }

    private var isPlayed: Bool {
        playedOverride ?? episode.userData?.played ?? false
    }

    private var isFavorite: Bool {
        favoriteOverride ?? initialIsFavorite
    }

    private var accessibilityDescription: String {
        episodeRailAccessibilityLabel(
            seasonNumber: episode.seasonNumber,
            episodeNumber: episode.episodeNumber,
            title: episode.title,
            metadata: EpisodeCardCaption.railMetadata(for: episode),
            isCurrent: isCurrent,
            isPlayed: isPlayed
        )
    }

    @ViewBuilder
    private var contextActions: some View {
        WatchPartyMenuButton(contentId: episode.contentId, title: episode.title ?? "Episode", type: "episode")
        if let onPlay {
            Button {
                onPlay(episode.contentId)
            } label: {
                // Verbatim so year-numbered seasons don't render as "S2,021".
                Label {
                    Text(verbatim: "Play S\(episode.seasonNumber):E\(episode.episodeNumber)")
                } icon: {
                    Image(systemName: "play.fill")
                }
            }
        }

        MediaStateMenuItems(
            isWatched: isPlayed,
            isFavorite: isFavorite,
            inWatchlist: inWatchlist,
            watchedSubject: "Episode",
            isUpdating: actionFeedback.isUpdating,
            onToggleWatched: onSetWatched.map { update in
                {
                    let value = !isPlayed
                    let previous = playedOverride
                    actionFeedback.perform {
                        playedOverride = value
                        let outcome = await update(episode.contentId, value)
                        if outcome != .applied { playedOverride = previous }
                        return outcome
                    }
                }
            },
            onToggleFavorite: onSetFavorite.map { update in
                {
                    let value = !isFavorite
                    let previous = favoriteOverride
                    actionFeedback.perform {
                        favoriteOverride = value
                        let outcome = await update(episode.contentId, value)
                        if outcome != .applied { favoriteOverride = previous }
                        return outcome
                    }
                }
            },
            onToggleWatchlist: onSetWatchlist.map { update in
                {
                    let value = !inWatchlist
                    let previous = watchlistOverride
                    actionFeedback.perform {
                        watchlistOverride = value
                        let outcome = await update(episode.contentId, value)
                        if outcome != .applied { watchlistOverride = previous }
                        return outcome
                    }
                }
            }
        )
    }
}

private struct EpisodeCardLabel: View {
    let episode: EpisodeListItem
    let isPlayed: Bool
    /// Spoiler protection: blur the still of an episode the profile has not
    /// started.
    var hidesStill = false
    let isCurrent: Bool
    let cardWidth: CGFloat
    let stillHeight: CGFloat
    let stillCornerRadius: CGFloat

    @Environment(\.isFocused) private var isFocused

    var body: some View {
        VStack(alignment: .leading, spacing: TVEpisodeCardCaptionMetrics.gap) {
            still
            VStack(alignment: .leading, spacing: TVEpisodeCardCaptionMetrics.lineSpacing) {
                captionLine(
                    EpisodeCardCaption.railTitle(for: episode),
                    font: .system(size: 25, weight: .semibold),
                    color: titleColor,
                    height: TVEpisodeCardCaptionMetrics.titleHeight
                )
                if let metadata = EpisodeCardCaption.railMetadata(for: episode) {
                    captionLine(
                        metadata,
                        font: .system(size: 23, weight: .medium),
                        color: .siloSecondaryText,
                        height: TVEpisodeCardCaptionMetrics.metadataHeight
                    )
                }
            }
            .animation(.easeOut(duration: SiloTheme.fastDuration), value: isFocused)
        }
        .frame(width: cardWidth, alignment: .leading)
    }

    private func captionLine(_ text: String, font: Font, color: Color, height: CGFloat) -> some View {
        Text(text)
            .font(font)
            .foregroundStyle(color)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(width: cardWidth, height: height, alignment: .topLeading)
            .clipped()
    }

    private var titleColor: Color {
        if isCurrent { return .siloOnSurface }
        return isFocused ? .siloOnSurface : Color.siloOnSurface.opacity(0.92)
    }

    private var still: some View {
        ZStack(alignment: .bottom) {
            Color.siloSurfaceElevated
                .frame(width: cardWidth, height: stillHeight)

            AsyncImageView(
                url: episode.stillUrl ?? "",
                thumbhash: episode.stillThumbhash,
                targetSize: CGSize(width: cardWidth, height: stillHeight),
                contentMode: .fill,
                placeholderStyle: .artwork,
                placeholderSymbol: ArtworkPlaceholderSymbol.television
            )
            .frame(width: cardWidth, height: stillHeight)
            .episodeSpoilerBlur(hidesStill)

            if isPlayed {
                Color.black.opacity(0.35)
                    .frame(width: cardWidth, height: stillHeight)

                VStack {
                    HStack {
                        Spacer()
                        watchedBadge.padding(12)
                    }
                    Spacer()
                }
                .frame(width: cardWidth, height: stillHeight)
            }

            if let progress = progressFraction {
                progressBar(fraction: progress)
            }
        }
        .frame(width: cardWidth, height: stillHeight)
        .clipShape(RoundedRectangle(cornerRadius: stillCornerRadius))
        .tvFocusRing(
            isFocused: isFocused,
            cornerRadius: stillCornerRadius
        )
        .overlay(
            RoundedRectangle(cornerRadius: stillCornerRadius)
                .stroke(
                    Color.white.opacity(isCurrent && !isFocused ? 0.7 : 0),
                    lineWidth: isCurrent && !isFocused ? 2 : 0
                )
        )
    }

    private var watchedBadge: some View {
        ZStack {
            Circle()
                .fill(Color.white)
                .frame(width: 40, height: 40)
                .shadow(color: .black.opacity(0.3), radius: 3)
            Image(systemName: "checkmark")
                .font(.system(size: 18, weight: .bold))
                .foregroundColor(.black)
        }
    }

    private func progressBar(fraction: Double) -> some View {
        ZStack(alignment: .leading) {
            Rectangle()
                .fill(Color.black.opacity(0.6))
            Rectangle()
                .fill(KyroTheme.accent)
                .frame(width: cardWidth * CGFloat(fraction))
        }
        .frame(width: cardWidth, height: 5)
    }

    private var progressFraction: Double? {
        guard let userData = episode.userData,
              let pos = userData.positionSeconds,
              let dur = userData.durationSeconds,
              dur > 0, pos > 0, pos < dur
        else { return nil }
        return pos / dur
    }
}

/// Caption geometry under an episode card's still: the title line, then the air date and runtime.
enum TVEpisodeCardCaptionMetrics {
    static let gap: CGFloat = 18
    static let titleHeight: CGFloat = 34
    static let lineSpacing: CGFloat = 4
    static let metadataHeight: CGFloat = 30

    /// What the Watch Party picker reserves under each still.
    static var plainHeight: CGFloat { gap + titleHeight + lineSpacing + metadataHeight }
}

#endif
