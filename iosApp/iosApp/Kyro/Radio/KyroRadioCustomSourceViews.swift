#if os(iOS)
import SwiftUI

// Build 158: custom M3U Radio sources. Build 159: sources open from the Music
// Sources shelf with their own logo, and each source has an organized page
// (All, Favorites, Recent; genre and state from the provider's directory when
// it has one; sorting; search). Search and filters run on a prepared index.

struct KyroRadioCustomSourceSettings: View {
    private let store = KyroRadioCustomSources.shared
    @State private var editing: KyroRadioCustomSource?
    var body: some View {
        List {
            Button("Add M3U Radio Source") { editing = .init(name: "", playlist: URL(string: "https://example.invalid/playlist.m3u")!) }
            ForEach(store.sources) { source in
                HStack(spacing: 12) {
                    KyroRadioSourceBadge(brand: source.brand, size: 48)
                    VStack(alignment: .leading, spacing: 4) {
                        Button(source.name) { editing = source }
                        Text("\(store.stationsBySource[source.id]?.count ?? 0) stations · \(source.enabled ? "Enabled" : "Disabled")").font(.caption)
                        if let date = store.snapshots[source.id]?.date { Text("Updated \(date.formatted())").font(.caption) }
                        if source.usesIHeartServices {
                            Text(store.details[source.id].map { "Station details from iHeartRadio · \($0.stations.count) stations" }
                                 ?? "Station details load from iHeartRadio after the first refresh").font(.caption)
                        }
                        if let error = store.errors[source.id] { Text(error).font(.caption).foregroundStyle(.red) }
                        Button(store.refreshing.contains(source.id) ? "Refreshing…" : "Refresh Now") {
                            Task { await store.refresh(source); await store.enrichIfNeeded(source, force: true) }
                        }
                        .disabled(store.refreshing.contains(source.id) || store.enriching.contains(source.id))
                    }
                }
            }
        }
        .navigationTitle("M3U Radio Sources")
        .sheet(item: $editing) { KyroRadioCustomSourceEditor(source: $0) }
        .task { await store.hydrate() }
    }
}

private struct KyroRadioCustomSourceEditor: View {
    let source: KyroRadioCustomSource
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var playlist = ""
    @State private var guide = ""
    @State private var logo = ""
    @State private var enabled = true
    @State private var automatic = true
    @State private var deleting = false
    private let store = KyroRadioCustomSources.shared
    var body: some View {
        NavigationStack {
            Form {
                TextField("Source name", text: $name)
                TextField("M3U URL", text: $playlist).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                TextField("XMLTV URL (optional)", text: $guide).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                TextField("Logo URL (optional)", text: $logo).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                Toggle("Enabled", isOn: $enabled)
                Toggle("Refresh daily when Radio opens", isOn: $automatic)
                Text("Sources appear in Music Sources. Feed and logo addresses stay on this device. XMLTV describes scheduled programmes, not songs. iHeartRadio playlists also get station genres, locations and now-playing songs from iHeartRadio, matched by station ID.").font(.caption)
                Button("Delete Source", role: .destructive) { deleting = true }
            }
            .navigationTitle("Radio Source")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let url = KyroRadioStation.webURL(playlist) else { return }
                        var value = source; value.name = KyroRadioStation.clean(name); value.playlist = url
                        value.guide = KyroRadioStation.webURL(guide); value.enabled = enabled; value.automaticRefresh = automatic
                        value.logo = KyroRadioStation.webURL(logo)
                        store.save(value); Task { await store.refresh(value); await store.enrichIfNeeded(value) }; dismiss()
                    }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || KyroRadioStation.webURL(playlist) == nil
                               || (!guide.isEmpty && KyroRadioStation.webURL(guide) == nil)
                               || (!logo.isEmpty && KyroRadioStation.webURL(logo) == nil))
                }
            }
            .onAppear {
                name = source.name; playlist = source.playlist.absoluteString; guide = source.guide?.absoluteString ?? ""
                logo = source.logo?.absoluteString ?? ""; enabled = source.enabled; automatic = source.automaticRefresh
            }
            .confirmationDialog("Delete this source? Favorites and listening records remain, but its stations will not play until the source is restored.", isPresented: $deleting) {
                Button("Delete Source", role: .destructive) { store.delete(source.id); dismiss() }
            }
        }
    }
}

/// Search results from custom sources, for Discover search. Respects the
/// selected source: All Sources or one custom source.
struct KyroRadioCustomSearchResults: View {
    let text: String
    let scope: KyroRadioSearchScope
    @State private var results: [(source: KyroRadioCustomSource, stations: [KyroRadioStation])] = []
    private let store = KyroRadioCustomSources.shared

