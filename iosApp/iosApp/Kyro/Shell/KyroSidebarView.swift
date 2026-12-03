#if os(iOS)
import OSLog
import QuartzCore
import SwiftUI
import UIKit

// Build 163: Kyro's universal sidebar. It slides over the shell from the leading edge, above the
// tab bar and mini-player and below anything presented (the video players, sheets and the audio
// player), so it never competes with full-screen playback. Navigation itself goes through
// `KyroSidebarNavigator`; nothing here starts or stops media.
//
// Build 164: the menu is built once per opening (`KyroSidebarContentHost`), not on every frame of
// the swipe; the panel compares equal while it only moves, so SwiftUI skips it; and it stays
// mounted, hidden, after its first build (prepared while the app is idle after launch).

/// The profile block at the top of the sidebar.
struct KyroSidebarProfile: Equatable {
    var name: String
    var avatarEmoji: String?
    var avatarImageURL: String?
    var serverName: String?
    /// Switch Profile, Add Profile, or neither (a handed-off session).
    var row: ProfileMenuRow?
}

/// Everything the sidebar draws, as plain values. Equal snapshots draw the same panel.
struct KyroSidebarSnapshot: Equatable {
    var destinations: [KyroSidebarDestination]
    var extras: [KyroSidebarExtra]
    var current: KyroSidebarItemID
    var profile: KyroSidebarProfile
}

/// What the rows do. Rebuilt with each snapshot and never compared.
struct KyroSidebarActions {
    let select: (KyroSidebarItemID) -> Void
    let switchProfile: () -> Void
    let addProfile: () -> Void
    let changeAccount: () -> Void
}

/// What the shell hands the sidebar once per opening.
struct KyroSidebarContent {
    let snapshot: KyroSidebarSnapshot
    let actions: KyroSidebarActions
}

/// Builds the sidebar's content when an opening starts and keeps it until the next one, and
/// records how each opening went (`KyroSidebarGestureTrace`).
@MainActor
@Observable
final class KyroSidebarContentHost {
    static let shared = KyroSidebarContentHost()

    /// Nil until the first build; from then on the panel stays mounted.
    private(set) var content: KyroSidebarContent?

    /// Set by the shell on every pass, so a build always reads the shell's current state.
    @ObservationIgnored var provider: (() -> KyroSidebarContent)?
    @ObservationIgnored private var trace = KyroSidebarGestureTrace()
    @ObservationIgnored private var traceSource = ""
    @ObservationIgnored private var hasOpenedSinceLaunch = false
    @ObservationIgnored private var frameClock: KyroSidebarFrameClock?

    private static let logger = Logger(subsystem: "com.kyro.app", category: "Sidebar")
    private static let signposter = OSSignposter(subsystem: "com.kyro.app", category: "Sidebar")

    /// Builds the menu for this opening. Returns how long the build took, in seconds.
    @discardableResult
    func prepareForOpening() -> Double {
        guard let provider else { return 0 }
        let interval = Self.signposter.beginInterval("prepare")
        let start = CACurrentMediaTime()
        content = provider()
        let duration = CACurrentMediaTime() - start
        Self.signposter.endInterval("prepare", interval)
        return duration
    }

    /// While the app is idle after launch: build the panel once, off screen, and read the saved
    /// accounts (a keychain read) so neither happens under the first swipe.
    func prewarm() {
        _ = AccountDirectory.shared
        if content == nil { prepareForOpening() }
    }

    func beginTrace(source: String, prepareDuration: Double) {
        trace.began(at: CACurrentMediaTime(), prepareDuration: prepareDuration)
        traceSource = source
        frameClock?.finish()
        frameClock = KyroSidebarFrameClock { [weak self] time in
            guard let self, let gap = self.trace.frame(at: time) else { return }
            Self.logger.notice("sidebar stall gap_ms=\(Int(gap * 1000), privacy: .public)")
        }
    }

    func endTrace(opened: Bool) {
        frameClock?.finish()
        frameClock = nil
        let isFirst = !hasOpenedSinceLaunch && opened
        if opened { hasOpenedSinceLaunch = true }
        guard let summary = trace.ended(at: CACurrentMediaTime(), opened: opened, source: traceSource,
                                        isFirstOpen: isFirst) else { return }
        Self.logger.notice("sidebar open \(summary.journalState, privacy: .public)")
        if summary.isNotable { KyroLifecycleJournal.record("sidebar", "open", summary.journalState) }
    }
}

/// A display link for the length of one opening. It ticks every frame whether or not the finger
/// moves, so a long gap between ticks is the main thread being busy.
@MainActor
private final class KyroSidebarFrameClock: NSObject {
    private var link: CADisplayLink?
    private let onFrame: (Double) -> Void

