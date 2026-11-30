#if KYRO_PODCAST_HOST_TESTS
import AVFoundation
import Foundation

/// Build 146. Logic checks run the real library, playlist, skipping and audio
/// types with synthetic fixtures; source contracts cover SwiftUI wiring, which
/// can't render here.
@main @MainActor
enum KyroBuild146HostChecks {
    private static var counts: [String: Int] = [:]
    private static var group = ""
    private static func check(_ valid: Bool, _ message: String) {
        precondition(valid, message)
        counts[group, default: 0] += 1
    }

    static func main() async throws {
        group = "logic"
        statuses()
        try await newReleases()
        autoplayUnchanged()
        audioStatus()
        try markVersions()
        group = "processed-audio"
        try await tapReportsProcessing()
        group = "source-contract"
        try contracts()
        let total = counts.values.reduce(0, +)
        print("Build 146: \(total) checks passed — logic \(counts["logic"] ?? 0), processed audio \(counts["processed-audio"] ?? 0), source contracts \(counts["source-contract"] ?? 0).")
    }

    // MARK: Episode status

    private static func statuses() {
        func status(_ progress: PodcastProgress?, new: Bool = false) -> PodcastEpisodeStatus {
            .init(progress: progress, isNew: new)
        }
        check(status(nil, new: true) == .new, "a never-started recent release is New")
        check(status(nil) == .unplayed, "an older never-started episode is Unplayed")
        check(status(.init(position: 600, duration: 1_800, played: false)) == .inProgress(fraction: 1.0 / 3, remaining: 1_200),
              "in progress carries the fraction and remaining time")
        check(status(.init(position: 90, duration: 0, played: false)) == .inProgress(fraction: 0, remaining: nil),
              "unknown length has no invented remaining time")
        check(status(.init(position: 1_800, duration: 1_800, played: true)) == .listened, "completed is Listened")
        check(status(.init(position: 0, duration: 1_800, played: true), new: true) == .listened, "Listened wins over New")
        check(status(.init(position: 0, duration: 1_800, played: false)) == .unplayed, "marked unplayed is Unplayed")
        check(status(.init(position: 1_799, duration: 1_800, played: false)) == .unplayed,
              "the existing resume rule is unchanged")
    }

    // MARK: New Releases

