#if os(tvOS)
import SwiftUI

/// One card on the On Now landing.
struct TVLiveTVLandingTarget: Hashable {
    let rowID: String
    let channelID: String
}

/// A shelf of real channels: the viewer's favorites, what they watched, and more from the
/// categories they use.
struct TVLiveTVLandingRow: Identifiable, Equatable {
    let id: String
    let title: String
    let channels: [LiveTVChannel]

    /// Rows are never empty.
    var firstTarget: TVLiveTVLandingTarget { TVLiveTVLandingTarget(rowID: id, channelID: channels[0].id) }

    static let channelLimit = 20
    static let categoryLimit = 4

    /// Categories come from the viewer's own channels first, then from the provider's order. One
    /// pass over the catalog that stops as soon as every shelf is full, so a playlist of tens of
    /// thousands of channels costs no more than a small one.
    static func rows(favorites: [LiveTVChannel], recents: [LiveTVChannel],
                     visible: [LiveTVChannel]) -> [TVLiveTVLandingRow] {
        var wanted: [String] = []
        for channel in recents + favorites where !wanted.contains(channel.category) {
            wanted.append(channel.category)
            if wanted.count == categoryLimit { break }
        }
        var shelves: [String: [LiveTVChannel]] = [:]
        var full = 0
        for channel in visible {
            if !wanted.contains(channel.category) {
                guard wanted.count < categoryLimit else { continue }
                wanted.append(channel.category)
            }
            let count = shelves[channel.category, default: []].count
            guard count < channelLimit else { continue }
            shelves[channel.category, default: []].append(channel)
            if count + 1 == channelLimit { full += 1 }
            if full == categoryLimit { break }
        }
        var rows: [TVLiveTVLandingRow] = []
        if !favorites.isEmpty {
            rows.append(.init(id: "favorites", title: "Favorites", channels: Array(favorites.prefix(channelLimit))))
        }
        if !recents.isEmpty {
            rows.append(.init(id: "recent", title: "Watched Recently", channels: Array(recents.prefix(channelLimit))))
        }
        return rows + wanted.compactMap { category in
            guard let channels = shelves[category], !channels.isEmpty else { return nil }
            return TVLiveTVLandingRow(id: "category.\(category)", title: category, channels: channels)
        }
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
        LinearGradient(colors: [Color(hex: "#2A2A31"), Color(hex: "#17171B")],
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
