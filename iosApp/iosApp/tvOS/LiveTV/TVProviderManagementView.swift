#if os(tvOS)
import SwiftUI

/// Live TV providers: choose, refresh, add or remove one.
struct TVLiveTVProviderManagementView: View {
    @Bindable var service: LiveTVService
    let profileID: String?
    @Environment(\.dismiss) private var dismiss
    @State private var localError: String?
    @State private var providerToRemove: LiveTVProvider?
    @State private var showsPhoneSetup = false
    @State private var showsAddProvider = false
    @State private var showsHiddenManagement = false
    @State private var phoneSetupAfterAddSheet = false
    @State private var savedProviderID: UUID?
    @State private var startWatchingAfterPairing = false
    @State private var refresher = TVProviderRefreshCoordinator.shared
    @FocusState private var focus: TVLiveTVProviderFocus?

    /// Only a first-time setup started from this page takes over the screen.
    private var onboardingProgress: LiveTVImportProgress? {
        guard let progress = service.importProgress, progress.isOnboarding,
              progress.providerID == service.selectedProviderID else { return nil }
        return progress
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                header
                providerList
            }
            // The cover already sits inside the side safe area; keep only room for the rows' lift.
            .padding(.horizontal, TVScreenLayout.focusRoom)
        }
        .tvEdgeToEdgeScroll(topRoom: TVScreenLayout.sectionSpacing)
        .disabled(onboardingProgress != nil)
        .background(TVKyroAmbientBackdrop())
        .overlay {
            if let progress = onboardingProgress {
                TVProviderSetupView(progress: progress, service: service,
                    onClose: { service.clearFinishedImport(); dismiss() },
                    onManage: { service.clearFinishedImport() })
            }
        }
        // Back/Menu always leaves the screen. While a text field is editing, the system keyboard
        // takes Menu first, so typing (and the nearby-iPhone keyboard) is unaffected.
        .onExitCommand { if onboardingProgress == nil { dismiss() } }
        .onAppear {
            if focus == nil { focus = TVLiveTVProviderFocusPlanner.initialFocus(providerIDs: service.providers.map(\.id)) }
        }
        .onChange(of: service.providers.map(\.id)) { _, ids in
            if let target = TVLiveTVProviderFocusPlanner.relocationIfRemoved(focus, providerIDs: ids) {
                focus = target
            }
        }
        .sheet(isPresented: $showsAddProvider, onDismiss: {
            if phoneSetupAfterAddSheet {
                phoneSetupAfterAddSheet = false
                showsPhoneSetup = true
                return
            }
            let saved = savedProviderID
            savedProviderID = nil
            focus = TVLiveTVProviderFocusPlanner.afterAddProvider(savedProviderID: saved)
            if let saved { Task { await service.startSetup(providerID: saved) } }
        }) {
            TVAddProviderSheet(service: service,
                onSaved: { id in savedProviderID = id; showsAddProvider = false },
                onCancel: { showsAddProvider = false },
                onPhoneSetup: {
                    phoneSetupAfterAddSheet = true
                    showsAddProvider = false
                })
        }
        .fullScreenCover(isPresented: $showsPhoneSetup, onDismiss: {
            if startWatchingAfterPairing {
                startWatchingAfterPairing = false
                dismiss()
            } else { focus = .phoneSetup }
        }) {
            TVLiveTVPairingView(service: service,
                onStartWatching: { startWatchingAfterPairing = true })
        }
        .fullScreenCover(isPresented: $showsHiddenManagement, onDismiss: { focus = .hiddenManagement }) {
            TVLiveTVHiddenManagementView(service: service, profileID: profileID)
        }
        .confirmationDialog(
            "Remove \(providerToRemove?.name ?? "provider")?",
            isPresented: Binding(get: { providerToRemove != nil }, set: { if !$0 { providerToRemove = nil } })
        ) {
            Button("Remove Provider", role: .destructive) {
                guard let provider = providerToRemove else { return }
                providerToRemove = nil
                let remaining = service.providers.map(\.id).filter { $0 != provider.id }
                Task { await service.removeProvider(provider.id) }
                focus = TVLiveTVProviderFocusPlanner.afterRemoval(remainingProviderIDs: remaining)
            }
            Button("Cancel", role: .cancel) {
                if let provider = providerToRemove { focus = .remove(provider.id) }
                providerToRemove = nil
            }
        }
    }

    /// The screen's own Back control, directly above the list, so Up from the rows always finds it.
    private var header: some View {
        HStack(spacing: 24) {
            Button { dismiss() } label: { Label("Live TV", systemImage: "chevron.left") }
                .buttonStyle(TVKyroChipStyle())
                .focused($focus, equals: .back)
            VStack(alignment: .leading, spacing: 4) {
                Text("Providers").font(.system(size: 46, weight: .bold))
                Text(refreshStatus)
                    .font(.system(size: 23, weight: .medium))
                    .foregroundStyle(KyroTheme.textSecondary)
                    .lineLimit(1)
                    .frame(height: 30, alignment: .leading)
                    .accessibilityIdentifier("providers.refreshStatus")
            }
            .frame(width: 640, alignment: .leading)
            Spacer()
            Button { showsPhoneSetup = true } label: {
                Label("Set up with iPhone", systemImage: "iphone.and.arrow.forward")
            }
            .buttonStyle(TVKyroChipStyle(isSelected: service.providers.isEmpty))
            .focused($focus, equals: .phoneSetup)
            Button { showsAddProvider = true } label: { Label("Add Provider", systemImage: "plus") }
                .buttonStyle(TVKyroChipStyle())
                .focused($focus, equals: .addProvider)
                .accessibilityIdentifier("providers.add")
        }
        .focusSection()
    }

    private var refreshStatus: String {
        if let localError { return localError }
        switch refresher.phase {
        case .idle: return service.errorMessage ?? " "
        case .running(let id):
            guard let progress = service.importProgress, progress.providerID == id else { return "Refreshing" }
            return TVProviderActivity.text(progress)
        case .finished(_, _, let message): return message
        }
    }

    @ViewBuilder
    private var providerList: some View {
        VStack(alignment: .leading, spacing: 20) {
            if service.providers.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Add your Live TV provider").font(.system(size: 38, weight: .bold))
                    Text("Send one from the Kyro app on your iPhone, or type it in here.")
                        .font(.system(size: 28))
                        .foregroundStyle(KyroTheme.textSecondary)
                }
                .padding(.vertical, 60)
            } else {
                ForEach(service.providers) { provider in
                    providerRow(provider)
                }
                Button("Hidden Channels and Categories", systemImage: "eye.slash") {
                    showsHiddenManagement = true
                }
                .buttonStyle(TVKyroChipStyle())
                .focused($focus, equals: .hiddenManagement)
                .padding(.top, 16)
            }
        }
        .focusSection()
    }

    private func providerRow(_ provider: LiveTVProvider) -> some View {
        let isSelected = service.selectedProviderID == provider.id
        return HStack(spacing: 18) {
            Button {
                service.selectProvider(provider.id)
                Task { await service.prepareSelectedProvider() }
            } label: {
                HStack(spacing: 22) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 34))
                        .foregroundStyle(isSelected ? .white : KyroTheme.textSecondary)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(provider.name).font(.system(size: 32, weight: .semibold))
                        Text(TVProviderSummary.line(for: provider))
                            .font(.system(size: 25))
                            .foregroundStyle(KyroTheme.textSecondary)
                    }
                    .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 28)
                .frame(minHeight: 124)
                .background(Color.siloSurfaceVariant, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(TVKyroCardFocusStyle(cornerRadius: 16))
            .focused($focus, equals: .provider(provider.id))
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            Button {
                localError = refresher.refresh(providerID: provider.id, service: service)
                    ? nil : "Another refresh is running. Try again when it finishes."
            } label: {
                Label(refresher.isRunning(providerID: provider.id) ? "Refreshing" : "Refresh",
                      systemImage: "arrow.clockwise")
            }
            .buttonStyle(TVKyroChipStyle())
            .frame(width: 230)
            .focused($focus, equals: .refresh(provider.id))
            .accessibilityIdentifier("providers.refresh")

            Button(role: .destructive) { providerToRemove = provider } label: {
                Label("Remove", systemImage: "trash")
            }
            .buttonStyle(TVKyroChipStyle(isDestructive: true))
            .focused($focus, equals: .remove(provider.id))
        }
    }
}

