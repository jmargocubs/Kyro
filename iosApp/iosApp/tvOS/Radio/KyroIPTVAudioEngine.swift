#if os(tvOS)
import AetherEngine
import Combine
import Foundation
import MediaPlayer
import OSLog

/// Plays IPTV music channels for Radio through Live TV's own engine pipeline.
///
/// Experimental 6 (SiriusXM, Music Choice and Stingray failed on Apple TV):
/// - The Build 140 audio-only load sent the channel's AAC/MP2/AC-3 audio to AVPlayer, which cannot
///   read a raw MPEG-TS connection, and that path reported playing at load without any audio. Music
///   channels now load exactly as Live TV loads them (`KyroIPTVAudioLoadPlan`), including the
///   viewer's Live TV buffering and decoding choices. The picture is decoded but never shown.
/// - "Playing" needs the engine's clock to move (`KyroIPTVAudioMotionCheck`). A load that says
///   playing while nothing advances is a failure: one Compatibility-decoding retry, then the
///   radio machine's own retry policy.
/// - Apple TV only: addresses go through `LiveTVTransportRouter`, the same direct-then-relay rule
///   Live TV uses.
///
/// It is a transport only. `KyroRadioPlayer` keeps the station, the playback machine, Now Playing
/// and playback exclusivity, so there is still one Radio session and one provider connection.
@MainActor
final class KyroIPTVAudioEngine {
    enum Event: Equatable {
        /// The playback clock advanced (stream consumed; not proof of audible output).
        case playing
        /// Loading, rebuffering or reconnecting inside the engine.
        case waiting
        /// The engine is paused or idle; do not count elapsed audio.
        case inactive
        /// The engine gave up (error, or a live stream that ended).
        case failed
        case providerUnavailable(String)
    }

    /// Called with the generation passed to `load`, so a late event from an earlier load is ignored.
    var onEvent: ((Event, Int) -> Void)?

    private var engine: AetherEngine?
    private var claim: AetherAudioSessionOwnership.Claim?
    private var cancellables: Set<AnyCancellable> = []
    private var loadTask: Task<Void, Never>?
    private var generation = 0
    private let router = LiveTVTransportRouter()
    private var loaded: (url: URL, channelID: String)?
    private var startedPlaying = false
    private var plan: KyroIPTVAudioLoadPlan?
    private var motion = KyroIPTVAudioMotionCheck()
    private var motionTask: Task<Void, Never>?
    private var attempt = 0
    private var nowPlayingInfo: [String: Any] = [:]
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.cubbiestream.kyro", category: "KyroRadio")

    /// The audio route's own Now Playing session, while that route plays. Nil on the FFmpeg route.
    var nowPlayingSession: MPNowPlayingSession? { engine?.audioNowPlayingSession }

    /// Stages Radio's metadata on the engine's per-item channel. Survives reloads; empty clears it.
    func setNowPlayingInfo(_ info: [String: Any]) {
        nowPlayingInfo = info
        engine?.setAudioNowPlayingInfo(info)
    }

    var holdsAudio: Bool {
        guard let engine else { return false }
        switch engine.state {
        case .idle, .ended: return false
        default: return true
        }
    }

    func load(_ url: URL, channelID: String, generation: Int) {
        stop(releaseAudioSession: false)
        self.generation = generation
        loaded = (url, channelID)
        startedPlaying = false
        plan = KyroIPTVAudioLoadPlan(url: url)
        router.tuneBegan()
        start(generation: generation)
    }

    private func start(generation: Int) {
        guard let loaded, let plan else { return }
        attempt &+= 1
        let token = attempt
        cancelMotionCheck()
        let engine: AetherEngine
        do { engine = try requireEngine() } catch {
            logger.error("iptv audio engine unavailable")
            onEvent?(.failed, generation)
            return
        }
        let route: LiveTVStreamRoute = plan.route == .hls ? .hls : .transportStream
        // Live TV's own options (`AetherLiveTVEngine.load`), with the viewer's Live TV buffering and
        // decoding choices. Never `audioOnly`: see `KyroIPTVAudioLoadPlan`.
        var options = LoadOptions(isLive: true, liveJoinProfile: .fastZap, nativeRemoteHLS: route == .hls)
        TVLivePlaybackOptions.load().apply(to: &options)
        if plan.pipeline == .liveTVSoftware { options.preferredDecodePath = .software }
        options.suppressDisplayCriteria = plan.suppressDisplayCriteria
        logger.info("iptv audio load route=\(plan.route.rawValue, privacy: .public) pipeline=\(plan.pipeline.rawValue, privacy: .public) generation=\(generation)")
        KyroLifecycleJournal.record("radio", "iptv_load", "route=\(plan.route.rawValue) pipeline=\(plan.pipeline.rawValue)")
        let router = router
        loadTask = Task { [weak self] in
            let address = await router.address(for: loaded.url, route: route, channelID: loaded.channelID)
            guard !Task.isCancelled, self?.generation == generation, self?.attempt == token else { return }
            do {
                _ = try await engine.load(url: address, options: options)
            } catch is CancellationError {
                return
            } catch {
                guard let self else { return }
                self.handleFailure(generation: generation, token: token)
                return
            }
            guard let self, self.generation == generation, self.attempt == token else { return }
            // Codec label and track count only: never the address.
            self.logger.info("iptv audio decoder=\(engine.activeAudioDecoder ?? "none", privacy: .public) tracks=\(engine.audioTracks.count)")
        }
    }

