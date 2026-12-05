#if os(tvOS)
import NukeUI
import SwiftUI

/// League headlines for the Sports page, as ESPN published them.
struct TVSportsHeadline: Identifiable, Equatable, Sendable {
    let id: String
    let headline: String
    let summary: String?
    let imageURL: URL?
    let publishedAt: Date?
    let league: String

    static func parse(_ data: Data, league: KyroSportLeague) -> [TVSportsHeadline] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let articles = root["articles"] as? [[String: Any]] else { return [] }
        let dates = ISO8601DateFormatter()
        return articles.compactMap { article in
            guard let headline = article["headline"] as? String, !headline.isEmpty else { return nil }
            let image = (article["images"] as? [[String: Any]])?.first?["url"] as? String
            let id = (article["id"] as? NSNumber)?.stringValue ?? headline
            return TVSportsHeadline(id: "\(league.rawValue)|\(id)", headline: headline,
                                    summary: article["description"] as? String,
                                    imageURL: image.flatMap(URL.init).flatMap { $0.scheme == "https" ? $0 : nil },
                                    publishedAt: (article["published"] as? String).flatMap(dates.date),
                                    league: league.shortName)
        }
    }
}

@MainActor
@Observable
final class TVSportsNewsStore {
    static let shared = TVSportsNewsStore()
    /// All Sports asks for a few leagues only.
    static let leagueLimit = 3
    static let headlineLimit = 8

    private(set) var headlines: [TVSportsHeadline] = []
    @ObservationIgnored private var leagues: [KyroSportLeague] = []
    @ObservationIgnored private let client = ESPNEventDetailClient()

    func load(_ requested: [KyroSportLeague]) async {
        let next = Array(requested.prefix(Self.leagueLimit))
        if next != leagues { headlines = [] }
        leagues = next
        var feeds: [[TVSportsHeadline]] = []
        for league in next {
            guard let data = try? await client.leagueNewsData(for: league), !Task.isCancelled else { continue }
            feeds.append(await Task.detached(priority: .utility) { TVSportsHeadline.parse(data, league: league) }.value)
        }
        guard !Task.isCancelled, leagues == next, !feeds.isEmpty else { return }
        // One league's volume never hides another's: take the newest of each in turn.
        var merged: [TVSportsHeadline] = []
        var seen = Set<String>()
        for index in 0..<(feeds.map(\.count).max() ?? 0) {
            for feed in feeds where feed.indices.contains(index) {
                if seen.insert(feed[index].headline).inserted { merged.append(feed[index]) }
            }
        }
        headlines = Array(merged.prefix(Self.headlineLimit))
    }
}

/// Headlines to read in place. Apple TV has no browser to open the full story in.
struct TVSportsNewsCard: View {
    let item: TVSportsHeadline

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LazyImage(url: item.imageURL) { state in
                if let image = state.image {
                    image.resizable().scaledToFill()
                } else {
                    Image(systemName: "newspaper.fill").font(.system(size: 50)).foregroundStyle(KyroTheme.accentInk)
                }
            }
            .frame(height: 210)
            .frame(maxWidth: .infinity)
            .background(Color.siloSurfaceElevated)
            .clipped()
            VStack(alignment: .leading, spacing: 8) {
                Text([item.league, item.publishedAt?.formatted(.relative(presentation: .named))]
                    .compactMap(\.self).joined(separator: " · "))
                    .font(.system(size: 23, weight: .semibold)).foregroundStyle(KyroTheme.accentInk)
                Text(item.headline).font(.system(size: 27, weight: .semibold)).lineLimit(3, reservesSpace: true)
                Text(item.summary ?? "").font(.system(size: 23)).foregroundStyle(KyroTheme.textSecondary)
                    .lineLimit(3, reservesSpace: true)
            }
            .padding(22)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.siloSurfaceVariant)
        .clipShape(RoundedRectangle(cornerRadius: SiloTheme.cardCornerRadius, style: .continuous))
        .accessibilityElement(children: .combine)
        .tvReadableRowFocus(cornerRadius: SiloTheme.cardCornerRadius + 8)
    }
}
#endif
