#if os(tvOS)
import Foundation

/// Where the viewer is in the channel overlay: one channel row and one moment in time, which may
/// lie in the past on a channel with catch-up. Moving never tunes or opens a replay. Free of
/// SwiftUI so its rules are unit-tested.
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
        if time < base { return Self.halfHour(before: time) }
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

    /// Right goes to the following programme, and always passes through now on the way back from
    /// the past.
    mutating func moveLater(in programs: [EPGProgram]) {
        let next = programs.filter { $0.start > time }.min { $0.start < $1.start }
        if time < openedAt, next.map({ $0.end > openedAt }) ?? true {
            time = openedAt
        } else if let next, next.start < openedAt.addingTimeInterval(Self.horizon) {
            time = next.start
        }
    }

    /// Left goes back one programme. It stops at the one on now unless the channel can replay
    /// earlier ones, and then at `earliest`, the oldest moment worth showing.
    mutating func moveEarlier(in programs: [EPGProgram], earliest: Date? = nil) {
        let start = selected(in: programs)?.start ?? time
        let previous = programs.filter { $0.start < start }.max { $0.start < $1.start }
        guard let previous, previous.end <= openedAt else {
            time = previous.map { max(openedAt, $0.start) } ?? min(time, openedAt)
            return
        }
        if time > openedAt {
            time = openedAt
        } else if let earliest, previous.start >= earliest {
            time = previous.start
        }
    }

    var isInPast: Bool { time < openedAt }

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
    case retry, pause, resume, skipBack, skipForward, returnToLive, startOver, earlier
    case guide, channelBrowser, alternateFeeds, previousChannel, mute, unmute, favorite, unfavorite, options
    var id: String { rawValue }

    static let skipBackSeconds: TimeInterval = 10
    static let skipForwardSeconds: TimeInterval = 30

    var title: String {
        switch self {
        case .retry: "Try Again"
        case .pause: "Pause"
        case .resume: "Resume"
        case .skipBack: "10 Seconds"
        case .skipForward: "30 Seconds"
        case .returnToLive: "Return to Live"
        case .startOver: "Start Over"
        case .earlier: "Earlier Programs"
        case .guide: "Guide"
        case .channelBrowser: "Channels"
        case .alternateFeeds: "Alternate Feeds"
        case .previousChannel: "Previous Channel"
        case .mute: "Mute"
        case .unmute: "Unmute"
        case .favorite: "Add to Favorites"
        case .unfavorite: "Remove Favorite"
        case .options: "Player Settings"
        }
    }

    var symbol: String {
        switch self {
        case .retry: "arrow.clockwise"
        case .pause: "pause.fill"
        case .resume: "play.fill"
        case .skipBack: "gobackward.10"
        case .skipForward: "goforward.30"
        case .returnToLive: "dot.radiowaves.left.and.right"
        case .startOver: "backward.end.fill"
        case .earlier: "clock.arrow.circlepath"
        case .guide: "rectangle.grid.1x2"
        case .channelBrowser: "list.bullet.rectangle"
        case .alternateFeeds: "arrow.triangle.branch"
        case .previousChannel: "arrow.uturn.backward"
        case .mute: "speaker.wave.2.fill"
        case .unmute: "speaker.slash.fill"
        case .favorite: "star"
        case .unfavorite: "star.fill"
        case .options: "slider.horizontal.3"
        }
    }

    /// Acts on what is playing, as opposed to opening something else.
    var isTransport: Bool {
        switch self {
        case .retry, .pause, .resume, .skipBack, .skipForward, .returnToLive, .startOver: true
        case .earlier, .guide, .channelBrowser, .alternateFeeds, .previousChannel, .mute, .unmute,
             .favorite, .unfavorite, .options: false
        }
    }

    /// Only actions that work right now. `isReplay` is whether the archive, not the live stream, is
    /// on screen; `canStartOver` and `hasCatchUp` come from the channel's own provider.
    /// `hasPrevious` is a distinct channel that last reached playing; `isMuted` picks Mute or Unmute,
    /// which is offered only while there is sound to silence (or the viewer has already muted).
    static func available(state: LiveTVPlaybackState, canRetry: Bool, isFavorite: Bool, hasPicture: Bool,
                          isReplay: Bool = false, canStartOver: Bool = false,
                          hasCatchUp: Bool = false, hasFeedBrowser: Bool = false,
                          hasPrevious: Bool = false, isMuted: Bool = false) -> [TVLivePlayerAction] {
        var actions: [TVLivePlayerAction] = []
        if state == .failed, canRetry { actions.append(.retry) }
        switch LiveTVTransportControl(state: state) {
        case .pause: actions.append(.pause)
        case .resume: actions.append(.resume)
        case nil: break
        }
        if isReplay {
            if hasPicture { actions += [.skipBack, .skipForward] }
            actions.append(.returnToLive)
        } else if canStartOver {
            actions.append(.startOver)
        }
        if hasCatchUp { actions.append(.earlier) }
        actions.append(.guide)
        if hasFeedBrowser {
            actions.append(.channelBrowser)
            if !isReplay { actions.append(.alternateFeeds) }
        }
        if hasPrevious { actions.append(.previousChannel) }
        if isMuted { actions.append(.unmute) } else if hasPicture { actions.append(.mute) }
        if !isReplay { actions.append(isFavorite ? .unfavorite : .favorite) }
        // Decoding and stream details are most useful when a channel fails.
        actions.append(.options)
        return actions
    }
}

/// What a channel can replay: whether it advertises catch-up Kyro can request, and how a listing
/// stands against the provider's retention and the panel's own per-programme flags.
struct TVReplayRules: Equatable {
    let support: LiveTVArchiveSupport?
    let panelZoneKnown: Bool
    /// The panel's `has_archive` per programme start, once its listings are loaded.
    var archived: [Int64: Bool] = [:]

    /// Catch-up the viewer can actually use. An M3U playlist that only describes catch-up, a panel
    /// without a known clock, or a channel without a stated window offers nothing.
    var isOffered: Bool {
        support?.isPlaybackImplemented == true && support?.retention != nil && panelZoneKnown
    }

    func earliest(now: Date) -> Date? {
        guard isOffered, let retention = support?.retention else { return nil }
        return now.addingTimeInterval(-retention)
    }

    func availability(_ program: EPGProgram, now: Date) -> LiveTVCatchupAvailability {
        .evaluate(start: program.start, end: program.end, now: now, support: support,
                  panelZoneKnown: panelZoneKnown, hasArchive: archived[Self.key(program.start)])
    }

    func entry(for program: EPGProgram, now: Date) -> LiveTVProgrammeTimeline.Entry {
        LiveTVProgrammeTimeline.Entry(
            id: program.id, title: program.title, subtitle: program.subtitle, summary: program.summary,
            start: program.start, end: program.end,
            phase: program.end <= now ? .past : (program.start <= now ? .current : .upcoming),
            availability: availability(program, now: now))
    }

    static func key(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970.rounded()) }
}
#endif
