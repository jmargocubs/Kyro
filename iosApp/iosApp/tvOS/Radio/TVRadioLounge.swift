#if os(tvOS)
import SwiftUI

/// The Marquee full-screen player. The hero and station shelf are separate native focus
/// sections; moving focus never calls the navigator or changes playback.
struct TVRadioLounge: View {
    @Environment(\.dismiss) private var dismiss
    @State private var player = KyroRadioPlayer.shared
    @State private var navigator = KyroRadioStationNavigator.shared
    @State private var sleep = KyroRadioSleepTimer.shared
    @State private var library = KyroRadioLibrary.shared
    @State private var music = KyroIPTVMusicLibrary.shared
    @State private var showsSleep = false
    @FocusState private var focus: TVLoungeFocus?

    var body: some View {
        ZStack {
            // Experimental 8: the chosen station shows from the moment it is chosen, tuning, even
            // while its address is still being looked up.
            TVLoungeBackdrop(station: player.displayStation).ignoresSafeArea()
            if let station = player.displayStation {
                VStack(spacing: 0) {
                    hero(station)
                    TVLoungeStationRail(favorites: music.unifiedFavorites.map(\.station),
                                        recents: music.combinedRecentStations,
                                        currentID: station.id, isPlaying: player.isPlaying && !player.isResolving,
                                        tune: tune)
                }
            } else {
                VStack(spacing: 30) {
                    TVRadioStatus(symbol: "radio", title: "Nothing is playing")
                    Button("Back to Browsing") { dismiss() }
                        .buttonStyle(TVKyroActionStyle())
                        .focused($focus, equals: .close)
                }
            }
        }
        .defaultFocus($focus, player.displayStation == nil ? .close : .play)
        .onExitCommand { dismiss() }
        .onPlayPauseCommand { player.togglePlayPause() }
        .confirmationDialog("Sleep Timer", isPresented: $showsSleep) {
            ForEach(KyroRadioSleepTimer.options, id: \.self) { minutes in
                Button(KyroRadioSleepTimer.label(minutes)) { sleep.set(minutes: minutes) }
            }
        } message: {
            Text("Radio pauses when the timer ends.")
        }
    }