    private func handleFailure(generation: Int, token: Int) {
        guard self.generation == generation, attempt == token, let engine else { return }
        cancelMotionCheck()
        let kind = engine.errorInfo?.kind.rawValue
        let code = engine.errorInfo?.underlyingCode
        let failure = LiveTVPlaybackFailure.classifyEngine(kind: kind, code: code)
        let detail = LiveTVPlaybackFailure.diagnosticDetail(kind: kind, code: code)
        if [.authentication, .rateLimited, .refused].contains(failure) {
            attempt &+= 1
            onEvent?(.providerUnavailable(failure.message), generation)
        } else if !startedPlaying, router.takesOtherTransport(after: failure, detail: detail) {
            KyroLifecycleJournal.record("radio", "iptv_transport_fallback", "")
            reload(generation: generation)
        } else if !retryCompatibility(generation: generation) {
            attempt &+= 1 // A phase error and load() throwing can describe the same failure.
            onEvent?(.failed, generation)
        }
    }

    /// One alternate pipeline (Compatibility decoding), never a second live connection. The radio
    /// machine still owns the station, retry policy and overall tune deadline.
    func retryCompatibility(generation: Int) -> Bool {
        guard self.generation == generation, !startedPlaying, loaded != nil,
              let fallback = plan?.fallback else { return false }
        plan = fallback
        KyroLifecycleJournal.record("radio", "iptv_compatibility_fallback", "pipeline=\(fallback.pipeline.rawValue)")
        reload(generation: generation)
        return true
    }

    private func reload(generation: Int) {
        loadTask?.cancel()
        cancelMotionCheck()
        engine?.stop(finalTeardown: true)
        start(generation: generation)
    }

    // MARK: Audio motion

    /// The engine says playing; Radio says so only once the clock has moved.
    private func beginMotionCheck(generation: Int) {
        guard motionTask == nil, let engine else { return }
        let token = attempt
        motion.begin(clock: Self.clock(engine), at: Self.uptime)
        motionTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self, self.generation == generation, self.attempt == token,
                      let engine = self.engine else { return }
                switch self.motion.sample(clock: Self.clock(engine), at: Self.uptime) {
                case .waiting:
                    continue
                case .clockAdvancing:
                    self.motionTask = nil
                    self.confirmPlaying(generation: generation)
                    return
                case .stalled:
                    self.motionTask = nil
                    KyroLifecycleJournal.record("radio", "iptv_no_audio_motion",
                                                "pipeline=\(self.plan?.pipeline.rawValue ?? "none")")
                    self.handleFailure(generation: generation, token: token)
                    return
                }
            }
        }
    }

    private func cancelMotionCheck() {
        motionTask?.cancel()
        motionTask = nil
    }

    private func confirmPlaying(generation: Int) {
        guard self.generation == generation, let loaded else { return }
        if !startedPlaying {
            startedPlaying = true
            router.playbackStarted(channelID: loaded.channelID)
            KyroLifecycleJournal.record("radio", "iptv_clock_advancing", "pipeline=\(plan?.pipeline.rawValue ?? "none")")
        }
        onEvent?(.playing, generation)
    }

    private static func clock(_ engine: AetherEngine) -> Double? {
        switch engine.playbackPhase {
        case .idle, .loading, .error: nil
        default: engine.currentTime
        }
    }

    private static var uptime: Double { ProcessInfo.processInfo.systemUptime }

    /// Ends the session. Radio decides whether the shared audio session may be released.
    func stop(releaseAudioSession: Bool) {
        // No Radio generation is negative, so nothing published after a stop is mistaken for the
        // next load's.
        generation = -1
        attempt &+= 1
        loaded = nil
        plan = nil
        loadTask?.cancel()
        loadTask = nil
        cancelMotionCheck()
        guard let engine else { return }
        engine.deactivatesAudioSessionOnStop = releaseAudioSession
            && (claim.map { AetherAudioSessionOwnership.canReleaseSharedSession(excluding: $0) } ?? false)
        engine.stop(finalTeardown: true)
    }

    private func requireEngine() throws -> AetherEngine {
        if let engine { return engine }
        let engine = try AetherEngine()
        engine.logTag = "radio-iptv"
        if !nowPlayingInfo.isEmpty { engine.setAudioNowPlayingInfo(nowPlayingInfo) }
        self.engine = engine
        claim = AetherAudioSessionOwnership.Claim(engine: engine)
        engine.$playbackPhase
            .sink { [weak self] phase in self?.publish(phase) }
            .store(in: &cancellables)
        return engine
    }

    private func publish(_ phase: PlaybackPhase) {
        let event: Event = switch phase {
        case .playing: .playing
        case .loading, .rebuffering, .seeking, .stalled: .waiting
        case .error, .ended: .failed
        case .idle, .paused: .inactive
        }
        // AVPlayer may fail after load() returns. Read the completed engine transition off the
        // publisher stack, and use the same generation-gated fallback as a thrown load error.
        if event == .failed {
            let generation = generation
            let token = attempt
            Task { [weak self] in self?.handleFailure(generation: generation, token: token) }
            return
        }
        if event == .playing {
            if startedPlaying {
                onEvent?(.playing, generation)
            } else {
                // Not yet: Radio keeps saying Connecting until the clock moves.
                beginMotionCheck(generation: generation)
            }
            return
        }
        if !startedPlaying, event == .inactive { return }
        onEvent?(event, generation)
    }
}
#endif
