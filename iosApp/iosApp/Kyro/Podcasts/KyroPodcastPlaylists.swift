#if os(iOS) || KYRO_PODCAST_HOST_TESTS
import Foundation
import Observation

// Build 142: episode playlists, smart filters, new-episode marks and the
// Apple-ID-to-subscription map that lets Discover cards show subscription state.
// Stored under their own key so the Build 133 library schema is untouched.

enum PodcastEpisodeFilter: String, Codable, CaseIterable, Identifiable, Sendable {
    case new, unplayed, inProgress, downloaded, saved
    var id: String { rawValue }

    var title: String {
        switch self {
        case .new: "New Episodes"
        case .unplayed: "Unplayed"
        case .inProgress: "In Progress"
        case .downloaded: "Downloaded"
        case .saved: "Saved"
        }
    }

    var symbol: String {
        switch self {
        case .new: "sparkles"
        case .unplayed: "circle"
        case .inProgress: "circle.lefthalf.filled"
        case .downloaded: "arrow.down.circle"
        case .saved: "bookmark"
        }
    }

    /// Unplayed and In Progress are alternatives; the rest must all hold.
    var isStatus: Bool { self == .unplayed || self == .inProgress }
}

/// What a filter needs to know about one episode.
struct PodcastEpisodeFacts: Equatable, Sendable {
    var progress: PodcastProgress?
    var saved = false
    var downloaded = false
    var isNew = false
    /// Build 161: marked played or caught up in the listening ledger.
    var cleared = false

    var played: Bool { progress?.played == true || cleared && (progress?.resumable ?? 0) == 0 }
    var inProgress: Bool { !played && (progress?.resumable ?? 0) > 0 }
    var unplayed: Bool { !played && (progress?.resumable ?? 0) == 0 }

    func matches(_ filters: Set<PodcastEpisodeFilter>) -> Bool {
        let status = filters.filter(\.isStatus)
        if !status.isEmpty, !status.contains(where: { $0 == .unplayed ? unplayed : inProgress }) { return false }
        if filters.contains(.downloaded), !downloaded { return false }
        if filters.contains(.saved), !saved { return false }
        if filters.contains(.new), !isNew { return false }
        return true
    }
}

struct PodcastPlaylist: Codable, Identifiable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case manual, smart }

    var id: UUID
    var name: String
    var kind: Kind
    /// Manual: episode IDs in play order. An ID without an entry is waiting for
    /// its feed (for example after a restore) and is resolved later.
    var items: [String] = []
    var entries: [String: PodcastEntry] = [:]
    /// Smart: rules over subscribed shows' cached episodes.
    var filters: Set<PodcastEpisodeFilter> = []
    var shows: [String] = []
    var days = 0

    static let dayOptions = [0, 1, 3, 7, 14, 30]

    init(id: UUID = UUID(), name: String, kind: Kind) {
        self.id = id
        self.name = name
        self.kind = kind
    }

    private enum CodingKeys: String, CodingKey { case id, name, kind, items, entries, filters, shows, days }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        kind = (try? values.decode(Kind.self, forKey: .kind)) ?? .manual
        items = (try? values.decodeIfPresent([String].self, forKey: .items)) ?? []
        entries = (try? values.decodeIfPresent([String: PodcastEntry].self, forKey: .entries)) ?? [:]
        let raw = (try? values.decodeIfPresent([String].self, forKey: .filters)) ?? []
        filters = Set(raw.compactMap(PodcastEpisodeFilter.init(rawValue:)))
        shows = (try? values.decodeIfPresent([String].self, forKey: .shows)) ?? []
        days = (try? values.decodeIfPresent(Int.self, forKey: .days)).flatMap { $0 } ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(name, forKey: .name)
        try values.encode(kind, forKey: .kind)
        try values.encode(items, forKey: .items)
        try values.encode(entries, forKey: .entries)
        try values.encode(filters.map(\.rawValue).sorted(), forKey: .filters)
        try values.encode(shows, forKey: .shows)
        try values.encode(days, forKey: .days)
    }

    /// Resolved manual entries in order.
    var resolved: [PodcastEntry] { items.compactMap { entries[$0] } }
    var pendingCount: Int { items.filter { entries[$0] == nil }.count }

    /// Smart playlist contents from `candidates`, newest first.
    func evaluate(_ candidates: [PodcastEntry], facts: (PodcastEntry) -> PodcastEpisodeFacts,
                  now: Date = Date(), limit: Int = 300) -> [PodcastEntry] {
        let showSet = Set(shows)
        let oldest = days > 0 ? now.addingTimeInterval(-Double(days) * 86_400) : nil
        var seen = Set<String>()
        return candidates
            .filter { entry in
                guard seen.insert(entry.id).inserted else { return false }
                if !showSet.isEmpty, !showSet.contains(entry.episode.showID) { return false }
                if let oldest, (entry.episode.published ?? .distantPast) < oldest { return false }
                return facts(entry).matches(filters)
            }
            .sorted { ($0.episode.published ?? .distantPast) > ($1.episode.published ?? .distantPast) }
            .prefix(limit).map { $0 }
    }
}

