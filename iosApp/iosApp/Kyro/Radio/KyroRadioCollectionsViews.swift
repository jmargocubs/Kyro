#if os(iOS)
import Observation
import SwiftUI

// Build 156: station collections in the Radio Library. See
// KyroRadioCollections.swift for the model and its rules.

// MARK: - Actions

@MainActor
enum KyroRadioCollectionActions {
    /// A new collection holding `station`, named "New Collection" (or "New
    /// Collection 2"…); renamed from its page. Context menus can't ask for a name.
    @discardableResult
    static func newCollection(with station: KyroRadioStation? = nil, name: String? = nil) -> UUID? {
        let store = KyroRadioCollectionsStore.shared
        let base = name.map(KyroRadioCollectionsState.cleanName) ?? "New Collection"
        var candidate = base.isEmpty ? "New Collection" : base
        var suffix = 2
        while store.collections.contains(where: { $0.name.caseInsensitiveCompare(candidate) == .orderedSame }) {
            candidate = "\(base) \(suffix)"
            suffix += 1
        }
        guard let id = try? store.create(candidate) else { return nil }
        if let station { try? store.add(station, to: id) }
        return id
    }

    static func message(_ error: Error) -> String {
        switch error as? KyroRadioCollectionsState.Failure {
        case .emptyName?: "Enter a name for the collection."
        case .duplicateName?: "You already have a collection with that name."
        case .tooManyCollections?: "You can have up to \(KyroRadioCollectionsState.maxCollections) collections."
        case .alreadyAdded?: "That station is already in this collection."
        case .collectionFull?: "This collection is full. Remove a station first."
        case .unsupportedStation?: "This station can’t be added to a collection."
        case .notFound?, nil: "That collection no longer exists."
        }
    }

    /// A station built from an IPTV history entry, only to add it to a collection.
    static func station(for entry: KyroIPTVHistoryEntry) -> KyroRadioStation {
        var station = KyroRadioStation(id: entry.channelID, name: entry.name, streamURL: nil, favicon: entry.logo)
        station.iptv = KyroIPTVStationSource(providerID: entry.providerID, providerName: entry.providerName,
                                             channelID: entry.channelID, collection: entry.collection,
                                             category: entry.category, guideID: entry.guideID)
        return station
    }
}

/// "Add to Collection" for any station context menu: one check per
/// collection, plus a new collection holding the station.
struct KyroRadioAddToCollectionMenu: View {
    let station: KyroRadioStation
    private let store = KyroRadioCollectionsStore.shared

    var body: some View {
        if KyroRadioCollectionMember(station: station) != nil {
            Menu("Add to Collection", systemImage: "rectangle.stack.badge.plus") {
                ForEach(store.collections) { collection in
                    Toggle(collection.name, isOn: Binding(
                        get: { store.state.contains(station.id, in: collection.id) },
                        set: { _ in try? store.toggle(station, in: collection.id) }))
                }
                if !store.collections.isEmpty { Divider() }
                Button("New Collection with This Station", systemImage: "plus") {
                    KyroRadioCollectionActions.newCollection(with: station)
                }
            }
        }
    }
}

// MARK: - Resolution

/// Turns a collection's members into playable stations. IPTV channels are
/// looked up by ID in the current catalog (bounded, indexed), so a channel
/// that was removed, hidden in Live TV, excluded or reclassified as not music
/// shows as unavailable instead of playing.
@MainActor @Observable
final class KyroRadioCollectionResolver {
    private(set) var iptv: [String: KyroRadioStation] = [:]
    private(set) var unavailable: Set<String> = []
    private(set) var isResolving = false
    @ObservationIgnored private var resolvedKey: String?
    @ObservationIgnored private var detailsRequested = false
    private let music = KyroIPTVMusicLibrary.shared

    func station(for member: KyroRadioCollectionMember) -> KyroRadioStation? {
        switch member.source {
        case .internetRadio:
            guard let station = member.station, !station.playbackCandidates.isEmpty else { return nil }
            return station
        case .iptv:
            return iptv[member.id]
        }
    }

    func isUnavailable(_ member: KyroRadioCollectionMember) -> Bool {
        switch member.source {
        case .internetRadio: member.station != nil && member.station?.isPlayable == false
        case .iptv: unavailable.contains(member.id)
        }
    }

