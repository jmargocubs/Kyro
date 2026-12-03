import Foundation
import Observation

/// Every root Kyro's global navigation can show. The tab bar always shows five:
/// Home, Movies, Series, the user's chosen fourth tab, and Live TV. Live TV's
/// Guide, Search, Favorites, and Channels remain contextual screens, not
/// global destinations.
enum KyroGlobalDestination: String, Codable, CaseIterable, Identifiable, Sendable {
    case home
    case movies
    case series
    case sports
    case forYou
    case favorites
    case radio
    case podcasts
    case social
    case liveTV

    var id: String { rawValue }

    static var primaryChoices: [Self] { [.movies, .series, .liveTV, .sports, .radio, .podcasts, .forYou, .favorites] }

    static func moreDestinations(primary: [Self]) -> [Self] {
        primaryChoices.filter { !primary.contains($0) }
    }

    var presentation: (title: String, icon: String) {
        switch self {
        case .home: ("Home", "house")
        case .movies: ("Movies", "film")
        case .series: ("Series", "tv")
        case .liveTV: ("Live TV", "dot.radiowaves.left.and.right")
        case .sports: (KyroFourthTab.sports.title, KyroFourthTab.sports.systemImage)
        case .radio: (KyroFourthTab.radio.title, KyroFourthTab.radio.systemImage)
        case .podcasts: (KyroFourthTab.podcasts.title, KyroFourthTab.podcasts.systemImage)
        case .social: ("Social", "person.2")
        case .forYou: (KyroFourthTab.forYou.title, KyroFourthTab.forYou.systemImage)
        case .favorites: (KyroFourthTab.favorites.title, KyroFourthTab.favorites.systemImage)
        }
    }

    /// The five tabs, in order, for a fourth-tab choice.
    static func tabDestinations(fourthTab: KyroFourthTab) -> [Self] {
        [.home, .movies, .series, fourthTab.destination, .liveTV]
    }
}

/// Home is implicit; up to four other destinations can be stored, in order.
struct KyroPrimaryTabs: Equatable, Sendable {
    static let limit = 4
    static let standard = Self(legacy: .sports)
    private(set) var destinations: [KyroGlobalDestination]

    init(legacy: KyroFourthTab) {
        destinations = Array(KyroGlobalDestination.tabDestinations(fourthTab: legacy).dropFirst())
    }

    init?(_ destinations: [KyroGlobalDestination]) {
        guard destinations.count <= Self.limit, Set(destinations).count == destinations.count,
              destinations.allSatisfy(KyroGlobalDestination.primaryChoices.contains) else { return nil }
        self.destinations = destinations
    }

    var all: [KyroGlobalDestination] { [.home] + destinations }

    mutating func add(_ destination: KyroGlobalDestination) {
        guard let result = Self(destinations + [destination]) else { return }
        self = result
    }

    mutating func remove(_ destination: KyroGlobalDestination) {
        destinations.removeAll { $0 == destination }
    }

    mutating func move(_ destination: KyroGlobalDestination, by step: Int) {
        guard let position = destinations.firstIndex(of: destination),
              step == -1 || step == 1, destinations.indices.contains(position + step) else { return }
        destinations.swapAt(position, position + step)
    }
}

/// The user's choice for the tab between Series and Live TV. Sports by
/// default; whichever is not chosen stays reachable elsewhere (For You from
/// the profile menu and Favorites from its usual screens).
enum KyroFourthTab: String, Codable, CaseIterable, Identifiable, Sendable {
    case sports
    case forYou
    case favorites
    case radio
    case podcasts

    static let `default`: Self = .sports

    var id: String { rawValue }

    var destination: KyroGlobalDestination {
        switch self {
        case .sports: .sports
        case .forYou: .forYou
        case .favorites: .favorites
        case .radio: .radio
        case .podcasts: .podcasts
        }
    }

