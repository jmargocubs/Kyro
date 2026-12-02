import Foundation
import Observation

// Build 163: the universal sidebar's model. Platform-neutral and free of `Route` so host checks
// compile it with `KyroGlobalNavigation.swift` alone; the iPhone shell maps it onto its router in
// `KyroSidebarNavigator`.

/// Every fixed destination the sidebar can open. Library roots the More menu offers are listed
/// separately (`KyroSidebarItemID.extra`), because they depend on the server's libraries.
enum KyroSidebarDestination: String, Codable, CaseIterable, Identifiable, Sendable {
    case home
    case movies
    case series
    case liveTV
    case sports
    case radio
    case podcasts
    case forYou
    case favorites
    case search
    case downloads
    case calendar
    case requests
    /// Build 164: Watch Party, when the feature is on (it was only in the header's avatar menu).
    case watchParty
    case settings

    var id: String { rawValue }

    /// The tab this destination is when the user pinned it to the tab bar.
    var global: KyroGlobalDestination? {
        switch self {
        case .home: .home
        case .movies: .movies
        case .series: .series
        case .liveTV: .liveTV
        case .sports: .sports
        case .radio: .radio
        case .podcasts: .podcasts
        case .forYou: .forYou
        case .favorites: .favorites
        case .search, .downloads, .calendar, .requests, .watchParty, .settings: nil
        }
    }

    var title: String {
        switch self {
        case .sports: "Sports Hub"
        case .search: "Search"
        case .downloads: "Downloads"
        case .calendar: "Calendar"
        case .requests: "Requests"
        case .watchParty: "Watch Party"
        case .settings: "Settings"
        default: global?.presentation.title ?? rawValue
        }
    }

    var systemImage: String {
        switch self {
        case .search: "magnifyingglass"
        case .downloads: "arrow.down.circle"
        case .calendar: "calendar"
        case .requests: "sparkles.rectangle.stack"
        case .watchParty: "person.3"
        case .settings: "gearshape"
        default: global?.presentation.icon ?? "circle"
        }
    }

    /// Home and Settings cannot be hidden, so the sidebar always leads back to both.
    var isRequired: Bool { self == .home || self == .settings }

    /// Shown only while the server or device offers it.
    var isConditional: Bool { self == .downloads || self == .requests || self == .watchParty }
}

/// Identity of a sidebar row: a fixed destination or a server library root (opaque key).
enum KyroSidebarItemID: Hashable, Sendable {
    case destination(KyroSidebarDestination)
    case extra(String)
}

/// The user's sidebar order and hidden rows. Device-local, like the tab arrangement.
struct KyroSidebarPreferences: Equatable, Sendable {
    static let defaultOrder = KyroSidebarDestination.allCases
    static let standard = KyroSidebarPreferences()

    private(set) var order: [KyroSidebarDestination]
    private(set) var hidden: Set<KyroSidebarDestination>

    init(order: [KyroSidebarDestination] = Self.defaultOrder, hidden: Set<KyroSidebarDestination> = []) {
        self.order = order
        self.hidden = hidden
        normalize()
    }

    /// Rows in order, without hidden ones or ones this device or server does not offer now.
    func visible(available: (KyroSidebarDestination) -> Bool) -> [KyroSidebarDestination] {
        order.filter { !hidden.contains($0) && available($0) }
    }

    func isHidden(_ destination: KyroSidebarDestination) -> Bool { hidden.contains(destination) }

    mutating func setHidden(_ destination: KyroSidebarDestination, _ isHidden: Bool) {
        guard !destination.isRequired else { return }
        if isHidden { hidden.insert(destination) } else { hidden.remove(destination) }
    }