    func resolve(_ members: [KyroRadioCollectionMember]) async {
        let ids = members.filter { $0.source == .iptv }.map(\.id)
        let key = ids.sorted().joined(separator: ",")
            + "|\(LiveTVService.shared.channelCatalogRevision)|\(music.revision)|\(music.preferences.enabled)"
        guard key != resolvedKey else { return }
        isResolving = true
        defer { isResolving = false }
        await music.refresh()
        var found: [String: KyroRadioStation] = [:]
        let active = Set(music.activeIndexes.map(\.providerID))
        let byProvider = Dictionary(grouping: ids) { KyroIPTVMusicLibrary.providerID(of: $0) }
        for (providerID, channelIDs) in byProvider {
            guard let providerID, active.contains(providerID) else { continue }
            for start in stride(from: 0, to: channelIDs.count, by: 200) {
                let batch = Array(channelIDs[start..<min(start + 200, channelIDs.count)])
                for channel in await LiveTVService.shared.musicChannels(providerID: providerID, ids: batch) {
                    guard let collection = music.collection(of: channel),
                          let station = music.station(for: channel, collection: collection) else { continue }
                    found[channel.id] = station
                }
            }
            guard !Task.isCancelled else { return }
        }
        iptv = found
        unavailable = Set(ids).subtracting(found.keys)
        resolvedKey = key
    }

    /// Internet Radio members restored from a backup get their details from
    /// Radio Browser: one bounded request per 100 stations, once per page visit.
    func refreshDetails() async {
        guard !detailsRequested else { return }
        detailsRequested = true
        let store = KyroRadioCollectionsStore.shared
        let missing = Array(store.state.stationsNeedingDetails.prefix(300))
        for start in stride(from: 0, to: missing.count, by: 100) {
            let batch = Array(missing[start..<min(start + 100, missing.count)])
            guard let fresh = try? await KyroRadioBrowserClient.shared.stations(uuids: batch) else { return }
            store.update { $0.refreshDetails(fresh) }
        }
    }
}

// MARK: - Artwork

/// Up to four station logos in a square.
struct KyroRadioCollectionArtwork: View {
    let members: [KyroRadioCollectionMember]
    let size: CGFloat

