#if os(tvOS)
import SwiftUI

/// The frame every pushed Radio page shares: ambient background, safe-area insets and a vertical
/// scroll. Pushed pages have no top bar, so they start under the overscan inset.
struct TVRadioPushedPage<Content: View>: View {
    let focusName: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: TVRadioLayout.pageSpacing) {
                content()
            }
            .padding(.top, TVScreenLayout.overscan.top + 20)
            .padding(.bottom, 80)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollClipDisabled()
        .background { TVKyroAmbientBackdrop().ignoresSafeArea() }
    }
}

/// Routes a `KyroTVPage` Radio key to its page.
struct TVRadioRoutePage: View {
    let page: KyroTVPage

    var body: some View {
        switch page {
        case .radioSource(let key):
            if key == "internet" {
                TVRadioInternetPage()
            } else if key.hasPrefix("custom:"), let id = UUID(uuidString: String(key.dropFirst(7))) {
                TVRadioCustomSourcePage(sourceID: id)
            } else if key.hasPrefix("iptv:"), let collection = KyroMusicCollection(rawValue: String(key.dropFirst(5))) {
                TVRadioMusicCollectionPage(collection: collection)
            } else {
                TVRadioPushedPage(focusName: "RadioMissing") {
                    TVRadioStatus(symbol: "questionmark.circle", title: "This source isn’t available")
                }
            }
        case .radioGenre(let raw):
            if let genre = KyroRadioGenre(rawValue: raw) { TVRadioGenrePage(genre: genre) }
        case .radioSearch: TVRadioSearchPage()
        case .radioLibrary: TVRadioLibraryPage()
        case .radioStatistics: TVRadioStatisticsPage()
        case .radioManage: TVRadioManagePage()
        case .letterboxd: TVLetterboxdPage(member: nil)
        case .letterboxdMember(let name): TVLetterboxdPage(member: name)
        case .letterboxdManage: TVLetterboxdManagePage()
        }
    }
}

// MARK: - Shared pieces

/// A filter field for long station lists. The paired iPhone keyboard works here, as everywhere.
struct TVRadioFilterField: View {
    let prompt: String
    @Binding var text: String
    var focus: FocusState<String?>.Binding
    var focusID = "filter"

    var body: some View {
        TextField(prompt, text: $text)
            .font(.system(size: 27))
            .frame(maxWidth: 820)
            .focused(focus, equals: focusID)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
    }
}

/// "Show More" under a paged grid.
struct TVRadioShowMore: View {
    let isLoading: Bool
    let action: () -> Void
    var focus: FocusState<String?>.Binding

    var body: some View {
        HStack {
            if isLoading {
                ProgressView()
            } else {
                Button("Show More", action: action)
                    .buttonStyle(TVKyroChipStyle(fontSize: 26, minHeight: 64))
                    .focused(focus, equals: "more")
            }
        }
        .frame(maxWidth: .infinity)
        .focusSection()
    }
}

// MARK: - Internet Radio (Radio Browser)

struct TVRadioInternetPage: View {
    @State private var model = KyroRadioDiscoverModel()
    @State private var library = KyroRadioLibrary.shared
    @State private var text = ""
    @FocusState private var focus: String?

    var body: some View {
        TVRadioPushedPage(focusName: "RadioInternet") {
            VStack(alignment: .leading, spacing: 28) {
                TVRadioPageHeader(title: "Internet Radio",
                                  subtitle: "Stations listed by the Radio Browser community · \(library.preferences.regionTitle). Change the region in Manage.",
                                  brand: .internetRadio)
                TVRadioFilterField(prompt: "Filter by station name", text: $text, focus: $focus)
                    .focusSection()
            }
            .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
            content.padding(.horizontal, TVScreenLayout.pageHorizontalInset)
        }
        .defaultFocus($focus, model.stations.isEmpty ? "filter" : model.stations.first.map { TVRadioStationShelf.focusID("Internet Radio", $0) })
        .onAppear { model.loadIfNeeded(library.preferences.discoveryQuery) }
        .onChange(of: text) { _, value in
            var query = library.preferences.discoveryQuery
            query.text = value
            query.field = .name
            model.update(query, debounce: true)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle where model.stations.isEmpty, .loading where model.stations.isEmpty:
            TVRadioStatus(symbol: "radio", title: "Loading stations…", isLoading: true)
        case .failed(let message) where model.stations.isEmpty:
            TVRadioStatus(symbol: "wifi.exclamationmark", title: "Radio Browser didn’t answer", message: message,
                          action: ("Try Again", { model.retry() }))
        default:
            if model.stations.isEmpty {
                TVRadioStatus(symbol: "magnifyingglass", title: "No stations match",
                              message: "Try another name, or change the region in Manage.")
            } else {
                TVRadioStationGrid(title: "Internet Radio", stations: model.stations, focus: $focus)
                if model.canLoadMore, model.stations.count < KyroRadioDiscoverModel.maxStations {
                    TVRadioShowMore(isLoading: model.isLoadingMore, action: { model.loadMore() }, focus: $focus)
                }
            }
        }
    }
}

