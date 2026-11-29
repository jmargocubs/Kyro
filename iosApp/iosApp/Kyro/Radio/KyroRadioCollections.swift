#if os(iOS) || KYRO_STANDALONE_TESTS
import Foundation
import Observation

// Build 156: station collections the listener makes ("Country", "Sports
// Radio", "Favorites for Driving"). A collection organizes live stations; it
// is not a playlist and never plays songs in order.
//
// Members are stable station references:
// - Internet Radio: Radio Browser's station UUID, with the station's saved
//   details (as favorites keep them), so it plays offline.
// - IPTV music: the catalog channel ID ("<provider>:<channel>"), its name,
//   collection and category only. Never the stream address, which can carry
//   provider credentials. The channel is resolved against the current catalog
//   when played, so hidden categories, excluded providers and removed
//   channels are respected.
//
// Deleting a collection removes only the collection: never a station, a
// favorite, history or anything from a provider.

/// A station number a provider wrote into the channel's own name, such as
/// "SiriusXM Ch 26 Classic Vinyl" or "026 | Classic Vinyl". Only explicit
/// labels are read; a number that is part of a name ("Hits 1", "#1 Hits",
/// "101.1 The Fox", "80s on 8") is never taken as a channel number. Radio Browser
/// stations have no channel numbers.
enum KyroRadioChannelNumber {
    static let range = 1...9_999

    private static let patterns: [NSRegularExpression] = [
        // "Ch 26", "CH.26", "Channel 26", "Chan #26"
        #"(?:^|[^A-Za-z])(?:ch|chan|channel)\.?\s*#?\s*(\d{1,4})(?![\d.])"#,
        // "026 | Classic Vinyl", "26 - Classic Vinyl", "26: Hits"
        #"^\s*(\d{1,4})\s*[|:\-–—]\s+\S"#,
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    /// The labelled number in a provider channel name, or nil.
    static func parse(_ name: String) -> Int? {
        let range = NSRange(name.startIndex..., in: name)
        for pattern in patterns {
            guard let match = pattern.firstMatch(in: name, range: range), match.numberOfRanges > 1,
                  let digits = Range(match.range(at: 1), in: name), let value = Int(name[digits]),
                  Self.range.contains(value) else { continue }
            return value
        }
        return nil
    }

    /// The number for a station, IPTV channels only.
    static func number(for station: KyroRadioStation) -> Int? {
        station.iptv == nil ? nil : parse(station.name)
    }

    static func label(_ number: Int) -> String { "Ch \(number)" }

    /// True when the search text asks for a channel number ("26", "ch 26").
    static func searchedNumber(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value = Int(trimmed), range.contains(value) { return value }
        return parse(trimmed).flatMap { trimmed.count <= 12 ? $0 : nil }
    }
}

/// One station in a collection.
struct KyroRadioCollectionMember: Codable, Hashable, Identifiable, Sendable {
    enum Source: String, Codable, Sendable { case internetRadio, iptv }

    /// The station's stable ID: Radio Browser UUID or IPTV catalog channel ID.
    let id: String
    var name: String
    var logo: URL?
    var source: Source
    /// IPTV only.
    var musicCollection: KyroMusicCollection?
    var category: String?
    var providerName: String?
    /// Internet Radio only: the saved details. nil after a backup restore
    /// until Radio Browser fills them in.
    var station: KyroRadioStation?
    var added: Date

    static let maxNameLength = 120

    /// A member for `station`, or nil when the station has no stable ID.
    init?(station: KyroRadioStation, now: Date = Date()) {
        if let iptv = station.iptv {
            guard !iptv.channelID.isEmpty, iptv.channelID.count <= 300 else { return nil }
            id = iptv.channelID
            source = .iptv
            musicCollection = iptv.collection
            category = String(iptv.category.prefix(Self.maxNameLength))
            providerName = String(iptv.providerName.prefix(Self.maxNameLength))
            logo = Self.safeLogo(station.favicon)
            self.station = nil
        } else {
            guard let uuid = UUID(uuidString: station.id) else { return nil }
            id = uuid.uuidString.lowercased()
            source = .internetRadio
            logo = station.favicon
            self.station = station
        }
        name = String(station.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxNameLength))
        if name.isEmpty { name = "Radio station" }
        added = now
    }

