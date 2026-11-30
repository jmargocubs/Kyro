#if os(iOS) || KYRO_STANDALONE_TESTS
import Foundation
import Vision
import CoreGraphics
import CoreVideo

/// Raw observations are kept only in the explicitly requested single-frame diagnostic.
/// `KyroMusicChoiceCatalog` must still validate the song identity before display.
enum KyroMusicChoiceOCR {
    struct Line: Sendable {
        let text: String
        let confidence: Float
        let box: CGRect
        var visionBox: CGRect? = nil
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
    typealias Trace = (String, [Line], String) -> Void

    static func catalogCandidates(_ buffer: CVPixelBuffer, trace: Trace? = nil) throws -> ([Reading], [Line]) {
        try samples(VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up), catalog: true, trace: trace)
    }
    private static func recognize(_ handler: VNImageRequestHandler) throws -> (Reading?, [Line]) {
        let (readings, observed) = try samples(handler, catalog: false)
        return (readings.last, observed)
    }
    private static func key(_ reading: Reading) -> String {
        reading.identity.lowercased().filter { $0.isLetter || $0.isNumber }
    }
    private static func samples(_ handler: VNImageRequestHandler, catalog: Bool, trace: Trace? = nil) throws -> ([Reading], [Line]) {
        func perform(_ requests: [VNRecognizeTextRequest], stage: String) throws {
            do { try handler.perform(requests) }
            catch {
                trace?(stage, [], "vision_error")
                throw error
            }
        }
        func inspect(_ lines: [Line], stage: String, raw: [Line]? = nil) -> Reading? {
            var reason = ""
            let reading = parse(lines, reason: &reason)
            trace?(stage, raw ?? lines, reason)
            return reading
        }
        let survey = request()
        try perform([survey], stage: "full_literal")
        let observed = lines(survey)
        guard let seed = inspect(observed, stage: "full_literal") else { return ([], observed) }
        let fullCorrected = request()
        fullCorrected.usesLanguageCorrection = true
        try perform([fullCorrected], stage: "full_corrected")
        let fullReading = inspect(lines(fullCorrected), stage: "full_corrected")
        if let agreed = fullReading, key(seed) == key(agreed) { return ([seed, agreed], observed) }
        // Survey only identifies the branded layout. Read the provider's metadata band
        // independently, excluding the trivia/artwork region from both final passes.
        let region = seed.layout == "quoted-header" ? CGRect(x: 0.19, y: 0.58, width: 0.78, height: 0.38)
            : CGRect(x: 0.02, y: 0.05, width: 0.72, height: 0.35)
        let literal = request(), corrected = request()
        literal.regionOfInterest = region
        corrected.regionOfInterest = region
        corrected.usesLanguageCorrection = true
        try perform([literal, corrected], stage: "metadata_crops")
        let outside = observed.filter {
            !$0.box.intersects(region) || $0.text.lowercased() == "mc" || nearBrand($0.text)
        }
        let rawLiteral = lines(literal), rawCorrected = lines(corrected)
        let first = outside + rawLiteral, second = outside + rawCorrected
        let a = inspect(first, stage: "\(seed.layout)_crop_literal", raw: rawLiteral)
        let b = inspect(second, stage: "\(seed.layout)_crop_corrected", raw: rawCorrected)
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
            return Line(text: text.string, confidence: text.confidence, box: full, visionBox: box)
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
        var reason = ""
        return parse(observations, reason: &reason)
    }

