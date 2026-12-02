#if os(iOS)
import AVFoundation
import MediaPlayer
import Nuke
import Observation
import OSLog
import UIKit

/// The app's one radio player. AVPlayer plays MP3, AAC and HLS radio
/// streams; `KyroRadioPlaybackMachine` decides every transition.
///
/// - Audio session: `.playback`, not mixed, active only while radio holds
///   audio, and released only when no other Silo engine is holding audio
///   (`AetherAudioSessionOwnership`).
/// - Lock Screen and Control Center: through `SharedNowPlayingArbiter`, with
///   Play, Pause, Play/Pause and Stop only. A live stream has no seek bar.
/// - Song and artist come from the stream's own ICY metadata when it sends any.
/// - Build 155: also HLS timed metadata (ID3 title, artist, album) and, for
///   IPTV music channels, a guide entry that names one song. Album artwork
///   from `KyroRadioArtworkLookup` when a song matches confidently. Every
///   song is cleared when the station changes, the connection is rebuilt,
///   playback pauses, or the metadata goes stale.
/// - Build 155: Radio audio effects (`KyroRadioAudioEffects`): the
///   equalizer tap on Internet Radio, engine leveling on IPTV music.
@MainActor @Observable
final class KyroRadioPlayer {
    static let shared = KyroRadioPlayer()

    /// Not observed (Build 130): it is written on every transport event, even
    /// no-op ones. Views read the fields below, which `status` publishes only
    /// when they change.
    @ObservationIgnored private(set) var machine = KyroRadioPlaybackMachine()
    /// The observed copy of `machine`'s station and state.
    @ObservationIgnored let status = KyroRadioPlaybackStatus()
    /// Song and artist from the stream, when it sends them. Only the radio
    /// bar and Now Playing read it.
    private(set) var track: KyroRadioTrack?
    /// Build 155: album artwork for `track`, only after a confident match.
    private(set) var trackArtwork: URL?
    var isShowingNowPlaying = false

    var station: KyroRadioStation? { status.station }
    var state: KyroRadioPlaybackState { status.state }
    /// A station is loaded (playing, paused or failed): the mini player shows.
    /// Changes only when a session starts or ends.
    var hasSession: Bool { status.hasSession }
    /// Radio is fetching or playing audio.
    var isActive: Bool { status.isActive }
    var isPlaying: Bool { status.state == .playing }

    @ObservationIgnored private let library: KyroRadioLibrary
    @ObservationIgnored private let client: KyroRadioBrowserClient
    @ObservationIgnored private var player: AVPlayer?
    @ObservationIgnored private var metadataOutput: AVPlayerItemMetadataOutput?
    @ObservationIgnored private var metadataDelegate: MetadataDelegate?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var itemNotifications: [NSObjectProtocol] = []
    @ObservationIgnored private var sessionNotifications: [NSObjectProtocol] = []
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var detailsTask: Task<Void, Never>?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var startupTimeout: Task<Void, Never>?
    @ObservationIgnored private var artworkTask: Task<Void, Never>?
    /// Build 140: IPTV music channels play through AetherEngine (see
    /// `KyroIPTVAudioEngine`); Radio Browser stations keep AVPlayer. Built on
    /// the first IPTV station only.
    @ObservationIgnored private var iptvEngine: KyroIPTVAudioEngine?
    /// Armed when a playing IPTV stream starts waiting; fires a reconnect if
    /// the engine hasn't recovered on its own.
    @ObservationIgnored private var stallWatchdog: Task<Void, Never>?
    @ObservationIgnored private var artwork: MPMediaItemArtwork?
    @ObservationIgnored private var commandTargets: [(MPRemoteCommand, Any)] = []
    @ObservationIgnored private var commandBinding = UUID()
    @ObservationIgnored private var isBoundToSystemMedia = false
    /// Build 162: the command center Radio's targets are on: the shared one, or the IPTV engine
    /// session's own. Republishing moves them when the route changes.
    @ObservationIgnored private weak var boundCommandCenter: MPRemoteCommandCenter?
    @ObservationIgnored private var waitingForIPTVAudio = false
    /// Tells Silo's other engines whether radio holds the shared audio session.
    @ObservationIgnored private var audioClaim: AetherAudioSessionOwnership.Claim?
    // Build 155: song metadata and audio effects.
    @ObservationIgnored private var trackEntryID: UUID?
    @ObservationIgnored private var trackArtworkTask: Task<Void, Never>?
    @ObservationIgnored private var trackExpiry: Task<Void, Never>?
    @ObservationIgnored private var guideTask: Task<Void, Never>?
    @ObservationIgnored private var stationArtwork: MPMediaItemArtwork?
    @ObservationIgnored let dspControl = KyroRadioDSPControl()
    @ObservationIgnored private var tapContext: KyroRadioTapContext?
    @ObservationIgnored private var tapAttachedItem: AVPlayerItem?
    @ObservationIgnored private var tapUnavailable = false
    @ObservationIgnored private var playingURL: URL?
    @ObservationIgnored private let songs: KyroRadioSongHistory
    @ObservationIgnored private let effects: KyroRadioAudioEffects
    @ObservationIgnored private let activity = KyroRadioActivityRecorder.shared
    @ObservationIgnored private var activityStation: KyroRadioActivityIdentity?
    @ObservationIgnored private var recordedCurrentStart = false
    @ObservationIgnored private var verifiedActivitySong: KyroRadioActivityIdentity.Song?
    // Build 159: provider now-playing and opt-in recognition.
    @ObservationIgnored private var providerTask: Task<Void, Never>?
    /// The station's provider service owns song details; stream metadata waits.
    @ObservationIgnored private var providerOwnsTrack = false
    @ObservationIgnored private let recognizer = KyroRadioSongRecognizer()
    @ObservationIgnored private let musicChoiceOCR = KyroMusicChoiceOCRController()
    private(set) var recognitionStatus: KyroRadioRecognitionStatus = .waiting
    /// Experimental Music Choice screen-text reader, for Station Info.
    private(set) var musicChoiceStatus: KyroMusicChoiceOCRStatus = .off
    private(set) var musicChoiceCaptureStatus: KyroMusicChoiceCaptureStatus = .idle
    @ObservationIgnored private var recognitionAttempted = false
    /// The current song was confirmed (counted in history and statistics).
    @ObservationIgnored private var trackVerified = false
    @ObservationIgnored private var activityCheckpoint: Task<Void, Never>?
    @ObservationIgnored private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.cubbiestream.kyro", category: "KyroRadio")

