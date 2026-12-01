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
    @ObservationIgnored private var historyDay: Int?
    @ObservationIgnored private var startedAutomatically = false
    // Build 145: audio processing and skipping.
    /// Ad, sponsor and promotion segments for the current audio version.
    private(set) var skipSegments: [PodcastSkipSegment] = []
    /// A brief "Skipped" message with Undo.
    private(set) var skipNotice: PodcastSkipNotice?
    /// Whether the current item runs through the audio processor.
    private(set) var audioProcessing = false
    /// Start of an ad segment being marked, if any.
    private(set) var markStart: Double?
    // Build 146: runtime facts for the status view, and mark version safety.
    /// Fingerprint of the playing downloaded file, once needed and computed.
    private(set) var audioIdentity: String?
    /// Marks made during this playback; safe to apply to this same audio.
    private(set) var sessionMarks: Set<UUID> = []
    /// Whether the chapter search for the current episode has finished.
    private(set) var segmentsLoaded = false
    /// Segments skipped since Kyro opened.
    private(set) var skipTally = PodcastSkipTally()
    private(set) var audioTapFailed = false
    @ObservationIgnored private var playingURL: URL?
    @ObservationIgnored private var identityTask: Task<Void, Never>?
    @ObservationIgnored private var chapterSegments: [PodcastSkipSegment] = []
    /// Same-length marks that can't be verified: offered, never auto-skipped.
    @ObservationIgnored private var unverifiedSegments: [PodcastSkipSegment] = []
    @ObservationIgnored private var offeredSegments: Set<String> = []
    /// Build 146: the listener marked the playing episode played. Later
    /// checkpoints keep it listened instead of writing `played: false`.
    @ObservationIgnored private var markedPlayed = false
    @ObservationIgnored private var audioContext = PodcastAudioTapContext()
    @ObservationIgnored private var audioMixAttached = false
    @ObservationIgnored private var trimmer = PodcastSilenceTrimmer()
    @ObservationIgnored private var trimTimer: DispatchSourceTimer?
    @ObservationIgnored private var appliedRate: Double = 0
    @ObservationIgnored private var activityMeter = PodcastActivityMeter()
    @ObservationIgnored private var activityEpisode: PodcastActivityEpisode?
    @ObservationIgnored private var activityBatch = PodcastActivityBatch()
    @ObservationIgnored private var activityFlush = ProcessInfo.processInfo.systemUptime
    @ObservationIgnored private var activityCalendar = PodcastActivityDay.calendar()
    @ObservationIgnored private var activityEpoch = UUID()
    @ObservationIgnored private var skipLedger = PodcastActivitySkipLedger()
    @ObservationIgnored private var noticeCredit: SkipCredit?
    @ObservationIgnored private var measuredSilenceSaved = 0.0
    @ObservationIgnored private var suppressedSegments: Set<String> = []
    @ObservationIgnored private var outroSuppressed = false
    @ObservationIgnored private var segmentsTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var automaticFailures = 0
    static let maxAutomaticFailures = 3

    // MARK: Build 145 audio processing

    private var showID: String? { current?.episode.showID }
    /// The saved profile; `applyAudioSettings` plays `forPlayback`.
    var audioProfile: PodcastAudioProfile { KyroPodcastAutomation.shared.audioProfile(for: showID).forPlayback }
    var skipPolicy: PodcastSkipPolicy { KyroPodcastAutomation.shared.skipPolicy(for: showID) }

    /// Applies the current profile to the playing item. Attaches the tap the
    /// first time processing is needed; never rebuilds the player.
    func applyAudioSettings() {
        guard let item = engine.currentItem, let asset = item.asset as? AVURLAsset else { return }
        let profile = audioProfile
        audioContext.parameters = .init(voiceBoost: profile.voiceBoost, normalize: profile.normalize,
                                        meterSilence: profile.trimSilence != .off)
        if profile.needsTap, !audioMixAttached, PodcastAudioTap.supports(asset.url) {
            audioMixAttached = true
            let expected = generation
            let context = audioContext
            Task { [weak self] in
                guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
                      let mix = PodcastAudioTap.audioMix(for: track, context: context) else {
                    if let self, self.generation == expected { self.audioTapFailed = true }
                    self?.journal("audio_tap", "unavailable")
                    return
                }
                guard let self, self.generation == expected, self.engine.currentItem === item else { return }
                item.audioMix = mix
                self.audioProcessing = true
                let saved = KyroPodcastAutomation.shared.audioProfile(for: self.showID).trimSilence
                self.journal("audio_tap", "attached voice=\(profile.voiceBoost) normalize=\(profile.normalize) trim=\(profile.trimSilence.rawValue)"
                             + (saved != profile.trimSilence ? " trim_saved=\(saved.rawValue) trim_suspended=1" : ""))
            }
        }
        if profile.trimSilence != .off, wantsPlayback { startTrimTimer() } else { stopTrimTimer() }
    }

    /// Whether processing works for an address: HLS playlists are not tapped.
    func audioProcessingSupported(for entry: PodcastEntry) -> Bool {
        let url = KyroPodcastDownloads.shared.localURL(for: entry) ?? entry.episode.media
        return PodcastAudioTap.supports(url)
    }

    func audioStatus() -> PodcastAudioStatus {
        let supported = playingURL.map(PodcastAudioTap.supports) ?? true
        return .init(enabled: audioProfile.needsTap, hasEpisode: current != nil && hasSession,
                     supported: supported && !audioTapFailed && !audioContext.rejectedFormat,
                     playing: isAdvancing, processedRecently: audioContext.processed(within: 1.5))
    }

    /// The loudness adjustment the processor is applying now, in dB.
    var normalizationGain: Float { audioContext.meter.normalizationGain }
    /// True while Trim Silence is speeding through a pause.
    var isTrimmingNow: Bool { trimTimer != nil && trimmer.boosting }
    /// Listening time Trim Silence has saved since Kyro opened.
    var sessionSilenceSaved: Double { measuredSilenceSaved }
    /// AirPlay video output plays on the receiver, past the local processor.
    var isExternalPlayback: Bool { hasSession && engine.isExternalPlaybackActive }

    /// Ten checks a second, only while Trim Silence is on and audio plays.
    private func startTrimTimer() {
        guard trimTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.1, repeating: 0.1, leeway: .milliseconds(20))
        timer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.trimTick() } }
        timer.resume()
        trimTimer = timer
    }

    private func stopTrimTimer() {
        trimTimer?.cancel()
        trimTimer = nil
        trimmer.reset()
        if appliedRate != 0, wantsPlayback, hasReadyItem, !clock.seeking {
            setPlaybackRate(effectiveSpeed)
        }
        appliedRate = 0
    }

    private func trimTick() {
        guard wantsPlayback, hasReadyItem, !clock.seeking, isAdvancing, audioProcessing else { return }
        let base = effectiveSpeed
        let rate = trimmer.rate(mode: audioProfile.trimSilence, baseSpeed: base, silentFor: audioContext.meter.silentFor)
        if rate != (appliedRate == 0 ? base : appliedRate) {
            setPlaybackRate(rate, base: base, trimming: rate > base)
            appliedRate = rate
            publishSystemMedia()
        }
    }

    // MARK: Device-local listening activity

    private struct SkipCredit {
        let id: UUID
        let kind: PodcastActivitySkip
        let day: Int
        let seconds: Double
    }

    private func setPlaybackRate(_ rate: Double, base: Double? = nil, trimming: Bool = false) {
        measurePlayback()
        engine.rate = Float(rate)
        activityMeter.reset()
        measurePlayback(rate: rate, base: base ?? rate, trimming: trimming)
    }

    private var activityCanAdvance: Bool {
        wantsPlayback && hasReadyItem && !clock.seeking && !didReachEnd && engine.timeControlStatus == .playing
    }

    private func measurePlayback(position: Double? = nil, allowEnd: Bool = false, rate: Double? = nil,
                                 base: Double? = nil, trimming: Bool? = nil) {
        guard let episode = activityEpisode, let current else { return }
        let now = Date()
        let uptime = ProcessInfo.processInfo.systemUptime
        let cursor = position ?? engine.currentTime().seconds
        let base = base ?? effectiveSpeed
        let observedRate = Double(engine.rate)
        let playbackRate = observedRate > 0 ? observedRate : rate ?? base
        let allowed = activityCanAdvance || (allowEnd && wantsPlayback && hasReadyItem && !clock.seeking)
        guard let sample = activityMeter.sample(uptime: uptime, position: cursor, rate: playbackRate, base: base,
                                                trimming: trimming ?? (appliedRate > base && audioProcessing),
                                                advancing: allowed) else { return }
        measuredSilenceSaved += sample.silence
        let start = now.addingTimeInterval(-sample.elapsed)
        for (day, fraction) in PodcastActivityDay.portions(ending: now, elapsed: sample.elapsed, calendar: activityCalendar) {
            activityBatch.add(.init(sample, fraction: fraction), day: day, episode: episode, recorded: start)
        }
        let day = PodcastActivityDay.key(now, calendar: activityCalendar)
        if historyDay != day {
            historyDay = day
            library.recordStart(current, at: now)
        }
        if uptime - activityFlush >= 30 { flushActivity() }
    }

    func flushActivity() {
        guard !activityBatch.isEmpty else { return }
        PodcastActivityStore.shared.submit(activityBatch)
        activityBatch = PodcastActivityBatch()
        activityFlush = ProcessInfo.processInfo.systemUptime
    }

    func clearListeningStatistics() async throws {
        flushActivity()
        activityEpoch = UUID()
        activityMeter.discontinuity()
        skipLedger = PodcastActivitySkipLedger()
        noticeCredit = nil
        try await PodcastActivityStore.shared.clear()
        measuredSilenceSaved = 0
        if KyroPodcastAutomation.shared.timeSaved > 0 { KyroPodcastAutomation.shared.resetTimeSaved() }
    }

    private func creditSkip(_ id: UUID, kind: PodcastActivitySkip, from: Double,
                            to: Double, speed: Double) -> SkipCredit? {
        guard let episode = activityEpisode else { return nil }
        let seconds = skipLedger.claim(id, from: from, to: to) / max(0.5, speed)
        guard seconds > 0 else { return nil }
        let now = Date()
        let day = PodcastActivityDay.key(now, calendar: activityCalendar)
        activityBatch.add(.init(skip: kind, seconds: seconds), day: day, episode: episode, recorded: now)
        return SkipCredit(id: id, kind: kind, day: day, seconds: seconds)
    }

    // MARK: Build 145 skipping

    /// Chapters inside the file, the feed's chapters JSON when it fits this
    /// audio, and segments the listener marked on this audio version.
    private func loadSegments(_ expected: UUID) {
        guard let current, let asset = engine.currentItem?.asset else { return }
        let duration = clock.duration
        let chaptersURL = current.episode.chaptersURL
        segmentsLoaded = false
        reloadMarkedSegments()
        if !KyroPodcastSegmentStore.shared.segments(for: current.id, duration: duration).isEmpty { loadAudioIdentity() }
        segmentsTask?.cancel()
        segmentsTask = Task { [weak self] in
            var chapters: [PodcastSkipSegment] = []
            if let groups = try? await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: Locale.preferredLanguages) {
                var embedded: [PodcastChapterClassifier.Chapter] = []
                for group in groups.prefix(300) {
                    let start = group.timeRange.start.seconds, end = group.timeRange.end.seconds
                    guard start.isFinite else { continue }
                    let item = group.items.first { $0.commonKey == .commonKeyTitle }
                    let title = (try? await item?.load(.stringValue)).flatMap { $0 } ?? ""
                    embedded.append(.init(start: start, title: title, end: end.isFinite ? end : nil))
                }
                chapters = PodcastChapterClassifier.segments(embedded, duration: duration, source: .embeddedChapter)
            }
            if chapters.isEmpty, let chaptersURL,
               let list = try? await PodcastFeedService.shared.chapters(at: chaptersURL) {
                let feed = list.map { PodcastChapterClassifier.Chapter(start: $0.startTime, title: $0.title ?? "", end: nil) }
                chapters = PodcastChapterClassifier.segments(feed, duration: duration, source: .feedChapter)
            }
            guard let self, !Task.isCancelled, self.generation == expected else { return }
            self.chapterSegments = chapters
            self.segmentsLoaded = true
            self.reloadMarkedSegments()
        }
    }

    func reloadMarkedSegments() {
        guard let current else { return }
        var verified: [PodcastSkipSegment] = [], unverified: [PodcastSkipSegment] = []
        for mark in KyroPodcastSegmentStore.shared.segments(for: current.id, duration: clock.duration) {
            switch mark.trust(duration: clock.duration, current: audioIdentity, session: sessionMarks) {
            case .verified: verified.append(mark.segment)
            case .unverified: unverified.append(mark.segment)
            case .otherVersion: break
            }
        }
        unverifiedSegments = unverified
        skipSegments = (chapterSegments + verified).sorted { $0.start < $1.start }
    }

    /// Fingerprints the playing download, off the main thread and only when a
    /// mark needs it. Streams have no fingerprint.
    private func loadAudioIdentity() {
        guard audioIdentity == nil, identityTask == nil, let url = playingURL, url.isFileURL, let current else { return }
        let expected = generation
        identityTask = Task { [weak self] in
            let value = await Task.detached(priority: .utility) { PodcastAudioIdentity.fingerprint(file: url) }.value
            guard let self, !Task.isCancelled, self.generation == expected, let value else { return }
            self.audioIdentity = value
            for id in self.sessionMarks {
                KyroPodcastSegmentStore.shared.verify(episodeID: current.id, id: id, audioID: value)
            }
            self.reloadMarkedSegments()
        }
    }

    /// The listener confirms a mark belongs to the playing download.
    func confirmMark(_ id: UUID) {
        guard let current, let audioIdentity else { return }
        KyroPodcastSegmentStore.shared.verify(episodeID: current.id, id: id, audioID: audioIdentity)
        reloadMarkedSegments()
    }

    /// Offers, once per playback, to skip a mark that can't be verified.
    private func offerSkip(at position: Double) {
        let policy = skipPolicy
        guard policy.segmentsEnabled, let segment = unverifiedSegments.first(where: {
            policy.kinds.contains($0.kind) && !offeredSegments.contains($0.id) && !suppressedSegments.contains($0.id)
                && $0.contains(position) && $0.end - position > 1
        }) else { return }
        offeredSegments.insert(segment.id)
        showNotice(.init(title: "Marked \(segment.kind.noticeTitle) · Unverified", undo: segment.end,
                         segmentID: segment.id, offer: true))
    }

    private func checkSkips(_ position: Double) {
        guard activityCanAdvance else { return }
        switch skipPolicy.action(at: position, duration: clock.duration, segments: skipSegments,
                                 suppressed: suppressedSegments, outroSuppressed: outroSuppressed) {
        case .none: offerSkip(at: position)
        case .skip(let segment):
            // Each segment is skipped once per playback; Undo or a manual seek
            // into it keeps it audible, so the player never loops.
            suppressedSegments.insert(segment.id)
            performSkip(to: segment.end, kind: .ad, source: segment.source,
                        notice: .init(title: "Skipped \(segment.kind.noticeTitle)", undo: segment.start,
                                      segmentID: segment.id))
        case .finish:
            outroSuppressed = true
            let from = engine.currentTime().seconds
            // This transition intentionally terminates the item rather than
            // seeking; the unplayed tail is credited only at that transition.
            measurePlayback(position: from)
            journal("skip", "outro")
            engine.pause()
            ended(outroFrom: from)
        }
    }

    private func performSkip(to target: Double, kind: PodcastActivitySkip, source: PodcastSegmentSource? = nil,
                             notice: PodcastSkipNotice? = nil) {
        let cursor = engine.currentTime().seconds
        let from = kind == .intro && cursor.isFinite ? max(cursor, initialPosition) : cursor
        let speed = effectiveSpeed
        let epoch = activityEpoch
        let id = notice?.id ?? UUID()
        seekReady(target, boundary: cursor) { [weak self] landed in
            guard let self, landed > from, abs(landed - target) <= 0.35 else { return }
            let credit = self.activityEpoch == epoch
                ? self.creditSkip(id, kind: kind, from: from, to: landed, speed: speed) : nil
            if credit != nil { self.flushActivity() }
            if let source { self.skipTally.skipped(source) }
            self.journal("skip", source?.rawValue ?? "intro")
            if let notice { self.showNotice(notice, credit: credit) }
        }
    }

    private func showNotice(_ notice: PodcastSkipNotice, credit: SkipCredit? = nil) {
        skipNotice = notice
        noticeCredit = credit
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, self?.skipNotice?.id == notice.id else { return }
            self?.dismissNotice()
        }
    }

    /// Returns to the skipped audio and keeps it audible this time.
    func undoSkip() {
        guard let notice = skipNotice, !notice.offer, hasReadyItem else { return }
        if let id = notice.segmentID { suppressedSegments.insert(id) }
        let credit = noticeCredit
        let epoch = activityEpoch
        dismissNotice()
        seekReady(notice.undo) { [weak self] landed in
            guard let self, abs(landed - notice.undo) <= 0.35 else { return }
            if notice.segmentID != nil { self.skipTally.undone += 1 }
            guard self.activityEpoch == epoch, let credit, let episode = self.activityEpisode else { return }
            self.skipLedger.undo(credit.id)
            self.activityBatch.add(.init(skip: credit.kind, seconds: -credit.seconds), day: credit.day, episode: episode)
            self.flushActivity()
        }
    }

    /// Skips an unverified mark because the listener asked to.
    func acceptSkipOffer() {
        guard let notice = skipNotice, notice.offer, hasReadyItem else { return }
        dismissNotice()
        // A late tap, after the segment passed, never jumps backwards.
        guard clock.position < notice.undo else { return }
        performSkip(to: notice.undo, kind: .ad, source: .manual)
    }

    func dismissNotice() { skipNotice = nil; noticeCredit = nil }

    // Marking an ad by hand: start, then end, at the current position.
    func markAdStart() {
        guard hasReadyItem else { return }
        markStart = clock.position
        loadAudioIdentity()
    }
    func cancelMark() { markStart = nil }

    @discardableResult
    func markAdEnd() -> Bool {
        guard let start = markStart, let current, clock.duration > 0 else { return false }
        markStart = nil
        let id = UUID()
        guard KyroPodcastSegmentStore.shared.add(episodeID: current.id, start: start, end: clock.position,
                                                 duration: clock.duration, id: id, audioID: audioIdentity) else { return false }
        sessionMarks.insert(id)
        reloadMarkedSegments()
        return true
    }

    var currentDuration: Double { clock.duration }
    var currentPosition: Double { clock.position }

    /// Build 143: device evidence for Background and Lock Screen reports. One
    /// line per transition (never per tick) in the existing lifecycle journal.
    /// Build 161: what the listener's "Report Audio Glitch" records. Position,
    /// speed, source, processing and output route only; never audio.
    var audioSummary: String {
        let saved = KyroPodcastAutomation.shared.audioProfile(for: showID)
        let profile = audioProfile
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue).joined(separator: "+")
        let source = playingURL?.isFileURL == true ? "download" : "stream"
        return "source=\(source) speed=\(effectiveSpeed) rate=\(engine.rate) voice=\(profile.voiceBoost) normalize=\(profile.normalize)"
            + " trim=\(profile.trimSilence.rawValue) trim_saved=\(saved.trimSilence.rawValue) tap=\(audioProcessing)"
            + " gain=\(String(format: "%.1f", audioContext.meter.normalizationGain)) output=\(outputs)"
    }

    /// Build 161: the listener marks the moment they heard a glitch.
    func reportGlitch() {
        guard hasSession else { return }
        let item = engine.currentItem
        let stalls = item?.accessLog()?.events.reduce(0) { $0 + $1.numberOfStalls } ?? 0
        let errors = item?.errorLog()?.events.count ?? 0
        let buffered = item?.loadedTimeRanges.first.map { Int(CMTimeGetSeconds(CMTimeRangeGetEnd($0.timeRangeValue)) - clock.position) } ?? -1
        journal("glitch_marked", "at=\(Int(clock.position)) episode=\(current?.id.suffix(12) ?? "-") stalls=\(stalls) errors=\(errors) ahead=\(buffered)s \(audioSummary)")
    }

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
        KyroPodcastLibrary.shared.onMark = { [weak self] entry, played in
            guard let self, self.current?.id == entry.id else { return }
            self.markedPlayed = played
            // Mark Unplayed resets the saved position to 0; keep the playing
            // episode's real position instead.
            if !played { self.save(publish: true) }
        }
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
        KyroWidgetPublisher.shared.invalidate()
        activityEpisode = PodcastActivityEpisode(entry)
        hasSession = true
        didReachEnd = false
        hasReadyItem = false
        historyDay = nil
        markedPlayed = false
        initialPosition = library.resumePosition(for: entry.id)
        lastSavedPosition = initialPosition
        clock.duration = entry.episode.duration ?? 0
        clock.position = PodcastProgress.clamped(initialPosition, duration: clock.duration)
        clock.seeking = false
        library.removeFromQueue(entry.id)
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        // Pitch-preserving speed (unchanged since Build 133).
        item.audioTimePitchAlgorithm = .timeDomain
        audioContext = PodcastAudioTapContext()
        audioMixAttached = false
        audioProcessing = false
        audioTapFailed = false
        playingURL = url
        engine.replaceCurrentItem(with: item)
        applyAudioSettings()
        transportObservation = engine.observe(\.timeControlStatus, options: [.new]) { [weak self] _, change in
            let leftPlayback = change.newValue != .playing
            Task { @MainActor in
                guard let self, self.generation == expected else { return }
                let advancing = self.wantsPlayback && self.engine.timeControlStatus == .playing
                if leftPlayback { self.activityMeter.reset() }
                if advancing { self.measurePlayback() }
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
        resumeAfterInterruption = false
        if state == .failed || didReachEnd { play(current); return }
        measurePlayback()
        if !wantsPlayback { historyDay = nil }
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
        appliedRate = 0
        if hasReadyItem, !clock.seeking {
            activityMeter.reset()
            engine.playImmediately(atRate: Float(effectiveSpeed))
            measurePlayback()
        }
        if audioProfile.trimSilence != .off { startTrimTimer() }
        publishSystemMedia()
    }

    func pause() { pause(reason: "user") }

    /// Build 145: every pause records its cause for device diagnosis.
    func pause(reason: String) {
        // Explicit pause, route loss and sleep expiry supersede any pending
        // system resume, even if the interruption already paused the player.
        resumeAfterInterruption = false
        guard current != nil, state != .failed else { return }
        if wantsPlayback { journal("pause", "reason=\(reason)") }
        measurePlayback()
        flushActivity()
        activityMeter.reset()
        wantsPlayback = false
        engine.pause()
        stopTrimTimer()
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

    /// A listener's seek. Seeking into a segment or the outro means they
    /// want to hear it, so it is not skipped again this time.
    func seek(_ seconds: Double) {
        guard hasReadyItem, clock.duration > 0, !didReachEnd else { return }
        suppressedSegments.formUnion(PodcastSkipPolicy.suppressedBySeek(to: seconds, segments: skipSegments))
        let policy = skipPolicy
        if policy.outro > 0, seconds >= clock.duration - policy.outro { outroSuppressed = true }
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
        measurePlayback()
        applyAudioSettings()
        if wantsPlayback, hasReadyItem, !clock.seeking { setPlaybackRate(effectiveSpeed) }
        appliedRate = 0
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
            setPlaybackRate(effectiveSpeed)
            appliedRate = 0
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

    private func expireSleep() { setSleep(0); pause(reason: "sleep") }

    private func yieldPlayback() {
        guard hasSession else { return }
        journal("yield")
        pause()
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
            loadSegments(expected)
            // Build 145: a fresh start (not a resume) begins after the show's intro.
            if let intro = skipPolicy.startPosition(resume: initialPosition, duration: clock.duration) {
                let from = initialPosition
                performSkip(to: intro, kind: .intro,
                            notice: .init(title: "Skipped Intro", undo: from, segmentID: nil))
            } else if initialPosition > 0 {
                seekReady(initialPosition)
            } else if wantsPlayback {
                state = .playing
                engine.playImmediately(atRate: Float(effectiveSpeed))
            }
            publishSystemMedia()
        case .failed:
            flushActivity()
            activityMeter.reset()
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

    private func seekReady(_ seconds: Double, boundary: Double? = nil, completed: ((Double) -> Void)? = nil) {
        measurePlayback(position: boundary)
        activityMeter.discontinuity()
        appliedRate = 0
        let expected = generation
        let seeking = UUID()
        seekGeneration = seeking
        clock.seeking = true
        let target = PodcastProgress.clamped(seconds, duration: clock.duration)
        clock.position = target
        let time = CMTime(seconds: target, preferredTimescale: 600)
        let tolerance = CMTime(seconds: 0.20, preferredTimescale: 600)
        engine.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] finished in
            Task { @MainActor in
                guard let self, self.generation == expected, self.seekGeneration == seeking else { return }
                self.clock.seeking = false
                let actual = self.engine.currentTime().seconds
                if actual.isFinite { self.clock.position = PodcastProgress.clamped(actual, duration: self.clock.duration) }
                if finished, actual.isFinite { completed?(actual) }
                if self.wantsPlayback {
                    self.state = .playing
                    self.engine.playImmediately(atRate: Float(self.effectiveSpeed))
                }
                self.measurePlayback()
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
        measurePlayback()
        if clock.position != position { clock.position = position }
        // Refresh Library resume cards at the existing checkpoint cadence,
        // not on every playback tick.
        if wantsPlayback && abs(clock.position - lastSavedPosition) >= 15 { save(publish: true) }
        if sleep.shouldPause(at: Date()) { expireSleep(); return }
        if wantsPlayback { checkSkips(position) }
    }

    private func updateDuration(_ duration: Double) {
        if duration.isFinite, duration > 0, clock.duration != duration { clock.duration = duration }
    }

    private func save(publish: Bool) {
        guard let current, hasReadyItem, !clock.seeking else { return }
        library.checkpoint(current, position: clock.position, duration: clock.duration, played: didReachEnd || markedPlayed, publish: publish)
        lastSavedPosition = clock.position
    }

    private func ended(outroFrom: Double? = nil) {
        guard let current, hasSession, !didReachEnd, !clock.seeking else { return }
        let position = outroFrom ?? engine.currentTime().seconds
        if outroFrom == nil { measurePlayback(position: position, allowEnd: true) }
        if let outroFrom, let itemDuration = engine.currentItem?.duration.seconds, itemDuration.isFinite {
            _ = creditSkip(UUID(), kind: .outro, from: outroFrom, to: itemDuration, speed: effectiveSpeed)
        }
        if let episode = activityEpisode, activityMeter.reachedEnd(at: position) {
            let now = Date()
            var amounts = PodcastActivityAmounts()
            amounts.completions = 1
            activityBatch.add(amounts, day: PodcastActivityDay.key(now, calendar: activityCalendar),
                              episode: episode, recorded: now)
        }
        flushActivity()
        activityMeter.discontinuity()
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
        measurePlayback()
        flushActivity()
        activityMeter.discontinuity()
        activityEpisode = nil
        skipLedger = PodcastActivitySkipLedger()
        dismissNotice()
        noticeTask?.cancel()
        stopTrimTimer()
        segmentsTask?.cancel()
        skipSegments = []
        chapterSegments = []
        unverifiedSegments = []
        offeredSegments = []
        sessionMarks = []
        segmentsLoaded = false
        identityTask?.cancel()
        identityTask = nil
        audioIdentity = nil
        playingURL = nil
        audioTapFailed = false
        suppressedSegments = []
        outroSuppressed = false
        markStart = nil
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
                let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                    .flatMap(AVAudioSession.InterruptionType.init)
                let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                MainActor.assumeIsolated {
                    guard let self, self.hasSession else { return }
                    switch type {
                    case .began:
                        self.journal("interruption", "began")
                        guard self.wantsPlayback else { return }
                        self.pause(reason: "interruption")
                        self.resumeAfterInterruption = true
                    case .ended:
                        self.journal("interruption", "ended options=\(options)")
                        let pending = self.resumeAfterInterruption
                        self.resumeAfterInterruption = false
                        if pending, AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume) { self.resume() }
                    default:
                        break
                    }
                }
            },
            // Build 161: stalls (buffer underruns) are journaled with the
            // episode position, to tell network starvation from processing.
            center.addObserver(forName: AVPlayerItem.playbackStalledNotification, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, self.hasSession, (note.object as AnyObject?) === self.engine.currentItem else { return }
                    self.journal("stalled", "at=\(Int(self.clock.position)) \(self.audioSummary)")
                }
            },
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
                let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                MainActor.assumeIsolated {
                    if let reason, self?.hasSession == true {
                        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue).joined(separator: "+")
                        self?.journal("route", "reason=\(reason) output=\(outputs)")
                    }
                    if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue, self?.hasSession == true {
                        self?.journal("route_lost")
                        self?.pause(reason: "route_lost")
                    }
                }
            },
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.hasSession else { return }
                    self.measurePlayback()
                    self.flushActivity()
                    self.journal("app_background", "advancing=\(self.isAdvancing)")
                }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.hasSession else { return }
                    self.activityCalendar = PodcastActivityDay.calendar()
                    self.journal("app_foreground", "advancing=\(self.isAdvancing)")
                }
            },
            center.addObserver(forName: UIApplication.significantTimeChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.activityCalendar = PodcastActivityDay.calendar() }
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
        add(center.pauseCommand) { player, _ in player.pause(reason: "remote") }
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
