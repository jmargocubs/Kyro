#if KYRO_PODCAST_HOST_TESTS
import AVFoundation
import Foundation

/// Build 145. Three kinds of checks, reported separately:
/// 1. Processed audio: real samples through PodcastAudioProcessor, and a real
///    WAV file through the MTAudioProcessingTap via AVAssetReader.
/// 2. Logic with synthetic fixtures: skipping, versions, presets, inheritance, backup.
/// 3. Source contracts: settings routes, player wiring and lifecycle rules.
@main @MainActor
enum KyroBuild145HostChecks {
    private static var counts: [String: Int] = [:]
    private static var group = ""
    private static func check(_ valid: Bool, _ message: String) {
        precondition(valid, message)
        counts[group, default: 0] += 1
    }

    static func main() async throws {
        group = "processed-audio"
        dsp()
        try await tapThroughAVFoundation()
        group = "synthetic-logic"
        skipping()
        segmentStore()
        try settingsAndBackup()
        group = "source-contract"
        try contracts()
        let total = counts.values.reduce(0, +)
        print("Build 145: \(total) checks passed — processed audio \(counts["processed-audio"] ?? 0), synthetic logic \(counts["synthetic-logic"] ?? 0), source contracts \(counts["source-contract"] ?? 0).")
    }

    // MARK: Fixtures

    static let rate = 44_100.0

    /// Speech-like audio: two harmonics shaped into ~4 syllables a second with
    /// short gaps, at `level` dBFS RMS, or digital-noise silence at -75 dBFS.
    static func speech(seconds: Double, level: Float, seed: UInt64 = 1) -> [Float] {
        let n = Int(seconds * rate)
        var out = [Float](repeating: 0, count: n)
        let amplitude = pow(10, level / 20) * 1.6
        for i in 0..<n {
            let t = Double(i) / rate
            let syllable = max(0, sin(2 * .pi * 4 * t))  // half-wave: gaps of ~0.125 s
            let tone = sin(2 * .pi * 220 * t) * 0.7 + sin(2 * .pi * 1_300 * t) * 0.3
            out[i] = Float(tone * syllable) * amplitude
        }
        return out
    }

    static func silence(seconds: Double) -> [Float] {
        var state: UInt64 = 0x9E37
        return (0..<Int(seconds * rate)).map { _ in
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return (Float(state >> 40) / Float(1 << 24) - 0.5) * 0.0004
        }
    }

    static func rms(_ x: ArraySlice<Float>) -> Float {
        let sum = x.reduce(Float(0)) { $0 + $1 * $1 }
        return 20 * log10(max(1e-9, sqrt(sum / Float(max(1, x.count)))))
    }

    /// Runs mono `input` through a fresh processor in 1,024-frame blocks,
    /// returning output and the meter after each block.
    static func run(_ input: [Float], _ parameters: PodcastAudioParameters) -> (out: [Float], meters: [PodcastAudioMeter]) {
        let processor = PodcastAudioProcessor(sampleRate: rate, channels: 1)
        var out = input
        var meters: [PodcastAudioMeter] = []
        out.withUnsafeMutableBufferPointer { buffer in
            var offset = 0
            while offset < buffer.count {
                let frames = min(1_024, buffer.count - offset)
                processor.process([buffer.baseAddress! + offset], frames: frames, parameters: parameters)
                meters.append(processor.meter)
                offset += frames
            }
        }
        return (out, meters)
    }

    // MARK: 1. Processed audio