@MainActor @Observable
final class KyroPodcastPlaylists {
    static let shared = KyroPodcastPlaylists()
    static let key = "kyrox.podcasts.playlists.v1"
    static let maxPlaylists = 50
    static let maxItems = 300
    nonisolated static let maxName = 40
    static let newWindow: TimeInterval = 30 * 86_400

    private struct State: Codable {
        var playlists: [PodcastPlaylist] = []
        var baselines: [String: Date] = [:]
        var appleShows: [String: String] = [:]

        init() {}
        private enum CodingKeys: String, CodingKey { case playlists, baselines, appleShows }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            playlists = (try? values.decodeIfPresent([PodcastPlaylist].self, forKey: .playlists)) ?? []
            baselines = (try? values.decodeIfPresent([String: Date].self, forKey: .baselines)) ?? [:]
            appleShows = (try? values.decodeIfPresent([String: String].self, forKey: .appleShows)) ?? [:]
        }
    }

    private(set) var playlists: [PodcastPlaylist]
    /// Per subscribed show: episodes published after this are new until played.
    private(set) var baselines: [String: Date]
    private(set) var appleShows: [String: String]
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let state = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
        playlists = state.playlists
        baselines = state.baselines
        appleShows = state.appleShows
    }

    // MARK: Names

    /// Plain, portable, at most 40 characters. Never contains an address.
    nonisolated static func cleanName(_ text: String) -> String {
        var name = String(text.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F && $0 != "|" })
        name = name.replacingOccurrences(of: "://", with: " ")
        while name.contains("..") { name = name.replacingOccurrences(of: "..", with: ".") }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix("/") { name.removeFirst() }
        if name.lowercased().contains("bearer ") { name = "" }
        return String(name.prefix(maxName)).trimmingCharacters(in: .whitespaces)
    }

    func uniqueName(_ text: String, excluding id: UUID? = nil) -> String {
        let base = Self.cleanName(text).isEmpty ? "Playlist" : Self.cleanName(text)
        let taken = Set(playlists.filter { $0.id != id }.map { $0.name.lowercased() })
        if !taken.contains(base.lowercased()) { return base }
        for number in 2...999 {
            let suffix = " \(number)"
            let candidate = String(base.prefix(Self.maxName - suffix.count)) + suffix
            if !taken.contains(candidate.lowercased()) { return candidate }
        }
        return String(UUID().uuidString.prefix(8))
    }

    // MARK: Playlists

    func playlist(_ id: UUID) -> PodcastPlaylist? { playlists.first { $0.id == id } }

    @discardableResult
    func create(name: String, kind: PodcastPlaylist.Kind, filters: Set<PodcastEpisodeFilter> = [.unplayed]) -> UUID? {
        guard playlists.count < Self.maxPlaylists else { return nil }
        var playlist = PodcastPlaylist(name: uniqueName(name), kind: kind)
        if kind == .smart { playlist.filters = filters }
        playlists.append(playlist)
        persist()
        return playlist.id
    }

    func rename(_ id: UUID, to name: String) {
        guard let index = index(id) else { return }
        let clean = uniqueName(name, excluding: id)
        guard clean != playlists[index].name else { return }
        playlists[index].name = clean
        persist()
    }

    func delete(_ id: UUID) {
        guard let index = index(id) else { return }
        playlists.remove(at: index)
        persist()
    }

    func movePlaylists(from source: IndexSet, to destination: Int) {
        guard !source.isEmpty, source.allSatisfy(playlists.indices.contains), (0...playlists.count).contains(destination) else { return }
        let moving = source.sorted().map { playlists[$0] }
        var remaining = playlists.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        let target = destination - source.filter { $0 < destination }.count
        remaining.insert(contentsOf: moving, at: max(0, min(target, remaining.count)))
        playlists = remaining
        persist()
    }

    @discardableResult
    func add(_ entry: PodcastEntry, to id: UUID) -> Bool {
        guard let index = index(id), playlists[index].kind == .manual,
              playlists[index].items.count < Self.maxItems, !playlists[index].items.contains(entry.id) else { return false }
        playlists[index].items.append(entry.id)
        playlists[index].entries[entry.id] = entry
        persist()
        return true
    }

    func contains(_ entryID: String, in id: UUID) -> Bool { playlist(id)?.items.contains(entryID) == true }

    func remove(_ entryID: String, from id: UUID) {
        guard let index = index(id), playlists[index].items.contains(entryID) else { return }
        playlists[index].items.removeAll { $0 == entryID }
        playlists[index].entries[entryID] = nil
        persist()
    }

    func moveItems(in id: UUID, from source: IndexSet, to destination: Int) {
        guard let index = index(id) else { return }
        var items = playlists[index].items
        guard !source.isEmpty, source.allSatisfy(items.indices.contains), (0...items.count).contains(destination) else { return }
        let moving = source.sorted().map { items[$0] }
        items = items.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        let target = destination - source.filter { $0 < destination }.count
        items.insert(contentsOf: moving, at: max(0, min(target, items.count)))
        playlists[index].items = items
        persist()
    }

    func updateRules(_ id: UUID, filters: Set<PodcastEpisodeFilter>, shows: [String], days: Int) {
        guard let index = index(id), playlists[index].kind == .smart else { return }
        var unique = Set<String>()
        let showList = shows.filter { unique.insert($0).inserted }.prefix(150).map { $0 }
        let dayValue = PodcastPlaylist.dayOptions.contains(days) ? days : 0
        guard playlists[index].filters != filters || playlists[index].shows != showList || playlists[index].days != dayValue else { return }
        playlists[index].filters = filters
        playlists[index].shows = showList
        playlists[index].days = dayValue
        persist()
    }

    /// Fills in manual items restored from a backup once their feeds are cached.
    func resolvePending(_ lookup: (String) -> PodcastEntry?) {
        var changed = false
        for index in playlists.indices where playlists[index].kind == .manual {
            for id in playlists[index].items where playlists[index].entries[id] == nil {
                if let entry = lookup(id) { playlists[index].entries[id] = entry; changed = true }
            }
        }
        if changed { persist() }
    }

    // MARK: New episodes

    /// Subscriptions gain a baseline the first time they are seen, so only
    /// episodes released afterwards are new. Unsubscribed shows are dropped.
    func reconcile(subscribed: [String], now: Date = Date()) {
        let current = Set(subscribed)
        var updated = baselines.filter { current.contains($0.key) }
        for id in subscribed where updated[id] == nil { updated[id] = now }
        guard updated != baselines else { return }
        baselines = updated
        persist()
    }

    func isNew(_ entry: PodcastEntry, progress: PodcastProgress?, now: Date = Date()) -> Bool {
        guard progress == nil, let published = entry.episode.published,
              let baseline = baselines[entry.episode.showID] else { return false }
        return published > baseline && published <= now.addingTimeInterval(86_400) && now.timeIntervalSince(published) < Self.newWindow
    }

    func markSeen(_ showIDs: [String], now: Date = Date()) {
        var updated = baselines
        for id in showIDs where updated[id] != nil { updated[id] = now }
        guard updated != baselines else { return }
        baselines = updated
        persist()
    }

    // MARK: Apple IDs

    func remember(appleID: String, showID: String) {
        guard (1...20).contains(appleID.count), appleID.allSatisfy(\.isNumber), appleShows[appleID] != showID else { return }
        if appleShows.count >= 400, let any = appleShows.keys.first { appleShows[any] = nil }
        appleShows[appleID] = showID
        persist()
    }

    func showID(forApple appleID: String) -> String? { appleShows[appleID] }

    // MARK: Backup support

    /// Replaces the playlists with `incoming`, matching by name. Local items a
    /// backup cannot carry (private feeds) stay in a same-named playlist.
    func replacePortable(_ incoming: [PodcastPlaylist], keepLocal: (String) -> Bool) {
        let byName = Dictionary(playlists.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        playlists = incoming.prefix(Self.maxPlaylists).map { value in
            guard var existing = byName[value.name.lowercased()] else { return value }
            let kept = existing.kind == .manual && value.kind == .manual ? existing.items.filter(keepLocal) : []
            existing.name = value.name
            existing.kind = value.kind
            existing.filters = value.filters
            existing.shows = value.shows
            existing.days = value.days
            let items = value.items + kept.filter { !value.items.contains($0) }
            existing.entries = existing.entries.filter { items.contains($0.key) }
            existing.items = Array(items.prefix(Self.maxItems))
            return existing
        }
        persist()
    }

    private func index(_ id: UUID) -> Int? { playlists.firstIndex { $0.id == id } }

    private func persist() {
        var state = State()
        state.playlists = playlists
        state.baselines = baselines
        state.appleShows = appleShows
        if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: Self.key) }
    }
}

