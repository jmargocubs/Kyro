#if os(tvOS)
import SwiftUI

/// Home's row of the viewer's own channels: watched recently, then favorites. It reads the bounded
/// lists the Live TV service already keeps, never the whole catalog, and tunes only on Select.
struct TVHomeLiveRow: View {
    static let rowID = "kyro.home.live"
    static let limit = 14

    let onFocus: (LiveTVChannel, LiveTVProgramPair) -> Void

    @State private var service = LiveTVService.shared
    @State private var visibility = TVLiveTVVisibilityStore.shared
    @FocusState private var focused: String?

    static func channels(recents: [LiveTVChannel], favorites: [LiveTVChannel],
                         hidden: TVLiveTVVisibilitySnapshot) -> [LiveTVChannel] {
        var seen = Set<String>()
        return Array((recents + favorites).filter { channel in
            hidden.channels[channel.id] == nil && !hidden.categories.contains(channel.category)
                && seen.insert(channel.id).inserted
        }.prefix(limit))
    }

    private var channels: [LiveTVChannel] {
        let scope = service.selectedProviderID.map {
            TVLiveTVVisibilityScope(profileID: AuthService.shared.profileId ?? "local", providerID: $0)
        }
        return Self.channels(recents: service.recentlyWatchedChannels, favorites: service.favoriteChannels,
                             hidden: visibility.snapshot(for: scope))
    }

    var body: some View {
        let channels = channels
        if !channels.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Live Now")
                    .font(.siloHeadline)
                    .foregroundStyle(Color.siloOnSurface)
                    .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 40) {
                        ForEach(channels) { channel in card(channel) }
                    }
                    .padding(.vertical, SiloTheme.Skyline.rowBandCardVerticalPadding)
                }
                .contentMargins(.horizontal, TVScreenLayout.pageHorizontalInset, for: .scrollContent)
                .scrollClipDisabled()
            }
            .focusSection()
            .onChange(of: focused) { _, id in
                guard let channel = channels.first(where: { $0.id == id }) else { return }
                onFocus(channel, service.programPair(for: channel))
            }
        }
    }

    private func card(_ channel: LiveTVChannel) -> some View {
        let program = service.programPair(for: channel)
        return VStack(alignment: .leading, spacing: 16) {
            Button { service.choose(channel, from: .shell) } label: {
                TVLiveTVChannelFace(channel: channel, progress: program.current?.progress(),
                                    logoSize: CGSize(width: 160, height: 84))
            }
            .buttonStyle(TVKyroCardFocusStyle(cornerRadius: SiloTheme.cornerRadius))
            .focused($focused, equals: channel.id)
            .accessibilityLabel([channel.name, program.current?.title].compactMap(\.self).joined(separator: ", "))
            VStack(alignment: .leading, spacing: 2) {
                Text(program.current?.title ?? channel.name)
                    .font(.system(size: 25, weight: .semibold)).foregroundStyle(Color.siloOnSurface)
                Text(program.current == nil ? channel.category : channel.name)
                    .font(.system(size: 23)).foregroundStyle(KyroTheme.textSecondary)
            }
            .lineLimit(1)
            .accessibilityHidden(true)
        }
        .frame(width: 350)
    }
}

extension TVMarqueeContent {
    /// The hero text for a live channel. Channels have no artwork of their own.
    init(channel: LiveTVChannel, program: LiveTVProgramPair) {
        var meta = [channel.name]
        if let current = program.current {
            meta.append("Until \(current.endsAt.formatted(date: .omitted, time: .shortened))")
        }
        self.init(id: "live:\(channel.id)", contentId: nil, rowId: TVHomeLiveRow.rowID, eyebrow: "Live Now",
                  title: program.current?.title ?? channel.name, logoUrl: nil, badges: ["LIVE"], metaParts: meta,
                  rating: nil, trailingMetaParts: [], runtimeMetaIndex: meta.count, runtimeText: nil,
                  synopsis: program.current?.summary, backdropUrl: nil, backdropThumbhash: nil,
                  fallbackArtworkUrl: nil, fallbackArtworkThumbhash: nil, baseOverlayData: nil,
                  contentRatingBadge: nil, progressUpdatedAt: nil, prefersLastUsedPlaybackMetadata: false,
                  isEpisode: false, protectsEpisodeImages: false, seriesContextId: nil,
                  seriesContextSeasonNumber: nil)
    }
}
#endif