    var title: String {
        switch self {
        // Build 164: one name everywhere (tab bar, sidebar, page heading).
        case .sports: "Sports Hub"
        case .forYou: "For You"
        case .favorites: "Favorites"
        case .radio: "Radio"
        case .podcasts: "Podcasts"
        }
    }

    var systemImage: String {
        switch self {
        case .sports: "trophy"
        case .forYou: "sparkles"
        case .favorites: "heart"
        case .radio: "radio"
        case .podcasts: "headphones"
        }
    }

    var selectedSystemImage: String {
        switch self {
        case .sports: "trophy.fill"
        case .forYou: "sparkles"
        case .favorites: "heart.fill"
        case .radio: "radio.fill"
        case .podcasts: "headphones"
        }
    }
}

/// Global navigation presentation. This choice applies to the whole app.
enum KyroNavigationPresentationStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case classic
    case glassDock
    case thumbFan

    var id: String { rawValue }

    var isFloating: Bool { self != .classic }
}

/// Device-local global navigation preferences. Version 1 has no per-destination
/// visibility or ordering; only the fourth tab is chosen. A missing
/// `fourthTab` (saved before it existed) or an unsupported retired value reads
/// as the default, so no schema bump is needed. The schema version is also
/// stored in the preference key.
struct KyroGlobalNavigationPreferences: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    private(set) var schemaVersion = currentSchemaVersion
    var style: KyroNavigationPresentationStyle = .classic
    var autoCollapse = true
    var idleBehavior: KyroLiveTVNavigationIdleBehavior = .collapse
    var hapticsEnabled = true
    var thumbScrubbing = true
    var allowsDragging = true
    var startingEdge: KyroNavigationEdge = .right
    var primaryTabs: KyroPrimaryTabs = .standard
    /// Compatibility with existing debug fixtures and downgrades.
    var fourthTab: KyroFourthTab {
        get {
            if primaryTabs.destinations.indices.contains(2),
               let value = KyroFourthTab(rawValue: primaryTabs.destinations[2].rawValue) { return value }
            return .default
        }
        set { primaryTabs = .init(legacy: newValue) }
    }
    private var dockAnchor: KyroNavigationAnchor?
    private var fanAnchor: KyroNavigationAnchor?

    init() {}

    /// The existing gesture presentation consumes an anchor for either
    /// floating style; Classic has no saved position.
    func anchor(for style: KyroNavigationPresentationStyle) -> KyroNavigationAnchor {
        let saved: KyroNavigationAnchor? = switch style {
        case .glassDock: dockAnchor
        case .thumbFan: fanAnchor
        case .classic: nil
        }
        return saved ?? .default(for: startingEdge)
    }

    mutating func setAnchor(_ anchor: KyroNavigationAnchor, for style: KyroNavigationPresentationStyle) {
        switch style {
        case .glassDock: dockAnchor = anchor
        case .thumbFan: fanAnchor = anchor
        case .classic: break
        }
    }

    mutating func resetPositions() {
        dockAnchor = nil
        fanAnchor = nil
    }

    /// Copies only preferences compatible with global navigation. The old
    /// Live TV destination order and hidden set are intentionally ignored.
    init(migrating legacy: KyroLiveTVNavigationPreferences) {
        self.init()
        style = KyroNavigationPresentationStyle(rawValue: legacy.style.rawValue) ?? .classic
        autoCollapse = legacy.autoCollapse
        idleBehavior = legacy.idleBehavior
        hapticsEnabled = legacy.hapticsEnabled
        thumbScrubbing = legacy.thumbScrubbing
        allowsDragging = legacy.allowsDragging
        startingEdge = legacy.startingEdge

        // Keep both positions even when Classic is currently selected: a
        // user may switch back to either floating presentation later.
        setAnchor(legacy.anchor(for: .glassDock), for: .glassDock)
        setAnchor(legacy.anchor(for: .thumbFan), for: .thumbFan)
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, style, autoCollapse, idleBehavior, hapticsEnabled,
             thumbScrubbing, allowsDragging, startingEdge, fourthTab, primaryTabs, dockAnchor, fanAnchor
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys) -> T? {
            try? values.decodeIfPresent(T.self, forKey: key)
        }
        let defaults = Self()
        let decodedVersion: Int = value(.schemaVersion) ?? Self.currentSchemaVersion
        schemaVersion = decodedVersion == Self.currentSchemaVersion
            ? decodedVersion
            : Self.currentSchemaVersion
        style = value(.style) ?? defaults.style
        autoCollapse = value(.autoCollapse) ?? defaults.autoCollapse
        idleBehavior = value(.idleBehavior) ?? defaults.idleBehavior
        hapticsEnabled = value(.hapticsEnabled) ?? defaults.hapticsEnabled
        thumbScrubbing = value(.thumbScrubbing) ?? defaults.thumbScrubbing
        allowsDragging = value(.allowsDragging) ?? defaults.allowsDragging
        startingEdge = value(.startingEdge) ?? defaults.startingEdge
        fourthTab = value(.fourthTab) ?? defaults.fourthTab
        if let destinations: [KyroGlobalDestination] = value(.primaryTabs),
           let arrangement = KyroPrimaryTabs(destinations) {
            primaryTabs = arrangement
        }
        dockAnchor = value(.dockAnchor)
        fanAnchor = value(.fanAnchor)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(Self.currentSchemaVersion, forKey: .schemaVersion)
        try values.encode(style, forKey: .style)
        try values.encode(autoCollapse, forKey: .autoCollapse)
        try values.encode(idleBehavior, forKey: .idleBehavior)
        try values.encode(hapticsEnabled, forKey: .hapticsEnabled)
        try values.encode(thumbScrubbing, forKey: .thumbScrubbing)
        try values.encode(allowsDragging, forKey: .allowsDragging)
        try values.encode(startingEdge, forKey: .startingEdge)
        try values.encode(fourthTab, forKey: .fourthTab)
        try values.encode(primaryTabs.destinations, forKey: .primaryTabs)
        try values.encodeIfPresent(dockAnchor, forKey: .dockAnchor)
        try values.encodeIfPresent(fanAnchor, forKey: .fanAnchor)
    }
}

