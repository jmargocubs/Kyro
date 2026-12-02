#if os(iOS)
import SwiftUI

/// A server library root the More menu offers (a second movie library, Audiobooks), listed under
/// the sidebar's fixed destinations.
struct KyroSidebarExtra: Identifiable, Equatable {
    let id: KyroSidebarItemID
    let title: String
    let systemImage: String
    let route: Route
}

/// Switches the shell root and saves the outgoing destination's deeper pages.
@MainActor
@Observable
final class KyroSidebarNavigator {
    static let shared = KyroSidebarNavigator()

    @ObservationIgnored private var stacks = KyroSidebarStacks<AppRouter.StackSnapshot>()
    @ObservationIgnored fileprivate var rootScrollOffsets: [KyroSidebarItemID: CGFloat] = [:]

    struct UtilityRoot {
        let item: KyroSidebarItemID
        let route: Route
        let title: String
        let icon: String
    }

    private(set) var utilityRoot: UtilityRoot?

    /// The root route of a destination when it is not a tab. Nil for Home, which is always a tab.
    static func route(for destination: KyroSidebarDestination) -> Route? {
        if let global = destination.global { return kyroUnpinnedRoute(for: global) }
        switch destination {
        case .search: return .search
        case .downloads: return .secondaryDestination(.app(.downloads))
        case .calendar: return .secondaryDestination(.app(.calendar))
        case .requests: return .requestsHub
        case .watchParty: return .watchParty
        case .settings: return .settings
        default: return nil
        }
    }

    /// The sidebar row a pushed route stands for, or nil for any page that is not a destination root.
    static func item(for route: Route) -> KyroSidebarItemID? {
        switch route {
        case .search, .secondaryDestination(.app(.search)): return .destination(.search)
        case .settings, .secondaryDestination(.app(.settings)): return .destination(.settings)
        case .requestsHub, .secondaryDestination(.app(.requests)): return .destination(.requests)
        case .liveTV: return .destination(.liveTV)
        case .favorites: return .destination(.favorites)
        case .watchParty: return .destination(.watchParty)
        case .letterboxdSocial: return .extra("letterboxdSocial")
        case .secondaryDestination(let id):
            switch id {
            case .app(.home): return .destination(.home)
            case .app(.downloads): return .destination(.downloads)
            case .app(.calendar): return .destination(.calendar)
            case .app(.recommendations): return .destination(.forYou)
            case .libraryCategory(.movies): return .destination(.movies)
            case .libraryCategory(.series): return .destination(.series)
            case .sports: return .destination(.sports)
            case .radio: return .destination(.radio)
            case .podcasts: return .destination(.podcasts)
            default: return .extra(extraKey(id))
            }
        default:
            return nil
        }
    }

    static func extraKey(_ id: SecondaryDestinationID) -> String { String(describing: id) }

    func current(router: AppRouter, navigation: KyroGlobalNavigationStore) -> KyroSidebarItemID {
        utilityRoot?.item ?? KyroSidebarHighlight.current(selectedTab: navigation.selectedDestination,
                                     openDestination: navigation.openDestination, pushedRoots: [])
    }

    /// Whether the page on screen is a destination root, where the edge swipe opens the sidebar.
    func isAtDestinationRoot(router: AppRouter) -> Bool {
        router.path.isEmpty
    }

    /// Opens a primary destination from outside the sidebar (a deep link, a widget, a Home shelf)
    /// the same way the sidebar does, so its stack is kept and restored the same way.
    func open(_ destination: KyroGlobalDestination, router: AppRouter, navigation: KyroGlobalNavigationStore) {
        guard let row = KyroSidebarDestination.allCases.first(where: { $0.global == destination }) else { return }
        open(row, router: router, navigation: navigation)
    }

    func open(_ destination: KyroSidebarDestination, router: AppRouter, navigation: KyroGlobalNavigationStore) {
        open(.destination(destination), extra: nil, router: router, navigation: navigation, owner: Self.currentOwner)
    }

    /// Saved stacks belong to this server and profile.
    static var currentOwner: String {
        "\(ServerRegistry.shared.activeServerId ?? "-")|\(ServerRegistry.shared.activeProfileId ?? "-")"
    }