// MARK: - Settings Backup

/// Discovery region and playlists. Registered next to `KyroPodcastBackup`.
enum KyroPodcastDiscoveryBackup {
    private struct InvalidValue: Error {}
    static let maxPlaylists = 10
    static let maxReferences = 120
    static let maxShowsPerPlaylist = 20

    @MainActor
    static func make(playlists: KyroPodcastPlaylists, region: PodcastRegionStore, library: KyroPodcastLibrary) -> [BackupSetting] {
        [
            BackupSetting(id: "podcasts.discoverRegion", group: .podcasts, title: "Podcast discovery region",
                validate: { regionValue($0) != nil },
                read: { .string(region.selection ?? "device") },
                write: {
                    guard let value = regionValue($0) else { throw InvalidValue() }
                    region.select(value == "device" ? nil : value)
                },
                label: { value in
                    guard let code = regionValue(value) else { return "Custom" }
                    return code == "device" ? "Device region" : PodcastRegion.name(code)
                }),
            BackupSetting(id: "podcasts.playlists", group: .podcasts, title: "Podcast playlists",
                validate: { decode($0) != nil },
                read: { encode(playlists.playlists, shows: library.shows) },
                write: {
                    guard let incoming = decode($0) else { throw InvalidValue() }
                    let localized = incoming.map { localize($0, shows: library.shows) }
                    let portable = Set(library.shows.filter { identity($0) != nil }.map(\.id))
                    playlists.replacePortable(localized) { id in
                        // Keep items from shows a backup cannot describe.
                        let show = id.split(separator: ":", maxSplits: 1).first.map(String.init) ?? ""
                        return !portable.contains(show) && library.shows.contains { $0.id == show }
                    }
                    playlists.resolvePending { id in lookup(id, library: library) }
                },
                label: { value in
                    let count = decode(value)?.count ?? 0
                    return count == 1 ? "1 playlist" : "\(count) playlists"
                })
        ]
    }