    private func hero(_ station: KyroRadioStation) -> some View {
        let title = KyroRadioStationPresentation.title(station)
        let source = KyroRadioStationPresentation.source(station)
        let provider = KyroRadioStationPresentation.distinct(station.iptv?.providerName, from: [source, title])
        let track = KyroRadioStationPresentation.track(player.track, station: station)
        let programme = player.currentProgramme
        return HStack(alignment: .center, spacing: 56) {
            TVLoungeStationLogo(station: station, albumArtwork: track == nil ? nil : player.trackArtwork)
                .frame(width: 604, height: 406)
                .shadow(color: .black.opacity(0.38), radius: 24, y: 12)

            VStack(alignment: .leading, spacing: 26) {
                TVLoungeStationDetails(
                    source: [source, provider].compactMap { $0 }.joined(separator: " · "),
                    title: title, state: player.state, isResolving: player.isResolving,
                    transportNote: player.transportNote,
                    metadataTitle: track?.title ?? programme?.title,
                    metadataDetail: track.map { [$0.artist, $0.album].compactMap { $0 }.joined(separator: " · ") }
                        ?? programme.map { "Until \($0.endsAt.formatted(date: .omitted, time: .shortened))" },
                    sleepDeadline: sleep.deadline
                )
                controls(station)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 48)
        // The entire hero leads back to its controls, even from a card under the logo.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusSection()
    }

    private func controls(_ station: KyroRadioStation) -> some View {
        let isFavorite = library.isFavorite(station.id)
        return HStack(spacing: 14) {
            TVLoungeControl("Previous", symbol: "backward.fill",
                            available: navigator.neighbor(-1) != nil,
                            accessibilityTitle: "Previous Station") { navigator.step(-1) }
                .focused($focus, equals: .previous)
            // While the chosen station is looked up there is nothing to pause yet; the control
            // stays in place (no layout shift) and does nothing. A failure offers Retry.
            TVLoungeControl(player.isResolving ? "Tuning" : player.isActive ? "Pause" : (player.state.isFailure ? "Retry" : "Play"),
                            symbol: player.isResolving ? "antenna.radiowaves.left.and.right"
                                : player.isActive ? "pause.fill" : (player.state.isFailure ? "arrow.clockwise" : "play.fill"),
                            isPrimary: true, available: !player.isResolving) { player.togglePlayPause() }
                .focused($focus, equals: .play)
            TVLoungeControl("Next", symbol: "forward.fill",
                            available: navigator.neighbor(1) != nil,
                            accessibilityTitle: "Next Station") { navigator.step(1) }
                .focused($focus, equals: .next)
            TVLoungeControl("Favorite", symbol: isFavorite ? "star.fill" : "star",
                            isOn: isFavorite,
                            accessibilityTitle: isFavorite ? "Remove Favorite" : "Add to Favorites") {
                library.toggleFavorite(station)
            }
            .focused($focus, equals: .favorite)
            TVLoungeControl("Sleep Timer", symbol: sleep.isActive ? "moon.zzz.fill" : "moon.zzz",
                            isOn: sleep.isActive) { showsSleep = true }
                .focused($focus, equals: .sleep)
            TVLoungeControl("Stop", symbol: "stop.fill", accessibilityTitle: "Stop Radio", action: stop)
                .focused($focus, equals: .stop)
        }
    }

    private func tune(_ station: KyroRadioStation, in context: KyroRadioStationContext) {
        // The station on screen (playing or still tuning) is never tuned twice.
        guard station.id != player.displayStation?.id else { return }
        navigator.play(station, in: context)
    }

    private func stop() {
        player.stop()
        dismiss()
    }
}

private enum TVLoungeFocus: Hashable {
    case previous, play, next, favorite, sleep, stop, close
}

private struct TVLoungeStationDetails: View {
    let source: String
    let title: String
    let state: KyroRadioPlaybackState
    let isResolving: Bool
    let transportNote: String?
    let metadataTitle: String?
    let metadataDetail: String?
    let sleepDeadline: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(source.uppercased())
                .font(.system(size: 26, weight: .medium))
                .tracking(2)
                .foregroundStyle(.white.opacity(0.67))
                .lineLimit(1)
            Text(title)
                .font(.system(size: 72, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.58)
                .accessibilityAddTraits(.isHeader)
                .frame(height: 86, alignment: .leading)
            HStack(spacing: 18) {
                if isResolving {
                    Text(KyroRadioTuningText.resolving)
                        .font(.system(size: 23, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.8))
                } else if state == .playing {
                    Label("LIVE", systemImage: "circle.fill")
                        .font(.system(size: 21, weight: .bold))
                        .padding(.horizontal, 13)
                        .padding(.vertical, 7)
                        .background(Color(radioRGB: 0xBE202E), in: RoundedRectangle(cornerRadius: 8))
                } else {
                    Text(KyroRadioTVText.status(state, note: transportNote))
                        .font(.system(size: 23, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(2)
                }
            }
            .frame(height: 58, alignment: .topLeading)
            VStack(alignment: .leading, spacing: 4) {
                if let metadataTitle {
                    Text(metadataTitle).font(.system(size: 28, weight: .semibold)).lineLimit(1)
                }
                if let metadataDetail, !metadataDetail.isEmpty {
                    Text(metadataDetail).font(.system(size: 23)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
                if let sleepDeadline {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Label("Sleep in " + KyroRadioSleepTimer.remaining(until: sleepDeadline, now: context.date),
                              systemImage: "moon.zzz")
                            .font(.system(size: 19).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.65))
                    }
                }
            }
            .frame(height: 92, alignment: .topLeading)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

private struct TVLoungeControl: View {
    let title: String
    let symbol: String
    let isPrimary: Bool
    let isOn: Bool
    let available: Bool
    let accessibilityTitle: String?
    let action: () -> Void

    init(_ title: String, symbol: String, isPrimary: Bool = false, isOn: Bool = false,
         available: Bool = true, accessibilityTitle: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.isPrimary = isPrimary
        self.isOn = isOn
        self.available = available
        self.accessibilityTitle = accessibilityTitle
        self.action = action
    }

    var body: some View {
        // A switch can bring this control to the end of its list while it holds focus.
        // Keep its focus target mounted and ignore activation when there is no neighbor.
        Button {
            if available { action() }
        } label: {
            VStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 29, weight: .semibold))
                Text(title).font(.system(size: 17, weight: .semibold)).lineLimit(1)
            }
            .opacity(available ? 1 : 0.40)
            .frame(width: 112, height: 80)
            .background(.white.opacity(isPrimary ? 0.19 : (isOn ? 0.14 : 0.07)),
                        in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(TVKyroCardFocusStyle(cornerRadius: 14))
        .foregroundStyle(isOn ? Color(radioRGB: 0xFFE3A6) : .white)
        .accessibilityLabel(accessibilityTitle ?? title)
        .accessibilityHint(available ? "" : "No station in this direction.")
    }
}

private struct TVLoungeBackdrop: View {
    let station: KyroRadioStation?

    var body: some View {
        let palette = station.map { KyroRadioSourceBrand.of($0).plate }
        ZStack {
            Color(radioRGB: 0x101417)
            RadialGradient(colors: [Color(radioRGB: palette?.highlight ?? 0x266C76).opacity(0.34), .clear],
                           center: .topLeading, startRadius: 24, endRadius: 1280)
            if let url = station?.favicon.flatMap(KyroRadioArtworkAddress.secure) {
                AsyncImageView(url: url.absoluteString, targetSize: CGSize(width: 552, height: 354),
                               contentMode: .fit, placeholderStyle: .clear, placeholderSymbol: nil)
                    .frame(width: 552, height: 354)
                    .scaleEffect(2.4)
                    .blur(radius: 120, opaque: false)
                    .saturation(0.70)
                    .opacity(0.24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .id(url)
            }
            LinearGradient(colors: [Color.clear, Color.black.opacity(0.54)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        .accessibilityHidden(true)
    }
}

/// Aspect fitting, never album art. The brand mark stays available if a station's own
/// artwork is missing or its host fails; the replacement doesn't affect geometry.
private struct TVLoungeStationLogo: View {
    let station: KyroRadioStation
    /// Experimental 11: the current song's album cover, once the player has a confident match.
    /// It takes the logo's place only after it has loaded; until then, and whenever there is none,
    /// the station's own artwork stays (no layout change).
    var albumArtwork: URL? = nil
    @State private var loadedAddress: URL?
    @State private var loadedAlbum: URL?

    var body: some View {
        let brand = KyroRadioSourceBrand.of(station)
        let address = station.favicon.flatMap(KyroRadioArtworkAddress.secure)
        let album = albumArtwork.flatMap(KyroRadioArtworkAddress.secure)
        let showsAlbum = album != nil && album == loadedAlbum
        GeometryReader { geometry in
            let size = CGSize(width: max(1, geometry.size.width - 52), height: max(1, geometry.size.height - 52))
            ZStack {
                stationArtwork(brand: brand, address: address, size: size)
                    .opacity(showsAlbum ? 0 : 1)
                if let album {
                    AsyncImageView(url: album.absoluteString, targetSize: size, contentMode: .fit,
                                   placeholderStyle: .clear, placeholderSymbol: nil,
                                   onImageLoaded: { loadedAlbum = album })
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .opacity(showsAlbum ? 1 : 0)
                        .id(album)
                }
            }
            .frame(width: size.width, height: size.height)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeOut(duration: 0.3), value: showsAlbum)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func stationArtwork(brand: KyroRadioSourceBrand, address: URL?, size: CGSize) -> some View {
        ZStack {
            if address == nil || address != loadedAddress {
                if let asset = brand.assetName {
                    Image(asset).resizable().scaledToFit().padding(10)
                        .background(brand.usesLightPlate ? .white : .clear,
                                    in: RoundedRectangle(cornerRadius: 14))
                } else {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.system(size: min(size.width, size.height) * 0.38, weight: .medium))
                        .foregroundStyle(.white.opacity(0.78))
                }
            }
            if let address {
                AsyncImageView(url: address.absoluteString, targetSize: size, contentMode: .fit,
                               placeholderStyle: .clear, placeholderSymbol: nil,
                               onImageLoaded: { loadedAddress = address })
                    .id(address)
            }
        }
    }
}

private struct TVLoungeStationRail: View {
    let favorites: [KyroRadioStation]
    let recents: [KyroRadioStation]
    let currentID: String
    let isPlaying: Bool
    let tune: (KyroRadioStation, KyroRadioStationContext) -> Void
    @State private var order: [String] = []

    var body: some View {
        let stations = TVRadioLoungeShelf.stations(favorites: favorites, recents: recents, preserving: order)
        VStack(alignment: .leading, spacing: 2) {
            Text(TVRadioLoungeShelf.title.uppercased())
                .font(.system(size: 24, weight: .semibold))
                .tracking(1.3)
                .foregroundStyle(.white.opacity(0.66))
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 48)
            if stations.isEmpty {
                Text("Favorite a station or start listening to add stations here.")
                    .font(.system(size: 25))
                    .foregroundStyle(.white.opacity(0.63))
                    .padding(.horizontal, 48)
                    .padding(.top, 28)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 26) {
                        ForEach(stations) { station in
                            TVLoungeStationCard(station: station, isCurrent: station.id == currentID,
                                                isPlaying: isPlaying) {
                                tune(station, TVRadioLoungeShelf.context(for: station.id, in: stations))
                            }
                        }
                    }
                    .padding(.vertical, 22)
                }
                .scrollIndicators(.hidden)
                .contentMargins(.horizontal, 48, for: .scrollContent)
                .focusSection()
            }
        }
        .padding(.top, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 318, alignment: .topLeading)
        .background {
            Color.white.opacity(0.055).ignoresSafeArea(.container, edges: [.horizontal, .bottom])
        }
        .overlay(alignment: .top) {
            Rectangle().fill(.white.opacity(0.09)).frame(height: 1).allowsHitTesting(false)
        }
        .onChange(of: stations.map(\.id), initial: true) { _, ids in order = ids }
    }
}

private struct TVLoungeStationCard: View {
    let station: KyroRadioStation
    let isCurrent: Bool
    let isPlaying: Bool
    let tune: () -> Void
    private let shape = RoundedRectangle(cornerRadius: 14)

    var body: some View {
        let title = KyroRadioStationPresentation.title(station)
        let status = isPlaying ? "On Air" : "Selected"
        Button(action: tune) {
            VStack(alignment: .leading, spacing: 9) {
                TVLoungeStationLogo(station: station)
                    .frame(width: 310, height: 173)
                    .background(cardBackground, in: shape)
                    .overlay {
                        shape.strokeBorder(isCurrent ? .white.opacity(0.75) : .white.opacity(0.12), lineWidth: 2)
                    }
                    .overlay(alignment: .topLeading) {
                        if isCurrent {
                            Text(status.uppercased())
                                .font(.system(size: 14, weight: .bold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(isPlaying ? Color(radioRGB: 0xBE202E) : .black.opacity(0.85),
                                            in: Capsule())
                                .padding(8)
                        }
                    }
                Text(title).font(.system(size: 22, weight: .semibold)).lineLimit(1)
                    .frame(width: 310, height: 30)
            }
            .foregroundStyle(.white)
        }
        .buttonStyle(TVKyroCardFocusStyle(cornerRadius: 14))
        .accessibilityLabel("\(title), \(KyroRadioStationPresentation.source(station))")
        .accessibilityValue(isCurrent ? status : "")
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    private var cardBackground: LinearGradient {
        let palette = KyroRadioSourceBrand.of(station).plate
        return LinearGradient(colors: [Color(radioRGB: palette.highlight).opacity(0.54),
                                       Color(radioRGB: palette.shadow).opacity(0.70)],
                              startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}
#endif