    var body: some View {
        ForEach(results, id: \.source.id) { entry in
            if !entry.stations.isEmpty {
                Section(entry.source.name) {
                    ForEach(entry.stations) { KyroRadioStationRow(station: $0) }
                        .kyroRadioContext(entry.source.name, entry.stations)
                }
            }
        }
        .task(id: "\(text)|\(scope)|\(store.revision)") {
            let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard term.count >= 2 else { results = []; return }
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            var found: [(KyroRadioCustomSource, [KyroRadioStation])] = []
            for source in store.sources where source.enabled && scope.includes(customSource: source.id) {
                let index = await store.index(for: source.id)
                let matches = await Task.detached { Array(index.stations(.init(text: term)).prefix(50)) }.value
                guard !Task.isCancelled else { return }
                found.append((source, matches))
            }
            results = found
        }
    }
}

struct KyroRadioCustomGenreResults: View {
    let genre: KyroRadioGenre
    var only: UUID? = nil
    private let store = KyroRadioCustomSources.shared
    var body: some View {
        let stations = store.sources.filter { $0.enabled && (only == nil || $0.id == only) }
            .flatMap { store.stationsBySource[$0.id] ?? [] }.filter(genre.matches)
        if !stations.isEmpty {
            Section(only.flatMap { store.source($0)?.name } ?? "Custom Radio Sources") {
                ForEach(Array(stations.prefix(200))) { KyroRadioStationRow(station: $0) }
                    .kyroRadioContext(genre.title, stations)
            }
        }
    }
}

// MARK: - Source page

/// A filter selection remembered per source.
private struct KyroRadioSourcePageState: Codable, Equatable {
    var segment = "all"
    var sort = KyroRadioCustomSourceIndex.Sort.name.rawValue
    var genre: String?
    var state: String?
    var group: String?

    static func key(_ id: UUID) -> String { "kyrox.radio.sourcePage.\(id.uuidString)" }
    static func load(_ id: UUID) -> Self {
        UserDefaults.standard.data(forKey: key(id)).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self()
    }
    func save(_ id: UUID) { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key(id)) }
}

struct KyroRadioCustomSourcePage: View {
    let sourceID: UUID
    @Environment(\.nowPlayingShelfCoversPushedPages) private var shelfCoversPushedPages
    @State private var search = ""
    @State private var page = KyroRadioSourcePageState()
    @State private var index: KyroRadioCustomSourceIndex?
    @State private var shown: [KyroRadioStation] = []
    @State private var isFiltering = false
    private let store = KyroRadioCustomSources.shared
    private let library = KyroRadioLibrary.shared

    private var source: KyroRadioCustomSource? { store.source(sourceID) }

    private var filter: KyroRadioCustomSourceIndex.Filter {
        var filter = KyroRadioCustomSourceIndex.Filter(text: search)
        filter.sort = .init(rawValue: page.sort) ?? .name
        filter.genre = page.genre.flatMap(KyroRadioGenre.init(rawValue:))
        filter.state = page.state
        filter.group = page.group
        switch page.segment {
        case "favorites": filter.only = library.favorites.map(\.id)
        case "recent": filter.only = library.history.map(\.id)
        default: break
        }
        return filter
    }