/// Sole owner of the selected global destination and global preferences.
/// Selection is session state; preferences persist locally between launches.
@MainActor
@Observable
final class KyroGlobalNavigationStore {
    static let shared = KyroGlobalNavigationStore()
    static let defaultsKey = "kyro.navigation.global.v1"
    static let legacyLiveTVDefaultsKey = KyroLiveTVNavigationStore.defaultsKey

    /// The selected tab. Any selection, even of the tab already selected, closes an open
    /// destination, so tapping a tab always shows that tab.
    var selectedDestination: KyroGlobalDestination = .home {
        didSet { if openDestination != nil { openDestination = nil } }
    }

    /// Build 164: a destination that is not pinned to the tab bar, shown as a primary page in the
    /// selected tab's place with the tab bar still visible (Radio, Live TV, Sports Hub and the
    /// rest when they are not tabs). Nil shows the selected tab itself.
    private(set) var openDestination: KyroGlobalDestination?

    func closeOpenDestination() { openDestination = nil }

    /// The destination on screen at the shell's root: the open one, else the selected tab.
    var visibleDestination: KyroGlobalDestination { openDestination ?? selectedDestination }

    /// Shows a destination as a primary page: its tab when pinned, otherwise in the selected
    /// tab's place. Home is always a tab.
    func open(_ destination: KyroGlobalDestination) {
        if tabDestinations.contains(destination) {
            selectedDestination = destination
        } else if openDestination != destination {
            openDestination = destination
        }
    }

