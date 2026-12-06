#if os(tvOS)
import AetherEngine
import Combine
import Foundation
import MediaPlayer
import OSLog

/// Plays IPTV music channels for Radio with AetherEngine, audio only. Adapted from the iPhone's
/// Build 140 engine (kyro/ios a0bca123):
///
/// - The channel's own address is read by FFmpeg (`LoadOptions.isLive`, so a dropped connection is
///   reconnected inside the engine). Only audio is decoded, at the source's codec and bitrate.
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
        router.tuneBegan()
        start(generation: generation)
    }

    private func start(generation: Int) {
        guard let loaded else { return }
        let engine: AetherEngine
        do { engine = try requireEngine() } catch {
            logger.error("iptv audio engine unavailable")
            onEvent?(.failed, generation)
            return
        }
        let plan = KyroIPTVAudioLoadPlan(url: loaded.url)
        let route: LiveTVStreamRoute = plan.route == .hls ? .hls : .transportStream
        let options = LoadOptions(isLive: plan.isLive, audioOnly: plan.audioOnly, autoplay: true,
                                  preferredDecodePath: plan.softwareDecode ? .software : .automatic)
        logger.info("iptv audio load route=\(plan.route.rawValue, privacy: .public) generation=\(generation)")
        let router = router
        loadTask = Task { [weak self] in
            let address = await router.address(for: loaded.url, route: route, channelID: loaded.channelID)
            guard !Task.isCancelled, self?.generation == generation else { return }
            do {
                _ = try await engine.load(url: address, options: options)
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.generation == generation else { return }
                let failure = LiveTVPlaybackFailure.classifyEngine(kind: engine.errorInfo?.kind.rawValue,
                                                                   code: engine.errorInfo?.underlyingCode)
                let detail = LiveTVPlaybackFailure.diagnosticDetail(kind: engine.errorInfo?.kind.rawValue,
                                                                    code: engine.errorInfo?.underlyingCode)
                if !self.startedPlaying, router.takesOtherTransport(after: failure, detail: detail) {
                    KyroLifecycleJournal.record("radio", "iptv_transport_fallback", "")
                    self.engine?.stop(finalTeardown: true)
                    self.start(generation: generation)
                    return
                }
                self.logger.error("iptv audio load failed: \(engine.errorInfo?.kind.rawValue ?? "unknown", privacy: .public)")
                self.onEvent?(.failed, generation)
                return
            }
            guard let self, self.generation == generation else { return }
            // Codec label and track count only: never the address.
            self.logger.info("iptv audio decoder=\(engine.activeAudioDecoder ?? "none", privacy: .public) tracks=\(engine.audioTracks.count)")
        }
    }

    /// Ends the session. Radio decides whether the shared audio session may be released.
    func stop(releaseAudioSession: Bool) {
        // No Radio generation is negative, so nothing published after a stop is mistaken for the
        // next load's.
        generation = -1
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
        // A start that fails before any audio may still earn the other transport; the load's own
        // error path decides. If nothing follows, Radio's startup timeout ends it.
        if event == .failed, !startedPlaying, router.canTakeOtherTransport { return }
        onEvent?(event, generation)
    }
}
#endif