    /// A stream that hasn't started after this long counts as failed.
    static let startupTimeoutSeconds: UInt64 = 20
    /// A playing IPTV stream that has waited this long (the engine's own
    /// reconnects included) is reconnected by Radio.
    static let iptvStallSeconds: UInt64 = 20
    /// Build 159: an AVPlayer stream that stops delivering mid-play gets this
    /// long to recover by itself before Radio reconnects (bounded by the
    /// machine's three attempts, then a clear failure with Retry).
    static let streamStallSeconds: UInt64 = 25
    /// Stream metadata that hasn't changed for this long is no longer shown:
    /// a station that leaves a slogan or an old title in place.
    static let streamTrackLifetime: TimeInterval = 15 * 60

    init(library: KyroRadioLibrary? = nil, client: KyroRadioBrowserClient = .shared,
         songs: KyroRadioSongHistory? = nil, effects: KyroRadioAudioEffects? = nil) {
        self.library = library ?? .shared
        self.client = client
        self.songs = songs ?? .shared
        self.effects = effects ?? .shared
        KyroRadioTrackSettings.shared.onRecognitionChanged = { [weak self] in self?.recognitionPreferenceChanged() }
        KyroMusicChoiceOCRSettings.shared.onChange = { [weak self] in self?.startMusicChoiceOCRIfNeeded() }
        audioClaim = AetherAudioSessionOwnership.Claim(isHoldingAudio: { [weak self] in
            guard let self else { return false }
            return self.machine.isActive || (self.isBoundToSystemMedia && self.machine.retainsAudioForSystemTransport)
        })
        KyroPlaybackExclusivity.shared.register(self, source: .radio) { [weak self] in
            self?.yieldToOtherPlayback()
        }
        observeAudioSession()
        self.effects.onChange = { [weak self] in self?.applyAudioEffects() }
    }

    // MARK: Listener actions

    func play(_ station: KyroRadioStation) {
        if self.station?.id == station.id, machine.isActive { isShowingNowPlaying = true; return }
        if station.customSourceID != nil {
            detailsTask?.cancel()
            if let current = KyroRadioCustomSources.shared.resolve(station) { start(current); return }
            detailsTask = Task { [weak self] in
                await KyroRadioCustomSources.shared.hydrate(refresh: false)
                guard !Task.isCancelled, let current = KyroRadioCustomSources.shared.resolve(station) else { return }
                self?.start(current)
            }
            return
        }
        detailsTask?.cancel()
        guard station.playbackCandidates.isEmpty else { start(station); return }
        if station.iptv != nil {
            let music = KyroIPTVMusicLibrary.shared
            let mode = music.history.first { $0.id == station.id }?.liveTVMode
            detailsTask = Task { [weak self] in
                guard let (channel, resolved) = await music.resolvePlayback(channelID: station.id),
                      !Task.isCancelled, let self else { return }
                if let mode { music.playLiveTV(channel, mode: mode) }
                else { self.start(resolved) }
            }
            return
        }
        // A favorite restored from a backup has only its ID and name: get its
        // stream from Radio Browser first (one bounded request).
        let client = client
        detailsTask = Task { [weak self] in
            let fresh = try? await client.stations(uuids: [station.id]).first { $0.id == station.id }
            guard let self, !Task.isCancelled else { return }
            if let fresh { self.library.refreshDetails([fresh]) }
            self.start(fresh ?? station)
        }
    }

    private func start(_ station: KyroRadioStation) {
        let isIHeart = station.customSourceID.flatMap { KyroRadioCustomSources.shared.source($0)?.usesIHeartServices } ?? false
        let station = KyroIHeartStreamOverride.playbackStation(station, usesIHeartServices: isIHeart)
        setActivityPlaying(false)
        recordedCurrentStart = false
        clearTrack(publish: false)
        artwork = nil
        stationArtwork = nil
        apply { $0.play(station) }
        loadArtwork(for: station)
    }

    func togglePlayPause() { apply { $0.togglePlayPause() } }
    func pause() { apply { $0.pause() } }
    func resume() { apply { $0.resume() } }

    func stop() {
        detailsTask?.cancel()
        artworkTask?.cancel()
        apply { $0.stop() }
        clearTrack(publish: false)
        artwork = nil
        stationArtwork = nil
        isShowingNowPlaying = false
    }

    private func yieldToOtherPlayback() {
        detailsTask?.cancel()
        guard isBoundToSystemMedia else { return }
        apply { $0.yieldToOtherPlayback() }
        unbindSystemMedia()
        releaseAudioSessionIfIdle()
    }

    // MARK: Transitions

    private func apply(_ transition: (inout KyroRadioPlaybackMachine) -> [KyroRadioPlaybackMachine.Effect]) {
        let beforeMachine = machine
        let before = machine.state
        let effects = transition(&machine)
        status.publish(machine)
        for effect in effects { perform(effect) }
        if machine.isActive, !before.isActive { KyroPlaybackExclusivity.shared.begin(self, source: .radio) }
        if machine.state != before {
            logger.info("radio state \(String(describing: self.machine.state), privacy: .public) (published \(self.status.publishCount) of \(self.status.transitionCount) transitions)")
        }
        // A no-op transition (radio asked to yield while idle) leaves the
        // Lock Screen as it is.
        if machine != beforeMachine { updateSystemMedia() }
    }