private enum TVAddProviderFocus: Hashable { case type, cancel, save, phone }

/// The typed provider form, shown only on request, so the Providers page leads with what is
/// already connected.
struct TVAddProviderSheet: View {
    @Bindable var service: LiveTVService
    let onSaved: (UUID) -> Void
    let onCancel: () -> Void
    let onPhoneSetup: () -> Void
    @State private var kind: LiveTVProviderKind = .m3u
    @State private var name = "My Provider"
    @State private var playlistURL = ""
    @State private var xmltvURL = ""
    @State private var serverURL = ""
    @State private var username = ""
    @State private var password = ""
    @State private var isSubmitting = false
    @State private var localError: String?
    @FocusState private var focus: TVAddProviderFocus?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                HStack(spacing: 24) {
                    Text("Add Provider").font(.system(size: 46, weight: .bold))
                    Spacer()
                    Button { onPhoneSetup() } label: {
                        Label("Set up with iPhone", systemImage: "iphone.and.arrow.forward")
                    }
                    .buttonStyle(TVKyroChipStyle())
                    .focused($focus, equals: .phone)
                    Button("Cancel", action: onCancel)
                        .buttonStyle(TVKyroChipStyle())
                        .focused($focus, equals: .cancel)
                        .accessibilityIdentifier("providers.add.cancel")
                }
                .focusSection()
                form
                if let localError {
                    Label(localError, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(KyroTheme.accentInk).font(.system(size: 25, weight: .medium))
                }
            }
            .padding(.horizontal, TVScreenLayout.focusRoom)
        }
        .tvEdgeToEdgeScroll(topRoom: TVScreenLayout.sectionSpacing)
        .background(TVKyroAmbientBackdrop())
        .onAppear { focus = .type }
        .onExitCommand(perform: onCancel)
        .accessibilityIdentifier("providers.add.sheet")
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 24) {
            Picker("Provider Type", selection: $kind) {
                Text("M3U Playlist").tag(LiveTVProviderKind.m3u)
                Text("Xtream Codes").tag(LiveTVProviderKind.xtream)
            }
            .pickerStyle(.segmented)
            .font(.system(size: 30, weight: .semibold))
            .frame(minHeight: 76)
            .focused($focus, equals: .type)
            .accessibilityIdentifier("liveTV.providerType")

            TextField("Provider name", text: $name)
                .modifier(TVLiveTVProviderFieldStyle())
            if kind == .m3u {
                TextField("M3U playlist URL", text: $playlistURL)
                    .modifier(TVLiveTVProviderFieldStyle())
                TextField("XMLTV guide URL (optional)", text: $xmltvURL)
                    .modifier(TVLiveTVProviderFieldStyle())
            } else {
                TextField("Server URL", text: $serverURL)
                    .modifier(TVLiveTVProviderFieldStyle())
                TextField("Username", text: $username)
                    .modifier(TVLiveTVProviderFieldStyle())
                SecureField("Password", text: $password)
                    .modifier(TVLiveTVProviderFieldStyle())
            }

            Text("Your sign-in details stay in this Apple TV’s keychain.")
                .font(.system(size: 25))
                .foregroundStyle(KyroTheme.textSecondary)
            Button("Add Provider", action: saveProvider)
                .buttonStyle(TVKyroActionStyle(isPrimary: true))
                .disabled(!canSave || isSubmitting)
                .focused($focus, equals: .save)
        }
        .focusSection()
    }

    private var canSave: Bool {
        func filled(_ text: String) -> Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard filled(name) else { return false }
        switch kind {
        case .m3u: return filled(playlistURL)
        case .xtream: return filled(serverURL) && filled(username) && !password.isEmpty
        }
    }

    private func saveProvider() {
        guard !isSubmitting, canSave else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            let id = switch kind {
            case .m3u:
                try service.saveConfiguration(name: name, playlistURL: playlistURL, xmltvURL: xmltvURL)
            case .xtream:
                try service.saveXtreamConfiguration(name: name, serverURL: serverURL,
                                                    username: username, password: password)
            }
            localError = nil
            password = ""
            // The Providers page starts first-time setup once the sheet has dismissed.
            onSaved(id)
        } catch {
            localError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

private struct TVLiveTVProviderFieldStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(.system(size: 30))
            .padding(.horizontal, 24)
            .frame(minHeight: 72)
            .background(Color.siloSurfaceVariant, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
#endif
