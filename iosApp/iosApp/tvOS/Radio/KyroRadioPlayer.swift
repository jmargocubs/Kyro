#if os(tvOS)
import AVFoundation
import MediaPlayer
import Nuke
import Observation
import OSLog
import UIKit

/// The Apple TV's one radio player. Adapted from the iPhone's `KyroRadioPlayer` (kyro/ios a0bca123):
/// the same playback machine (`KyroRadioPlaybackMachine`: three reconnects, startup timeout, stall
/// watchdogs), song details, provider now-playing, statistics and exclusivity. Apple TV differences:
///
/// - Plain-HTTP stream and playlist addresses go through `LiveTVStreamRelay` on the loopback
///   interface, because App Transport Security refuses them inside AVPlayer. A plain-HTTP HLS
///   playlist cannot be relayed (its relative segments would bypass the relay) and fails clearly.
/// - IPTV music plays through Live TV's engine pipeline (`KyroIPTVAudioEngine`, picture not shown) with Live TV's
///   direct-then-relay transport rule.
/// - No equalizer, Volume Leveling, ShazamKit or Music Choice screen text: the tvOS engine pin has
///   no audio shaping or metadata video tap, and recognition is not offered.
/// - The app has no background audio mode, so leaving the app pauses Radio (`appWillLeave`).
///   Returning shows the station paused, ready to play.
@MainActor @Observable
final class KyroRadioPlayer {
    static let shared = KyroRadioPlayer()

    /// Not observed: it is written on every transport event. Views read `status`.
    @ObservationIgnored private(set) var machine = KyroRadioPlaybackMachine()
    @ObservationIgnored let status = KyroRadioPlaybackStatus()
    /// Song and artist, when the stream, guide or station's service names one.
    private(set) var track: KyroRadioTrack?
    /// Album artwork for `track`, only after a confident match.
    private(set) var trackArtwork: URL?
    /// The full-screen player is open.
    var isShowingNowPlaying = false
    /// Marquee Experimental 8: the station just chosen while its address is still being looked up
    /// (IPTV channel, custom source or a favorite saved without its stream). The Lounge shows it,
    /// tuning, from the moment it is chosen; nil once the stream itself starts.
    private(set) var pendingStation: KyroRadioStation?
    /// The station the player should show: the one being tuned, otherwise the session's.
    var displayStation: KyroRadioStation? { pendingStation ?? station }
    var isResolving: Bool { pendingStation != nil }

    var station: KyroRadioStation? { status.station }
    var state: KyroRadioPlaybackState { status.state }
    var hasSession: Bool { status.hasSession }
    var isActive: Bool { status.isActive }
    var isPlaying: Bool { status.state == .playing }

