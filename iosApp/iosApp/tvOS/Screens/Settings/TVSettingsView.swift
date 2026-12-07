#if os(tvOS)
import SwiftUI

/// Skyline-styled tvOS settings: a two-pane layout instead of a stock
/// full-width `Form`. The left rail holds the profile card, the category
/// list, and Sign Out; the right pane renders the focused category's
/// controls inline. The pane follows rail focus live (like the system
/// Settings app's split screens), so there is no drill-in navigation.
/// Option pickers mount as root overlays so their focus graph is fully
/// isolated.
///
/// Focus model: one native graph with one preferred owner. Each pane is a
/// `.focusSection()`; vertical movement stays in-pane and Left/Right bridges
/// panes natively. Both panes give their entry target user-initiated default
/// priority: Right enters the top detail row and Left returns to the selected
/// category, regardless of the detail row's vertical position. The outer scope
/// chooses the active pane for entry and modal restoration (see docs/tvos-focus.md).
struct TVSettingsView: View {
    @State private var viewModel = SettingsViewModel()
    @State private var diagnosticsModel = DiagnosticsViewModel()
    @State private var experimental = ExperimentalFeatures.shared
    @State private var showSignOutConfirm = false
    @State private var showPrivacyPolicy = false
    @State private var showOpenSourceAcknowledgements = false
    @State private var showLiveTVProviders = false
    @State private var selectedCategory: TVSettingsCategory = .general
    @State private var activePicker: TVSettingsPickerRequest?
    @State private var pendingPickerFocus: TVSettingsDetailFocus?
    @State private var isRestoringDetailFocus = false
    @State private var isRestoringRailFocus = false
    /// Settings enters through General once per visit. Returning from a page
    /// pushed from Settings (inspector, Manage Servers) keeps the user's place.
    @State private var hasEnteredSettings = false
    /// Bumped whenever focus ownership moves to the rail (Back, sign-out
    /// restore). A detail restore that was scheduled earlier checks it after
    /// each suspension point and gives up, so it can never pull focus back
    /// into the pane after the user left it.
    @State private var detailRestoreGeneration = 0
    @State private var preferredFocusOwner: FocusOwner = .rail
    @State private var preferredRailFocus: RailItem = .category(.general)
    @State private var preferredDetailFocus: TVSettingsDetailFocus = .top
    @FocusState private var railFocus: RailItem?
    @FocusState private var detailFocus: TVSettingsDetailFocus?
    @Environment(\.resetFocus) private var resetFocus
    @Namespace private var settingsFocusScope
    @Namespace private var railFocusScope
    @Namespace private var detailFocusScope
    @Environment(AppRouter.self) private var router

