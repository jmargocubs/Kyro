#if os(iOS)
import Observation
import SwiftUI

// Build 142: Playlists, smart filters, New Episodes and Up Next. Everything
// here edits local state only; changing upcoming episodes never touches the
// episode that is playing.

@MainActor
enum KyroPodcastEpisodePool {
    /// Newest cached episodes per subscribed show plus retained episodes
    /// (saved, downloaded, history). Bounded; no feed is fetched.
    static func candidates(perShow: Int = 60) -> [PodcastEntry] {
        let library = KyroPodcastLibrary.shared
        var seen = Set<String>()
        return (library.shows.flatMap { library.entries(for: $0, limit: perShow) } + library.retainedEntries)
            .filter { seen.insert($0.id).inserted }
    }

    static func facts(_ entry: PodcastEntry) -> PodcastEpisodeFacts {
        let library = KyroPodcastLibrary.shared
        let progress = library.progress[entry.id]
        let kind = library.listeningKind(entry, isNew: KyroPodcastPlaylists.shared.isNew(entry, progress: progress))
        return PodcastEpisodeFacts(progress: progress, saved: library.saved.contains(entry.id),
                                   downloaded: KyroPodcastDownloads.shared.hasDownload(entry),
                                   isNew: kind == .new, cleared: kind == .markedPlayed || kind == .caughtUp)
    }

    static func entries(_ filter: PodcastEpisodeFilter) -> [PodcastEntry] {
        var playlist = PodcastPlaylist(name: filter.title, kind: .smart)
        playlist.filters = [filter]
        return playlist.evaluate(candidates(), facts: facts)
    }

    static func newEntries(limit: Int = 300) -> [PodcastEntry] {
        let library = KyroPodcastLibrary.shared
        let playlists = KyroPodcastPlaylists.shared
        return library.shows.flatMap { library.entries(for: $0, limit: 30) }
            .filter { playlists.isNew($0, progress: library.progress[$0.id]) && !library.isDone($0) }
            .sorted { ($0.episode.published ?? .distantPast) > ($1.episode.published ?? .distantPast) }
            .prefix(limit).map { $0 }
    }

    /// Plays the first episode and puts the rest next in Up Next, in order.
    static func playAll(_ entries: [PodcastEntry]) {
        guard let first = entries.first else { return }
        let player = KyroPodcastPlayer.shared
        let library = KyroPodcastLibrary.shared
        player.play(first)
        for entry in entries.dropFirst().prefix(99).reversed() { library.playNext(entry, currentID: first.id) }
    }

    static func addAllToUpNext(_ entries: [PodcastEntry]) {
        let library = KyroPodcastLibrary.shared
        let current = KyroPodcastPlayer.shared.current?.id
        for entry in entries.prefix(100) { library.enqueue(entry, currentID: current) }
    }
}

// MARK: - Episode menu additions

/// Play Next, Up Next and playlist actions shared by every episode menu.
struct KyroPodcastQueueMenuItems: View {
    let entry: PodcastEntry
    private let player = KyroPodcastPlayer.shared
    private let library = KyroPodcastLibrary.shared
    private let playlists = KyroPodcastPlaylists.shared

    var body: some View {
        if player.current?.id != entry.id {
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                library.playNext(entry, currentID: player.current?.id)
            }
            if library.isQueued(entry.id) {
                Button("Remove from Up Next", systemImage: "text.badge.minus") { library.removeFromQueue(entry.id) }
            } else {
                Button("Add to End of Up Next", systemImage: "text.line.last.and.arrowtriangle.forward") {
                    library.enqueue(entry, currentID: player.current?.id)
                }
            }
        }
        Menu("Add to Playlist", systemImage: "music.note.list") {
            ForEach(playlists.playlists.filter { $0.kind == .manual }) { playlist in
                if playlist.items.contains(entry.id) {
                    Button("\(playlist.name)", systemImage: "checkmark") { playlists.remove(entry.id, from: playlist.id) }
                } else {
                    Button(playlist.name) { playlists.add(entry, to: playlist.id) }
                }
            }
            Divider()
            Button("New Playlist", systemImage: "plus") {
                if let id = playlists.create(name: "New Playlist", kind: .manual) { playlists.add(entry, to: id) }
            }
        }
    }
}

