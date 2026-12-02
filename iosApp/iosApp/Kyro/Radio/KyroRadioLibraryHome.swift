#if os(iOS)
import NukeUI
import SwiftUI

// Build 155: the personalized Radio Library (Library first, like Podcasts).
// Recently Played Stations (two-column grid), Favorite Stations (large
// shelf), Recently Played Songs, then the music sources and destinations.
// Entering Library never starts audio; every tile plays only when tapped.

struct KyroRadioLibraryPersonalSections: View {
    let open: (KyroRadioShelfLink) -> Void
    let showHistory: () -> Void
    @State private var iptvFavorites: [KyroRadioStation] = []
    @State private var report: KyroRadioActivityReport?
    private let layout = KyroRadioLibraryLayoutStore.shared
    private let music = KyroIPTVMusicLibrary.shared
    private let activity = KyroRadioActivityRecorder.shared

    var body: some View {
        Group {
            ForEach(layout.layout.visible) { section in
                switch section {
                case .recentStations: KyroRadioRecentStationsGrid()
                case .favoriteStations: KyroRadioFavoriteStationsShelf(iptv: iptvFavorites) { open(.favoriteStations) }
                case .collections: KyroRadioCollectionsShelf(open: open)
                case .recentSongs: KyroRadioRecentSongsPreview { open(.recentSongs) }
                case .sources: KyroRadioLibraryDestinations(open: open, showHistory: showHistory)
                case .mostListened, .favoriteGenres, .statistics:
                    KyroRadioLibraryPersonalization(section: section, report: report, iptvFavorites: iptvFavorites, open: open)
                }
            }
        }
        .task(id: "\(LiveTVService.shared.favoriteChannelIDs.count)|\(music.revision)|\(LiveTVService.shared.channelCatalogRevision)") {
            iptvFavorites = await music.favoriteStations()
        }
        .task(id: "\(music.revision)|\(LiveTVService.shared.channelCatalogRevision)") {
            await music.reconcileLegacyHistory()
        }
        .task(id: activity.revision) {
            let snapshot = try? await activity.report(.all)
            if !Task.isCancelled { report = snapshot }
        }
    }
}

private extension View {
    func kyroLibraryRow() -> some View {
        listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

// MARK: - Recently Played Stations

/// Up to eight distinct stations from Radio and IPTV music history, two per row.
struct KyroRadioRecentStationsGrid: View {
    private let library = KyroRadioLibrary.shared
    private let music = KyroIPTVMusicLibrary.shared

    private enum Item: Identifiable {
        case radio(KyroRadioStation)
        case iptv(KyroIPTVHistoryEntry)
        var id: String { switch self { case .radio(let s): s.id; case .iptv(let e): e.channelID } }
    }

    var body: some View {
        let radio = Dictionary(library.history.map { ($0.id, $0.station) }, uniquingKeysWith: { a, _ in a })
        let iptv = Dictionary(music.history.map { ($0.channelID, $0) }, uniquingKeysWith: { a, _ in a })
        let ids = KyroRadioLibraryShelves.recent(library.history.map { .init(id: $0.id, date: $0.date) },
                                                 music.history.map { .init(id: $0.channelID, date: $0.date) })
        let items: [Item] = ids.compactMap { id in radio[id].map(Item.radio) ?? iptv[id].map(Item.iptv) }
        let stations = library.history.map(\.station)
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                KyroAudioShelfHeader(title: KyroRadioLibrarySection.recentStations.title)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(items) { item in
                        switch item {
                        case .radio(let station):
                            KyroRadioRecentCell(name: KyroRadioStationPresentation.title(station), logo: station.favicon,
                                                collection: nil, stationID: station.id) {
                                KyroRadioStationNavigator.shared.play(
                                    station, in: KyroRadioStationContext(title: "Recently Played", stations: stations))
                            }
                            .contextMenu { KyroRadioAddToCollectionMenu(station: station) }
                        case .iptv(let entry):
                            KyroRadioRecentCell(name: KyroRadioStationPresentation.cleanName(entry.name, collection: entry.collection),
                                                logo: entry.logo, collection: entry.collection, stationID: entry.channelID) {
                                Task { await music.play(channelID: entry.channelID) }
                            }
                            .contextMenu { KyroRadioAddToCollectionMenu(station: KyroRadioCollectionActions.station(for: entry)) }
                        }
                    }
                }
                .padding(.horizontal, 20)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(KyroRadioLibrarySection.recentStations.title)
            .kyroLibraryRow()
        }
    }
}

private struct KyroRadioRecentCell: View {
    let name: String
    let logo: URL?
    let collection: KyroMusicCollection?
    let stationID: String
    let play: () -> Void
    private let player = KyroRadioPlayer.shared