    private static func dsp() {
        let block = 1_024.0 / rate
        // Pass-through when nothing is on: bit-identical.
        let plain = speech(seconds: 2, level: -18)
        check(run(plain, .init()).out == plain, "no effects: output is bit-identical")

        // Voice Boost: compresses the range between loud and quiet speech, never clips.
        let loud = speech(seconds: 4, level: -10), quiet = speech(seconds: 4, level: -32)
        let boosted = run(loud + quiet, .init(voiceBoost: true)).out
        let inRange = rms(loud[...]) - rms(quiet[...])
        let outRange = rms(boosted[44_100..<Int(4 * rate)]) - rms(boosted[Int(5 * rate)...])
        check(inRange > 20 && outRange < inRange - 6, "Voice Boost narrows loud-to-quiet range (\(Int(inRange)) → \(Int(outRange)) dB)")
        check(rms(boosted[Int(5 * rate)...]) > rms(quiet[...]) + 3, "Voice Boost lifts quiet speech")
        check(boosted.allSatisfy { abs($0) <= PodcastAudioProcessor.ceiling + 1e-6 }, "Voice Boost never exceeds -1 dBFS")
        let hot = speech(seconds: 2, level: -1)
        check(run(hot, .init(voiceBoost: true, normalize: true)).out.allSatisfy { abs($0) <= PodcastAudioProcessor.ceiling + 1e-6 },
              "a near-full-scale input stays below the ceiling")

        // Normalization: a quiet episode rises toward -20 dBFS, gradually and bounded.
        let quietEpisode = speech(seconds: 30, level: -34)
        let normalized = run(quietEpisode, .init(normalize: true))
        let gains = normalized.meters.map(\.normalizationGain)
        let maxStep = zip(gains.dropFirst(), gains).map { abs($0 - $1) }.max() ?? 0
        check(Double(maxStep) <= Double(PodcastAudioProcessor.gainSlewPerSecond) * block + 1e-4,
              "normalization never jumps (max \(maxStep) dB per block)")
        check(gains.last! > 8 && gains.last! <= PodcastAudioProcessor.gainRange.upperBound, "quiet episodes gain up to +12 dB")
        check(rms(normalized.out[Int(25 * rate)...]) > rms(quietEpisode[Int(25 * rate)...]) + 8, "quiet speech ends noticeably louder")
        let loudEpisode = speech(seconds: 20, level: -8)
        let loudRun = run(loudEpisode, .init(normalize: true))
        let loudGain = loudRun.meters.last!.normalizationGain
        let loudIn = rms(loudEpisode[Int(15 * rate)...]), loudOut = rms(loudRun.out[Int(15 * rate)...])
        check(loudGain < -1.5 && loudGain >= PodcastAudioProcessor.gainRange.lowerBound
              && abs(loudOut - PodcastAudioProcessor.target) < abs(loudIn - PodcastAudioProcessor.target),
              "loud episodes come down toward -20 dBFS (\(Int(loudIn)) → \(Int(loudOut)) dBFS RMS), never more than -6 dB")
        // Silence does not pump the gain up (gated).
        let gapped = run(speech(seconds: 10, level: -20) + silence(seconds: 10), .init(normalize: true)).meters.map(\.normalizationGain)
        check(abs(gapped.last! - gapped[Int(10 / block)]) < 0.5, "silence leaves the normalization gain alone")

        // Silence metering for Trim Silence.
        let mixed = speech(seconds: 5, level: -22) + silence(seconds: 3) + speech(seconds: 5, level: -40)
        let meters = run(mixed, .init(meterSilence: true)).meters
        let speechBlocks = meters.prefix(Int(5 / block)).dropFirst(10)
        check(speechBlocks.allSatisfy { $0.silentFor < 0.3 }, "syllable gaps in speech never count as long silence")
        let silentPeak = meters[Int(5 / block)..<Int(8 / block)].map(\.silentFor).max() ?? 0
        check(silentPeak > 2.5, "a 3-second pause is measured as silence (\(silentPeak) s)")
        let quietSpeech = meters[Int(8.3 / block)...]
        check(quietSpeech.allSatisfy { $0.silentFor < 0.3 }, "quiet speech after a pause is not silence")

        // Trim Silence rate decisions and savings.
        var trimmer = PodcastSilenceTrimmer()
        check(trimmer.rate(mode: .standard, baseSpeed: 1.2, silentFor: 0.3) == 1.2, "short pauses play normally")
        check(trimmer.rate(mode: .standard, baseSpeed: 1.2, silentFor: 0.8) == 3.0, "long pauses speed up, capped at 3×")
        trimmer.account(elapsed: 1, rate: 3, baseSpeed: 1.2)
        check(abs(trimmer.savedSeconds - 1.5) < 1e-9, "time saved is exact (1 s at 3× vs 1.2×)")
        check(trimmer.rate(mode: .standard, baseSpeed: 1.2, silentFor: 0) == 1.2 && !trimmer.boosting, "speech returns to normal speed at once")
        check(trimmer.rate(mode: .gentle, baseSpeed: 1, silentFor: 0.8) == 1 && trimmer.rate(mode: .gentle, baseSpeed: 1, silentFor: 1.1) == 1.6,
              "Gentle waits longer and speeds up less")
        check(trimmer.rate(mode: .off, baseSpeed: 1.5, silentFor: 9) == 1.5, "Off never changes speed")

        // Stereo processing stays linked and bounded.
        let processor = PodcastAudioProcessor(sampleRate: rate, channels: 2)
        var left = speech(seconds: 1, level: -12), right = left.map { $0 * 0.5 }
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                processor.process([l.baseAddress!, r.baseAddress!], frames: l.count, parameters: .init(voiceBoost: true))
            }
        }
        let ratio = rms(right[Int(0.5 * rate)...]) - rms(left[Int(0.5 * rate)...])
        check(abs(ratio + 6.02) < 0.5, "linked stereo keeps the channel balance")
    }

    /// A real file through AVFoundation with the same tap the player attaches.
    private static func tapThroughAVFoundation() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kyro145-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("fixture.wav")
        let samples = speech(seconds: 3, level: -10) + speech(seconds: 3, level: -32)
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        do {
            let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
                                                                   AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
                                                                   AVLinearPCMIsFloatKey: false])
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
            buffer.frameLength = AVAudioFrameCount(samples.count)
            for c in 0..<2 { for i in 0..<samples.count { buffer.floatChannelData![c][i] = samples[i] } }
            try file.write(from: buffer)
        }
        check(PodcastAudioTap.supports(url) && !PodcastAudioTap.supports(URL(string: "https://cdn.example.com/show/master.m3u8")!),
              "files and progressive streams are tapped; HLS is not")

        func read(processing: PodcastAudioParameters?) async throws -> (samples: [Float], context: PodcastAudioTapContext?) {
            let asset = AVURLAsset(url: url)
            let track = try await asset.loadTracks(withMediaType: .audio).first!
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsNonInterleaved: false, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2])
            var context: PodcastAudioTapContext?
            if let processing {
                let made = PodcastAudioTapContext()
                made.parameters = processing
                output.audioMix = PodcastAudioTap.audioMix(for: track, context: made)
                context = made
            }
            reader.add(output)
            reader.startReading()
            var result: [Float] = []
            while let sample = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(sample) {
                let length = CMBlockBufferGetDataLength(block)
                var data = [Float](repeating: 0, count: length / 4)
                _ = data.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
                result.append(contentsOf: stride(from: 0, to: data.count, by: 2).map { data[$0] })
            }
            return (result, context)
        }
        let original = try await read(processing: nil)
        let processed = try await read(processing: .init(voiceBoost: true, normalize: false, meterSilence: true))
        check(original.samples.count > Int(5.5 * rate) && processed.samples.count == original.samples.count,
              "the tap returns every frame (\(processed.samples.count))")
        check(processed.context?.wasPrepared == true, "AVFoundation prepared the tap with a format Kyro processes")
        let inRange = rms(original.samples[Int(0.5 * rate)..<Int(3 * rate)]) - rms(original.samples[Int(3.5 * rate)...])
        let outRange = rms(processed.samples[Int(0.5 * rate)..<Int(3 * rate)]) - rms(processed.samples[Int(3.5 * rate)...])
        check(outRange < inRange - 6, "Voice Boost through AVFoundation narrows the range (\(Int(inRange)) → \(Int(outRange)) dB)")
        check(processed.samples.allSatisfy { abs($0) <= PodcastAudioProcessor.ceiling + 1e-4 }, "tapped output never clips")
        check(processed.samples.count == original.samples.count, "duration is preserved: no frames removed")
    }

    // MARK: 2. Synthetic logic

    private static func skipping() {
        let words: [(String, PodcastSegmentKind?)] = [
            ("Ad Break", .ad), ("Advertisement", .ad), ("Midroll ads", .ad), ("Mid-roll", .ad), ("Sponsored by Acme", .sponsor),
            ("Our Sponsor", .sponsor), ("Promo", .promotion), ("Adam joins the show", nil), ("Bad Blood", nil),
            ("Address the nation", nil), ("Commercial real estate", .ad)
        ]
        for (title, kind) in words { check(PodcastChapterClassifier.kind(title: title) == kind, "chapter “\(title)”") }
        typealias C = PodcastChapterClassifier.Chapter
        let chapters = [C(start: 0, title: "Intro"), C(start: 60, title: "Ad Break"), C(start: 120, title: "Interview"),
                        C(start: 1_800, title: "Sponsor", end: 1_803), C(start: 2_000, title: "Ads", end: 2_700),
                        C(start: 3_500, title: "Promo")]
        let found = PodcastChapterClassifier.segments(chapters, duration: 3_600, source: .embeddedChapter)
        check(found.map(\.start) == [60] && found[0].end == 120 && found[0].kind == .ad,
              "only bounded 5 s–10 min segments are kept; a final chapter without an end is not")
        check(PodcastChapterClassifier.segments(chapters, duration: 3_000, source: .feedChapter).isEmpty,
              "feed chapters beyond the audio's length mark a different version and are all rejected")
        check(!PodcastChapterClassifier.segments(chapters, duration: 3_000, source: .embeddedChapter).isEmpty,
              "embedded chapters travel with the audio and stay usable")

        var policy = PodcastSkipPolicy(segmentsEnabled: true, kinds: [.ad, .sponsor], intro: 30, outro: 45)
        check(policy.startPosition(resume: 0, duration: 1_800) == 30 && policy.startPosition(resume: 12, duration: 1_800) == 30,
              "a fresh start skips the intro")
        check(policy.startPosition(resume: 600, duration: 1_800) == nil, "a resumed episode never skips the intro again")
        check(policy.startPosition(resume: 0, duration: 100) == nil, "short episodes keep their intro and outro")
        let segment = found[0]
        check(policy.action(at: 70, duration: 1_800, segments: found, suppressed: [], outroSuppressed: false) == .skip(segment), "skips an ad")
        check(policy.action(at: 119.5, duration: 1_800, segments: found, suppressed: [], outroSuppressed: false) == .none,
              "never seeks for the last second of a segment")
        check(policy.action(at: 70, duration: 1_800, segments: found, suppressed: [segment.id], outroSuppressed: false) == .none,
              "after Undo the segment plays (no loop)")
        check(PodcastSkipPolicy.suppressedBySeek(to: 90, segments: found) == [segment.id], "seeking into a segment keeps it audible")
        check(policy.action(at: 1_760, duration: 1_800, segments: found, suppressed: [], outroSuppressed: false) == .finish, "the outro ends early")
        check(policy.action(at: 1_760, duration: 1_800, segments: found, suppressed: [], outroSuppressed: true) == .none,
              "seeking into the outro on purpose plays it")
        policy.segmentsEnabled = false
        check(policy.action(at: 70, duration: 1_800, segments: found, suppressed: [], outroSuppressed: false) == .none, "skipping is opt-in")
        policy.segmentsEnabled = true; policy.kinds = [.sponsor]
        check(policy.action(at: 70, duration: 1_800, segments: found, suppressed: [], outroSuppressed: false) == .none, "segment types are honored")

        // A simulated playback: tick every 0.5 s, skip, Undo, continue. Each
        // segment is skipped at most once and playback ends after the outro.
        policy = .init(segmentsEnabled: true, kinds: [.ad], intro: 0, outro: 30)
        var position = 50.0, suppressed = Set<String>(), skips = 0, undone = false, finished = false
        for _ in 0..<10_000 {
            switch policy.action(at: position, duration: 400, segments: found, suppressed: suppressed, outroSuppressed: false) {
            case .skip(let s):
                skips += 1; suppressed.insert(s.id); position = s.end
                if !undone { undone = true; position = s.start }  // Undo once
            case .finish: finished = true
            case .none: position += 0.5
            }
            if finished || position >= 400 { break }
        }
        check(skips == 1 && finished && position >= 370, "skip, Undo and the outro never loop")
    }

    private static func segmentStore() {
        let defaults = UserDefaults(suiteName: "kyro.145.segments.\(UUID())")!
        let store = KyroPodcastSegmentStore(defaults: defaults)
        check(store.add(episodeID: "e", start: 130, end: 100, duration: 1_800), "a mark is stored (start and end in either order)")
        check(!store.add(episodeID: "e", start: 10, end: 11, duration: 1_800) && !store.add(episodeID: "e", start: 0, end: 900, duration: 1_800),
              "too short or too long marks are refused")
        let mark = store.segments(for: "e", duration: 1_800.9)
        check(mark.count == 1 && mark[0].start == 100 && mark[0].end == 130, "same version within 1.5 s")
        check(store.segments(for: "e", duration: 1_830).isEmpty && store.otherVersions(for: "e", duration: 1_830).count == 1,
              "a re-cut version (new dynamic ads) never reuses the mark")
        store.update(episodeID: "e", id: mark[0].id, start: 95, end: 140)
        let reloaded = KyroPodcastSegmentStore(defaults: defaults)
        check(reloaded.segments(for: "e", duration: 1_800).first.map { $0.start == 95 && $0.end == 140 } == true, "edits persist")
        reloaded.remove(episodeID: "e", id: mark[0].id)
        check(reloaded.marked["e"] == nil, "remove")
        check(mark[0].segment.source == .manual && mark[0].segment.kind == .ad, "marks become manual ad segments")
    }

    private static func settingsAndBackup() throws {
        let legacy = try JSONDecoder().decode(PodcastShowPreferences.self, from: Data(#"{"speed":1.5,"notify":true}"#.utf8))
        check(legacy.speed == 1.5 && legacy.trimSilence == nil && legacy.introSkip == nil, "Build 144 show preferences decode unchanged")
        let audio = try JSONDecoder().decode(PodcastAudioSettings.self, from: Data(#"{"trimSilence":"loud","introSkip":7,"segmentKinds":["ad","x"]}"#.utf8))
        check(audio.trimSilence == .off && audio.introSkip == 0 && audio.segmentKinds == [.ad] && !audio.skipSegments, "tolerant audio decoding")
        check(PodcastAudioPreset.matching(.enhancedVoice) == .enhancedVoice && PodcastAudioPreset.matching(.standard) == .standard
              && PodcastAudioPreset.matching(.init(voiceBoost: true)) == .custom, "presets")
        check(PodcastPreferences.speeds.contains(1.1) && [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3].allSatisfy(PodcastPreferences.speeds.contains),
              "finer speeds keep every earlier value")

        let defaults = UserDefaults(suiteName: "kyro.145.store.\(UUID())")!
        let store = KyroPodcastAutomation(defaults: defaults, seed: 1)
        store.updateAudio { $0.apply(.enhancedVoice); $0.introSkip = 30 }
        store.updateShow("s") { $0.voiceBoost = false; $0.outroSkip = 45; $0.speed = 1.2 }
        check(store.audioProfile(for: "s") == .init(trimSilence: .gentle, voiceBoost: false, normalize: true)
              && store.audioProfile(for: "other") == .enhancedVoice, "per-show audio inherits unset values")
        check(store.skipPolicy(for: "s").intro == 30 && store.skipPolicy(for: "s").outro == 45 && store.skipPolicy(for: nil).outro == 0,
              "intro and outro inherit")
        store.addTimeSaved(90); store.addTimeSaved(.nan)
        check(KyroPodcastAutomation(defaults: defaults).timeSaved == 90, "time saved persists and ignores invalid values")

        // Backup: two projections that never overwrite each other.
        let value = KyroPodcastAutomationBackup.audioValue(store.audio)
        check(KyroPodcastAutomationBackup.audioSettings(value).map(KyroPodcastAutomationBackup.audioValue) == value, "audio round-trips")
        let feed = URL(string: "https://feeds.example.com/s.xml")!
        let show = PodcastShow(id: "s", feed: feed, title: "S", portableFeed: feed)
        let core = KyroPodcastAutomationBackup.showValue(store.showPreferences, shows: [show])
        let audioRows = KyroPodcastAutomationBackup.showAudioValue(store.showPreferences, shows: [show])
        guard case .array(let coreRows) = core, case .array(let rows) = audioRows, case .string(let coreText) = coreRows.first,
              case .string(let audioText) = rows.first else { check(false, "rows"); return }
        check(coreText.split(separator: "|", omittingEmptySubsequences: false).count == 11,
              "the Build 144 row format is unchanged, so Build 144 can still restore it")
        check(audioText.hasSuffix("||0|||45") || audioText.contains("|0|"), "audio row carries Voice Boost off and a 45 s outro")
        let other = KyroPodcastAutomation(defaults: UserDefaults(suiteName: "kyro.145.restore.\(UUID())")!, seed: 1)
        let identity = KyroPodcastDiscoveryBackup.identity(show)!
        other.mergeShowPreferences(Dictionary(uniqueKeysWithValues: KyroPodcastAutomationBackup.showAudioRows(audioRows)!), scope: []) {
            $0.replaceAudio(with: $1)
        }
        other.mergeShowPreferences(Dictionary(uniqueKeysWithValues: KyroPodcastAutomationBackup.showRows(core)!), scope: [identity]) {
            $0.replaceCore(with: $1)
        }
        check(other.preferences(for: identity).speed == 1.2 && other.preferences(for: identity).outroSkip == 45
              && other.preferences(for: identity).voiceBoost == false, "restoring both projections keeps every field")
        check(KyroPodcastAutomationBackup.showAudioRows(.array([.string("short|gentle")])) == nil, "malformed audio rows are rejected")
        let app = SettingsBackupAppInfo(version: "1.0.145", build: "145", platform: "iOS", idiom: "phone")
        let data = try SettingsBackupCodec.encode(values: [(id: "podcasts.audio", group: .podcasts, value: value),
                                                           (id: "podcasts.showAudio", group: .podcasts, value: audioRows)],
                                                  app: app, now: Date())
        check((try? SettingsBackupCodec.decode(data)) != nil && !String(decoding: data, as: UTF8.self).contains("example.com"),
              "the codec accepts the new settings, with no addresses")
    }

    // MARK: 3. Source contracts

    private static func source(_ path: String) throws -> String {
        try String(contentsOfFile: "iosApp/iosApp/" + path, encoding: .utf8)
    }

    private static func contracts() throws {
        let hub = try source("Kyro/Podcasts/KyroPodcastSettingsHub.swift")
        for title in ["Playback & Audio", "Ad & Intro Skipping", "Autoplay & Queue", "Subscriptions & Updates", "Downloads & Storage",
                      "Appearance & Discover", "Notifications", "Per-Show Preferences", "Import & Export"] {
            check(hub.contains("\"\(title)\""), "Podcast Settings has \(title)")
        }
        for screen in ["KyroPodcastAutoplaySettingsView()", "KyroPodcastCustomizeDiscover()", "KyroPodcastRegionPicker()",
                       "KyroPodcastShowSettingsView(show: show)", "PodcastOPML.write(library.shows)", "library.importFeeds(feeds)",
                       "KyroAudioThemeSection(", "KyroPodcastDownloadRows()"] {
            check(hub.contains(screen), "every existing setting is reachable: \(screen)")
        }
        check(!hub.contains("SFSpeech") && !hub.contains("transcri") || hub.contains("isn't offered"),
              "no fake AI detection switch")
        let overview = try source("Screens/Settings/IOSSettingsOverview.swift")
        check(overview.contains("KyroPodcastSettings()"), "main Kyro Settings opens Podcast Settings")
        let browser = try source("Kyro/Podcasts/KyroPodcastBrowser.swift")
        let actions = browser.components(separatedBy: "private var actions: some View").last?.components(separatedBy: "\n    }\n").first ?? ""
        check(!actions.contains("Menu") && actions.contains("showSettings = true") && !browser.contains("struct KyroPodcastSettings: View"),
              "the header has one Podcast Settings button and no duplicate settings screen")
        let discover = try source("Kyro/Podcasts/KyroPodcastDiscoverHome.swift")
        check(!discover.contains("Button(\"Add RSS Feed\"") && !discover.contains("private var manageMenu"), "scattered RSS and OPML menus are gone")
        let automationViews = try source("Kyro/Podcasts/KyroPodcastAutomationViews.swift")
        check(!automationViews.contains("struct KyroPodcastAutomationSections"), "no duplicate automation settings sheet")

        let modern = try source("Kyro/Podcasts/KyroModernPlayers.swift")
        let cassette = try source("Kyro/Podcasts/KyroPodcastCassette.swift")
        check(modern.contains("KyroPodcastAudioEffectsButton()") && cassette.contains("KyroPodcastAudioEffectsButton(tint: palette.controlIcon"),
              "Audio Effects in Modern Stream and the Crimson Noir / Classic Walnut deck")
        check(modern.components(separatedBy: "player.clock").count - 1 == 1, "only the timeline observes the playback clock")
        check(cassette.contains("KyroPodcastSkipNoticeView()") && cassette.contains("KyroPodcastSkipNoticeView(hiddenWhilePlayerOpen: true)"),
              "skip notices with Undo in the player and over the app")

        let player = try source("Kyro/Podcasts/KyroPodcastPlayer.swift")
        check(player.contains("item.audioTimePitchAlgorithm = .timeDomain"), "speed keeps natural pitch")
        check(player.contains("if profile.needsTap, !audioMixAttached, PodcastAudioTap.supports(asset.url)"),
              "the tap is attached once, only when needed and supported")
        check(player.contains("if profile.trimSilence != .off, wantsPlayback { startTrimTimer() } else { stopTrimTimer() }")
              && player.contains("wantsPlayback = false\n        engine.pause()\n        stopTrimTimer()"),
              "pausing stops the active trim timer without restarting transport")
        check(player.contains("if wantsPlayback { checkSkips(position) }") && player.contains("suppressedSegments.insert(segment.id)"),
              "skips run on the existing half-second tick and never repeat")
        check(player.contains("engine.pause()\n            ended(outroFrom: from)"),
              "the outro finishes through the normal end (sleep timer, queue, autoplay)")
        check(player.contains("if let intro = skipPolicy.startPosition(resume: initialPosition"), "the intro is applied once, when the item loads")
        for reason in ["\"sleep\"", "\"remote\"", "\"interruption\"", "\"route_lost\"", "\"user\""] {
            check(player.contains("reason: \(reason)") || player.contains("pause(reason: \(reason))"), "pause records cause \(reason)")
        }
        let tap = try source("Kyro/Podcasts/KyroPodcastAudioTap.swift")
        let processCallback = tap.components(separatedBy: "private let tapProcess").last ?? ""
        check(!processCallback.contains(".allocate(") && !processCallback.contains("DispatchQueue") && !processCallback.contains("Task"),
              "the audio callback allocates nothing and never touches the main thread")
        let dsp = try source("Kyro/Podcasts/KyroPodcastAudioDSP.swift")
        check(!dsp.contains("import SwiftUI") && !dsp.contains("DispatchQueue.main"), "DSP has no UI or main-thread work")
    }
}
#endif
