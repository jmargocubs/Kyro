import Foundation

/// Build 165: where playback is relative to the programme and to live, and what the player may
/// offer. Pure: the overlay and the programme panel draw this, they do not decide it.
///
/// Live-only: no seek bar thumb, no skip buttons, no "behind live". The programme bar shows how far
/// the broadcast has got, which is not a position the viewer can move.
/// Archive: the bar is the viewer's position inside the programme, skip and scrub are offered, and
/// Return to Live is always available.
struct LiveTVPlaybackPosition: Equatable, Sendable {
    enum Mode: Equatable, Sendable {
        case live
        case catchup
        case startOver
    }

    let mode: Mode
    /// Seconds into the programme the picture shows.
    let programmeOffset: TimeInterval
    let programmeDuration: TimeInterval
    /// Furthest point the viewer may move to: the programme's end for catch-up, the broadcast's
    /// current point for Start Over, the same for live.
    let reachableOffset: TimeInterval
    /// Seconds behind the live broadcast; nil for live and for catch-up of a finished programme.
    let behindLive: TimeInterval?

    var isSeekable: Bool { mode != .live }
    var progress: Double { programmeDuration > 0 ? min(1, max(0, programmeOffset / programmeDuration)) : 0 }
    /// Share of the programme that has been broadcast, for the Start Over bar's live marker.
    var reachableProgress: Double { programmeDuration > 0 ? min(1, max(0, reachableOffset / programmeDuration)) : 0 }

    /// Live: the broadcast's point in the current programme.
    static func live(programmeStart: Date, programmeEnd: Date, now: Date) -> Self {
        let duration = max(0, programmeEnd.timeIntervalSince(programmeStart))
        let offset = min(max(0, now.timeIntervalSince(programmeStart)), duration)
        return Self(mode: .live, programmeOffset: offset, programmeDuration: duration,
                    reachableOffset: offset, behindLive: nil)
    }

    /// Archive: the engine's position in `request`, at `now`.
    static func archive(_ request: LiveTVArchiveRequest, enginePosition: TimeInterval?, now: Date) -> Self {
        let duration = max(0, request.programmeEnd.timeIntervalSince(request.programmeStart))
        let broadcast = min(max(0, now.timeIntervalSince(request.programmeStart)), duration)
        let offset = min(request.programmeOffset(enginePosition: enginePosition ?? 0), duration)
        let isLiveProgramme = now < request.programmeEnd
        return Self(mode: request.kind == .startOver ? .startOver : .catchup,
                    programmeOffset: offset, programmeDuration: duration,
                    reachableOffset: isLiveProgramme ? broadcast : duration,
                    behindLive: isLiveProgramme ? max(0, broadcast - offset) : nil)
    }

    /// Where a skip of `delta` seconds lands, kept inside what can be reached. A Start Over skip
    /// forward stops 30 s short of the broadcast so it never asks the archive for the future.
    func skipTarget(by delta: TimeInterval) -> TimeInterval {
        clampedTarget(programmeOffset + delta)
    }

    func clampedTarget(_ target: TimeInterval) -> TimeInterval {
        let limit = mode == .startOver ? max(0, reachableOffset - 30) : max(0, reachableOffset - 5)
        return min(max(0, target), limit)
    }

    /// "12:30 behind live", "1:02:09 behind live".
    var behindLiveText: String? {
        guard let behindLive, behindLive >= 30 else { return nil }
        return "\(LiveTVNowPlayingInfo.clock(behindLive)) behind live"
    }
}

/// What ends an archive session.
enum LiveTVArchiveEndAction: Equatable, Sendable {
    /// Catch-up or Start Over played out: continue on the live stream, never leave a frozen frame.
    case returnToLive
    static func resolve(_ request: LiveTVArchiveRequest) -> Self { .returnToLive }
}

/// Build 166: a player surface that opens over a channel (full screen from the watch screen, the
/// cover re-presented by a Picture in Picture restore) asks the session to play it. Live, that is
/// a no-op for the playing channel. From the archive it was a retune to live, which dropped the
/// programme and position the viewer was watching. The archive now stays unless it is stopped.
enum LiveTVArchiveContinuity {
    static func keepsArchive(presentedChannelID: String, activeChannelID: String?,
                             activeArchive: LiveTVArchiveRequest?, state: LiveTVPlaybackState) -> Bool {
        guard let activeArchive, activeChannelID == presentedChannelID,
              activeArchive.channelID == presentedChannelID else { return false }
        return state != .stopped
    }
}