// MARK: - Up Next

struct KyroPodcastUpNextHome: View {
    private let player = KyroPodcastPlayer.shared
    private let library = KyroPodcastLibrary.shared
    @State private var editing = false
    @State private var confirmClear = false

    var body: some View {
        let upcoming = library.queue.entries
        LazyVStack(alignment: .leading, spacing: 14) {
            if let current = player.current {
                Text("Now Playing").font(.headline).accessibilityAddTraits(.isHeader).padding(.horizontal, 20)
                KyroPodcastNowPlayingCard(entry: current).padding(.horizontal, 20)
            }
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(upcoming.isEmpty ? "Queued" : "Queued (\(upcoming.count))").font(.title3.weight(.bold))
                        .accessibilityAddTraits(.isHeader)
                    if !upcoming.isEmpty {
                        Text(Self.summary(upcoming)).font(.caption).foregroundStyle(KyroModernStyle.secondary)
                    }
                }
                Spacer()
                if !upcoming.isEmpty {
                    Button("Edit") { editing = true }.font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                    Button("Clear", role: .destructive) { confirmClear = true }
                        .font(.subheadline.weight(.semibold)).frame(minHeight: 44).padding(.leading, 8)
                }
            }
            .padding(.horizontal, 20)
            if upcoming.isEmpty {
                Text("Nothing queued. Add episodes from any episode’s menu.")
                    .font(.subheadline).foregroundStyle(KyroModernStyle.secondary).padding(.horizontal, 20)
            }
            ForEach(Array(upcoming.enumerated()), id: \.element.id) { index, entry in
                KyroPodcastUpNextRow(entry: entry, index: index, count: upcoming.count).padding(.horizontal, 20)
            }
            // Build 144: what plays after the queue. Separate from the queue itself.
            KyroPodcastAutoplayComingUp().padding(.top, 10)
        }
        .padding(.bottom, 24)
        .sheet(isPresented: $editing) { NavigationStack { KyroPodcastQueueView() } }
        .confirmationDialog("Clear Up Next?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear \(upcoming.count) Episodes", role: .destructive) { library.clearQueue() }
        } message: { Text("The episode that is playing keeps playing.") }
    }

    static func summary(_ entries: [PodcastEntry]) -> String {
        guard !entries.isEmpty else { return "Nothing queued" }
        let seconds = entries.compactMap(\.episode.duration).reduce(0, +)
        let count = entries.count == 1 ? "1 episode" : "\(entries.count) episodes"
        return seconds > 0 ? count + " · " + KyroModernStyle.time(seconds) : count
    }
}

private struct KyroPodcastNowPlayingCard: View {
    let entry: PodcastEntry
    private let player = KyroPodcastPlayer.shared

    var body: some View {
        HStack(spacing: 12) {
            Button { player.isShowingNowPlaying = true } label: {
                HStack(spacing: 12) {
                    KyroPodcastArtwork(url: entry.artwork, size: 76, decodeSize: 152)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.episode.title).font(.subheadline.weight(.bold)).lineLimit(2)
                        Text(entry.showTitle).font(.caption).foregroundStyle(KyroModernStyle.secondary).lineLimit(1)
                        KyroPodcastNowPlayingProgress(clock: player.clock)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the player")
            Button { player.toggle() } label: {
                Image(systemName: player.state == .playing || player.state == .loading ? "pause.fill" : "play.fill")
                    .font(.system(size: 18, weight: .bold))
                    .frame(width: 50, height: 50)
                    .background(Circle().fill(KyroModernStyle.crimson))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.state == .playing ? "Pause" : "Play")
        }
        .padding(12)
        .background(KyroModernStyle.card(cornerRadius: 18))
    }
}

/// The only Up Next view that observes the playback clock.
private struct KyroPodcastNowPlayingProgress: View {
    let clock: PodcastPlaybackClock

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(clock.duration > 0 ? "\(KyroModernStyle.time(clock.position)) / \(KyroModernStyle.time(clock.duration))"
                 : KyroModernStyle.time(clock.position))
                .font(.caption.monospacedDigit()).foregroundStyle(KyroModernStyle.tertiary)
            ProgressView(value: clock.fraction).tint(KyroModernStyle.crimson)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback position \(KyroModernStyle.time(clock.position))")
    }
}

