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

/// Applies sidebar selections to the app's one stack and the global tab selection (Build 163).
///
/// A destination pinned to the tab bar is selected as that tab; any other is pushed over the
/// selected tab, exactly as More and the widgets open it. The stack of the destination being left
/// is put away and the target's own saved stack comes back, so switching never piles destinations
/// on top of each other and returning lands on the page the user left. Tab roots keep their scroll
/// position because the tab view keeps them alive.
@MainActor
final class KyroSidebarNavigator {
    static let shared = KyroSidebarNavigator()

    private var stacks = KyroSidebarStacks<AppRouter.StackSnapshot>()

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

    /// Build 164: the route the sidebar pushed as a destination root (Search, Settings…), while
    /// it is the one at the bottom of the stack. Nil for tabs and open destinations.
    private(set) var rootRoute: Route?

    func current(router: AppRouter, navigation: KyroGlobalNavigationStore) -> KyroSidebarItemID {
        KyroSidebarHighlight.current(selectedTab: navigation.selectedDestination,
                                     openDestination: navigation.openDestination,
                                     pushedRoots: router.visiblePushedRoutes.map(Self.item(for:)))
    }

    /// Whether `route`, on screen now, is the destination root the sidebar pushed: it shows the
    /// sidebar button instead of Back, and Back's swipe cannot drop it to the tab underneath.
    func isDestinationRoot(_ route: Route, router: AppRouter) -> Bool {
        let routes = router.visiblePushedRoutes
        return KyroSidebarRootPolicy.replacesBack(isSidebarRoot: rootRoute == route,
                                                  positionInStack: routes.firstIndex(of: route))
    }

    /// Whether the page on screen is a destination root, where the edge swipe opens the sidebar.
    func isAtDestinationRoot(router: AppRouter) -> Bool {
        let routes = router.visiblePushedRoutes
        return KyroSidebarRootPolicy.isAtDestinationRoot(
            stackRoutes: router.path.count,
            bottomIsSidebarRoot: rootRoute != nil && routes.first == rootRoute)
    }

    /// Opens a primary destination from outside the sidebar (a deep link, a widget, a Home shelf)
    /// the same way the sidebar does, so its stack is kept and restored the same way.
    func open(_ destination: KyroGlobalDestination, router: AppRouter, navigation: KyroGlobalNavigationStore) {
        guard let row = KyroSidebarDestination.allCases.first(where: { $0.global == destination }) else { return }
        open(.destination(row), extraRoute: nil, router: router, navigation: navigation, owner: Self.currentOwner)
    }

    /// Saved stacks belong to this server and profile.
    static var currentOwner: String {
        "\(ServerRegistry.shared.activeServerId ?? "-")|\(ServerRegistry.shared.activeProfileId ?? "-")"
    }

    /// Opens a row. Re-selecting the destination in view leaves its page as it is.
    func open(_ item: KyroSidebarItemID, extraRoute: Route?, router: AppRouter,
              navigation: KyroGlobalNavigationStore, owner: String) {
        let resolved = KyroSidebarTarget.resolve(item, tabs: navigation.tabDestinations)
        let rootRoute: Route? = switch item {
        case .destination(let destination): Self.route(for: destination)
        case .extra: extraRoute
        }
        if case .pushed = resolved, rootRoute == nil { return }
        let from = current(router: router, navigation: navigation)
        guard let change = stacks.switchTo(item, resolved: resolved, from: from,
                                           currentStack: router.stackSnapshot(), owner: owner) else { return }
        // A switch, not a push: no slide-in under the closing sidebar.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        if case .pushed = resolved { self.rootRoute = rootRoute } else { self.rootRoute = nil }
        withTransaction(transaction) {
            router.restoreStack(change.stack)
            if let tab = change.selectTab { navigation.selectIfTab(tab) }
            if let slot = change.openSlot { navigation.open(slot) }
            if change.pushesRoot, let rootRoute { router.navigate(to: rootRoute) }
        }
    }

    /// The stack emptied (Home's tab tapped, a deep link, a profile change): no pushed root now.
    func stackDidEmpty() { rootRoute = nil }

    /// Saved stacks belong to one signed-in profile.
    func forgetSavedStacks() {
        stacks.removeAll()
        rootRoute = nil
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
    /// Build 164: the sidebar button in place of Back on the destination root the sidebar pushed.
    func kyroSidebarToolbarButton(isDestinationRoot: Bool) -> some View {
        modifier(KyroSidebarToolbarButton(isDestinationRoot: isDestinationRoot))
    }

    /// While this view is on screen the left-edge swipe does not open the sidebar.
    func kyroSidebarEdgeSwipeSuppressed(_ isSuppressed: Bool = true) -> some View {
        modifier(KyroSidebarEdgeSwipeSuppression(isSuppressed: isSuppressed))
    }
}

private struct KyroSidebarToolbarButton: ViewModifier {
    let isDestinationRoot: Bool
    @Environment(\.kyroSidebarOpen) private var openSidebar

    func body(content: Content) -> some View {
        if isDestinationRoot, openSidebar != nil {
            // Build 164: a destination root, not a page drilled into. No Back (hiding it also
            // stops Back's swipe from dropping the destination to the tab underneath); the
            // sidebar button leads, and the edge swipe opens the sidebar.
            content
                .navigationBarBackButtonHidden(true)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { KyroSidebarMenuButton() }
                }
        } else {
            content
        }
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