    private func perform(_ effect: KyroRadioPlaybackMachine.Effect) {
        switch effect {
        case .recordStart:
            guard let station else { return }
            // Radio Browser's click report is for its own stations only; an IPTV
            // channel (Build 139) is never reported to a third party.
            guard station.iptv == nil, station.customSourceID == nil else { return }
            let client = client
            Task { await client.reportClick(station.id) }
        case .load(let candidate, let generation):
            reconnectTask?.cancel()
            load(candidate: candidate, generation: generation)
        case .pausePlayer:
            tearDownPlayer()
        case .stopPlayer:
            tearDownPlayer()
            releaseAudioSessionIfIdle()
        case .scheduleReconnect(let delay, let generation):
            reconnectTask?.cancel()
            reconnectTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.apply { $0.reconnectDue(generation: generation) }
            }
        }
    }

    private func load(candidate: Int, generation: Int) {
        tearDownPlayer()
        guard let station, station.playbackCandidates.indices.contains(candidate) else {
            apply { $0.playerFailed(generation: generation) }
            return
        }
        let url = station.playbackCandidates[candidate]
        if station.iptv != nil {
            startIPTV(url, generation: generation)
            return
        }
        loadTask = Task { [weak self] in
            guard let self else { return }
            var streamURL = url
            if KyroRadioPlaylist.isPlaylist(url) {
                guard let resolved = try? await self.client.resolvePlaylist(url) else {
                    guard !Task.isCancelled else { return }
                    self.apply { $0.playerFailed(generation: generation) }
                    return
                }
                streamURL = resolved
            }
            guard !Task.isCancelled, generation == self.machine.generation else { return }
            self.startPlayer(streamURL, generation: generation)
        }
    }

    // MARK: IPTV (Build 140)

    private func startIPTV(_ url: URL, generation: Int) {
        playingURL = url
        journal("start", generation: generation)
        if let source = station?.iptv {
            let liveTV = LiveTVService.shared
            if !liveTV.sportsPlaybackIsActive,
               liveTV.playerSession.activeChannelID?.hasPrefix(source.providerID.uuidString + ":") == true {
                liveTV.playerSession.stop()
                KyroLifecycleJournal.record("radio", "live_tv_handoff", "live_tv_stopped=1")
            }
        }
        activateAudioSession()
        let engine = iptvEngine ?? makeIPTVEngine()
        armStartupTimeout(generation: generation)
        engine.load(url, generation: generation, leveling: effects.effective(for: station?.id).normalize,
                    stationName: station?.name ?? "", source: station?.iptv?.collection.rawValue ?? "iptv")
    }

    private func makeIPTVEngine() -> KyroIPTVAudioEngine {
        let engine = KyroIPTVAudioEngine()
        engine.onEvent = { [weak self] event, generation in self?.receiveIPTV(event, generation: generation) }
        iptvEngine = engine
        return engine
    }

    private func receiveIPTV(_ event: KyroIPTVAudioEngine.Event, generation: Int) {
        guard generation == machine.generation, machine.isActive else { return }
        switch event {
        case .playing:
            if machine.state != .playing || waitingForIPTVAudio { journal("playing", generation: generation) }
            let wasWaiting = waitingForIPTVAudio
            waitingForIPTVAudio = false
            startupTimeout?.cancel()
            stallWatchdog?.cancel()
            stallWatchdog = nil
            apply { machine in machine.playerStarted(generation: generation); return [] }
            setActivityPlaying(true)
            if wasWaiting { publishNowPlayingInfo() }
            if guideTask == nil, track == nil { scheduleGuideCheck(after: 0, retryIfMissing: true) }
            startXMPlaylistIfNeeded()
            startMusicChoiceOCRIfNeeded()
            startRecognitionIfNeeded()
        case .waiting:
            setActivityPlaying(false)
            stopXMPlaylistIfNeeded()
            musicChoiceOCR.stop()
            if machine.state == .playing, !waitingForIPTVAudio {
                waitingForIPTVAudio = true
                publishNowPlayingInfo()
            }
            // Startup waits are covered by the startup timeout.
            guard machine.state == .playing, stallWatchdog == nil else { return }
            stallWatchdog = Task { [weak self] in
                try? await Task.sleep(nanoseconds: Self.iptvStallSeconds * 1_000_000_000)
                guard !Task.isCancelled, let self else { return }
                self.stallWatchdog = nil
                self.journal("stalled", generation: generation)
                self.apply { $0.playerFailed(generation: generation) }
            }
        case .failed:
            journal("engine_failed", generation: generation)
            apply { $0.playerFailed(generation: generation) }
        case .inactive:
            setActivityPlaying(false)
            stopXMPlaylistIfNeeded()
            musicChoiceOCR.stop()
        }
    }

    private func startPlayer(_ url: URL, generation: Int) {
        activateAudioSession()
        let options: [String: Any]? = station?.streamHeaders.map { ["AVURLAssetHTTPHeaderFieldsKey": $0] }
        let item = AVPlayerItem(asset: AVURLAsset(url: url, options: options))
        // Live radio: a short forward buffer keeps it near the live edge.
        item.preferredForwardBufferDuration = 8
        let output = AVPlayerItemMetadataOutput(identifiers: nil)
        let metadataDelegate = MetadataDelegate()
        metadataDelegate.onMetadata = { [weak self] value in
            guard let self, self.machine.generation == generation else { return }
            self.receiveStreamMetadata(value)
        }
        self.metadataDelegate = metadataDelegate
        output.setDelegate(metadataDelegate, queue: .main)
        item.add(output)
        metadataOutput = output
        playingURL = url
        journal("start", generation: generation)
        tapUnavailable = false
        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = true
        player.allowsExternalPlayback = true
        self.player = player
        observations = [
            item.observe(\.status, options: [.new]) { [weak self] item, _ in
                let status = item.status
                Task { @MainActor in
                    guard let self, generation == self.machine.generation else { return }
                    if status == .failed {
                        let error = item.error as NSError?
                        let httpStatus = item.errorLog()?.events.last?.errorStatusCode
                        self.journal("item_failed", generation: generation, detail:
                            (error.map { "\($0.domain)-\($0.code)" } ?? "unknown") + (httpStatus.map { " status=\($0)" } ?? ""))
                        let reason: KyroRadioPlaybackError = httpStatus == 404 || httpStatus == 410
                            || (error?.domain == NSURLErrorDomain && error?.code == NSURLErrorFileDoesNotExist)
                            ? .streamMissing : .streamFailed
                        self.apply { $0.playerFailed(generation: generation, reason: reason) }
                    }
                    if status == .readyToPlay { self.attachAudioTapIfNeeded() }
                }
            },
            player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
                let status = player.timeControlStatus
                let uptime = ProcessInfo.processInfo.systemUptime
                let date = Date()
                Task { @MainActor in
                    guard let self, generation == self.machine.generation, self.machine.isActive else { return }
                    if status == .playing {
                        self.startupTimeout?.cancel()
                        self.stallWatchdog?.cancel()
                        self.stallWatchdog = nil
                        let first = self.machine.state != .playing
                        self.apply { machine in machine.playerStarted(generation: generation); return [] }
                        if first { self.journal("playing", generation: generation) }
                        self.startProviderNowPlayingIfNeeded()
                    } else if status == .waitingToPlayAtSpecifiedRate, self.machine.state == .playing, self.stallWatchdog == nil {
                        // Build 159: a stream that stops delivering mid-play reconnects
                        // after a bounded wait instead of buffering forever.
                        self.stallWatchdog = Task { [weak self] in
                            try? await Task.sleep(nanoseconds: Self.streamStallSeconds * 1_000_000_000)
                            guard !Task.isCancelled, let self, generation == self.machine.generation else { return }
                            self.stallWatchdog = nil
                            self.journal("stalled", generation: generation)
                            self.apply { $0.playerFailed(generation: generation) }
                        }
                    }
                    self.setActivityPlaying(status == .playing, uptime: uptime, date: date)
                }
            },
        ]
        let center = NotificationCenter.default
        itemNotifications = [
            center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.journal("failed_to_end", generation: generation)
                    self?.apply { $0.playerFailed(generation: generation) }
                }
            },
            // A live stream that "ends" has dropped.
            center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.journal("ended", generation: generation)
                    self?.apply { $0.playerFailed(generation: generation) }
                }
            },
        ]
        armStartupTimeout(generation: generation)
        player.play()
    }

    private func armStartupTimeout(generation: Int) {
        startupTimeout?.cancel()
        startupTimeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.startupTimeoutSeconds * 1_000_000_000)
            guard !Task.isCancelled, let self, generation == self.machine.generation,
                  self.machine.state != .playing else { return }
            self.journal("startup_timeout", generation: generation)
            self.apply { $0.playerFailed(generation: generation) }
        }
    }

    private func tearDownPlayer() {
        setActivityPlaying(false)
        musicChoiceOCR.stop()
        waitingForIPTVAudio = false
        // A rebuilt or paused connection says nothing about what plays next.
        clearTrack(publish: false)
        tapContext = nil
        tapAttachedItem = nil
        playingURL = nil
        loadTask?.cancel()
        loadTask = nil
        startupTimeout?.cancel()
        startupTimeout = nil
        stallWatchdog?.cancel()
        stallWatchdog = nil
        // Build 159: switching stations cancels the old station's song lookups.
        providerTask?.cancel()
        providerTask = nil
        providerOwnsTrack = false
        recognizer.cancel()
        recognitionAttempted = false
        recognitionStatus = .waiting
        iptvEngine?.stop(releaseAudioSession: false)
        if !(machine.state.isReconnecting) { reconnectTask?.cancel() }
        observations.forEach { $0.invalidate() }
        observations = []
        itemNotifications.forEach(NotificationCenter.default.removeObserver)
        itemNotifications = []
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        metadataOutput = nil
        metadataDelegate = nil
    }

    // MARK: On-device listening time

    private var activityIdentity: KyroRadioActivityIdentity? {
        guard var identity = activityStation else { return nil }
        if KyroRadioTrackSettings.shared.preferences.recordSongs { identity.song = verifiedActivitySong }
        return identity
    }

    private func setActivityPlaying(_ playing: Bool, uptime: Double = ProcessInfo.processInfo.systemUptime,
                                    date: Date = Date()) {
        if playing, machine.state == .playing, let station {
            if !recordedCurrentStart {
                recordedCurrentStart = true
                library.recordPlay(station)
            }
            if activityStation?.id != station.id {
                activityStation = .init(station: station, verifiedTrack: nil)
            }
            if activityCheckpoint == nil {
                activityCheckpoint = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(15))
                        guard !Task.isCancelled, let self else { return }
                        self.updateActivityTrack(checkpoint: true)
                    }
                }
            }
        } else {
            activityStation = nil
            activityCheckpoint?.cancel()
            activityCheckpoint = nil
        }
        activity.update(activityIdentity, uptime: uptime, date: date)
    }

    func updateActivityTrack(checkpoint: Bool = false) {
        activity.update(activityIdentity, uptime: ProcessInfo.processInfo.systemUptime, checkpoint: checkpoint)
    }

    func resetListeningStatistics() async -> Bool {
        await activity.reset(restart: activityIdentity, uptime: ProcessInfo.processInfo.systemUptime)
    }

    // MARK: Song metadata (Build 155)

    private func receiveStreamMetadata(_ value: KyroRadioStreamMetadata) {
        guard let station, machine.isActive else { return }
        // Build 159: the provider's verified now-playing service wins over in-band
        // titles (which carry ads, jingles and station suffixes) while it answers.
        guard !providerOwnsTrack else { return }
        let next: KyroRadioTrack? = if let icy = value.icyTitle {
            KyroRadioTrackParser.icy(icy, stationName: station.name)
        } else {
            KyroRadioTrackParser.timed(title: value.title, artist: value.artist, album: value.album, stationName: station.name)
        }
        guard let next else {
            // An empty or non-song title (an ad break, a jingle): the last song is over.
            if track?.source != .guide { clearTrack(publish: true) }
            return
        }
        adopt(next, expiresAt: Date().addingTimeInterval(Self.streamTrackLifetime))
    }

    /// Makes `next` the current song unless it is the same song. A song that
    /// isn't `verified` yet (a first recognition) shows, but is counted in
    /// Recently Played Songs and statistics only once it is confirmed.
    private func adopt(_ next: KyroRadioTrack, expiresAt: Date, verified: Bool = true) {
        guard let station else { return }
        if station.iptv?.collection == .musicChoice, next.source != .visual { musicChoiceOCR.stop() }
        let verified = verified && next.source != .providerListing
        scheduleTrackExpiry(at: expiresAt)
        if let track, track.identity == next.identity {
            if (track.album == nil && next.album != nil) || (track.source == .providerListing && next.source != .providerListing)
                || (track.source == .visual && (track.album != next.album || track.releaseYear != next.releaseYear)) {
                self.track = next
                publishNowPlayingInfo()
                // A later frame confirmed the album: show its catalogue artwork.
                if next.source == .visual, trackArtwork == nil, let supplied = next.artworkURL {
                    let identity = next.identity, entryID = trackEntryID
                    trackArtworkTask?.cancel()
                    trackArtworkTask = Task { [weak self] in await self?.showArtwork(supplied, entryID: entryID, identity: identity) }
                }
            }
            if verified, !trackVerified {
                trackVerified = true
                verifiedActivitySong = .init(next)
                updateActivityTrack()
                recordSong(next, station: station)
            }
            return
        }
        // Attribute only observations from ICY, timed tags, a verified
        // song-level guide, the provider or a confirmed recognition; never the
        // artist filled in by artwork search.
        trackVerified = verified
        verifiedActivitySong = verified ? .init(next) : nil
        updateActivityTrack()
        trackArtworkTask?.cancel()
        trackArtwork = nil
        artwork = stationArtwork
        track = next
        logger.info("radio track source=\(next.source.rawValue, privacy: .public) artist=\(next.artist != nil) album=\(next.album != nil)")
        trackEntryID = nil
        if verified { recordSong(next, station: station) }
        publishNowPlayingInfo()
        let entryID = trackEntryID
        let identity = next.identity
        if let supplied = next.artworkURL {
            // The provider or Shazam named the recording; use its artwork.
            trackArtworkTask = Task { [weak self] in await self?.showArtwork(supplied, entryID: entryID, identity: identity) }
            return
        }
        // These sources use only supplied artwork; otherwise keep the station logo.
        if next.source == .visual || next.source == .providerListing { return }
        guard KyroRadioTrackSettings.shared.preferences.artworkLookup else { return }
        trackArtworkTask = Task { [weak self] in
            guard let match = await KyroRadioArtworkLookup.shared.match(for: next), !Task.isCancelled,
                  let self, self.track?.identity == identity else { return }
            if next.artist == nil { self.track = match.track }
            if let entryID, next.artist == nil { self.songs.update(entryID, artwork: nil, resolved: match.track) }
            await self.showArtwork(match.artwork, entryID: entryID, identity: identity)
        }
    }

    private func recordSong(_ next: KyroRadioTrack, station: KyroRadioStation) {
        guard next.source != .providerListing else { return }
        guard KyroRadioTrackSettings.shared.preferences.recordSongs else { return }
        trackEntryID = songs.record(next, stationID: station.id, stationName: KyroRadioStationPresentation.title(station),
                                    sourceTitle: station.customSourceName ?? station.iptv?.collection.title ?? "Internet Radio",
                                    confirmedVisual: next.source == .visual && trackVerified)?.id
    }

    private func showArtwork(_ url: URL, entryID: UUID?, identity: String) async {
        guard track?.identity == identity else { return }
        trackArtwork = url
        if let entryID = entryID ?? trackEntryID { songs.update(entryID, artwork: url, resolved: nil) }
        guard let image = try? await ImagePipeline.shared.image(for: url), !Task.isCancelled,
              track?.identity == identity else { return }
        artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        publishNowPlayingInfo()
    }

    // MARK: Provider now playing and recognition (Build 159)

    private func startMusicChoiceOCRIfNeeded() {
        musicChoiceOCR.onCaptureStatus = { [weak self] status in self?.musicChoiceCaptureStatus = status }
        guard isPlaying, !waitingForIPTVAudio, KyroMusicChoiceOCRSettings.shared.enabled,
              track == nil || track?.source == .visual,
              let station, station.iptv?.collection == .musicChoice, let engine = iptvEngine else {
            musicChoiceOCR.stop(); return
        }
        let stationID = station.id
        let generation = machine.generation
        musicChoiceOCR.onResult = { [weak self] song, confirmed, status in
            guard let self, self.station?.id == stationID, self.machine.generation == generation else { return }
            self.musicChoiceStatus = status
            // Stream, provider and Shazam metadata stay preferred over screen text.
            guard let song, self.track == nil || self.track?.source == .visual else { return }
            // Frames arrive about every 15 s; a missed or refused frame does not clear the song,
            // the expiry does once no frame has confirmed it for a minute.
            self.adopt(song.track, expiresAt: Date().addingTimeInterval(60), verified: confirmed)
        }
        musicChoiceOCR.start(station: stationID,
                             tap: { [weak engine] in engine?.installMetadataVideoTap() },
                             detach: { [weak engine] in engine?.removeMetadataVideoTap() })
    }

    func captureMusicChoiceFrame() {
        startMusicChoiceOCRIfNeeded()
        musicChoiceOCR.captureNextFrame()
    }

    private func stopXMPlaylistIfNeeded() {
        guard station?.iptv?.collection == .siriusXM else { return }
        providerTask?.cancel()
        providerTask = nil
        if track?.source == .providerListing { clearTrack(publish: true) }
    }

    private func startXMPlaylistIfNeeded() {
        guard providerTask == nil, let station, station.iptv?.collection == .siriusXM else { return }
        let stationID = station.id
        let generation = machine.generation
        let name = station.name
        let guideID = station.iptv?.guideID
        providerTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.station?.id == stationID, self.machine.generation == generation,
                      self.isPlaying, !self.waitingForIPTVAudio else { return }
                let result = await KyroXMPlaylistClient.shared.current(name: name, guideID: guideID)
                guard !Task.isCancelled, self.station?.id == stationID, self.machine.generation == generation else { return }
                // Verified stream/guide/recognition evidence always wins. Listings never own the stream.
                var outcome = result.reason
                if self.isPlaying, !self.waitingForIPTVAudio,
                   self.track == nil || self.track?.source == .providerListing {
                    if let listing = result.listing, listing.expires > Date() {
                        self.adopt(listing.track, expiresAt: listing.expires, verified: false)
                        outcome = "adopted"
                    } else {
                        if result.listing != nil { outcome = "expired_before_adoption" }
                        // A refresh blocked by the rate limiter doesn't contradict an existing listing.
                        if self.track?.source == .providerListing, !["backoff", "in_flight"].contains(outcome) {
                            self.clearTrack(publish: true)
                        }
                    }
                } else if result.listing != nil {
                    outcome = !self.isPlaying || self.waitingForIPTVAudio ? "playback_not_ready" : "higher_priority_track"
                }
                KyroLifecycleJournal.record("radio", "xmplaylist", "outcome=\(outcome) verified=0")
                // A long Retry-After may exceed Duration's representable range. The client
                // keeps the exact not-before deadline; waking here never sends an early request.
                try? await Task.sleep(for: .seconds(min(result.delay, 86_400)))
            }
        }
    }

    /// iHeartRadio stations: ask iHeart's own now-playing service once per song
    /// (just after the reported end), only while this station plays.
    private func startProviderNowPlayingIfNeeded() {
        guard providerTask == nil, let station, let sourceID = station.customSourceID,
              KyroRadioCustomSources.shared.source(sourceID)?.usesIHeartServices == true,
              let id = station.customGuideID, let url = KyroIHeartNowPlaying.url(stationID: id) else { return }
        let stationID = station.id
        let name = station.name
        providerOwnsTrack = true
        providerTask = Task { [weak self] in
            var failures = 0
            while !Task.isCancelled {
                var answer: KyroRadioProviderTrack?
                var request = URLRequest(url: url)
                request.timeoutInterval = 10
                request.setValue("Kyro Radio", forHTTPHeaderField: "User-Agent")
                if let (data, response) = try? await Self.providerSession.data(for: request),
                   (response as? HTTPURLResponse)?.statusCode == 200 {
                    failures = 0
                    answer = KyroIHeartNowPlaying.parse(data, stationName: name)
                } else {
                    failures += 1
                }
                guard !Task.isCancelled, let self, self.station?.id == stationID, self.machine.isActive else { return }
                if failures >= KyroIHeartNowPlaying.maxFailures {
                    // Fall back to whatever the stream itself sends.
                    self.providerOwnsTrack = false
                    self.journal("provider_unavailable", generation: self.machine.generation)
                    return
                }
                if failures == 0 {
                    if let answer {
                        let end = answer.end.map { $0.addingTimeInterval(5) } ?? Date().addingTimeInterval(4 * 60)
                        self.adopt(answer.track, expiresAt: max(end, Date().addingTimeInterval(20)))
                    } else if self.track?.source == .provider {
                        // Talk, an ad or a jingle: the song is over.
                        self.clearTrack(publish: true)
                    }
                }
                let delay = KyroIHeartNowPlaying.nextCheck(after: answer, failures: failures)
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }
    }

    private static let providerSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.httpMaximumConnectionsPerHost = 1
        return URLSession(configuration: configuration)
    }()

    /// IPTV music, when the listener turned recognition on and the stream and
    /// guide give no song.
    private func startRecognitionIfNeeded() {
        guard !recognitionAttempted, let station, let source = station.iptv?.collection.rawValue,
              let engine = iptvEngine else { return }
        recognitionAttempted = true
        let enabled = KyroRadioTrackSettings.shared.preferences.recognizeSongs
        KyroLifecycleJournal.record("radio", "recognition", "source=\(source) enabled=\(enabled ? 1 : 0)")
        guard enabled else { return }
        let stationID = station.id
        let generation = machine.generation
        recognizer.onEvent = { [weak self] event in
            guard let self, self.station?.id == stationID, self.machine.generation == generation,
                  self.machine.isActive, KyroRadioTrackSettings.shared.preferences.recognizeSongs else { return }
            switch event {
            case .match(let track, let confirmed):
                self.recognitionStatus = confirmed ? .confirmed : .identified
                guard self.track == nil || self.track?.source == .recognized || self.track?.source == .providerListing else {
                    KyroLifecycleJournal.record("radio", "recognition", "source=\(source) stage=verified_metadata_preferred")
                    return
                }
                self.adopt(track, expiresAt: Date().addingTimeInterval(6 * 60), verified: confirmed)
                KyroLifecycleJournal.record("radio", "recognition", "source=\(source) stage=adopted")
            case .noMatch(let consecutive):
                self.recognitionStatus = .noMatch
                if consecutive >= 2, self.track?.source == .recognized { self.clearTrack(publish: true) }
            case .status(let status):
                self.recognitionStatus = status
            }
        }
        recognizer.start(stationName: station.name, source: station.iptv?.collection.rawValue ?? "iptv",
                         tap: { [weak engine] in engine?.installSongTap() },
                         detach: { [weak engine] in engine?.removeSongTap() })
    }

    private func recognitionPreferenceChanged() {
        recognizer.cancel()
        recognitionAttempted = false
        recognitionStatus = .waiting
        if !KyroRadioTrackSettings.shared.preferences.recognizeSongs, track?.source == .recognized {
            clearTrack(publish: true)
        }
        if isPlaying { startRecognitionIfNeeded() }
    }

    /// Build 159: playback evidence for device checks. Source kind and event
    /// only; never a station name, address or title.
    private func journal(_ event: String, generation: Int, detail: String? = nil) {
        guard generation == machine.generation, let station else { return }
        let kind = station.iptv != nil ? "iptv" : station.customSourceID != nil ? "custom" : "internet"
        let ext = playingURL?.pathExtension.lowercased()
        let format = (ext == "m3u8" || station.isHLS) ? "hls"
            : ["aac", "mp3", "pls", "m3u"].first { $0 == ext || (ext == "" && $0 == station.codec.lowercased()) } ?? "other"
        KyroLifecycleJournal.record("radio", "player_\(event)",
            "source=\(kind) format=\(format) attempt=\(machine.reconnectAttempts)" + (detail.map { " detail=\($0)" } ?? ""))
    }

    private func clearTrack(publish: Bool) {
        trackArtworkTask?.cancel()
        trackArtworkTask = nil
        trackExpiry?.cancel()
        trackExpiry = nil
        guideTask?.cancel()
        guideTask = nil
        trackEntryID = nil
        verifiedActivitySong = nil
        trackVerified = false
        updateActivityTrack()
        let hadTrack = track != nil || trackArtwork != nil
        if track != nil { track = nil }
        if trackArtwork != nil { trackArtwork = nil }
        artwork = stationArtwork
        if publish, hadTrack { publishNowPlayingInfo() }
    }

    private func scheduleTrackExpiry(at date: Date) {
        trackExpiry?.cancel()
        let delay = max(1, date.timeIntervalSinceNow)
        trackExpiry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.trackExpiry = nil
            let wasGuide = self.track?.source == .guide
            self.clearTrack(publish: true)
            // A guide song ended: read the next guide entry.
            if wasGuide, self.machine.state == .playing { self.scheduleGuideCheck(after: 1, retryIfMissing: false) }
            self.startMusicChoiceOCRIfNeeded()
        }
    }

    /// IPTV music: the guide's current entry, when it names one song. Checked
    /// when audio starts, once more if the guide wasn't loaded yet, and at
    /// each entry's end. Never polled.
    private func scheduleGuideCheck(after seconds: TimeInterval, retryIfMissing: Bool) {
        guideTask?.cancel()
        guard let station, station.iptv != nil else { return }
        let stationID = station.id
        guideTask = Task { [weak self] in
            if seconds > 0 { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
            guard !Task.isCancelled, let self, self.station?.id == stationID, self.machine.state == .playing,
                  let station = self.station, let channel = KyroIPTVMusicLibrary.shared.liveChannel(for: station) else { return }
            self.guideTask = nil
            let program = LiveTVService.shared.programPair(for: channel).current
            let source = station.iptv?.collection.rawValue ?? "iptv"
            guard let program else {
                if retryIfMissing { self.scheduleGuideCheck(after: 10, retryIfMissing: false) }
                else { KyroLifecycleJournal.record("radio", "iptv_guide", "source=\(source) entry=0") }
                return
            }
            let names = [station.name, KyroRadioStationPresentation.title(station), station.iptv?.collection.title ?? "", station.iptv?.category ?? ""]
            if let song = KyroRadioTrackParser.guide(title: program.title, duration: program.endsAt.timeIntervalSince(program.startsAt),
                                                      channelNames: names) {
                // Build 156: per-source evidence for device checks; never the title or address.
                KyroLifecycleJournal.record("radio", "iptv_guide", "source=\(source) entry=1 song=1")
                self.adopt(song, expiresAt: program.endsAt)
            } else if self.track?.source != .guide {
                KyroLifecycleJournal.record("radio", "iptv_guide", "source=\(source) entry=1 song=0")
                // Not a song: check again when this entry ends, if that's soon.
                let remaining = program.endsAt.timeIntervalSinceNow
                if remaining > 0, remaining < 2 * 3_600 { self.scheduleGuideCheck(after: remaining + 1, retryIfMissing: false) }
            }
        }
    }

    // MARK: Audio effects (Build 155)

    /// What effects can do on the station playing now.
    enum EffectsSupport: Equatable {
        /// Nothing is loaded.
        case none
        /// Internet Radio over a progressive stream: equalizer and leveling.
        case full
        /// Internet Radio over HLS: AVFoundation does not tap HLS audio.
        case hlsUnsupported
        /// IPTV music through AetherEngine: leveling only, on connect.
        case levelingOnly
    }

    var effectsSupport: EffectsSupport {
        guard let station else { return .none }
        if station.iptv != nil { return .levelingOnly }
        let url = playingURL ?? station.playbackCandidates.first
        guard let url else { return .none }
        return KyroRadioAudioTap.supports(url, isHLS: station.isHLS) ? .full : .hlsUnsupported
    }

    /// Effects are processing audio right now.
    var effectsRunning: Bool {
        guard let station, machine.state == .playing else { return false }
        if station.iptv != nil { return iptvEngine?.levelingApplied ?? false }
        return dspControl.processed(within: 1.5)
    }

    /// The tap could not be attached, or AVFoundation offered a format Kyro leaves alone.
    var effectsFailed: Bool { tapUnavailable || tapContext?.rejectedFormat == true }

    /// IPTV leveling differs from what the connected channel carries.
    var iptvLevelingNeedsReconnect: Bool {
        guard let station, station.iptv != nil, let engine = iptvEngine, machine.isActive else { return false }
        return engine.levelingLoaded != effects.effective(for: station.id).normalize
    }

    /// Reconnects the IPTV channel so new leveling applies (one brief gap).
    func reconnectForEffects() {
        guard let station, station.iptv != nil, machine.isActive else { return }
        // Pause then resume keeps the session, the radio bar and Now Playing.
        apply { $0.pause() }
        apply { $0.resume() }
    }

    func applyAudioEffects() {
        let settings = effects.effective(for: station?.id)
        dspControl.parameters = settings.dsp
        if station?.iptv != nil {
            iptvEngine?.requestLeveling(settings.normalize)
        } else {
            attachAudioTapIfNeeded()
        }
    }

    private func attachAudioTapIfNeeded() {
        let settings = effects.effective(for: station?.id)
        dspControl.parameters = settings.dsp
        guard settings.isActive, tapAttachedItem == nil, !tapUnavailable, let station, station.iptv == nil,
              let item = player?.currentItem, item.status == .readyToPlay, let url = playingURL,
              KyroRadioAudioTap.supports(url, isHLS: station.isHLS), let asset = item.asset as? AVURLAsset else { return }
        tapAttachedItem = item
        let context = KyroRadioTapContext(control: dspControl)
        let generation = machine.generation
        Task { [weak self] in
            let track = try? await asset.loadTracks(withMediaType: .audio).first
            guard let self, generation == self.machine.generation, self.player?.currentItem === item else { return }
            guard let track, let mix = KyroRadioAudioTap.audioMix(for: track, context: context) else {
                self.tapUnavailable = true
                self.logger.info("radio effects tap unavailable")
                return
            }
            item.audioMix = mix
            self.tapContext = context
            self.logger.info("radio effects tap attached eq=\(settings.equalizes) leveling=\(settings.normalize)")
        }
    }

    // MARK: Audio session

    private func activateAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio)
            try session.setActive(true)
        } catch {
            logger.error("radio audio session: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func releaseAudioSessionIfIdle() {
        guard !machine.retainsAudioForSystemTransport || !isBoundToSystemMedia,
              !machine.isActive, let audioClaim,
              AetherAudioSessionOwnership.canReleaseSharedSession(excluding: audioClaim) else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func observeAudioSession() {
        let center = NotificationCenter.default
        sessionNotifications = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                let info = note.userInfo ?? [:]
                let type = (info[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
                let options = (info[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init)
                MainActor.assumeIsolated {
                    guard let self else { return }
                    switch type {
                    case .began: self.apply { $0.interruptionBegan() }
                    case .ended: self.apply { $0.interruptionEnded(shouldResume: options?.contains(.shouldResume) == true) }
                    default: break
                    }
                }
            },
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
                let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                    .flatMap(AVAudioSession.RouteChangeReason.init)
                MainActor.assumeIsolated {
                    guard let self, reason == .oldDeviceUnavailable else { return }
                    self.apply { $0.outputRouteLost() }
                }
            },
        ]
    }

    // MARK: Lock Screen and Control Center

    private func updateSystemMedia() {
        if station == nil {
            unbindSystemMedia()
            return
        }
        if !isBoundToSystemMedia {
            SharedNowPlayingArbiter.shared.claim(self,
                suspend: { [weak self] in self?.removeCommandTargets() },
                restore: { [weak self] in self?.restoreSystemMedia() })
            isBoundToSystemMedia = true
            registerCommandTargets()
        }
        publishNowPlayingInfo()
    }

    private func restoreSystemMedia() {
        guard isBoundToSystemMedia else { return }
        removeCommandTargets()
        registerCommandTargets()
        publishNowPlayingInfo()
    }

    private func unbindSystemMedia() {
        guard isBoundToSystemMedia else { return }
        removeCommandTargets()
        isBoundToSystemMedia = false
        // Build 162: an explicit stop leaves no Radio card behind on the IPTV engine's session.
        iptvEngine?.setNowPlayingInfo([:])
        SharedNowPlayingArbiter.shared.releaseSharedCenters(self)
    }

    /// Build 162: where system media goes for the playing route.
    private var nowPlayingRoute: KyroRadioNowPlayingRoute {
        .resolve(isIPTV: station?.iptv != nil, hasEngineSession: iptvEngine?.nowPlayingSession != nil)
    }

    private var routeCommandCenter: MPRemoteCommandCenter {
        switch nowPlayingRoute {
        case .engineSession: iptvEngine?.nowPlayingSession?.remoteCommandCenter ?? .shared()
        case .sharedCenters: .shared()
        }
    }

    private func registerCommandTargets() {
        guard SharedNowPlayingArbiter.shared.isCurrentClaimant(self) else { return }
        let center = routeCommandCenter
        boundCommandCenter = center
        if nowPlayingRoute == .engineSession {
            iptvEngine?.nowPlayingSession?.becomeActiveIfPossible(completion: { _ in })
        }
        let binding = commandBinding
        func add(_ command: MPRemoteCommand, _ action: @escaping @MainActor (KyroRadioPlayer) -> Void) {
            command.isEnabled = true
            let target = command.addTarget { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.commandBinding == binding, self.station != nil,
                          SharedNowPlayingArbiter.shared.isCurrentClaimant(self) else { return }
                    action(self)
                }
                return .success
            }
            commandTargets.append((command, target))
        }
        add(center.playCommand) { $0.resume() }
        add(center.pauseCommand) { $0.pause() }
        add(center.togglePlayPauseCommand) { $0.togglePlayPause() }
        // Build 162: previous and next station from the station's list (headphones, car, Lock
        // Screen). Enabled per station in `updateStationCommands`.
        add(center.nextTrackCommand) { _ in KyroRadioStationNavigator.shared.step(1) }
        add(center.previousTrackCommand) { _ in KyroRadioStationNavigator.shared.step(-1) }
        // Exposing Stop alongside Pause lets system live controls present
        // a destructive Stop affordance. Keep Stop explicit in the player.
        center.stopCommand.isEnabled = false
        // No seeking, skipping or scrubbing on a live stream.
        center.changePlaybackPositionCommand.isEnabled = false
        center.skipForwardCommand.isEnabled = false
        center.skipBackwardCommand.isEnabled = false
        updateStationCommands()
    }

    private func updateStationCommands() {
        guard let center = boundCommandCenter else { return }
        let navigator = KyroRadioStationNavigator.shared
        let commands = KyroRadioRemoteCommands(hasPrevious: navigator.neighbor(-1) != nil,
                                               hasNext: navigator.neighbor(1) != nil)
        center.nextTrackCommand.isEnabled = commands.nextStation
        center.previousTrackCommand.isEnabled = commands.previousStation
    }

    private func removeCommandTargets() {
        commandBinding = UUID()
        for (command, target) in commandTargets { command.removeTarget(target) }
        commandTargets = []
        // An engine session's center is Radio's alone: leave nothing advertised on it. The
        // shared center's teardown order belongs to `SharedNowPlayingArbiter`.
        if let center = boundCommandCenter, center !== MPRemoteCommandCenter.shared() {
            SharedNowPlayingArbiter.disableTransportCommands(on: center)
            center.previousTrackCommand.isEnabled = false
        }
        boundCommandCenter = nil
    }

    private func publishNowPlayingInfo() {
        guard isBoundToSystemMedia, SharedNowPlayingArbiter.shared.isCurrentClaimant(self), let station else { return }
        let route = nowPlayingRoute
        // Build 162: the IPTV engine's session appears only once its audio route starts. Move the
        // commands onto it (or back) as soon as the route changes.
        if boundCommandCenter !== routeCommandCenter {
            removeCommandTargets()
            registerCommandTargets()
            KyroLifecycleJournal.record("nowplaying", "radio_route",
                                        "route=\(route == .engineSession ? "engine_session" : "shared") iptv=\(station.iptv != nil ? 1 : 0)")
        } else {
            updateStationCommands()
        }
        let isPlayingAudio = machine.state == .playing && !waitingForIPTVAudio
        // Build 155: the song when one is known, with the station kept as the album line so the
        // Lock Screen never mistakes one for the other. Build 162: never blank; the station and
        // its source fill the card until a song is known.
        let text = KyroRadioNowPlayingText.make(station: station, track: track)
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: text.title,
            MPMediaItemPropertyArtist: text.artist,
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let album = text.album { info[MPMediaItemPropertyAlbumTitle] = album }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        switch route {
        case .engineSession:
            // The session publishes the player's own rate and state; writing its info center or
            // a rate here would fight it (AetherEngine `setAudioNowPlayingInfo` contract).
            iptvEngine?.setNowPlayingInfo(info)
            // Nothing stale may surface on the shared center if the session gives way.
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        case .sharedCenters:
            // On iOS the system derives playback state from its audio session
            // and the metadata's playback rate, not the macOS playbackState API.
            info[MPNowPlayingInfoPropertyPlaybackRate] = isPlayingAudio ? 1.0 : 0.0
            info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0
            // Staged too, so an IPTV session that starts later begins with the station card; an
            // ordinary station clears what an earlier IPTV station left on the engine.
            iptvEngine?.setNowPlayingInfo(station.iptv != nil ? info : [:])
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        }
    }

    private func loadArtwork(for station: KyroRadioStation) {
        artworkTask?.cancel()
        guard let url = station.favicon else { return }
        artworkTask = Task { [weak self] in
            // Nuke's shared pipeline: the same cached image the station rows use.
            guard let image = try? await ImagePipeline.shared.image(for: url),
                  !Task.isCancelled, let self, self.station?.id == station.id else { return }
            let logo = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            self.stationArtwork = logo
            // Album artwork, once matched, stays in front of the logo.
            if self.trackArtwork == nil { self.artwork = logo }
            self.publishNowPlayingInfo()
        }
    }
}