    @ObservationIgnored private let library: KyroRadioLibrary
    @ObservationIgnored private let client: KyroRadioBrowserClient
    @ObservationIgnored private let relay = LiveTVStreamRelay.shared
    @ObservationIgnored private var relayURL: URL?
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
    @ObservationIgnored private var iptvEngine: KyroIPTVAudioEngine?
    @ObservationIgnored private var stallWatchdog: Task<Void, Never>?
    @ObservationIgnored private var artwork: MPMediaItemArtwork?
    @ObservationIgnored private var commandTargets: [(MPRemoteCommand, Any)] = []
    @ObservationIgnored private var commandBinding = UUID()
    @ObservationIgnored private var isBoundToSystemMedia = false
    @ObservationIgnored private weak var boundCommandCenter: MPRemoteCommandCenter?
    @ObservationIgnored private var waitingForIPTVAudio = false
    @ObservationIgnored private var audioClaim: AetherAudioSessionOwnership.Claim?
    @ObservationIgnored private var trackEntryID: UUID?
    @ObservationIgnored private var trackArtworkTask: Task<Void, Never>?
    @ObservationIgnored private var trackExpiry: Task<Void, Never>?
    @ObservationIgnored private var guideTask: Task<Void, Never>?
    @ObservationIgnored private var stationArtwork: MPMediaItemArtwork?
    @ObservationIgnored private var playingURL: URL?
    @ObservationIgnored private let songs: KyroRadioSongHistory
    @ObservationIgnored private let activity = KyroRadioActivityRecorder.shared
    @ObservationIgnored private var activityStation: KyroRadioActivityIdentity?
    @ObservationIgnored private var recordedCurrentStart = false
    @ObservationIgnored private var verifiedActivitySong: KyroRadioActivityIdentity.Song?
    @ObservationIgnored private var providerTask: Task<Void, Never>?
    @ObservationIgnored private var providerOwnsTrack = false
    @ObservationIgnored private var trackVerified = false
    @ObservationIgnored private var activityCheckpoint: Task<Void, Never>?
    /// Experimental 11 measurements: when the current tune started, and whether its first song
    /// and first album cover were already timed. Journal only (`radio metadata_timing`).
    @ObservationIgnored private var tuneStartedAt: TimeInterval?
    @ObservationIgnored private var timedFirstTrack = false
    @ObservationIgnored private var timedFirstArtwork = false
    /// Why the last start failed before the machine's own reasons apply (Apple TV transport rules).
    private(set) var transportNote: String?
    @ObservationIgnored private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.cubbiestream.kyro", category: "KyroRadio")

    static let startupTimeoutSeconds: UInt64 = 20
    static let iptvStallSeconds: UInt64 = 20
    static let streamStallSeconds: UInt64 = 25
    static let streamTrackLifetime: TimeInterval = 15 * 60

    init(library: KyroRadioLibrary? = nil, client: KyroRadioBrowserClient = .shared, songs: KyroRadioSongHistory? = nil) {
        self.library = library ?? .shared
        self.client = client
        self.songs = songs ?? .shared
        audioClaim = AetherAudioSessionOwnership.Claim(isHoldingAudio: { [weak self] in
            guard let self else { return false }
            return self.machine.isActive || (self.isBoundToSystemMedia && self.machine.retainsAudioForSystemTransport)
        })
        KyroPlaybackExclusivity.shared.register(self, source: .radio) { [weak self] in
            self?.yieldToOtherPlayback()
        }
        observeAudioSession()
        // The IPTV music library registers itself as the owner of IPTV favorites and history.
        _ = KyroIPTVMusicLibrary.shared
    }

    // MARK: Listener actions

    /// Marquee Experimental 8: a station chosen on any browsing surface tunes (once) and opens the
    /// Lounge at once. The current station opens without restarting.
    func choose(_ station: KyroRadioStation, in context: KyroRadioStationContext?) {
        let decision = KyroRadioSelection.decide(selected: station.id, sessionStationID: self.station?.id,
                                                 hasSession: hasSession, pendingStationID: pendingStation?.id)
        KyroLifecycleJournal.record("radio", "station_chosen", "decision=\(decision)")
        if decision.startsTune { KyroRadioStationNavigator.shared.play(station, in: context) }
        isShowingNowPlaying = true
    }