    init(onFrame: @escaping (Double) -> Void) {
        self.onFrame = onFrame
        super.init()
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) { onFrame(CACurrentMediaTime()) }

    func finish() {
        link?.invalidate()
        link = nil
    }
}

/// The scrim, the panel, and the close drag. Once built, the panel stays mounted off screen.
struct KyroSidebarOverlay: View {
    @Bindable var store: KyroSidebarStore
    let host: KyroSidebarContentHost

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Width of the soft edge drawn beside the panel instead of a live shadow.
    private static let edgeShadowWidth: CGFloat = 22

    var body: some View {
        let progress = store.presentedProgress
        let isShown = progress > 0
        if host.content != nil || isShown {
            GeometryReader { proxy in
                let width = KyroSidebarEdgePolicy.width(container: proxy.size.width)
                let leadingInset = proxy.safeAreaInsets.leading
                let panelWidth = width + leadingInset
                ZStack(alignment: .leading) {
                    if isShown {
                        Color.black.opacity(0.55 * progress)
                            .ignoresSafeArea()
                            .contentShape(Rectangle())
                            .onTapGesture { settle(open: false) }
                            .accessibilityHidden(true)
                    }
                    if let content = host.content {
                        // Laid out inside the safe area; only its background reaches the edges.
                        KyroSidebarPanel(snapshot: content.snapshot, actions: content.actions, store: store,
                                         close: { settle(open: false) })
                            .equatable()
                            .frame(width: width)
                            .frame(maxHeight: .infinity)
                            .offset(x: offset(progress: progress, panelWidth: panelWidth))
                            .opacity(reduceMotion ? progress : (isShown ? 1 : 0))
                    }
                }
                .simultaneousGesture(closeDrag(width: panelWidth), including: isShown ? .all : .none)
            }
            .allowsHitTesting(isShown)
            .accessibilityHidden(!isShown)
            .accessibilityAddTraits(isShown ? .isModal : [])
            .accessibilityAction(.escape) { settle(open: false) }
            .transition(.identity)
        }
    }