    var body: some View {
        ZStack {
            SettingsBackdrop()

            settingsContent

            if showSignOutConfirm {
                TVSettingsConfirmationOverlay(
                    title: "Sign Out",
                    message: "Choose whether to keep or remove this server from this Apple TV.",
                    confirmTitle: "Sign Out",
                    additionalDestructiveTitle: "Sign Out & Remove Server",
                    cancel: dismissSignOutConfirmation,
                    confirm: router.signOutAndReset,
                    additionalDestructiveAction: router.signOutRemoveServerAndReset
                )
                .onDisappear(perform: restoreSignOutFocus)
                .transition(.opacity)
                .zIndex(1)
            }

            if let activePicker {
                TVSettingsPickerSheet(
                    title: activePicker.title,
                    options: activePicker.options,
                    selection: activePicker.selection,
                    subtitlePreviewAppearance: activePicker.subtitlePreviewAppearance,
                    onDismiss: dismissPicker
                )
                .onDisappear(perform: restorePickerFocus)
                .zIndex(2)
            }

            if showPrivacyPolicy {
                TVPrivacyPolicyOverlay(dismiss: dismissPrivacyPolicy)
                    .transition(.opacity)
                    .zIndex(3)
            }

            if showOpenSourceAcknowledgements {
                TVOpenSourceAcknowledgementsOverlay(
                    dismiss: dismissOpenSourceAcknowledgements
                )
                .transition(.opacity)
                .zIndex(4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .fullScreenCover(isPresented: $showLiveTVProviders, onDismiss: {
            preferredFocusOwner = .detail
            preferredDetailFocus = .playbackLiveTVProviders
            detailFocus = .playbackLiveTVProviders
        }) {
            TVLiveTVProviderManagementView(service: .shared,
                                           profileID: viewModel.activeProfile?.id ?? AuthService.shared.profileId)
        }
        .animation(.easeOut(duration: SiloTheme.fastDuration), value: showSignOutConfirm)
        .onAppear {
            guard tvSettingsShouldResetFocusOnAppear(hasEnteredBefore: hasEnteredSettings) else { return }
            hasEnteredSettings = true
            focusGeneralOnEntry()
        }
        .task {
            await viewModel.loadSettings()
            await diagnosticsModel.load(profile: viewModel.activeProfile)
        }
        .tvObserveFocus("SettingsRail", value: railFocus)
        .tvObserveFocus("SettingsDetail", value: detailFocus)
        .onChange(of: railFocus) { _, focus in
            TVFocusDiagnostics.value("state", "Settings", "railFocusWhileOwner", preferredFocusOwner == .rail)
            if let focus,
               !isModalPresented,
               !isRestoringDetailFocus,
               !isRestoringRailFocus {
                preferredFocusOwner = .rail
                preferredRailFocus = focus
            }

            // The pane previews whatever category the rail focus rests on.
            // Profile / Sign Out keep the last category visible.
            if case .category(let category) = focus {
                preferredDetailFocus = initialDetailFocus(for: category)
                if category != selectedCategory {
                    withAnimation(.easeOut(duration: SiloTheme.normalDuration)) {
                        selectedCategory = category
                    }
                }
            }
        }
        .onChange(of: detailFocus) { _, focus in
            if let focus,
               !isModalPresented,
               !isRestoringDetailFocus,
               !isRestoringRailFocus {
                preferredDetailFocus = focus
                preferredFocusOwner = .detail
            }
        }
        .onChange(of: diagnosticsModel.shouldShowSettings) { _, isVisible in
            if !isVisible, selectedCategory == .diagnostics {
                selectedCategory = .general
            }
        }
    }

    /// A picker, confirmation, or full-screen overlay owns focus.
    private var isModalPresented: Bool {
        activePicker != nil || showSignOutConfirm || showPrivacyPolicy || showOpenSourceAcknowledgements
    }

    /// Settings always enters through General. Assign the concrete rail focus
    /// before tvOS performs its first geometric resolution, then re-assert it
    /// once the two focus scopes have mounted so the profile card cannot paint
    /// a simultaneous entry highlight.
    private func focusGeneralOnEntry() {
        selectedCategory = .general
        preferredFocusOwner = .rail
        preferredRailFocus = .category(.general)
        preferredDetailFocus = .generalAppleTVUser
        detailFocus = nil
        railFocus = .category(.general)

        Task { @MainActor in
            await Task.yield()
            guard !isModalPresented else { return }
            resetFocus(in: settingsFocusScope)
            resetFocus(in: railFocusScope)
            railFocus = .category(.general)
        }
    }

    private var settingsContent: some View {
        HStack(alignment: .top, spacing: 52) {
            rail
                .padding(.vertical, 24)
                .frame(width: 490)
                // Disabled only while a modal owns focus, or until a closing
                // picker's row is restored. Never during ordinary entry: the
                // focused category button must not disable itself.
                .disabled(tvSettingsRailIsInert(isModalPresented: isModalPresented,
                                                isRestoringPickerRow: pendingPickerFocus != nil))
                .defaultFocus(
                    $railFocus,
                    preferredFocusOwner == .detail ? .category(selectedCategory) : preferredRailFocus,
                    priority: .userInitiated
                )
                .prefersDefaultFocus(preferredFocusOwner == .rail, in: settingsFocusScope)
                .focusSection()
                .focusScope(railFocusScope)
                .onExitCommand(perform: exitSettingsToHome)

            detailPane
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .disabled(isModalPresented)
                .defaultFocus(
                    $detailFocus,
                    preferredDetailFocus,
                    priority: .userInitiated
                )
                .prefersDefaultFocus(preferredFocusOwner == .detail, in: settingsFocusScope)
                .focusSection()
                .focusScope(detailFocusScope)
                .onExitCommand(perform: returnFocusToRail)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .focusScope(settingsFocusScope)
        .safeAreaPadding(.horizontal, SiloTheme.Skyline.safeAreaX)
        .safeAreaPadding(.top, 48)
        .safeAreaPadding(.bottom, 44)
    }

    // MARK: - Left rail

    private var rail: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Settings")
                .font(.system(size: 48, weight: .bold))
                .foregroundStyle(Color.siloOnSurface)
                .padding(.horizontal, 20)
                .padding(.bottom, 20)

            profileRow
                .padding(.bottom, 22)

            ForEach(visibleCategories) { category in
                categoryRow(category)
            }

            Spacer(minLength: 24)

            signOutRow

            Text("\(AppBrand.name) \(Self.versionString)")
                .font(.system(size: 23))
                .foregroundColor(.siloSecondaryText.opacity(0.7))
                .padding(.leading, 20)
                .padding(.top, 10)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.bottom, 24)
    }

    private var profileRow: some View {
        Button(action: router.switchProfile) {
            HStack(spacing: 18) {
                ProfileAvatarView(
                    avatar: viewModel.profileAvatar,
                    imageUrl: viewModel.profileAvatarImageUrl,
                    name: viewModel.displayName,
                    size: 68
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text(viewModel.displayName)
                        .font(.system(size: 27, weight: .semibold))
                        .lineLimit(1)
                    Text(viewModel.accountSubtitle)
                        .font(.system(size: 23))
                        .opacity(0.62)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.system(size: 17, weight: .semibold))
                    .opacity(0.5)
            }
        }
        .buttonStyle(TVSettingsRailRowStyle(dimsWhenDisabled: railIsInert))
        .focused($railFocus, equals: .profile)
        .prefersDefaultFocus(preferredRailFocus == .profile, in: railFocusScope)
        .disabled(!railAccepts(.profile))
    }

    private func categoryRow(_ category: TVSettingsCategory) -> some View {
        Button {
            enterDetailPane(for: category)
        } label: {
            HStack(spacing: 16) {
                Image(systemName: category.icon)
                    .font(.system(size: 22, weight: .medium))
                    .frame(width: 34)

                VStack(alignment: .leading, spacing: 2) {
                    Text(category.title)
                        .font(.system(size: 25, weight: .medium))

                    Text(category.railDescription)
                        .font(.system(size: 23))
                        .opacity(0.62)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)
            }
        }
        .buttonStyle(TVSettingsRailRowStyle(
            isSelected: category == selectedCategory && railFocus != .signOut,
            dimsWhenDisabled: railIsInert
        ))
        .focused($railFocus, equals: .category(category))
        .prefersDefaultFocus(preferredRailFocus == .category(category), in: railFocusScope)
        .disabled(!railAccepts(.category(category)))
    }

    private var signOutRow: some View {
        Button {
            showSignOutConfirm = true
        } label: {
            HStack(spacing: 16) {
                Image(systemName: "rectangle.portrait.and.arrow.right")
                    .font(.system(size: 22, weight: .medium))
                    .frame(width: 34)
                Text("Sign Out")
                    .font(.system(size: 27, weight: .medium))
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(TVSettingsRailRowStyle(isDestructive: true, dimsWhenDisabled: railIsInert))
        .focused($railFocus, equals: .signOut)
        .prefersDefaultFocus(preferredRailFocus == .signOut, in: railFocusScope)
        .disabled(!railAccepts(.signOut))
    }

    private var railIsInert: Bool {
        tvSettingsRailIsInert(isModalPresented: isModalPresented, isRestoringPickerRow: pendingPickerFocus != nil)
    }

    /// Which rail rows accept focus. Only the selected category does, plus the row a restore has
    /// asked for (`preferredRailFocus` while the rail is the owner), unless the rail already holds
    /// focus, in which case every row does so Up and Down walk it.
    ///
    /// This covers both ways into the rail. From the detail pane, Left lands on the selected
    /// category; Left from the pane's first row used to reach the profile card beside it, because
    /// the rail's `.defaultFocus` is ignored when an item lies in the path. And on entry, when neither
    /// pane holds focus yet, focus lands on General: with every row enabled the engine sometimes
    /// settled on the profile card, the first focusable row, before the entry claim landed (the
    /// hosted Settings test saw the screen open on "K, Kyro, Signed in").
    private func railAccepts(_ item: RailItem) -> Bool {
        TVTopMenuReachabilityPolicy.acceptsFocus(
            item, selected: .category(selectedCategory),
            barHoldsFocus: railFocus != nil,
            claimTarget: preferredFocusOwner == .rail ? preferredRailFocus : nil)
    }

    private func enterDetailPane(for category: TVSettingsCategory) {
        selectedCategory = category
        preferredFocusOwner = .detail
        let initialFocus = initialDetailFocus(for: category)
        preferredDetailFocus = initialFocus
        restoreDetailFocus(to: initialFocus)
        railFocus = nil
        detailFocus = initialFocus
    }

    /// Re-asserts `target` once the pane or overlay change has committed.
    /// `isRestoringDetailFocus` only tells the focus observers to ignore the
    /// transient reports of this one hand-off; it disables nothing and holds
    /// no timer, so Left and Back work immediately.
    private func restoreDetailFocus(to target: TVSettingsDetailFocus) {
        isRestoringDetailFocus = true
        let generation = detailRestoreGeneration
        Task { @MainActor in
            await Task.yield()
            guard tvSettingsDetailRestoreIsCurrent(scheduled: generation, current: detailRestoreGeneration) else {
                isRestoringDetailFocus = false
                return
            }
            resetFocus(in: settingsFocusScope)
            resetFocus(in: detailFocusScope)
            detailFocus = target
            await Task.yield()
            isRestoringDetailFocus = false
        }
    }

    private func initialDetailFocus(for category: TVSettingsCategory) -> TVSettingsDetailFocus {
        if category == .general {
            return .generalAppleTVUser
        }
        if category == .subtitles,
           viewModel.prefs.serverUpgradeRequired || viewModel.subtitleMatchesSystemAppearance {
            return .subtitleUseDeviceSettings
        }
        return .top
    }

    private func returnFocusToRail() {
        guard !isModalPresented else { return }
        // Back is the owner now: cancel any detail restore still in flight.
        detailRestoreGeneration += 1
        isRestoringDetailFocus = false
        // A picker row restore keeps the rail inert; Back ends it now so the
        // rail write below lands on an enabled rail.
        pendingPickerFocus = nil
        preferredFocusOwner = .rail
        preferredRailFocus = .category(selectedCategory)
        detailFocus = nil
        railFocus = .category(selectedCategory)
        resetFocus(in: railFocusScope)
    }

    private func dismissSignOutConfirmation() {
        preferredFocusOwner = .rail
        preferredRailFocus = .signOut
        isRestoringRailFocus = true
        showSignOutConfirm = false
        railFocus = nil
    }

    private func restoreSignOutFocus() {
        guard isRestoringRailFocus else { return }
        detailRestoreGeneration += 1
        // Restore after the confirmation's focus subtree has left, ignoring
        // transient rail focus while the dismissal animation completes.
        Task { @MainActor in
            await Task.yield()
            resetFocus(in: railFocusScope)
            railFocus = .signOut
            await Task.yield()
            isRestoringRailFocus = false
        }
    }

    private func presentPrivacyPolicy() {
        preferredFocusOwner = .detail
        preferredDetailFocus = .serverPrivacyPolicy
        railFocus = nil
        detailFocus = nil
        withAnimation(.easeOut(duration: SiloTheme.fastDuration)) {
            showPrivacyPolicy = true
        }
    }

    private func dismissPrivacyPolicy() {
        withAnimation(.easeOut(duration: SiloTheme.fastDuration)) {
            showPrivacyPolicy = false
        }
        preferredFocusOwner = .detail
        preferredDetailFocus = .serverPrivacyPolicy
        restoreDetailFocus(to: .serverPrivacyPolicy)
    }

    private func presentOpenSourceAcknowledgements() {
        preferredFocusOwner = .detail
        preferredDetailFocus = .serverOpenSourceLicenses
        railFocus = nil
        detailFocus = nil
        withAnimation(.easeOut(duration: SiloTheme.fastDuration)) {
            showOpenSourceAcknowledgements = true
        }
    }

    private func dismissOpenSourceAcknowledgements() {
        withAnimation(.easeOut(duration: SiloTheme.fastDuration)) {
            showOpenSourceAcknowledgements = false
        }
        preferredFocusOwner = .detail
        preferredDetailFocus = .serverOpenSourceLicenses
        restoreDetailFocus(to: .serverOpenSourceLicenses)
    }

    private func presentPicker(_ request: TVSettingsPickerRequest) {
        // Remove every underlying focus candidate in the same update that
        // mounts the modal. The picker then becomes the sole focus owner.
        preferredFocusOwner = .detail
        preferredDetailFocus = request.returnFocus
        railFocus = nil
        detailFocus = nil
        activePicker = request
    }

    private func dismissPicker() {
        guard let target = activePicker?.returnFocus else {
            activePicker = nil
            return
        }

        // Keep the rail out of the graph while SwiftUI removes the modal.
        // The exact row is restored from the overlay's onDisappear callback,
        // after its focus subtree has actually left the hierarchy.
        preferredFocusOwner = .detail
        preferredDetailFocus = target
        pendingPickerFocus = target
        isRestoringDetailFocus = true
        activePicker = nil
    }

    private func restorePickerFocus() {
        guard let target = pendingPickerFocus else { return }

        preferredFocusOwner = .detail
        preferredDetailFocus = target
        railFocus = nil
        detailFocus = nil
        resetFocus(in: settingsFocusScope)
        let generation = detailRestoreGeneration
        Task { @MainActor in
            await Task.yield()
            guard tvSettingsDetailRestoreIsCurrent(scheduled: generation, current: detailRestoreGeneration) else {
                pendingPickerFocus = nil
                isRestoringDetailFocus = false
                return
            }
            railFocus = nil
            resetFocus(in: settingsFocusScope)
            await Task.yield()
            detailFocus = nil
            await Task.yield()
            guard tvSettingsDetailRestoreIsCurrent(scheduled: generation, current: detailRestoreGeneration) else {
                pendingPickerFocus = nil
                isRestoringDetailFocus = false
                return
            }
            detailFocus = target
            pendingPickerFocus = nil
            await Task.yield()
            isRestoringDetailFocus = false
        }
    }

    /// TVMainTabView routes `.home` through `selectRoot`, which already pops
    /// to root; popping here as well would pop twice.
    private func exitSettingsToHome() {
        router.switchTab(to: .home)
    }

    // MARK: - Detail pane

    private var detailPane: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 8) {
                paneHeader

                paneContent
                    .padding(.top, 18)
            }
            .frame(maxWidth: 1080, alignment: .leading)
            .padding(.bottom, 64)
        }
        // Keep focused row scaling and shadows inside a deliberate gutter
        // instead of letting the scroll view trim their rounded edges.
        .contentMargins(.horizontal, 18, for: .scrollContent)
        .scrollClipDisabled()
        // Rebuild the scroll view per category so it opens at the top.
        // Safe: selection only changes while focus is in the rail.
        .id(selectedCategory)
        .transition(.opacity)
    }

    private var paneHeader: some View {
        HStack(alignment: .center, spacing: 20) {
            Image(systemName: selectedCategory.icon)
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 72, height: 72)
                .background(
                    Color.siloIconTile,
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                )
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 5) {
                Text(selectedCategory.title)
                    .font(.system(size: 42, weight: .bold))
                    .foregroundStyle(Color.siloOnSurface)

                Text(selectedCategory.blurb)
                    .font(.system(size: 23))
                    .foregroundStyle(Color.siloSecondaryText)
            }
        }
        .padding(.horizontal, 24)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var paneContent: some View {
        switch selectedCategory {
        case .general:
            TVGeneralSettingsPane(
                activeProfile: viewModel.activeProfile,
                detailFocus: $detailFocus,
                changePairedProfile: router.switchProfile
            )
        case .appearance:
            TVAppearanceSettingsPane(detailFocus: $detailFocus, presentPicker: presentPicker)
        case .playback:
            TVPlaybackSettingsPane(
                viewModel: viewModel,
                detailFocus: $detailFocus,
                presentPicker: presentPicker,
                manageLiveTVProviders: { showLiveTVProviders = true }
            )
        case .subtitles:
            TVSubtitleSettingsPane(
                viewModel: viewModel,
                detailFocus: $detailFocus,
                presentPicker: presentPicker
            )
        case .diagnostics:
            TVDiagnosticsSettingsPane(model: diagnosticsModel, detailFocus: $detailFocus)
        case .server:
            serverPane
        }
    }

