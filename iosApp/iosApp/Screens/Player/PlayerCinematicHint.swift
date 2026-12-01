import Foundation

/// Build 163: what the cinematic loading screen shows while a movie or episode prepares, taken
/// from metadata the opening screen already loaded, so the player fetches nothing extra for it.
///
/// Every field is optional except the title; missing artwork falls back to Kyro's own backdrop and
/// the title text.
struct PlayerCinematicHint: Equatable, Sendable {
    /// The item this describes. The loading screen ignores the hint for any other item (a Next Up
    /// load inside the same player).
    let contentId: String
    /// The large title: the movie, or the series an episode belongs to.
    let title: String
    let seasonNumber: Int?
    let episodeNumber: Int?
    /// The episode's own name, shown under the series title.
    let episodeTitle: String?
    let logoURL: String?
    let backdropURL: String?

    var isEpisode: Bool { seasonNumber != nil || episodeNumber != nil }

    /// Picks the presentation for a movie or an episode. An episode leads with its series and uses
    /// the series backdrop before the episode still, which can spoil the episode.
    static func make(contentId: String, isEpisode: Bool, title: String, seriesTitle: String?,
                     seasonNumber: Int?, episodeNumber: Int?, logoURL: String?,
                     backdropURL: String?, seriesBackdropURL: String?) -> PlayerCinematicHint? {
        let title = title.trimmed
        let series = seriesTitle?.trimmed ?? ""
        guard !contentId.isEmpty else { return nil }
        if isEpisode {
            let heading = series.isEmpty ? title : series
            guard !heading.isEmpty else { return nil }
            return PlayerCinematicHint(contentId: contentId, title: heading,
                                       seasonNumber: seasonNumber, episodeNumber: episodeNumber,
                                       episodeTitle: series.isEmpty || title.isEmpty || title == series ? nil : title,
                                       logoURL: logoURL.nonEmpty,
                                       backdropURL: seriesBackdropURL.nonEmpty ?? backdropURL.nonEmpty)
        }
        guard !title.isEmpty else { return nil }
        return PlayerCinematicHint(contentId: contentId, title: title, seasonNumber: nil, episodeNumber: nil,
                                   episodeTitle: nil, logoURL: logoURL.nonEmpty, backdropURL: backdropURL.nonEmpty)
    }

    /// The hint applies only while the player is loading the item it describes.
    func applies(to loadingContentId: String?) -> Bool {
        loadingContentId == nil || loadingContentId == contentId
    }
}

/// What the loading screen draws, from the hint when it applies and the player's own metadata
/// otherwise (deep links, offline copies, Next Up).
struct PlayerCinematicContent: Equatable, Sendable {
    let title: String
    let detail: String?
    let logoURL: String?
    let backdropURL: String?

    /// `episodeTag` formats season and episode in the app's language ("S1 · E2").
    /// `presentedContentId` is the item the player opened on; `loadingContentId` the one loading now.
    static func resolve(hint: PlayerCinematicHint?, presentedContentId: String, loadingContentId: String?,
                        metadataTitle: String, metadataSeries: String?, metadataEpisodeTag: String?,
                        fallbackTitle: String, fallbackBackdropURL: String?,
                        episodeTag: (Int, Int) -> String) -> PlayerCinematicContent {
        let isPresentedItem = loadingContentId == nil || loadingContentId == presentedContentId
        if let hint, isPresentedItem, hint.applies(to: loadingContentId) {
            var parts: [String] = []
            if let season = hint.seasonNumber, let episode = hint.episodeNumber {
                parts.append(episodeTag(season, episode))
            }
            if let name = hint.episodeTitle { parts.append(name) }
            return PlayerCinematicContent(title: hint.title, detail: parts.isEmpty ? nil : parts.joined(separator: " · "),
                                          logoURL: hint.logoURL, backdropURL: hint.backdropURL ?? fallbackBackdropURL.nonEmpty)
        }
        let series = metadataSeries?.trimmed ?? ""
        let primary = metadataTitle.trimmed
        let title = series.isEmpty ? (primary.isEmpty ? fallbackTitle.trimmed : primary) : series
        var parts: [String] = []
        if !series.isEmpty {
            if let tag = metadataEpisodeTag?.trimmed, !tag.isEmpty { parts.append(tag) }
            if !primary.isEmpty, primary != series { parts.append(primary) }
        }
        // The presenter's backdrop belongs to the presented item only.
        return PlayerCinematicContent(title: title, detail: parts.isEmpty ? nil : parts.joined(separator: " · "),
                                      logoURL: nil, backdropURL: isPresentedItem ? fallbackBackdropURL.nonEmpty : nil)
    }
}

/// The loading screen's lifecycle, from the player's own state. No timer gates playback; the
/// screen only reflects what the player is doing.
enum PlayerCinematicPhase: Equatable, Sendable {
    /// Playing, Next Up, or a stall after the first frame: the screen is gone.
    case hidden
    case preparing
    /// The start failed before any frame: the artwork stays behind the error and its Retry.
    case failed

    static func make(isStartingPlayback: Bool, hasError: Bool, hasStartedPlayback: Bool,
                     showsNextUp: Bool) -> PlayerCinematicPhase {
        guard !showsNextUp else { return .hidden }
        if hasError { return hasStartedPlayback ? .hidden : .failed }
        return isStartingPlayback ? .preparing : .hidden
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

private extension Optional where Wrapped == String {
    var nonEmpty: String? {
        guard let value = self?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}
