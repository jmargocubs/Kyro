#if os(tvOS)
import SwiftUI

// Marquee Experimental 4: the pieces every Radio page shares. Crimson-on-burgundy like the rest of
// Kyro X; source logos sit on their own brand-colored plates so they stay recognizable.

enum TVRadioLayout {
    static let cardWidth: CGFloat = 250
    static let sourceCardWidth: CGFloat = 300
    static let rowSpacing: CGFloat = 40
    static let pageSpacing: CGFloat = 52
}

extension KyroRadioSourceBrand {
    /// The brand of the source a station comes from.
    @MainActor static func of(_ station: KyroRadioStation) -> Self {
        if let iptv = station.iptv { return .music(iptv.collection) }
        if let id = station.customSourceID, let source = KyroRadioCustomSources.shared.source(id) { return source.brand }
        if station.customSourceID != nil { return .custom(name: station.customSourceName ?? "Radio", logo: nil) }
        return .internetRadio
    }

    var plate: KyroMusicSourceArtwork {
        switch self {
        case .internetRadio, .custom: .style(for: nil)
        case .iHeartRadio: .init(highlight: 0xC6002B, shadow: 0x3A0010, accent: 0xFFB3C1, symbol: "heart")
        case .music(let collection): .style(for: collection)
        }
    }
}

extension Color {
    init(radioRGB rgb: UInt32) {
        self.init(red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}

/// A brand-colored plate: the source's logo, or its initials.
struct TVRadioBrandPlate: View {
    let brand: KyroRadioSourceBrand
    var showsLogo = true
    var cornerRadius: CGFloat = 18

    var body: some View {
        let plate = brand.plate
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        GeometryReader { proxy in
            let size = min(proxy.size.width, proxy.size.height)
            ZStack {
                if brand.usesLightPlate {
                    shape.fill(Color.white)
                } else {
                    shape.fill(LinearGradient(colors: [Color(radioRGB: plate.highlight), Color(radioRGB: plate.shadow)],
                                              startPoint: .topLeading, endPoint: .bottomTrailing))
                }
                if showsLogo { logo(size: size) }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.08)))
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func logo(size: CGFloat) -> some View {
        if let asset = brand.assetName {
            Image(asset).resizable().scaledToFit()
                .padding(size * (brand == .internetRadio ? 0.2 : 0.12))
        } else if case .custom(_, let url?) = brand, let secure = KyroRadioArtworkAddress.secure(url) {
            AsyncImageView(url: secure.absoluteString, targetSize: CGSize(width: size, height: size), contentMode: .fit,
                           placeholderStyle: .clear, placeholderSymbol: nil)
                .padding(size * 0.14)
        } else if case .music(let collection) = brand {
            Image(systemName: collection.symbol)
                .font(.system(size: size * 0.3, weight: .semibold))
                .foregroundStyle(Color(radioRGB: brand.plate.accent))
        } else {
            Text(brand.initials)
                .font(.system(size: size * 0.28, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
        }
    }
}

/// A station's square artwork: its logo over HTTPS on a dark tile, or its source's brand plate.
struct TVRadioArtwork: View {
    let station: KyroRadioStation
    var size: CGFloat = TVRadioLayout.cardWidth
    var cornerRadius: CGFloat = 18
    /// Album art for the playing song, when one was matched confidently.
    var override: URL? = nil
    @State private var loadedAddress: URL?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let album = override.flatMap(KyroRadioArtworkAddress.secure)
        let address = album ?? logoURL
        ZStack {
            TVRadioBrandPlate(brand: .of(station), showsLogo: address == nil || address != loadedAddress,
                              cornerRadius: cornerRadius)
            if let address {
                let artSize = size * (album != nil ? 0.94 : 0.80)
                AsyncImageView(url: address.absoluteString, targetSize: CGSize(width: artSize, height: artSize),
                               contentMode: .fit, placeholderStyle: .clear, placeholderSymbol: nil,
                               onImageLoaded: { loadedAddress = address })
                    .frame(width: artSize, height: artSize)
                    .id(address)
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .accessibilityHidden(true)
    }

    private var logoURL: URL? { station.favicon.flatMap(KyroRadioArtworkAddress.secure) }
}

/// A station card: artwork, title and one line of detail. Select plays it within `context`, so
/// Previous and Next on the player move through the same list.
struct TVRadioStationCard: View {
    let station: KyroRadioStation
    let context: KyroRadioStationContext?
    var focus: FocusState<String?>.Binding
    let focusID: String

    @State private var player = KyroRadioPlayer.shared

    var body: some View {
        let isCurrent = player.station?.id == station.id && player.hasSession
        VStack(alignment: .leading, spacing: 14) {
            Button {
                if AppEdition.current == .marqueeTV {
                    // Experimental 8: tune once and open the Lounge at once; the current station
                    // opens without restarting. Back closes it and focus returns to this card.
                    player.choose(station, in: context)
                } else if isCurrent {
                    player.isShowingNowPlaying = true
                } else {
                    KyroRadioStationNavigator.shared.play(station, in: context)
                }
            } label: {
                TVRadioArtwork(station: station)
                    .overlay(alignment: .topLeading) {
                        if isCurrent, player.isActive { TVKyroPlayingBadge().padding(12) }
                    }
            }
            .buttonStyle(TVKyroCardFocusStyle(cornerRadius: 18))
            .focused(focus, equals: focusID)
            .accessibilityLabel([KyroRadioStationPresentation.title(station), KyroRadioStationPresentation.source(station)]
                .joined(separator: ", "))
            VStack(alignment: .leading, spacing: 2) {
                Text(KyroRadioStationPresentation.title(station))
                    .font(.system(size: 25, weight: .semibold)).foregroundStyle(Color.siloOnSurface)
                Text(KyroRadioStationPresentation.detail(station) ?? KyroRadioStationPresentation.source(station))
                    .font(.system(size: 22)).foregroundStyle(KyroTheme.textSecondary)
            }
            .lineLimit(1)
            .accessibilityHidden(true)
        }
        .frame(width: TVRadioLayout.cardWidth)
    }
}

/// A titled horizontal row of stations. Draws nothing when `stations` is empty.
struct TVRadioStationShelf: View {
    let title: String
    let stations: [KyroRadioStation]
    var focus: FocusState<String?>.Binding
    var trailing: (title: String, action: () -> Void)? = nil

    var body: some View {
        if !stations.isEmpty {
            let context = KyroRadioStationContext(title: title, stations: stations)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.siloHeadline).foregroundStyle(Color.siloOnSurface)
                    Spacer()
                }
                .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: TVRadioLayout.rowSpacing) {
                        ForEach(stations) { station in
                            TVRadioStationCard(station: station, context: context, focus: focus,
                                               focusID: Self.focusID(title, station))
                        }
                        if let trailing {
                            Button(trailing.title, action: trailing.action)
                                .buttonStyle(TVKyroChipStyle(fontSize: 25, minHeight: 66))
                                .focused(focus, equals: "\(title).more")
                                .padding(.top, TVRadioLayout.cardWidth / 2 - 33)
                        }
                    }
                    .padding(.vertical, SiloTheme.Skyline.rowBandCardVerticalPadding)
                }
                .contentMargins(.horizontal, TVScreenLayout.pageHorizontalInset, for: .scrollContent)
                .scrollClipDisabled()
            }
            .focusSection()
        }
    }

