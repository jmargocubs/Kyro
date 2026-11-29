#if os(iOS) || KYRO_STANDALONE_TESTS
import Foundation
import Observation

// Build 155: the personalized Radio Library, modeled on the Podcast
// Library (Build 153). Pure layout and ranking, so the rules are host-checked.

enum KyroRadioLibrarySection: String, CaseIterable, Codable, Identifiable, Sendable {
    case recentStations, favoriteStations, mostListened, favoriteGenres, collections, recentSongs, sources, statistics
    var id: String { rawValue }

    var title: String {
        switch self {
        case .recentStations: "Recently Played Stations"
        case .favoriteStations: "Favorite Stations"
        case .mostListened: "Most Listened Stations"
        case .favoriteGenres: "Favorite Genres"
        case .collections: "My Collections"
        case .recentSongs: "Recently Played Songs"
        case .sources: "Music Sources"
        case .statistics: "Listening Statistics"
        }
    }

    /// Build 156: sections added after Build 155. A Build 155 layout or
    /// backup has no field for them, so they appear at their default place.
    static let addedInBuild156: Set<Self> = [.collections]
    static let addedInBuild157: Set<Self> = [.mostListened, .favoriteGenres, .statistics]

    /// Backup field for "hidden".
    var hideKey: String { "hide" + rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

/// Which Library sections show, and in what order. Portable.
struct KyroRadioLibraryLayout: Codable, Equatable, Sendable {
    static let key = "kyrox.radio.libraryLayout.v1"
    var order: [KyroRadioLibrarySection] = KyroRadioLibrarySection.allCases
    var hidden: Set<KyroRadioLibrarySection> = []

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = (try? c.decode([String].self, forKey: .order)) ?? []
        order = Self.normalized(raw.compactMap(KyroRadioLibrarySection.init(rawValue:)))
        hidden = Set(((try? c.decode([String].self, forKey: .hidden)) ?? []).compactMap(KyroRadioLibrarySection.init(rawValue:)))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(order.map(\.rawValue), forKey: .order)
        try c.encode(hidden.map(\.rawValue).sorted(), forKey: .hidden)
    }

    private enum CodingKeys: String, CodingKey { case order, hidden }

    /// Each section once. A missing section goes back after the section it
    /// follows by default (so My Collections lands after Favorite Stations in
    /// a Build 155 layout), or first when that one is missing too.
    static func normalized(_ order: [KyroRadioLibrarySection]) -> [KyroRadioLibrarySection] {
        var seen = Set<KyroRadioLibrarySection>()
        var result = order.filter { seen.insert($0).inserted }
        let defaults = KyroRadioLibrarySection.allCases
        for (index, section) in defaults.enumerated() where !seen.contains(section) {
            if index > 0, let anchor = result.firstIndex(of: defaults[index - 1]) {
                result.insert(section, at: anchor + 1)
            } else {
                result.insert(section, at: 0)
            }
            seen.insert(section)
        }
        return result
    }

    var visible: [KyroRadioLibrarySection] { order.filter { !hidden.contains($0) } }

    mutating func move(_ section: KyroRadioLibrarySection, by offset: Int) {
        guard let index = order.firstIndex(of: section) else { return }
        let target = min(max(0, index + offset), order.count - 1)
        guard target != index else { return }
        order.remove(at: index)
        order.insert(section, at: target)
    }

    static func load(from defaults: UserDefaults) -> Self {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self()
    }

    func save(to defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }

    /// Settings Backup entry `radio.libraryLayout`: order and visibility only.
    var backupValue: BackupValue {
        var fields: [String: BackupValue] = ["order": .string(order.map(\.rawValue).joined(separator: ","))]
        for section in KyroRadioLibrarySection.allCases { fields[section.hideKey] = .bool(hidden.contains(section)) }
        return .record(fields)
    }

    init?(backup value: BackupValue) {
        // Build 155 backups have no field for sections added later.
        let added = KyroRadioLibrarySection.addedInBuild156.union(KyroRadioLibrarySection.addedInBuild157)
        let required = Set(["order"] + KyroRadioLibrarySection.allCases.filter { !added.contains($0) }.map(\.hideKey))
        let allowed = Set(["order"] + KyroRadioLibrarySection.allCases.map(\.hideKey))
        guard case .record(let fields) = value, case .string(let text)? = fields["order"],
              required.isSubset(of: fields.keys), Set(fields.keys).isSubset(of: allowed) else { return nil }
        let sections = text.split(separator: ",").map(String.init)
        guard sections.allSatisfy({ KyroRadioLibrarySection(rawValue: $0) != nil }) else { return nil }
        self.init()
        order = Self.normalized(sections.compactMap(KyroRadioLibrarySection.init(rawValue:)))
        for section in KyroRadioLibrarySection.allCases {
            guard let field = fields[section.hideKey] else { continue }
            guard case .bool(let hide) = field else { return nil }
            if hide { hidden.insert(section) }
        }
    }
}

enum KyroRadioDiscoverSection: String, Codable, CaseIterable, Identifiable, Sendable {
    case recommended, because, favoriteGenres, newStations
    var id: Self { self }
    var title: String {
        switch self {
        case .recommended: "Recommended for You"
        case .because: "Because You Listen To"
        case .favoriteGenres: "Favorite Genres"
        case .newStations: "Discover New Stations"
        }
    }
}

struct KyroRadioDiscoverLayout: Equatable, Sendable {
    static let key = "kyrox.radio.discoverLayout.v1"
    var order = KyroRadioDiscoverSection.allCases
    var hidden: Set<KyroRadioDiscoverSection> = []
    var personalized = true
    var visible: [KyroRadioDiscoverSection] { order.filter { !hidden.contains($0) } }