// MARK: - Custom M3U source

struct TVRadioCustomSourcePage: View {
    let sourceID: UUID

    @State private var custom = KyroRadioCustomSources.shared
    @State private var index: KyroRadioCustomSourceIndex?
    @State private var filter = KyroRadioCustomSourceIndex.Filter()
    @State private var results: [KyroRadioStation] = []
    @State private var visible = 60
    @FocusState private var focus: String?

    private var source: KyroRadioCustomSource? { custom.source(sourceID) }

    var body: some View {
        TVRadioPushedPage(focusName: "RadioCustom") {
            if let source {
                VStack(alignment: .leading, spacing: 28) {
                    TVRadioPageHeader(title: source.name, subtitle: subtitle(source), brand: source.brand)
                    HStack(spacing: 24) {
                        TVRadioFilterField(prompt: "Filter by name, city or state", text: $filter.text, focus: $focus)
                        Button {
                            Task { await custom.refresh(source) }
                        } label: { Label(custom.refreshing.contains(sourceID) ? "Updating…" : "Refresh", systemImage: "arrow.clockwise") }
                        .buttonStyle(TVKyroChipStyle())
                        .disabled(custom.refreshing.contains(sourceID))
                        .focused($focus, equals: "refresh")
                    }
                    .focusSection()
                    if let genres = index?.genres, !genres.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 16) {
                                chip("All", selected: filter.genre == nil) { filter.genre = nil }
                                ForEach(genres) { genre in
                                    chip(genre.title, selected: filter.genre == genre) { filter.genre = genre }
                                }
                            }
                            .padding(.vertical, 8)
                        }
                        .scrollClipDisabled()
                        .focusSection()
                    }
                }
                .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
                stations.padding(.horizontal, TVScreenLayout.pageHorizontalInset)
            } else {
                TVRadioStatus(symbol: "questionmark.circle", title: "This source was removed")
            }
        }
        .defaultFocus($focus, results.first.map { TVRadioStationShelf.focusID(source?.name ?? "", $0) } ?? "filter")
        .task(id: custom.revision) {
            if custom.stationsBySource[sourceID] == nil { await custom.hydrate(refresh: false) }
            index = await custom.index(for: sourceID)
            await apply()
        }
        .task(id: filter) {
            // Typing pauses before a 7,000-station list is filtered again.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            visible = 60
            await apply()
        }
    }

    private func subtitle(_ source: KyroRadioCustomSource) -> String {
        let count = custom.stationsBySource[sourceID]?.count ?? 0
        var parts = [count > 0 ? "\(count.formatted()) stations" : "No stations loaded yet"]
        if let error = custom.errors[sourceID] { parts.append(error) }
        if source.usesIHeartServices { parts.append("Song details from iHeartRadio’s now-playing service") }
        return parts.joined(separator: " · ")
    }

    private func apply() async {
        guard let index else { return }
        let filter = filter
        let found = await Task.detached(priority: .userInitiated) { index.stations(filter) }.value
        guard !Task.isCancelled else { return }
        results = found
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(TVKyroChipStyle(isSelected: selected, fontSize: 24, minHeight: 58))
            .focused($focus, equals: "genre." + title)
    }

    @ViewBuilder
    private var stations: some View {
        if index == nil {
            TVRadioStatus(symbol: "radio", title: "Loading stations…", isLoading: true)
        } else if results.isEmpty {
            TVRadioStatus(symbol: "magnifyingglass",
                          title: (custom.stationsBySource[sourceID] ?? []).isEmpty ? "No stations yet" : "No stations match",
                          message: (custom.stationsBySource[sourceID] ?? []).isEmpty
                              ? "Refresh the source to download its playlist." : "Try another name or genre.")
        } else {
            TVRadioStationGrid(title: source?.name ?? "", stations: Array(results.prefix(visible)), focus: $focus)
            if results.count > visible {
                TVRadioShowMore(isLoading: false, action: { visible += 60 }, focus: $focus)
            }
        }
    }
}

// MARK: - IPTV music collection

struct TVRadioMusicCollectionPage: View {
    let collection: KyroMusicCollection

    @State private var music = KyroIPTVMusicLibrary.shared
    @State private var text = ""
    @State private var visible = 60
    @FocusState private var focus: String?

