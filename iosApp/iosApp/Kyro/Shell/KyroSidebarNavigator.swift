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
        KyroSidebarHighlight.current(selectedTab: navigation.selectedDestination,
                                     pushedRoots: router.visiblePushedRoutes.map(Self.item(for:)))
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
        withTransaction(transaction) {
            router.restoreStack(change.stack)
            if let tab = change.selectTab { navigation.selectIfTab(tab) }
            if change.pushesRoot, let rootRoute { router.navigate(to: rootRoute) }
        }
    }

    /// Saved stacks belong to one signed-in profile.
    func forgetSavedStacks() { stacks.removeAll() }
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
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 19, weight: .semibold))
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
    /// The menu button in a pushed destination root's navigation bar, after Back.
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
            content.toolbar {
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