    static func focusID(_ title: String, _ station: KyroRadioStation) -> String { title + "." + station.id }
}

/// A lazy grid of station cards for source, genre and search pages.
struct TVRadioStationGrid: View {
    let title: String
    let stations: [KyroRadioStation]
    var focus: FocusState<String?>.Binding

    private let columns = Array(repeating: GridItem(.fixed(TVRadioLayout.cardWidth), spacing: 44, alignment: .top), count: 6)

    var body: some View {
        let context = KyroRadioStationContext(title: title, stations: stations)
        LazyVGrid(columns: columns, alignment: .leading, spacing: 48) {
            ForEach(stations) { station in
                TVRadioStationCard(station: station, context: context, focus: focus,
                                   focusID: TVRadioStationShelf.focusID(title, station))
            }
        }
        .focusSection()
    }
}

/// A Radio source card on the landing page: the brand plate, its name and how many stations.
struct TVRadioSourceCard: View {
    let brand: KyroRadioSourceBrand
    let subtitle: String
    let action: () -> Void
    var focus: FocusState<String?>.Binding
    let focusID: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(action: action) {
                TVRadioBrandPlate(brand: brand)
                    .frame(width: TVRadioLayout.sourceCardWidth, height: TVRadioLayout.sourceCardWidth * 0.56)
            }
            .buttonStyle(TVKyroCardFocusStyle(cornerRadius: 18))
            .focused(focus, equals: focusID)
            .accessibilityLabel("\(brand.title), \(subtitle)")
            VStack(alignment: .leading, spacing: 2) {
                Text(brand.title).font(.system(size: 25, weight: .semibold)).foregroundStyle(Color.siloOnSurface)
                Text(subtitle).font(.system(size: 22)).foregroundStyle(KyroTheme.textSecondary)
            }
            .lineLimit(1)
            .accessibilityHidden(true)
        }
        .frame(width: TVRadioLayout.sourceCardWidth)
    }
}