    /// `List.onMove` semantics over the full order.
    mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        guard !source.isEmpty, source.allSatisfy(order.indices.contains),
              (0...order.count).contains(destination) else { return }
        let moving = source.sorted().map { order[$0] }
        var remaining = order.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        let insertAt = destination - source.filter { $0 < destination }.count
        remaining.insert(contentsOf: moving, at: min(max(insertAt, 0), remaining.count))
        order = remaining
    }

    /// One step up or down, for the accessible move buttons.
    mutating func move(_ destination: KyroSidebarDestination, by step: Int) {
        guard let index = order.firstIndex(of: destination), step == -1 || step == 1,
              order.indices.contains(index + step) else { return }
        order.swapAt(index, index + step)
    }

    /// Drops duplicates, appends destinations added in later builds at their default place,
    /// and never hides a required row.
    private mutating func normalize() {
        var seen = Set<KyroSidebarDestination>()
        var result = order.filter { seen.insert($0).inserted }
        for (defaultIndex, destination) in Self.defaultOrder.enumerated() where !seen.contains(destination) {
            // After the last default predecessor already placed, else at the start.
            let predecessors = Self.defaultOrder.prefix(defaultIndex)
            let position = result.lastIndex(where: predecessors.contains).map { $0 + 1 } ?? 0
            result.insert(destination, at: position)
            seen.insert(destination)
        }
        order = result
        hidden = hidden.filter { !$0.isRequired }
    }
}

extension KyroSidebarPreferences: Codable {
    private enum CodingKeys: String, CodingKey { case order, hidden }

    /// Unknown raw values (a later build's rows, read by an earlier one) are skipped.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let order = (try? values.decodeIfPresent([String].self, forKey: .order)) ?? nil
        let hidden = (try? values.decodeIfPresent([String].self, forKey: .hidden)) ?? nil
        self.init(order: (order ?? []).compactMap(KyroSidebarDestination.init(rawValue:)),
                  hidden: Set((hidden ?? []).compactMap(KyroSidebarDestination.init(rawValue:))))
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(order.map(\.rawValue), forKey: .order)
        try values.encode(hidden.map(\.rawValue).sorted(), forKey: .hidden)
    }
}

/// How a destination opens: its tab when pinned to the tab bar, otherwise pushed on the app's one
/// stack over whichever tab is selected (the same rule as More and the widgets).
enum KyroSidebarTarget: Equatable, Sendable {
    case tab(KyroGlobalDestination)
    /// Build 164: a primary destination not pinned to the bar, shown in the selected tab's place
    /// with the tab bar still visible (`KyroGlobalNavigationStore.openDestination`).
    case slot(KyroGlobalDestination)
    /// Search, Downloads, Calendar, Requests, Watch Party, Settings and server library roots: the
    /// root of the app's stack, with the sidebar button in place of Back.
    case pushed(KyroSidebarItemID)

    static func resolve(_ item: KyroSidebarItemID, tabs: [KyroGlobalDestination]) -> KyroSidebarTarget {
        if case .destination(let destination) = item, let global = destination.global {
            return global == .home || tabs.contains(global) ? .tab(global) : .slot(global)
        }
        return .pushed(item)
    }
}

enum KyroSidebarHighlight {
    /// The row for the screen in view: the newest destination root on the stack, else the open
    /// destination, else the tab. `pushedRoots` holds each pushed route's sidebar identity, or nil
    /// for any other page.
    static func current(selectedTab: KyroGlobalDestination, openDestination: KyroGlobalDestination? = nil,
                        pushedRoots: [KyroSidebarItemID?]) -> KyroSidebarItemID {
        if let root = pushedRoots.last(where: { $0 != nil }) ?? nil { return root }
        let shown = openDestination ?? selectedTab
        let destination = KyroSidebarDestination.allCases.first { $0.global == shown } ?? .home
        return .destination(destination)
    }
}

/// What the shell does to switch destination.
struct KyroSidebarSwitch<Stack> {
    /// The tab to select after the stack changes; nil keeps the selected tab.
    var selectTab: KyroGlobalDestination?
    /// Build 164: the destination to show in the selected tab's place.
    var openSlot: KyroGlobalDestination? = nil
    /// The stack to install. Nil installs an empty stack.
    var stack: Stack?
    /// Push the target's root route after installing the (empty) stack.
    var pushesRoot: Bool
}