    /// Opens a row. Re-selecting the destination in view leaves its page as it is.
    func open(_ item: KyroSidebarItemID, extra: KyroSidebarExtra?, router: AppRouter,
              navigation: KyroGlobalNavigationStore, owner: String) {
        let resolved = KyroSidebarTarget.resolve(item, tabs: navigation.tabDestinations)
        let utility: UtilityRoot?
        switch item {
        case .destination(let destination):
            utility = Self.route(for: destination).map {
                UtilityRoot(item: item, route: $0, title: destination.title, icon: destination.systemImage)
            }
        case .extra:
            utility = extra.map { UtilityRoot(item: item, route: $0.route, title: $0.title, icon: $0.systemImage) }
        }
        if case .utility = resolved, utility == nil { return }
        let from = current(router: router, navigation: navigation)
        guard let change = stacks.switchTo(item, resolved: resolved, from: from,
                                           currentStack: router.stackSnapshot(), owner: owner) else { return }
        // A switch, not a push: no slide-in under the closing sidebar.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            router.restoreStack(change.stack)
            utilityRoot = change.utility == nil ? nil : utility
            if let tab = change.selectTab { navigation.selectIfTab(tab) }
            if let slot = change.openSlot { navigation.open(slot) }
            if change.utility != nil { navigation.closeOpenDestination() }
        }
    }

    /// Saved stacks belong to one signed-in profile.
    func forgetSavedStacks() {
        stacks.removeAll()
        rootScrollOffsets.removeAll()
        utilityRoot = nil
    }
}

// MARK: - Menu button

/// Opens the sidebar. Every closure is the same action, so instances compare equal and a new
/// closure on each shell pass never redraws the pages that read it.
struct KyroSidebarOpenAction: Equatable {
    let perform: () -> Void
    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

extension EnvironmentValues {
    /// Present only under the iPhone unified shell, where the sidebar exists.
    @Entry var kyroSidebarOpen: KyroSidebarOpenAction? = nil
    @Entry var kyroRootScrollKey: KyroSidebarItemID? = nil
}

struct KyroSidebarMenuButton: View {
    @Environment(\.kyroSidebarOpen) private var openSidebar

    var body: some View {
        if let openSidebar {
            Button(action: openSidebar.perform) {
                // Build 164: one glyph size across the header (Search, remote, page menu).
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.siloOnSurface)
                    .frame(width: SiloTheme.topBarIconHitSize, height: SiloTheme.topBarIconHitSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open navigation menu")
            .accessibilityHint("Shows every Kyro destination")
            .accessibilityIdentifier("kyroSidebarButton")
        }
    }
}

extension View {
    /// Applied directly to a destination's main vertical scroll view.
    func kyroRememberRootScroll() -> some View {
        modifier(KyroRootScrollRestoration())
    }

    /// While this view is on screen the left-edge swipe does not open the sidebar.
    func kyroSidebarEdgeSwipeSuppressed(_ isSuppressed: Bool = true) -> some View {
        modifier(KyroSidebarEdgeSwipeSuppression(isSuppressed: isSuppressed))
    }
}

private struct KyroRootScrollRestoration: ViewModifier {
    @Environment(\.kyroRootScrollKey) private var key
    @State private var position = ScrollPosition()
    @State private var pendingOffset: CGFloat?
    @State private var availableHeight: CGFloat = 0

    func body(content: Content) -> some View {
        if let key {
            content
                .scrollPosition($position)
                .onAppear {
                    pendingOffset = KyroSidebarNavigator.shared.rootScrollOffsets[key]
                    restoreIfReady()
                }
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    max(0, geometry.contentSize.height + geometry.contentInsets.top
                        + geometry.contentInsets.bottom - geometry.containerSize.height)
                } action: { _, maxOffset in
                    availableHeight = maxOffset
                    restoreIfReady()
                }
                .onScrollPhaseChange { _, phase, context in
                    if phase == .interacting { pendingOffset = nil }
                    if phase == .idle, pendingOffset == nil {
                        let geometry = context.geometry
                        let offset = max(0, geometry.contentOffset.y + geometry.contentInsets.top)
                        KyroSidebarNavigator.shared.rootScrollOffsets[key] = offset
                    }
                }
        } else {
            content
        }
    }

    private func restoreIfReady() {
        guard let offset = pendingOffset, offset <= availableHeight + 1 else { return }
        pendingOffset = nil
        position.scrollTo(y: offset)
    }
}

private struct KyroSidebarEdgeSwipeSuppression: ViewModifier {
    let isSuppressed: Bool
    @State private var token = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { update(isSuppressed) }
            .onChange(of: isSuppressed) { _, value in update(value) }
            .onDisappear { KyroSidebarStore.shared.releaseEdgeSwipe(token) }
    }

    private func update(_ suppressed: Bool) {
        if suppressed { KyroSidebarStore.shared.suppressEdgeSwipe(token) }
        else { KyroSidebarStore.shared.releaseEdgeSwipe(token) }
    }
}
#endif