    // MARK: - Server pane

    private var serverPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            TVSettingsSectionHeader("Active server")

            TVSettingsInfoRow(
                title: "Server",
                value: viewModel.serverDisplayName.isEmpty
                    ? "Not configured"
                    : viewModel.serverDisplayName
            )

            if !viewModel.serverUrl.isEmpty,
               viewModel.serverDisplayName != viewModel.serverUrl {
                TVSettingsInfoRow(title: "Address", value: viewModel.serverUrl)
            }

            Button { router.navigate(to: .serverList) } label: {
                HStack(spacing: 16) {
                    Image(systemName: "server.rack")
                        .font(.system(size: 22, weight: .medium))
                    Text("Manage Servers")
                        .font(.system(size: 26))
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 18, weight: .semibold))
                        .opacity(0.55)
                }
            }
            .buttonStyle(TVSettingsPaneRowStyle())
            .focused($detailFocus, equals: .top)

            TVSettingsSectionHeader("About")

            TVSettingsInfoRow(title: "App Version", value: Self.versionString)

            #if DEBUG || KYRO_FOCUS_DIAGNOSTICS
            NavigationLink {
                ScrollView { TVFocusInspectorSettings().padding(60) }
                    .navigationTitle("Remote & Focus Inspector")
            } label: {
                Text("Remote & Focus Inspector (diagnostic)")
            }
            .buttonStyle(TVSettingsPaneRowStyle())
            .focused($detailFocus, equals: .focusInspector)
            #endif

            Button(action: presentPrivacyPolicy) {
                HStack(spacing: 16) {
                    Image(systemName: "hand.raised.fill")
                        .font(.system(size: 22, weight: .medium))
                    Text("Privacy Policy")
                        .font(.system(size: 26))
                    Spacer(minLength: 0)
                    Image(systemName: "qrcode")
                        .font(.system(size: 18, weight: .semibold))
                        .opacity(0.55)
                }
            }
            .buttonStyle(TVSettingsPaneRowStyle())
            .focused($detailFocus, equals: .serverPrivacyPolicy)

            Button(action: presentOpenSourceAcknowledgements) {
                HStack(spacing: 16) {
                    Image(systemName: "curlybraces")
                        .font(.system(size: 22, weight: .medium))
                    Text("Acknowledgements")
                        .font(.system(size: 26))
                    Spacer(minLength: 0)
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 18, weight: .semibold))
                        .opacity(0.55)
                }
            }
            .buttonStyle(TVSettingsPaneRowStyle())
            .focused($detailFocus, equals: .serverOpenSourceLicenses)

            TVSettingsSectionHeader("Extra features")

            ForEach(ExperimentalFeature.allCases) { feature in
                TVSettingsToggleRow(
                    title: feature.title,
                    isOn: experimental.isEnabled(feature)
                ) {
                    feature.setEnabled(!experimental.isEnabled(feature))
                }
                .focused($detailFocus, equals: .serverExperimental(feature))
            }
        }
    }

    // MARK: - Rail model

    enum RailItem: Hashable {
        case profile
        case category(TVSettingsCategory)
        case signOut
    }

    private enum FocusOwner {
        case rail
        case detail
    }

    private var visibleCategories: [TVSettingsCategory] {
        TVSettingsCategory.allCases.filter { category in
            category != .diagnostics || diagnosticsModel.shouldShowSettings
        }
    }

    private static let versionString: String = {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        guard let build = info?["CFBundleVersion"] as? String,
              !build.isEmpty,
              build != version else {
            return version
        }
        return "\(version) (\(build))"
    }()
}

