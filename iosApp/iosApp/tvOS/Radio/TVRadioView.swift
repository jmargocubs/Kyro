#if os(tvOS)
import SwiftUI

/// Which optional Home rows Marquee shows. Both default on; each row also hides itself when it has
/// nothing to show.
@MainActor @Observable
final class KyroTVHomeRows {
    static let shared = KyroTVHomeRows()
    private static let radioKey = "kyrox.tv.home.radioRow.v1"
    private static let letterboxdKey = "kyrox.tv.home.letterboxdRow.v1"
    @ObservationIgnored private let defaults: UserDefaults

    var showsRadio: Bool { didSet { defaults.set(showsRadio, forKey: Self.radioKey) } }
    var showsLetterboxd: Bool { didSet { defaults.set(showsLetterboxd, forKey: Self.letterboxdKey) } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        showsRadio = defaults.object(forKey: Self.radioKey) as? Bool ?? true
        showsLetterboxd = defaults.object(forKey: Self.letterboxdKey) as? Bool ?? true
    }
}

/// The Radio tab. It opens on the playing station when there is one, then the sources, the
/// listener's own stations, genres, popular stations near the saved region and recent songs.
///
/// Focus is a native graph: one focus section per row. The controls row (Search, Library,
/// Statistics, Manage) is always present, so the page has a focus owner while rows load.
struct TVRadioView: View {
    let focusRequest: Int
    let returnFocusRequest: Int
    let isTopMenuFocused: Bool

    @Environment(AppRouter.self) private var router
    @State private var player = KyroRadioPlayer.shared
    @State private var library = KyroRadioLibrary.shared
    @State private var music = KyroIPTVMusicLibrary.shared
    @State private var custom = KyroRadioCustomSources.shared
    @State private var songs = KyroRadioSongHistory.shared
    @State private var popular: [KyroRadioStation] = []
    @State private var popularFailed = false
    @State private var lastFocused: String?
    @FocusState private var focus: String?

    private static let shelfLimit = 20

