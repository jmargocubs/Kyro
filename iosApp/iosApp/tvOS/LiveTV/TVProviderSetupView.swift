#if os(tvOS)
import SwiftUI

/// The four steps a provider goes through, and what each one can truthfully say at any moment.
enum TVProviderSetupStep: Int, CaseIterable, Identifiable {
    case connect, channels, categories, guide

    enum Status: Equatable { case waiting, active, done, unavailable }

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .connect: "Connected"
        case .channels: "Channels"
        case .categories: "Categories"
        case .guide: "TV Guide"
        }
    }

    /// `guideReady` is whether a guide is actually installed. Finishing the import does not prove
    /// it: a playlist may have no guide, or its guide may have failed to download.
    func status(stage: LiveTVImportStage, guideReady: Bool) -> Status {
        let current: Int
        switch stage {
        case .connecting: current = 0
        case .downloading, .importing: current = 1
        case .categories: current = 2
        case .guide: current = 3
        case .saving, .ready:
            return self == .guide && !guideReady ? .unavailable : .done
        case .failed, .cancelled: return .waiting
        }
        if rawValue < current { return .done }
        return rawValue == current ? .active : .waiting
    }
}

/// What the setup screen offers at each stage.
enum TVProviderSetupAction: Hashable {
    case start, watchNow, cancel, retry, manage, details

    static func available(stage: LiveTVImportStage) -> [Self] {
        switch stage {
        case .connecting, .downloading, .importing, .categories: [.cancel, .details]
        // The channels are already usable while the guide downloads.
        case .guide, .saving: [.watchNow, .details]
        case .ready: [.start, .manage, .details]
        case .failed, .cancelled: [.retry, .manage]
        }
    }
}

/// First-time setup of a provider, from connecting to Ready to Watch. Typed and iPhone-sent
/// providers share it. The channel count is the headline; record-level numbers stay under Details.
struct TVProviderSetupView: View {
    let progress: LiveTVImportProgress
    @Bindable var service: LiveTVService
    /// The Live TV tab keeps its top bar, so the page starts below it.
    var isBelowTopBar = false
    let onClose: () -> Void
    let onManage: () -> Void

    @State private var showsDetails = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focus: TVProviderSetupAction?