    var body: some View {
        let current = player.station?.id == stationID
        Button(action: play) {
            HStack(spacing: 8) {
                KyroRadioSourceArtwork(url: logo, collection: collection, size: 52, decodeSize: 104)
                    .clipShape(.rect(cornerRadius: 6))
                Text(name).font(.subheadline.weight(.semibold)).lineLimit(2).allowsTightening(true)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(current ? KyroTheme.accentInk : KyroTheme.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if current && player.isPlaying {
                    Image(systemName: "waveform").font(.caption.bold()).foregroundStyle(KyroTheme.accentInk)
                        .padding(.trailing, 6).accessibilityHidden(true)
                }
            }
            .frame(height: 52)
            .background(KyroModernStyle.card(cornerRadius: 8))
            .clipShape(.rect(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Play \(name)")
    }
}

// MARK: - Favorite Stations

/// Radio favorites and favorite IPTV music channels, large artwork.
struct KyroRadioFavoriteStationsShelf: View {
    let iptv: [KyroRadioStation]
    let seeAll: () -> Void
    static let limit = 20
    private let library = KyroRadioLibrary.shared

    var body: some View {
        let stations = library.favorites.map(\.station) + iptv
        VStack(alignment: .leading, spacing: 10) {
            KyroAudioShelfHeader(title: KyroRadioLibrarySection.favoriteStations.title,
                                 caption: stations.isEmpty ? nil : "\(stations.count) saved",
                                 seeAll: stations.isEmpty ? nil : seeAll)
            if stations.isEmpty {
                Text("Tap the heart on a station or music channel to keep it here.")
                    .font(.footnote).foregroundStyle(KyroSignature.secondary).padding(.horizontal, 20)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(stations.prefix(Self.limit)) { station in
                            KyroRadioStationTile(station: station, size: 140)
                        }
                        .kyroRadioContext("Favorites", stations)
                    }
                    .padding(.horizontal, 20)
                }
                .scrollIndicators(.hidden)
            }
        }
        .kyroLibraryRow()
    }
}

// MARK: - Recently Played Songs

struct KyroRadioRecentSongsPreview: View {
    let seeAll: () -> Void
    static let limit = 4
    private let songs = KyroRadioSongHistory.shared

    var body: some View {
        let recent = Array(songs.entries.prefix(Self.limit))
        if !recent.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                KyroAudioShelfHeader(title: KyroRadioLibrarySection.recentSongs.title, caption: "From station metadata", seeAll: seeAll)
                ForEach(recent) { entry in
                    KyroRadioSongRow(entry: entry).padding(.horizontal, 20)
                }
            }
            .kyroLibraryRow()
        }
    }
}

/// One observed song. Not a play button: a live station can't replay it.
struct KyroRadioSongRow: View {
    let entry: KyroRadioSongEntry
    private let library = KyroRadioLibrary.shared
    private let music = KyroIPTVMusicLibrary.shared

