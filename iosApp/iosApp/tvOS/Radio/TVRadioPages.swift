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

/// Marquee Experimental 11: one search across every enabled Radio source.
///
/// - Local sources (favorites, your sources, IPTV music) show as soon as they are searched; the
///   public Radio Browser part loads after them and reports its own state, so one slow or failed
///   service never hides or delays the rest.
/// - IPTV music is ranked across the whole enabled catalog (`KyroRadioSearch`), not the first 40
///   name matches. SiriusXM channels also match on the public directory's genres ("holiday").
/// - Every section shows how many stations matched and can be expanded to all of them.
/// - Channels the rules left out but whose name or category names music appear apart, labelled.
struct TVRadioSearchPage: View {
    @State private var text = ""
    @State private var internet: KyroRadioSearchPage<KyroRadioStation> = .init(items: [], total: 0)
    @State private var sources: KyroRadioSearchPage<KyroRadioStation> = .init(items: [], total: 0)
    @State private var iptv: KyroRadioSearchPage<KyroRadioStation> = .init(items: [], total: 0)
    @State private var possible: KyroRadioSearchPage<KyroRadioStation> = .init(items: [], total: 0)
    @State private var favorites: KyroRadioSearchPage<KyroRadioStation> = .init(items: [], total: 0)
    @State private var searchingLocal = false
    @State private var publicStatus: KyroRadioPublicSearchStatus = .idle
    @State private var expanded: Set<String> = []
    @FocusState private var focus: String?

    /// Stations loaded per section. A section with more says so; nothing is cut silently.
    static let sectionLimit = 300
    /// Cards drawn in a collapsed row before "Show All".
    static let rowLimit = 12
    /// Radio Browser's page for a search.
    static let publicLimit = 100

    var body: some View {
        TVRadioPushedPage(focusName: "RadioSearch") {
            VStack(alignment: .leading, spacing: 24) {
                TVRadioPageHeader(title: "Search Radio", subtitle: "Internet Radio worldwide, your sources and IPTV music")
                TVRadioFilterField(prompt: "Station, call sign, channel or genre", text: $text, focus: $focus).focusSection()
            }
            .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
            section("Your Favorites", favorites)
            section("Your Sources", sources)
            section("IPTV Music", iptv)
            section("Possible Music Channels", possible,
                    note: "Channels from your provider whose name or category mentions music. They play as audio.")
            section("Internet Radio", internet)
            statusBlock.padding(.horizontal, TVScreenLayout.pageHorizontalInset)
        }
        .defaultFocus($focus, "filter")
        .task(id: term) { await search() }
    }

    @ViewBuilder
    private func section(_ title: String, _ page: KyroRadioSearchPage<KyroRadioStation>, note: String? = nil) -> some View {
        if !page.items.isEmpty {
            let heading = "\(title) · \(page.total.formatted())"
            VStack(alignment: .leading, spacing: 8) {
                if let note {
                    Text(note).font(.system(size: 22)).foregroundStyle(KyroTheme.textSecondary)
                        .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
                }
                if expanded.contains(title) {
                    VStack(alignment: .leading, spacing: 18) {
                        Text(heading).font(.siloHeadline).foregroundStyle(Color.siloOnSurface)
                        TVRadioStationGrid(title: title, stations: page.items, focus: $focus)
                        if page.hasMore {
                            Text("Showing the best \(page.items.count.formatted()) of \(page.total.formatted()). Type more to narrow the search.")
                                .font(.system(size: 22)).foregroundStyle(KyroTheme.textSecondary)
                        }
                    }
                    .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
                } else {
                    TVRadioStationShelf(title: heading, stations: Array(page.items.prefix(Self.rowLimit)), focus: $focus,
                                        trailing: page.total > Self.rowLimit
                                            ? ("Show All \(page.total.formatted())", { expanded.insert(title) }) : nil)
                }
            }
        }
    }

