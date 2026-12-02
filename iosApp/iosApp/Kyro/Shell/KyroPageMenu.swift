#if os(iOS)
import Observation
import SwiftUI

// Build 164: one contextual overflow menu per destination root, always in the same place (the
// shell header's trailing edge). A root page lists its own section actions here (Customize Home,
// Radio Settings, Podcast Settings…) instead of drawing its own gear or pill; the page still owns
// what each action opens.

/// One action in a destination's page menu.
struct KyroPageMenuItem: Identifiable {
    let id: String
    let title: String
    let systemImage: String
    let perform: () -> Void
}

/// Each destination root's page-menu actions, read by the shell header for the page on screen.
@MainActor
@Observable
final class KyroPageMenuRegistry {
    static let shared = KyroPageMenuRegistry()

    private struct Entry: Equatable {
        let id: String
        let title: String
        let systemImage: String
    }

    /// What the header draws; observed, so it redraws only when the menu really changes.
    private var entries: [KyroGlobalDestination: [Entry]] = [:]
    /// The newest closures; never observed.
    @ObservationIgnored private var actions: [KyroGlobalDestination: [String: () -> Void]] = [:]

    func items(for destination: KyroGlobalDestination) -> [KyroPageMenuItem] {
        (entries[destination] ?? []).map { entry in
            KyroPageMenuItem(id: entry.id, title: entry.title, systemImage: entry.systemImage) { [weak self] in
                self?.actions[destination]?[entry.id]?()
            }
        }
    }

    func register(_ newItems: [KyroPageMenuItem], for destination: KyroGlobalDestination) {
        actions[destination] = Dictionary(newItems.map { ($0.id, $0.perform) }, uniquingKeysWith: { first, _ in first })
        let newEntries = newItems.map { Entry(id: $0.id, title: $0.title, systemImage: $0.systemImage) }
        if entries[destination] != newEntries { entries[destination] = newEntries }
    }
}

extension View {
    /// Lists this destination root's section actions in the header's page menu. Only while the
    /// page is a root under the shell header; pushed copies keep their own buttons.
    func kyroPageMenu(_ destination: KyroGlobalDestination, isActive: Bool = true,
                      _ items: @escaping () -> [KyroPageMenuItem]) -> some View {
        modifier(KyroPageMenuRegistration(destination: destination, isActive: isActive, items: items))
    }
}

private struct KyroPageMenuRegistration: ViewModifier {
    let destination: KyroGlobalDestination
    let isActive: Bool
    let items: () -> [KyroPageMenuItem]

    func body(content: Content) -> some View {
        content
            .onAppear { if isActive { KyroPageMenuRegistry.shared.register(items(), for: destination) } }
            .onChange(of: isActive) { _, active in
                KyroPageMenuRegistry.shared.register(active ? items() : [], for: destination)
            }
    }
}

/// The header's page menu for the destination on screen. Nothing when that page lists no actions.
struct KyroPageMenuButton: View {
    let destination: KyroGlobalDestination
    private let registry = KyroPageMenuRegistry.shared

    var body: some View {
        let items = registry.items(for: destination)
        if !items.isEmpty {
            Menu {
                ForEach(items) { item in
                    Button(item.title, systemImage: item.systemImage, action: item.perform)
                }
            } label: {
                // Build 164: the same 18 pt glyph as Search and the remote beside it.
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.siloOnSurface)
                    .frame(width: SiloTheme.topBarIconHitSize, height: SiloTheme.topBarIconHitSize)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .accessibilityLabel("\(destination.presentation.title) options")
            .accessibilityIdentifier("kyroPageMenu")
        }
    }
}

/// "Open Sidebar", for the overflow menus of deeper pages, where the leading edge and its swipe
/// belong to Back. Opening the sidebar leaves the page and its stack as they are.
struct KyroOpenSidebarMenuItem: View {
    @Environment(\.kyroSidebarOpen) private var openSidebar

    var body: some View {
        if let openSidebar {
            Button("Open Sidebar", systemImage: "sidebar.left", action: openSidebar.perform)
                .accessibilityIdentifier("kyroOpenSidebar")
        }
    }
}
#endif