private struct KyroPodcastUpNextRow: View {
    let entry: PodcastEntry
    let index: Int
    let count: Int
    private let player = KyroPodcastPlayer.shared
    private let library = KyroPodcastLibrary.shared

    var body: some View {
        HStack(spacing: 10) {
            KyroPodcastEpisodeLink(entry: entry) {
                HStack(spacing: 10) {
                    KyroPodcastArtwork(url: entry.artwork, size: 56, decodeSize: 112)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.episode.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                        Text(entry.showTitle).font(.caption).foregroundStyle(KyroModernStyle.secondary).lineLimit(1)
                        HStack(spacing: 5) {
                            KyroPodcastStatusBadge(entry: entry)
                            if let duration = entry.episode.duration, duration > 0 {
                                Text(PodcastEpisodeText.length(duration)).font(.caption).foregroundStyle(KyroModernStyle.tertiary)
                            }
                        }
                        KyroPodcastStatusProgress(entry: entry)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Menu {
                Button("Play Now", systemImage: "play.fill") { player.play(entry) }
                if index > 0 { Button("Move to Top", systemImage: "arrow.up.to.line") { library.moveQueue(from: index, to: 0) } }
                if index > 0 { Button("Move Up", systemImage: "arrow.up") { library.moveQueue(from: index, to: index - 1) } }
                if index < count - 1 { Button("Move Down", systemImage: "arrow.down") { library.moveQueue(from: index, to: index + 2) } }
                if index < count - 1 { Button("Move to Bottom", systemImage: "arrow.down.to.line") { library.moveQueue(from: index, to: count) } }
                Button("Remove", systemImage: "minus.circle", role: .destructive) { library.removeFromQueue(entry.id) }
            } label: {
                Image(systemName: "line.3.horizontal").font(.title3).foregroundStyle(KyroModernStyle.secondary)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Reorder or Remove")
        }
        .padding(10)
        .background(KyroModernStyle.card(cornerRadius: 14))
        // Long-press and drag a row onto another to reorder.
        .draggable(entry.id) {
            Text(entry.episode.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                .padding(10).background(KyroModernStyle.card(cornerRadius: 10))
        }
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first, let from = library.queue.entries.firstIndex(where: { $0.id == id }), from != index else { return false }
            library.moveQueue(from: from, to: from < index ? index + 1 : index)
            return true
        }
    }
}

// MARK: - Playlists

struct KyroPodcastPlaylistsHome: View {
    private let playlists = KyroPodcastPlaylists.shared
    private let library = KyroPodcastLibrary.shared
    @State private var naming: PodcastPlaylist.Kind?
    @State private var name = ""
    @State private var reordering = false
    @State private var created: UUID?

    var body: some View {
        let pool = KyroPodcastEpisodePool.candidates()
        LazyVStack(alignment: .leading, spacing: 18) {
            KyroAudioShelfHeader(title: "Smart Filters", caption: "From your subscriptions and saved episodes")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                ForEach(PodcastEpisodeFilter.allCases) { filter in
                    let count = filter == .new ? KyroPodcastEpisodePool.newEntries().count
                        : pool.filter { KyroPodcastEpisodePool.facts($0).matches([filter]) }.count
                    NavigationLink { KyroPodcastFilterPage(filter: filter) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: filter.symbol).font(.title3).foregroundStyle(KyroPodcastPalette.accent).frame(width: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(filter.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(KyroModernStyle.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(12).frame(minHeight: 60)
                        .background(KyroModernStyle.card(cornerRadius: 14))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(filter.title), \(count) episodes")
                }
            }
            .padding(.horizontal, 20)

            HStack {
                Text("Your Playlists").font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
                Spacer()
                if playlists.playlists.count > 1 {
                    Button("Reorder") { reordering = true }.font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                }
                Menu {
                    Button("New Playlist", systemImage: "music.note.list") { name = ""; naming = .manual }
                    Button("New Smart Playlist", systemImage: "wand.and.stars") { name = ""; naming = .smart }
                } label: {
                    Image(systemName: "plus.circle.fill").font(.title2).frame(width: 44, height: 44)
                }
                .accessibilityLabel("New Playlist")
                .disabled(playlists.playlists.count >= KyroPodcastPlaylists.maxPlaylists)
            }
            .padding(.horizontal, 20)
            if playlists.playlists.isEmpty {
                Text("Create a playlist and add episodes from their menus, or create a smart playlist that updates from your subscriptions.")
                    .font(.subheadline).foregroundStyle(KyroModernStyle.secondary).padding(.horizontal, 20)
            }
            ForEach(playlists.playlists) { playlist in
                NavigationLink { KyroPodcastPlaylistPage(id: playlist.id) } label: {
                    KyroPodcastPlaylistRow(playlist: playlist, pool: pool)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 20)
            }
        }
        .padding(.bottom, 24)
        .alert(naming == .smart ? "New Smart Playlist" : "New Playlist", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) { naming = nil }
            Button("Create") {
                if let kind = naming { created = playlists.create(name: name, kind: kind) }
                naming = nil
            }
        }
        .navigationDestination(item: $created) { KyroPodcastPlaylistPage(id: $0) }
        .sheet(isPresented: $reordering) { NavigationStack { KyroPodcastPlaylistOrder() } }
        .task { playlists.resolvePending { KyroPodcastDiscoveryBackup.lookup($0, library: library) } }
    }
}

private struct KyroPodcastPlaylistRow: View {
    let playlist: PodcastPlaylist
    let pool: [PodcastEntry]

    var body: some View {
        let entries = playlist.kind == .manual ? playlist.resolved
            : playlist.evaluate(pool, facts: KyroPodcastEpisodePool.facts)
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(KyroPodcastPalette.chip)
                if let art = entries.first?.artwork {
                    KyroPodcastArtwork(url: art, size: 56, decodeSize: 112)
                } else {
                    Image(systemName: playlist.kind == .smart ? "wand.and.stars" : "music.note.list")
                        .font(.title3).foregroundStyle(KyroPodcastPalette.accent)
                }
            }
            .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(playlist.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(Self.caption(playlist, count: entries.count)).font(.caption).foregroundStyle(KyroModernStyle.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").foregroundStyle(KyroModernStyle.tertiary)
        }
        .padding(10)
        .background(KyroModernStyle.card(cornerRadius: 14))
        .contentShape(Rectangle())
    }

    static func caption(_ playlist: PodcastPlaylist, count: Int) -> String {
        let episodes = count == 1 ? "1 episode" : "\(count) episodes"
        guard playlist.kind == .smart else {
            return playlist.pendingCount > 0 ? episodes + " · \(playlist.pendingCount) waiting for refresh" : episodes
        }
        return "Smart · " + episodes
    }
}

private struct KyroPodcastPlaylistOrder: View {
    private let playlists = KyroPodcastPlaylists.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            ForEach(playlists.playlists) { playlist in
                Label(playlist.name, systemImage: playlist.kind == .smart ? "wand.and.stars" : "music.note.list")
            }
            .onMove { playlists.movePlaylists(from: $0, to: $1) }
            .onDelete { offsets in
                for id in offsets.compactMap({ playlists.playlists.indices.contains($0) ? playlists.playlists[$0].id : nil }) {
                    playlists.delete(id)
                }
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Reorder Playlists").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
    }
}

struct KyroPodcastPlaylistPage: View {
    let id: UUID
    @Environment(\.nowPlayingShelfCoversPushedPages) private var shelfCoversPushedPages
    @Environment(\.dismiss) private var dismiss
    @State private var renaming = false
    @State private var name = ""
    @State private var confirmDelete = false
    private let playlists = KyroPodcastPlaylists.shared

    var body: some View {
        Group {
            if let playlist = playlists.playlist(id) {
                content(playlist)
                    .navigationTitle(playlist.name)
                    .toolbar {
                        ToolbarItemGroup(placement: .topBarTrailing) {
                            if playlist.kind == .manual, !playlist.items.isEmpty { EditButton() }
                            Menu {
                                Button("Rename", systemImage: "pencil") { name = playlist.name; renaming = true }
                                Button("Delete Playlist", systemImage: "trash", role: .destructive) { confirmDelete = true }
                                Divider()
                                KyroOpenSidebarMenuItem()
                            } label: { Image(systemName: "ellipsis.circle") }
                            .accessibilityLabel("Playlist Options")
                        }
                    }
            } else {
                ContentUnavailableView("Playlist Deleted", systemImage: "music.note.list")
            }
        }
        .scrollContentBackground(.hidden)
        .siloPageBackground()
        .environment(\.colorScheme, .dark)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .safeAreaInset(edge: .bottom, spacing: 0) { if !shelfCoversPushedPages { KyroRadioPageNowPlayingBar() } }
        .alert("Rename Playlist", isPresented: $renaming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") { playlists.rename(id, to: name) }
        }
        .confirmationDialog("Delete this playlist?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Playlist", role: .destructive) { playlists.delete(id); dismiss() }
        } message: { Text("Episodes, downloads and progress are kept.") }
    }

    @ViewBuilder
    private func content(_ playlist: PodcastPlaylist) -> some View {
        switch playlist.kind {
        case .manual: KyroPodcastManualPlaylist(playlist: playlist)
        case .smart: KyroPodcastSmartPlaylist(playlist: playlist)
        }
    }
}

private struct KyroPodcastPlaylistActions: View {
    let entries: [PodcastEntry]
    var body: some View {
        HStack(spacing: 10) {
            Button { KyroPodcastEpisodePool.playAll(entries) } label: {
                Label("Play All", systemImage: "play.fill").font(.subheadline.weight(.bold))
                    .foregroundStyle(KyroModernStyle.night).frame(maxWidth: .infinity, minHeight: 44)
                    .background(Capsule().fill(.white))
            }
            .buttonStyle(.plain)
            .accessibilityHint("Plays the first episode and puts the rest next in Up Next")
            Button { KyroPodcastEpisodePool.addAllToUpNext(entries) } label: {
                Label("Add to Up Next", systemImage: "text.append").font(.subheadline.weight(.bold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(Capsule().fill(KyroPodcastPalette.chip))
            }
            .buttonStyle(.plain)
        }
        .disabled(entries.isEmpty)
        .opacity(entries.isEmpty ? 0.5 : 1)
    }
}

private struct KyroPodcastManualPlaylist: View {
    let playlist: PodcastPlaylist
    private let playlists = KyroPodcastPlaylists.shared

    var body: some View {
        List {
            Section {
                KyroPodcastPlaylistActions(entries: playlist.resolved)
            } footer: {
                if playlist.items.isEmpty { Text("Add episodes with Add to Playlist in any episode’s menu.") }
            }
            .listRowBackground(Color.clear)
            Section {
                ForEach(playlist.items, id: \.self) { id in
                    if let entry = playlist.entries[id] {
                        KyroPodcastEpisodeRow(entry: entry)
                    } else {
                        Label("Waiting for this show’s feed to refresh", systemImage: "clock.arrow.circlepath")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .onMove { playlists.moveItems(in: playlist.id, from: $0, to: $1) }
                .onDelete { offsets in
                    for id in offsets.compactMap({ playlist.items.indices.contains($0) ? playlist.items[$0] : nil }) {
                        playlists.remove(id, from: playlist.id)
                    }
                }
            }
            .listRowBackground(Color.white.opacity(0.05))
        }
    }
}

private struct KyroPodcastSmartPlaylist: View {
    let playlist: PodcastPlaylist
    private let playlists = KyroPodcastPlaylists.shared
    private let library = KyroPodcastLibrary.shared

    var body: some View {
        let entries = playlist.evaluate(KyroPodcastEpisodePool.candidates(), facts: KyroPodcastEpisodePool.facts)
        List {
            Section {
                ForEach(PodcastEpisodeFilter.allCases) { filter in
                    Toggle(isOn: Binding(get: { playlist.filters.contains(filter) }, set: { on in
                        var filters = playlist.filters
                        if on { filters.insert(filter) } else { filters.remove(filter) }
                        playlists.updateRules(playlist.id, filters: filters, shows: playlist.shows, days: playlist.days)
                    })) { Label(filter.title, systemImage: filter.symbol) }
                }
                Picker("Released", selection: Binding(get: { playlist.days }, set: {
                    playlists.updateRules(playlist.id, filters: playlist.filters, shows: playlist.shows, days: $0)
                })) {
                    ForEach(PodcastPlaylist.dayOptions, id: \.self) { Text($0 == 0 ? "Any Time" : $0 == 1 ? "Last Day" : "Last \($0) Days").tag($0) }
                }
                NavigationLink {
                    KyroPodcastPlaylistShows(playlist: playlist)
                } label: {
                    LabeledContent("Podcasts", value: playlist.shows.isEmpty ? "All Subscriptions" : "\(playlist.shows.count) selected")
                }
            } header: { Text("Rules") } footer: {
                Text("Unplayed and In Progress match either one. Other rules must all match. Uses each show’s cached episodes.")
            }
            .listRowBackground(Color.white.opacity(0.05))
            Section {
                KyroPodcastPlaylistActions(entries: entries)
            }
            .listRowBackground(Color.clear)
            Section("\(entries.count) Episodes") {
                ForEach(entries) { KyroPodcastEpisodeRow(entry: $0) }
            }
            .listRowBackground(Color.white.opacity(0.05))
        }
    }
}

private struct KyroPodcastPlaylistShows: View {
    let playlist: PodcastPlaylist
    private let playlists = KyroPodcastPlaylists.shared
    private let library = KyroPodcastLibrary.shared

    var body: some View {
        let selected = playlists.playlist(playlist.id)?.shows ?? playlist.shows
        List {
            Section {
                Button {
                    update([])
                } label: {
                    HStack { Text("All Subscriptions").foregroundStyle(.primary); Spacer(); if selected.isEmpty { Image(systemName: "checkmark") } }
                }
            }
            Section("Subscriptions") {
                ForEach(library.shows.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }) { show in
                    Button {
                        update(selected.contains(show.id) ? selected.filter { $0 != show.id } : selected + [show.id])
                    } label: {
                        HStack(spacing: 10) {
                            KyroPodcastArtwork(url: show.artwork, size: 36)
                            Text(show.title).foregroundStyle(.primary).lineLimit(1)
                            Spacer()
                            if selected.contains(show.id) { Image(systemName: "checkmark").foregroundStyle(KyroPodcastPalette.accent) }
                        }
                    }
                    .accessibilityAddTraits(selected.contains(show.id) ? .isSelected : [])
                }
            }
        }
        .navigationTitle("Podcasts").navigationBarTitleDisplayMode(.inline)
    }

    private func update(_ shows: [String]) {
        let current = playlists.playlist(playlist.id) ?? playlist
        playlists.updateRules(playlist.id, filters: current.filters, shows: shows, days: current.days)
    }
}

/// A built-in smart filter, such as New Episodes or Downloaded.
struct KyroPodcastFilterPage: View {
    let filter: PodcastEpisodeFilter
    @Environment(\.nowPlayingShelfCoversPushedPages) private var shelfCoversPushedPages
    private let library = KyroPodcastLibrary.shared
    private let playlists = KyroPodcastPlaylists.shared

    var body: some View {
        let entries = filter == .new ? KyroPodcastEpisodePool.newEntries() : KyroPodcastEpisodePool.entries(filter)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                KyroPodcastPlaylistActions(entries: entries).padding(.bottom, 6)
                if filter == .new {
                    Text("Episodes released since you subscribed that you haven’t started. Playing an episode removes it.")
                        .font(.caption).foregroundStyle(KyroModernStyle.tertiary)
                }
                if entries.isEmpty {
                    Text(Self.empty(filter)).font(.subheadline).foregroundStyle(KyroModernStyle.secondary).padding(.top, 20)
                }
                ForEach(entries) { KyroPodcastEpisodeCard(entry: $0) }
            }
            .padding(.horizontal, 20).padding(.bottom, 24)
        }
        .siloPageBackground()
        .environment(\.colorScheme, .dark)
        .navigationTitle(filter.title).navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            if filter == .new, !entries.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Mark All Seen") { playlists.markSeen(library.shows.map(\.id)) }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { if !shelfCoversPushedPages { KyroRadioPageNowPlayingBar() } }
    }

    static func empty(_ filter: PodcastEpisodeFilter) -> String {
        switch filter {
        case .new: "No new episodes. New releases from your subscriptions appear here after their feeds refresh."
        case .unplayed: "No unplayed episodes in your subscriptions’ cached feeds."
        case .inProgress: "Episodes you have started appear here."
        case .downloaded: "Download an episode to listen offline."
        case .saved: "Save episodes from their menus or the player."
        }
    }
}
#endif
