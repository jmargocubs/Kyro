#if os(iOS) || KYRO_PODCAST_HOST_TESTS
import Foundation

// Build 146: one episode status presentation for every podcast list, and the
// New Releases filter. Both only read listening progress; the completion and
// resume rules are the existing ones in `PodcastProgress`.

enum PodcastEpisodeStatus: Equatable, Sendable {
    /// `listened` is a completion through playback in Kyro. Build 161 adds
    /// manual marks, which never count as listening.
    case new, unplayed, listened, markedPlayed, caughtUp
    /// `remaining` is nil when no duration is known.
    case inProgress(fraction: Double, remaining: Double?)

    /// `isNew` is `KyroPodcastPlaylists.isNew`: released since subscribing and
    /// never started.
    init(progress: PodcastProgress?, isNew: Bool) {
        guard let progress else {
            self = isNew ? .new : .unplayed
            return
        }
        if progress.played {
            self = .listened
        } else if progress.resumable > 0 {
            self = .inProgress(fraction: progress.fraction,
                               remaining: progress.duration > 0 ? max(0, progress.duration - progress.position) : nil)
        } else {
            self = .unplayed
        }
    }

    /// Build 161: from the listening ledger's resolved kind.
    init(kind: PodcastListeningKind, progress: PodcastProgress?) {
        switch kind {
        case .new: self = .new
        case .unplayed: self = .unplayed
        case .completed: self = .listened
        case .markedPlayed: self = .markedPlayed
        case .caughtUp: self = .caughtUp
        case .inProgress: self.init(progress: progress, isNew: false)
        }
    }
}

/// New Releases: the same release window as before (the newest episodes across
/// subscriptions), without the ones already listened to. Filtering happens
/// after the window is chosen, so finishing an episode never pulls older ones
/// in. Nothing is deleted.
enum PodcastNewReleases {
    static func eligible(_ window: [PodcastEntry], progress: [String: PodcastProgress],
                         done: (PodcastEntry) -> Bool = { _ in false }) -> [PodcastEntry] {
        window.filter { progress[$0.id]?.played != true && !done($0) }
    }
}

extension KyroPodcastLibrary {
    /// Build 161: caught-up and manually played episodes leave New Releases too.
    func newReleases() -> [PodcastEntry] {
        PodcastNewReleases.eligible(latest(), progress: progress, done: isDone)
    }
}
#endif

#if os(iOS)
import SwiftUI

/// NEW, a neutral unplayed ring, or a green Listened mark. Each differs by
/// shape and text, not only color. In-progress episodes show
/// `KyroPodcastStatusProgress` instead.
struct KyroPodcastStatusBadge: View {
    let entry: PodcastEntry
    @Environment(\.dynamicTypeSize) private var typeSize
    private let library = KyroPodcastLibrary.shared

    static let listenedColor = Color(red: 0.52, green: 0.75, blue: 0.60)

    var body: some View {
        switch Self.status(entry, library: library) {
        case .new:
            Text("NEW").font(.caption2.weight(.heavy)).foregroundStyle(.white)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(Capsule().fill(KyroModernStyle.crimson))
                .fixedSize()
                .accessibilityLabel("New episode")
        case .unplayed:
            Image(systemName: "circle").font(.caption2.weight(.semibold))
                .foregroundStyle(KyroModernStyle.tertiary)
                .accessibilityLabel("Unplayed")
        case .listened:
            HStack(spacing: 3) {
                Image(systemName: "checkmark.circle.fill")
                if !typeSize.isAccessibilitySize { Text("Listened").lineLimit(1) }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(Self.listenedColor)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Listened")
        case .markedPlayed:
            HStack(spacing: 3) {
                Image(systemName: "checkmark.circle")
                if !typeSize.isAccessibilitySize { Text("Played").lineLimit(1) }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(KyroModernStyle.secondary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Marked played")
        case .caughtUp:
            HStack(spacing: 3) {
                Image(systemName: "arrow.uturn.forward.circle")
                if !typeSize.isAccessibilitySize { Text("Caught Up").lineLimit(1) }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(KyroModernStyle.tertiary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Caught up")
        case .inProgress:
            EmptyView()
        }
    }

    @MainActor static func status(_ entry: PodcastEntry, library: KyroPodcastLibrary) -> PodcastEpisodeStatus {
        let progress = library.progress[entry.id]
        let kind = library.listeningKind(entry, isNew: KyroPodcastPlaylists.shared.isNew(entry, progress: progress))
        return PodcastEpisodeStatus(kind: kind, progress: progress)
    }
}

/// Progress bar and time left; draws nothing unless the episode is in progress.
struct KyroPodcastStatusProgress: View {
    let entry: PodcastEntry
    private let library = KyroPodcastLibrary.shared

    var body: some View {
        if case .inProgress(let fraction, let remaining) = KyroPodcastStatusBadge.status(entry, library: library) {
            let text = remaining.map { PodcastEpisodeText.length($0) + " left" } ?? "In progress"
            HStack(spacing: 8) {
                ProgressView(value: fraction).tint(KyroModernStyle.crimson)
                Text(text).font(.caption2.monospacedDigit()).foregroundStyle(KyroModernStyle.secondary).fixedSize()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("In progress, \(text)")
        }
    }
}
#endif
