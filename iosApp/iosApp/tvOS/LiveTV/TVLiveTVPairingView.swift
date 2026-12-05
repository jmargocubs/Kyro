#if os(tvOS)
import SwiftUI
import CoreImage.CIFilterBuiltins

/// "Set up with phone": the Apple TV shows a QR and a short code, the Kyro iPhone app sends a
/// provider, and the TV user approves it here. No credentials are typed with the Siri Remote and
/// none appear in the QR.
struct TVLiveTVPairingView: View {
    @Bindable var service: LiveTVService
    let onStartWatching: () -> Void
    @State private var receiver: TVLiveTVPairingReceiver
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Focus?

    private enum Focus: Hashable { case cancel, retry, allow, decline, done }

    init(service: LiveTVService, onStartWatching: @escaping () -> Void = {}) {
        self.service = service
        self.onStartWatching = onStartWatching
        _receiver = State(initialValue: TVLiveTVPairingReceiver(service: service))
    }

    var body: some View {
        ZStack {
            TVKyroAmbientBackdrop()
            if case .completed(let name) = receiver.status,
               let progress = service.importProgress, progress.providerName == name {
                TVProviderSetupView(progress: progress, service: service,
                    onClose: { service.clearFinishedImport(); onStartWatching(); dismiss() },
                    onManage: { service.clearFinishedImport(); dismiss() })
            } else {
                content
                    .padding(.horizontal, 20)
            }
        }
        .onExitCommand {
            if case .completed = receiver.status, service.importProgress != nil { return }
            receiver.stop()
            dismiss()
        }
        .task { receiver.start() }
        .onDisappear { receiver.stop() }
    }

    @ViewBuilder
    private var content: some View {
        switch receiver.status {
        case .awaitingApproval(let summary, let deviceName):
            approval(summary: summary, deviceName: deviceName)
        case .saving:
            message(title: "Saving provider…", detail: nil, symbol: "lock.shield", showsDone: false)
        case .completed(let name):
            message(title: "Added \(name)", detail: "Getting your channels",
                    symbol: "checkmark.circle.fill", showsDone: false)
        case .failed(let failure):
            failureView(failure)
        case .unavailable:
            message(title: "Pairing is unavailable",
                    detail: "Kyro could not start a local pairing session. Check that this Apple TV is on your home network and that Local Network access is allowed for Kyro.",
                    symbol: "wifi.exclamationmark", showsDone: true, canRetry: true)
        case .idle, .starting, .waitingForPhone, .phoneConnected:
            pairing
        }
    }

    // MARK: Pairing

