#if os(tvOS)
import Foundation
import Observation
import SwiftUI

/// One manual provider refresh at a time, with immediate in-page feedback. It never uses the
/// full-screen onboarding presentation, so playback and navigation are not interrupted, and its
/// state lives outside the view so it stays coherent when the user leaves and returns.
@MainActor
@Observable
final class TVProviderRefreshCoordinator {
    static let shared = TVProviderRefreshCoordinator()

    enum Phase: Equatable {
        case idle
        case running(providerID: UUID)
        case finished(providerID: UUID, succeeded: Bool, message: String)
    }

    private(set) var phase: Phase = .idle
    private var work: Task<Void, Never>?

    var isRunning: Bool { if case .running = phase { true } else { false } }
    func isRunning(providerID: UUID) -> Bool { phase == .running(providerID: providerID) }

    /// Starts exactly one refresh and returns immediately. False when another one is running, so
    /// the caller can say so instead of silently doing nothing.
    @discardableResult
    func refresh(providerID: UUID, service: LiveTVService) -> Bool {
        guard work == nil, service.canRefreshLive(providerID: providerID) else { return false }
        phase = .running(providerID: providerID)
        work = Task { [weak self] in
            await service.refresh(providerID: providerID, presentation: .compact)
            let progress = service.importProgress.flatMap { $0.providerID == providerID ? $0 : nil }
            if progress?.isOnboarding == false { service.clearFinishedImport() }
            guard let self else { return }
            self.work = nil
            let succeeded = progress?.stage == .ready
            let count = service.providers.first(where: { $0.id == providerID })?.channelCount ?? 0
            self.phase = .finished(
                providerID: providerID, succeeded: succeeded,
                message: succeeded ? "Updated. \(count.formatted()) channels."
                    : progress?.message ?? "The provider could not be refreshed.")
        }
        return true
    }

    /// Lets tests await the refresh that `refresh` started.
    func waitForCompletion() async { await work?.value }
}

/// What a running import is doing, in one line.
enum TVProviderActivity {
    static func text(_ progress: LiveTVImportProgress) -> String {
        switch progress.stage {
        case .connecting: "Connecting"
        case .downloading: "Downloading channels"
        case .importing:
            progress.count.fraction.map { "Adding channels, \(Int(($0 * 100).rounded(.down)))%" } ?? "Adding channels"
        case .categories: "Organizing categories"
        case .guide: "Getting the TV Guide"
        case .saving, .ready, .failed, .cancelled: "Finishing"
        }
    }
}

/// The status line under each connected provider.
enum TVProviderSummary {
    static func line(for provider: LiveTVProvider, now: Date = .now) -> String {
        var parts = [provider.kind == .xtream ? "Xtream Codes" : "M3U playlist",
                     "\(provider.channelCount.formatted()) channels"]
        if let refreshed = provider.lastRefreshed {
            parts.append("Updated \(refreshed.formatted(.relative(presentation: .named)))")
        }
        return parts.joined(separator: " · ")
    }
}

/// One-line, non-focusable refresh indicator for the Live TV page during a background refresh.
struct TVCompactLiveRefreshLine: View {
    let progress: LiveTVImportProgress

    var body: some View {
        HStack(spacing: 14) {
            ProgressView().scaleEffect(0.7)
            Text("\(progress.providerName) · \(TVProviderActivity.text(progress))")
                .font(.system(size: 23, weight: .semibold).monospacedDigit())
        }
        .foregroundStyle(KyroTheme.textSecondary)
        .accessibilityIdentifier("liveTV.compactRefresh")
    }
}
#endif
