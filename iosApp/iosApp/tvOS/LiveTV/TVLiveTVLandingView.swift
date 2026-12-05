#if os(tvOS)
import SwiftUI

/// One card on the On Now landing.
struct TVLiveTVLandingTarget: Hashable {
    let rowID: String
    let channelID: String
}

/// A shelf of real channels.
struct TVLiveTVLandingRow: Identifiable, Equatable {
    let id: String
    let title: String
    let channels: [LiveTVChannel]

    /// Rows are never empty.
    var firstTarget: TVLiveTVLandingTarget { TVLiveTVLandingTarget(rowID: id, channelID: channels[0].id) }

    static let channelLimit = 20
    static let categoryLimit = 6
    /// Channels checked against the guide per category, and categories checked beyond the viewer's own.
    private static let candidateLimit = 40
    private static let otherCategoryLimit = 40
    /// A category the viewer never chose needs this many programs on now to earn a shelf.
    private static let otherCategoryMinimum = 4

    /// Favorites, recent channels and live sports come first, then the viewer's own categories
    /// (pinned, watched, favorited), then other categories with programs on now. Channels without
    /// guide information go last in the viewer's own categories and never open a shelf of their
    /// own; they stay in All Channels and Categories. `isAiring` is nil when no guide is loaded.
    static func rows(favorites: [LiveTVChannel], recents: [LiveTVChannel], sports: [LiveTVChannel] = [],
                     pinned: [String] = [], visible: [LiveTVChannel],
                     isAiring: ((LiveTVChannel) -> Bool)?) -> [TVLiveTVLandingRow] {
        var rows: [TVLiveTVLandingRow] = []
        func add(_ id: String, _ title: String, _ channels: some Sequence<LiveTVChannel>) {
            let channels = Array(channels.prefix(channelLimit))
            if !channels.isEmpty { rows.append(.init(id: id, title: title, channels: channels)) }
        }
        add("favorites", "Favorites", favorites)
        add("recent", "Watched Recently", recents)
        add("sports", "Live Sports", sports)

        var candidates: [String: [LiveTVChannel]] = [:]
        var order: [String] = []
        for channel in visible {
            let count = candidates[channel.category]?.count ?? 0
            if count == 0 { order.append(channel.category) }
            if count < candidateLimit { candidates[channel.category, default: []].append(channel) }
        }
        var chosen: [String] = []
        for category in pinned + (recents + favorites).map(\.category)
        where candidates[category] != nil && !chosen.contains(category) {
            chosen.append(category)
        }
        var shelves = 0
        for category in chosen.prefix(categoryLimit) {
            let all = candidates[category] ?? []
            let airing = isAiring.map(all.filter) ?? all
            let ids = Set(airing.map(\.id))
            add("category.\(category)", category, airing + all.filter { !ids.contains($0.id) })
            shelves += 1
        }
        for category in order.lazy.filter({ !chosen.contains($0) }).prefix(otherCategoryLimit) {
            guard shelves < categoryLimit else { break }
            let all = candidates[category] ?? []
            let airing = isAiring.map(all.filter) ?? all
            guard isAiring == nil || airing.count >= otherCategoryMinimum else { continue }
            add("category.\(category)", category, airing)
            shelves += 1
        }
        return rows
    }
}

/// Everything the landing depends on, so its shelves are built off the main actor. A catalog of
/// tens of thousands of channels is filtered once per change, never on a focus move.
struct TVLiveTVLandingRequest: Sendable {
    let favorites: [LiveTVChannel]
    let recents: [LiveTVChannel]
    /// The best channel for each live event, from the same matcher the Sports Hub uses.
    let sportsChannelIDs: [String]
    let pinned: [String]
    let channels: [LiveTVChannel]
    let hidden: TVLiveTVVisibilitySnapshot
    let guide: EPGIndex?

    func build(now: Date = .now) async -> [TVLiveTVLandingRow] {
        await Task.detached(priority: .userInitiated) {
            let policy = TVLiveTVVisibilityPolicy(snapshot: hidden, catalog: channels)
            let visible = policy.visibleChannels(channels)
            let wanted = Set(sportsChannelIDs)
            let byID = Dictionary(visible.lazy.filter { wanted.contains($0.id) }.map { ($0.id, $0) },
                                  uniquingKeysWith: { first, _ in first })
            let moment = DateInterval(start: now, duration: 1)
            return TVLiveTVLandingRow.rows(
                favorites: favorites.filter(policy.isVisible), recents: recents.filter(policy.isVisible),
                sports: sportsChannelIDs.compactMap { byID[$0] }, pinned: pinned, visible: visible,
                isAiring: guide.map { guide in
                    { channel in
                        guard let key = guide.channelKey(guideID: channel.guideID, name: channel.name) else { return false }
                        return !guide.matchingPrograms(channelKey: key, overlapping: moment).isEmpty
                    }
                })
        }.value
    }
}