    var body: some View {
        let stations = music.stations(in: collection, matching: text, limit: visible + 1)
        TVRadioPushedPage(focusName: "RadioIPTV") {
            VStack(alignment: .leading, spacing: 28) {
                TVRadioPageHeader(title: collection.title,
                                  subtitle: collection.subtitle + " · " + music.providerNames(collection).joined(separator: ", ")
                                      + (collection == .siriusXM ? " · Song listings from XMPlaylist are marked unconfirmed." : ""),
                                  brand: .music(collection))
                TVRadioFilterField(prompt: "Filter channels", text: $text, focus: $focus).focusSection()
            }
            .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
            Group {
                if music.isBuilding, stations.isEmpty {
                    TVRadioStatus(symbol: "radio", title: "Finding music channels…", isLoading: true)
                } else if stations.isEmpty {
                    TVRadioStatus(symbol: "magnifyingglass", title: text.isEmpty ? "No channels" : "No channels match",
                                  message: "Music channels come from your Live TV providers. Hidden Live TV categories are left out.")
                } else {
                    TVRadioStationGrid(title: collection.title, stations: Array(stations.prefix(visible)), focus: $focus)
                    if stations.count > visible {
                        TVRadioShowMore(isLoading: false, action: { visible += 60 }, focus: $focus)
                    }
                }
            }
            .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
        }
        .defaultFocus($focus, stations.first.map { TVRadioStationShelf.focusID(collection.title, $0) } ?? "filter")
        .task { await music.refresh() }
        .onChange(of: text) { _, _ in visible = 60 }
    }
}

// MARK: - Genre

struct TVRadioGenrePage: View {
    let genre: KyroRadioGenre

    @State private var library = KyroRadioLibrary.shared
    @State private var internet: [KyroRadioStation] = []
    @State private var sources: [KyroRadioStation] = []
    @State private var iptv: [KyroRadioStation] = []
    @State private var loading = true
    @FocusState private var focus: String?

    var body: some View {
        TVRadioPushedPage(focusName: "RadioGenre") {
            TVRadioPageHeader(title: genre.title, subtitle: "Stations whose own tags or names say \(genre.title). Nothing is guessed.")
                .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
            TVRadioStationShelf(title: "Internet Radio · \(library.preferences.regionTitle)", stations: internet, focus: $focus)
            TVRadioStationShelf(title: "Your Sources", stations: sources, focus: $focus)
            TVRadioStationShelf(title: "IPTV Music", stations: iptv, focus: $focus)
            if loading {
                TVRadioStatus(symbol: "radio", title: "Loading…", isLoading: true)
            } else if internet.isEmpty, sources.isEmpty, iptv.isEmpty {
                TVRadioStatus(symbol: genre.symbol, title: "No \(genre.title) stations found")
            }
        }
        .task {
            var query = library.preferences.discoveryQuery
            query.tag = genre.radioBrowserTag
            let webQuery = query
            async let web = Self.internetStations(webQuery)
            sources = await Self.customStations(genre)
            await KyroIPTVMusicLibrary.shared.refresh()
            let music = KyroIPTVMusicLibrary.shared
            iptv = Array(KyroMusicCollection.allCases.flatMap { music.stations(in: $0, limit: 400) }
                .filter { genre.matches($0) }.prefix(30))
            internet = await web
            loading = false
        }
    }

    static func internetStations(_ query: KyroRadioQuery) async -> [KyroRadioStation] {
        (try? await KyroRadioBrowserClient.shared.stations(query, offset: 0, limit: 30)) ?? []
    }

    static func customStations(_ genre: KyroRadioGenre) async -> [KyroRadioStation] {
        let custom = KyroRadioCustomSources.shared
        var found: [KyroRadioStation] = []
        for source in custom.sources where source.enabled {
            let index = await custom.index(for: source.id)
            var filter = KyroRadioCustomSourceIndex.Filter()
            filter.genre = genre
            found += await Task.detached(priority: .userInitiated) { Array(index.stations(filter).prefix(30)) }.value
        }
        return Array(found.prefix(30))
    }
}

// MARK: - Search

struct TVRadioSearchPage: View {
    @State private var text = ""
    @State private var internet: [KyroRadioStation] = []
    @State private var sources: [KyroRadioStation] = []
    @State private var iptv: [KyroRadioStation] = []
    @State private var favorites: [KyroRadioStation] = []
    @State private var searching = false
    @State private var internetFailed = false
    @FocusState private var focus: String?

