#if os(tvOS)
import SwiftUI

/// One season's episodes as a vertical list. Native focus moves between rows; resting on a row
/// reports it, and Select plays it. Entering from the tabs or the actions lands on the current
/// episode, which the list has already scrolled into view.
struct TVEpisodeList: View {
    let episodes: [EpisodeListItem]
    let currentContentId: String?
    /// Non-zero changes move the list, and focus if the list has it, to the target episode.
    let selectionRequest: Int
    let selectionTargetContentId: String?
    let favoriteStates: [String: Bool]
    let watchlistStates: [String: Bool]
    /// Set when the list opens on request; focus then starts on the current episode.
    var takesFocusOnAppear = false
    let onPlay: (String) -> Void
    let onFocus: (String) -> Void
    let onSetWatched: (_ contentId: String, _ played: Bool) async -> PersonalStateOutcome
    let onSetFavorite: (_ contentId: String, _ isFavorite: Bool) async -> PersonalStateOutcome
    let onSetWatchlist: (_ contentId: String, _ inWatchlist: Bool) async -> PersonalStateOutcome

    @FocusState private var focusedId: String?

    private var entryId: String? {
        Self.entryTarget(current: currentContentId, episodes: episodes.map(\.contentId))
    }

    static func entryTarget(current: String?, episodes: [String]) -> String? {
        if let current, episodes.contains(current) { return current }
        return episodes.first
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 12) {
                    ForEach(episodes) { episode in
                        TVEpisodeCard(
                            episode: episode,
                            onSelect: { onPlay(episode.contentId) },
                            onPlay: onPlay,
                            onSetWatched: onSetWatched,
                            initialIsFavorite: favoriteStates[episode.contentId] ?? false,
                            onSetFavorite: onSetFavorite,
                            onSetWatchlist: onSetWatchlist,
                            initialInWatchlist: watchlistStates[episode.contentId] ?? false,
                            isRow: true
                        )
                        .id(episode.contentId)
                        .focused($focusedId, equals: episode.contentId)
                    }
                }
                .padding(.vertical, TVScreenLayout.focusRoom)
                .padding(.bottom, TVScreenLayout.overscan.bottom)
            }
            .scrollClipDisabled()
            .focusSection()
            .defaultFocus($focusedId, entryId, priority: .userInitiated)
            .onAppear {
                // Next turn, once the lazy rows exist, so entry always finds a mounted target.
                guard let entryId else { return }
                let takesFocus = takesFocusOnAppear
                DispatchQueue.main.async {
                    if entryId != episodes.first?.contentId { proxy.scrollTo(entryId, anchor: .center) }
                    // The row exists one turn after the scroll.
                    if takesFocus { DispatchQueue.main.async { focusedId = entryId } }
                }
            }
            .onChange(of: focusedId) { _, id in
                if let id { onFocus(id) }
            }
            .onChange(of: selectionRequest) { _, request in
                guard request > 0, let target = selectionTargetContentId,
                      episodes.contains(where: { $0.contentId == target }) else { return }
                let hadFocus = focusedId != nil
                proxy.scrollTo(target, anchor: .center)
                if hadFocus { DispatchQueue.main.async { focusedId = target } }
            }
        }
    }
}

/// A row of an episode list. The focused row turns solid white.
struct TVEpisodeRowLabel<Still: View>: View {
    let title: String
    let overview: String?
    let status: String?
    let progress: Double?
    /// Nil when the provider has no episode images; the row then has no empty frame.
    let still: Still?

    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 30) {
            if let still {
                still
                    .frame(width: TVEpisodeRowMetrics.still.width, height: TVEpisodeRowMetrics.still.height)
                    .overlay(alignment: .bottom) {
                        if let progress { TVKyroProgressLine(value: progress).padding(14) }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 20) {
                    Text(title)
                        .font(.system(size: 29, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if let status {
                        Text(status).font(.system(size: 25)).opacity(0.75).fixedSize()
                    }
                }
                if let overview, !overview.isEmpty {
                    Text(overview).font(.system(size: 25)).opacity(0.78).lineLimit(2).lineSpacing(3)
                }
                if still == nil, let progress { TVKyroProgressLine(value: progress).frame(width: 300) }
            }
        }
        .foregroundStyle(isFocused ? TVKyroFocus.focusedInk : .white)
        .padding(still == nil ? 24 : 14)
        .background {
            RoundedRectangle(cornerRadius: SiloTheme.cornerRadius, style: .continuous)
                .fill(isFocused ? .white : .clear)
                .shadow(color: .black.opacity(isFocused ? 0.4 : 0), radius: 22, y: 10)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: TVKyroFocus.duration), value: isFocused)
    }
}

enum TVEpisodeRowMetrics {
    static let still = CGSize(width: 292, height: 164)

    static func progress(position: Double?, duration: Double?, isPlayed: Bool) -> Double? {
        guard !isPlayed, let position, let duration, duration > 0, position > 0, position < duration else { return nil }
        return position / duration
    }

    /// "Watched", what is left, or the runtime when the provider has one.
    static func status(position: Double?, duration: Double?, isPlayed: Bool, runtime: String?) -> String? {
        if isPlayed { return "Watched" }
        if progress(position: position, duration: duration, isPlayed: false) != nil, let position, let duration {
            return "\(max(1, Int((duration - position) / 60))) min left"
        }
        return runtime
    }
}

extension EpisodeListItem {
    var tvRowTitle: String { "\(episodeNumber). \(title ?? "Episode \(episodeNumber)")" }
}

/// Keeps the list's shape while a season loads.
struct TVEpisodeListPlaceholder: View {
    var body: some View {
        VStack(spacing: 12) {
            ForEach(0..<4, id: \.self) { _ in
                HStack(spacing: 30) {
                    RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.10))
                        .frame(width: TVEpisodeRowMetrics.still.width, height: TVEpisodeRowMetrics.still.height)
                    VStack(alignment: .leading, spacing: 16) {
                        RoundedRectangle(cornerRadius: 5).fill(.white.opacity(0.14)).frame(width: 320, height: 24)
                        RoundedRectangle(cornerRadius: 5).fill(.white.opacity(0.08)).frame(width: 520, height: 20)
                    }
                    Spacer(minLength: 0)
                }
                .padding(14)
            }
        }
        .padding(.top, TVScreenLayout.focusRoom)
        .accessibilityElement()
        .accessibilityLabel("Loading episodes")
    }
}
#endif