    /// Where focus lands when the page is entered from the top menu. Only a programmatic write
    /// uses it; no focus section names a target outside itself (see `TVRadioFocusPlan`).
    private var entryTarget: String { TVRadioFocusPlan.pageEntry(hasSession: player.hasSession) }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: TVRadioLayout.pageSpacing) {
                VStack(alignment: .leading, spacing: 28) {
                    TVRadioPageHeader(title: "Radio", subtitle: "Live stations, music channels, and your favorites.")
                    if player.hasSession, let station = player.station {
                        TVRadioNowPlayingHero(station: station, focus: $focus)
                    }
                    controls
                }
                .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
                sources
                TVRadioStationShelf(title: "Favorites", stations: Array(music.unifiedFavorites.map(\.station).prefix(Self.shelfLimit)),
                                    focus: $focus,
                                    trailing: music.unifiedFavorites.count > Self.shelfLimit
                                        ? ("See All", { router.navigate(to: .kyroTV(.radioLibrary)) }) : nil)
                TVRadioStationShelf(title: "Recently Played", stations: Array(music.combinedRecentStations.prefix(Self.shelfLimit)),
                                    focus: $focus)
                genres
                popularShelf
                recentSongs
            }
            .padding(.top, TVTopMenuLayout.contentTopInset)
            .padding(.bottom, 80)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .tvEdgeToEdgeScroll(topRoom: 0)
        .modifier(TVMenuEntryScroll(request: focusRequest, isTopMenuFocused: isTopMenuFocused) { _ in
            guard !isTopMenuFocused else { return }
            focus = entryTarget
        })
        .background { TVKyroAmbientBackdrop() }
        .tvObserveFocus("Radio", value: focus)
        .onChange(of: focus) { _, value in if let value { lastFocused = value } }
        .onChange(of: returnFocusRequest) { _, _ in
            guard !isTopMenuFocused, let lastFocused else { return }
            focus = lastFocused.hasPrefix("hero.") && !player.hasSession ? "control.search" : lastFocused
        }
        .task {
            await music.refresh()
            await custom.hydrate(refresh: true)
        }
        .task(id: library.preferences) { await loadPopular() }
    }

    // MARK: Controls

    private var controls: some View {
        HStack(spacing: 18) {
            control("Search", "magnifyingglass", id: "control.search") { router.navigate(to: .kyroTV(.radioSearch)) }
            control("Library", "heart", id: "control.library") { router.navigate(to: .kyroTV(.radioLibrary)) }
            control("Statistics", "chart.bar", id: "control.stats") { router.navigate(to: .kyroTV(.radioStatistics)) }
            control("Manage", "slider.horizontal.3", id: "control.manage") { router.navigate(to: .kyroTV(.radioManage)) }
        }
        .padding(.vertical, 8)
        // Experimental 6: this row's default is its own first control. It used to name
        // "hero.open" while a station played; that target lives in the Now Playing section above,
        // so every Down into this row was sent straight back up and focus never left Now Playing,
        // Pause and Stop.
        .defaultFocus($focus, TVRadioFocusPlan.controlsEntry, priority: .userInitiated)
        .focusSection()
    }

    private func control(_ title: String, _ symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: symbol) }
            .buttonStyle(TVKyroChipStyle(fontSize: 27, minHeight: 66, horizontalPadding: 30))
            .focused($focus, equals: id)
    }

    // MARK: Sources

    private var sources: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Sources").font(.siloHeadline).foregroundStyle(Color.siloOnSurface)
                .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: TVRadioLayout.rowSpacing) {
                    TVRadioSourceCard(brand: .internetRadio, subtitle: "Radio Browser · worldwide",
                                      action: { router.navigate(to: .kyroTV(.radioSource("internet"))) },
                                      focus: $focus, focusID: "source.internet")
                    ForEach(custom.sources.filter(\.enabled)) { source in
                        let count = custom.stationsBySource[source.id]?.count ?? 0
                        TVRadioSourceCard(brand: source.brand,
                                          subtitle: custom.refreshing.contains(source.id) ? "Updating…"
                                              : count > 0 ? "\(count.formatted()) stations" : "Not loaded yet",
                                          action: { router.navigate(to: .kyroTV(.radioSource("custom:" + source.id.uuidString))) },
                                          focus: $focus, focusID: "source.custom." + source.id.uuidString)
                    }
                    ForEach(music.availableCollections) { collection in
                        TVRadioSourceCard(brand: .music(collection),
                                          subtitle: "\(music.count(collection).formatted()) channels · " + music.providerNames(collection).joined(separator: ", "),
                                          action: { router.navigate(to: .kyroTV(.radioSource("iptv:" + collection.rawValue))) },
                                          focus: $focus, focusID: "source.iptv." + collection.rawValue)
                    }
                    if custom.sources.isEmpty {
                        Button { router.navigate(to: .kyroTV(.radioManage)) } label: {
                            VStack(spacing: 12) {
                                Image(systemName: "plus").font(.system(size: 40, weight: .semibold))
                                Text("Add a Source").font(.system(size: 24, weight: .semibold))
                            }
                            .foregroundStyle(KyroTheme.textSecondary)
                            .frame(width: TVRadioLayout.sourceCardWidth, height: TVRadioLayout.sourceCardWidth * 0.56)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        }
                        .buttonStyle(TVKyroCardFocusStyle(cornerRadius: 18))
                        .focused($focus, equals: "source.add")
                    }
                }
                .padding(.vertical, SiloTheme.Skyline.rowBandCardVerticalPadding)
            }
            .contentMargins(.horizontal, TVScreenLayout.pageHorizontalInset, for: .scrollContent)
            .scrollClipDisabled()
            if music.isBuilding {
                Text("Finding music channels in your Live TV providers…")
                    .font(.system(size: 22)).foregroundStyle(KyroTheme.textSecondary)
                    .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
            }
        }
        .focusSection()
    }

    // MARK: Genres

    private var genres: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Genres").font(.siloHeadline).foregroundStyle(Color.siloOnSurface)
                .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 18) {
                    ForEach(KyroRadioGenre.allCases) { genre in
                        Button { router.navigate(to: .kyroTV(.radioGenre(genre.rawValue))) } label: {
                            Label(genre.title, systemImage: genre.symbol)
                        }
                        .buttonStyle(TVKyroChipStyle(fontSize: 25, minHeight: 62))
                        .focused($focus, equals: "genre." + genre.rawValue)
                    }
                }
                .padding(.vertical, 10)
            }
            .contentMargins(.horizontal, TVScreenLayout.pageHorizontalInset, for: .scrollContent)
            .scrollClipDisabled()
        }
        .focusSection()
    }

    // MARK: Popular near you

    @ViewBuilder
    private var popularShelf: some View {
        let title = "Popular in " + library.preferences.regionTitle
        if !popular.isEmpty {
            TVRadioStationShelf(title: title, stations: popular, focus: $focus,
                                trailing: ("See All", { router.navigate(to: .kyroTV(.radioSource("internet"))) }))
        } else if popularFailed {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.siloHeadline).foregroundStyle(Color.siloOnSurface)
                Text("Radio Browser didn’t answer. Your own stations and sources still work.")
                    .font(.system(size: 24)).foregroundStyle(KyroTheme.textSecondary)
            }
            .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
        }
    }

    private func loadPopular() async {
        do {
            let stations = try await KyroRadioBrowserClient.shared.stations(library.preferences.discoveryQuery, offset: 0, limit: 24)
            guard !Task.isCancelled else { return }
            popular = stations
            popularFailed = false
        } catch {
            guard !Task.isCancelled else { return }
            popularFailed = popular.isEmpty
        }
    }

    // MARK: Songs

    @ViewBuilder
    private var recentSongs: some View {
        let entries = Array(songs.entries.prefix(12))
        if KyroRadioTrackSettings.shared.preferences.recordSongs, !entries.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Recently Played Songs").font(.siloHeadline).foregroundStyle(Color.siloOnSurface)
                    .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 28) {
                        ForEach(entries) { entry in TVRadioSongTile(entry: entry) }
                    }
                    .padding(.vertical, SiloTheme.Skyline.rowBandCardVerticalPadding)
                }
                .contentMargins(.horizontal, TVScreenLayout.pageHorizontalInset, for: .scrollContent)
                .scrollClipDisabled()
            }
            .focusSection()
        }
    }
}