extension LiveTVProgram {
    /// How far through the programme is, from 0 to 1.
    func progress(at date: Date = .now) -> Double {
        let length = endsAt.timeIntervalSince(startsAt)
        guard length > 0 else { return 0 }
        return min(max(date.timeIntervalSince(startsAt) / length, 0), 1)
    }
}

/// Thin red progress line shared by live cards, the live hero and the channel overlay.
struct TVKyroProgressLine: View {
    let value: Double
    var height: CGFloat = 6

    var body: some View {
        Capsule()
            .fill(Color.white.opacity(0.28))
            .frame(height: height)
            .overlay {
                GeometryReader { proxy in
                    Capsule().fill(KyroTheme.accent).frame(width: max(height, proxy.size.width * value))
                }
            }
            .accessibilityHidden(true)
    }
}

/// The channel's logo on a quiet dark field, with the current programme's progress.
struct TVLiveTVChannelFace: View {
    let channel: LiveTVChannel
    let progress: Double?
    var logoSize = CGSize(width: 200, height: 104)

    var body: some View {
        LinearGradient(colors: [Color.siloSurfaceElevated, Color.siloSurface],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                LiveTVChannelLogo(channel: channel, size: logoSize, placeholderStyle: .clear)
            }
            .overlay(alignment: .bottom) {
                if let progress { TVKyroProgressLine(value: progress).padding(18) }
            }
            .clipShape(RoundedRectangle(cornerRadius: SiloTheme.cornerRadius, style: .continuous))
    }
}

/// What the focused channel is showing. Passive: it follows focus and never takes it.
private struct TVLiveTVLandingHero: View {
    let channel: LiveTVChannel
    let program: LiveTVProgramPair

    var body: some View {
        HStack(alignment: .center, spacing: 60) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    if program.current != nil {
                        Circle().fill(KyroTheme.live).frame(width: 13, height: 13)
                        Text("Live").fontWeight(.bold)
                    }
                    Text(channel.name).foregroundStyle(KyroTheme.textSecondary)
                }
                .font(.system(size: 25, weight: .medium))
                Text(program.current?.title ?? channel.name)
                    .font(.system(size: 62, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(detail)
                    .font(.system(size: 27))
                    .foregroundStyle(KyroTheme.textSecondary)
                    .lineLimit(2, reservesSpace: true)
                if let current = program.current {
                    HStack(spacing: 22) {
                        Text(current.startsAt, style: .time)
                        TVKyroProgressLine(value: current.progress()).frame(width: 440)
                        Text(current.endsAt, style: .time)
                    }
                    .font(.system(size: 25, weight: .medium))
                }
            }
            .frame(maxWidth: 1080, alignment: .leading)
            Spacer(minLength: 0)
            LiveTVChannelLogo(channel: channel, size: CGSize(width: 420, height: 220), placeholderStyle: .clear)
                .padding(.trailing, 40)
        }
        .foregroundStyle(Color.siloOnSurface)
        .frame(height: 280)
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        if let summary = program.current?.summary, !summary.isEmpty { return summary }
        if let next = program.next {
            return "Next at \(next.startsAt.formatted(date: .omitted, time: .shortened)): \(next.title)"
        }
        return program.current == nil ? "No guide information for this channel." : channel.category
    }
}

/// Live TV's landing page: the focused channel's programme over shelves of channels. Nothing is
/// tuned until Select, so browsing uses no provider connections.
struct TVLiveTVLandingView: View {
    let rows: [TVLiveTVLandingRow]
    let subject: LiveTVChannel?
    let service: LiveTVService
    let focus: FocusState<TVLiveTVBrowseFocus?>.Binding
    let play: (LiveTVChannel) -> Void
    let hide: (LiveTVChannel) -> Void
    let showInformation: (LiveTVChannel) -> Void

    static let cardWidth: CGFloat = 400

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let subject {
                TVLiveTVLandingHero(channel: subject, program: service.programPair(for: subject))
            }
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 34) {
                    ForEach(rows) { row in shelf(row) }
                }
            }
            .tvEdgeToEdgeScroll(horizontalBleed: TVScreenLayout.pageHorizontalInset, topRoom: 8)
        }
    }

    private func shelf(_ row: TVLiveTVLandingRow) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(row.title)
                .font(.siloHeadline)
                .foregroundStyle(Color.siloOnSurface)
                .lineLimit(1)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 48) {
                    ForEach(row.channels) { channel in
                        TVLiveTVChannelCard(
                            channel: channel,
                            target: .landing(.init(rowID: row.id, channelID: channel.id)),
                            program: service.programPair(for: channel),
                            isFavorite: service.isFavorite(channel),
                            isPlaying: service.playerSession.activeChannelID == channel.id,
                            focus: focus,
                            play: { play(channel) },
                            toggleFavorite: { service.toggleFavorite(channel) },
                            hide: { hide(channel) },
                            showInformation: { showInformation(channel) }
                        )
                        .frame(width: Self.cardWidth)
                    }
                }
                .padding(.vertical, 16)
            }
            .scrollClipDisabled()
            .focusSection()
        }
    }
}
#endif