    static func parse(_ observations: [Line], reason: inout String) -> Reading? {
        guard !observations.isEmpty else { reason = "no_vision_observations"; return nil }
        let brandLines = observations.filter { $0.confidence >= 0.8 && $0.box.minX < 0.45 }
        let brand = brandLines.map(\.text).joined(separator: " ")
        let logo = brandLines.contains { $0.text.trimmingCharacters(in: .whitespaces).lowercased() == "mc" }
        // A stylized logo may have up to two OCR character errors, but only together
        // with the separate MC mark. Never apply fuzzy correction to song fields.
        let variant = brandLines.contains { nearBrand($0.text) }
        guard KyroMusicClassifier.tokens(brand).joined().contains("musicchoice") || (logo && variant) else {
            reason = "no_confident_left_music_choice_brand eligible_lines=\(brandLines.count) mc=\(logo) variant=\(variant)"
            return nil
        }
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
        let fields = ["song", "artist", "album"].map { ($0, field($0)) }
        if let title = fields[0].1, let artist = fields[1].1, let album = fields[2].1 {
            return reading(title: title, artist: artist, album: album, layout: "labeled-band", reason: &reason)
        }
        // Modern upper header: artist, a quoted title, then album (year), sharing one left edge.
        // Quoted trivia below the header is deliberately outside this recognition region.
        let upper = reliable.filter { $0.box.midY > 0.58 && $0.box.minX > 0.20 }.sorted { $0.box.midY > $1.box.midY }
        var upperReasons: [String] = []
        for index in upper.indices where index > 0 && index + 1 < upper.count {
            let title = upper[index], artist = upper[index - 1], album = upper[index + 1]
            guard title.text.first.map({ "\"“”".contains($0) }) == true else {
                upperReasons.append("\(index):title_not_quoted"); continue
            }
            guard abs(title.box.minX - artist.box.minX) < 0.06, abs(title.box.minX - album.box.minX) < 0.06 else {
                upperReasons.append("\(index):left_edges_mismatch"); continue
            }
            guard artist.box.midY - title.box.midY < 0.07, title.box.midY - album.box.midY < 0.07 else {
                upperReasons.append("\(index):row_spacing"); continue
            }
            guard album.text.range(of: #"\((?:19|20)\d{2}\)\s*$"#, options: .regularExpression) != nil else {
                upperReasons.append("\(index):missing_album_year"); continue
            }
            if let reading = reading(title: title.text, artist: artist.text, album: album.text, layout: "quoted-header", reason: &reason) { return reading }
            upperReasons.append("\(index):\(reason)")
        }
        reason = "lower_missing=\(fields.filter { $0.1 == nil }.map(\.0).joined(separator: ",")) upper_count=\(upper.count) upper_rejections=\(upperReasons.joined(separator: ","))"
        return nil
    }
    private static func reading(title: String, artist: String, album: String, layout: String, reason: inout String) -> Reading? {
        let combined = (title + " " + artist + " " + album).lowercased()
        guard !["did you know", "artist fact", "subscribe", "advertisement", "commercial break", "http", "www.", "visit us", "download the app"]
            .contains(where: combined.contains) else { reason = "non_song_text"; return nil }
        let cleanTitle = title.trimmingCharacters(in: CharacterSet(charactersIn: "\"“” "))
        var album = album.trimmingCharacters(in: .whitespaces)
        var year: Int?
        if let range = album.range(of: #"\((?:19|20)\d{2}\)\s*$"#, options: .regularExpression) {
            year = Int(album[range].filter(\.isNumber))
            guard let year, year <= Calendar(identifier: .gregorian).component(.year, from: Date()) else {
                reason = "invalid_album_year"; return nil
            }
            album = String(album[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        guard !album.isEmpty, album.count <= 160 else { reason = "invalid_album"; return nil }
        guard var track = KyroRadioTrackParser.timed(title: cleanTitle, artist: artist, album: album, stationName: "Music Choice"),
              track.artist != nil else { reason = "invalid_song_or_artist"; return nil }
        track.source = .visual
        // Unlike ambiguous in-band tags, these layouts explicitly name the album,
        // including releases whose album and title are the same.
        track.album = album
        track.releaseYear = year
        reason = "accepted_\(layout)"
        return Reading(track: track, layout: layout)
    }
    /// History safeguard: the same catalogue-validated song identity (album ignored) on two
    /// frames 10–40 s apart in stream time. Anything missing or different resets it.
    struct Confirmation {
        private var last: (String, Double)?
        mutating func consume(_ songKey: String?, sourceTime: Double) -> Bool {
            guard let songKey, sourceTime.isFinite else { last = nil; return false }
            guard let previous = last, previous.0 == songKey else { last = (songKey, sourceTime); return false }
            let elapsed = sourceTime - previous.1
            if elapsed > 40 { last = (songKey, sourceTime); return false }
            return (10...40).contains(elapsed)
        }
    }
}

/// Validates OCR readings against catalogue search results in two independent tiers.
///
/// 1. Song identity (required): a confident title + artist match. Many catalogue
///    entries may name the same song (album, deluxe, compilation, single); they are
///    one identity. Two different songs or artists matching the readings is a refusal.
/// 2. Release enrichment (optional): album, year and artwork are kept only when the
///    catalogue confirms the on-screen album. Otherwise they are omitted, never guessed,
///    and the song is still identified.
///
/// Deliberately separate from the ordinary artwork matcher: edition markers
/// ("Live", "Remix", "2002 Version") and featured credits are significant here.
enum KyroMusicChoiceCatalog {
    struct Identification: Equatable, Sendable {
        /// Title and artist as the catalogue spells them; album/year/artwork only when confirmed.
        var track: KyroRadioTrack
        /// Normalized title|artist, independent of album or edition.
        var songKey: String
        var albumConfirmed: Bool
        /// Readings that supported this identity, and how many matched it exactly.
        var supportingReadings: Int
        var exactReadings: Int
    }

    enum Refusal: String, Error, Equatable, Sendable {
        case tooFewReadings, noCatalogMatch, ambiguousSong, noExactMatch, insufficientSupport
    }

    static func key(_ text: String) -> String {
        String(text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "&", with: "and")
            .filter { $0.isLetter || $0.isNumber })
    }

    /// Credits ignore their separators: "Lady Gaga & Bradley Cooper" = "Lady Gaga / Bradley Cooper".
    /// Order is kept, so swapped credits do not match.
    static func artistKey(_ artist: String) -> String {
        let folded = artist.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        let stripped = folded.replacingOccurrences(
            of: #"\s*(?:/|,|&|\+|;|\bfeat\.?|\bft\.?|\bfeaturing\b|\bwith\b|\band\b|\bvs\.?)\s*"#,
            with: " ", options: .regularExpression)
        return String(stripped.filter { $0.isLetter || $0.isNumber })
    }

    /// The observed title key, read against one catalogue title. Vision renders a trailing
    /// "!" as l/I/i/t/1 ("Hey Yal"); that is treated as the same glyph only when the catalogue
    /// title has the "!" at exactly that position.
    static func titleKey(_ observed: String, against catalog: String) -> String {
        let o = observed.trimmingCharacters(in: .whitespaces), c = catalog.trimmingCharacters(in: .whitespaces)
        if c.hasSuffix("!"), let last = o.last, "lIit1|".contains(last), key(String(o.dropLast())) == key(String(c.dropLast())) {
            return key(c)
        }
        return key(o)
    }

    /// Equal, or one OCR character error (substitution, insertion or deletion) in a value of at least 8 characters.
    static func near(_ a: String, _ b: String) -> Bool {
        if a == b { return !a.isEmpty }
        guard (8...160).contains(min(a.count, b.count)), abs(a.count - b.count) <= 1 else { return false }
        let x = Array(a), y = Array(b)
        if x.count == y.count { return zip(x, y).filter { $0 != $1 }.count == 1 }
        let shorter = x.count < y.count ? x : y, longer = x.count < y.count ? y : x
        let prefix = zip(shorter, longer).prefix { $0 == $1 }.count
        return shorter.dropFirst(prefix).elementsEqual(longer.dropFirst(prefix + 1))
    }

    /// "Titanium (feat. Sia)" by "David Guetta" → ("Titanium", "David Guetta / Sia").
    static func credit(_ title: String, artist: String) -> (String, String) {
        guard let range = title.range(of: #"\s*[\[(](?:feat\.?|ft\.?|featuring|with)\s+[^\])]+[\])]"#,
                                      options: [.regularExpression, .caseInsensitive]) else { return (title, artist) }
        let featured = title[range].trimmingCharacters(in: .whitespaces).dropFirst().dropLast()
        let name = featured.split(separator: " ", maxSplits: 1).last.map(String.init) ?? ""
        var song = title
        song.removeSubrange(range)
        return (song.trimmingCharacters(in: .whitespaces), name.isEmpty ? artist : artist + " / " + name)
    }

    /// "Permission to Land (Bonus Track)", "Fearless (Platinum Edition)", "21 - Single" → base album key.
    static func albumKey(_ album: String) -> String {
        var value = album
        while let range = value.range(of: #"\s*[\[(][^\])]*[\])]\s*$"#, options: .regularExpression) { value.removeSubrange(range) }
        if let range = value.range(of: #"\s+-\s+(Single|EP)$"#, options: [.regularExpression, .caseInsensitive]) {
            value.removeSubrange(range)
        }
        return key(value)
    }

    static func displayAlbum(_ album: String) -> String {
        var value = album
        while let range = value.range(of: #"\s*[\[(][^\])]*[\])]\s*$"#, options: .regularExpression) { value.removeSubrange(range) }
        if let range = value.range(of: #"\s+-\s+(Single|EP)$"#, options: [.regularExpression, .caseInsensitive]) {
            value.removeSubrange(range)
        }
        return value.trimmingCharacters(in: .whitespaces)
    }

    private struct Candidate {
        let songKey: String
        let title: String
        let artist: String
        let album: String?
        let artwork: URL?
        let exact: Bool
    }

    static func identify(_ readings: [KyroMusicChoiceOCR.Reading], songs: [KyroITunesSong]) -> Result<Identification, Refusal> {
        // Several independent Vision passes must have produced a reading.
        guard readings.count >= 2 else { return .failure(.tooFewReadings) }
        var catalogue: [Candidate] = []
        for song in songs {
            guard let name = song.trackName, let performer = song.artistName else { continue }
            let (title, artist) = credit(name, artist: performer)
            catalogue.append(Candidate(songKey: key(title) + "|" + artistKey(artist), title: title, artist: artist,
                                       album: song.collectionName, artwork: KyroRadioArtworkMatcher.largeArtwork(song.artworkUrl100),
                                       exact: false))
        }
        // Per reading: the song identities it matches (exact title+artist, or one fuzzy field).
        var support: [String: (readings: Int, exact: Int)] = [:]
        for reading in readings {
            guard let observedArtist = reading.track.artist else { continue }
            let (observedTitle, observedCredits) = credit(reading.track.title, artist: observedArtist)
            let a = artistKey(observedCredits)
            var matched: [String: Bool] = [:]
            for candidate in catalogue {
                let parts = candidate.songKey.split(separator: "|", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                let t = titleKey(observedTitle, against: candidate.title)
                // Edition markers stay in the key, so "(Live)" or "(2002 Version)" never matches a plain title.
                guard near(t, parts[0]), near(a, parts[1]), t == parts[0] || a == parts[1] else { continue }
                matched[candidate.songKey] = (matched[candidate.songKey] ?? false) || (t == parts[0] && a == parts[1])
            }
            for (songKey, exact) in matched {
                support[songKey, default: (0, 0)].readings += 1
                if exact { support[songKey, default: (0, 0)].exact += 1 }
            }
        }
        guard !support.isEmpty else { return .failure(.noCatalogMatch) }
        // Different songs or artists matching any reading: never guess between them.
        guard support.count == 1, let (songKey, count) = support.first else { return .failure(.ambiguousSong) }
        guard count.exact >= 1 else { return .failure(.noExactMatch) }
        guard count.readings >= 2 else { return .failure(.insufficientSupport) }
        let entries = catalogue.filter { $0.songKey == songKey }
        guard let first = entries.first else { return .failure(.noCatalogMatch) }

        var track = KyroRadioTrack(title: first.title, artist: first.artist, source: .visual)
        // Release enrichment: the on-screen album must agree with a catalogue album.
        let observedAlbums = Set(readings.compactMap { $0.track.album.map(albumKey) }.filter { !$0.isEmpty })
        let confirmed = entries.filter { entry in
            guard let album = entry.album else { return false }
            let catalogAlbum = albumKey(album)
            return observedAlbums.contains { near($0, catalogAlbum) || $0 == catalogAlbum }
        }
        let confirmedNames = Set(confirmed.compactMap { $0.album.map(albumKey) })
        var albumConfirmed = false
        if confirmedNames.count == 1, let entry = confirmed.first, let album = entry.album {
            albumConfirmed = true
            track.album = displayAlbum(album)
            track.artworkURL = entry.artwork
            // A store date is a track date, not necessarily the album's; keep the on-screen year
            // only when every reading that shows one agrees.
            let years = Set(readings.compactMap { $0.track.releaseYear })
            track.releaseYear = years.count == 1 ? years.first : nil
        }
        return .success(Identification(track: track, songKey: songKey, albumConfirmed: albumConfirmed,
                                       supportingReadings: count.readings, exactReadings: count.exact))
    }

    /// Convenience for callers that only need the track.
    static func match(_ readings: [KyroMusicChoiceOCR.Reading], songs: [KyroITunesSong]) -> KyroRadioTrack? {
        try? identify(readings, songs: songs).get().track
    }

    /// Distinct iTunes search terms for a frame's readings, most-agreed first, at most `limit`.
    static func searchTerms(_ readings: [KyroMusicChoiceOCR.Reading], limit: Int = 2) -> [String] {
        var counts: [String: Int] = [:], order: [String] = []
        for reading in readings {
            let term = KyroRadioArtworkMatcher.searchTerm(for: reading.track)
            guard !term.isEmpty else { continue }
            if counts[term] == nil { order.append(term) }
            counts[term, default: 0] += 1
        }
        return order.enumerated().sorted { (counts[$0.element]!, -$0.offset) > (counts[$1.element]!, -$1.offset) }
            .prefix(limit).map(\.element)
    }
}

/// iTunes Search API lookups for Music Choice OCR. Only the on-screen artist and title
/// leave the device. Search results are cached by term; requests are paced well under
/// Apple's documented ~20 a minute. When the budget is spent the frame is deferred,
/// never guessed.
actor KyroMusicChoiceCatalogSearch {
    typealias Fetch = @Sendable (URL) async throws -> Data
    enum Outcome: Equatable, Sendable {
        case identified(KyroMusicChoiceCatalog.Identification)
        case refused(KyroMusicChoiceCatalog.Refusal)
        /// Rate limit, offline or a server error: try a later frame.
        case deferred
    }
    struct Limits: Sendable {
        var minimumInterval: TimeInterval = 3
        var maxPerMinute = 12
        var cacheLimit = 120
        var resultLifetime: TimeInterval = 6 * 3_600
    }
    static let shared = KyroMusicChoiceCatalogSearch()

    private let fetch: Fetch
    private let limits: Limits
    private let now: @Sendable () -> Date
    private let country: String
    private var cache: [String: (date: Date, songs: [KyroITunesSong])] = [:]
    private var order: [String] = []
    private var requestDates: [Date] = []
    private(set) var networkRequests = 0
    private(set) var deferredFrames = 0

    init(fetch: Fetch? = nil, limits: Limits = Limits(), now: @escaping @Sendable () -> Date = { Date() },
         country: String = Locale.current.region?.identifier ?? "US") {
        self.fetch = fetch ?? { url in
            var request = URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 10)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 1_000_000 else {
                throw URLError(.badServerResponse)
            }
            return data
        }
        self.limits = limits
        self.now = now
        self.country = country.count == 2 ? country.uppercased() : "US"
    }

    func identify(_ readings: [KyroMusicChoiceOCR.Reading]) async -> Outcome {
        guard readings.count >= 2 else { return .refused(.tooFewReadings) }
        var songs: [KyroITunesSong] = []
        for term in KyroMusicChoiceCatalog.searchTerms(readings) {
            if let cached = cache[term], now().timeIntervalSince(cached.date) < limits.resultLifetime {
                songs += cached.songs
                continue
            }
            guard admit(), let url = KyroRadioArtworkLookup.searchURL(term: term, country: country) else {
                deferredFrames += 1
                return .deferred
            }
            networkRequests += 1
            guard let data = try? await fetch(url),
                  let response = try? JSONDecoder().decode(KyroITunesSearchResponse.self, from: data) else {
                deferredFrames += 1
                return .deferred
            }
            store(term, response.results)
            songs += response.results
        }
        switch KyroMusicChoiceCatalog.identify(readings, songs: songs) {
        case .success(let identification): return .identified(identification)
        case .failure(let refusal): return .refused(refusal)
        }
    }

    private func admit() -> Bool {
        let current = now()
        requestDates = requestDates.filter { current.timeIntervalSince($0) < 60 }
        if let last = requestDates.last, current.timeIntervalSince(last) < limits.minimumInterval { return false }
        guard requestDates.count < limits.maxPerMinute else { return false }
        requestDates.append(current)
        return true
    }

    private func store(_ term: String, _ songs: [KyroITunesSong]) {
        cache[term] = (now(), songs)
        order.removeAll { $0 == term }
        order.append(term)
        while order.count > limits.cacheLimit { cache[order.removeFirst()] = nil }
    }
}
#endif

// Experimental, opt-in, foreground-only Music Choice screen-text metadata.
#if os(iOS)
import AetherEngine
import UIKit
import Observation
import CoreImage

enum KyroMusicChoiceCaptureStatus: Equatable {
    case idle, armed, saved, reportOnly, unavailable, failed

    var message: String? {
        switch self {
        case .idle: nil
        case .armed: "Waiting for the next decoded frame…"
        case .saved: "Diagnostic saved on this device."
        case .reportOnly: "Report saved, but the frame image could not be encoded."
        case .unavailable: "Capture requires active Music Choice screen text."
        case .failed: "Could not save the diagnostic."
        }
    }
}

enum KyroMusicChoiceFrameDiagnostic {
    static var url: URL? { KyroLifecycleJournal.directory?.appendingPathComponent("music-choice-frame.json") }
    static var savedURL: URL? {
        url.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    struct Observation: Encodable {
        let text: String
        let confidence: Float
        let bounds: CGRect
        let visionBounds: CGRect?
    }

    struct Pass: Encodable {
        let stage: String
        let layoutResult: String
        let observations: [Observation]
    }

    struct Report: Encodable {
        let capturedAt: Date
        let width: Int
        let height: Int
        let pixelFormat: String
        let pixelFormatValue: UInt32
        let orientationPassedToVision = "up"
        let sourceOrientation = "not reported by video tap"
        let boundsCoordinateSpace = "Vision normalized coordinates, lower-left origin"
        let sourceTime: Double
        let passes: [Pass]
        let parsedCandidates: Int
        let visionError: String?
        let framePNGBase64: Data?
    }

    static func inspect(_ frame: MetadataVideoFrame, capture: Bool) -> ([KyroMusicChoiceOCR.Reading], Data?, Bool) {
        var passes: [Pass] = []
        let trace: KyroMusicChoiceOCR.Trace? = capture ? { stage, lines, reason in
            passes.append(Pass(stage: stage, layoutResult: reason, observations: lines.map {
                Observation(text: $0.text, confidence: $0.confidence, bounds: $0.box, visionBounds: $0.visionBox)
            }))
        } : nil
        let readings: [KyroMusicChoiceOCR.Reading]
        var visionError: String?
        do { readings = try KyroMusicChoiceOCR.catalogCandidates(frame.pixelBuffer, trace: trace).0 }
        catch {
            readings = []
            if capture {
                let error = error as NSError
                visionError = "\(error.domain):\(error.code) \(error.localizedDescription)"
            }
        }
        guard capture else { return (readings, nil, false) }
        let buffer = frame.pixelBuffer
        let format = CVPixelBufferGetPixelFormatType(buffer)
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: format >> $0) }
        let fourCC = String(bytes: bytes, encoding: .ascii) ?? String(format: "0x%08X", format)
        let image = CIImage(cvPixelBuffer: buffer)
        let png = CIContext().pngRepresentation(of: image, format: .RGBA8,
                                                 colorSpace: CGColorSpaceCreateDeviceRGB(), options: [:])
        let report = Report(capturedAt: Date(), width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
                            pixelFormat: fourCC, pixelFormatValue: format, sourceTime: frame.sourceTime,
                            passes: passes, parsedCandidates: readings.count, visionError: visionError, framePNGBase64: png)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return (readings, try? encoder.encode(report), png != nil)
    }

    static func save(_ data: Data) throws {
        guard var url else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? url.setResourceValues(resourceValues)
    }
}

/// What the experimental screen-text reader is doing, for Station Info.
enum KyroMusicChoiceOCRStatus: String, Equatable, Sendable {
    case off, waiting, paused, noPanel, notInCatalog, ambiguous, deferred, identified, confirmed

    var message: String {
        switch self {
        case .off: "Off."
        case .waiting: "Waiting for a Music Choice video frame."
        case .paused: "Paused while Kyro is in the background."
        case .noPanel: "No readable song panel on screen."
        case .notInCatalog: "Screen text didn’t match a catalog song, so nothing is shown."
        case .ambiguous: "Screen text matched more than one song, so nothing is shown."
        case .deferred: "Catalog check postponed (rate limit or offline). Retrying on a later frame."
        case .identified: "Song identified from screen text. A second matching frame is needed for history."
        case .confirmed: "Song confirmed from screen text."
        }
    }
}

@MainActor @Observable
final class KyroMusicChoiceOCRSettings {
    static let shared = KyroMusicChoiceOCRSettings()
    static let key = "kyrox.radio.musicChoiceOCRPrototype.v1"
    @ObservationIgnored var onChange: (() -> Void)?
    var enabled = UserDefaults.standard.bool(forKey: KyroMusicChoiceOCRSettings.key) {
        didSet { UserDefaults.standard.set(enabled, forKey: Self.key); onChange?() }
    }
}

@MainActor final class KyroMusicChoiceOCRController {
    /// (validated song, confirmed for history, status). A nil song never clears what is shown;
    /// the track's own expiry does that.
    var onResult: ((KyroMusicChoiceCatalog.Identification?, Bool, KyroMusicChoiceOCRStatus) -> Void)?
    var onCaptureStatus: ((KyroMusicChoiceCaptureStatus) -> Void)?
    private var capturePending = false
    private var captureInFlight = false
    private var task: Task<Void, Never>?
    private var tap: (() -> AsyncStream<MetadataVideoFrame>?)?
    private var detach: (() -> Void)?
    private var station: String?
    private var observers: [NSObjectProtocol] = []
    private let search: KyroMusicChoiceCatalogSearch

    init(search: KyroMusicChoiceCatalogSearch = .shared) {
        self.search = search
        observers = [
            NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.suspend(status: .paused) }
            },
            NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.begin() }
            },
        ]
    }

    func start(station: String, tap: @escaping () -> AsyncStream<MetadataVideoFrame>?, detach: @escaping () -> Void) {
        guard self.station != station else { begin(); return }
        stop()
        self.station = station; self.tap = tap; self.detach = detach
        begin()
    }

    func captureNextFrame() {
        guard task != nil, UIApplication.shared.applicationState == .active else {
            onCaptureStatus?(.unavailable)
            return
        }
        guard !capturePending, !captureInFlight else { return }
        capturePending = true
        onCaptureStatus?(.armed)
    }

    private func begin() {
        guard task == nil, station != nil, UIApplication.shared.applicationState == .active,
              KyroMusicChoiceOCRSettings.shared.enabled, let frames = tap?() else { return }
        onResult?(nil, false, .waiting)
        let search = search
        task = Task { [weak self] in
            var confirmation = KyroMusicChoiceOCR.Confirmation()
            for await frame in frames {
                guard !Task.isCancelled else { break }
                // The audio host reads ahead: wait until the frame's source time reaches the audio clock.
                let due = frame.capturedUptime + frame.secondsAheadOfAudio
                let remaining = due - ProcessInfo.processInfo.systemUptime
                guard remaining >= -2 else { continue }
                try? await Task.sleep(for: .seconds(max(0, remaining)))
                guard !Task.isCancelled, UIApplication.shared.applicationState == .active else { break }
                let started = ProcessInfo.processInfo.systemUptime
                let capture = self?.capturePending == true
                if capture { self?.capturePending = false; self?.captureInFlight = true }
                let (readings, report, hasImage) = await Task.detached(priority: .utility) {
                    KyroMusicChoiceFrameDiagnostic.inspect(frame, capture: capture)
                }.value
                let visionMs = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
                guard !Task.isCancelled else { break }
                if capture {
                    self?.captureInFlight = false
                    do {
                        guard let report else { throw CocoaError(.fileWriteUnknown) }
                        try KyroMusicChoiceFrameDiagnostic.save(report)
                        self?.onCaptureStatus?(hasImage ? .saved : .reportOnly)
                    } catch { self?.onCaptureStatus?(.failed) }
                }
                var song: KyroMusicChoiceCatalog.Identification?
                var confirmed = false
                let status: KyroMusicChoiceOCRStatus
                if readings.isEmpty {
                    _ = confirmation.consume(nil, sourceTime: frame.sourceTime)
                    status = .noPanel
                } else {
                    switch await search.identify(readings) {
                    case .identified(let id):
                        confirmed = confirmation.consume(id.songKey, sourceTime: frame.sourceTime)
                        song = id
                        status = confirmed ? .confirmed : .identified
                    case .refused(let refusal):
                        _ = confirmation.consume(nil, sourceTime: frame.sourceTime)
                        status = refusal == .ambiguousSong ? .ambiguous : .notInCatalog
                    case .deferred:
                        status = .deferred
                    }
                }
                guard !Task.isCancelled, let self else { break }
                // A result arriving long after its frame may describe the previous song.
                if song != nil, ProcessInfo.processInfo.systemUptime - due > 10 {
                    _ = confirmation.consume(nil, sourceTime: frame.sourceTime)
                    self.onResult?(nil, false, .deferred)
                } else {
                    self.onResult?(song, confirmed, status)
                }
                KyroLifecycleJournal.record("radio", "musicchoice_ocr",
                    "status=\(status.rawValue) readings=\(readings.count) album=\(song?.albumConfirmed == true ? 1 : 0) decode_ms=\(Int(frame.decodeMilliseconds)) vision_ms=\(visionMs) packets=\(frame.packetCount)")
            }
        }
    }

    private func suspend(status: KyroMusicChoiceOCRStatus) {
        let wasRunning = task != nil
        task?.cancel(); task = nil
        if capturePending || captureInFlight {
            capturePending = false; captureInFlight = false
            onCaptureStatus?(.unavailable)
        }
        detach?()
        if wasRunning || status == .off { onResult?(nil, false, status) }
    }

    func stop() {
        suspend(status: .off)
        station = nil; tap = nil; detach = nil
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }
}
#endif