    var body: some View {
        HStack(spacing: 12) {
            artwork
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).font(.body.weight(.semibold)).foregroundStyle(KyroTheme.textPrimary).lineLimit(2)
                if let line = [entry.artist, entry.album].compactMap({ $0 }).joined(separator: " · ").nilIfEmpty {
                    Text(line).font(.subheadline).foregroundStyle(KyroTheme.textSecondary).lineLimit(1)
                }
                Text("\(entry.stationName) · \(entry.sourceTitle) · \(entry.date.formatted(.relative(presentation: .named)))")
                    .font(.caption).foregroundStyle(KyroTheme.textSecondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .contextMenu {
            if let station = radioStation {
                Button("Play \(entry.stationName) Live", systemImage: "dot.radiowaves.left.and.right") {
                    KyroRadioStationNavigator.shared.play(station, in: nil)
                }
            } else if iptvEntry != nil {
                Button("Play \(entry.stationName) Live", systemImage: "dot.radiowaves.left.and.right") {
                    Task { await music.play(channelID: entry.stationID) }
                }
            }
            Button("Copy Song", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = [entry.artist, entry.title].compactMap { $0 }.joined(separator: " – ")
            }
        }
    }

    private var radioStation: KyroRadioStation? {
        (library.history + library.favorites).first { $0.id == entry.stationID }?.station
    }

    private var iptvEntry: KyroIPTVHistoryEntry? { music.history.first { $0.channelID == entry.stationID } }

    @ViewBuilder private var artwork: some View {
        if let url = entry.artwork {
            LazyImage(url: url) { state in
                if let image = state.image { image.resizable().scaledToFill() } else { KyroModernStyle.surface }
            }
            .frame(width: 48, height: 48).clipShape(.rect(cornerRadius: 6))
            .accessibilityHidden(true)
        } else if let station = radioStation {
            KyroRadioArtwork(station: station, size: 48).accessibilityHidden(true)
        } else if let iptv = iptvEntry {
            KyroRadioSourceArtwork(url: iptv.logo, collection: iptv.collection, size: 48, decodeSize: 96).accessibilityHidden(true)
        } else {
            Image(systemName: "music.note").font(.title3).foregroundStyle(KyroTheme.textSecondary)
                .frame(width: 48, height: 48).background(KyroModernStyle.card(cornerRadius: 6))
                .accessibilityHidden(true)
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// The full log: search, filter by source, remove or clear.
struct KyroRadioRecentSongsPage: View {
    @Environment(\.nowPlayingShelfCoversPushedPages) private var shelfCoversPushedPages
    @State private var text = ""
    @State private var source: String?
    @State private var confirmingClear = false
    private let songs = KyroRadioSongHistory.shared
    private let settings = KyroRadioTrackSettings.shared

    var body: some View {
        let shown = KyroRadioSongLog.filter(songs.entries, text: text, source: source)
        List {
            if songs.entries.isEmpty {
                ContentUnavailableView("No Songs Yet", systemImage: "music.note.list", description: Text(
                    settings.preferences.recordSongs
                        ? "When a station names the song it’s playing, the song appears here. Many stations don’t send song details."
                        : "Recently Played Songs is off in Radio Settings."))
                    .listRowBackground(Color.clear)
            } else if shown.isEmpty {
                ContentUnavailableView.search(text: text).listRowBackground(Color.clear)
            }
            ForEach(shown) { entry in
                KyroRadioSongRow(entry: entry)
                    .listRowBackground(Color.clear)
                    .swipeActions { Button("Remove", role: .destructive) { songs.remove(entry.id) } }
            }
            if !songs.entries.isEmpty {
                Text("Songs Kyro saw in station metadata while you listened. Live stations can’t replay them. This list stays on this iPhone.")
                    .font(.footnote).foregroundStyle(KyroTheme.textSecondary).listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .siloPageBackground()
        .searchable(text: $text, prompt: "Song, artist, album or station")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !shelfCoversPushedPages { KyroRadioPageNowPlayingBar() }
        }
        .navigationTitle("Recently Played Songs")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Source", selection: $source) {
                        Text("All Sources").tag(String?.none)
                        ForEach(KyroRadioSongLog.sources(songs.entries), id: \.self) { Text($0).tag(String?.some($0)) }
                    }
                    Divider()
                    Button("Clear Songs…", systemImage: "trash", role: .destructive) { confirmingClear = true }
                        .disabled(songs.entries.isEmpty)
                    Divider()
                    KyroOpenSidebarMenuItem()
                } label: {
                    Image(systemName: source == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
                .accessibilityLabel("Filter and Clear")
            }
        }
        .confirmationDialog("Clear Recently Played Songs?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Clear Songs", role: .destructive) { songs.clear() }
        } message: {
            Text("This removes every song from this list. Station history is kept.")
        }
    }
}

// MARK: - All Favorite Stations

struct KyroRadioFavoriteStationsPage: View {
    @Environment(\.nowPlayingShelfCoversPushedPages) private var shelfCoversPushedPages
    @State private var text = ""

    var body: some View {
        List { KyroRadioFavoritesList(searchText: text) }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .siloPageBackground()
            .searchable(text: $text, prompt: "Search favorite stations")
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !shelfCoversPushedPages { KyroRadioPageNowPlayingBar() }
            }
            .navigationTitle("Favorite Stations")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
    }
}

// MARK: - Destinations

/// Music sources and every Library destination, so nothing moved out of reach.
struct KyroRadioLibraryDestinations: View {
    let open: (KyroRadioShelfLink) -> Void
    let showHistory: () -> Void
    private let music = KyroIPTVMusicLibrary.shared

    var body: some View {
        KyroRadioSourcesShelf(openInternetRadio: { open(.directory(title: "Internet Radio", query: .worldwide())) },
                              openCollection: { open(.collection($0)) },
                                      openCustom: { open(.customSource($0)) })
        VStack(spacing: 0) {
            link("All Favorite Stations", "heart") { open(.favoriteStations) }
            divider
            link("My Collections", "rectangle.stack") { open(.collections) }
            divider
            link("Recently Played Songs", "music.note.list") { open(.recentSongs) }
            divider
            link("Listening History", "clock") { showHistory() }
            if music.availableCollections.isEmpty {
                divider
                link("Internet Radio", "dot.radiowaves.left.and.right") { open(.directory(title: "Internet Radio", query: .worldwide())) }
            }
        }
        .background(KyroModernStyle.card(cornerRadius: 14))
        .padding(.horizontal, 20)
        .kyroLibraryRow()
    }

    private var divider: some View { Divider().overlay(Color.white.opacity(0.08)).padding(.leading, 52) }

    private func link(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(KyroTheme.accentInk).frame(width: 24)
                Text(title).font(.body).foregroundStyle(KyroTheme.textPrimary)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(KyroTheme.textSecondary)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
#endif