    func play(_ station: KyroRadioStation) {
        if self.station?.id == station.id, machine.isActive { isShowingNowPlaying = true; return }
        // The same choice again while its look-up runs: no second look-up, no second connection.
        if pendingStation?.id == station.id { return }
        transportNote = nil
        detailsTask?.cancel()
        pendingStation = nil
        if station.customSourceID != nil {
            if let current = KyroRadioCustomSources.shared.resolve(station) { start(current); return }
            pendingStation = station
            detailsTask = Task { [weak self] in
                await KyroRadioCustomSources.shared.hydrate(refresh: false)
                guard !Task.isCancelled, let self else { return }
                self.start(KyroRadioCustomSources.shared.resolve(station) ?? station)
            }
            return
        }
        guard station.playbackCandidates.isEmpty else { start(station); return }
        if station.iptv != nil {
            pendingStation = station
            let chosenAt = ProcessInfo.processInfo.systemUptime
            detailsTask = Task { [weak self] in
                let resolved = await KyroIPTVMusicLibrary.shared.resolvePlayback(channelID: station.id)
                guard !Task.isCancelled, let self else { return }
                // Experimental 8: the channel look-up before the engine's own trace (whose tune_ms
                // starts at engine load), so selection-to-audio can be split end to end.
                let lookupMS = Int((ProcessInfo.processInfo.systemUptime - chosenAt) * 1000)
                KyroLifecycleJournal.record("radio", "iptv_startup",
                                            "stage=channel_lookup_finished lookup_ms=\(lookupMS) found=\(resolved != nil)")
                if resolved == nil {
                    self.transportNote = "This channel isn’t in your provider’s current list. Refresh the provider in Live TV, then try again."
                }
                self.start(resolved ?? station)
            }
            return
        }
        // A favorite with only its ID and name: get its stream from Radio Browser (one request).
        let client = client
        pendingStation = station
        detailsTask = Task { [weak self] in
            let fresh = try? await client.stations(uuids: [station.id]).first { $0.id == station.id }
            guard let self, !Task.isCancelled else { return }
            if let fresh { self.library.refreshDetails([fresh]) }
            self.start(fresh ?? station)
        }
    }

    private func start(_ station: KyroRadioStation) {
        pendingStation = nil
        let isIHeart = station.customSourceID.flatMap { KyroRadioCustomSources.shared.source($0)?.usesIHeartServices } ?? false
        let station = KyroIHeartStreamOverride.playbackStation(station, usesIHeartServices: isIHeart)
        setActivityPlaying(false)
        recordedCurrentStart = false
        clearTrack(publish: false)
        artwork = nil
        stationArtwork = nil
        tuneStartedAt = ProcessInfo.processInfo.systemUptime
        timedFirstTrack = false
        timedFirstArtwork = false
        apply { $0.play(station) }
        loadArtwork(for: station)
    }

    func togglePlayPause() { apply { $0.togglePlayPause() } }
    func pause() { apply { $0.pause() } }
    func resume() { transportNote = nil; apply { $0.resume() } }

    func stop() {
        detailsTask?.cancel()
        pendingStation = nil
        artworkTask?.cancel()
        apply { $0.stop() }
        clearTrack(publish: false)
        artwork = nil
        stationArtwork = nil
        isShowingNowPlaying = false
        transportNote = nil
    }

    /// The viewer left the app. Without a background audio mode tvOS would cut the stream
    /// anyway; pausing keeps the station on screen, ready to play on return.
    func appWillLeave() {
        guard machine.isActive else { return }
        KyroLifecycleJournal.record("radio", "app_background_pause", "")
        pause()
    }

    private func yieldToOtherPlayback() {
        detailsTask?.cancel()
        pendingStation = nil
        guard machine.isActive || isBoundToSystemMedia else { return }
        apply { $0.yieldToOtherPlayback() }
        isShowingNowPlaying = false
        unbindSystemMedia()
        releaseAudioSessionIfIdle()
    }

    // MARK: Transitions

    private func apply(_ transition: (inout KyroRadioPlaybackMachine) -> [KyroRadioPlaybackMachine.Effect]) {
        let beforeMachine = machine
        let before = machine.state
        let effects = transition(&machine)
        status.publish(machine)
        if machine.isActive, !before.isActive { KyroPlaybackExclusivity.shared.begin(self, source: .radio) }
        for effect in effects { perform(effect) }
        if machine.state != before {
            logger.info("radio state \(String(describing: self.machine.state), privacy: .public)")
        }
        if machine != beforeMachine { updateSystemMedia() }
    }