    init() {}

    mutating func move(_ section: KyroRadioDiscoverSection, by offset: Int) {
        guard let index = order.firstIndex(of: section) else { return }
        order.remove(at: index)
        order.insert(section, at: max(0, min(order.count, index + offset)))
    }

    var backupValue: BackupValue {
        .record(["order": .string(order.map(\.rawValue).joined(separator: ",")),
                 "hidden": .string(KyroRadioDiscoverSection.allCases.filter { hidden.contains($0) }.map(\.rawValue).joined(separator: ",")),
                 "personalized": .bool(personalized)])
    }

    init?(backup: BackupValue) {
        guard case .record(let fields) = backup, Set(fields.keys) == ["order", "hidden", "personalized"],
              case .string(let order)? = fields["order"], case .string(let hidden)? = fields["hidden"],
              case .bool(let personalized)? = fields["personalized"] else { return nil }
        let ordered = order.split(separator: ",").compactMap { KyroRadioDiscoverSection(rawValue: String($0)) }
        let hiddenNames = hidden.split(separator: ",")
        let hiddenSections = hiddenNames.compactMap { KyroRadioDiscoverSection(rawValue: String($0)) }
        guard ordered.count == KyroRadioDiscoverSection.allCases.count, Set(ordered).count == ordered.count,
              order.split(separator: ",").count == ordered.count, hiddenNames.count == hiddenSections.count else { return nil }
        self.order = ordered
        self.hidden = Set(hiddenSections)
        self.personalized = personalized
    }
}

@MainActor @Observable
final class KyroRadioDiscoverPreferences {
    static let shared = KyroRadioDiscoverPreferences()
    private(set) var layout: KyroRadioDiscoverLayout
    private(set) var dismissed: [String]
    private(set) var dismissalResetRevision = 0
    @ObservationIgnored private let defaults: UserDefaults
    private static let dismissalKey = "kyrox.radio.dismissedRecommendations.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        layout = defaults.data(forKey: KyroRadioDiscoverLayout.key)
            .flatMap { try? JSONDecoder().decode(BackupValue.self, from: $0) }
            .flatMap(KyroRadioDiscoverLayout.init(backup:)) ?? .init()
        dismissed = Array((defaults.stringArray(forKey: Self.dismissalKey) ?? []).prefix(200))
    }

    func update(_ change: (inout KyroRadioDiscoverLayout) -> Void) {
        var next = layout
        change(&next)
        guard next != layout else { return }
        layout = next
        defaults.set(try? JSONEncoder().encode(next.backupValue), forKey: KyroRadioDiscoverLayout.key)
    }

    func dismiss(_ id: String) {
        dismissed = [id] + dismissed.filter { $0 != id }.prefix(199)
        defaults.set(dismissed, forKey: Self.dismissalKey)
    }

    func clearDismissals() {
        dismissed = []
        dismissalResetRevision &+= 1
        defaults.removeObject(forKey: Self.dismissalKey)
    }
}

@MainActor @Observable
final class KyroRadioLibraryLayoutStore {
    static let shared = KyroRadioLibraryLayoutStore()
    private(set) var layout: KyroRadioLibraryLayout
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        layout = KyroRadioLibraryLayout.load(from: defaults)
    }

    func update(_ change: (inout KyroRadioLibraryLayout) -> Void) {
        var next = layout
        change(&next)
        next.order = KyroRadioLibraryLayout.normalized(next.order)
        guard next != layout else { return }
        layout = next
        next.save(to: defaults)
    }

    func reset() { update { $0 = KyroRadioLibraryLayout() } }
    func reload() { layout = KyroRadioLibraryLayout.load(from: defaults) }
}

enum KyroRadioLibraryShelves {
    static let recentLimit = 8

    /// One played station: a Radio Browser station or an IPTV channel.
    struct Played: Equatable, Sendable {
        let id: String
        let date: Date
    }

    /// Up to eight distinct stations, most recent first, from both histories.
    /// Only what was actually played; nothing is suggested.
    static func recent(_ radio: [Played], _ iptv: [Played], limit: Int = recentLimit) -> [String] {
        var seen = Set<String>()
        return (radio + iptv).sorted { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
            .map(\.id).filter { seen.insert($0).inserted }.prefix(limit).map { $0 }
    }
}
#endif