    var body: some View {
        let shown = Array(members.prefix(4))
        let cell = (size - 2) / 2
        Group {
            if shown.count < 2 {
                KyroRadioSourceArtwork(url: shown.first?.logo, collection: shown.first?.musicCollection,
                                       size: size, decodeSize: size * 2)
            } else {
                VStack(spacing: 2) {
                    ForEach(0..<2, id: \.self) { row in
                        HStack(spacing: 2) {
                            ForEach(0..<2, id: \.self) { column in
                                let index = row * 2 + column
                                if index < shown.count {
                                    KyroRadioSourceArtwork(url: shown[index].logo, collection: shown[index].musicCollection,
                                                           size: cell, decodeSize: cell * 2)
                                } else {
                                    Color.white.opacity(0.06).frame(width: cell, height: cell)
                                }
                            }
                        }
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .background(Color.black.opacity(0.4))
        .clipShape(.rect(cornerRadius: 10))
        .accessibilityHidden(true)
    }
}

// MARK: - Library shelf

/// "My Collections" in the Radio Library.
struct KyroRadioCollectionsShelf: View {
    let open: (KyroRadioShelfLink) -> Void
    @State private var naming = false
    @State private var name = ""
    @State private var error: String?
    private let store = KyroRadioCollectionsStore.shared

    var body: some View {
        let collections = store.collections
        VStack(alignment: .leading, spacing: 10) {
            KyroAudioShelfHeader(title: KyroRadioLibrarySection.collections.title,
                                 caption: collections.isEmpty ? nil : collections.count == 1 ? "1 collection" : "\(collections.count) collections",
                                 seeAll: { open(.collections) })
            if collections.isEmpty {
                HStack(spacing: 12) {
                    Text("Group stations your way, like Country, Sports Radio or Driving.")
                        .font(.footnote).foregroundStyle(KyroSignature.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("New Collection") { name = ""; naming = true }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.bordered)
                }
                .padding(.horizontal, 20)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(collections) { collection in
                            Button { open(.stationCollection(collection.id)) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    KyroRadioCollectionArtwork(members: collection.members, size: 120)
                                    Text(collection.name).font(.subheadline.weight(.semibold))
                                        .foregroundStyle(KyroTheme.textPrimary).lineLimit(1)
                                    Text(Self.count(collection.members.count)).font(.caption)
                                        .foregroundStyle(KyroTheme.textSecondary)
                                }
                                .frame(width: 120, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(collection.name), \(Self.count(collection.members.count))")
                            .accessibilityHint("Opens the collection")
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .scrollIndicators(.hidden)
            }
        }
        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .kyroNewCollectionAlert(isPresented: $naming, name: $name, error: $error) { id in open(.stationCollection(id)) }
    }

    static func count(_ n: Int) -> String { n == 1 ? "1 station" : "\(n) stations" }
}

extension View {
    /// Asks for a name and creates a collection.
    func kyroNewCollectionAlert(isPresented: Binding<Bool>, name: Binding<String>, error: Binding<String?>,
                                created: @escaping (UUID) -> Void = { _ in }) -> some View {
        alert("New Collection", isPresented: isPresented) {
            TextField("Name", text: name)
            Button("Create") {
                do { created(try KyroRadioCollectionsStore.shared.create(name.wrappedValue)) } catch let failure {
                    error.wrappedValue = KyroRadioCollectionActions.message(failure)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Collections organize live stations. Deleting one never removes a station or favorite.")
        }
        .alert("Couldn’t Save Collection", isPresented: Binding(get: { error.wrappedValue != nil },
                                                                 set: { if !$0 { error.wrappedValue = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error.wrappedValue ?? "")
        }
    }
}

// MARK: - All collections

struct KyroRadioCollectionsPage: View {
    @Environment(\.nowPlayingShelfCoversPushedPages) private var shelfCoversPushedPages
    @State private var naming = false
    @State private var name = ""
    @State private var error: String?
    @State private var deleting: KyroRadioStationCollection?
    @State private var renaming: KyroRadioStationCollection?
    @State private var newName = ""
    private let store = KyroRadioCollectionsStore.shared

    var body: some View {
        List {
            if store.collections.isEmpty {
                ContentUnavailableView {
                    Label("No Collections", systemImage: "rectangle.stack")
                } description: {
                    Text("Make collections like Country, Sports Radio or Christmas Music from Internet Radio stations and music channels.")
                } actions: {
                    Button("New Collection") { name = ""; naming = true }.buttonStyle(.borderedProminent)
                }
                .listRowBackground(Color.clear)
            }
            ForEach(store.collections) { collection in
                NavigationLink { KyroRadioCollectionPage(collectionID: collection.id) } label: {
                    HStack(spacing: 12) {
                        KyroRadioCollectionArtwork(members: collection.members, size: 56)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(collection.name).font(.body.weight(.semibold)).foregroundStyle(KyroTheme.textPrimary)
                            Text(KyroRadioCollectionsShelf.count(collection.members.count))
                                .font(.subheadline).foregroundStyle(KyroTheme.textSecondary)
                        }
                    }
                }
                .listRowBackground(Color.clear)
                .swipeActions {
                    Button("Delete", role: .destructive) { deleting = collection }
                    Button("Rename") { newName = collection.name; renaming = collection }.tint(.gray)
                }
                .contextMenu {
                    Button("Rename", systemImage: "pencil") { newName = collection.name; renaming = collection }
                    Button("Delete Collection", systemImage: "trash", role: .destructive) { deleting = collection }
                }
            }
            .onMove { source, destination in store.update { $0.moveCollections(from: source, to: destination) } }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .siloPageBackground()
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !shelfCoversPushedPages { KyroRadioPageNowPlayingBar() }
        }
        .navigationTitle("My Collections")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if store.collections.count > 1 { EditButton() }
                Button { name = ""; naming = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("New Collection")
            }
        }
        .kyroNewCollectionAlert(isPresented: $naming, name: $name, error: $error)
        .alert("Rename Collection", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Save") {
                guard let target = renaming else { return }
                do { try store.update { try $0.rename(target.id, to: newName) } } catch let failure {
                    error = KyroRadioCollectionActions.message(failure)
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete Collection", role: .destructive) {
                if let target = deleting { store.update { $0.delete(target.id) } }
            }
        } message: {
            Text("Only the collection is deleted. Its stations, your favorites and listening history are kept.")
        }
        .tint(KyroTheme.accentInk)
    }
}

// MARK: - One collection

struct KyroRadioCollectionPage: View {
    let collectionID: UUID
    @Environment(\.nowPlayingShelfCoversPushedPages) private var shelfCoversPushedPages
    @Environment(\.dismiss) private var dismiss
    @State private var resolver = KyroRadioCollectionResolver()
    @State private var text = ""
    @State private var addingStations = false
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmingDelete = false
    @State private var error: String?
    private let store = KyroRadioCollectionsStore.shared

    var body: some View {
        Group {
            if let collection = store.state.collection(collectionID) {
                content(collection)
            } else {
                ContentUnavailableView("Collection Deleted", systemImage: "rectangle.stack",
                                       description: Text("This collection no longer exists. Its stations are unaffected."))
            }
        }
        .siloPageBackground()
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !shelfCoversPushedPages { KyroRadioPageNowPlayingBar() }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .tint(KyroTheme.accentInk)
    }

    private func content(_ collection: KyroRadioStationCollection) -> some View {
        let ordered = collection.orderedMembers
        let shown = ordered.filter { $0.matches(text) }
        let playable = ordered.compactMap(resolver.station(for:))
        let context = KyroRadioStationContext(title: collection.name, stations: playable)
        let canReorder = collection.sort == .manual && text.isEmpty
        let showNumbers = store.organization.showChannelNumbers
        return List {
            if collection.members.isEmpty {
                ContentUnavailableView {
                    Label("No Stations Yet", systemImage: "dot.radiowaves.left.and.right")
                } description: {
                    Text("Add Internet Radio stations and music channels. A collection is a set of live stations, not a playlist.")
                } actions: {
                    Button("Add Stations") { addingStations = true }.buttonStyle(.borderedProminent)
                }
                .listRowBackground(Color.clear)
            } else if shown.isEmpty {
                ContentUnavailableView.search(text: text).listRowBackground(Color.clear)
            }
            ForEach(shown) { member in
                KyroRadioCollectionMemberRow(member: member, station: resolver.station(for: member),
                                             unavailable: resolver.isUnavailable(member), resolving: resolver.isResolving,
                                             showNumber: showNumbers, context: context)
                    .swipeActions {
                        Button("Remove", role: .destructive) { store.update { $0.remove(member.id, from: collectionID) } }
                    }
            }
            .onMove(perform: canReorder ? { source, destination in
                store.update { $0.moveMembers(in: collectionID, from: source, to: destination) }
            } : nil)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .searchable(text: $text, prompt: showNumbers && collection.hasChannelNumbers ? "Search by name or channel number" : "Search this collection")
        .navigationTitle(collection.name)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if canReorder && collection.members.count > 1 { EditButton() }
                Menu {
                    Button("Add Stations", systemImage: "plus") { addingStations = true }
                    Picker("Sort", selection: Binding(get: { collection.sort },
                                                      set: { sort in store.update { $0.setSort(sort, for: collectionID) } })) {
                        ForEach(KyroRadioStationCollection.Sort.allCases.filter { $0 != .channelNumber || collection.hasChannelNumbers }) {
                            Text($0.title).tag($0)
                        }
                    }
                    Button("Rename", systemImage: "pencil") { newName = collection.name; renaming = true }
                    Button("Delete Collection", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                    Divider()
                    KyroOpenSidebarMenuItem()
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("Collection Options")
            }
        }
        .sheet(isPresented: $addingStations) { KyroRadioCollectionAddStationsSheet(collectionID: collectionID) }
        .alert("Rename Collection", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Save") {
                do { try store.update { try $0.rename(collectionID, to: newName) } } catch let failure {
                    error = KyroRadioCollectionActions.message(failure)
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Couldn’t Rename", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
        .confirmationDialog("Delete “\(collection.name)”?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete Collection", role: .destructive) {
                store.update { $0.delete(collectionID) }
                dismiss()
            }
        } message: {
            Text("Only the collection is deleted. Its stations, your favorites and listening history are kept.")
        }
        .task(id: collection.members.map(\.id).joined(separator: ",")) {
            await resolver.resolve(collection.members)
            await resolver.refreshDetails()
        }
    }
}

private struct KyroRadioCollectionMemberRow: View {
    let member: KyroRadioCollectionMember
    let station: KyroRadioStation?
    let unavailable: Bool
    let resolving: Bool
    let showNumber: Bool
    let context: KyroRadioStationContext
    private let player = KyroRadioPlayer.shared

    var body: some View {
        let current = player.station?.id == member.id
        Button {
            if let station { KyroRadioStationNavigator.shared.play(station, in: context) }
        } label: {
            HStack(spacing: 12) {
                KyroRadioSourceArtwork(url: member.logo, collection: member.musicCollection, size: 52, decodeSize: 104)
                    .clipShape(.rect(cornerRadius: 6))
                    .opacity(station == nil ? 0.45 : 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(KyroRadioStationPresentation.cleanName(member.name, collection: member.musicCollection))
                        .font(.body.weight(.semibold))
                        .foregroundStyle(current ? KyroTheme.accentInk : KyroTheme.textPrimary)
                        .lineLimit(2)
                    Text(detail).font(.caption).foregroundStyle(KyroTheme.textSecondary).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if current && player.isPlaying {
                    Image(systemName: "waveform").foregroundStyle(KyroTheme.accentInk).accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(station == nil)
        .listRowBackground(Color.clear)
        .accessibilityLabel(station == nil ? "\(member.name), unavailable" : "Play \(member.name)")
        .contextMenu {
            if let station { KyroRadioAddToCollectionMenu(station: station) }
        }
    }

    private var detail: String {
        var parts: [String] = []
        if showNumber, let number = member.channelNumber { parts.append(KyroRadioChannelNumber.label(number)) }
        switch member.source {
        case .internetRadio:
            parts.append("Internet Radio")
            if let location = member.station?.location, !location.isEmpty { parts.append(location) }
            if member.station == nil { parts.append("Loading details…") }
        case .iptv:
            parts.append(member.musicCollection?.title ?? "IPTV Music")
            if let provider = member.providerName, !provider.isEmpty { parts.append(provider) }
        }
        if unavailable {
            parts.append(member.source == .iptv
                         ? "Unavailable: removed by the provider, hidden in Live TV or not in Radio"
                         : "Unavailable: no playable stream")
        } else if station == nil, member.source == .iptv, resolving {
            parts.append("Checking…")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Add stations

/// Find stations to add: saved and recent stations, Internet Radio by name,
/// or music channels from IPTV providers.
struct KyroRadioCollectionAddStationsSheet: View {
    enum Source: String, CaseIterable, Identifiable {
        case saved = "Saved", internet = "Internet Radio", music = "Music Channels"
        var id: String { rawValue }
    }

    let collectionID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var source: Source = .saved
    @State private var text = ""
    @State private var directory = KyroRadioDiscoverModel()
    @State private var musicSearch = KyroIPTVMusicSearch()
    @State private var iptvFavorites: [KyroRadioStation] = []
    @State private var message: String?
    private let store = KyroRadioCollectionsStore.shared
    private let library = KyroRadioLibrary.shared
    private let music = KyroIPTVMusicLibrary.shared

    private var sources: [Source] {
        music.availableCollections.isEmpty ? [.saved, .internet] : Source.allCases
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Source", selection: $source) {
                        ForEach(sources) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                }
                switch source {
                case .saved: savedRows
                case .internet: internetRows
                case .music: musicRows
                }
            }
            .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: source == .internet ? "Station name or call sign" : "Search stations")
            .navigationTitle("Add Stations")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .alert("Couldn’t Add Station", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(message ?? "") }
            .task { iptvFavorites = await music.favoriteStations() }
            .task(id: "\(source.rawValue)|\(text)") { await search() }
        }
        .tint(KyroTheme.accentInk)
    }

    private func search() async {
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch source {
        case .saved: return
        case .internet:
            guard term.count >= 2 else { return }
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            directory.update(KyroRadioQuery(text: term, field: .name))
        case .music:
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            await musicSearch.search(term, in: nil)
        }
    }

    @ViewBuilder
    private var savedRows: some View {
        let radio = (library.favorites + library.history).map(\.station)
        let iptvRecent = music.history.map(KyroRadioCollectionActions.station(for:))
        var seen = Set<String>()
        let all = (radio + iptvFavorites + iptvRecent).filter { seen.insert($0.id).inserted }
        let matching = all.filter { station in
            text.isEmpty || station.matches(text)
                || KyroRadioChannelNumber.searchedNumber(text).map { KyroRadioChannelNumber.number(for: station) == $0 } == true
        }
        if all.isEmpty {
            Text("Favorite or play stations to find them here, or search Internet Radio and music channels.")
                .foregroundStyle(.secondary).listRowBackground(Color.clear)
        } else if matching.isEmpty {
            ContentUnavailableView.search(text: text).listRowBackground(Color.clear)
        }
        ForEach(matching) { row($0) }
    }

    @ViewBuilder
    private var internetRows: some View {
        if text.trimmingCharacters(in: .whitespaces).count < 2 {
            Text("Search Radio Browser by station name or call sign.").foregroundStyle(.secondary).listRowBackground(Color.clear)
        } else {
            switch directory.phase {
            case .idle, .loading: ProgressView().listRowBackground(Color.clear)
            case .failed(let error): Text(error).foregroundStyle(.secondary).listRowBackground(Color.clear)
            case .loaded:
                if directory.stations.isEmpty { ContentUnavailableView.search(text: text).listRowBackground(Color.clear) }
                ForEach(directory.stations.prefix(60)) { row($0) }
            }
        }
    }

    @ViewBuilder
    private var musicRows: some View {
        if text.trimmingCharacters(in: .whitespaces).count < 2 {
            Text("Search music channels by name or channel number.").foregroundStyle(.secondary).listRowBackground(Color.clear)
        } else if musicSearch.isSearching && musicSearch.results.isEmpty {
            ProgressView().listRowBackground(Color.clear)
        } else {
            if musicSearch.results.isEmpty { ContentUnavailableView.search(text: text).listRowBackground(Color.clear) }
            ForEach(musicSearch.results) { row($0) }
        }
    }

    private func row(_ station: KyroRadioStation) -> some View {
        let added = store.state.contains(station.id, in: collectionID)
        return HStack(spacing: 12) {
            KyroRadioArtwork(station: station, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(KyroRadioStationPresentation.title(station)).lineLimit(1)
                Text(KyroRadioStationAddLine.line(station, showNumber: store.organization.showChannelNumbers))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                do { try store.toggle(station, in: collectionID) } catch { message = KyroRadioCollectionActions.message(error) }
            } label: {
                Image(systemName: added ? "checkmark.circle.fill" : "plus.circle")
                    .font(.title2)
                    .foregroundStyle(added ? KyroTheme.accent : KyroTheme.accentInk)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(added ? "Remove \(station.name) from collection" : "Add \(station.name) to collection")
        }
    }
}

/// The source line under a station in lists that add or browse stations.
enum KyroRadioStationAddLine {
    static func line(_ station: KyroRadioStation, showNumber: Bool) -> String {
        var parts: [String] = []
        if showNumber, let number = KyroRadioChannelNumber.number(for: station) { parts.append(KyroRadioChannelNumber.label(number)) }
        parts.append(KyroRadioStationPresentation.source(station))
        if station.iptv == nil, !station.location.isEmpty { parts.append(station.location) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Now Playing

/// The current station's collections, in Station Info.
struct KyroRadioNowPlayingCollections: View {
    let station: KyroRadioStation
    @State private var naming = false
    @State private var name = ""
    @State private var error: String?
    private let store = KyroRadioCollectionsStore.shared

    var body: some View {
        if KyroRadioCollectionMember(station: station) != nil {
            Section {
                ForEach(store.collections) { collection in
                    Toggle(collection.name, isOn: Binding(
                        get: { store.state.contains(station.id, in: collection.id) },
                        set: { _ in
                            do { try store.toggle(station, in: collection.id) } catch { self.error = KyroRadioCollectionActions.message(error) }
                        }))
                }
                Button("New Collection", systemImage: "plus") { name = ""; naming = true }
            } header: {
                Text("Collections")
            } footer: {
                Text("Collections organize live stations. Previous and Next follow a collection you start a station from.")
            }
            .kyroNewCollectionAlert(isPresented: $naming, name: $name, error: $error) { id in
                try? store.add(station, to: id)
            }
        }
    }
}

// MARK: - Settings

struct KyroRadioOrganizationSettingsSection: View {
    private let store = KyroRadioCollectionsStore.shared

    var body: some View {
        Section {
            NavigationLink { KyroRadioCollectionsPage() } label: {
                LabeledContent("My Collections", value: store.collections.isEmpty ? "None" : "\(store.collections.count)")
            }
            Toggle("Show Channel Numbers", isOn: Binding(get: { store.organization.showChannelNumbers },
                                                         set: { value in store.setOrganization { $0.showChannelNumbers = value } }))
        } header: {
            Text("Organization")
        } footer: {
            Text("Channel numbers appear only when your IPTV provider labels a channel with one in its name, such as “Ch 26”. Kyro never makes numbers up. Collections back up with Internet Radio stations; IPTV channels in them stay on this iPhone.")
        }
    }
}
#endif