    var preferences: KyroGlobalNavigationPreferences {
        didSet {
            guard preferences != oldValue else { return }
            savePreferences()
            // An open destination just pinned to the bar becomes its tab.
            if let open = openDestination, tabDestinations.contains(open) {
                selectedDestination = open
            }
            // Keep the current destination if reordered; otherwise use the
            // nearest remaining slot (or Home when it is the only tab).
            if !tabDestinations.contains(selectedDestination) {
                let index = oldValue.primaryTabs.all.firstIndex(of: selectedDestination) ?? 0
                selectedDestination = tabDestinations[min(index, tabDestinations.count - 1)]
            }
        }
    }

    /// The five tabs the bar shows now.
    var tabDestinations: [KyroGlobalDestination] {
        Self.placingSocial(at: socialTabSlot, in: preferences.primaryTabs.all)
    }

    // Social is projected from the current profile, not persisted in the shared tab layout.
    private(set) var socialTabSlot: Int?

    static func placingSocial(at slot: Int?, in tabs: [KyroGlobalDestination]) -> [KyroGlobalDestination] {
        guard let slot, (1...KyroPrimaryTabs.limit).contains(slot) else { return tabs }
        var result = tabs
        if result.count <= KyroPrimaryTabs.limit {
            result.insert(.social, at: min(slot, result.count))
        } else {
            result[slot] = .social
        }
        return result
    }

    func updateSocialTab(slot: Int?, enabled: Bool) {
        socialTabSlot = enabled ? slot : nil
        if !enabled, openDestination == .social { closeOpenDestination() }
        if !tabDestinations.contains(selectedDestination) { selectedDestination = .home }
        if openDestination == .social, tabDestinations.contains(.social) { selectedDestination = .social }
    }

    /// Selects a destination only if it is one of the visible tabs.
    @discardableResult
    func selectIfTab(_ destination: KyroGlobalDestination) -> Bool {
        guard tabDestinations.contains(destination) else { return false }
        selectedDestination = destination
        return true
    }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        if let data = defaults.data(forKey: Self.defaultsKey),
           let saved = try? JSONDecoder().decode(KyroGlobalNavigationPreferences.self, from: data) {
            preferences = saved
        } else if let data = defaults.data(forKey: Self.legacyLiveTVDefaultsKey),
                  let legacy = try? JSONDecoder().decode(KyroLiveTVNavigationPreferences.self, from: data) {
            preferences = KyroGlobalNavigationPreferences(migrating: legacy)
            savePreferences()
        } else {
            preferences = KyroGlobalNavigationPreferences()
        }
    }

    private func savePreferences() {
        guard let data = try? JSONEncoder().encode(preferences) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}

/// The stored Build 128–137 fourth-tab value `radio` still opens Radio.
/// Podcasts has a new identity without changing the five-slot layout.
enum KyroAudioDestination: String, CaseIterable, Identifiable {
    case radio, podcasts
    var id: String { rawValue }
    var choice: KyroFourthTab { self == .radio ? .radio : .podcasts }
    var title: String { choice.title }

    static func moreEntries(unifiedShell: Bool, tabDestinations: [KyroGlobalDestination]) -> [Self] {
        guard unifiedShell else { return [] }
        return allCases.filter { !tabDestinations.contains($0.choice.destination) }
    }

    static func legacyProfileEntries(unifiedShell: Bool) -> [Self] { unifiedShell ? [] : allCases }

    enum Target: Equatable, Sendable {
        case tab
        case secondaryRoute
    }

    func openTarget(unifiedShell: Bool, tabDestinations: [KyroGlobalDestination]) -> Target {
        unifiedShell && tabDestinations.contains(choice.destination) ? .tab : .secondaryRoute
    }

    /// Whether this audio page shows its own shared Now Playing bar. As a
    /// tab, the tab bar's accessory shows it. Pushed (More, Home shelf
    /// headers, the profile menu, the sidebar), the page covers the tab bar
    /// and its accessory, so the page shows the bar itself, unless the layout
    /// already pins one under every pushed page (the iPad sidebar layout).
    static func pageHostsNowPlayingBar(isSecondaryDestination: Bool, shelfCoversPushedPages: Bool) -> Bool {
        isSecondaryDestination && !shelfCoversPushedPages
    }
}