    private var pairing: some View {
        HStack(alignment: .center, spacing: 100) {
            VStack(spacing: 26) {
                if let link = receiver.link, let image = Self.qrImage(for: link.url.absoluteString) {
                    Image(uiImage: image)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 480, height: 480)
                        .padding(30)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
                        .accessibilityLabel("Pairing QR code")
                } else {
                    ProgressView().controlSize(.large).frame(width: 540, height: 540)
                }
                Text("Scan with your iPhone camera").font(.system(size: 29, weight: .semibold))
                Text("New code in \(Self.clock(receiver.remaining))")
                    .font(.system(size: 25).monospacedDigit()).foregroundStyle(KyroTheme.textSecondary)
                    .accessibilityLabel("Code expires in \(Int(receiver.remaining / 60)) minutes")
            }
            .padding(44)
            .background(Color.siloSurface, in: RoundedRectangle(cornerRadius: 40, style: .continuous))

            VStack(alignment: .leading, spacing: 34) {
                Text("Set Up with iPhone").font(.system(size: 64, weight: .bold))
                VStack(alignment: .leading, spacing: 22) {
                    step("1", "Open Kyro X on your iPhone and go to Live TV.")
                    step("2", "Choose a provider, then Send to Apple TV.")
                    step("3", "Scan the code, or type this one:")
                }
                Text(receiver.displayCode)
                    .font(.system(size: 78, weight: .heavy).monospacedDigit())
                    .padding(.horizontal, 34).padding(.vertical, 14)
                    .background(Color.siloSurfaceVariant, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .accessibilityLabel("Pairing code \(receiver.displayCode.map(String.init).joined(separator: " "))")
                Label(statusLine, systemImage: "iphone.radiowaves.left.and.right")
                    .font(.system(size: 29, weight: .semibold)).foregroundStyle(KyroTheme.accentInk)
                HStack(spacing: 20) {
                    Button("Cancel") { receiver.cancel() }.buttonStyle(TVKyroActionStyle()).focused($focus, equals: .cancel)
                    Button("New Code") { receiver.start() }.buttonStyle(TVKyroActionStyle()).focused($focus, equals: .retry)
                }
                Label("Sign-in details are sent encrypted and are never in the code.", systemImage: "lock.fill")
                    .font(.system(size: 25)).foregroundStyle(KyroTheme.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { focus = .cancel }
    }

    private var statusLine: String {
        switch receiver.status {
        case .phoneConnected(let name): "\(name) connected. Choose a provider on your iPhone."
        case .starting, .idle: "Starting…"
        default: "Waiting for your iPhone…"
        }
    }

    private func step(_ number: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(number).font(.system(size: 28, weight: .heavy)).foregroundStyle(KyroTheme.accentInk)
            Text(text).font(.system(size: 30)).foregroundStyle(Color.siloOnSurface)
        }
    }

    // MARK: Approval

    private func approval(summary: LiveTVPairingPayload.Summary, deviceName: String) -> some View {
        VStack(alignment: .leading, spacing: 38) {
            TVKyroWordmarkView(width: 190)
            Text("Add this provider?")
                .font(.system(size: 68, weight: .bold))
            VStack(alignment: .leading, spacing: 18) {
                Text(summary.name).font(.system(size: 48, weight: .bold))
                Text("\(summary.kind == .xtream ? "Xtream Codes" : "M3U playlist") · \(summary.host)")
                    .font(.system(size: 34)).foregroundStyle(Color.siloSecondaryText)
                Text("Sent by \(deviceName)").font(.system(size: 32)).foregroundStyle(Color.siloSecondaryText)
            }
            .padding(42)
            .frame(maxWidth: .infinity, minHeight: 210, alignment: .leading)
            .background(Color.siloSurfaceVariant, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            Text("Only add it if you just sent it from your own iPhone. Sign-in details stay in this Apple TV’s keychain.")
                .font(.system(size: 29)).foregroundStyle(KyroTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Expires in \(Self.clock(receiver.remaining))")
                .font(.system(size: 25).monospacedDigit()).foregroundStyle(KyroTheme.textSecondary)
            HStack(spacing: 20) {
                Button("Add Provider") { receiver.approve() }
                    .buttonStyle(TVKyroActionStyle(isPrimary: true))
                    .focused($focus, equals: .allow)
                    .accessibilityIdentifier("liveTV.approval.allow")
                Button("Decline") { receiver.decline() }
                    .buttonStyle(TVKyroActionStyle())
                    .focused($focus, equals: .decline)
                    .accessibilityIdentifier("liveTV.approval.decline")
            }
        }
        .frame(maxWidth: 1480, alignment: .leading)
        .task { focus = .allow }
    }

    // MARK: Result

    private func failureView(_ failure: LiveTVPairingFailure) -> some View {
        message(title: failure == .cancelled ? "Pairing cancelled" : "Pairing did not finish",
                detail: failure.userMessage, symbol: "exclamationmark.triangle.fill",
                showsDone: true, canRetry: true)
    }

    private func message(title: String, detail: String?, symbol: String, showsDone: Bool, canRetry: Bool = false) -> some View {
        VStack(spacing: 24) {
            Image(systemName: symbol).font(.system(size: 80)).foregroundStyle(.white)
            Text(title).font(.system(size: 46, weight: .heavy))
            if let detail {
                Text(detail).font(.system(size: 26)).foregroundStyle(Color.siloSecondaryText).multilineTextAlignment(.center)
            }
            HStack(spacing: 24) {
                if canRetry { Button("Try Again") { receiver.start() }.buttonStyle(TVKyroChipStyle(isSelected: true)).focused($focus, equals: .retry) }
                if showsDone { Button("Done") { receiver.stop(); dismiss() }.buttonStyle(TVKyroChipStyle()).focused($focus, equals: .done) }
            }
        }
        .frame(maxWidth: .infinity)
        .task { focus = canRetry ? .retry : .done }
    }

    // MARK: Helpers

    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.up)))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    static func qrImage(for text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
#endif