private extension KyroRadioPlaybackState {
    var isReconnecting: Bool {
        if case .reconnecting = self { return true }
        return false
    }
}

/// One metadata delivery from the stream.
struct KyroRadioStreamMetadata: Equatable, Sendable {
    /// Shoutcast/Icecast `StreamTitle`, read as ICY.
    var icyTitle: String?
    /// Timed metadata (HLS ID3 TIT2/TPE1/TALB, or common keys).
    var title: String?
    var artist: String?
    var album: String?
}

/// Receives the stream's timed metadata (Shoutcast/Icecast `StreamTitle`,
/// HLS ID3 title, artist and album) on the main queue.
private final class MetadataDelegate: NSObject, AVPlayerItemMetadataOutputPushDelegate {
    var onMetadata: (@MainActor (KyroRadioStreamMetadata) -> Void)?

    func metadataOutput(_ output: AVPlayerItemMetadataOutput, didOutputTimedMetadataGroups groups: [AVTimedMetadataGroup],
                        from track: AVPlayerItemTrack?) {
        let items = groups.flatMap(\.items)
        guard !items.isEmpty else { return }
        func first(_ identifiers: [AVMetadataIdentifier], _ key: AVMetadataKey) -> AVMetadataItem? {
            items.first { item in item.identifier.map(identifiers.contains) == true || item.commonKey == key }
        }
        let icy = items.first { $0.identifier == .icyMetadataStreamTitle }
        let title = first([.id3MetadataTitleDescription, .iTunesMetadataSongName, .quickTimeMetadataTitle], .commonKeyTitle)
        let artist = first([.id3MetadataLeadPerformer, .iTunesMetadataArtist, .quickTimeMetadataArtist], .commonKeyArtist)
        let album = first([.id3MetadataAlbumTitle, .iTunesMetadataAlbum, .quickTimeMetadataAlbum], .commonKeyAlbumName)
        // Segment timestamps and other private frames name no song: ignore them.
        guard icy != nil || title != nil || artist != nil else { return }
        Task { [onMetadata] in
            var value = KyroRadioStreamMetadata()
            if let icy {
                value.icyTitle = (try? await icy.load(.stringValue)) ?? ""
            } else {
                value.title = try? await title?.load(.stringValue)
                value.artist = try? await artist?.load(.stringValue)
                value.album = try? await album?.load(.stringValue)
            }
            await MainActor.run { onMetadata?(value) }
        }
    }
}
#endif
