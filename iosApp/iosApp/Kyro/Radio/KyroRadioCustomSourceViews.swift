#if os(iOS)
import SwiftUI

struct KyroRadioCustomSourceSettings: View {
    private let store = KyroRadioCustomSources.shared
    @State private var editing: KyroRadioCustomSource?
    var body: some View {
        List {
            Button("Add M3U Radio Source") { editing = .init(name: "", playlist: URL(string: "https://example.invalid/playlist.m3u")!) }
            ForEach(store.sources) { source in
                VStack(alignment: .leading, spacing: 8) {
                    Button(source.name) { editing = source }
                    Text("\(store.snapshots[source.id]?.stations.count ?? 0) stations · \(source.enabled ? "Enabled" : "Disabled")").font(.caption)
                    if let date = store.snapshots[source.id]?.date { Text("Updated \(date.formatted())").font(.caption) }
                    if let error = store.errors[source.id] { Text(error).font(.caption).foregroundStyle(.red) }
                    Button(store.refreshing.contains(source.id) ? "Refreshing…" : "Refresh Now") { Task { await store.refresh(source) } }
                        .disabled(store.refreshing.contains(source.id))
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
                Toggle("Enabled", isOn: $enabled)
                Toggle("Refresh daily when Radio opens", isOn: $automatic)
                Text("These sources appear only in Radio. Feed addresses stay on this device. XMLTV describes scheduled programmes, not verified songs.").font(.caption)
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
                        store.save(value); Task { await store.refresh(value) }; dismiss()
                    }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || KyroRadioStation.webURL(playlist) == nil || (!guide.isEmpty && KyroRadioStation.webURL(guide) == nil))
                }
            }
            .onAppear { name = source.name; playlist = source.playlist.absoluteString; guide = source.guide?.absoluteString ?? ""; enabled = source.enabled; automatic = source.automaticRefresh }
            .confirmationDialog("Delete this source? Favorites and listening records remain, but its stations will not play until the source is restored.", isPresented: $deleting) {
                Button("Delete Source", role: .destructive) { store.delete(source.id); dismiss() }
            }
        }
    }
}

struct KyroRadioCustomSourceShelves: View {
    var search = ""
    private let store = KyroRadioCustomSources.shared
    var body: some View {
        ForEach(store.sources.filter(\.enabled)) { source in
            NavigationLink {
                KyroRadioCustomSourcePage(source: source)
            } label: {
                Label("\(source.name) · \(store.snapshots[source.id]?.stations.count ?? 0) stations", systemImage: "dot.radiowaves.left.and.right")
            }
            if !search.isEmpty {
                ForEach(Array((store.snapshots[source.id]?.stations ?? []).filter { $0.matches(search) }.prefix(50))) { station in
                    KyroRadioStationRow(station: station)
                }
            }
        }
        .task { await store.hydrate() }
    }
}

struct KyroRadioCustomGenreResults: View {
    let genre: KyroRadioGenre
    private let store = KyroRadioCustomSources.shared
    var body: some View {
        let stations = store.stations.filter(genre.matches)
        if !stations.isEmpty {
            Section("Custom Radio Sources") {
                ForEach(Array(stations.prefix(200))) { KyroRadioStationRow(station: $0) }
                    .kyroRadioContext(genre.title, stations)
            }
        }
    }
}

private struct KyroRadioCustomSourcePage: View {
    let source: KyroRadioCustomSource
    @Environment(\.nowPlayingShelfCoversPushedPages) private var shelfCoversPushedPages
    @State private var search = ""
    @State private var genre = "All"
    @State private var group = "All"
    private let store = KyroRadioCustomSources.shared
    var body: some View {
        let stations = store.snapshots[source.id]?.stations ?? []
        List {
            Picker("Category", selection: $group) {
                Text("All").tag("All")
                ForEach(Array(Set(stations.compactMap(\.customGroup))).sorted(), id: \.self) { Text($0).tag($0) }
            }
            Picker("Genre", selection: $genre) {
                Text("All").tag("All")
                ForEach(Array(Set(stations.flatMap(\.tags))).sorted(), id: \.self) { Text($0).tag($0) }
            }
            ForEach(stations.filter { $0.matches(search) && (genre == "All" || $0.tags.contains(genre)) && (group == "All" || $0.customGroup == group) }) { station in
                VStack(alignment: .leading) {
                    KyroRadioStationRow(station: station)
                    let programmes = store.snapshots[source.id]?.programmes[station.id] ?? []
                    ForEach(Array(programmes.filter { $0.end > Date() }.sorted { $0.start < $1.start }.prefix(2).enumerated()), id: \.offset) { _, programme in
                        Text("Scheduled · \(programme.start.formatted(date: .omitted, time: .shortened)) · \(programme.title)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .searchable(text: $search).navigationTitle(source.name)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !shelfCoversPushedPages { KyroRadioPageNowPlayingBar() }
        }
        .refreshable { await store.refresh(source) }
    }
}
#endif
