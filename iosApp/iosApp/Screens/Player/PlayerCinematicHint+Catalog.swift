import Foundation

/// Build 163: cinematic hints from catalog values a screen already holds. No requests.
extension PlayerCinematicHint {
    /// The detail page's own item, or one of its series' loaded episodes.
    static func forDetail(_ detail: ItemDetail?, playing contentId: String,
                          episodes: [EpisodeListItem]) -> PlayerCinematicHint? {
        guard let detail else { return nil }
        if detail.contentId == contentId {
            let isEpisode = SiloMediaType.isEpisode(detail.type)
            return make(contentId: contentId, isEpisode: isEpisode, title: detail.title,
                        seriesTitle: detail.seriesTitle, seasonNumber: detail.seasonNumber,
                        episodeNumber: detail.episodeNumber, logoURL: detail.logoUrl,
                        backdropURL: detail.backdropUrl, seriesBackdropURL: isEpisode ? detail.seriesBackdropUrl : nil)
        }
        guard let episode = episodes.first(where: { $0.contentId == contentId }) else { return nil }
        // An episode played from its series page: the series' title, logo and backdrop.
        return make(contentId: contentId, isEpisode: true, title: episode.title ?? "",
                    seriesTitle: detail.title, seasonNumber: episode.seasonNumber,
                    episodeNumber: episode.episodeNumber, logoURL: detail.logoUrl,
                    backdropURL: nil, seriesBackdropURL: detail.backdropUrl)
    }

    /// A Home card played directly (Continue Watching).
    static func forSectionItem(_ item: SectionItem) -> PlayerCinematicHint? {
        let isEpisode = SiloMediaType.isEpisode(item.type)
        return make(contentId: item.contentId, isEpisode: isEpisode, title: item.title,
                    seriesTitle: item.seriesTitle, seasonNumber: item.seasonNumber,
                    episodeNumber: item.episodeNumber, logoURL: item.logoUrl,
                    backdropURL: item.backdropIsEpisodeStill == true && isEpisode ? nil : item.backdropUrl,
                    seriesBackdropURL: item.episodeSeriesBackdrop?.url)
    }
}
