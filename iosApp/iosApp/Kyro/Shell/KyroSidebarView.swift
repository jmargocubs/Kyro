#if os(iOS)
import SwiftUI
import UIKit

// Build 163: Kyro's universal sidebar. It slides over the shell from the leading edge, above the
// tab bar and mini-player and below anything presented (the video players, sheets and the audio
// player), so it never competes with full-screen playback. Navigation itself goes through
// `KyroSidebarNavigator`; nothing here starts or stops media.

/// What the shell hands the sidebar each time it is drawn.
struct KyroSidebarContent {
    let destinations: [KyroSidebarDestination]
    let extras: [KyroSidebarExtra]
    let current: KyroSidebarItemID
    let select: (KyroSidebarItemID) -> Void
    let switchProfile: (() -> Void)?
    let addProfile: (() -> Void)?
    let changeAccount: () -> Void
}

/// The scrim, the panel, and the close drag. Draws nothing while closed.
struct KyroSidebarOverlay: View {
    @Bindable var store: KyroSidebarStore
    /// Built only while the sidebar shows, so a closed sidebar never reads the router.
    let content: () -> KyroSidebarContent

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if store.isVisible {
            GeometryReader { proxy in
                let width = KyroSidebarEdgePolicy.width(container: proxy.size.width)
                let leadingInset = proxy.safeAreaInsets.leading
                let panelWidth = width + leadingInset
                let progress = store.presentedProgress
                ZStack(alignment: .leading) {
                    Color.black.opacity(0.55 * progress)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { settle(open: false) }
                        .accessibilityHidden(true)
                    // Laid out inside the safe area; only its background reaches the screen edges.
                    KyroSidebarPanel(content: content(), store: store, close: { settle(open: false) })
                        .frame(width: width)
                        .frame(maxHeight: .infinity)
                        .offset(x: reduceMotion ? 0 : -panelWidth * (1 - progress))
                        .opacity(reduceMotion ? progress : 1)
                }
                .simultaneousGesture(closeDrag(width: panelWidth))
            }
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { settle(open: false) }
            .transition(.identity)
        }
    }

    private func settle(open: Bool) {
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.28)) {
            open ? store.open() : store.close()
        }
    }

    /// Swipe toward the leading edge to close; vertical drags stay with the list.
    private func closeDrag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 14)
            .onChanged { value in
                guard store.isOpen, value.translation.width < 0,
                      abs(value.translation.width) > abs(value.translation.height) else { return }
                store.dragProgress = Double(max(0, min(1, 1 + value.translation.width / width)))
            }
            .onEnded { value in
                guard let progress = store.dragProgress else { return }
                let velocity = (value.predictedEndTranslation.width - value.translation.width) * 4
                settle(open: KyroSidebarEdgePolicy.settlesOpen(progress: progress, velocity: velocity, width: width))
            }
    }
}

private struct KyroSidebarPanel: View {
    let content: KyroSidebarContent
    @Bindable var store: KyroSidebarStore
    let close: () -> Void