    private func offset(progress: Double, panelWidth: CGFloat) -> CGFloat {
        if reduceMotion { return 0 }
        // Fully closed also hides the soft edge beside the panel.
        let hidden = progress > 0 ? 0 : Self.edgeShadowWidth
        return -panelWidth * (1 - progress) - hidden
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

/// Equal while only the drawer moves, so dragging never rebuilds the rows or the avatar.
private struct KyroSidebarPanel: View, Equatable {
    let snapshot: KyroSidebarSnapshot
    let actions: KyroSidebarActions
    let store: KyroSidebarStore
    let close: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.snapshot == rhs.snapshot && lhs.store === rhs.store
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    VStack(spacing: 4) {
                        ForEach(snapshot.destinations) { destination in
                            row(.destination(destination), title: destination.title, systemImage: destination.systemImage)
                        }
                    }
                    if !snapshot.extras.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Libraries")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(KyroModernStyle.secondary)
                                .textCase(.uppercase)
                                .padding(.horizontal, 14)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(snapshot.extras) { extra in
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

    /// Nearly opaque, so rows stay readable over any page. A drawn gradient stands in for a live
    /// shadow, which would be re-rendered off screen on every frame of the swipe.
    private var background: some View {
        ZStack {
            KyroSignature.night.opacity(0.97)
            LinearGradient(colors: [KyroSignature.crimsonDeep.opacity(0.55), KyroSignature.burgundy.opacity(0.35), .clear],
                           startPoint: .top, endPoint: .bottom)
        }
        .overlay(alignment: .trailing) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1)
        }
        .overlay(alignment: .trailing) {
            LinearGradient(colors: [.black.opacity(0.4), .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: 22)
                .offset(x: 22)
                .allowsHitTesting(false)
        }
        .ignoresSafeArea()
    }

    private var header: some View {
        let profile = snapshot.profile
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                ProfileAvatarView(avatar: profile.avatarEmoji, imageUrl: profile.avatarImageURL,
                                  name: profile.name, size: 52, backgroundColor: .siloSurfaceVariant)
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
                Text(profile.name.isEmpty ? "Profile" : profile.name)
                    .font(.title3.weight(.bold))
                    .lineLimit(1)
                if let server = profile.serverName {
                    Text(server)
                        .font(.footnote)
                        .foregroundStyle(KyroModernStyle.secondary)
                        .lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 8) {
                switch profile.row {
                case .switchProfile:
                    profileButton("Switch Profile", systemImage: "person.2", action: actions.switchProfile)
                case .addProfile:
                    profileButton("Add Profile", systemImage: "person.badge.plus", action: actions.addProfile)
                case nil:
                    EmptyView()
                }
                profileButton("Accounts", systemImage: "person.crop.circle.badge.checkmark", action: actions.changeAccount)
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
        let isCurrent = id == snapshot.current
        return Button { actions.select(id) } label: {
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
    private let host = KyroSidebarContentHost.shared

    func body(content view: Content) -> some View {
        if isActive {
            let _ = host.provider = content
            view
                .environment(\.kyroSidebarOpen, KyroSidebarOpenAction { [store, host, reduceMotion] in
                    let duration = host.prepareForOpening()
                    host.beginTrace(source: "button", prepareDuration: duration)
                    withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.28)) { store.open() }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { host.endTrace(opened: true) }
                })
                .overlay { KyroSidebarOverlay(store: store, host: host) }
                .background {
                    KyroSidebarEdgeSwipe(store: store, host: host, isAvailable: isAvailable)
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                }
                .sheet(isPresented: $store.isEditing) {
                    NavigationStack { KyroSidebarEditor(store: store, showsDone: true) }
                }
                .task {
                    // Once the first screen has settled, never under a swipe.
                    try? await Task.sleep(for: .seconds(1.5))
                    guard !Task.isCancelled else { return }
                    host.prewarm()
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
                    if destination == .social {
                        NavigationLink {
                            LetterboxdIntegrationSettings()
                        } label: {
                            Label("Social Placement", systemImage: destination.systemImage)
                        }
                        .moveDisabled(true)
                    } else {
                        row(destination)
                    }
                }
                .onMove { store.preferences.move(fromOffsets: $0, toOffset: $1) }
            } footer: {
                Text("Drag to reorder. Home and Settings always stay in the sidebar. Downloads and Requests appear when your server offers them, and Watch Party when it is turned on.")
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
/// and only while a destination root is in view with nothing presented. On a deeper page the edge
/// belongs to the system Back gesture.
struct KyroSidebarEdgeSwipe: UIViewRepresentable {
    let store: KyroSidebarStore
    let host: KyroSidebarContentHost
    /// A destination root is in view and nothing the shell owns is up.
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

    func makeCoordinator() -> Coordinator { Coordinator(store: store, host: host, isAvailable: isAvailable) }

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
        let host: KyroSidebarContentHost
        var isAvailable: () -> Bool
        private weak var window: UIWindow?
        private lazy var recognizer: UIScreenEdgePanGestureRecognizer = {
            let recognizer = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handle(_:)))
            recognizer.edges = .left
            recognizer.delegate = self
            recognizer.name = "kyroSidebarEdgePan"
            return recognizer
        }()

        /// How far from the screen's left edge a horizontal scroller may start and still have to
        /// wait for the edge pan.
        private static let edgeScrollerZone: CGFloat = 24

        init(store: KyroSidebarStore, host: KyroSidebarContentHost, isAvailable: @escaping () -> Bool) {
            self.store = store
            self.host = host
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

        /// Only a horizontal scroller that reaches the screen's left edge (a carousel) waits for the
        /// edge pan to fail, so a swipe from its first card opens the sidebar. Vertical feeds and
        /// scrollers away from the edge start at once.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard let scroll = other.view as? UIScrollView, other === scroll.panGestureRecognizer,
                  let window else { return false }
            let scrollsHorizontally = scroll.contentSize.width > scroll.bounds.width + 1
            guard scrollsHorizontally else { return false }
            let frame = scroll.convert(scroll.bounds, to: window)
            return frame.minX <= Self.edgeScrollerZone && isAllowedNow
        }

        @objc private func handle(_ recognizer: UIScreenEdgePanGestureRecognizer) {
            let translation = recognizer.translation(in: recognizer.view).x
            let progress = max(0, min(1, translation / width))
            switch recognizer.state {
            case .began:
                // The menu is built here, once, not on every update that follows.
                let duration = host.prepareForOpening()
                host.beginTrace(source: "edge", prepareDuration: duration)
                store.dragProgress = Double(progress)
            case .changed:
                store.dragProgress = Double(progress)
            case .ended:
                let velocity = recognizer.velocity(in: recognizer.view).x
                let open = KyroSidebarEdgePolicy.settlesOpen(progress: progress, velocity: velocity, width: width)
                withAnimation(.snappy(duration: 0.28)) { open ? store.open() : store.close() }
                host.endTrace(opened: open)
            case .cancelled, .failed:
                withAnimation(.snappy(duration: 0.2)) { store.close() }
                host.endTrace(opened: false)
            default:
                break
            }
        }
    }
}
#endif