// MARK: Service orchestration

extension LiveTVService {
    /// Catch-up for a finished programme, or Start Over for the one on now, on the channel that is
    /// playing. False when the entry cannot be played or the provider cannot be addressed.
    @discardableResult
    func playFromArchive(_ entry: LiveTVProgrammeTimeline.Entry, on channel: LiveTVChannel) -> Bool {
        guard entry.isPlayable, entry.phase != .upcoming, let streamID = channel.streamID else { return false }
        let request = LiveTVArchiveRequest(kind: entry.phase == .current ? .startOver : .catchup,
                                           channelID: channel.id, streamID: streamID, programmeID: entry.id,
                                           programmeTitle: entry.title, programmeStart: entry.start,
                                           programmeEnd: entry.end)
        return startArchive(request, on: channel)
    }

    @discardableResult
    func startArchive(_ request: LiveTVArchiveRequest, on channel: LiveTVChannel) -> Bool {
        bindArchiveEvents()
        guard let url = archive.begin(request, channel: channel) else {
            KyroLifecycleJournal.record("livetv", "archive_unaddressable", "kind=\(request.kind.rawValue)")
            return false
        }
        if presentation.activeChannel?.id != channel.id { presentation.playerChannelChanged(to: channel) }
        playerSession.playArchive(channel, url: url, request: request)
        return true
    }

    /// Back to the live stream of the channel playing from its archive. One session throughout:
    /// the archive connection closes before the live one opens.
    func returnToLive() {
        guard playerSession.activeArchive != nil, let channel = playerSession.playbackChannel else { return }
        archive.endAttempt()
        KyroLifecycleJournal.record("livetv", "archive_return_to_live", "")
        playerSession.play(channel)
    }

    /// Moves inside the archive programme. Inside what the engine holds it seeks; anywhere else
    /// (before the request's start, or ahead of what has arrived) it re-requests from that minute.
    func seekArchive(toProgrammeOffset target: TimeInterval, now: Date = .now) async {
        guard let request = playerSession.activeArchive, let channel = playerSession.playbackChannel else { return }
        let position = LiveTVPlaybackPosition.archive(request, enginePosition: playerSession.playbackPosition, now: now)
        let clamped = position.clampedTarget(target)
        if let engineTarget = request.enginePosition(forProgrammeOffset: clamped),
           await playerSession.seekArchive(toEnginePosition: engineTarget) {
            // Build 166: shows on a device run whether the panel's archive answers seeks in place.
            KyroLifecycleJournal.record("livetv", "archive_seek_engine", "offset_min=\(Int(clamped / 60))")
            return
        }
        // The viewer may have moved on while the engine answered.
        guard playerSession.activeArchive == request else { return }
        KyroLifecycleJournal.record("livetv", "archive_seek_rerequest", "offset_min=\(Int(clamped / 60))")
        startArchive(request.shifted(toProgrammeOffset: clamped), on: channel)
    }

    func skipArchive(by delta: TimeInterval) async {
        guard let request = playerSession.activeArchive else { return }
        let position = LiveTVPlaybackPosition.archive(request, enginePosition: playerSession.playbackPosition, now: .now)
        await seekArchive(toProgrammeOffset: position.skipTarget(by: delta))
    }

    /// Wires the controller's archive callbacks to verification once.
    private func bindArchiveEvents() {
        let controller = playerSession.controller
        guard controller.onArchiveEvent == nil else { return }
        controller.onArchiveEvent = { [weak self] event in
            guard let self else { return }
            switch event {
            case .started(let request):
                self.archive.attemptStarted(request, channel: self.playerSession.playbackChannel)
            case .ended(let request):
                KyroLifecycleJournal.record("livetv", "archive_ended", "kind=\(request.kind.rawValue)")
                switch LiveTVArchiveEndAction.resolve(request) {
                case .returnToLive: self.returnToLive()
                }
            }
        }
        controller.onArchiveStartFailure = { [weak self] request, failure in
            guard let self, let url = self.archive.attemptFailedBeforeStart(request, channel: self.playerSession.playbackChannel) else {
                return false
            }
            KyroLifecycleJournal.record("livetv", "archive_fallback_format", "after=\(failure)")
            self.playerSession.restartArchive(url: url)
            return true
        }
    }
}