    private func perform(_ effect: KyroRadioPlaybackMachine.Effect) {
        switch effect {
        case .recordStart:
            guard let station, station.iptv == nil, station.customSourceID == nil else { return }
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
                // A plain-HTTP playlist is read through the relay too.
                let fetchURL = await self.reachable(url) ?? url
                guard let resolved = try? await self.client.resolvePlaylist(fetchURL) else {
                    guard !Task.isCancelled else { return }
                    self.apply { $0.playerFailed(generation: generation) }
                    return
                }
                streamURL = resolved
            }
            guard !Task.isCancelled, generation == self.machine.generation else { return }
            switch KyroRadioTransport.plan(for: streamURL, isHLS: station.isHLS) {
            case .direct:
                self.startPlayer(streamURL, generation: generation)
            case .relay:
                guard let relayed = await self.reachable(streamURL), !Task.isCancelled,
                      generation == self.machine.generation else {
                    if !Task.isCancelled { self.apply { $0.playerFailed(generation: generation) } }
                    return
                }
                self.startPlayer(relayed, generation: generation)
            case .refused:
                self.transportNote = "This station streams over an insecure address that Apple TV can’t play."
                self.journal("refused_cleartext_hls", generation: generation)
                self.apply { $0.playerFailed(generation: generation, reason: .unsupportedFormat) }
            }
        }
    }

    /// The loopback relay address for a plain-HTTP origin, or nil when it can't be relayed.
    private func reachable(_ url: URL) async -> URL? {
        guard LiveTVTransportPolicy.requiresRelay(url) else { return nil }
        if let relayURL { relay.release(relayURL) }
        guard let address = try? await relay.url(for: url) else { return nil }
        relayURL = address
        return address
    }

    // MARK: IPTV

    private func startIPTV(_ url: URL, generation: Int) {
        playingURL = url
        journal("start", generation: generation)
        guard let source = station?.iptv else { return }
        activateAudioSession()
        let engine = iptvEngine ?? makeIPTVEngine()
        armStartupTimeout(generation: generation)
        engine.load(url, channelID: source.channelID, collection: source.collection, generation: generation)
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
        case .waiting:
            setActivityPlaying(false)
            stopXMPlaylistIfNeeded()
            if machine.state == .playing, !waitingForIPTVAudio {
                waitingForIPTVAudio = true
                publishNowPlayingInfo()
            }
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
        case .providerUnavailable(let message):
            transportNote = message
            apply { $0.providerUnavailable(generation: generation) }
        case .inactive:
            setActivityPlaying(false)
            stopXMPlaylistIfNeeded()
        }
    }

    // MARK: AVPlayer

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
        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = true
        self.player = player
        observations = [
            item.observe(\.status, options: [.new]) { [weak self] item, _ in
                let status = item.status
                Task { @MainActor in
                    guard let self, generation == self.machine.generation, status == .failed else { return }
                    let error = item.error as NSError?
                    let httpStatus = item.errorLog()?.events.last?.errorStatusCode
                    self.journal("item_failed", generation: generation, detail:
                        (error.map { "\($0.domain)-\($0.code)" } ?? "unknown") + (httpStatus.map { " status=\($0)" } ?? ""))
                    if error?.domain == NSURLErrorDomain, error?.code == NSURLErrorAppTransportSecurityRequiresSecureConnection {
                        self.transportNote = "This station redirects to an insecure address that Apple TV can’t play."
                    }
                    let reason: KyroRadioPlaybackError = httpStatus == 404 || httpStatus == 410
                        || (error?.domain == NSURLErrorDomain && error?.code == NSURLErrorFileDoesNotExist)
                        ? .streamMissing : .streamFailed
                    self.apply { $0.playerFailed(generation: generation, reason: reason) }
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

    private func armStartupTimeout(generation: Int, allowsCompatibility: Bool = true) {
        startupTimeout?.cancel()
        startupTimeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.startupTimeoutSeconds * 1_000_000_000)
            guard !Task.isCancelled, let self, generation == self.machine.generation,
                  self.machine.state != .playing else { return }
            if allowsCompatibility, self.station?.iptv != nil,
               self.iptvEngine?.retryCompatibility(generation: generation) == true {
                self.armStartupTimeout(generation: generation, allowsCompatibility: false)
                return
            }
            self.journal("startup_timeout", generation: generation)
            self.apply { $0.playerFailed(generation: generation) }
        }
    }

    private func tearDownPlayer() {
        setActivityPlaying(false)
        waitingForIPTVAudio = false
        // A rebuilt or paused connection says nothing about what plays next.
        clearTrack(publish: false)
        playingURL = nil
        loadTask?.cancel()
        loadTask = nil
        startupTimeout?.cancel()
        startupTimeout = nil
        stallWatchdog?.cancel()
        stallWatchdog = nil
        providerTask?.cancel()
        providerTask = nil
        providerOwnsTrack = false
        iptvEngine?.stop(releaseAudioSession: false)
        if !machine.state.isReconnecting { reconnectTask?.cancel() }
        observations.forEach { $0.invalidate() }
        observations = []
        itemNotifications.forEach(NotificationCenter.default.removeObserver)
        itemNotifications = []
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        metadataOutput = nil
        metadataDelegate = nil
        // The connection is closed: forget its relay route.
        if let relayURL { relay.release(relayURL) }
        relayURL = nil
    }

    // MARK: Listening time (statistics)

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

    // MARK: Song details

    private func receiveStreamMetadata(_ value: KyroRadioStreamMetadata) {
        guard let station, machine.isActive else { return }
        // The station's own now-playing service wins over in-band titles while it answers.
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

    /// Makes `next` the current song unless it is the same song. A listing (XMPlaylist) is shown
    /// but never counted in Recently Played Songs or statistics.
    private func adopt(_ next: KyroRadioTrack, expiresAt: Date, verified: Bool = true) {
        guard let station else { return }
        let verified = verified && next.source != .providerListing
        scheduleTrackExpiry(at: expiresAt)
        if let track, track.identity == next.identity {
            if (track.album == nil && next.album != nil) || (track.source == .providerListing && next.source != .providerListing) {
                self.track = next
                publishNowPlayingInfo()
            }
            if verified, !trackVerified {
                trackVerified = true
                verifiedActivitySong = .init(next)
                updateActivityTrack()
                recordSong(next, station: station)
            }
            return
        }
        trackVerified = verified
        verifiedActivitySong = verified ? .init(next) : nil
        updateActivityTrack()
        trackArtworkTask?.cancel()
        trackArtwork = nil
        artwork = stationArtwork
        track = next
        logger.info("radio track source=\(next.source.rawValue, privacy: .public) artist=\(next.artist != nil) album=\(next.album != nil)")
        recordMetadataTiming(first: &timedFirstTrack, event: "track", source: next.source.rawValue)
        trackEntryID = nil
        if verified { recordSong(next, station: station) }
        publishNowPlayingInfo()
        let entryID = trackEntryID
        let identity = next.identity
        // No album cover is fetched or looked up while covers are off; the station artwork stays.
        guard KyroRadioAlbumArtPolicy.isEnabled else { return }
        if let supplied = next.artworkURL {
            trackArtworkTask = Task { [weak self] in await self?.showArtwork(supplied, entryID: entryID, identity: identity) }
            return
        }
        if next.source == .providerListing { return }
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
        guard next.source != .providerListing, KyroRadioTrackSettings.shared.preferences.recordSongs else { return }
        trackEntryID = songs.record(next, stationID: station.id, stationName: KyroRadioStationPresentation.title(station),
                                    sourceTitle: station.customSourceName ?? station.iptv?.collection.title ?? "Internet Radio",
                                    confirmedVisual: false)?.id
    }

    private func showArtwork(_ url: URL, entryID: UUID?, identity: String) async {
        guard track?.identity == identity else { return }
        let url = KyroRadioArtworkAddress.secure(url) ?? url
        trackArtwork = url
        if let entryID = entryID ?? trackEntryID { songs.update(entryID, artwork: url, resolved: nil) }
        guard let image = try? await ImagePipeline.shared.image(for: url), !Task.isCancelled,
              track?.identity == identity else { return }
        artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        publishNowPlayingInfo()
        recordMetadataTiming(first: &timedFirstArtwork, event: "artwork", source: track?.source.rawValue ?? "unknown")
    }

    /// Journal: milliseconds from choosing the station to its first song or first album cover, and
    /// each later track change. Source kind only; never a station, song or address.
    private func recordMetadataTiming(first: inout Bool, event: String, source: String) {
        guard let started = tuneStartedAt else { return }
        let ms = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
        let kind = station?.iptv.map { $0.collection.rawValue } ?? (station?.customSourceID != nil ? "custom" : "internet")
        KyroLifecycleJournal.record("radio", "metadata_timing",
                                    "event=\(first ? event + "_change" : "first_" + event) ms=\(ms) source=\(source) station_kind=\(kind)")
        first = true
    }

    // MARK: Provider now playing

    private func stopXMPlaylistIfNeeded() {
        guard station?.iptv?.collection == .siriusXM else { return }
        providerTask?.cancel()
        providerTask = nil
        if track?.source == .providerListing { clearTrack(publish: true) }
    }

    /// SiriusXM channels: XMPlaylist's listing for the station, shown as unconfirmed and never
    /// counted. One request at a time, with the client's own back-off, only while playing.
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
                var outcome = result.reason
                if self.isPlaying, !self.waitingForIPTVAudio,
                   self.track == nil || self.track?.source == .providerListing {
                    if let listing = result.listing, listing.expires > Date() {
                        self.adopt(listing.track, expiresAt: listing.expires, verified: false)
                        outcome = "adopted"
                    } else {
                        if result.listing != nil { outcome = "expired_before_adoption" }
                        if self.track?.source == .providerListing, !["backoff", "in_flight"].contains(outcome) {
                            self.clearTrack(publish: true)
                        }
                    }
                } else if result.listing != nil {
                    outcome = !self.isPlaying || self.waitingForIPTVAudio ? "playback_not_ready" : "higher_priority_track"
                }
                KyroLifecycleJournal.record("radio", "xmplaylist", "outcome=\(outcome) verified=0")
                try? await Task.sleep(for: .seconds(min(result.delay, 86_400)))
            }
        }
    }

    /// iHeartRadio stations: iHeart's own now-playing service, once per song (just after the
    /// reported end), only while this station plays.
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
                    self.providerOwnsTrack = false
                    self.journal("provider_unavailable", generation: self.machine.generation)
                    return
                }
                if failures == 0 {
                    if let answer {
                        let end = answer.end.map { $0.addingTimeInterval(5) } ?? Date().addingTimeInterval(4 * 60)
                        self.adopt(answer.track, expiresAt: max(end, Date().addingTimeInterval(20)))
                    } else if self.track?.source == .provider {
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

    /// Playback evidence for device checks: source kind and event only, never a station name,
    /// address or title.
    private func journal(_ event: String, generation: Int, detail: String? = nil) {
        guard generation == machine.generation, let station else { return }
        let kind = station.iptv != nil ? "iptv" : station.customSourceID != nil ? "custom" : "internet"
        let ext = playingURL?.pathExtension.lowercased()
        let format = (ext == "m3u8" || station.isHLS) ? "hls"
            : ["aac", "mp3", "pls", "m3u"].first { $0 == ext || (ext == "" && $0 == station.codec.lowercased()) } ?? "other"
        let relayed = playingURL?.host == "127.0.0.1" ? 1 : 0
        KyroLifecycleJournal.record("radio", "player_\(event)",
            "source=\(kind) format=\(format) relay=\(relayed) attempt=\(machine.reconnectAttempts)" + (detail.map { " detail=\($0)" } ?? ""))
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
            if wasGuide, self.machine.state == .playing { self.scheduleGuideCheck(after: 1, retryIfMissing: false) }
        }
    }

    /// The programme on now for an IPTV music channel, from Live TV's guide. Nil without one.
    var currentProgramme: (title: String, endsAt: Date)? {
        guard let station, let channel = KyroIPTVMusicLibrary.shared.liveChannel(for: station),
              let program = LiveTVService.shared.programPair(for: channel).current else { return nil }
        return (program.title, program.endsAt)
    }

    /// IPTV music: the guide's current entry, when it names one song. Checked when audio starts,
    /// once more if the guide wasn't loaded yet, and at each entry's end. Never polled.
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
            let names = [station.name, KyroRadioStationPresentation.title(station), station.iptv?.collection.title ?? "",
                         station.iptv?.category ?? ""]
            if let song = KyroRadioTrackParser.guide(title: program.title, duration: program.endsAt.timeIntervalSince(program.startsAt),
                                                      channelNames: names) {
                KyroLifecycleJournal.record("radio", "iptv_guide", "source=\(source) entry=1 song=1")
                self.adopt(song, expiresAt: program.endsAt)
            } else if self.track?.source != .guide {
                KyroLifecycleJournal.record("radio", "iptv_guide", "source=\(source) entry=1 song=0")
                let remaining = program.endsAt.timeIntervalSinceNow
                if remaining > 0, remaining < 2 * 3_600 { self.scheduleGuideCheck(after: remaining + 1, retryIfMissing: false) }
            }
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

    // MARK: System Now Playing (not verified on Apple TV hardware)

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
        iptvEngine?.setNowPlayingInfo([:])
        SharedNowPlayingArbiter.shared.releaseSharedCenters(self)
    }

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
        add(center.nextTrackCommand) { _ in KyroRadioStationNavigator.shared.step(1) }
        add(center.previousTrackCommand) { _ in KyroRadioStationNavigator.shared.step(-1) }
        center.stopCommand.isEnabled = false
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
        if let center = boundCommandCenter, center !== MPRemoteCommandCenter.shared() {
            SharedNowPlayingArbiter.disableTransportCommands(on: center)
            center.previousTrackCommand.isEnabled = false
        }
        boundCommandCenter = nil
    }

    private func publishNowPlayingInfo() {
        guard isBoundToSystemMedia, SharedNowPlayingArbiter.shared.isCurrentClaimant(self), let station else { return }
        if boundCommandCenter !== routeCommandCenter {
            removeCommandTargets()
            registerCommandTargets()
        } else {
            updateStationCommands()
        }
        let isPlayingAudio = machine.state == .playing && !waitingForIPTVAudio
        let text = KyroRadioNowPlayingText.make(station: station, track: track)
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: text.title,
            MPMediaItemPropertyArtist: text.artist,
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let album = text.album { info[MPMediaItemPropertyAlbumTitle] = album }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        switch nowPlayingRoute {
        case .engineSession:
            iptvEngine?.setNowPlayingInfo(info)
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        case .sharedCenters:
            info[MPNowPlayingInfoPropertyPlaybackRate] = isPlayingAudio ? 1.0 : 0.0
            info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0
            iptvEngine?.setNowPlayingInfo(station.iptv != nil ? info : [:])
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        }
    }

    private func loadArtwork(for station: KyroRadioStation) {
        artworkTask?.cancel()
        guard let url = station.favicon.flatMap(KyroRadioArtworkAddress.secure) else { return }
        artworkTask = Task { [weak self] in
            guard let image = try? await ImagePipeline.shared.image(for: url),
                  !Task.isCancelled, let self, self.station?.id == station.id else { return }
            let logo = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            self.stationArtwork = logo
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
    var icyTitle: String?
    var title: String?
    var artist: String?
    var album: String?
}

/// Receives the stream's timed metadata (Shoutcast/Icecast `StreamTitle`, HLS ID3 title, artist
/// and album) on the main queue.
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
            let loaded = value
            await MainActor.run { onMetadata?(loaded) }
        }
    }
}
#endif
