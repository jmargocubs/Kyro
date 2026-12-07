#if os(tvOS)
import SwiftUI

/// Radio's full-screen player, over whatever page is open. Back closes it; Radio keeps playing.
///
/// Experimental 6 (after IMG_9130): a large square artwork on the left, wholly inside the safe area
/// (Experimental 5 clipped it at the left edge), with compact controls beneath it; on the right the
/// source, the station, then the song, artist and album. The background is the artwork, blurred
/// and darkened, so it takes the artwork's colors. Nothing is invented: no album without a real
/// one, no progress bar (a live stream has no song position), and no song skip. Previous and Next
/// change station, and say so. Songs heard on this station stay below.
struct TVRadioNowPlayingView: View {
    @State private var player = KyroRadioPlayer.shared
    @State private var navigator = KyroRadioStationNavigator.shared
    @State private var sleep = KyroRadioSleepTimer.shared
    @State private var songs = KyroRadioSongHistory.shared
    @State private var library = KyroRadioLibrary.shared
    @State private var showsSleep = false
    @FocusState private var focus: String?
    @Environment(\.dismiss) private var dismiss

    private static let artworkSide: CGFloat = 600

    var body: some View {
        ZStack {
            background.ignoresSafeArea()
            if let station = player.station {
                if AppEdition.current == .marqueeTV {
                    marqueeLayout(station)
                } else {
                VStack(alignment: .leading, spacing: 44) {
                    Spacer(minLength: 0)
                    HStack(alignment: .center, spacing: 72) {
                        VStack(spacing: 30) {
                            TVRadioArtwork(station: station, size: Self.artworkSide, cornerRadius: 24,
                                           override: player.trackArtwork)
                                .frame(width: Self.artworkSide, height: Self.artworkSide)
                                .shadow(color: .black.opacity(0.5), radius: 30, y: 16)
                                .accessibilityHidden(true)
                            controls(station)
                        }
                        details(station)
                    }
                    stationSongs(station)
                    Spacer(minLength: 0)
                }
                // Inside the safe area on every side, so the artwork is never clipped.
                .padding(.horizontal, TVScreenLayout.pageHorizontalInset + 40)
                .padding(.vertical, TVScreenLayout.overscan.top)
                .ignoresSafeArea()
                }
            } else {
                VStack(spacing: 30) {
                    TVRadioStatus(symbol: "radio", title: "Nothing is playing")
                    Button("Back to Browsing") { dismiss() }
                        .buttonStyle(TVKyroActionStyle())
                        .focused($focus, equals: "close")
                }
            }
        }
        .defaultFocus($focus, player.station == nil ? "close" : "play")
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

    /// Artwork and buttons share a fixed left column; optional history occupies its own slot
    /// instead of centering (and moving) the main player when the first song arrives.
    private func marqueeLayout(_ station: KyroRadioStation) -> some View {
        GeometryReader { geometry in
            let inset: CGFloat = 36
            let railHeight: CGFloat = 154
            let left = min(560, max(1, (geometry.size.width - 2 * inset) * 0.42))
            let side = min(left, max(1, geometry.size.height - railHeight - 158))
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 64) {
                    VStack(spacing: 22) {
                        TVRadioArtwork(station: station, size: side, cornerRadius: 24,
                                       override: player.trackArtwork, artworkScale: 0.94)
                            .shadow(color: .black.opacity(0.5), radius: 30, y: 16)
                        controls(station)
                    }
                    .frame(width: left)

                    marqueeDetails(station)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(.top, 20)
                }
                .frame(height: side + 110, alignment: .top)

                stationSongs(station)
                    .frame(height: railHeight, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, inset)
            .padding(.top, 28)
        }
    }