/// The page title for pushed Radio pages, with the source badge when there is one.
struct TVRadioPageHeader: View {
    let title: String
    var subtitle: String? = nil
    var brand: KyroRadioSourceBrand? = nil

    var body: some View {
        HStack(spacing: 28) {
            if let brand {
                TVRadioBrandPlate(brand: brand, cornerRadius: 14).frame(width: 96, height: 96)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.system(size: 48, weight: .bold)).foregroundStyle(Color.siloOnSurface)
                if let subtitle {
                    Text(subtitle).font(.system(size: 25)).foregroundStyle(KyroTheme.textSecondary).lineLimit(2)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A quiet status block for loading, empty and error states. `action` adds one button.
struct TVRadioStatus: View {
    let symbol: String
    let title: String
    var message: String? = nil
    var isLoading = false
    var action: (title: String, run: () -> Void)? = nil

    var body: some View {
        VStack(spacing: 18) {
            if isLoading {
                ProgressView()
            } else {
                Image(systemName: symbol).font(.system(size: 54)).foregroundStyle(KyroTheme.textSecondary)
            }
            Text(title).font(.system(size: 31, weight: .semibold)).foregroundStyle(Color.siloOnSurface)
            if let message {
                Text(message).font(.system(size: 24)).foregroundStyle(KyroTheme.textSecondary)
                    .multilineTextAlignment(.center).frame(maxWidth: 900)
            }
            if let action {
                Button(action.title, action: action.run).buttonStyle(TVKyroChipStyle())
            }
        }
        .frame(maxWidth: .infinity, minHeight: 300)
        .focusSection()
    }
}

/// A small animated-free waveform glyph that marks Radio as playing in the top bar and on cards.
struct TVRadioPlayingGlyph: View {
    var body: some View {
        Image(systemName: "waveform")
            .font(.system(size: 22, weight: .bold))
            .foregroundStyle(KyroTheme.accent)
            .accessibilityLabel("Radio playing")
    }
}

/// The Radio tab's waveform while a station plays. Observes the player on its own so the top bar
/// does not redraw for every player change.
struct TVRadioTabGlyph: View {
    @State private var player = KyroRadioPlayer.shared

    var body: some View {
        if player.isActive {
            Image(systemName: "waveform")
                .font(.system(size: 22, weight: .bold))
                .symbolEffect(.variableColor.iterative, options: .speed(0.4), isActive: player.isPlaying)
                .accessibilityHidden(true)
        }
    }
}
#endif

#if os(tvOS)
/// The movie and episode player's place in `KyroPlaybackExclusivity` (Experimental 11).
///
/// Experimental 4 began `.video` only when `router.presentedPlayer` changed. Episodes, version
/// picks and extras push `Route.player` / `.playerWithFile` onto the navigation path instead, so
/// Radio was never asked to yield and both played at once (owner report, Experimental 10). Every
/// `PlayerView` (cover, pushed route, Play on TV) now claims ownership itself when it appears, so
/// no screen needs its own Radio stop call. Radio yields by closing its connection; it is never
/// resumed when the video ends. If Radio starts while a video player is up (for example from
/// a Top Shelf or deep link), the video stops and closes through `stopAndClose()`, the path a
/// phone takeover uses: it posts the final progress (so the title resumes later), ends the
/// server playback session and releases the engine's connection. A plain pause would keep
/// that session and connection open under Radio.
@MainActor enum TVVideoPlaybackOwnership {
    static func begin(_ player: PlayerViewModel) {
        KyroPlaybackExclusivity.shared.register(player, source: .video) { [weak player] in
            guard let player else { return }
            KyroLifecycleJournal.record("playback", "owner_yield", "source=video to=radio action=stop_and_close")
            player.stopAndClose()
        }
        let yielded = KyroPlaybackExclusivity.shared.begin(player, source: .video)
        KyroLifecycleJournal.record("playback", "owner_begin",
                                    "source=video yielded=\(yielded.map { "\($0)" }.joined(separator: ","))")
    }

    static func end(_ player: PlayerViewModel) {
        KyroPlaybackExclusivity.shared.unregister(player)
    }
}
#endif
