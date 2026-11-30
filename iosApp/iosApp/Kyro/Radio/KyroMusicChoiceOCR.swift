#if os(iOS) || KYRO_STANDALONE_TESTS
import Foundation
import Vision
import CoreGraphics
import CoreVideo

enum KyroMusicChoiceOCR {
    /// Acceptance failed on a known H.264-reencoded frame. Do not wire this into playback/history.
    static let productionEnabled = false
    struct Line: Sendable {
        let text: String
        let confidence: Float
        let box: CGRect
    }
    struct Reading: Equatable, Sendable {
        let track: KyroRadioTrack
        let layout: String
        var identity: String { track.identity + "|" + (track.album ?? "") + "|\(track.releaseYear ?? 0)" }
    }
    static func recognize(_ image: CGImage) throws -> (Reading?, [Line]) {
        try recognize(VNImageRequestHandler(cgImage: image))
    }
    static func catalogCandidates(_ image: CGImage) throws -> ([Reading], [Line]) {
        try samples(VNImageRequestHandler(cgImage: image), catalog: true)
    }
    static func recognize(_ buffer: CVPixelBuffer) throws -> (Reading?, [Line]) {
        try recognize(VNImageRequestHandler(cvPixelBuffer: buffer))
    }
    private static func recognize(_ handler: VNImageRequestHandler) throws -> (Reading?, [Line]) {
        let (readings, observed) = try samples(handler, catalog: false)
        return (readings.last, observed)
    }
    private static func key(_ reading: Reading) -> String {
        reading.identity.lowercased().filter { $0.isLetter || $0.isNumber }
    }
    private static func samples(_ handler: VNImageRequestHandler, catalog: Bool) throws -> ([Reading], [Line]) {
        let survey = request()
        try handler.perform([survey])
        let observed = lines(survey)
        guard let seed = parse(observed) else { return ([], observed) }
        let fullCorrected = request()
        fullCorrected.usesLanguageCorrection = true
        try handler.perform([fullCorrected])
        let fullReading = parse(lines(fullCorrected))
        if let agreed = fullReading, key(seed) == key(agreed) { return ([seed, agreed], observed) }
        // Survey only identifies the branded layout. Read the provider's metadata band
        // independently, excluding the trivia/artwork region from both final passes.
        let region = seed.layout == "quoted-header" ? CGRect(x: 0.19, y: 0.58, width: 0.78, height: 0.38)
            : CGRect(x: 0.02, y: 0.05, width: 0.72, height: 0.35)
        let literal = request(), corrected = request()
        literal.regionOfInterest = region
        corrected.regionOfInterest = region
        corrected.usesLanguageCorrection = true
        try handler.perform([literal, corrected])
        let outside = observed.filter {
            !$0.box.intersects(region) || $0.text.lowercased() == "mc" || nearBrand($0.text)
        }
        let first = outside + lines(literal), second = outside + lines(corrected)
        let a = parse(first), b = parse(second)
        if catalog { return ([seed, fullReading, a, b].compactMap { $0 }, first) }
        guard let a, let b, let fullReading, key(a) == key(b), key(fullReading) == key(b) else { return ([], first) }
        return ([b], first)
    }
    static func request() -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.009
        return request
    }
    static func lines(_ request: VNRecognizeTextRequest) -> [Line] {
        (request.results ?? []).compactMap {
            guard let text = $0.topCandidates(1).first else { return nil }
            let region = request.regionOfInterest, box = $0.boundingBox
            let full = CGRect(x: region.minX + box.minX * region.width, y: region.minY + box.minY * region.height,
                              width: box.width * region.width, height: box.height * region.height)
            return Line(text: text.string, confidence: text.confidence, box: full)
        }
    }
    private static func nearBrand(_ text: String) -> Bool {
        let value = Array(KyroMusicClassifier.tokens(text).joined()), target = Array("musicchoice")
        guard (9...13).contains(value.count) else { return false }
        var previous = Array(0...target.count)
        for (i, character) in value.enumerated() {
            var row = [i + 1]
            for (j, expected) in target.enumerated() {
                row.append(min(row[j] + 1, previous[j + 1] + 1, previous[j] + (character == expected ? 0 : 1)))
            }
            previous = row
        }
        return previous[target.count] <= 2
    }
    static func parse(_ observations: [Line]) -> Reading? {
        let brandLines = observations.filter { $0.confidence >= 0.8 && $0.box.minX < 0.45 }
        let brand = brandLines.map(\.text).joined(separator: " ")
        let logo = brandLines.contains { $0.text.trimmingCharacters(in: .whitespaces).lowercased() == "mc" }
        // A stylized logo may have up to two OCR character errors, but only together
        // with the separate MC mark. Never apply fuzzy correction to song fields.
        let variant = brandLines.contains { nearBrand($0.text) }
        guard KyroMusicClassifier.tokens(brand).joined().contains("musicchoice") || (logo && variant) else { return nil }
        let reliable = observations.filter { $0.confidence >= 0.8 }
        // Legacy labeled lower-left strip. Never include the right-hand ARTIST FACT panel.
        let lower = reliable.filter { $0.box.midY < 0.4 && $0.box.maxX < 0.74 }.sorted { $0.box.midY > $1.box.midY }
        var rows: [(CGRect, String)] = []
        for line in lower {
            if let index = rows.firstIndex(where: { abs($0.0.midY - line.box.midY) < 0.018 }) {
                let old = rows[index]
                rows[index] = (old.0.union(line.box), old.0.minX < line.box.minX ? old.1 + " " + line.text : line.text + " " + old.1)
            } else { rows.append((line.box, line.text)) }
        }
        func field(_ label: String) -> String? {
            rows.compactMap { row in
                let parts = row.1.split(separator: ":", maxSplits: 1).map(String.init)
                guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == label else { return nil }
                return parts[1].trimmingCharacters(in: .whitespaces)
            }.first
        }
        if let title = field("song"), let artist = field("artist"), let album = field("album") {
            return reading(title: title, artist: artist, album: album, layout: "labeled-band")
        }
        // Modern upper header: artist, a quoted title, then album (year), sharing one left edge.
        // Quoted trivia below the header is deliberately outside this recognition region.
        let upper = reliable.filter { $0.box.midY > 0.58 && $0.box.minX > 0.20 }.sorted { $0.box.midY > $1.box.midY }
        for index in upper.indices where index > 0 && index + 1 < upper.count {
            let title = upper[index], artist = upper[index - 1], album = upper[index + 1]
            guard title.text.first.map({ "\"“”".contains($0) }) == true,
                  abs(title.box.minX - artist.box.minX) < 0.06, abs(title.box.minX - album.box.minX) < 0.06,
                  artist.box.midY - title.box.midY < 0.07, title.box.midY - album.box.midY < 0.07,
                  album.text.range(of: #"\((?:19|20)\d{2}\)\s*$"#, options: .regularExpression) != nil else { continue }
            if let reading = reading(title: title.text, artist: artist.text, album: album.text, layout: "quoted-header") { return reading }
        }
        return nil
    }
    private static func reading(title: String, artist: String, album: String, layout: String) -> Reading? {
        let combined = (title + " " + artist + " " + album).lowercased()
        guard !["did you know", "artist fact", "subscribe", "advertisement", "commercial break", "http", "www.", "visit us", "download the app"]
            .contains(where: combined.contains) else { return nil }
        let cleanTitle = title.trimmingCharacters(in: CharacterSet(charactersIn: "\"“” "))
        var album = album.trimmingCharacters(in: .whitespaces)
        var year: Int?
        if let range = album.range(of: #"\((?:19|20)\d{2}\)\s*$"#, options: .regularExpression) {
            year = Int(album[range].filter(\.isNumber))
            guard let year, year <= Calendar(identifier: .gregorian).component(.year, from: Date()) else { return nil }
            album = String(album[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        guard !album.isEmpty, album.count <= 160,
              var track = KyroRadioTrackParser.timed(title: cleanTitle, artist: artist, album: album, stationName: "Music Choice"),
              track.artist != nil else { return nil }
        track.source = .visual
        // Unlike ambiguous in-band tags, these layouts explicitly name the album,
        // including releases whose album and title are the same.
        track.album = album
        track.releaseYear = year
        return Reading(track: track, layout: layout)
    }
    struct Confirmation {
        private var last: (String, Double)?
        mutating func consume(_ reading: Reading?, sourceTime: Double) -> Bool {
            guard let reading, sourceTime.isFinite else { last = nil; return false }
            defer { last = (reading.identity, sourceTime) }
            guard let last else { return false }
            return last.0 == reading.identity && (10...40).contains(sourceTime - last.1)
        }
    }
}

/// Deliberately separate from the ordinary artwork matcher: edition markers and
/// featured credits are significant when a catalogue result validates OCR.
enum KyroMusicChoiceCatalog {
    private static func key(_ text: String) -> String {
        String(text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber })
    }

    private static func near(_ a: String, _ b: String) -> Bool {
        if a == b { return !a.isEmpty }
        guard (8...160).contains(min(a.count, b.count)), abs(a.count - b.count) <= 1 else { return false }
        let x = Array(a), y = Array(b)
        if x.count == y.count { return zip(x, y).filter { $0 != $1 }.count == 1 }
        let shorter = x.count < y.count ? x : y, longer = x.count < y.count ? y : x
        let prefix = zip(shorter, longer).prefix { $0 == $1 }.count
        return shorter.dropFirst(prefix).elementsEqual(longer.dropFirst(prefix + 1))
    }

    private static func credit(_ title: String, artist: String) -> (String, String) {
        guard let range = title.range(of: #"\s*[\[(](?:feat\.?|ft\.?|featuring)\s+[^\])]+[\])]"#,
                                      options: [.regularExpression, .caseInsensitive]) else { return (title, artist) }
        let featured = title[range].dropFirst().trimmingCharacters(in: .whitespaces)
        let name = featured.split(separator: " ", maxSplits: 1).last?.dropLast() ?? ""
        var song = title
        song.removeSubrange(range)
        return (song, artist + " / " + name)
    }

    static func match(_ readings: [KyroMusicChoiceOCR.Reading], songs: [KyroITunesSong]) -> KyroRadioTrack? {
        guard readings.count >= 2 else { return nil }
        var resolved: [KyroRadioTrack] = []
        for reading in readings {
            guard let observedArtist = reading.track.artist else { return nil }
            let observed = credit(reading.track.title, artist: observedArtist)
            let title = key(observed.0), artist = key(observed.1)
            let album = reading.track.album.map(key)
            var ranked: [(score: Int, track: KyroRadioTrack)] = []
            for song in songs {
                guard let name = song.trackName, let performer = song.artistName else { continue }
                let candidate = credit(name, artist: performer)
                let t = key(candidate.0), a = key(candidate.1)
                guard near(title, t), near(artist, a), title == t || artist == a else { continue }
                let collection = song.collectionName.map(key)
                let albumScore: Int
                if let album, let collection, near(album, collection) {
                    albumScore = album == collection ? 2 : 1
                } else { albumScore = 0 }
                // A fuzzy primary field needs independent album support.
                guard title == t && artist == a || albumScore > 0 else { continue }
                var track = KyroRadioTrack(title: candidate.0, artist: candidate.1, album: song.collectionName, source: .visual)
                track.artworkURL = KyroRadioArtworkMatcher.largeArtwork(song.artworkUrl100)
                let score = (title == t && artist == a ? 3 : 0) + albumScore
                ranked.append((score, track))
            }
            guard let score = ranked.map(\.score).max() else { return nil }
            let best = ranked.filter { $0.score == score }.map(\.track)
            guard var chosen = best.first, best.allSatisfy({ sameRelease($0, chosen) }) else { return nil }
            if !best.allSatisfy({ $0.artworkURL == chosen.artworkURL }) { chosen.artworkURL = nil }
            resolved.append(chosen)
        }
        guard var first = resolved.first, resolved.allSatisfy({ sameRelease(first, $0) }) else { return nil }
        if !resolved.allSatisfy({ $0.artworkURL == first.artworkURL }) { first.artworkURL = nil }
        // A store track date is not necessarily the displayed album's release year.
        let years = Set(readings.map { $0.track.releaseYear })
        first.releaseYear = years.count == 1 ? readings[0].track.releaseYear : nil
        return first
    }

    private static func sameRelease(_ left: KyroRadioTrack, _ right: KyroRadioTrack) -> Bool {
        key(left.title) == key(right.title) && left.artist.map(key) == right.artist.map(key)
            && left.album.map(key) == right.album.map(key)
    }
}
#endif

// Unshipped controller retained for review only. Accuracy acceptance failed; no app caller,
// settings row or history/system-metadata integration is enabled in the normal build.
#if os(iOS) && KYRO_MUSICCHOICE_OCR_RESEARCH
import AetherEngine
import UIKit
import Observation

@MainActor @Observable
final class KyroMusicChoiceOCRSettings {
    static let shared = KyroMusicChoiceOCRSettings()
    var onChange: (() -> Void)?
    var enabled = UserDefaults.standard.bool(forKey: "kyrox.radio.musicChoiceOCRPrototype.v1") {
        didSet { UserDefaults.standard.set(enabled, forKey: "kyrox.radio.musicChoiceOCRPrototype.v1"); onChange?() }
    }
}

@MainActor final class KyroMusicChoiceOCRController {
    var onReading: ((KyroMusicChoiceOCR.Reading?, Bool) -> Void)?
    private var task: Task<Void, Never>?
    private var isWorking = false
    private var tap: (() -> AsyncStream<MetadataVideoFrame>?)?
    private var detach: (() -> Void)?
    private var station: String?
    private var observers: [NSObjectProtocol] = []
    init() {
        observers = [
            NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.suspend() }
            },
            NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.begin() }
            }
        ]
    }
    func start(station: String, tap: @escaping () -> AsyncStream<MetadataVideoFrame>?, detach: @escaping () -> Void) {
        guard self.station != station else { begin(); return }
        stop(); self.station = station; self.tap = tap; self.detach = detach; begin()
    }
    private func begin() {
        guard KyroMusicChoiceOCR.productionEnabled, task == nil, station != nil, UIApplication.shared.applicationState == .active,
              KyroMusicChoiceOCRSettings.shared.enabled, let frames = tap?() else { return }
        task = Task { [weak self] in
            var confirmation = KyroMusicChoiceOCR.Confirmation()
            for await frame in frames {
                guard !Task.isCancelled else { break }
                // The audio host reads ahead. Delay the image until its source PTS reaches the audio clock.
                let due = frame.capturedUptime + frame.secondsAheadOfAudio
                let remaining = due - ProcessInfo.processInfo.systemUptime
                guard remaining >= -2 else {
                    _ = confirmation.consume(nil, sourceTime: frame.sourceTime)
                    self?.onReading?(nil, false)
                    continue
                }
                try? await Task.sleep(for: .seconds(max(0, remaining)))
                guard !Task.isCancelled, UIApplication.shared.applicationState == .active else { break }
                guard let self, !self.isWorking else { continue }
                self.isWorking = true
                let result = await Task.detached(priority: .utility) { () -> (KyroMusicChoiceOCR.Reading?, Double) in
                    let start = ProcessInfo.processInfo.systemUptime
                    let reading = try? KyroMusicChoiceOCR.recognize(frame.pixelBuffer).0
                    return (reading ?? nil,
                            (ProcessInfo.processInfo.systemUptime - start) * 1000)
                }.value
                self.isWorking = false
                guard !Task.isCancelled else { break }
                guard ProcessInfo.processInfo.systemUptime - due <= 2.5 else {
                    _ = confirmation.consume(nil, sourceTime: frame.sourceTime)
                    self.onReading?(nil, false)
                    continue
                }
                let confirmed = confirmation.consume(result.0, sourceTime: frame.sourceTime)
                self.onReading?(result.0, confirmed)
                KyroLifecycleJournal.record("radio", "musicchoice_ocr", "read=\(result.0 == nil ? 0 : 1) confirmed=\(confirmed ? 1 : 0) decode_ms=\(Int(frame.decodeMilliseconds)) vision_ms=\(Int(result.1)) packets=\(frame.packetCount)")
            }
        }
    }
    private func suspend() { task?.cancel(); task = nil; detach?(); onReading?(nil, false) }
    func stop() { suspend(); station = nil; tap = nil; detach = nil }
    deinit { observers.forEach(NotificationCenter.default.removeObserver) }
}
#endif