/// The playing station at the top of the Radio page: one press opens the full-screen player.
struct TVRadioNowPlayingHero: View {
    let station: KyroRadioStation
    var focus: FocusState<String?>.Binding

    @State private var player = KyroRadioPlayer.shared

    var body: some View {
        HStack(alignment: .center, spacing: 40) {
            TVRadioArtwork(station: station, size: 220, override: player.trackArtwork)
            VStack(alignment: .leading, spacing: 10) {
                Label(KyroRadioTVText.status(player.state, note: player.transportNote),
                      systemImage: player.isPlaying ? "waveform" : "pause.circle")
                    .font(.system(size: 23, weight: .semibold))
                    .foregroundStyle(player.isPlaying ? KyroTheme.accentInk : KyroTheme.textSecondary)
                Text(KyroRadioStationPresentation.title(station))
                    .font(.system(size: 40, weight: .bold)).foregroundStyle(Color.siloOnSurface).lineLimit(1)
                if let track = KyroRadioStationPresentation.track(player.track, station: station) {
                    Text([track.title, track.artist].compactMap(\.self).joined(separator: " — "))
                        .font(.system(size: 27, weight: .medium)).foregroundStyle(Color.siloOnSurface).lineLimit(1)
                }
                Text(KyroRadioTVText.details(station))
                    .font(.system(size: 22)).foregroundStyle(KyroTheme.textSecondary).lineLimit(1)
                HStack(spacing: 18) {
                    Button { player.isShowingNowPlaying = true } label: { Label("Now Playing", systemImage: "rectangle.expand.vertical") }
                        .buttonStyle(TVKyroActionStyle(isPrimary: true))
                        .focused(focus, equals: "hero.open")
                    Button { player.togglePlayPause() } label: {
                        Label(player.isActive ? "Pause" : "Play", systemImage: player.isActive ? "pause.fill" : "play.fill")
                    }
                    .buttonStyle(TVKyroActionStyle())
                    .focused(focus, equals: "hero.toggle")
                    Button { player.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                        .buttonStyle(TVKyroActionStyle())
                        .focused(focus, equals: "hero.stop")
                }
                .padding(.top, 8)
            }
        }
        .padding(28)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .defaultFocus(focus, TVRadioFocusPlan.heroEntry)
        .focusSection()
    }
}

/// One Recently Played Songs entry. Read-only: it takes focus so the row can be scrolled.
struct TVRadioSongTile: View {
    let entry: KyroRadioSongEntry

    var body: some View {
        HStack(spacing: 18) {
            Group {
                if let artwork = KyroRadioAlbumArtPolicy.displayable(entry.artwork).flatMap(KyroRadioArtworkAddress.secure) {
                    AsyncImageView(url: artwork.absoluteString, targetSize: CGSize(width: 96, height: 96),
                                   contentMode: .fill, placeholderStyle: .clear, placeholderSymbol: "music.note")
                } else {
                    Image(systemName: "music.note").font(.system(size: 34)).foregroundStyle(KyroTheme.textSecondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.white.opacity(0.08))
                }
            }
            .frame(width: 96, height: 96)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.title).font(.system(size: 24, weight: .semibold)).foregroundStyle(Color.siloOnSurface)
                Text(entry.artist ?? entry.stationName).font(.system(size: 21)).foregroundStyle(KyroTheme.textSecondary)
                Text("\(entry.stationName) · \(entry.date.formatted(date: .omitted, time: .shortened))")
                    .font(.system(size: 19)).foregroundStyle(KyroTheme.textSecondary.opacity(0.8))
            }
            .lineLimit(1)
        }
        .frame(width: 440, alignment: .leading)
        .padding(14)
        .tvReadableRowFocus()
        .accessibilityElement(children: .combine)
    }
}
#endif
