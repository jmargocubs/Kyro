#if os(tvOS)
import AetherEngine
import Combine
import Foundation
import MediaPlayer
import OSLog

/// Plays IPTV music channels for Radio with AetherEngine, audio only. Adapted from the iPhone's
/// Build 140 engine (kyro/ios a0bca123):
///
/// - Prefer audio-only. On this engine pin the native audio host can reopen a raw IPTV transport
///   stream unsuccessfully. A sequential compatibility attempt uses Live TV's demux path instead.
/// - Apple TV only: addresses go through `LiveTVTransportRouter`, the same direct-then-relay rule
///   Live TV uses, because App Transport Security refuses plain HTTP inside the engine.
/// - No Volume Leveling: the tvOS engine pin (`c74ec2f2`) has no `AudioShaping`.
/// - No song recognition or Music Choice screen text: not offered on Apple TV.
///
/// It is a transport only. `KyroRadioPlayer` keeps the station, the playback machine, Now Playing
/// and playback exclusivity, so there is still one Radio session.
@MainActor
final class KyroIPTVAudioEngine {
    enum Event: Equatable {
        /// Audio is moving.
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
    private var compatibility = false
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
        compatibility = false
        router.tuneBegan()
        start(generation: generation)
    }

    private func start(generation: Int) {
        guard let loaded else { return }
        attempt &+= 1
        let token = attempt
        let engine: AetherEngine
        do { engine = try requireEngine() } catch {
            logger.error("iptv audio engine unavailable")
            onEvent?(.failed, generation)
            return
        }
        let plan = KyroIPTVAudioLoadPlan(url: loaded.url)
        let route: LiveTVStreamRoute = plan.route == .hls ? .hls : .transportStream
        var options = compatibility
            ? LoadOptions(isLive: true, liveJoinProfile: .fastZap, nativeRemoteHLS: route == .hls)
            : LoadOptions(isLive: plan.isLive, audioOnly: plan.audioOnly, autoplay: true,
                          preferredDecodePath: plan.softwareDecode ? .software : .automatic)
        options.suppressDisplayCriteria = true
        logger.info("iptv audio load route=\(plan.route.rawValue, privacy: .public) generation=\(generation)")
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

    /// One alternate pipeline, never a second live connection. The radio machine still owns the
    /// station, retry policy and overall tune deadline.
    func retryCompatibility(generation: Int) -> Bool {
        guard self.generation == generation, !startedPlaying, !compatibility, loaded != nil else { return false }
        compatibility = true
        KyroLifecycleJournal.record("radio", "iptv_compatibility_fallback", "")
        reload(generation: generation)
        return true
    }

    private func reload(generation: Int) {
        loadTask?.cancel()
        engine?.stop(finalTeardown: true)
        start(generation: generation)
    }

    /// Ends the session. Radio decides whether the shared audio session may be released.
    func stop(releaseAudioSession: Bool) {
        // No Radio generation is negative, so nothing published after a stop is mistaken for the
        // next load's.
        generation = -1
        attempt &+= 1
        loaded = nil
        loadTask?.cancel()
        loadTask = nil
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
        if event == .playing, !startedPlaying, let loaded {
            startedPlaying = true
            router.playbackStarted(channelID: loaded.channelID)
        }
        // AVPlayer may fail after load() returns. Read the completed engine transition off the
        // publisher stack, and use the same generation-gated fallback as a thrown load error.
        if event == .failed {
            let generation = generation
            let token = attempt
            Task { [weak self] in self?.handleFailure(generation: generation, token: token) }
            return
        }
        onEvent?(event, generation)
    }
}
#endif