    @ViewBuilder
    private var statusBlock: some View {
        let localEmpty = favorites.items.isEmpty && sources.items.isEmpty && iptv.items.isEmpty && possible.items.isEmpty
        if term.count < 2 {
            EmptyView()
        } else if searchingLocal {
            TVRadioStatus(symbol: "magnifyingglass", title: "Searching…", isLoading: true)
        } else if publicStatus == .searching {
            HStack(spacing: 16) {
                ProgressView()
                Text(localEmpty ? "Searching Internet Radio…" : "Still searching Internet Radio…")
                    .font(.system(size: 23)).foregroundStyle(KyroTheme.textSecondary)
            }
        } else if localEmpty, internet.items.isEmpty {
            TVRadioStatus(symbol: "magnifyingglass", title: "No stations found", message: publicStatus.message)
        } else if let message = publicStatus.message, publicStatus != .noMatches {
            Text(message).font(.system(size: 23)).foregroundStyle(KyroTheme.textSecondary)
        }
    }

    private var term: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func search() async {
        let term = term
        expanded = []
        guard term.count >= 2 else {
            internet = .init(items: [], total: 0); sources = .init(items: [], total: 0)
            iptv = .init(items: [], total: 0); possible = .init(items: [], total: 0); favorites = .init(items: [], total: 0)
            publicStatus = .idle
            return
        }
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled else { return }
        let started = ProcessInfo.processInfo.systemUptime
        searchingLocal = true
        publicStatus = .searching
        let query = KyroRadioSearchQuery(term)
        let saved = KyroIPTVMusicLibrary.shared.unifiedFavorites.map(\.station)
        favorites = KyroRadioSearchPage(KyroRadioSearch.rank(saved, query: query, name: { KyroRadioStationPresentation.title($0) },
                                                             metadata: { [$0.name] + $0.tags }).map(\.item),
                                        limit: Self.sectionLimit)
        let music = KyroIPTVMusicLibrary.shared
        await music.refresh()
        guard !Task.isCancelled else { return }
        (iptv, possible) = music.search(term, limit: Self.sectionLimit)
        var found: [KyroRadioStation] = []
        let custom = KyroRadioCustomSources.shared
        for source in custom.sources where source.enabled {
            let index = await custom.index(for: source.id)
            var filter = KyroRadioCustomSourceIndex.Filter()
            filter.text = term
            let limit = Self.sectionLimit
            found += await Task.detached(priority: .userInitiated) { Array(index.stations(filter).prefix(limit)) }.value
        }
        guard !Task.isCancelled else { return }
        sources = KyroRadioSearchPage(KyroRadioSearch.rank(found, query: query, name: { KyroRadioStationPresentation.title($0) },
                                                           metadata: { [$0.name] + $0.tags }).map(\.item),
                                      limit: Self.sectionLimit)
        searchingLocal = false
        let localMs = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
        // SiriusXM genres: the directory is read at most once a day; a cached copy costs nothing.
        if music.hasSiriusXM, let directory = await KyroXMPlaylistClient.shared.directoryForSearch() {
            guard !Task.isCancelled else { return }
            (iptv, possible) = music.search(term, limit: Self.sectionLimit, siriusXMDirectory: directory)
        }
        var publicQuery = KyroRadioQuery()
        publicQuery.text = term
        publicQuery.field = .name
        guard let answer = try? await KyroRadioBrowserClient.shared.searchStations(publicQuery, limit: Self.publicLimit),
              !Task.isCancelled else { return }
        internet = KyroRadioSearchPage(answer.stations, limit: Self.sectionLimit)
        publicStatus = answer.status
        KyroLifecycleJournal.record("radio", "search",
                                    "local_ms=\(localMs) iptv=\(iptv.total) possible=\(possible.total) sources=\(sources.total) favorites=\(favorites.total) public=\(Self.journalStatus(answer.status)) public_count=\(internet.total)")
    }

    private static func journalStatus(_ status: KyroRadioPublicSearchStatus) -> String {
        switch status {
        case .idle: "idle"
        case .searching: "searching"
        case .results: "results"
        case .noMatches: "no_matches"
        case .cached: "cached"
        case .serviceUnavailable: "service_unavailable"
        case .unreachable: "unreachable"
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
