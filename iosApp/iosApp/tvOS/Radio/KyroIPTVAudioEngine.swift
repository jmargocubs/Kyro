#if os(tvOS)
import AetherEngine
import AVFoundation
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
    private var startup: StartupTrace?
    private var startupMetricsTask: Task<Void, Never>?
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

    func load(_ url: URL, channelID: String, collection: KyroMusicCollection, generation: Int) {
        stop(releaseAudioSession: false)
        self.generation = generation
        loaded = (url, channelID)
        startedPlaying = false
        plan = KyroIPTVAudioLoadPlan(url: url)
        if AppEdition.current == .marqueeTV {
            startup = StartupTrace(collection: collection, tuneStarted: Self.uptime)
        }
        router.tuneBegan()
        start(generation: generation)
    }

    private func start(generation: Int) {
        guard let loaded, let plan else { return }
        attempt &+= 1
        let token = attempt
        startupMetricsTask?.cancel()
        startup?.beginAttempt(token, at: Self.uptime)
        recordStartup("route_lookup_started")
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
            self?.recordStartup("engine_load_requested")
            do {
                _ = try await engine.load(url: address, options: options)
            } catch is CancellationError {
                return
            } catch {
                guard let self else { return }
                if self.generation == generation, self.attempt == token {
                    self.recordStartup("engine_load_failed")
                }
                self.handleFailure(generation: generation, token: token)
                return
            }
            guard let self, self.generation == generation, self.attempt == token else { return }
            self.recordStartup("engine_load_returned")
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
            recordStartup("provider_rejected")
            attempt &+= 1
            onEvent?(.providerUnavailable(failure.message), generation)
        } else if !startedPlaying, router.takesOtherTransport(after: failure, detail: detail) {
            recordStartup("transport_fallback")
            KyroLifecycleJournal.record("radio", "iptv_transport_fallback", "")
            reload(generation: generation)
        } else if !retryCompatibility(generation: generation) {
            recordStartup("attempt_ended")
            attempt &+= 1 // A phase error and load() throwing can describe the same failure.
            onEvent?(.failed, generation)
        }
    }

    /// One alternate pipeline (Compatibility decoding), never a second live connection. The radio
    /// machine still owns the station, retry policy and overall tune deadline.
    func retryCompatibility(generation: Int) -> Bool {
        guard self.generation == generation, !startedPlaying, loaded != nil,
              let fallback = plan?.fallback else { return false }
        recordStartup("compatibility_fallback")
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
                    self.recordStartup("clock_stalled")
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
            recordStartup("clock_advancing")
            startupMetricsTask?.cancel()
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
        startup = nil
        startupMetricsTask?.cancel()
        startupMetricsTask = nil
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
        if AppEdition.current == .marqueeTV {
            engine.$startupProgress
                .sink { [weak self] in self?.recordCheckpoint($0) }
                .store(in: &cancellables)
            engine.$isBuffering.removeDuplicates()
                .sink { [weak self] isBuffering in
                    guard self?.startup?.engineGeneration != nil else { return }
                    self?.recordStartup(isBuffering ? "buffering_entered" : "buffering_left")
                }
                .store(in: &cancellables)
            engine.$activeAudioDecoder
                .sink { [weak self] decoder in
                    // Aether publishes a route/decoder label, not a decoder construction callback.
                    if decoder != nil { self?.recordAudioObservation("audio_decoder_reported") }
                }
                .store(in: &cancellables)
            engine.$audioTracks
                .sink { [weak self] tracks in
                    if !tracks.isEmpty { self?.recordAudioObservation("audio_tracks_detected") }
                }
                .store(in: &cancellables)
            engine.$currentAVPlayerItem
                .sink { [weak self] in self?.observeStartupRequests($0) }
                .store(in: &cancellables)
        }
        return engine
    }

    private struct StartupTrace {
        let collection: KyroMusicCollection
        let tuneStarted: Double
        var attemptStarted = 0.0
        var attempt = 0
        var engineGeneration: UInt64?
        var audioObservations: Set<String> = []

        mutating func beginAttempt(_ token: Int, at time: Double) {
            attempt = token
            attemptStarted = time
            engineGeneration = nil
            audioObservations.removeAll()
        }
    }

    private func recordCheckpoint(_ progress: StartupProgress?) {
        guard let progress, startup?.attempt == attempt, !startedPlaying else { return }
        if progress.checkpoint == .dispatched { startup?.engineGeneration = progress.generation }
        guard startup?.engineGeneration == progress.generation else { return }
        let checkpoint: String = switch progress.checkpoint {
        case .dispatched: "engine_dispatched"
        case .sourceOpened: "source_open_first_bytes" // May include redirects/proxy; not first audio bytes.
        case .containerOpened: "container_opened"
        case .streamsProbed: "streams_probed"
        case .displayPrepared: "display_prepared"
        case .routed: "route_selected"
        case .sessionConstructed: "session_constructed"
        case .ready: "session_ready"
        case .presenting: "engine_presenting" // Some routes skip directly here; never an audibility signal.
        @unknown default: "unknown_checkpoint"
        }
        recordStartup(checkpoint)
    }

    private func recordAudioObservation(_ event: String) {
        guard startup?.engineGeneration != nil,
              startup?.audioObservations.insert(event).inserted == true else { return }
        recordStartup(event)
    }

    /// Passive observation of the item that is already playing. Some paths never yield these
    /// metrics. Only a typed audio rendition counts; muxed/video segments and maps do not.
    private func observeStartupRequests(_ item: AVPlayerItem?) {
        startupMetricsTask?.cancel()
        guard let item, startup?.engineGeneration != nil, !startedPlaying else { return }
        let token = attempt
        let metrics = item.metrics(forType: AVMetricHLSPlaylistRequestEvent.self)
            .chronologicalMerge(with: item.metrics(forType: AVMetricHLSMediaSegmentRequestEvent.self))
        startupMetricsTask = Task { [weak self] in
            do {
                for try await (event, _) in metrics {
                    guard let self, !Task.isCancelled, self.attempt == token, !self.startedPlaying else { return }
                    if let playlist = event as? AVMetricHLSPlaylistRequestEvent {
                        self.recordStartupRequest(playlist.mediaResourceRequestEvent, event: "first_playlist_response")
                    } else if let segment = event as? AVMetricHLSMediaSegmentRequestEvent,
                              !segment.isMapSegment, segment.mediaType == .audio {
                        self.recordStartupRequest(segment.mediaResourceRequestEvent, event: "first_audio_segment_response")
                    }
                }
            } catch {
                // Metrics are optional, never a playback signal.
            }
        }
    }

    private func recordStartupRequest(_ resource: AVMetricMediaResourceRequestEvent?, event: String) {
        guard let resource, resource.errorEvent == nil,
              let host = resource.url?.host?.lowercased(),
              startup?.audioObservations.insert(event).inserted == true else { return }
        let link = ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host) ? "local" : "remote"
        let responseMS = milliseconds(from: resource.requestStartTime, to: resource.responseStartTime)
        let transaction = resource.networkTransactionMetrics?.transactionMetrics.last
        let connectMS = milliseconds(from: transaction?.connectStartDate, to: transaction?.connectEndDate)
        recordStartup(event, requestTiming: "link=\(link) response_ms=\(responseMS) connect_ms=\(connectMS)")
    }

    private func milliseconds(from start: Date?, to end: Date?) -> String {
        guard let start, let end else { return "na" }
        let elapsed = end.timeIntervalSince(start) * 1000
        guard elapsed.isFinite, elapsed >= 0, elapsed < Double(Int.max) else { return "na" }
        return String(Int(elapsed))
    }

    private func recordStartup(_ stage: String, requestTiming: String = "") {
        guard let startup, startup.attempt == attempt,
              (!startedPlaying || stage == "engine_load_returned") else { return }
        let time = Self.uptime
        let tuneMS = Int((time - startup.tuneStarted) * 1000)
        let attemptMS = Int((time - startup.attemptStarted) * 1000)
        let fields = "stage=\(stage) family=\(startup.collection.rawValue) generation=\(generation) "
            + "attempt=\(attempt) tune_ms=\(tuneMS) attempt_ms=\(attemptMS)"
        let line = requestTiming.isEmpty ? fields : fields + " " + requestTiming
        KyroLifecycleJournal.record("radio", "iptv_startup", line)
        logger.info("iptv_startup \(line, privacy: .public)")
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
