#if os(tvOS)
import Foundation

/// Where the viewer is in the channel overlay: one channel row and one moment in time. Moving
/// never tunes. Free of SwiftUI so its rules are unit-tested.
struct TVChannelSurf: Equatable {
    static let visibleRows = 5
    /// Hours of listings the overlay can reach.
    static let horizon: TimeInterval = 6 * 60 * 60
    /// The span on screen at once.
    static let window: TimeInterval = 150 * 60
    private static let slot: TimeInterval = 30 * 60

    let channelCount: Int
    private(set) var row: Int
    private(set) var time: Date
    let openedAt: Date

    init(channelCount: Int, row: Int, now: Date) {
        self.channelCount = channelCount
        self.row = min(max(row, 0), max(channelCount - 1, 0))
        time = now
        openedAt = now
    }

    /// Rows to draw, keeping the selected one near the middle.
    var rows: Range<Int> {
        let count = min(Self.visibleRows, channelCount)
        let first = min(max(row - Self.visibleRows / 2, 0), channelCount - count)
        return first..<(first + count)
    }

    /// The visible window starts on a half hour and slides only when the selection leaves it.
    var windowStart: Date {
        let base = Self.halfHour(before: openedAt)
        let overshoot = time.timeIntervalSince(base) - (Self.window - Self.slot)
        guard overshoot > 0 else { return base }
        return base.addingTimeInterval((overshoot / Self.slot).rounded(.up) * Self.slot)
    }

    var windowEnd: Date { windowStart.addingTimeInterval(Self.window) }

    /// Up and Down change the channel and return to what is on now, so a row always opens on
    /// something Select can start.
    mutating func moveRow(by offset: Int) {
        let next = min(max(row + offset, 0), max(channelCount - 1, 0))
        guard next != row else { return }
        row = next
        time = openedAt
    }

    /// Right goes to the start of the following programme.
    mutating func moveLater(in programs: [EPGProgram]) {
        guard let next = programs.filter({ $0.start > time }).min(by: { $0.start < $1.start }),
              next.start < openedAt.addingTimeInterval(Self.horizon) else { return }
        time = next.start
    }

    /// Left goes back one programme and stops at the one on now.
    mutating func moveEarlier(in programs: [EPGProgram]) {
        guard time > openedAt else { return }
        let start = selected(in: programs)?.start ?? time
        let previous = programs.filter { $0.start < start }.max { $0.start < $1.start }
        time = max(openedAt, previous?.start ?? openedAt)
    }

    func selected(in programs: [EPGProgram]) -> EPGProgram? {
        programs.first { $0.start <= time && time < $0.end }
    }

    static func halfHour(before date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate:
                (date.timeIntervalSinceReferenceDate / slot).rounded(.down) * slot)
    }
}

/// What is drawn over the live picture.
enum TVLivePlayerLayer: Equatable {
    /// Only the picture.
    case none
    /// The channel name and programme, shown briefly after tuning. It never takes a Back press.
    case banner
    /// Playback actions, opened with Select.
    case controls
    /// The channel guide, opened with Up or Down.
    case guide

    /// Back closes whatever the viewer opened before it stops the channel.
    var closesOnBack: Bool { self == .controls || self == .guide }
}

enum TVLivePlayerAction: String, CaseIterable, Identifiable {
    case retry, pause, resume, guide, favorite, unfavorite, options
    var id: String { rawValue }

    var title: String {
        switch self {
        case .retry: "Try Again"
        case .pause: "Pause"
        case .resume: "Resume"
        case .guide: "Channels"
        case .favorite: "Add to Favorites"
        case .unfavorite: "Remove Favorite"
        case .options: "Audio and Subtitles"
        }
    }

    var symbol: String {
        switch self {
        case .retry: "arrow.clockwise"
        case .pause: "pause.fill"
        case .resume: "play.fill"
        case .guide: "list.bullet"
        case .favorite: "star"
        case .unfavorite: "star.fill"
        case .options: "captions.bubble"
        }
    }

    /// Only actions that work right now.
    static func available(state: LiveTVPlaybackState, canRetry: Bool, isFavorite: Bool,
                          hasOptions: Bool) -> [TVLivePlayerAction] {
        var actions: [TVLivePlayerAction] = []
        if state == .failed, canRetry { actions.append(.retry) }
        switch LiveTVTransportControl(state: state) {
        case .pause: actions.append(.pause)
        case .resume: actions.append(.resume)
        case nil: break
        }
        actions.append(.guide)
        actions.append(isFavorite ? .unfavorite : .favorite)
        if hasOptions { actions.append(.options) }
        return actions
    }
}
#endif
