#if KYRO_STANDALONE_TESTS
import AVFoundation
import Foundation

/// Build 155 host checks, in three groups reported separately:
/// 1. Processed audio: real samples through `KyroRadioEQProcessor`, and a WAV
///    file through `KyroRadioAudioTap` via AVAssetReader (AVFoundation's own
///    MTAudioProcessingTap path, the one the AVPlayer radio item uses).
/// 2. Synthetic logic: metadata parsing with representative stream values,
///    track identity and de-duplication, the song log, artwork matching and
///    the bounded lookup, presets and per-station inheritance, layout, backup.
/// 3. Source contracts: player wiring, Library order, protected areas.
@main @MainActor
enum KyroBuild155HostChecks {
    private static var counts: [String: Int] = [:]
    private static var group = ""
    private static func check(_ valid: Bool, _ message: String) {
        precondition(valid, message)
        counts[group, default: 0] += 1
    }

    static func main() async throws {
        let root = CommandLine.arguments.dropFirst().first ?? "."
        group = "processed-audio"
        bypass()
        equalizerResponse()
        clipping()
        leveling()
        try await tapThroughAVFoundation()
        group = "synthetic-logic"
        icyAndTimedMetadata()
        guideEntries()
        identityAndSongLog()
        await songHistoryStore()
        artworkMatching()
        await artworkLookup()
        presetsAndInheritance()
        layout()
        try backup()
        group = "source-contract"
        try contracts(root: root)
        let total = counts.values.reduce(0, +)
        print("Build 155: \(total) checks passed — processed audio \(counts["processed-audio"] ?? 0), synthetic logic \(counts["synthetic-logic"] ?? 0), source contracts \(counts["source-contract"] ?? 0).")
    }

    // MARK: Fixtures

    static let rate = 44_100.0

    static func sine(_ frequency: Double, seconds: Double, dbfs: Float) -> [Float] {
        let amplitude = pow(10, dbfs / 20) * sqrt(2)
        return (0..<Int(seconds * rate)).map { Float(sin(2 * .pi * frequency * Double($0) / rate)) * amplitude }
    }

    static func rms(_ x: ArraySlice<Float>) -> Float {
        let sum = x.reduce(Float(0)) { $0 + $1 * $1 }
        return 20 * log10(max(1e-9, sqrt(sum / Float(max(1, x.count)))))
    }