    private func marqueeDetails(_ station: KyroRadioStation) -> some View {
        let track = KyroRadioStationPresentation.track(player.track, station: station)
        let programme = player.currentProgramme
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                TVRadioBrandPlate(brand: .of(station), cornerRadius: 8).frame(width: 48, height: 48)
                Text(KyroRadioStationPresentation.source(station))
                    .font(.system(size: 26, weight: .bold)).lineLimit(1)
                if let position = navigator.positionText {
                    Text("· " + position).font(.system(size: 22)).opacity(0.65).lineLimit(1)
                }
            }
            Text(KyroRadioStationPresentation.title(station))
                .font(.system(size: 32, weight: .semibold)).lineLimit(1)
            VStack(alignment: .leading, spacing: 6) {
                if let track {
                    Text(track.title).font(.system(size: 50, weight: .bold))
                        .lineLimit(2).minimumScaleFactor(0.75)
                    if let artist = track.artist, !artist.isEmpty {
                        Text(artist).font(.system(size: 29)).lineLimit(1)
                    }
                    if let album = track.album, !album.isEmpty {
                        Text(album).font(.system(size: 25)).opacity(0.75).lineLimit(1)
                    }
                    Text(track.source.title).font(.system(size: 19)).opacity(0.55)
                } else if let programme {
                    Text(programme.title).font(.system(size: 44, weight: .bold)).lineLimit(2)
                    Text("Until \(programme.endsAt.formatted(date: .omitted, time: .shortened))")
                        .font(.system(size: 25)).opacity(0.75)
                }
            }
            .accessibilityElement(children: .combine)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(height: 216, alignment: .topLeading)
            .padding(.top, 20)
            Label(KyroRadioTVText.status(player.state, note: player.transportNote), systemImage: statusSymbol)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(player.isPlaying ? KyroTheme.accentInk : Color.white.opacity(0.65))
                .lineLimit(2)
            if let deadline = sleep.deadline {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Label("Sleep in " + KyroRadioSleepTimer.remaining(until: deadline, now: context.date),
                          systemImage: "moon.zzz")
                        .font(.system(size: 21)).opacity(0.65)
                }
            }
        }
        .foregroundStyle(.white)
    }

    // MARK: Background

    private var background: some View {
        ZStack {
            KyroTheme.background
            if let art = player.trackArtwork ?? player.station?.favicon.flatMap(KyroRadioArtworkAddress.secure) {
                AsyncImageView(url: art.absoluteString, targetSize: CGSize(width: 480, height: 480),
                               contentMode: .fill, placeholderStyle: .clear, placeholderSymbol: nil)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .blur(radius: 80)
                    .opacity(0.55)
                    .id(art)
            }
            LinearGradient(colors: [Color.black.opacity(0.25), Color.black.opacity(0.72)],
                           startPoint: .topTrailing, endPoint: .bottomLeading)
        }
        .accessibilityHidden(true)
    }

    // MARK: Details

    private func details(_ station: KyroRadioStation) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                TVRadioBrandPlate(brand: .of(station), cornerRadius: 8).frame(width: 48, height: 48)
                Text(KyroRadioStationPresentation.source(station))
                    .font(.system(size: 26, weight: .bold)).foregroundStyle(.white)
                if let position = navigator.positionText {
                    Text("· " + position).font(.system(size: 22)).foregroundStyle(Color.white.opacity(0.6))
                }
            }
            Text(KyroRadioStationPresentation.title(station))
                .font(.system(size: 28, weight: .semibold)).foregroundStyle(Color.white.opacity(0.85)).lineLimit(1)
            song(station).padding(.top, 34)
            Label(KyroRadioTVText.status(player.state, note: player.transportNote), systemImage: statusSymbol)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(player.isPlaying ? KyroTheme.accentInk : Color.white.opacity(0.6))
                .padding(.top, 18)
            if let deadline = sleep.deadline {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Label("Sleep in " + KyroRadioSleepTimer.remaining(until: deadline, now: context.date),
                          systemImage: "moon.zzz")
                        .font(.system(size: 21)).foregroundStyle(Color.white.opacity(0.6))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var statusSymbol: String {
        switch player.state {
        case .playing: "waveform"
        case .connecting, .reconnecting: "antenna.radiowaves.left.and.right"
        case .paused, .idle: "pause.circle"
        case .failed: "exclamationmark.triangle"
        }
    }

    /// The song when one is known; otherwise the programme or the station's genres. Each line only
    /// when its value is real.
    @ViewBuilder
    private func song(_ station: KyroRadioStation) -> some View {
        if let track = KyroRadioStationPresentation.track(player.track, station: station) {
            VStack(alignment: .leading, spacing: 8) {
                Text(track.title).font(.system(size: 50, weight: .bold)).foregroundStyle(.white)
                    .lineLimit(2).minimumScaleFactor(0.75)
                let byline = [track.artist, track.album].compactMap { $0 }.filter { !$0.isEmpty }
                if !byline.isEmpty {
                    Text(byline.joined(separator: " – "))
                        .font(.system(size: 27)).foregroundStyle(Color.white.opacity(0.85)).lineLimit(2)
                }
                Text(track.source.title).font(.system(size: 19, weight: .medium)).foregroundStyle(Color.white.opacity(0.5))
            }
            .accessibilityElement(children: .combine)
        } else if let programme = player.currentProgramme {
            VStack(alignment: .leading, spacing: 8) {
                Text(programme.title).font(.system(size: 44, weight: .bold)).foregroundStyle(.white).lineLimit(2)
                Text("Until \(programme.endsAt.formatted(date: .omitted, time: .shortened))")
                    .font(.system(size: 25)).foregroundStyle(Color.white.opacity(0.7))
            }
        } else {
            let info = KyroRadioTVText.details(station)
            let tags = station.tags.prefix(5).map { $0.capitalized }.joined(separator: " · ")
            Text(info.isEmpty ? tags : info)
                .font(.system(size: 25)).foregroundStyle(Color.white.opacity(0.7)).lineLimit(2)
        }
    }

    // MARK: Controls

    /// Compact, under the artwork. Previous and Next change station; there is no song skip on a
    /// live stream.
    private func controls(_ station: KyroRadioStation) -> some View {
        let isFavorite = library.isFavorite(station.id)
        return HStack(spacing: 18) {
            control(player.isActive ? "Pause" : (player.state.isFailure ? "Retry" : "Play"),
                    symbol: player.isActive ? "pause.fill" : "play.fill", id: "play") { player.togglePlayPause() }
            control("Previous Station", symbol: "backward.fill", id: "previous") { navigator.step(-1) }
                .disabled(navigator.neighbor(-1) == nil)
            control("Next Station", symbol: "forward.fill", id: "next") { navigator.step(1) }
                .disabled(navigator.neighbor(1) == nil)
            control(isFavorite ? "Remove Favorite" : "Favorite", symbol: isFavorite ? "heart.fill" : "heart",
                    id: "favorite") { library.toggleFavorite(station) }
            control("Sleep Timer", symbol: "moon.zzz", id: "sleep") { showsSleep = true }
            control("Stop Radio", symbol: "stop.fill", id: "stop") { player.stop(); dismiss() }
        }
        .focusSection()
    }

    private func control(_ title: String, symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 26, weight: .semibold)).frame(width: 64, height: 64)
        }
        .buttonStyle(TVRadioControlStyle(isPrimary: id == "play"))
        .focused($focus, equals: id)
        .accessibilityLabel(title)
        .overlay(alignment: .bottom) {
            if focus == id {
                Text(title).font(.system(size: 20, weight: .semibold)).fixedSize().offset(y: 40)
                    .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder
    private func stationSongs(_ station: KyroRadioStation) -> some View {
        let entries = Array(songs.entries.filter { $0.stationID == station.id }.prefix(8))
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Heard on this station").font(.system(size: 23, weight: .semibold)).foregroundStyle(Color.white.opacity(0.75))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 24) {
                        ForEach(entries) { entry in TVRadioSongTile(entry: entry) }
                    }
                    .padding(.vertical, 10)
                }
                .scrollClipDisabled()
            }
            .padding(.top, 20)
            .focusSection()
        }
    }
}

private struct TVRadioControlStyle: ButtonStyle {
    let isPrimary: Bool
    @Environment(\.isFocused) private var isFocused
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isFocused ? TVKyroFocus.focusedInk : .white)
            .background(isFocused ? Color.white : Color.white.opacity(isPrimary ? 0.24 : 0.12), in: Circle())
            .opacity(isEnabled ? 1 : 0.35)
            .scaleEffect(isFocused ? 1.12 : 1)
            .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}

extension KyroRadioPlaybackState {
    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}
#endif