    private let profileStore = CurrentProfileStore.shared

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    VStack(spacing: 4) {
                        ForEach(content.destinations) { destination in
                            row(.destination(destination), title: destination.title, systemImage: destination.systemImage)
                        }
                    }
                    if !content.extras.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Libraries")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(KyroModernStyle.secondary)
                                .textCase(.uppercase)
                                .padding(.horizontal, 14)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(content.extras) { extra in
                                row(extra.id, title: extra.title, systemImage: extra.systemImage)
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 16)
            }
            .scrollIndicators(.hidden)
            footer
        }
        .foregroundStyle(.white)
        .background { background }
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Navigation")
        .accessibilityIdentifier("kyroSidebar")
    }

    /// Nearly opaque, so rows stay readable over any page.
    private var background: some View {
        ZStack {
            KyroSignature.night.opacity(0.97)
            LinearGradient(colors: [KyroSignature.crimsonDeep.opacity(0.55), KyroSignature.burgundy.opacity(0.35), .clear],
                           startPoint: .top, endPoint: .bottom)
        }
        .overlay(alignment: .trailing) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1)
        }
        .shadow(color: .black.opacity(0.45), radius: 18, x: 6)
        .ignoresSafeArea()
    }

    private var header: some View {
        let profile = profileStore.profile
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                ProfileAvatarView(avatar: profile?.avatarEmoji, imageUrl: profile?.avatarImageUrl,
                                  name: profile?.name ?? "", size: 52, backgroundColor: .siloSurfaceVariant)
                    .accessibilityHidden(true)
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .bold))
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Color.white.opacity(0.12)))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close navigation menu")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(profile?.name ?? "Profile")
                    .font(.title3.weight(.bold))
                    .lineLimit(1)
                if let server = ServerRegistry.shared.activeServer?.displayName {
                    Text(server)
                        .font(.footnote)
                        .foregroundStyle(KyroModernStyle.secondary)
                        .lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 8) {
                if let switchProfile = content.switchProfile {
                    profileButton("Switch Profile", systemImage: "person.2", action: switchProfile)
                } else if let addProfile = content.addProfile {
                    profileButton("Add Profile", systemImage: "person.badge.plus", action: addProfile)
                }
                profileButton("Accounts", systemImage: "person.crop.circle.badge.checkmark", action: content.changeAccount)
            }
        }
        .padding(.horizontal, 6)
    }

    private func profileButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(minHeight: 36)
                .background(Capsule().fill(Color.white.opacity(0.12)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func row(_ id: KyroSidebarItemID, title: String, systemImage: String) -> some View {
        let isCurrent = id == content.current
        return Button { content.select(id) } label: {
            HStack(spacing: 14) {
                Image(systemName: systemImage)
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 28)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.body.weight(isCurrent ? .bold : .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .foregroundStyle(isCurrent ? Color.white : Color.white.opacity(0.9))
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .background {
                if isCurrent {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(LinearGradient(colors: [KyroSignature.crimson, KyroSignature.crimsonDeep],
                                             startPoint: .leading, endPoint: .trailing))
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityIdentifier("kyroSidebar.\(title)")
    }

    private var footer: some View {
        HStack {
            Button {
                store.isEditing = true
            } label: {
                Label("Edit Sidebar", systemImage: "slider.horizontal.3")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(KyroTheme.accentInk)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("kyroSidebarEdit")
            Spacer()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
        .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1) }
    }
}

/// Mounts the sidebar on the iPhone shell. Without the unified shell it changes nothing.
struct KyroSidebarShellAttachment: ViewModifier {
    let isActive: Bool
    @Bindable var store: KyroSidebarStore
    let isAvailable: () -> Bool
    let content: () -> KyroSidebarContent

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content view: Content) -> some View {
        if isActive {
            view
                .environment(\.kyroSidebarOpen, KyroSidebarOpenAction { [store, reduceMotion] in
                    withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.28)) { store.open() }
                })
                .overlay { KyroSidebarOverlay(store: store, content: content) }
                .background {
                    KyroSidebarEdgeSwipe(store: store, isAvailable: isAvailable)
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                }
                .sheet(isPresented: $store.isEditing) {
                    NavigationStack { KyroSidebarEditor(store: store, showsDone: true) }
                }
        } else {
            view
        }
    }
}

// MARK: - Editing

/// Reorder and hide sidebar rows. Shared by the sidebar's Edit and Settings → Navigation.
struct KyroSidebarEditor: View {
    @Bindable var store: KyroSidebarStore
    var showsDone = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                ForEach(store.preferences.order) { destination in
                    row(destination)
                }
                .onMove { store.preferences.move(fromOffsets: $0, toOffset: $1) }
            } footer: {
                Text("Drag to reorder. Home and Settings always stay in the sidebar. Downloads and Requests appear when your server offers them.")
            }
            Section {
                Button("Reset to Default") { store.preferences = .standard }
                    .disabled(store.preferences == .standard)
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Sidebar")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsDone {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func row(_ destination: KyroSidebarDestination) -> some View {
        let isShown = Binding(
            get: { !store.preferences.isHidden(destination) },
            set: { store.preferences.setHidden(destination, !$0) }
        )
        return Toggle(isOn: isShown) {
            Label(destination.title, systemImage: destination.systemImage)
        }
        .disabled(destination.isRequired)
        .accessibilityActions {
            Button("Move up") { store.preferences.move(destination, by: -1) }
            Button("Move down") { store.preferences.move(destination, by: 1) }
        }
    }
}

// MARK: - Edge swipe

/// Installs a left-screen-edge pan on the window that drags the sidebar open. UIKit owns the
/// recognizer so taps and scrolls near the edge keep working: it only begins on a real edge pan,
/// and only while the shell's root is in view with nothing presented. On a pushed page the edge
/// belongs to the system Back gesture.
struct KyroSidebarEdgeSwipe: UIViewRepresentable {
    let store: KyroSidebarStore
    /// The app stack is empty and nothing the shell owns is up.
    let isAvailable: () -> Bool

    func makeUIView(context: Context) -> HostView {
        let view = HostView()
        view.coordinator = context.coordinator
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: HostView, context: Context) {
        context.coordinator.isAvailable = isAvailable
    }

    func makeCoordinator() -> Coordinator { Coordinator(store: store, isAvailable: isAvailable) }

    final class HostView: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            coordinator?.attach(to: window)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let store: KyroSidebarStore
        var isAvailable: () -> Bool
        private weak var window: UIWindow?
        private lazy var recognizer: UIScreenEdgePanGestureRecognizer = {
            let recognizer = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handle(_:)))
            recognizer.edges = .left
            recognizer.delegate = self
            recognizer.name = "kyroSidebarEdgePan"
            return recognizer
        }()

        init(store: KyroSidebarStore, isAvailable: @escaping () -> Bool) {
            self.store = store
            self.isAvailable = isAvailable
        }

        func attach(to newWindow: UIWindow?) {
            guard newWindow !== window else { return }
            window?.removeGestureRecognizer(recognizer)
            window = newWindow
            newWindow?.addGestureRecognizer(recognizer)
        }

        private var width: CGFloat {
            KyroSidebarEdgePolicy.width(container: Double(window?.bounds.width ?? 390))
        }

        private var isAllowedNow: Bool {
            guard let window, !store.isOpen else { return false }
            // Any sheet or cover (player, audio player, detail card, Settings sheets) is in front.
            let isPresenting = window.rootViewController?.presentedViewController != nil
            return KyroSidebarEdgePolicy.allowsEdgeSwipe(stackIsEmpty: isAvailable(), isPresenting: isPresenting,
                                                         isSuppressed: store.isEdgeSwipeSuppressed,
                                                         touchIsInControl: false)
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            isAllowedNow
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            // A slider's thumb at the edge keeps its own drag.
            var view = touch.view
            while let current = view {
                if current is UISlider { return false }
                view = current.superview
            }
            return true
        }

        /// Scroll views at the edge wait briefly for the edge pan to fail, so a carousel scrolled
        /// from the very edge does not steal the swipe. Only while the swipe can open the sidebar.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other.view is UIScrollView && isAllowedNow
        }

        @objc private func handle(_ recognizer: UIScreenEdgePanGestureRecognizer) {
            let translation = recognizer.translation(in: recognizer.view).x
            let progress = max(0, min(1, translation / width))
            switch recognizer.state {
            case .began:
                store.dragProgress = Double(progress)
            case .changed:
                store.dragProgress = Double(progress)
            case .ended:
                let velocity = recognizer.velocity(in: recognizer.view).x
                let open = KyroSidebarEdgePolicy.settlesOpen(progress: progress, velocity: velocity, width: width)
                withAnimation(.snappy(duration: 0.28)) { open ? store.open() : store.close() }
            case .cancelled, .failed:
                withAnimation(.snappy(duration: 0.2)) { store.close() }
            default:
                break
            }
        }
    }
}
#endif