    private var stage: LiveTVImportStage { progress.stage }
    private var guideReady: Bool { service.hasFullGuide(progress.providerID) }
    private var didFail: Bool { stage == .failed || stage == .cancelled }
    private var actions: [TVProviderSetupAction] { TVProviderSetupAction.available(stage: stage) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            TVKyroAmbientBackdrop()
            VStack(alignment: .leading, spacing: 0) {
                if !isBelowTopBar { TVKyroWordmarkView(width: 190) }
                Spacer(minLength: 40)
                Text(progress.providerName)
                    .font(.system(size: 29, weight: .semibold))
                    .foregroundStyle(KyroTheme.textSecondary)
                    .lineLimit(1)
                Text(headline)
                    .font(.system(size: 68, weight: .bold))
                    .contentTransition(.opacity)
                    .padding(.top, 8)
                if didFail {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 72)).foregroundStyle(KyroTheme.accentInk).padding(.top, 40)
                    Text(progress.message ?? "The provider could not be loaded.")
                        .font(.system(size: 29))
                        .foregroundStyle(KyroTheme.textSecondary)
                        .frame(maxWidth: 1100, alignment: .leading)
                        .padding(.top, 24)
                } else {
                    channelCount.padding(.top, 34)
                    steps.padding(.top, 44)
                    detailArea.padding(.top, 30)
                }
                Spacer(minLength: 40)
                actionRow
            }
            .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
            .padding(.top, isBelowTopBar ? TVTopMenuLayout.contentTopInset : TVScreenLayout.overscan.top)
            .padding(.bottom, TVScreenLayout.overscan.bottom)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: stage)
        .onChange(of: stage, initial: true) {
            // Only when the focused button is gone, so progress never moves a resting focus.
            guard focus.map({ !actions.contains($0) }) ?? true else { return }
            TVFocusDiagnostics.value("request", "ProviderSetup", "focus", actions.first)
            // One turn later, after the removed button's teardown has settled (docs/tvos-focus.md).
            DispatchQueue.main.async { focus = actions.first }
        }
        .onExitCommand(perform: handleBack)
        .accessibilityIdentifier("liveTV.importProgress")
    }

    // MARK: Headline

    private var headline: String {
        switch stage {
        case .connecting: "Connecting"
        case .downloading: "Getting your channels"
        case .importing: "Adding your channels"
        case .categories: "Organizing categories"
        case .guide: "Getting the TV Guide"
        case .saving: "Finishing up"
        case .ready: "Ready to Watch"
        case .failed: "Setup didn’t finish"
        case .cancelled: "Setup cancelled"
        }
    }

    private var channelCount: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Space is held from the start, so nothing moves when the first count arrives.
            Text(progress.count.accepted.formatted())
                .font(.system(size: 150, weight: .heavy).monospacedDigit())
                .contentTransition(reduceMotion ? .identity : .numericText(value: Double(progress.count.accepted)))
                .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: progress.count.accepted)
            Text(progress.count.accepted == 1 ? "channel" : "channels")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(KyroTheme.textSecondary)
        }
        .opacity(progress.count.accepted > 0 ? 1 : 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(progress.count.accepted.formatted()) channels")
    }

    // MARK: Steps

    private var steps: some View {
        HStack(alignment: .top, spacing: 20) {
            ForEach(TVProviderSetupStep.allCases) { step in
                let status = step.status(stage: stage, guideReady: guideReady)
                VStack(alignment: .leading, spacing: 14) {
                    bar(step, status: status)
                    HStack(spacing: 10) {
                        if let symbol = symbol(status) {
                            Image(systemName: symbol).font(.system(size: 23, weight: .bold))
                        }
                        Text(title(step, status: status)).font(.system(size: 26, weight: .semibold))
                    }
                    .foregroundStyle(status == .waiting ? KyroTheme.textSecondary.opacity(0.6) : .white)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityValue(accessibilityValue(status))
            }
        }
    }

    /// Determinate only while records are being counted. Every other running step pulses, because
    /// the provider gives no total for it.
    @ViewBuilder
    private func bar(_ step: TVProviderSetupStep, status: TVProviderSetupStep.Status) -> some View {
        switch status {
        case .done: Capsule().fill(.white).frame(height: 6)
        case .waiting, .unavailable: Capsule().fill(Color.white.opacity(0.16)).frame(height: 6)
        case .active:
            if step == .channels, stage == .importing, let fraction = progress.count.fraction {
                TVKyroProgressLine(value: fraction)
                    .animation(reduceMotion ? nil : .linear(duration: 0.25), value: fraction)
            } else {
                TVProviderSetupPulse()
            }
        }
    }

    private func title(_ step: TVProviderSetupStep, status: TVProviderSetupStep.Status) -> String {
        if step == .connect, status == .active { return "Connecting" }
        if status == .unavailable { return "No TV Guide" }
        return step.title
    }

    private func symbol(_ status: TVProviderSetupStep.Status) -> String? {
        switch status {
        case .done: "checkmark"
        case .unavailable: "minus"
        case .active, .waiting: nil
        }
    }

    private func accessibilityValue(_ status: TVProviderSetupStep.Status) -> String {
        switch status {
        case .done: "Done"
        case .active: "In progress"
        case .waiting: "Waiting"
        case .unavailable: "Not available"
        }
    }

    // MARK: Details

    private var detailArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsDetails {
                ForEach(TVProviderSetupDetails.lines(progress), id: \.self) { Text($0) }
            } else if stage == .guide {
                Text("You can start watching now. The guide keeps loading in the background.")
            } else if stage == .ready, !guideReady {
                Text("This provider’s TV Guide isn’t available, so channels show without program names.")
            }
        }
        .font(.system(size: 25))
        .foregroundStyle(KyroTheme.textSecondary)
        .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
    }

    // MARK: Actions

    private var actionRow: some View {
        HStack(spacing: 20) {
            ForEach(actions, id: \.self) { action in
                Button(label(action)) { perform(action) }
                    .buttonStyle(TVKyroActionStyle(isPrimary: action == actions.first && action != .cancel))
                    .focused($focus, equals: action)
            }
        }
        .focusSection()
    }

    private func label(_ action: TVProviderSetupAction) -> String {
        switch action {
        case .start: "Start Watching"
        case .watchNow: "Watch Now"
        case .cancel: "Cancel"
        case .retry: "Try Again"
        case .manage: "Manage Providers"
        case .details: showsDetails ? "Hide Details" : "Details"
        }
    }

    private func perform(_ action: TVProviderSetupAction) {
        switch action {
        case .start: onClose()
        case .watchNow:
            service.continueSetupInBackground()
            onClose()
        case .cancel: service.cancelImport()
        case .retry: Task { await service.startSetup(providerID: progress.providerID) }
        case .manage: onManage()
        case .details: showsDetails.toggle()
        }
    }

    /// Back leaves once nothing would be lost. While channels are importing, Cancel is the way out.
    private func handleBack() {
        switch stage {
        case .ready: onClose()
        case .failed, .cancelled: onManage()
        case .guide, .saving: perform(.watchNow)
        case .connecting, .downloading, .importing, .categories: break
        }
    }
}

/// Record-level import numbers, shown only on request.
enum TVProviderSetupDetails {
    static func lines(_ progress: LiveTVImportProgress) -> [String] {
        let count = progress.count
        var lines: [String] = []
        if let total = count.total {
            lines.append("\(count.processed.formatted()) of \(total.formatted()) playlist records read")
        } else if count.processed > 0 {
            lines.append("\(count.processed.formatted()) playlist records read")
        }
        var skipped: [String] = []
        if count.duplicate > 0 { skipped.append("\(count.duplicate.formatted()) duplicate") }
        if count.malformed > 0 { skipped.append("\(count.malformed.formatted()) malformed") }
        if count.unsupported > 0 { skipped.append("\(count.unsupported.formatted()) unsupported") }
        if count.limited > 0 { skipped.append("\(count.limited.formatted()) over the channel limit") }
        if !skipped.isEmpty { lines.append("Not imported: " + skipped.joined(separator: ", ")) }
        if let message = progress.message { lines.append(message) }
        return lines.isEmpty ? ["No details yet."] : lines
    }
}

/// A running step without a measurable total. Static under Reduce Motion.
private struct TVProviderSetupPulse: View {
    @State private var isBright = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Capsule()
            .fill(KyroTheme.accent)
            .frame(height: 6)
            .opacity(reduceMotion || isBright ? 1 : 0.35)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { isBright = true }
            }
    }
}
#endif
