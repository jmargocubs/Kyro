#if os(iOS)
import AetherEngine
import Combine
import Foundation
import MediaPlayer
import OSLog

/// Build 140: plays IPTV music channels for Radio with AetherEngine, the
/// reader Live TV already uses for the same channels, instead of AVPlayer.
///
/// Before Build 140, Radio rewrote an Xtream `.ts` address to the provider's
/// `.m3u8` variant and played it with AVPlayer, holding only an 8-second
/// forward buffer. That is a different stream from the one Live TV and other
/// IPTV apps read, and a buffer shorter than a typical 10-second live segment.
/// Here the original address is read by FFmpeg (`LoadOptions.isLive`, so a
/// dropped connection is reconnected inside the engine and never reads as
/// the end of the stream), and only its audio is decoded, at the source's
/// own codec and bitrate, into `AVSampleBufferAudioRenderer`. No video is
/// decoded and nothing is transcoded.
///
/// It is a transport only. `KyroRadioPlayer` keeps the station, the
/// playback machine, Lock Screen controls and playback exclusivity, so there
/// is still one Radio session. `.software` keeps the engine on its FFmpeg
/// audio host, which has no Now Playing session of its own and so never
/// competes with Radio's.
///
/// Build 155: Radio's Volume Leveling reaches this path as the engine's own
/// `AudioShaping` compressor (libavfilter `acompressor`, then `alimiter` at
/// -1 dBFS), passed in the load options. The engine has no equalizer, so
/// IPTV music gets leveling only. A live channel without a DVR window can't
/// be rebuilt in place, so a change applies when the channel next connects.
///
/// The engine's `metadata` is a container snapshot read once at open; it
/// never updates while a live channel plays, so Radio doesn't show it as the
/// current song. Whether it held a title is logged for diagnosis only.
///
/// Build 156 investigation (AetherEngine f470d8dc, FFmpegBuild 3.12.1, and
/// upstream through 1afe480f): the audio-only host frees every packet that
/// isn't the selected audio stream (so ID3 timed-metadata streams in MPEG-TS
/// are dropped), never reads FFmpeg's metadata-update event flags, and reads
/// HTTP through its own URLSession I/O without asking for ICY metadata. No
/// public API carries a mid-stream title change, and the decoded-audio tap is
/// read-only. Live song changes and an IPTV equalizer both need engine
/// changes; see docs/kyro-radio-iptv-metadata-and-eq.md. The journal line below
/// records, per music source, whether the open-time snapshot held a title
/// and whether that title would pass Radio's song rules.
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

    /// Called with the generation passed to `load`, so a late event from an
    /// earlier load is ignored by the caller.
    var onEvent: ((Event, Int) -> Void)?

    private var engine: AetherEngine?
    private var claim: AetherAudioSessionOwnership.Claim?
    private var cancellables: Set<AnyCancellable> = []
    private var loadTask: Task<Void, Never>?
    private var generation = 0
    /// The leveling the connected session was loaded with.
    private(set) var levelingLoaded = false
    private var levelingRequested = false

    /// A gentle music leveler: 3:1 above -24 dBFS, +6 dB makeup, slow release.
    static let leveling = AudioShaping(compressor: .init(thresholdDB: -24, ratio: 3, makeupGainDB: 6,
                                                         attackMilliseconds: 20, releaseMilliseconds: 600, kneeDB: 6))

    /// The engine reports the session's audio is being shaped.
    var levelingApplied: Bool { engine?.audioShapingState == .applied }

    /// Build 162: Radio's latest system metadata, staged on every engine this wrapper creates.
    private var nowPlayingInfo: [String: Any] = [:]

    /// The audio AVPlayer route's own Now Playing session, while that route plays. iOS shows this
    /// session instead of the shared centers, so Radio's commands and metadata must target it.
    /// Nil on the FFmpeg audio route, which has no session.
    var nowPlayingSession: MPNowPlayingSession? { engine?.audioNowPlayingSession }

    /// Stages Radio's metadata on the engine's per-item channel (`setAudioNowPlayingInfo`). The
    /// session merges it with the player's own rate and state. Survives reloads; empty clears it.
    func setNowPlayingInfo(_ info: [String: Any]) {
        nowPlayingInfo = info
        engine?.setAudioNowPlayingInfo(info)
    }
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.cubbiestream.kyro", category: "KyroRadio")

    var holdsAudio: Bool {
        guard let engine else { return false }
        switch engine.state {
        case .idle, .ended: return false
        default: return true
        }
    }

    func load(_ url: URL, generation: Int, leveling: Bool = false, stationName: String = "", source: String = "iptv") {
        stop(releaseAudioSession: false)
        self.generation = generation
        levelingRequested = leveling
        levelingLoaded = leveling
        let engine: AetherEngine
        do { engine = try requireEngine() } catch {
            logger.error("iptv audio engine unavailable")
            onEvent?(.failed, generation)
            return
        }
        let plan = KyroIPTVAudioLoadPlan(url: url)
        let options = LoadOptions(isLive: plan.isLive, audioOnly: plan.audioOnly, autoplay: true,
                                  audioShaping: leveling ? Self.leveling : AudioShaping(),
                                  preferredDecodePath: plan.softwareDecode ? .software : .automatic)
        logger.info("iptv audio load route=\(plan.route.rawValue, privacy: .public) generation=\(generation)")
        loadTask = Task { [weak self] in
            guard !Task.isCancelled, self?.generation == generation else { return }
            do {
                _ = try await engine.load(url: url, options: options)
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.generation == generation else { return }
                self.logger.error("iptv audio load failed: \(engine.errorInfo?.kind.rawValue ?? "unknown", privacy: .public)")
                self.onEvent?(.failed, generation)
                return
            }
            guard let self, self.generation == generation else { return }
            // Codec label and track count only: never the address.
            self.logger.info("iptv audio decoder=\(engine.activeAudioDecoder ?? "none", privacy: .public) tracks=\(engine.audioTracks.count) selected=\(engine.activeAudioTrackIndex ?? -1) leveling=\(leveling)")
            // Build 155: a one-time container snapshot; never shown as the current song.
            let snapshot = engine.metadata
            self.logger.info("iptv metadata snapshot title=\(snapshot?.title != nil) artist=\(snapshot?.artist != nil) album=\(snapshot?.album != nil)")
            // Build 156: presence and validity only, never the values or the address.
            let songLike = KyroRadioTrackParser.timed(title: snapshot?.title, artist: snapshot?.artist,
                                                      album: snapshot?.album, stationName: stationName) != nil
            KyroLifecycleJournal.record("radio", "iptv_metadata",
                "source=\(source) title=\(snapshot?.title != nil ? 1 : 0) artist=\(snapshot?.artist != nil ? 1 : 0) songLike=\(songLike ? 1 : 0) updates=none")
        }
    }

    /// Build 159: the engine's read-only decoded-audio tap on the playing
    /// session, for opt-in song recognition. nil when no audio is delivered.
    /// Never a second connection: it reads the same session's decoded audio.
    func installSongTap() -> AsyncStream<AudioTapBuffer>? {
        guard let engine, holdsAudio else { return nil }
        let stream = engine.installAudioTap()
        guard engine.audioTapHasDeliverySource else {
            KyroLifecycleJournal.record("radio", "recognition_tap", "route=\(engine.videoRoute) delivery=0")
            return nil
        }
        KyroLifecycleJournal.record("radio", "recognition_tap", "route=\(engine.videoRoute) delivery=1")
        return stream
    }

    func removeSongTap() { engine?.removeAudioTap() }

    func installMetadataVideoTap() -> AsyncStream<MetadataVideoFrame>? {
        guard holdsAudio else { return nil }
        return engine?.installMetadataVideoTap()
    }
    func removeMetadataVideoTap() { engine?.removeMetadataVideoTap() }

    /// Stores leveling for the next connection. A live channel has no
    /// position to rebuild at, so the running session keeps what it has.
    func requestLeveling(_ on: Bool) {
        guard on != levelingRequested else { return }
        levelingRequested = on
        engine?.setAudioShaping(on ? Self.leveling : AudioShaping())
    }

    /// Ends the session. Radio decides whether the shared audio session may be
    /// released (`KyroRadioPlayer.releaseAudioSessionIfIdle`).
    func stop(releaseAudioSession: Bool) {
        // No Radio generation is negative, so nothing published after a stop
        // can be mistaken for the next load's.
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
        let event: Event? = switch phase {
        case .playing: .playing
        case .loading, .rebuffering, .seeking, .stalled: .waiting
        case .error, .ended: .failed
        case .idle, .paused: .inactive
        }
        guard let event else { return }
        onEvent?(event, generation)
    }
}
#endif
