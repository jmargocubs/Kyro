import Foundation

/// Build 163: cinematic hints from catalog values a screen already holds. No requests.
extension PlayerCinematicHint {
    /// The detail page's own item, or one of its series' loaded episodes.
    static func forDetail(_ detail: ItemDetail?, playing contentId: String,
                          episodes: [EpisodeListItem]) -> PlayerCinematicHint? {
        guard let detail else { return nil }
        if detail.contentId == contentId {
            let isEpisode = SiloMediaType.isEpisode(detail.type)
            // A movie's or series' own detail owns its logo, so none there means none at all. An
            // episode's logo is usually its series', looked up when the episode has none (B164).
            return make(contentId: contentId, isEpisode: isEpisode, title: detail.title,
                        seriesTitle: detail.seriesTitle, seasonNumber: detail.seasonNumber,
                        episodeNumber: detail.episodeNumber, logoURL: detail.logoUrl,
                        backdropURL: detail.backdropUrl, seriesBackdropURL: isEpisode ? detail.seriesBackdropUrl : nil,
                        seriesId: isEpisode ? detail.seriesId : nil, logoKnownAbsent: !isEpisode)
        }
        guard let episode = episodes.first(where: { $0.contentId == contentId }) else { return nil }
        // An episode played from its series page: the series' title, logo and backdrop.
        return make(contentId: contentId, isEpisode: true, title: episode.title ?? "",
                    seriesTitle: detail.title, seasonNumber: episode.seasonNumber,
                    episodeNumber: episode.episodeNumber, logoURL: detail.logoUrl,
                    backdropURL: nil, seriesBackdropURL: detail.backdropUrl,
                    seriesId: detail.contentId, logoKnownAbsent: true)
    }

    /// A Home card played directly (Continue Watching). Cards may omit logos, so a missing one is
    /// looked up: the series' for an episode.
    static func forSectionItem(_ item: SectionItem) -> PlayerCinematicHint? {
        let isEpisode = SiloMediaType.isEpisode(item.type)
        return make(contentId: item.contentId, isEpisode: isEpisode, title: item.title,
                    seriesTitle: item.seriesTitle, seasonNumber: item.seasonNumber,
                    episodeNumber: item.episodeNumber, logoURL: item.logoUrl,
                    backdropURL: item.backdropIsEpisodeStill == true && isEpisode ? nil : item.backdropUrl,
                    seriesBackdropURL: item.episodeSeriesBackdrop?.url, seriesId: item.seriesId)
    }

    /// A browse card played directly (a collection's movie). Browse cards carry no logo, so it
    /// is looked up (Build 164).
    static func forBrowseItem(_ item: BrowseItem) -> PlayerCinematicHint? {
        let isEpisode = SiloMediaType.isEpisode(item.type)
        return make(contentId: item.contentId, isEpisode: isEpisode, title: item.title,
                    seriesTitle: item.seriesTitle, seasonNumber: item.seasonNumber,
                    episodeNumber: item.episodeNumber, logoURL: nil,
                    backdropURL: item.backdropIsEpisodeStill == true && isEpisode ? nil : item.backdropUrl,
                    seriesBackdropURL: nil, seriesId: item.seriesId)
    }
}