/// Each destination's stack while the user is elsewhere, so switching back returns to the page
/// they left. Kept in memory only and cleared when the signed-in profile changes.
struct KyroSidebarStacks<Stack> {
    private(set) var saved: [KyroSidebarItemID: Stack] = [:]
    private(set) var owner: String?

    /// `currentStack` is nil when the stack is empty. Returns nil when the target is already current.
    mutating func switchTo(_ target: KyroSidebarItemID, resolved: KyroSidebarTarget,
                           from current: KyroSidebarItemID, currentStack: Stack?,
                           owner: String) -> KyroSidebarSwitch<Stack>? {
        if self.owner != owner {
            saved.removeAll()
            self.owner = owner
        }
        guard target != current else { return nil }
        saved[current] = currentStack
        let restored = saved.removeValue(forKey: target)
        switch resolved {
        case .tab(let tab):
            return KyroSidebarSwitch(selectTab: tab, stack: restored, pushesRoot: false)
        case .slot(let destination):
            return KyroSidebarSwitch(selectTab: nil, openSlot: destination, stack: restored, pushesRoot: false)
        case .pushed:
            return KyroSidebarSwitch(selectTab: nil, stack: restored, pushesRoot: restored == nil)
        }
    }

    mutating func removeAll() { saved.removeAll() }
}

/// Build 164: which page is a destination root. A tab or an open destination is one at the shell's
/// root; a pushed destination the sidebar opened is one while it is alone on the stack. Every
/// other page is a deeper page, whose leading edge (and its swipe) belongs to Back.
enum KyroSidebarRootPolicy {
    /// - Parameters:
    ///   - stackRoutes: how many routes are on the app stack.
    ///   - bottomIsSidebarRoot: the route at the bottom of the stack is the one the sidebar opened.
    static func isAtDestinationRoot(stackRoutes: Int, bottomIsSidebarRoot: Bool) -> Bool {
        stackRoutes == 0 || (stackRoutes == 1 && bottomIsSidebarRoot)
    }

    /// A pushed page shows the sidebar button instead of Back only when it is that root.
    static func replacesBack(isSidebarRoot: Bool, positionInStack: Int?) -> Bool {
        isSidebarRoot && positionInStack == 0
    }
}

/// Where the left-edge swipe may open the sidebar. The system Back gesture owns the edge whenever
/// a page is pushed, and nothing opens over a presented screen or the full-screen player.
enum KyroSidebarEdgePolicy {
    static func allowsEdgeSwipe(stackIsEmpty: Bool, isPresenting: Bool, isSuppressed: Bool,
                                touchIsInControl: Bool) -> Bool {
        stackIsEmpty && !isPresenting && !isSuppressed && !touchIsInControl
    }

    /// Finish opening or closing an interactive drag: past halfway, or a quick flick.
    static func settlesOpen(progress: Double, velocity: Double, width: Double) -> Bool {
        guard width > 0 else { return false }
        let flick = 600.0
        if velocity > flick { return true }
        if velocity < -flick { return false }
        return progress >= 0.5
    }

    /// The drawer's width: most of a phone, capped so landscape keeps the page in view.
    static func width(container: Double) -> Double {
        min(max(container * 0.82, 260), 340)
    }
}

/// Build 164: timing for one opening of the sidebar, so a device journal can show where a slow
/// open went: building the menu, or the main thread missing frames while the sidebar follows the
/// finger. Frames come from a display link that ticks whether or not the finger moves, so a long
/// gap is the main thread being busy, not a finger held still. Times are seconds from one
/// monotonic clock (`CACurrentMediaTime`).
struct KyroSidebarGestureTrace: Equatable, Sendable {
    /// A gap between two frames longer than this means the main thread was busy.
    static let stallThreshold = 0.25