    var body: some View {
        List {
            header.listRowBackground(Color.clear).listRowSeparator(.hidden)
            controls.listRowBackground(Color.clear).listRowSeparator(.hidden)
            if index == nil {
                ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
            } else if shown.isEmpty, !isFiltering {
                emptyState.listRowBackground(Color.clear)
            }
            // A List renders rows lazily, so the full 7,000-station list stays smooth.
            ForEach(shown) { station in
                KyroRadioStationRow(station: station, programme: programme(for: station))
            }
            .kyroRadioContext(source?.name ?? "Radio", shown)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .siloPageBackground()
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Search \(source?.name ?? "stations")")
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(source?.name ?? "Radio Source")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { sortMenu } }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !shelfCoversPushedPages { KyroRadioPageNowPlayingBar() }
        }
        .refreshable {
            guard let source else { return }
            await store.refresh(source)
            await store.enrichIfNeeded(source)
        }
        .onAppear { page = KyroRadioSourcePageState.load(sourceID) }
        .onChange(of: page) { _, value in value.save(sourceID) }
        .task(id: store.revision) {
            await store.hydrate(refresh: false)
            index = await store.index(for: sourceID)
            if let source { await store.enrichIfNeeded(source) }
        }
        // Filtering runs off the main thread; a newer selection cancels an older one.
        .task(id: "\(store.revision)|\(index == nil)|\(search)|\(page.segment)|\(page.sort)|\(page.genre ?? "")|\(page.state ?? "")|\(page.group ?? "")|\(library.favorites.count)|\(library.history.first?.id ?? "")") {
            guard let index else { return }
            isFiltering = true
            if !search.isEmpty { try? await Task.sleep(nanoseconds: 150_000_000) }
            let filter = filter
            let result = await Task.detached(priority: .userInitiated) { index.stations(filter) }.value
            guard !Task.isCancelled else { return }
            shown = result
            isFiltering = false
        }
        .tint(KyroTheme.accentInk)
    }

    private var header: some View {
        HStack(spacing: 14) {
            if let source { KyroRadioSourceBadge(brand: source.brand, size: 64) }
            VStack(alignment: .leading, spacing: 3) {
                Text(source?.name ?? "").font(.title3.bold()).foregroundStyle(KyroTheme.textPrimary)
                Text("\((store.stationsBySource[sourceID]?.count ?? 0).formatted()) stations")
                    .font(.subheadline).foregroundStyle(KyroTheme.textSecondary)
                if let date = store.snapshots[sourceID]?.date {
                    Text("Updated \(date.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(KyroTheme.textSecondary)
                }
                if let error = store.errors[sourceID] { Text(error).font(.caption).foregroundStyle(.orange) }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Show", selection: $page.segment) {
                Text("All").tag("all")
                Text("Favorites").tag("favorites")
                Text("Recent").tag("recent")
            }
            .pickerStyle(.segmented)
            if let index, page.segment == "all", !(index.genres.isEmpty && index.states.isEmpty && index.groups.isEmpty) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if !index.genres.isEmpty {
                            filterMenu("Genre", value: page.genre.flatMap(KyroRadioGenre.init(rawValue:))?.title) {
                                Button("All Genres") { page.genre = nil }
                                ForEach(index.genres) { genre in Button(genre.title) { page.genre = genre.rawValue } }
                            }
                        }
                        if !index.states.isEmpty {
                            filterMenu("State", value: page.state.map(KyroRadioGeography.regionName)) {
                                Button("All States") { page.state = nil }
                                ForEach(index.states, id: \.self) { state in
                                    Button(KyroRadioGeography.regionName(state)) { page.state = state }
                                }
                            }
                        }
                        if !index.groups.isEmpty {
                            filterMenu("Category", value: page.group) {
                                Button("All Categories") { page.group = nil }
                                ForEach(index.groups, id: \.self) { group in Button(group) { page.group = group } }
                            }
                        }
                        if page.genre != nil || page.state != nil || page.group != nil {
                            Button("Clear") { page.genre = nil; page.state = nil; page.group = nil }
                                .font(.subheadline.weight(.semibold))
                        }
                    }
                }
            }
        }
    }

    private func filterMenu<Content: View>(_ title: String, value: String?, @ViewBuilder content: () -> Content) -> some View {
        Menu { content() } label: {
            HStack(spacing: 4) {
                Text(value ?? title).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2.weight(.bold))
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(value == nil ? KyroTheme.textSecondary : KyroTheme.textPrimary)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background { KyroControlSurface(selected: value != nil, cornerRadius: 20) }
        }
        .accessibilityLabel(title)
        .accessibilityValue(value ?? "All")
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort By", selection: $page.sort) {
                ForEach(KyroRadioCustomSourceIndex.Sort.allCases) { Text($0.title).tag($0.rawValue) }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
        }
        .accessibilityLabel("Sort Stations")
        .disabled(page.segment != "all")
    }

    @ViewBuilder
    private var emptyState: some View {
        if !search.isEmpty || page.genre != nil || page.state != nil || page.group != nil {
            ContentUnavailableView.search(text: search)
        } else if page.segment == "favorites" {
            ContentUnavailableView("No Favorites Here", systemImage: "heart", description: Text("Tap the heart on a station from \(source?.name ?? "this source") to keep it here."))
        } else if page.segment == "recent" {
            ContentUnavailableView("Nothing Played Yet", systemImage: "clock", description: Text("Stations you play from \(source?.name ?? "this source") appear here."))
        } else {
            ContentUnavailableView("No Stations", systemImage: "dot.radiowaves.left.and.right",
                                   description: Text("Pull to refresh, or check the source in Radio Settings."))
        }
    }

    /// Informative scheduled programming only; a guide entry that just repeats
    /// the station's name (every iHeartRadio entry today) is not shown.
    private func programme(for station: KyroRadioStation) -> String? {
        guard let programmes = store.snapshots[sourceID]?.programmes[station.id], !programmes.isEmpty else { return nil }
        let pair = KyroRadioProgrammeFilter.current(programmes, stationName: station.name)
        return pair.now.map { "On now: \($0.title)" }
    }
}
#endif