    static func regionValue(_ value: BackupValue) -> String? {
        guard case .string(let text) = value, text == "device" || PodcastRegion.isValid(text) else { return nil }
        return text
    }

    // MARK: Portable identities

    /// The same public identity the podcast library backup uses: the hash of
    /// the directory-discovered HTTPS feed. Private or manual feeds have none.
    static func identity(_ show: PodcastShow) -> String? {
        guard let feed = show.portableFeed, PodcastAddress.portable(feed) else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._~/-:")
        guard feed.absoluteString.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return PodcastAddress.fingerprint(feed.absoluteString)
    }

    static func isHash(_ text: Substring) -> Bool {
        text.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// Local show ID → portable ID. A 64-character ID with no local show is a
    /// reference waiting for its subscription and is kept as it is.
    private static func portableShow(_ id: String, shows: [PodcastShow]) -> String? {
        if let show = shows.first(where: { $0.id == id }) { return identity(show) }
        return isHash(Substring(id)) ? id : nil
    }

    private static func localShow(_ portable: String, shows: [PodcastShow]) -> String {
        shows.first { identity($0) == portable }?.id ?? portable
    }

    private static func portableEpisode(_ id: String, shows: [PodcastShow]) -> String? {
        let parts = id.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, isHash(parts[1]), let show = portableShow(String(parts[0]), shows: shows) else { return nil }
        return show + ":" + parts[1]
    }

    @MainActor
    static func lookup(_ id: String, library: KyroPodcastLibrary) -> PodcastEntry? {
        let show = String(id.split(separator: ":", maxSplits: 1).first ?? "")
        guard let subscribed = library.shows.first(where: { $0.id == show }),
              let episode = library.episodes[show]?.first(where: { $0.id == id }) else { return nil }
        return PodcastEntry(episode, show: subscribed)
    }

    // MARK: Encoding

    static func encode(_ playlists: [PodcastPlaylist], shows: [PodcastShow]) -> BackupValue {
        var budget = maxReferences
        return .array(playlists.prefix(maxPlaylists).map { playlist in
            var fields: [String: BackupValue] = ["name": .string(playlist.name), "kind": .string(playlist.kind.rawValue)]
            switch playlist.kind {
            case .manual:
                let refs = playlist.items.compactMap { portableEpisode($0, shows: shows) }.prefix(min(64, budget))
                budget -= refs.count
                if !refs.isEmpty { fields["episodes"] = .array(refs.map { .string($0) }) }
            case .smart:
                fields["rules"] = .string(playlist.filters.map(\.rawValue).sorted().joined(separator: ",") + "|\(playlist.days)")
                let ids = playlist.shows.compactMap { portableShow($0, shows: shows) }.prefix(maxShowsPerPlaylist)
                if !ids.isEmpty { fields["podcasts"] = .array(ids.map { .string($0) }) }
            }
            return .record(fields)
        })
    }

    /// Strictly validated; nothing is partially accepted.
    static func decode(_ value: BackupValue) -> [PodcastPlaylist]? {
        guard case .array(let rows) = value, rows.count <= maxPlaylists else { return nil }
        var names = Set<String>()
        var references = 0
        var result: [PodcastPlaylist] = []
        for row in rows {
            guard case .record(let fields) = row, Set(fields.keys).isSubset(of: ["name", "kind", "episodes", "rules", "podcasts"]),
                  case .string(let name) = fields["name"], !name.isEmpty, KyroPodcastPlaylists.cleanName(name) == name,
                  names.insert(name.lowercased()).inserted,
                  case .string(let kindText) = fields["kind"], let kind = PodcastPlaylist.Kind(rawValue: kindText) else { return nil }
            var playlist = PodcastPlaylist(name: name, kind: kind)
            switch kind {
            case .manual:
                guard fields["rules"] == nil, fields["podcasts"] == nil else { return nil }
                if let episodes = fields["episodes"] {
                    guard let ids = strings(episodes, maximum: 64), !ids.isEmpty, Set(ids).count == ids.count else { return nil }
                    for id in ids {
                        let parts = id.split(separator: ":", maxSplits: 1)
                        guard parts.count == 2, isHash(parts[0]), isHash(parts[1]) else { return nil }
                    }
                    references += ids.count
                    playlist.items = ids
                }
            case .smart:
                guard fields["episodes"] == nil, case .string(let rules) = fields["rules"] else { return nil }
                let parts = rules.split(separator: "|", omittingEmptySubsequences: false)
                guard parts.count == 2, let days = Int(parts[1]), PodcastPlaylist.dayOptions.contains(days) else { return nil }
                let raw = parts[0].isEmpty ? [] : parts[0].split(separator: ",").map(String.init)
                let filters = raw.compactMap(PodcastEpisodeFilter.init(rawValue:))
                guard filters.count == raw.count, Set(filters).count == filters.count,
                      filters.map(\.rawValue) == filters.map(\.rawValue).sorted() else { return nil }
                playlist.filters = Set(filters)
                playlist.days = days
                if let podcasts = fields["podcasts"] {
                    guard let ids = strings(podcasts, maximum: maxShowsPerPlaylist), !ids.isEmpty,
                          Set(ids).count == ids.count, ids.allSatisfy({ isHash(Substring($0)) }) else { return nil }
                    playlist.shows = ids
                }
            }
            result.append(playlist)
        }
        return references <= maxReferences ? result : nil
    }

    /// Converts portable show IDs in a decoded playlist to local subscriptions.
    static func localize(_ playlist: PodcastPlaylist, shows: [PodcastShow]) -> PodcastPlaylist {
        var local = playlist
        local.items = playlist.items.map { id in
            let parts = id.split(separator: ":", maxSplits: 1)
            return localShow(String(parts[0]), shows: shows) + ":" + parts[1]
        }
        local.shows = playlist.shows.map { localShow($0, shows: shows) }
        return local
    }

    private static func strings(_ value: BackupValue, maximum: Int) -> [String]? {
        guard case .array(let values) = value, values.count <= maximum else { return nil }
        var result: [String] = []
        for value in values {
            guard case .string(let text) = value, !SettingsBackupSafety.isSuspiciousValue(value) else { return nil }
            result.append(text)
        }
        return result
    }
}
#endif