    struct Summary: Equatable, Sendable {
        let source: String
        let prepareMilliseconds: Int
        let durationMilliseconds: Int
        let maxGapMilliseconds: Int
        let updates: Int
        let stalls: Int
        let opened: Bool
        let isFirstOpen: Bool

        var journalState: String {
            "source=\(source) first=\(isFirstOpen) prepare_ms=\(prepareMilliseconds) duration_ms=\(durationMilliseconds) "
                + "max_gap_ms=\(maxGapMilliseconds) updates=\(updates) stalls=\(stalls) opened=\(opened)"
        }

        /// Worth a journal line: any stall, a slow menu build, or the first open after launch.
        var isNotable: Bool { stalls > 0 || prepareMilliseconds >= 50 || isFirstOpen }
    }

    private(set) var startedAt: Double?
    private(set) var lastEventAt: Double?
    private(set) var maxGap: Double = 0
    private(set) var updates = 0
    private(set) var stalls = 0
    private(set) var prepareDuration: Double = 0

    var isActive: Bool { startedAt != nil }

    mutating func began(at time: Double, prepareDuration: Double) {
        startedAt = time
        lastEventAt = time
        maxGap = 0
        updates = 0
        stalls = 0
        self.prepareDuration = max(0, prepareDuration)
    }

    /// Records a main-thread frame. Returns the gap when it was a stall.
    @discardableResult
    mutating func frame(at time: Double) -> Double? {
        guard let last = lastEventAt else { return nil }
        let gap = max(0, time - last)
        lastEventAt = time
        updates += 1
        maxGap = max(maxGap, gap)
        guard gap > Self.stallThreshold else { return nil }
        stalls += 1
        return gap
    }

    /// Ends the opening; nil when none was in progress.
    mutating func ended(at time: Double, opened: Bool, source: String, isFirstOpen: Bool) -> Summary? {
        guard let startedAt else { return nil }
        let summary = Summary(source: source,
                              prepareMilliseconds: Self.milliseconds(prepareDuration),
                              durationMilliseconds: Self.milliseconds(time - startedAt),
                              maxGapMilliseconds: Self.milliseconds(maxGap),
                              updates: updates, stalls: stalls, opened: opened, isFirstOpen: isFirstOpen)
        self = KyroSidebarGestureTrace()
        return summary
    }

    private static func milliseconds(_ seconds: Double) -> Int { Int((max(0, seconds) * 1000).rounded()) }
}

/// Sole owner of the sidebar's open state, interactive drag, and saved order.
@MainActor
@Observable
final class KyroSidebarStore {
    static let shared = KyroSidebarStore()
    static let defaultsKey = "kyro.navigation.sidebar.v1"

    /// Fully open (or settling open).
    var isOpen = false
    /// 0...1 while the edge swipe or a close drag is following the finger; nil otherwise.
    var dragProgress: Double?
    var isEditing = false

    var preferences: KyroSidebarPreferences {
        didSet {
            guard preferences != oldValue,
                  let data = try? JSONEncoder().encode(preferences) else { return }
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }

    /// Screens with their own horizontal gestures at the left edge (inline players) suppress the
    /// edge swipe while they are on screen; the menu button still opens the sidebar.
    private(set) var edgeSwipeSuppressors: Set<UUID> = []
    var isEdgeSwipeSuppressed: Bool { !edgeSwipeSuppressors.isEmpty }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let saved = try? JSONDecoder().decode(KyroSidebarPreferences.self, from: data) {
            preferences = saved
        } else {
            preferences = .standard
        }
    }

    /// How open the drawer is drawn, 0...1.
    var presentedProgress: Double { dragProgress ?? (isOpen ? 1 : 0) }
    var isVisible: Bool { presentedProgress > 0 }

    func open() { dragProgress = nil; isOpen = true }
    func close() { dragProgress = nil; isOpen = false }

    func suppressEdgeSwipe(_ token: UUID) { edgeSwipeSuppressors.insert(token) }
    func releaseEdgeSwipe(_ token: UUID) { edgeSwipeSuppressors.remove(token) }
}
