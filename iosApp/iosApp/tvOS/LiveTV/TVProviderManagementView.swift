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
        HStack(alignment: .top, spacing: 70) {
            sidebar.frame(width: 480)
            ScrollView {
                providerList
                    .padding(.horizontal, TVScreenLayout.focusRoom)
                    .padding(.top, TVScreenLayout.focusRoom)
                    .padding(.bottom, TVScreenLayout.overscan.bottom + TVScreenLayout.focusRoom)
            }
            .ignoresSafeArea(edges: .bottom)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
        .fullScreenCover(isPresented: $showsAddProvider, onDismiss: {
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

    /// What this page is for and everything that is not about one provider.
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 18) {
            Button { dismiss() } label: { Label("Live TV", systemImage: "chevron.left") }
                .buttonStyle(TVKyroChipStyle())
                .focused($focus, equals: .back)
                .padding(.bottom, 22)
            Text("Providers").font(.system(size: 60, weight: .bold))
            Text(service.providers.isEmpty ? "Connect an M3U playlist or Xtream Codes account to watch Live TV."
                 : "Choose what Live TV plays, or keep a provider up to date.")
                .font(.system(size: 27)).foregroundStyle(KyroTheme.textSecondary)
                .padding(.bottom, 22)
            Button { showsPhoneSetup = true } label: {
                Label("Set Up with iPhone", systemImage: "iphone.and.arrow.forward").font(.system(size: 28, weight: .semibold))
            }
            .buttonStyle(TVKyroRowStyle(isSelected: service.providers.isEmpty))
            .focused($focus, equals: .phoneSetup)
            Button { showsAddProvider = true } label: {
                Label("Add Provider", systemImage: "plus").font(.system(size: 28, weight: .semibold))
            }
            .buttonStyle(TVKyroRowStyle())
            .focused($focus, equals: .addProvider)
            .accessibilityIdentifier("providers.add")
            if !service.providers.isEmpty {
                Button { showsHiddenManagement = true } label: {
                    Label("Hidden Channels", systemImage: "eye.slash").font(.system(size: 28, weight: .semibold))
                }
                .buttonStyle(TVKyroRowStyle())
                .focused($focus, equals: .hiddenManagement)
            }
            Text(refreshStatus)
                .font(.system(size: 25, weight: .medium))
                .foregroundStyle(KyroTheme.textSecondary)
                .lineLimit(4)
                .padding(.top, 20)
                .accessibilityIdentifier("providers.refreshStatus")
        }
        .padding(.top, TVScreenLayout.focusRoom)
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
        VStack(alignment: .leading, spacing: 34) {
            if service.providers.isEmpty {
                VStack(spacing: 22) {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.system(size: 90, weight: .medium)).foregroundStyle(KyroTheme.accentInk)
                    Text("No provider yet").font(.system(size: 44, weight: .bold))
                    Text("The quickest way is to send one from Kyro X on your iPhone. You can also type it in here.")
                        .font(.system(size: 28)).foregroundStyle(KyroTheme.textSecondary)
                        .multilineTextAlignment(.center).frame(maxWidth: 760)
                }
                .frame(maxWidth: .infinity, minHeight: 640)
                .background(Color.siloSurface, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            } else {
                ForEach(service.providers) { provider in providerCard(provider) }
            }
        }
        .focusSection()
    }

    private func providerCard(_ provider: LiveTVProvider) -> some View {
        let isSelected = service.selectedProviderID == provider.id
        let isRefreshing = refresher.isRunning(providerID: provider.id)
        return VStack(alignment: .leading, spacing: 22) {
            Button {
                service.selectProvider(provider.id)
                Task { await service.prepareSelectedProvider() }
            } label: {
                HStack(spacing: 30) {
                    Image(systemName: provider.kind == .xtream ? "server.rack" : "list.and.film")
                        .font(.system(size: 42, weight: .medium))
                        .frame(width: 100, height: 100)
                        .background(KyroTheme.accent.opacity(0.85), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .foregroundStyle(.white)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(provider.name).font(.system(size: 38, weight: .bold))
                        Text(TVProviderSummary.line(for: provider)).font(.system(size: 26)).opacity(0.75)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 20)
                    Label(isSelected ? "Watching" : "Use", systemImage: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 27, weight: .semibold))
                }
            }
            .buttonStyle(TVKyroRowStyle(minHeight: 140))
            .focused($focus, equals: .provider(provider.id))
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            // Measured only while records are being counted; nothing else has a known total.
            if isRefreshing, let progress = service.importProgress, progress.providerID == provider.id,
               progress.stage == .importing, let fraction = progress.count.fraction {
                TVKyroProgressLine(value: fraction, height: 8)
            }

            HStack(spacing: 18) {
                Button {
                    localError = refresher.refresh(providerID: provider.id, service: service)
                        ? nil : "Another refresh is running. Try again when it finishes."
                } label: {
                    Label(isRefreshing ? "Refreshing" : "Refresh", systemImage: "arrow.clockwise")
                }
                .buttonStyle(TVKyroChipStyle())
                .focused($focus, equals: .refresh(provider.id))
                .accessibilityIdentifier("providers.refresh")

                Button(role: .destructive) { providerToRemove = provider } label: { Label("Remove", systemImage: "trash") }
                    .buttonStyle(TVKyroChipStyle(isDestructive: true))
                    .focused($focus, equals: .remove(provider.id))
            }
        }
        .padding(28)
        .background(Color.siloSurface, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay {
            if isSelected { RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(KyroTheme.selectedBorder, lineWidth: 2) }
        }
    }
}