enum TVSettingsDetailFocus: Hashable {
    #if DEBUG || KYRO_FOCUS_DIAGNOSTICS
    case focusInspector
    #endif
    case top
    case generalAppleTVUser
    case generalProfileLaunch
    case generalAdvisoryAge
    case generalCardPreset
    case generalTopMenu
    case playbackMaxBitrate
    case playbackBufferingQualityMode
    case playbackLearnedLimitReset
    case playbackConnectionSpeedTest
    case playbackAudioLanguage
    case playbackBufferAhead
    case playbackDeinterlaceMode
    case playbackDeinterlaceFieldRate
    case playbackNextUpPrompt
    case playbackLiveTVAlternateFeeds
    case playbackLiveTVProviders
    case playbackIntroSkipMode
    case playbackAutoPlayNext
    case playbackSkipCredits
    case playbackVideoSkipBack
    case playbackVideoSkipForward
    case playbackAudiobookSkipBack
    case playbackAudiobookSkipForward
    case subtitleBehavior
    case subtitleUseDeviceSettings
    case subtitleMetadataLanguage
    case subtitleFontSize
    case subtitleFontFamily
    case subtitleFontColor
    case subtitleTextOpacity
    case subtitleOutlineColor
    case subtitleBackgroundStyle
    case subtitleBackgroundOpacity
    case subtitleBackgroundColor
    case subtitlePosition
    case serverPrivacyPolicy
    case serverOpenSourceLicenses
    case serverExperimental(ExperimentalFeature)
}