    private static func newReleases() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("kyro146-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let defaults = UserDefaults(suiteName: "kyro.146.library.\(UUID())")!
        let feed = URL(string: "https://feeds.example.com/s.xml")!
        let show = PodcastShow(id: "s", feed: feed, title: "S", portableFeed: feed)
        let now = Date()
        let episodes: [PodcastEpisode] = try (0..<130).map { index in
            let json: [String: Any] = ["id": "s:\(index)", "showID": "s", "title": "E\(index)", "summary": "",
                                       "media": "https://cdn.example.com/\(index).mp3",
                                       "published": now.addingTimeInterval(Double(-index) * 3_600).timeIntervalSinceReferenceDate,
                                       "duration": 1_800.0, "explicit": false]
            return try JSONDecoder().decode(PodcastEpisode.self, from: JSONSerialization.data(withJSONObject: json))
        }
        let disk = PodcastCacheDisk(directory: base.appendingPathComponent("Feeds"))
        try await disk.write(PodcastFeedCache(address: feed, fetched: now, etag: nil, modified: nil, show: show, episodes: episodes))
        let library = KyroPodcastLibrary(defaults: defaults, base: base)
        // Build 161: the default follow treats history as caught up.
        try library.subscribe(show, start: .beginning)
        await library.restore(show)
        let entries = library.entries(for: show)
        check(entries.count == 130, "fixture feed restored")
        let window = library.latest()
        check(window.count == 100 && library.newReleases() == window, "the release window is still the newest 100")

        var marks: [(String, Bool)] = []
        library.onMark = { marks.append(($0.id, $1)) }
        library.mark(entries[0], played: true)
        check(marks.count == 1 && marks[0] == (entries[0].id, true), "Mark Played tells the player")
        check(library.newReleases().count == 99 && !library.newReleases().contains(entries[0]),
              "Mark Played leaves New Releases at once, without a refresh")
        check(!library.newReleases().contains(entries[100]), "finishing an episode never pulls older ones in")
        library.checkpoint(entries[1], position: 600, duration: 1_800, played: false, publish: true)
        check(library.newReleases().contains(entries[1]), "partially listened episodes stay")
        library.checkpoint(entries[2], position: 1_800, duration: 1_800, played: true, publish: true)
        check(library.newReleases().count == 98, "completing an episode removes it and updates the count")
        library.toggleSaved(entries[0])
        check(library.newReleases().count == 98 && library.saved.contains(entries[0].id), "saved items are untouched")
        library.mark(entries[0], played: false)
        check(marks.last.map { $0 == (entries[0].id, false) } == true, "Mark Unplayed tells the player")

        // The playing episode: Mark Played, then the player's next automatic
        // checkpoint, which now carries the listener's choice.
        library.checkpoint(entries[5], position: 300, duration: 1_800, played: false, publish: true)
        library.mark(entries[5], played: true)
        library.checkpoint(entries[5], position: 315, duration: 1_800, played: true, publish: false)
        check(library.progress[entries[5].id]?.played == true && library.resumePosition(for: entries[5].id) == 0
              && !library.newReleases().contains(entries[5]), "a later checkpoint keeps it listened")
        library.mark(entries[5], played: false)
        library.checkpoint(entries[5], position: 330, duration: 1_800, played: false, publish: true)
        check(library.resumePosition(for: entries[5].id) == 330 && library.newReleases().contains(entries[5]),
              "Mark Unplayed while playing keeps the real position and returns it")
        library.checkpoint(entries[6], position: 1_800, duration: 1_800, played: true, publish: true)
        library.checkpoint(entries[6], position: 60, duration: 1_800, played: false, publish: true)
        check(library.progress[entries[6].id]?.played == false, "replaying a listened episode without marking still resumes as before")
        check(library.newReleases().count == 99 && library.newReleases().first == entries[0],
              "Mark Unplayed brings it back in release order")
        check(PodcastEpisodeStatus(progress: library.progress[entries[0].id], isNew: false) == .unplayed, "and shows Unplayed")
        check(library.entries(for: show).count == 130 && library.shows.count == 1, "filtering deletes nothing")
        check(PodcastNewReleases.eligible(window, progress: [:]) == window,
              "only listening completion filters; downloads are never consulted")
    }

    // MARK: Autoplay

    private static func autoplayUnchanged() {
        let store = KyroPodcastAutomation(defaults: UserDefaults(suiteName: "kyro.146.autoplay.\(UUID())")!, seed: 1)
        store.updateAutoplay { $0.mode = .off }
        store.updateShow("s") { $0.autoplayMode = .older }
        let engine = store.engine(shows: [], episodes: [:], progress: [:], queue: [])
        check(engine.mode(for: "s") == .older && engine.mode(for: "t") == .off,
              "a show's own mode is the effective one, even with global autoplay off")
    }

    // MARK: Audio status

    private static func audioStatus() {
        func status(_ enabled: Bool, _ episode: Bool, _ supported: Bool, _ playing: Bool, _ processed: Bool) -> PodcastAudioStatus {
            .init(enabled: enabled, hasEpisode: episode, supported: supported, playing: playing, processedRecently: processed)
        }
        check(status(false, true, true, true, true) == .disabled, "switches off reads Disabled")
        check(status(true, false, true, false, false) == .waiting, "nothing playing reads Waiting")
        check(status(true, true, false, true, false) == .unsupported, "HLS reads Unsupported")
        check(status(true, true, true, true, false) == .waiting, "enabled switches alone never read Active")
        check(status(true, true, true, false, true) == .waiting, "paused is not Active")
        check(status(true, true, true, true, true) == .active, "Active needs playback and processed audio")
        var tally = PodcastSkipTally()
        tally.skipped(.embeddedChapter); tally.skipped(.feedChapter); tally.skipped(.manual)
        check(tally.chapters == 2 && tally.marked == 1, "publisher chapters and marks are counted apart")
    }

    // MARK: Mark versions