private enum TVAddProviderFocus: Hashable { case kind(LiveTVProviderKind), cancel, save, phone }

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
        HStack(alignment: .top, spacing: 80) {
            VStack(alignment: .leading, spacing: 18) {
                TVKyroWordmarkView(width: 170).padding(.bottom, 20)
                Text("Add Provider").font(.system(size: 60, weight: .bold))
                Text("What did your provider give you?")
                    .font(.system(size: 27)).foregroundStyle(KyroTheme.textSecondary)
                    .padding(.bottom, 14)
                kindButton(.m3u, title: "M3U Playlist", detail: "One link to a playlist")
                kindButton(.xtream, title: "Xtream Codes", detail: "A server, username and password")
                Spacer(minLength: 20)
                Button { onPhoneSetup() } label: {
                    Label("Use iPhone Instead", systemImage: "iphone.and.arrow.forward").font(.system(size: 28, weight: .semibold))
                }
                .buttonStyle(TVKyroRowStyle())
                .focused($focus, equals: .phone)
                Button("Cancel", action: onCancel)
                    .font(.system(size: 28, weight: .semibold))
                    .buttonStyle(TVKyroRowStyle())
                    .focused($focus, equals: .cancel)
                    .accessibilityIdentifier("providers.add.cancel")
            }
            .frame(width: 540)
            .focusSection()
            ScrollView {
                form.padding(.horizontal, TVScreenLayout.focusRoom)
                    .padding(.vertical, TVScreenLayout.focusRoom)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(TVKyroAmbientBackdrop())
        .onAppear { focus = .kind(kind) }
        .onExitCommand(perform: onCancel)
        .accessibilityIdentifier("providers.add.sheet")
    }

    private func kindButton(_ option: LiveTVProviderKind, title: String, detail: String) -> some View {
        Button { kind = option } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 30, weight: .semibold))
                    Text(detail).font(.system(size: 24)).opacity(0.75)
                }
                Spacer(minLength: 10)
                if kind == option { Image(systemName: "checkmark").font(.system(size: 28, weight: .bold)) }
            }
        }
        .buttonStyle(TVKyroRowStyle(minHeight: 108, isSelected: kind == option))
        .focused($focus, equals: .kind(option))
        .accessibilityAddTraits(kind == option ? .isSelected : [])
        .accessibilityIdentifier("liveTV.providerType.\(option.rawValue)")
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 26) {
            field("Name") { TextField("My Provider", text: $name) }
            if kind == .m3u {
                field("Playlist address") { TextField("https://…", text: $playlistURL).keyboardType(.URL) }
                field("TV guide address (optional)") { TextField("https://…", text: $xmltvURL).keyboardType(.URL) }
            } else {
                field("Server address") { TextField("https://…", text: $serverURL).keyboardType(.URL) }
                field("Username") { TextField("Username", text: $username) }
                field("Password") { SecureField("Password", text: $password) }
            }
            if let localError {
                Label(localError, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(KyroTheme.accentInk).font(.system(size: 27, weight: .medium))
            }
            Button("Add Provider", action: saveProvider)
                .buttonStyle(TVKyroActionStyle(isPrimary: true))
                .disabled(!canSave || isSubmitting)
                .focused($focus, equals: .save)
                .padding(.top, 10)
            Label("Your sign-in details stay in this Apple TV’s keychain.", systemImage: "lock.fill")
                .font(.system(size: 25))
                .foregroundStyle(KyroTheme.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }

    private func field(_ label: String, @ViewBuilder input: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(label).font(.system(size: 26, weight: .semibold)).foregroundStyle(KyroTheme.textSecondary)
            input().modifier(TVLiveTVProviderFieldStyle()).accessibilityLabel(label)
        }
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