    var body: some View {
        TVRadioPushedPage(focusName: "RadioSearch") {
            VStack(alignment: .leading, spacing: 24) {
                TVRadioPageHeader(title: "Search Radio", subtitle: "Internet Radio worldwide, your sources and IPTV music")
                TVRadioFilterField(prompt: "Station, call sign or channel", text: $text, focus: $focus).focusSection()
            }
            .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
            TVRadioStationShelf(title: "Your Favorites", stations: favorites, focus: $focus)
            TVRadioStationShelf(title: "Your Sources", stations: sources, focus: $focus)
            TVRadioStationShelf(title: "IPTV Music", stations: iptv, focus: $focus)
            TVRadioStationShelf(title: "Internet Radio", stations: internet, focus: $focus)
            Group {
                if searching {
                    TVRadioStatus(symbol: "magnifyingglass", title: "Searching…", isLoading: true)
                } else if term.count >= 2, internet.isEmpty, sources.isEmpty, iptv.isEmpty, favorites.isEmpty {
                    TVRadioStatus(symbol: "magnifyingglass", title: "No stations found",
                                  message: internetFailed ? "Radio Browser didn’t answer; only your own sources were searched." : nil)
                } else if internetFailed {
                    Text("Radio Browser didn’t answer; only your own sources were searched.")
                        .font(.system(size: 23)).foregroundStyle(KyroTheme.textSecondary)
                }
            }
            .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
        }
        .defaultFocus($focus, "filter")
        .task(id: term) { await search() }
    }

    private var term: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func search() async {
        let term = term
        guard term.count >= 2 else {
            internet = []; sources = []; iptv = []; favorites = []; internetFailed = false
            return
        }
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled else { return }
        searching = true
        defer { searching = false }
        let folded = KyroTVMusicIndexer.fold(term)
        favorites = KyroIPTVMusicLibrary.shared.unifiedFavorites.map(\.station)
            .filter { KyroTVMusicIndexer.fold(KyroRadioStationPresentation.title($0)).contains(folded) || KyroTVMusicIndexer.fold($0.name).contains(folded) }
        await KyroIPTVMusicLibrary.shared.refresh()
        iptv = KyroIPTVMusicLibrary.shared.search(term, limit: 40)
        var found: [KyroRadioStation] = []
        let custom = KyroRadioCustomSources.shared
        for source in custom.sources where source.enabled {
            let index = await custom.index(for: source.id)
            var filter = KyroRadioCustomSourceIndex.Filter()
            filter.text = term
            found += await Task.detached(priority: .userInitiated) { Array(index.stations(filter).prefix(40)) }.value
        }
        guard !Task.isCancelled else { return }
        sources = Array(found.prefix(40))
        var query = KyroRadioQuery()
        query.text = term
        query.field = .name
        do {
            internet = try await KyroRadioBrowserClient.shared.stations(query, offset: 0, limit: 40)
            internetFailed = false
        } catch {
            guard !Task.isCancelled else { return }
            internet = []
            internetFailed = true
        }
    }
}

// MARK: - Library

struct TVRadioLibraryPage: View {
    @State private var music = KyroIPTVMusicLibrary.shared
    @State private var songs = KyroRadioSongHistory.shared
    @State private var confirmClear = false
    @FocusState private var focus: String?

    var body: some View {
        let favorites = music.unifiedFavorites.map(\.station)
        let recent = music.combinedRecentStations
        TVRadioPushedPage(focusName: "RadioLibrary") {
            TVRadioPageHeader(title: "Radio Library",
                              subtitle: "Favorites, recently played stations and songs on this Apple TV. IPTV favorites are shared with Live TV.")
                .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
            if favorites.isEmpty, recent.isEmpty, songs.entries.isEmpty {
                TVRadioStatus(symbol: "heart", title: "Nothing saved yet",
                              message: "Open a station’s player and choose Favorite. Stations you play appear here too.")
            }
            if !favorites.isEmpty {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Favorites").font(.siloHeadline).foregroundStyle(Color.siloOnSurface)
                    TVRadioStationGrid(title: "Favorites", stations: favorites, focus: $focus)
                }
                .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
            }
            TVRadioStationShelf(title: "Recently Played", stations: recent, focus: $focus)
            if !songs.entries.isEmpty {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Recently Played Songs").font(.siloHeadline).foregroundStyle(Color.siloOnSurface)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 470), spacing: 30, alignment: .leading)], alignment: .leading, spacing: 24) {
                        ForEach(songs.entries.prefix(120)) { entry in TVRadioSongTile(entry: entry) }
                    }
                    .focusSection()
                }
                .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
            }
            if !recent.isEmpty || !songs.entries.isEmpty {
                HStack(spacing: 18) {
                    Button(role: .destructive) { confirmClear = true } label: { Label("Clear History", systemImage: "trash") }
                        .buttonStyle(TVKyroChipStyle(isDestructive: true))
                        .focused($focus, equals: "clear")
                }
                .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
                .focusSection()
            }
        }
        .defaultFocus($focus, favorites.first.map { TVRadioStationShelf.focusID("Favorites", $0) })
        .confirmationDialog("Clear Radio history?", isPresented: $confirmClear) {
            Button("Clear Recently Played and Songs", role: .destructive) {
                KyroRadioLibrary.shared.clearHistory()
                music.clearHistory()
                songs.clear()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Favorites and listening statistics stay.")
        }
    }
}
#endif