    private static func markVersions() throws {
        let old = try JSONDecoder().decode(PodcastMarkedSegment.self, from: Data(
            #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","start":10,"end":40,"kind":"ad","versionDuration":1800}"#.utf8))
        check(old.audioID == nil, "Build 145 marks decode")
        check(old.trust(duration: 1_800, current: nil, session: []) == .unverified, "same length on a stream is not proof")
        check(old.trust(duration: 1_800, current: "aaa", session: []) == .unverified, "a Build 145 mark is never auto-applied")
        check(old.trust(duration: 1_900, current: nil, session: [old.id]) == .otherVersion, "a different length is never offered")
        check(old.trust(duration: 1_800, current: nil, session: [old.id]) == .verified, "valid in the playback it was made in")
        var tied = old
        tied.audioID = "aaa"
        check(tied.trust(duration: 1_800, current: "aaa", session: []) == .verified, "the identical file")
        check(tied.trust(duration: 1_800, current: "bbb", session: []) == .otherVersion, "same length, different audio")
        check(tied.trust(duration: 1_800, current: nil, session: []) == .unverified, "a stream can't prove it")

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("kyro146-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = directory.appendingPathComponent("a"), b = directory.appendingPathComponent("b")
        var bytes = Data(repeating: 7, count: 3_000_000)
        try bytes.write(to: a)
        bytes[1_500_000] = 8
        try bytes.write(to: b)
        let first = PodcastAudioIdentity.fingerprint(file: a)
        check(first?.count == 64 && PodcastAudioIdentity.fingerprint(file: a) == first, "stable fingerprint")
        check(PodcastAudioIdentity.fingerprint(file: b) != first, "one changed byte of the same size differs")
        check(PodcastAudioIdentity.fingerprint(file: directory.appendingPathComponent("none")) == nil, "missing file")

        let defaults = UserDefaults(suiteName: "kyro.146.segments.\(UUID())")!
        let store = KyroPodcastSegmentStore(defaults: defaults)
        let id = UUID()
        check(store.add(episodeID: "e", start: 10, end: 40, duration: 1_800, id: id), "mark added")
        store.verify(episodeID: "e", id: id, audioID: "aaa")
        store.update(episodeID: "e", id: id, start: 15, end: 40)
        check(KyroPodcastSegmentStore(defaults: defaults).marked["e"]?.first?.audioID == "aaa",
              "confirmation persists through edits")
    }

    // MARK: Processed audio

    private static func tapReportsProcessing() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("kyro146-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("tone.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100)!
            buffer.frameLength = 44_100
            for c in 0..<2 { for i in 0..<44_100 { buffer.floatChannelData![c][i] = Float(sin(Double(i) * 0.03)) * 0.2 } }
            try file.write(from: buffer)
        }
        let asset = AVURLAsset(url: url)
        let track = try await asset.loadTracks(withMediaType: .audio).first!
        let context = PodcastAudioTapContext()
        context.parameters = .init(voiceBoost: true)
        check(!context.processed(within: 60), "no processing is reported before audio runs")
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsNonInterleaved: false])
        output.audioMix = PodcastAudioTap.audioMix(for: track, context: context)
        reader.add(output)
        reader.startReading()
        while output.copyNextSampleBuffer() != nil {}
        check(context.processed(within: 60) && !context.rejectedFormat, "the real tap reports processed audio")
        try await Task.sleep(for: .milliseconds(80))
        check(!context.processed(within: 0.05), "and stops reporting it once audio stops")
    }

    // MARK: Source contracts

    private static func source(_ name: String) throws -> String {
        try String(contentsOfFile: "iosApp/iosApp/Kyro/Podcasts/\(name).swift", encoding: .utf8)
    }

    private static func contracts() throws {
        let browser = try source("KyroPodcastBrowser")
        let page = browser.components(separatedBy: "struct KyroPodcastBrowser: View").last?
            .components(separatedBy: "struct KyroPodcastSectionBar").first ?? ""
        check(page.contains(".siloPageBackground()") && !page.contains("KyroSignatureBackdrop") && !page.contains(".discovery :"),
              "one backdrop for Discover, Library and Up Next")
        let discover = try source("KyroPodcastDiscoverHome")
        check(discover.components(separatedBy: "[KyroModernStyle.crimsonDeep, KyroModernStyle.night]").count > 1,
              "featured crimson cards are kept")
        let listening = try source("KyroPodcastListening")
        let views = try source("KyroPodcastAutomationViews")
        let detail = try source("KyroPodcastEpisodeDetail")
        for (name, text, minimum) in [("Library cards", discover, 1), ("show, playlist and queue rows", browser, 3),
                                      ("episode details", detail, 1), ("Up Next", listening, 1), ("predictions", views, 1)] {
            check(text.components(separatedBy: "KyroPodcastStatusBadge(entry:").count > minimum
                  && text.contains("KyroPodcastStatusProgress(entry:"), "shared status in \(name)")
        }
        check(![browser, discover, detail].contains { $0.contains("accessibilityLabel(\"Played\")") || $0.contains("accessibilityLabel(\"Unplayed\")") },
              "the old red dot and checkmark are gone")
        let status = try source("KyroPodcastEpisodeStatus")
        check(status.contains("Text(\"NEW\")") && status.contains("Text(\"Listened\")") && status.contains("listenedColor"),
              "status uses text and shape, not color alone")
        check(discover.contains("episodes(library.newReleases()") && discover.contains("KyroPodcastNewReleasesCount()"),
              "New Releases page and shortcut count share one filter")

        let comingUp = views.components(separatedBy: "struct KyroPodcastAutoplayComingUp").last?
            .components(separatedBy: "private struct KyroPodcastSuggestionRow").first ?? ""
        check(!comingUp.contains("Toggle(") && !comingUp.contains("setAutoplay") && !comingUp.contains("slider.horizontal"),
              "Up Next has no autoplay switch or settings shortcut")
        check(comingUp.contains("mode.title") && comingUp.contains("KyroPodcastSuggestionRow(choice: choice)"),
              "it shows the effective mode and predictions")
        check(views.contains("Add to Up Next") && views.contains("Skip Suggestion") && views.contains("restoreSuggestions()"),
              "prediction actions are kept")
        check(views.contains("KyroPodcastShowAutoplayOverrides()") && views.contains("Picker(\"After an Episode\""),
              "Autoplay & Queue reaches per-show autoplay; show settings keep it")
        check(listening.contains("KyroPodcastNowPlayingCard(") && listening.contains("Button(\"Edit\")")
              && listening.contains("Nothing queued."), "Now Playing, queue editing and a short empty state")
        check(!discover.contains("choosingRegion"), "the duplicate region control is gone")
        let shelf = discover.components(separatedBy: "private var newEpisodes: some View").last?
            .components(separatedBy: "/// Present while empty").first ?? ""
        check(shelf.contains("library.newReleases()") && shelf.contains("seeAll: showLatest"),
              "Discover's New Releases shelf uses the Library filter and opens that page")
        let latest = discover.components(separatedBy: "private var latest: some View").last ?? ""
        check(latest.contains("library.latest(limit: 8)") && !latest.prefix(400).contains("newReleases"),
              "Latest Episodes stays chronological and unfiltered")
        let radio = try String(contentsOfFile: "iosApp/iosApp/Kyro/Radio/KyroRadioViews.swift", encoding: .utf8)
        check(radio.contains("KyroSignatureBackdrop(finish: .dense)") && !radio.contains(".discovery :")
              && radio.contains("Color.siloPageCanvas.ignoresSafeArea()"), "Radio Discover uses the dark finish; Classic unchanged")

        let effects = try source("KyroPodcastAudioEffects")
        let hub = try source("KyroPodcastSettingsHub")
        check(effects.contains("KyroPodcastAudioStatusSection()") && hub.contains("KyroPodcastAudioStatusSection()"),
              "status in Playback & Audio and the Audio Effects sheet")
        check(effects.contains("doesn’t recognize ads on its own") && effects.contains("Publisher-labeled ad chapters here")
              && effects.contains("Your verified marks here"), "honest skipping status")
        let player = try source("KyroPodcastPlayer")
        check(player.contains("mark.trust(duration: clock.duration, current: audioIdentity, session: sessionMarks)")
              && player.contains("case .unverified: unverified.append"), "only trusted marks enter the automatic list")
        check(player.contains("played: didReachEnd || markedPlayed, publish: publish)")
              && player.contains("markedPlayed = false\n        initialPosition")
              && player.contains("KyroPodcastLibrary.shared.onMark"), "the player keeps the listener's Mark Played for this playback")
        let ended = player.components(separatedBy: "private func ended(outroFrom:").dropFirst().first ?? ""
        check(ended.contains("advance(after: current"), "autoplay still advances at the end")
        let offer = player.components(separatedBy: "private func offerSkip").last?.components(separatedBy: "private func checkSkips").first ?? ""
        check(!offer.components(separatedBy: "private func showNotice").first!.contains("seekReady"), "an offer never seeks by itself")
    }
}
#endif