// MARK: - Categories

enum TVSettingsCategory: String, CaseIterable, Identifiable {
    case general
    case appearance
    case playback
    case subtitles
    case diagnostics
    case server

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .appearance: return "Appearance"
        case .playback: return "Playback"
        case .subtitles: return "Subtitles"
        case .diagnostics: return "Diagnostics"
        case .server: return "Server"
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .appearance: return "paintbrush"
        case .playback: return "play.rectangle"
        case .subtitles: return "captions.bubble"
        case .diagnostics: return "stethoscope"
        case .server: return "server.rack"
        }
    }

    var blurb: String {
        switch self {
        case .general:
            return "App-level options for this Apple TV."
        case .appearance:
            return "How pages look on this Apple TV."
        case .playback:
            return "Streaming quality and episode behavior for this Apple TV."
        case .subtitles:
            return "Language, behavior, and on-screen appearance."
        case .diagnostics:
            return "Review and send diagnostics to this Silo server."
        case .server:
            return "The Silo server this Apple TV is connected to."
        }
    }

    var railDescription: String {
        switch self {
        case .general: return "App and navigation"
        case .appearance: return "Page layouts"
        case .playback: return "Quality and episodes"
        case .subtitles: return "Language and appearance"
        case .diagnostics: return "Reports and support"
        case .server: return "Connection and version"
        }
    }

}
#endif

/// Settings resets to General only on its first appearance in a visit.
func tvSettingsShouldResetFocusOnAppear(hasEnteredBefore: Bool) -> Bool { !hasEnteredBefore }

/// The rail is removed from the focus graph only while a modal owns focus or
/// a closing picker's row has not been restored yet. Entering the detail pane
/// never disables it.
func tvSettingsRailIsInert(isModalPresented: Bool, isRestoringPickerRow: Bool) -> Bool {
    isModalPresented || isRestoringPickerRow
}

/// A scheduled detail-pane restore applies only if focus ownership has not
/// moved to the rail since it was scheduled.
func tvSettingsDetailRestoreIsCurrent(scheduled: Int, current: Int) -> Bool { scheduled == current }
