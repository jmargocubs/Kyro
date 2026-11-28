#if os(iOS)
import AVFoundation
import UIKit
import MediaPlayer
import Nuke
import Observation

/// Only progress consumers (expanded transport and cassette tape) read this.
@MainActor @Observable
final class PodcastPlaybackClock {
    var position = 0.0
    var duration = 0.0
    var seeking = false
    var fraction: Double { PodcastProgress(position: position, duration: duration, played: false).fraction }
}

@MainActor @Observable
final class KyroPodcastPlayer {
    static let shared = KyroPodcastPlayer()
    enum State: Equatable { case idle, loading, playing, paused, failed }

    private(set) var hasSession = false
    private(set) var current: PodcastEntry?
    private(set) var state: State = .idle
    private(set) var isAdvancing = false
    private(set) var sleep: PodcastSleep = .off
    var isShowingNowPlaying = false
    @ObservationIgnored let clock = PodcastPlaybackClock()
    private var library: KyroPodcastLibrary { .shared }
    @ObservationIgnored private lazy var engine: AVPlayer = {
        let player = AVPlayer()
        player.allowsExternalPlayback = true
        player.automaticallyWaitsToMinimizeStalling = true
        return player
    }()
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var transportObservation: NSKeyValueObservation?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var sessionObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var sleepTask: Task<Void, Never>?
    @ObservationIgnored private var artworkTask: Task<Void, Never>?
    @ObservationIgnored private var artwork: MPMediaItemArtwork?
    @ObservationIgnored private var commands: [(MPRemoteCommand, Any)] = []
    @ObservationIgnored private var claim: AetherAudioSessionOwnership.Claim?
    @ObservationIgnored private var systemMedia = false
    @ObservationIgnored private var wantsPlayback = false
    @ObservationIgnored private var didReachEnd = false
    @ObservationIgnored private var resumeAfterInterruption = false
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var seekGeneration = UUID()
    @ObservationIgnored private var lastSavedPosition = 0.0
    @ObservationIgnored private var initialPosition = 0.0
    @ObservationIgnored private var hasReadyItem = false
    @ObservationIgnored private var didStartListening = false
    @ObservationIgnored private var startedAutomatically = false
    @ObservationIgnored private var automaticFailures = 0
    static let maxAutomaticFailures = 3

    /// Build 143: device evidence for Background and Lock Screen reports. One
    /// line per transition (never per tick) in the existing lifecycle journal.
    private func journal(_ event: String, _ detail: String = "") {
        let session = AVAudioSession.sharedInstance()
        let category = session.category.rawValue.replacingOccurrences(of: "AVAudioSessionCategory", with: "")
        let owner = systemMedia && SharedNowPlayingArbiter.shared.isCurrentClaimant(self) ? "owner" : (systemMedia ? "suspended" : "unbound")
        let info = MPNowPlayingInfoCenter.default().nowPlayingInfo == nil ? "none" : "set"
        KyroLifecycleJournal.record("podcast", event,
            "\(detail) state=\(state) wants=\(wantsPlayback) category=\(category) media=\(owner) info=\(info) queue=\(library.queue.entries.count)")
    }

    private init() {
        claim = AetherAudioSessionOwnership.Claim { [weak self] in self?.wantsPlayback == true }
        KyroPlaybackExclusivity.shared.register(self, source: .podcast) { [weak self] in self?.yieldPlayback() }
        observeAudioSession()
    }

