#if os(tvOS)
import SwiftUI

/// Radio's full-screen player, over whatever page is open. Back closes it; Radio keeps playing.
///
/// Left: the song's album art when one was matched confidently, otherwise the station's logo on its
/// brand plate. Right: the source, the station, the song with where it came from, the programme
/// when the guide has one, and the controls. Below: songs heard on this station. The background is
/// the artwork, blurred and darkened; it changes only when the artwork does. No visualizer.
struct TVRadioNowPlayingView: View {
    @State private var player = KyroRadioPlayer.shared
    @State private var navigator = KyroRadioStationNavigator.shared
    @State private var sleep = KyroRadioSleepTimer.shared
    @State private var songs = KyroRadioSongHistory.shared
    @State private var library = KyroRadioLibrary.shared
    @State private var showsSleep = false
    @FocusState private var focus: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            background
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Label("Now Playing", systemImage: "waveform")
                        .font(.system(size: 28, weight: .semibold)).foregroundStyle(KyroTheme.accentInk)
                    Spacer()
                    Button("Back to Browsing") { dismiss() }
                        .buttonStyle(TVKyroActionStyle())
                        .focused($focus, equals: "close")
                }
                .focusSection()
                if let station = player.station {
                    ScrollView {
                        content(station).padding(.bottom, 48)
                    }
                    .scrollClipDisabled()
                    .focusSection()
                } else {
                    TVRadioStatus(symbol: "radio", title: "Nothing is playing")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .padding(.horizontal, 120)
            .padding(.top, 62)
        }
        .ignoresSafeArea()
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

    // MARK: Background

    private var background: some View {
        ZStack {
            KyroTheme.background
            if let art = player.trackArtwork ?? player.station?.favicon.flatMap(KyroRadioArtworkAddress.secure) {
                AsyncImageView(url: art.absoluteString, targetSize: CGSize(width: 480, height: 480),
                               contentMode: .fill, placeholderStyle: .clear, placeholderSymbol: nil)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .blur(radius: 70)
                    .opacity(0.45)
                    .id(art)
            }
            LinearGradient(colors: [KyroTheme.background.opacity(0.35), KyroTheme.background.opacity(0.92)],
                           startPoint: .top, endPoint: .bottom)
        }
        .accessibilityHidden(true)
    }

    // MARK: Content

    private func content(_ station: KyroRadioStation) -> some View {
        VStack(alignment: .leading, spacing: 34) {
            HStack(alignment: .center, spacing: 58) {
                TVRadioArtwork(station: station, size: 440, cornerRadius: 28, override: player.trackArtwork)
                    .shadow(color: .black.opacity(0.5), radius: 30, y: 16)
                details(station)
            }
            stationSongs(station)
        }
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func details(_ station: KyroRadioStation) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                TVRadioBrandPlate(brand: .of(station), cornerRadius: 10).frame(width: 64, height: 64)
                Text(KyroRadioStationPresentation.source(station))
                    .font(.system(size: 25, weight: .semibold)).foregroundStyle(KyroTheme.textSecondary)
                if let position = navigator.positionText {
                    Text("· " + position).font(.system(size: 23)).foregroundStyle(KyroTheme.textSecondary)
                }
            }
            Text(KyroRadioStationPresentation.title(station))
                .font(.system(size: 58, weight: .bold)).foregroundStyle(.white).lineLimit(2)
            let info = KyroRadioTVText.details(station)
            if !info.isEmpty {
                Text(info).font(.system(size: 24)).foregroundStyle(KyroTheme.textSecondary).lineLimit(1)
            }
            Label(KyroRadioTVText.status(player.state, note: player.transportNote),
                  systemImage: statusSymbol)
                .font(.system(size: 25, weight: .semibold))
                .foregroundStyle(player.isPlaying ? KyroTheme.accentInk : KyroTheme.textSecondary)
                .padding(.top, 6)
            song(station)
            if let programme = player.currentProgramme, player.track?.source != .guide {
                Text("On now: \(programme.title) · until \(programme.endsAt.formatted(date: .omitted, time: .shortened))")
                    .font(.system(size: 24)).foregroundStyle(KyroTheme.textSecondary).lineLimit(2)
            } else if player.track == nil, !station.tags.isEmpty {
                Text(station.tags.prefix(5).map { $0.capitalized }.joined(separator: " · "))
                    .font(.system(size: 23)).foregroundStyle(KyroTheme.textSecondary).lineLimit(1)
            }
            if let deadline = sleep.deadline {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Label("Sleep in " + KyroRadioSleepTimer.remaining(until: deadline, now: context.date), systemImage: "moon.zzz")
                        .font(.system(size: 23)).foregroundStyle(KyroTheme.textSecondary)
                }
            }
            controls(station).padding(.top, 18)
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

    @ViewBuilder
    private func song(_ station: KyroRadioStation) -> some View {
        if let track = KyroRadioStationPresentation.track(player.track, station: station) {
            VStack(alignment: .leading, spacing: 6) {
                Text(track.title).font(.system(size: 38, weight: .semibold)).foregroundStyle(.white).lineLimit(2)
                if let artist = track.artist {
                    Text(artist).font(.system(size: 30)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                }
                if let album = track.album {
                    Text(album).font(.system(size: 25)).foregroundStyle(KyroTheme.textSecondary).lineLimit(1)
                }
                Text(track.source.title).font(.system(size: 20, weight: .medium)).foregroundStyle(KyroTheme.textSecondary)
            }
            .padding(.top, 8)
            .accessibilityElement(children: .combine)
        }
    }

    private func controls(_ station: KyroRadioStation) -> some View {
        let isFavorite = library.isFavorite(station.id)
        return HStack(spacing: 20) {
            Button { player.togglePlayPause() } label: {
                Label(player.isActive ? "Pause" : (player.state.isFailure ? "Retry" : "Play"),
                      systemImage: player.isActive ? "pause.fill" : "play.fill")
            }
            .buttonStyle(TVKyroActionStyle(isPrimary: true))
            .focused($focus, equals: "play")
            Button { navigator.step(-1) } label: { Label("Previous", systemImage: "backward.fill").labelStyle(.iconOnly) }
                .buttonStyle(TVKyroActionStyle())
                .disabled(navigator.neighbor(-1) == nil)
                .focused($focus, equals: "previous")
                .accessibilityLabel("Previous station")
            Button { navigator.step(1) } label: { Label("Next", systemImage: "forward.fill").labelStyle(.iconOnly) }
                .buttonStyle(TVKyroActionStyle())
                .disabled(navigator.neighbor(1) == nil)
                .focused($focus, equals: "next")
                .accessibilityLabel("Next station")
            Button { library.toggleFavorite(station) } label: {
                Label(isFavorite ? "Favorited" : "Favorite", systemImage: isFavorite ? "heart.fill" : "heart")
            }
            .buttonStyle(TVKyroActionStyle())
            .focused($focus, equals: "favorite")
            Button { showsSleep = true } label: { Label("Sleep", systemImage: "moon.zzz").labelStyle(.iconOnly) }
                .buttonStyle(TVKyroActionStyle())
                .focused($focus, equals: "sleep")
                .accessibilityLabel("Sleep timer")
            Button { player.stop(); dismiss() } label: { Label("Stop", systemImage: "stop.fill").labelStyle(.iconOnly) }
                .buttonStyle(TVKyroActionStyle())
                .focused($focus, equals: "stop")
                .accessibilityLabel("Stop Radio")
        }
        .focusSection()
    }

    @ViewBuilder
    private func stationSongs(_ station: KyroRadioStation) -> some View {
        let entries = Array(songs.entries.filter { $0.stationID == station.id }.prefix(8))
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Heard on this station").font(.system(size: 27, weight: .semibold)).foregroundStyle(.white)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 24) {
                        ForEach(entries) { entry in TVRadioSongTile(entry: entry) }
                    }
                    .padding(.vertical, 14)
                }
                .scrollClipDisabled()
            }
            .focusSection()
        }
    }
}

extension KyroRadioPlaybackState {
    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}
#endif