    /// Runs stereo copies of `input` through one processor in 512-frame blocks.
    static func run(_ input: [Float], _ parameters: KyroRadioDSPParameters,
                    processor: KyroRadioEQProcessor? = nil) -> [Float] {
        let processor = processor ?? KyroRadioEQProcessor(sampleRate: rate, channels: 2)
        var left = input, right = input
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                var offset = 0
                while offset < l.count {
                    let frames = min(512, l.count - offset)
                    processor.process([l.baseAddress! + offset, r.baseAddress! + offset], frames: frames, parameters: parameters)
                    offset += frames
                }
            }
        }
        precondition(left == right, "linked channels stay identical")
        return left
    }

    static func parameters(_ gains: [Float], normalize: Bool = false) -> KyroRadioDSPParameters {
        KyroRadioEQSettings(enabled: true, preset: .custom, customGains: gains, normalize: normalize).dsp
    }

    // MARK: 1. Processed audio

    private static func bypass() {
        let input = sine(440, seconds: 0.5, dbfs: -3).enumerated().map { $1 + Float($0 % 7) * 1e-4 }
        check(run(input, KyroRadioEQSettings.off.dsp) == input, "effects off: every sample is unchanged")
        let flat = KyroRadioEQSettings(enabled: true, preset: .flat, normalize: false)
        check(!flat.isActive && run(input, flat.dsp) == input, "equalizer on at Flat: nothing is processed")
        // Turning effects off after processing returns to bit-exact passthrough.
        let processor = KyroRadioEQProcessor(sampleRate: rate, channels: 2)
        _ = run(input, parameters(KyroRadioEQPreset.rock.gains!), processor: processor)
        check(run(input, KyroRadioEQSettings.off.dsp, processor: processor) == input, "switching off restores passthrough")
    }

    private static func equalizerResponse() {
        let bass = KyroRadioEQPreset.bassBoost.gains!
        let low = sine(64, seconds: 1.5, dbfs: -24), high = sine(4_000, seconds: 1.5, dbfs: -24)
        let lowGain = rms(run(low, parameters(bass))[Int(0.5 * rate)...]) - rms(low[Int(0.5 * rate)...])
        let highGain = rms(run(high, parameters(bass))[Int(0.5 * rate)...]) - rms(high[Int(0.5 * rate)...])
        check(lowGain - highGain > 4.5, "Bass Boost lifts 64 Hz over 4 kHz (\(lowGain) vs \(highGain) dB)")
        check(abs(highGain + 6) < 0.6, "headroom: the input is lowered by the largest boost (\(highGain) dB at 4 kHz)")
        // Measured gain matches the drawn response at several frequencies.
        let curve: [Float] = [3, -4, 6, 0, -6, 2, 5, -3, 4, -2]
        let maxBoost = curve.max()!
        for frequency in [64.0, 250, 1_000, 3_000, 8_000] {
            let tone = sine(frequency, seconds: 1, dbfs: -30)
            let measured = rms(run(tone, parameters(curve))[Int(0.4 * rate)...]) - rms(tone[Int(0.4 * rate)...])
            let expected = Float(KyroRadioEQProcessor.response(gains: curve, at: frequency, sampleRate: rate)) - maxBoost
            check(abs(measured - expected) < 0.6, "\(Int(frequency)) Hz: measured \(measured) dB matches response \(expected) dB")
        }
        let treble = KyroRadioEQPreset.trebleBoost.gains!
        let trebleLow = rms(run(low, parameters(treble))[Int(0.5 * rate)...]) - rms(low[Int(0.5 * rate)...])
        let trebleHigh = rms(run(high, parameters(treble))[Int(0.5 * rate)...]) - rms(high[Int(0.5 * rate)...])
        check(trebleHigh - trebleLow > 3, "Treble Boost lifts 4 kHz over 64 Hz")
        check(KyroRadioEQPreset.allCases.filter { $0 != .custom }.allSatisfy { $0.gains?.count == KyroRadioEQ.bandCount },
              "every preset has ten bands")
    }

    private static func clipping() {
        let loud = sine(64, seconds: 1, dbfs: -0.2).map { min(max($0, -0.99), 0.99) }
        let boosted = run(loud, parameters([12, 12, 12, 0, 0, 0, 0, 0, 0, 0]))
        check(boosted.allSatisfy { abs($0) <= KyroRadioEQProcessor.ceiling + 1e-5 }, "a +12 dB bass boost on a full-scale tone never clips")
        let leveled = run(sine(1_000, seconds: 2, dbfs: -1), KyroRadioEQSettings(normalize: true).dsp)
        check(leveled.allSatisfy { abs($0) <= KyroRadioEQProcessor.ceiling + 1e-5 }, "leveling never clips")
    }

    private static func leveling() {
        let settings = KyroRadioEQSettings(normalize: true).dsp
        let quiet = sine(1_000, seconds: 12, dbfs: -34)
        let quietOut = rms(run(quiet, settings)[Int(9 * rate)...])
        check(quietOut > -34 + 7 && quietOut < -34 + 9.5, "a quiet station is raised, at most +9 dB (\(quietOut) dBFS)")
        let loud = sine(1_000, seconds: 6, dbfs: -6)
        let loudOut = rms(run(loud, settings)[Int(4 * rate)...])
        check(loudOut < -6 - 4 && loudOut > -6 - 7, "a loud station is lowered, at most -6 dB (\(loudOut) dBFS)")
        let near = sine(1_000, seconds: 8, dbfs: -16)
        check(abs(rms(run(near, settings)[Int(6 * rate)...]) + 16) < 1, "a station at the target is left near it")
    }

    /// A real file through AVFoundation with the tap the radio player attaches.
    private static func tapThroughAVFoundation() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kyro155-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("fixture.wav")
        let low = sine(64, seconds: 2, dbfs: -20), high = sine(4_000, seconds: 2, dbfs: -20)
        let samples = low + high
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
        check(KyroRadioAudioTap.supports(URL(string: "https://ice.example.com/stream.mp3")!, isHLS: false)
              && !KyroRadioAudioTap.supports(URL(string: "https://cdn.example.com/live/master.m3u8")!, isHLS: false)
              && !KyroRadioAudioTap.supports(URL(string: "https://cdn.example.com/live")!, isHLS: true),
              "progressive streams are tapped; HLS is not")

        func read(_ parameters: KyroRadioDSPParameters?) async throws -> (samples: [Float], context: KyroRadioTapContext?) {
            let asset = AVURLAsset(url: url)
            let track = try await asset.loadTracks(withMediaType: .audio).first!
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsNonInterleaved: false, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2])
            var context: KyroRadioTapContext?
            if let parameters {
                let control = KyroRadioDSPControl()
                control.parameters = parameters
                let made = KyroRadioTapContext(control: control)
                output.audioMix = KyroRadioAudioTap.audioMix(for: track, context: made)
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
        let original = try await read(nil)
        let bypassed = try await read(KyroRadioEQSettings.off.dsp)
        check(bypassed.context?.wasPrepared == true, "AVFoundation prepared the radio tap with a format Kyro processes")
        check(bypassed.samples == original.samples, "tap attached with effects off: output is sample-identical")
        let boosted = try await read(parameters(KyroRadioEQPreset.bassBoost.gains!))
        check(boosted.samples.count == original.samples.count, "the tap returns every frame")
        let split = Int(2 * rate)
        let lowDelta = rms(boosted.samples[Int(0.5 * rate)..<split]) - rms(original.samples[Int(0.5 * rate)..<split])
        let highDelta = rms(boosted.samples[(split + Int(0.5 * rate))...]) - rms(original.samples[(split + Int(0.5 * rate))...])
        check(lowDelta - highDelta > 4.5, "Bass Boost through AVFoundation lifts the low tone (\(lowDelta) vs \(highDelta) dB)")
        check(boosted.samples.allSatisfy { abs($0) <= KyroRadioEQProcessor.ceiling + 1e-4 }, "tapped output never clips")
    }

    // MARK: 2. Synthetic logic

    private static func icyAndTimedMetadata() {
        let station = "WXRT 93.1"
        check(KyroRadioTrackParser.icy("Pearl Jam - Even Flow", stationName: station)
              == KyroRadioTrack(title: "Even Flow", artist: "Pearl Jam", source: .icy), "ICY 'Artist - Title'")
        check(KyroRadioTrackParser.icy("AC/DC - Back In Black - Remastered", stationName: station)
              == KyroRadioTrack(title: "Back In Black - Remastered", artist: "AC/DC"), "only the first separator splits")
        // Triton/iHeart tagged value, as those streams send it.
        let triton = #"Imagine Dragons - text="Believer" song_spot="M" MediaBaseId="2343880" itunesTrackId="0" amgTrackId="-1" length="00:03:23""#
        check(KyroRadioTrackParser.icy(triton, stationName: station)
              == KyroRadioTrack(title: "Believer", artist: "Imagine Dragons"), "Triton tagged ICY reads text= and the artist")
        let spot = #"iHeartRadio - text="Spot Block" song_spot="T" length="00:00:30""#
        check(KyroRadioTrackParser.icy(spot, stationName: station) == nil, "a non-music spot is not a song")
        for value in ["", "   ", "WXRT 93.1", "wxrt 93.1", "Commercial Break", "Unknown", "https://ads.example.com/x",
                      "www.wxrt.com", "- ", "12345"] {
            check(KyroRadioTrackParser.icy(value, stationName: station) == nil, "'\(value)' is not a song")
        }
        check(KyroRadioTrackParser.icy("WXRT 93.1 - Live", stationName: station) == nil, "station name plus 'Live' is not a song")
        check(KyroRadioTrackParser.icy("Some Song Title", stationName: station)
              == KyroRadioTrack(title: "Some Song Title", artist: nil), "a bare title keeps no invented artist")
        check(KyroRadioTrack(streamTitle: "Bon Jovi - Livin' on a Prayer", stationName: "X")
              == KyroRadioTrack(title: "Livin' on a Prayer", artist: "Bon Jovi"), "Build 128 reading unchanged")
        // HLS ID3 frames (TIT2, TPE1, TALB).
        check(KyroRadioTrackParser.timed(title: "Midnight City", artist: "M83", album: "Hurry Up, We're Dreaming", stationName: station)
              == KyroRadioTrack(title: "Midnight City", artist: "M83", album: "Hurry Up, We're Dreaming", source: .timedMetadata),
              "ID3 title, artist and album")
        check(KyroRadioTrackParser.timed(title: "Daft Punk - One More Time", artist: nil, album: nil, stationName: station)
              == KyroRadioTrack(title: "One More Time", artist: "Daft Punk", source: .timedMetadata), "an ID3 title in 'Artist - Title' form splits")
        check(KyroRadioTrackParser.timed(title: nil, artist: "M83", album: nil, stationName: station) == nil, "no title, no song")
        check(KyroRadioTrackParser.timed(title: station, artist: "Live", album: nil, stationName: station) == nil, "the station's own name is not a song")
        check(KyroRadioTrackParser.timed(title: "Yellow", artist: station, album: nil, stationName: station)
              == KyroRadioTrack(title: "Yellow", artist: nil, source: .timedMetadata), "an artist that is the station is dropped")
    }

    private static func guideEntries() {
        let names = ["SiriusXM Hits 1", "Hits 1", "SiriusXM", "Music: SiriusXM"]
        check(KyroRadioTrackParser.guide(title: "Dua Lipa - Levitating", duration: 210, channelNames: names)
              == KyroRadioTrack(title: "Dua Lipa - Levitating", artist: nil, source: .guide), "a short 'A - B' guide entry is one song")
        check(KyroRadioTrackParser.guide(title: "Dua Lipa - Levitating", duration: 3_600, channelNames: names) == nil,
              "an hour-long block is never a song")
        check(KyroRadioTrackParser.guide(title: "Today's Hits", duration: 240, channelNames: names) == nil, "a title without two sides is not a song")
        check(KyroRadioTrackParser.guide(title: "Hits 1 - Today's Hits", duration: 240, channelNames: names) == nil,
              "an entry naming the channel is not a song")
        check(KyroRadioTrackParser.guide(title: "SiriusXM Hits 1", duration: 240, channelNames: names) == nil, "the channel name is not a song")
        check(KyroRadioTrackParser.guide(title: "Music Choice - Hip-Hop and R&B", duration: 300,
                                         channelNames: ["Music Choice", "Hip-Hop and R&B"]) == nil,
              "a short entry naming the collection or category is not a song")
        check(KyroRadioTrackParser.guide(title: "Stingray - Classic Rock", duration: 1_800, channelNames: ["Classic Rock"]) == nil,
              "a 30-minute Stingray block is not a song")
    }

    private static func identityAndSongLog() {
        let a = KyroRadioTrack(title: "Levitating (feat. DaBaby)", artist: "Dua Lipa")
        let b = KyroRadioTrack(title: "Levitating", artist: "DUA LIPA")
        check(a.identity == b.identity, "identity ignores case and featured artists")
        let now = Date(timeIntervalSince1970: 1_000_000)
        let entry = KyroRadioSongEntry(id: UUID(), title: "Levitating", artist: "Dua Lipa", album: nil, stationID: "s1",
                                       stationName: "Hits", sourceTitle: "Internet Radio", metadataSource: .icy, date: now, artwork: nil)
        check(!KyroRadioSongLog.isNewListen(b, stationID: "s1", at: now.addingTimeInterval(60), in: [entry]),
              "the same song re-sent within 30 minutes is one listen")
        check(KyroRadioSongLog.isNewListen(b, stationID: "s1", at: now.addingTimeInterval(31 * 60), in: [entry]), "after 30 minutes it is a new listen")
        check(KyroRadioSongLog.isNewListen(b, stationID: "s2", at: now.addingTimeInterval(60), in: [entry]), "another station is a new listen")
        check(KyroRadioSongLog.isNewListen(KyroRadioTrack(title: "Physical", artist: "Dua Lipa"), stationID: "s1",
                                           at: now.addingTimeInterval(60), in: [entry]), "a different song is a new listen")
        let other = KyroRadioSongEntry(id: UUID(), title: "Kind of Blue", artist: "Miles Davis", album: nil, stationID: "s2",
                                       stationName: "Jazz 24", sourceTitle: "SiriusXM", metadataSource: .guide, date: now, artwork: nil)
        check(KyroRadioSongLog.filter([entry, other], text: "miles", source: nil) == [other], "search covers artist")
        check(KyroRadioSongLog.filter([entry, other], text: "", source: "SiriusXM") == [other], "filter by music source")
        check(KyroRadioSongLog.sources([entry, other]) == ["Internet Radio", "SiriusXM"], "sources in first-seen order")
    }

    private static func songHistoryStore() async {
        let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kyro155-songs-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        var clock = Date(timeIntervalSince1970: 2_000_000)
        let store = KyroRadioSongHistory(fileURL: file, now: { clock })
        let song = KyroRadioTrack(title: "Even Flow", artist: "Pearl Jam", source: .icy)
        let first = store.record(song, stationID: "s1", stationName: "WXRT", sourceTitle: "Internet Radio")
        check(first != nil && store.record(song, stationID: "s1", stationName: "WXRT", sourceTitle: "Internet Radio") == nil,
              "a repeated metadata event is recorded once")
        clock = clock.addingTimeInterval(240)
        store.record(KyroRadioTrack(title: "Alive", artist: "Pearl Jam"), stationID: "s1", stationName: "WXRT", sourceTitle: "Internet Radio")
        check(store.entries.map(\.title) == ["Alive", "Even Flow"], "newest first")
        let artwork = URL(string: "https://is1-ssl.mzstatic.com/image/thumb/a/600x600bb.jpg")!
        store.update(first!.id, artwork: artwork, resolved: nil)
        check(store.entries.last?.artwork == artwork, "matched artwork is kept with the song")
        for index in 0..<(KyroRadioSongLog.limit + 5) {
            clock = clock.addingTimeInterval(200)
            store.record(KyroRadioTrack(title: "Song \(index)", artist: "Artist"), stationID: "s1", stationName: "WXRT", sourceTitle: "Internet Radio")
        }
        check(store.entries.count == KyroRadioSongLog.limit, "the log is bounded at \(KyroRadioSongLog.limit)")
        KyroRadioSongHistory.flush()
        let reloaded = KyroRadioSongHistory(fileURL: file)
        check(reloaded.entries.count == KyroRadioSongLog.limit && reloaded.entries.first?.title == store.entries.first?.title,
              "songs persist locally across launches")
        store.clear()
        KyroRadioSongHistory.flush()
        check(store.entries.isEmpty && KyroRadioSongHistory(fileURL: file).entries.isEmpty, "Clear removes every song")
    }

    private static func song(_ artist: String, _ title: String, _ album: String = "Album", art: String = "https://is1-ssl.mzstatic.com/image/thumb/x/100x100bb.jpg") -> KyroITunesSong {
        KyroITunesSong(artistName: artist, trackName: title, collectionName: album, artworkUrl100: art)
    }

    private static func artworkMatching() {
        let track = KyroRadioTrack(title: "Levitating", artist: "Dua Lipa")
        let results = [song("Dua Lipa Tribute", "Levitating"), song("Dua Lipa & DaBaby", "Levitating (feat. DaBaby)", "Future Nostalgia")]
        let match = KyroRadioArtworkMatcher.best(results, for: track)
        check(match?.artwork.absoluteString == "https://is1-ssl.mzstatic.com/image/thumb/x/600x600bb.jpg", "a matching song gives 600 px artwork")
        check(match?.track.album == "Future Nostalgia", "the album comes from the matched song")
        check(KyroRadioArtworkMatcher.best([song("Dua Lipa Tribute", "Levitating")], for: track) == nil, "a different artist never matches")
        check(KyroRadioArtworkMatcher.best([song("Dua Lipa", "Physical")], for: track) == nil, "a different title never matches")
        let albumTrack = KyroRadioTrack(title: "Yellow", artist: "Coldplay", album: "Parachutes")
        let preferred = KyroRadioArtworkMatcher.best([song("Coldplay", "Yellow", "Live 2003", art: "https://is1-ssl.mzstatic.com/a/100x100bb.jpg"),
                                                      song("Coldplay", "Yellow", "Parachutes", art: "https://is1-ssl.mzstatic.com/b/100x100bb.jpg")], for: albumTrack)
        check(preferred?.artwork.absoluteString.contains("/b/") == true, "the stated album wins")
        let guide = KyroRadioTrack(title: "Levitating - Dua Lipa", artist: nil, source: .guide)
        let resolved = KyroRadioArtworkMatcher.best([song("Dua Lipa", "Levitating")], for: guide)
        check(resolved?.track == KyroRadioTrack(title: "Levitating", artist: "Dua Lipa", album: "Album", source: .guide),
              "a guide line matches in either order and settles the artist")
        check(KyroRadioArtworkMatcher.best([song("Dua Lipa", "Levitating", art: "https://evil.example.com/100x100bb.jpg")], for: track) == nil,
              "artwork only from Apple's image host")
        check(KyroRadioArtworkMatcher.largeArtwork("http://is1.mzstatic.com/a/100x100bb.jpg")?.scheme == "https", "artwork is fetched over https")
        check(KyroRadioArtworkMatcher.sameArtist("The Beatles", "Beatles") && !KyroRadioArtworkMatcher.sameArtist("Beatles", "Beat"),
              "artist matching is exact after normalizing")
    }

    final class Calls: @unchecked Sendable {
        var urls: [URL] = []
        var dates: [Date] = []
        let lock = NSLock()
        func add(_ url: URL, _ date: Date) { lock.lock(); urls.append(url); dates.append(date); lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return urls.count }
    }

    final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 3_000_000)
    }

    private static func artworkLookup() async {
        let calls = Calls()
        let clock = Clock()
        let body = #"{"resultCount":1,"results":[{"artistName":"Pearl Jam","trackName":"Even Flow","collectionName":"Ten","artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/ten/100x100bb.jpg"}]}"#
        let lookup = KyroRadioArtworkLookup(fetch: { url in
            calls.add(url, clock.now)
            try await Task.sleep(nanoseconds: 50_000_000)
            return Data(body.utf8)
        }, defaults: nil, now: { clock.now }, country: "US")
        let track = KyroRadioTrack(title: "Even Flow", artist: "Pearl Jam")
        async let one = lookup.match(for: track)
        async let two = lookup.match(for: track)
        let (a, b) = await (one, two)
        check(a?.track.album == "Ten" && a == b && calls.count == 1, "concurrent lookups for one song share one request")
        _ = await lookup.match(for: track)
        check(calls.count == 1, "a cached song makes no request")
        let sent = calls.urls.first.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        check(sent?.host == "itunes.apple.com" && sent?.queryItems?.first { $0.name == "term" }?.value == "pearl jam even flow",
              "only the artist and song title are sent")
        check(sent?.queryItems?.allSatisfy { ["term", "media", "entity", "limit", "country"].contains($0.name) } == true,
              "no station, stream or provider detail in the request")
        _ = await lookup.match(for: KyroRadioTrack(title: "Alive", artist: "Pearl Jam"))
        check(calls.count == 1, "a second song within 3 seconds is not looked up (rate limit)")
        clock.now = clock.now.addingTimeInterval(4)
        let miss = await lookup.match(for: KyroRadioTrack(title: "Unknown Rarity", artist: "Nobody"))
        check(miss == nil && calls.count == 2, "a song without a confident match keeps the station logo")
        clock.now = clock.now.addingTimeInterval(4)
        _ = await lookup.match(for: KyroRadioTrack(title: "Unknown Rarity", artist: "Nobody"))
        check(calls.count == 2, "a recent miss is cached, not retried")
        for index in 0..<30 {
            clock.now = clock.now.addingTimeInterval(3.1)
            _ = await lookup.match(for: KyroRadioTrack(title: "Track \(index)", artist: "Band"))
        }
        let requests = await lookup.networkRequests
        check(requests == calls.count, "every request is counted")
        let busiest = calls.dates.map { start in calls.dates.filter { $0 >= start && $0.timeIntervalSince(start) < 60 }.count }.max() ?? 0
        check(busiest <= KyroRadioArtworkLookup.maxPerMinute && calls.count < 32,
              "at most \(KyroRadioArtworkLookup.maxPerMinute) lookups in any minute (busiest \(busiest), total \(calls.count))")
    }

    private static func presetsAndInheritance() {
        check(KyroRadioEQSettings() == .off && !KyroRadioEQSettings().isActive, "effects are off by default")
        check(KyroRadioEQ.clamped([20, -20, .nan, 1.26]) == [12, -12, 0, 1.5, 0, 0, 0, 0, 0, 0], "gains are clamped and stepped")
        let suite = "kyro155-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = KyroRadioAudioEffects(defaults: defaults)
        var changes = 0
        store.onChange = { changes += 1 }
        store.edit(stationID: nil) { $0.enabled = true; $0.preset = .rock }
        check(store.effective(for: "a").preset == .rock && store.effective(for: nil).preset == .rock, "a station without its own settings follows global")
        store.setOverride(true, stationID: "a")
        store.edit(stationID: "a") { $0.preset = .jazz }
        check(store.effective(for: "a").preset == .jazz && store.effective(for: "b").preset == .rock, "an override applies to its station only")
        store.edit(stationID: "b") { $0.normalize = true }
        check(store.state.global.normalize && !store.effective(for: "a").normalize, "editing a station without an override edits global")
        store.setBand(2, gain: 4, stationID: "a")
        check(store.effective(for: "a").preset == .custom && store.effective(for: "a").gains[2] == 4, "moving a band makes the curve Custom")
        check(store.savePreset(named: "  Car  ", gains: store.effective(for: "a").gains), "save a custom preset")
        check(store.savePreset(named: "car", gains: KyroRadioEQ.flat) && store.state.savedPresets.count == 1, "the same name updates, not duplicates")
        store.apply(store.state.savedPresets[0], stationID: nil)
        check(store.state.global.customName == "Car" && store.state.global.preset == .custom, "applying a saved preset")
        for index in 0..<20 { _ = store.savePreset(named: "P\(index)", gains: KyroRadioEQ.flat) }
        check(store.state.savedPresets.count == KyroRadioAudioEffectsState.maxSavedPresets, "saved presets are bounded")
        let reloaded = KyroRadioAudioEffects(defaults: defaults)
        check(reloaded.state == store.state, "effects persist")
        store.setOverride(false, stationID: "a")
        check(store.effective(for: "a") == store.state.global, "removing an override returns the station to global")
        store.resetToFlat(stationID: nil)
        check(store.state.global.gains == KyroRadioEQ.flat && !store.state.global.equalizes, "Reset to Flat")
        check(changes > 5, "the player is told about every change")
        store.resetAll()
        check(store.state == KyroRadioAudioEffectsState(), "Reset All")
    }

    private static func layout() {
        var layout = KyroRadioLibraryLayout()
        check(layout.visible == [.recentStations, .favoriteStations, .mostListened, .favoriteGenres,
                                 .collections, .recentSongs, .sources, .statistics], "default Library order")
        layout.move(.recentSongs, by: -5)
        layout.hidden.formUnion([.favoriteStations, .collections])
        check(layout.visible == [.recentSongs, .recentStations, .mostListened, .favoriteGenres, .sources, .statistics], "reorder and hide")
        check(KyroRadioLibraryLayout.normalized([.sources, .recentStations, .favoriteStations, .recentSongs])
              == [.sources, .statistics, .recentStations, .favoriteStations, .mostListened,
                  .favoriteGenres, .collections, .recentSongs], "missing sections return after their anchors")
        let d = Date(timeIntervalSince1970: 0)
        let recent = KyroRadioLibraryShelves.recent(
            (0..<6).map { .init(id: "r\($0)", date: d.addingTimeInterval(Double($0 * 10))) },
            (0..<6).map { .init(id: "i\($0)", date: d.addingTimeInterval(Double($0 * 10 + 5))) } + [.init(id: "r5", date: d)])
        check(recent.count == 8 && recent.first == "i5" && Set(recent).count == 8, "eight distinct recent stations, newest first")
    }

    private static func backup() throws {
        var state = KyroRadioAudioEffectsState()
        state.global = KyroRadioEQSettings(enabled: true, preset: .custom, customGains: [12, -12, 3.5, 0, 0, 0, 0, 0, -0.5, 6],
                                           customName: "Night Drive", normalize: true)
        state.savedPresets = [.init(id: UUID(), name: "Night Drive", gains: state.global.customGains)]
        let value = KyroRadioEffectsBackup.encode(state)
        check(!SettingsBackupSafety.isSuspiciousValue(value), "effects backup holds no link-like values")
        if case .record(let fields) = value {
            check(fields.count <= SettingsBackupSafety.maxRecordMembers && fields.keys.allSatisfy { !SettingsBackupSafety.isSensitiveName($0) },
                  "effects backup keys are safe")
            func strings(_ v: BackupValue) -> [String] {
                switch v { case .string(let s): [s]; case .array(let a): a.flatMap(strings); case .record(let r): r.values.flatMap(strings); default: [] }
            }
            check(strings(value).allSatisfy { $0.count <= SettingsBackupSafety.maxStringValueLength }, "every effects string fits a backup")
        }
        let decoded = KyroRadioEffectsBackup.decode(value)
        check(decoded?.global == state.global.normalized && decoded?.presets.map(\.gains) == [state.global.customGains], "effects round-trip")
        check(KyroRadioEffectsBackup.decode(.record(["enabled": .bool(true)])) == nil, "a malformed effects value is refused")
        let uuid = UUID().uuidString.lowercased()
        let overrides: [String: KyroRadioEQSettings] = [uuid: .init(enabled: true, preset: .vocal, normalize: true),
                                                        "\(UUID().uuidString):channel-9": .init(enabled: true, preset: .rock)]
        let stations = KyroRadioEffectsBackup.encodeStations(overrides)
        check(!SettingsBackupSafety.isSuspiciousValue(stations), "station effects hold no links")
        check(KyroRadioEffectsBackup.decodeStations(stations)?.keys.sorted() == [uuid], "only Radio Browser stations are portable; IPTV channels stay local")
        check(KyroRadioEffectsBackup.decodeStations(stations)?[uuid]?.preset == .vocal, "station effects round-trip")
        if case .array(let rows) = stations { check(rows.allSatisfy { if case .string(let s) = $0 { s.count <= 64 } else { false } }, "station rows fit") }
        var layout = KyroRadioLibraryLayout()
        layout.move(.sources, by: -3)
        layout.hidden = [.recentSongs]
        check(KyroRadioLibraryLayout(backup: layout.backupValue) == layout, "layout round-trip")
        if case .record(let fields) = layout.backupValue {
            check(fields.keys.allSatisfy { !SettingsBackupSafety.isSensitiveName($0) }, "layout keys are safe")
        }
        var prefs = KyroRadioTrackPreferences()
        prefs.artworkLookup = false
        check(KyroRadioTrackPreferences(backup: prefs.backupValue) == prefs, "song details preferences round-trip")
        let song = try JSONEncoder().encode(KyroRadioTrackPreferences())
        check(!String(decoding: song, as: UTF8.self).contains("title"), "song preferences never carry songs")
    }

    // MARK: 3. Source contracts

    private static func contracts(root: String) throws {
        func source(_ path: String) throws -> String { try String(contentsOfFile: root + "/iosApp/iosApp/Kyro/" + path, encoding: .utf8) }
        let player = try source("Radio/KyroRadioPlayer.swift")
        check(player.components(separatedBy: "AVPlayer(playerItem:").count == 2, "one AVPlayer per station: no extra stream for metadata")
        check(player.contains("center.nextTrackCommand.isEnabled = false") && player.contains("center.changePlaybackPositionCommand.isEnabled = false"),
              "no next-song, seek or scrub commands on a live stream")
        check(!player.contains("shuffleCommand") && !player.contains("repeatCommand"), "no shuffle or repeat")
        check(player.contains("clearTrack(publish: false)\n        tapContext = nil"), "tearing down a connection clears the song")
        check(player.contains("KyroRadioArtworkLookup.shared.match(for: next)"), "artwork is looked up only when the song changes")
        check(player.contains("guard icy != nil || title != nil || artist != nil else { return }"), "timestamp-only ID3 frames are ignored")
        check(player.contains("SharedNowPlayingArbiter.shared.claim"), "Now Playing ownership kept")
        let engine = try source("Radio/KyroIPTVAudioEngine.swift")
        check(engine.contains("audioShaping: leveling ? Self.leveling : AudioShaping()") && engine.contains(".software"),
              "IPTV leveling rides the existing AetherEngine audio-only load")
        check(engine.contains("_ = try await engine.load(url: url, options: options)"), "the original IPTV address is still played")
        let views = try source("Radio/KyroRadioViews.swift")
        check(views.contains("case library, discover, history"), "Library, Discover, History order")
        check(views.contains("var section: KyroRadioView.Section = .library"), "Library is the default section")
        let actions = try source("Radio/KyroRadioPlayerActions.swift")
        check(actions.contains("action(\"slider.vertical.3\", \"EQ\""), "one EQ control in the shared action bar")
        let modern = try source("Podcasts/KyroModernPlayers.swift")
        let turntable = try source("Radio/KyroRadioTurntable.swift")
        check(modern.contains("KyroRadioPlayerActionBar(") && turntable.contains("KyroRadioPlayerActionBar("), "all three themes show the action bar")
        check(modern.contains("player.trackArtwork ?? player.station?.favicon") && turntable.contains("player.trackArtwork"),
              "matched artwork shows in Modern Stream and the turntable panel; station logo otherwise")
        let backup = try source("Radio/KyroRadioBackupSettings.swift")
        for id in ["radio.audioEffects", "radio.stationEffects", "radio.libraryLayout", "radio.songDetails"] {
            check(backup.contains("\"\(id)\""), "\(id) is backed up")
        }
        check(!backup.contains("KyroRadioSongHistory"), "song history is never backed up")
        let home = try source("Radio/KyroRadioLibraryHome.swift")
        check(!home.contains(".onAppear") && !home.contains("player.play(") , "entering Library starts no audio")
    }
}
#endif