    /// `automatic` is set for Up Next and autoplay starts; only those recover
    /// from a failed episode by moving on.
    func play(_ entry: PodcastEntry, automatic: Bool = false) {
        startedAutomatically = automatic
        if !automatic { automaticFailures = 0 }
        if current?.id == entry.id, engine.currentItem != nil, state != .failed, !didReachEnd {
            resume()
            return
        }
        save(publish: true)
        disposeItem()
        let available = KyroPodcastDownloads.shared.localURL(for: entry)
        guard let url = available ?? PodcastAddress.url(entry.episode.media.absoluteString) else { return }
        generation = UUID()
        let expected = generation
        current = entry
        hasSession = true
        didReachEnd = false
        hasReadyItem = false
        didStartListening = false
        initialPosition = library.resumePosition(for: entry.id)
        lastSavedPosition = initialPosition
        clock.duration = entry.episode.duration ?? 0
        clock.position = PodcastProgress.clamped(initialPosition, duration: clock.duration)
        clock.seeking = false
        library.removeFromQueue(entry.id)
        let item = AVPlayerItem(url: url)
        item.audioTimePitchAlgorithm = .timeDomain
        engine.replaceCurrentItem(with: item)
        transportObservation = engine.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in
                guard let self, self.generation == expected else { return }
                let advancing = self.wantsPlayback && self.engine.timeControlStatus == .playing
                if advancing, !self.didStartListening, let current = self.current {
                    self.didStartListening = true
                    self.library.recordStart(current)
                }
                if self.isAdvancing != advancing {
                    self.isAdvancing = advancing
                    self.publishSystemMedia()
                }
            }
        }
        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor in self?.itemStatusChanged(expected) }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
            object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard self?.generation == expected else { return }
                    self?.ended()
                }
            }
        timeObserver = engine.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main) { [weak self] value in
                MainActor.assumeIsolated {
                    guard self?.generation == expected else { return }
                    self?.tick(value.seconds)
                }
            }
        if sleep == .off { setSleep(library.preferences.sleepMinutes) }
        journal("play", available == nil ? "source=stream" : "source=download")
        resume()
        loadArtwork(entry, expected: expected)
    }

    func toggle() { wantsPlayback ? pause() : resume() }

    func resume() {
        guard let current else { return }
        if state == .failed || didReachEnd { play(current); return }
        hasSession = true
        wantsPlayback = true
        KyroPlaybackExclusivity.shared.begin(self, source: .podcast)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio)
            try session.setActive(true)
        } catch {
            wantsPlayback = false
            state = .failed
            journal("session_failed", (error as NSError).domain + ":\((error as NSError).code)")
            return
        }
        bindSystemMedia()
        state = hasReadyItem ? .playing : .loading
        if hasReadyItem, !clock.seeking { engine.playImmediately(atRate: Float(effectiveSpeed)) }
        publishSystemMedia()
    }

    func pause() {
        guard current != nil, state != .failed else { return }
        wantsPlayback = false
        engine.pause()
        isAdvancing = false
        state = .paused
        save(publish: true)
        publishSystemMedia()
    }

    func stop() {
        guard current != nil else { return }
        pause()
        generation = UUID()
        disposeItem()
        setSleep(0)
        current = nil
        wantsPlayback = false
        state = .idle
        hasSession = false
        isShowingNowPlaying = false
        unbindSystemMedia()
        if let claim, AetherAudioSessionOwnership.canReleaseSharedSession(excluding: claim) {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    func seek(_ seconds: Double) {
        guard hasReadyItem, clock.duration > 0, !didReachEnd else { return }
        seekReady(seconds)
    }

    func skip(_ interval: Double) { seek(clock.position + interval) }

    // MARK: Build 144 per-show playback

    private var showPreferences: PodcastShowPreferences {
        current.map { KyroPodcastAutomation.shared.preferences(for: $0.episode.showID) } ?? .init()
    }
    /// A show's own speed and skip intervals win over the global defaults.
    var effectiveSpeed: Double { showPreferences.speed ?? library.preferences.speed }
    var effectiveBack: Int { showPreferences.back ?? library.preferences.back }
    var effectiveForward: Int { showPreferences.forward ?? library.preferences.forward }

    /// Re-applies speed and skip intervals after a show setting changes.
    func applyShowPreferences() {
        if wantsPlayback, hasReadyItem, !clock.seeking { engine.rate = Float(effectiveSpeed) }
        if systemMedia, SharedNowPlayingArbiter.shared.isCurrentClaimant(self) {
            updateSkipIntervals()
            publishSystemMedia()
        }
    }

    func updatePreferences(_ preferences: PodcastPreferences) {
        let oldSpeed = effectiveSpeed
        let old = library.preferences
        library.updatePreferences(preferences)
        guard old != library.preferences else { return }
        if wantsPlayback, hasReadyItem, !clock.seeking, oldSpeed != effectiveSpeed {
            engine.rate = Float(effectiveSpeed)
        }
        if systemMedia, SharedNowPlayingArbiter.shared.isCurrentClaimant(self) {
            updateSkipIntervals()
            publishSystemMedia()
        }
    }

    func setSleep(_ minutes: Int) {
        sleepTask?.cancel()
        sleep = PodcastSleep.make(minutes)
        guard case .deadline(let deadline) = sleep else { return }
        sleepTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            guard !Task.isCancelled, self?.sleep == .deadline(deadline) else { return }
            self?.expireSleep()
        }
    }

    private func expireSleep() { setSleep(0); pause() }

    private func yieldPlayback() {
        guard hasSession else { return }
        journal("yield")
        pause()
        resumeAfterInterruption = false
        hasSession = false
        isShowingNowPlaying = false
        setSleep(0)
        unbindSystemMedia()
    }

    private func itemStatusChanged(_ expected: UUID) {
        guard generation == expected, let item = engine.currentItem else { return }
        switch item.status {
        case .readyToPlay:
            guard !hasReadyItem else { return }
            hasReadyItem = true
            automaticFailures = 0
            updateDuration(item.duration.seconds)
            if initialPosition > 0 {
                seekReady(initialPosition)
            } else if wantsPlayback {
                state = .playing
                engine.playImmediately(atRate: Float(effectiveSpeed))
            }
            publishSystemMedia()
        case .failed:
            wantsPlayback = false
            state = .failed
            journal("item_failed", item.error.map { ($0 as NSError).domain + ":\(($0 as NSError).code)" } ?? "")
            // Bounded recovery: an episode Up Next or autoplay started moves on,
            // at most three times in a row. A tapped episode just shows its error.
            if startedAutomatically, hasSession, let current, automaticFailures < Self.maxAutomaticFailures {
                automaticFailures += 1
                KyroPodcastAutomation.shared.noteAutoplayed(current.id)
                if advance(after: current, reason: "recover") { return }
            }
            publishSystemMedia()
        default: break
        }
    }

    private func seekReady(_ seconds: Double) {
        let expected = generation
        let seeking = UUID()
        seekGeneration = seeking
        clock.seeking = true
        let target = PodcastProgress.clamped(seconds, duration: clock.duration)
        clock.position = target
        let time = CMTime(seconds: target, preferredTimescale: 600)
        let tolerance = CMTime(seconds: 0.20, preferredTimescale: 600)
        engine.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == expected, self.seekGeneration == seeking else { return }
                self.clock.seeking = false
                let actual = self.engine.currentTime().seconds
                if actual.isFinite { self.clock.position = PodcastProgress.clamped(actual, duration: self.clock.duration) }
                if self.wantsPlayback {
                    self.state = .playing
                    self.engine.playImmediately(atRate: Float(self.effectiveSpeed))
                }
                self.save(publish: true)
                self.publishSystemMedia()
            }
        }
    }

    private func tick(_ time: Double) {
        guard hasReadyItem, !clock.seeking, !didReachEnd else { return }
        updateDuration(engine.currentItem?.duration.seconds ?? 0)
        guard time.isFinite else { return }
        let position = PodcastProgress.clamped(time, duration: clock.duration)
        if clock.position != position { clock.position = position }
        if wantsPlayback && abs(clock.position - lastSavedPosition) >= 15 { save(publish: false) }
        if sleep.shouldPause(at: Date()) { expireSleep() }
    }

    private func updateDuration(_ duration: Double) {
        if duration.isFinite, duration > 0, clock.duration != duration { clock.duration = duration }
    }

    private func save(publish: Bool) {
        guard let current, hasReadyItem, !clock.seeking else { return }
        library.checkpoint(current, position: clock.position, duration: clock.duration, played: didReachEnd, publish: publish)
        lastSavedPosition = clock.position
    }

    private func ended() {
        guard let current, hasSession else { return }
        didReachEnd = true
        wantsPlayback = false
        state = .paused
        isAdvancing = false
        clock.seeking = false
        if clock.duration > 0 { clock.position = clock.duration }
        save(publish: true)
        if library.preferences.removeCompleted { KyroPodcastDownloads.shared.remove(current) }
        // Never offered again by autoplay this session, played or not.
        KyroPodcastAutomation.shared.noteAutoplayed(current.id)
        if sleep.shouldPause(at: Date(), ended: true) { setSleep(0); journal("ended", "sleep") }
        else if advance(after: current, reason: "ended") { return }
        else { journal("ended", "stop") }
        publishSystemMedia()
    }

    /// Build 144: Up Next first, then the autoplay policy. Uses cached feeds
    /// only; never fetches while advancing. Returns false when nothing is eligible.
    private func advance(after current: PodcastEntry, reason: String) -> Bool {
        if let next = library.nextInQueue() {
            journal(reason, "queue")
            play(next, automatic: true)
            return true
        }
        if let choice = KyroPodcastAutoplayController.next(after: current) {
            KyroPodcastAutomation.shared.noteAutoplayed(choice.entry.id)
            journal(reason, "autoplay=\(choice.reason.rawValue)")
            play(choice.entry, automatic: true)
            return true
        }
        return false
    }

    private func disposeItem() {
        artworkTask?.cancel()
        artwork = nil
        isAdvancing = false
        transportObservation = nil
        statusObservation = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        if let timeObserver { engine.removeTimeObserver(timeObserver) }
        timeObserver = nil
        engine.pause()
        engine.replaceCurrentItem(with: nil)
    }

    private func observeAudioSession() {
        let center = NotificationCenter.default
        sessionObservers = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                MainActor.assumeIsolated {
                    guard let self, self.hasSession else { return }
                    self.journal("interruption", type == AVAudioSession.InterruptionType.began.rawValue ? "began" : "ended options=\(options)")
                    if type == AVAudioSession.InterruptionType.began.rawValue {
                        self.resumeAfterInterruption = self.wantsPlayback
                        self.pause()
                    } else {
                        let pending = self.resumeAfterInterruption
                        self.resumeAfterInterruption = false
                        if pending, AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume) { self.resume() }
                    }
                }
            },
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
                let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                MainActor.assumeIsolated {
                    if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue, self?.hasSession == true {
                        self?.journal("route_lost")
                        self?.pause()
                    }
                }
            },
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.hasSession else { return }
                    self.journal("app_background", "advancing=\(self.isAdvancing)")
                }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.hasSession else { return }
                    self.journal("app_foreground", "advancing=\(self.isAdvancing)")
                }
            }
        ]
    }

    private func bindSystemMedia() {
        if !systemMedia || !SharedNowPlayingArbiter.shared.isCurrentClaimant(self) {
            SharedNowPlayingArbiter.shared.claim(self, suspend: { [weak self] in
                    self?.clearCommands()
                    self?.journal("media_suspended")
                },
                restore: { [weak self] in
                    self?.registerCommands()
                    self?.publishSystemMedia()
                    self?.journal("media_restored")
                })
            journal("media_claimed")
            systemMedia = true
        }
        registerCommands()
    }

    private func unbindSystemMedia() {
        guard systemMedia else { return }
        journal("media_released")
        systemMedia = false
        clearCommands()
        SharedNowPlayingArbiter.shared.releaseSharedCenters(self)
    }

    private func registerCommands() {
        guard systemMedia, commands.isEmpty, SharedNowPlayingArbiter.shared.isCurrentClaimant(self) else { return }
        let center = MPRemoteCommandCenter.shared()
        func add(_ command: MPRemoteCommand, action: @escaping @MainActor (KyroPodcastPlayer, Double?) -> Void) {
            command.isEnabled = true
            let name = Self.commandName(command)
            let token = command.addTarget { [weak self] event in
                let position = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime
                Task { @MainActor in
                    guard let self, self.hasSession, SharedNowPlayingArbiter.shared.isCurrentClaimant(self) else {
                        KyroLifecycleJournal.record("podcast", "remote_ignored", name)
                        return
                    }
                    self.journal("remote", name)
                    action(self, position)
                }
                return .success
            }
            commands.append((command, token))
        }
        add(center.playCommand) { player, _ in player.resume() }
        add(center.pauseCommand) { player, _ in player.pause() }
        add(center.togglePlayPauseCommand) { player, _ in player.toggle() }
        add(center.stopCommand) { player, _ in player.stop() }
        add(center.skipBackwardCommand) { player, _ in player.skip(-Double(player.effectiveBack)) }
        add(center.skipForwardCommand) { player, _ in player.skip(Double(player.effectiveForward)) }
        add(center.changePlaybackPositionCommand) { player, position in
            if let position { player.seek(position) }
        }
        // Headphone and car buttons send next/previous track. A podcast has no
        // track list, so they skip by the configured intervals, as the skip
        // buttons do. The Lock Screen keeps showing the skip buttons.
        add(center.nextTrackCommand) { player, _ in player.skip(Double(player.effectiveForward)) }
        add(center.previousTrackCommand) { player, _ in player.skip(-Double(player.effectiveBack)) }
        updateSkipIntervals()
    }

    private func clearCommands() {
        for (command, token) in commands { command.removeTarget(token) }
        commands = []
        // The shared arbiter does not disable previous track; never leave it
        // enabled without a target for the next owner.
        MPRemoteCommandCenter.shared().previousTrackCommand.isEnabled = false
    }

    private static func commandName(_ command: MPRemoteCommand) -> String {
        let center = MPRemoteCommandCenter.shared()
        switch command {
        case center.playCommand: return "play"
        case center.pauseCommand: return "pause"
        case center.togglePlayPauseCommand: return "toggle"
        case center.stopCommand: return "stop"
        case center.skipForwardCommand: return "skip_forward"
        case center.skipBackwardCommand: return "skip_back"
        case center.changePlaybackPositionCommand: return "scrub"
        case center.nextTrackCommand: return "next_track"
        case center.previousTrackCommand: return "previous_track"
        default: return "other"
        }
    }

    private func updateSkipIntervals() {
        let center = MPRemoteCommandCenter.shared()
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: effectiveBack)]
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: effectiveForward)]
    }

    private func publishSystemMedia() {
        guard systemMedia, SharedNowPlayingArbiter.shared.isCurrentClaimant(self), let current else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: current.episode.title,
            MPMediaItemPropertyArtist: current.showTitle,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: clock.position,
            MPNowPlayingInfoPropertyPlaybackRate: isAdvancing && !clock.seeking ? effectiveSpeed : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: effectiveSpeed,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue
        ]
        if clock.duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = clock.duration }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func loadArtwork(_ entry: PodcastEntry, expected: UUID) {
        guard let url = entry.artwork else { return }
        artworkTask = Task { [weak self] in
            guard let request = PosterImageCache.displayRequest(url: url, pointSize: CGSize(width: 250, height: 250), scale: 2),
                  let image = try? await ImagePipeline.shared.image(for: request),
                  let self, !Task.isCancelled, generation == expected else { return }
            artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            publishSystemMedia()
        }
    }
}
#endif