    /// A restored Internet Radio reference (backup): ID and name only.
    init(restoredID id: String, name: String, now: Date) {
        self.id = id
        self.name = name.isEmpty ? "Radio station" : name
        source = .internetRadio
        added = now
    }

    /// Logos are kept only when the address carries no query or credentials.
    static func safeLogo(_ url: URL?) -> URL? {
        guard let url, url.query == nil, url.user == nil, url.password == nil,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    var channelNumber: Int? { source == .iptv ? KyroRadioChannelNumber.parse(name) : nil }

    /// Internet Radio members that need their details from Radio Browser.
    var needsDetails: Bool { source == .internetRadio && (station?.playbackCandidates.isEmpty ?? true) }

    func matches(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        if let number = KyroRadioChannelNumber.searchedNumber(needle), channelNumber == number { return true }
        let fields = [name, category ?? "", providerName ?? "", musicCollection?.title ?? ""] + (station?.tags ?? [])
        return fields.contains { $0.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
}

struct KyroRadioStationCollection: Codable, Hashable, Identifiable, Sendable {
    enum Sort: String, Codable, CaseIterable, Identifiable, Sendable {
        case manual, name, channelNumber
        var id: String { rawValue }
        var title: String {
            switch self {
            case .manual: "Custom Order"
            case .name: "Name"
            case .channelNumber: "Channel Number"
            }
        }
    }

    let id: UUID
    var name: String
    var members: [KyroRadioCollectionMember]
    var sort: Sort
    var created: Date

    /// Two or more members carry a provider channel number, so numeric order means something.
    var hasChannelNumbers: Bool { members.lazy.filter { $0.channelNumber != nil }.prefix(2).count == 2 }

    /// Members in the collection's chosen order. Channel-number order puts
    /// numbered stations first, then the rest in custom order.
    var orderedMembers: [KyroRadioCollectionMember] {
        switch sort {
        case .manual: return members
        case .name:
            return members.enumerated().sorted { a, b in
                let order = a.element.name.localizedCaseInsensitiveCompare(b.element.name)
                return order == .orderedSame ? a.offset < b.offset : order == .orderedAscending
            }.map(\.element)
        case .channelNumber:
            guard hasChannelNumbers else { return members }
            return members.enumerated().sorted { a, b in
                switch (a.element.channelNumber, b.element.channelNumber) {
                case let (x?, y?): return x == y ? a.offset < b.offset : x < y
                case (.some, nil): return true
                case (nil, .some): return false
                case (nil, nil): return a.offset < b.offset
                }
            }.map(\.element)
        }
    }
}

/// Every collection, with the rules for changing them. Pure, so the rules are host-checked.
struct KyroRadioCollectionsState: Codable, Equatable, Sendable {
    static let maxCollections = 50
    static let maxMembers = 200
    /// Across all collections, so the saved list stays small.
    static let maxTotalMembers = 1_000
    static let maxNameLength = 40

    enum Failure: Error, Equatable {
        case emptyName, duplicateName, tooManyCollections, notFound, alreadyAdded, collectionFull, unsupportedStation
    }

    var collections: [KyroRadioStationCollection] = []

    var totalMembers: Int { collections.reduce(0) { $0 + $1.members.count } }

    func collection(_ id: UUID) -> KyroRadioStationCollection? { collections.first { $0.id == id } }

    /// A name a collection can have: single-spaced, no control characters or
    /// link-like text, at most 40 characters.
    static func cleanName(_ raw: String) -> String {
        var text = raw.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }.map(String.init).joined()
        text = text.replacingOccurrences(of: "://", with: " ")
        while text.contains("..") { text = text.replacingOccurrences(of: "..", with: ".") }
        text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while text.hasPrefix("/") { text.removeFirst() }
        return String(text.trimmingCharacters(in: .whitespaces).prefix(maxNameLength))
            .trimmingCharacters(in: .whitespaces)
    }

    private func nameTaken(_ name: String, except id: UUID? = nil) -> Bool {
        collections.contains { $0.id != id && $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    @discardableResult
    mutating func create(name raw: String, id: UUID = UUID(), now: Date = Date()) throws -> UUID {
        let name = Self.cleanName(raw)
        guard !name.isEmpty else { throw Failure.emptyName }
        guard !nameTaken(name) else { throw Failure.duplicateName }
        guard collections.count < Self.maxCollections else { throw Failure.tooManyCollections }
        collections.append(.init(id: id, name: name, members: [], sort: .manual, created: now))
        return id
    }

    mutating func rename(_ id: UUID, to raw: String) throws {
        let name = Self.cleanName(raw)
        guard !name.isEmpty else { throw Failure.emptyName }
        guard let index = collections.firstIndex(where: { $0.id == id }) else { throw Failure.notFound }
        guard !nameTaken(name, except: id) else { throw Failure.duplicateName }
        collections[index].name = name
    }

    /// Removes the collection only. Stations, favorites and history are untouched.
    mutating func delete(_ id: UUID) {
        collections.removeAll { $0.id == id }
    }

    mutating func add(_ station: KyroRadioStation, to id: UUID, now: Date = Date()) throws {
        guard let index = collections.firstIndex(where: { $0.id == id }) else { throw Failure.notFound }
        guard let member = KyroRadioCollectionMember(station: station, now: now) else { throw Failure.unsupportedStation }
        guard !collections[index].members.contains(where: { $0.id == member.id }) else { throw Failure.alreadyAdded }
        guard collections[index].members.count < Self.maxMembers, totalMembers < Self.maxTotalMembers else {
            throw Failure.collectionFull
        }
        collections[index].members.append(member)
    }

    func contains(_ stationID: String, in id: UUID) -> Bool {
        collection(id)?.members.contains { $0.id == Self.memberID(stationID) } ?? false
    }

    /// Collections holding the station.
    func collections(containing stationID: String) -> [KyroRadioStationCollection] {
        let key = Self.memberID(stationID)
        return collections.filter { $0.members.contains { $0.id == key } }
    }

    /// Radio Browser UUIDs are kept lowercased.
    static func memberID(_ stationID: String) -> String {
        UUID(uuidString: stationID).map { $0.uuidString.lowercased() } ?? stationID
    }

    mutating func remove(_ stationID: String, from id: UUID) {
        guard let index = collections.firstIndex(where: { $0.id == id }) else { return }
        let key = Self.memberID(stationID)
        collections[index].members.removeAll { $0.id == key }
    }

    /// Moves members in custom order (List's onMove offsets).
    mutating func moveMembers(in id: UUID, from source: IndexSet, to destination: Int) {
        guard let index = collections.firstIndex(where: { $0.id == id }) else { return }
        Self.move(&collections[index].members, from: source, to: destination)
        collections[index].sort = .manual
    }

    mutating func moveCollections(from source: IndexSet, to destination: Int) {
        Self.move(&collections, from: source, to: destination)
    }

    mutating func setSort(_ sort: KyroRadioStationCollection.Sort, for id: UUID) {
        guard let index = collections.firstIndex(where: { $0.id == id }) else { return }
        collections[index].sort = sort
    }

    /// The same as `MutableCollection.move(fromOffsets:toOffset:)`, without SwiftUI.
    static func move<T>(_ array: inout [T], from source: IndexSet, to destination: Int) {
        let valid = source.filter { array.indices.contains($0) }
        guard !valid.isEmpty else { return }
        let moving = valid.map { array[$0] }
        let target = destination - valid.filter { $0 < destination }.count
        for offset in valid.sorted(by: >) { array.remove(at: offset) }
        array.insert(contentsOf: moving, at: max(0, min(target, array.count)))
    }

    /// Internet Radio IDs without details (restored from a backup).
    var stationsNeedingDetails: [String] {
        var seen = Set<String>()
        return collections.flatMap(\.members).filter { $0.needsDetails && seen.insert($0.id).inserted }.map(\.id)
    }

    /// Fresh Radio Browser rows update saved details; order and names the listener sees stay put.
    @discardableResult
    mutating func refreshDetails(_ stations: [KyroRadioStation]) -> Bool {
        let fresh = Dictionary(stations.filter { $0.iptv == nil }.map { ($0.id.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        var changed = false
        for c in collections.indices {
            for m in collections[c].members.indices where collections[c].members[m].source == .internetRadio {
                guard let station = fresh[collections[c].members[m].id], collections[c].members[m].station != station else { continue }
                collections[c].members[m].station = station
                collections[c].members[m].name = String(station.name.prefix(KyroRadioCollectionMember.maxNameLength))
                collections[c].members[m].logo = station.favicon
                changed = true
            }
        }
        return changed
    }

    /// Limits and uniqueness for whatever was decoded from storage.
    var normalized: Self {
        var copy = Self()
        var names = Set<String>()
        var ids = Set<UUID>()
        var total = 0
        for var collection in collections {
            let name = Self.cleanName(collection.name)
            let folded = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            guard !name.isEmpty, ids.insert(collection.id).inserted, names.insert(folded).inserted,
                  copy.collections.count < Self.maxCollections else { continue }
            collection.name = name
            var seen = Set<String>()
            collection.members = collection.members.filter { member in
                let valid = member.source == .iptv ? member.station == nil && !member.id.isEmpty
                    : UUID(uuidString: member.id) != nil && member.station.map { $0.iptv == nil } ?? true
                return valid && seen.insert(member.id).inserted
            }
            let room = max(0, min(Self.maxMembers, Self.maxTotalMembers - total))
            collection.members = Array(collection.members.prefix(room))
            total += collection.members.count
            copy.collections.append(collection)
        }
        return copy
    }

    /// A collection read from a backup: Internet Radio references only.
    struct Restored: Equatable, Sendable {
        let name: String
        let sort: KyroRadioStationCollection.Sort
        let stations: [(id: String, name: String)]

        static func == (a: Self, b: Self) -> Bool {
            a.name == b.name && a.sort == b.sort && a.stations.map(\.id) == b.stations.map(\.id)
                && a.stations.map(\.name) == b.stations.map(\.name)
        }
    }

    /// Restores without overwriting anything else: a collection with the same
    /// name gains the backup's missing stations (its own stations, IPTV
    /// channels and order stay); other collections are created. Collections
    /// that aren't in the backup are kept.
    mutating func merge(_ restored: [Restored], now: Date = Date()) {
        for item in restored {
            let name = Self.cleanName(item.name)
            guard !name.isEmpty else { continue }
            let index: Int
            if let existing = collections.firstIndex(where: {
                $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            }) {
                index = existing
            } else {
                guard let id = try? create(name: name, now: now), let created = collections.firstIndex(where: { $0.id == id }) else { continue }
                index = created
            }
            if item.sort != .manual { collections[index].sort = item.sort }
            for station in item.stations {
                guard let uuid = UUID(uuidString: station.id) else { continue }
                let id = uuid.uuidString.lowercased()
                guard !collections[index].members.contains(where: { $0.id == id }),
                      collections[index].members.count < Self.maxMembers, totalMembers < Self.maxTotalMembers else { continue }
                collections[index].members.append(.init(restoredID: id, name: station.name, now: now))
            }
        }
    }
}

/// Settings Backup entry `radio.collections`: collection names, order and
/// Internet Radio stations by their public Radio Browser ID with a short
/// name. IPTV channels are provider-scoped and stay on the device.
enum KyroRadioCollectionsBackup {
    static let maxCollections = 20
    static let maxStations = 120
    static let maxStationName = 26

    static func encode(_ state: KyroRadioCollectionsState) -> BackupValue {
        var budget = maxStations
        let records: [BackupValue] = state.collections.prefix(maxCollections).map { collection in
            let rows: [BackupValue] = collection.members.filter { $0.source == .internetRadio }.prefix(max(0, budget)).map {
                .string("\($0.id)|\(shortName($0.name))")
            }
            budget -= rows.count
            let pages = stride(from: 0, to: rows.count, by: SettingsBackupSafety.maxArrayMembers).map {
                BackupValue.array(Array(rows[$0..<min($0 + SettingsBackupSafety.maxArrayMembers, rows.count)]))
            }
            return .record(["name": .string(collection.name), "sort": .string(collection.sort.rawValue), "stations": .array(pages)])
        }
        return .array(records)
    }

    static func decode(_ value: BackupValue) -> [KyroRadioCollectionsState.Restored]? {
        guard case .array(let records) = value, records.count <= maxCollections else { return nil }
        var result: [KyroRadioCollectionsState.Restored] = []
        var names = Set<String>()
        var total = 0
        for record in records {
            guard case .record(let fields) = record, Set(fields.keys) == ["name", "sort", "stations"],
                  case .string(let rawName)? = fields["name"], case .string(let rawSort)? = fields["sort"],
                  let sort = KyroRadioStationCollection.Sort(rawValue: rawSort),
                  case .array(let pages)? = fields["stations"], pages.count <= 2 else { return nil }
            let name = KyroRadioCollectionsState.cleanName(rawName)
            guard !name.isEmpty, name == rawName, names.insert(name.lowercased()).inserted else { return nil }
            var stations: [(id: String, name: String)] = []
            var seen = Set<String>()
            for page in pages {
                guard case .array(let rows) = page, rows.count <= SettingsBackupSafety.maxArrayMembers else { return nil }
                for row in rows {
                    guard case .string(let text) = row, text.count <= SettingsBackupSafety.maxStringValueLength else { return nil }
                    let parts = text.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
                    guard parts.count == 2, let uuid = UUID(uuidString: String(parts[0])),
                          parts[1].count <= maxStationName, seen.insert(uuid.uuidString.lowercased()).inserted else { return nil }
                    stations.append((uuid.uuidString.lowercased(), String(parts[1])))
                }
            }
            total += stations.count
            guard total <= maxStations else { return nil }
            result.append(.init(name: name, sort: sort, stations: stations))
        }
        return result
    }

    /// A short, link-free station name for the backup.
    static func shortName(_ name: String) -> String {
        var text = name.unicodeScalars.filter { $0.value >= 0x20 && $0 != "|" }.map(String.init).joined()
        text = text.replacingOccurrences(of: "://", with: " ")
        while text.contains("..") { text = text.replacingOccurrences(of: "..", with: ".") }
        while text.hasPrefix("/") { text.removeFirst() }
        if text.lowercased().contains("bearer ") { text = "" }
        return String(text.trimmingCharacters(in: .whitespaces).prefix(maxStationName)).trimmingCharacters(in: .whitespaces)
    }
}

/// Radio organization preferences (Build 156). Portable.
struct KyroRadioOrganizationPreferences: Codable, Equatable, Sendable {
    /// Show provider channel numbers on IPTV music stations.
    var showChannelNumbers = true

    static let key = "kyrox.radio.organization.v1"

    var backupValue: BackupValue { .record(["showChannelNumbers": .bool(showChannelNumbers)]) }

    init() {}

    init?(backup value: BackupValue) {
        guard case .record(let fields) = value, Set(fields.keys) == ["showChannelNumbers"],
              case .bool(let show)? = fields["showChannelNumbers"] else { return nil }
        showChannelNumbers = show
    }
}

@MainActor @Observable
final class KyroRadioCollectionsStore {
    static let shared = KyroRadioCollectionsStore()
    static let key = "kyrox.radio.collections.v1"

    private(set) var state = KyroRadioCollectionsState()
    private(set) var organization = KyroRadioOrganizationPreferences()
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = { Date() }) {
        self.defaults = defaults
        self.now = now
        reload()
    }

    var collections: [KyroRadioStationCollection] { state.collections }

    /// Re-reads everything (after a settings restore).
    func reload() {
        if let data = defaults.data(forKey: Self.key), data.count <= 2_000_000,
           let saved = try? JSONDecoder().decode(KyroRadioCollectionsState.self, from: data) {
            state = saved.normalized
        } else {
            state = KyroRadioCollectionsState()
        }
        organization = defaults.data(forKey: KyroRadioOrganizationPreferences.key)
            .flatMap { try? JSONDecoder().decode(KyroRadioOrganizationPreferences.self, from: $0) } ?? .init()
    }

    /// One write per change; nothing is written when nothing changed.
    @discardableResult
    func update(_ change: (inout KyroRadioCollectionsState) throws -> Void) rethrows -> Bool {
        var next = state
        try change(&next)
        guard next != state else { return false }
        state = next
        if let data = try? JSONEncoder().encode(next) { defaults.set(data, forKey: Self.key) }
        return true
    }

    @discardableResult
    func create(_ name: String) throws -> UUID {
        var id = UUID()
        let date = now()
        try update { id = try $0.create(name: name, now: date) }
        return id
    }

    func add(_ station: KyroRadioStation, to id: UUID) throws {
        let date = now()
        try update { try $0.add(station, to: id, now: date) }
    }

    func toggle(_ station: KyroRadioStation, in id: UUID) throws {
        if state.contains(station.id, in: id) {
            update { $0.remove(station.id, from: id) }
        } else {
            try add(station, to: id)
        }
    }

    func setOrganization(_ change: (inout KyroRadioOrganizationPreferences) -> Void) {
        var next = organization
        change(&next)
        guard next != organization else { return }
        organization = next
        if let data = try? JSONEncoder().encode(next) { defaults.set(data, forKey: KyroRadioOrganizationPreferences.key) }
    }
}
#endif
