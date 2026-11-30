#if KYRO_STANDALONE_TESTS
import Foundation
import ImageIO

@main @MainActor enum KyroMusicChoiceOCRHostChecks {
    static func main() async throws {
        policyChecks()
        await searchChecks()
        let args = Array(CommandLine.arguments.dropFirst())
        if args.first == "--accuracy", args.count >= 3 {
            try await accuracy(cacheDirectory: URL(fileURLWithPath: args[1], isDirectory: true), inputs: Array(args.dropFirst(2)))
        }
    }

    // MARK: Offline policy

    static func reading(_ title: String, _ artist: String, _ album: String?, year: Int? = nil) -> KyroMusicChoiceOCR.Reading {
        var track = KyroRadioTrack(title: title, artist: artist, album: album, source: .visual)
        track.releaseYear = year
        return .init(track: track, layout: "quoted-header")
    }
    static func song(_ title: String, _ artist: String, _ album: String?, art: String? = nil) -> KyroITunesSong {
        KyroITunesSong(artistName: artist, trackName: title, collectionName: album, artworkUrl100: art)
    }
    static func identify(_ r: [KyroMusicChoiceOCR.Reading], _ s: [KyroITunesSong]) -> Result<KyroMusicChoiceCatalog.Identification, KyroMusicChoiceCatalog.Refusal> {
        KyroMusicChoiceCatalog.identify(r, songs: s)
    }

    static func policyChecks() {
        let art = "https://is1-ssl.mzstatic.com/image/thumb/a/100x100bb.jpg"
        let titanium = song("Titanium (feat. Sia)", "David Guetta", "Nothing But the Beat", art: art)
        let typo = reading("Titanium", "David Guetta / Sia", "Noting But The Beat", year: 2012)
        let clean = reading("Titanium", "David Guetta / Sia", "Nothing But The Beat", year: 2012)

        // Album typo is corrected by the catalogue; song identity does not depend on it.
        let a = try! identify([typo, clean], [titanium]).get()
        precondition(a.track.title == "Titanium" && a.track.artist == "David Guetta / Sia")
        precondition(a.albumConfirmed && a.track.album == "Nothing But the Beat" && a.track.releaseYear == 2012)
        precondition(a.track.artworkURL?.absoluteString.contains("600x600bb") == true)
        // A single reading is never enough.
        precondition(identify([typo], [titanium]) == .failure(.tooFewReadings))

        // Several editions of one song are one identity; the album is enrichment only.
        let darkness = [song("I Believe in a Thing Called Love", "The Darkness", "Permission to Land (Bonus Track)"),
                        song("I Believe in a Thing Called Love (Single Version)", "The Darkness", "Permission To Land... Again"),
                        song("I Believe in a Thing Called Love (Live)", "The Darkness", "Live at Hammersmith"),
                        song("I Believe In a Thing Called Love", "The Darkness", "Back To School Classics"),
                        song("I Believe in a Thing Called Love", "The Darkness", "Bridget Jones: The Edge of Reason")]
        let d = try! identify([reading("I Believe In A Thing Called Love", "The Darkness", "Permission To Land"),
                               reading("I Believe In A Thing Called Love", "The Darkness", "Permission To Land")], darkness).get()
        precondition(d.track.title == "I Believe in a Thing Called Love" && d.albumConfirmed && d.track.album == "Permission to Land")

        // Album not in catalogue results: keep the song, omit album, year and artwork.
        let e = try! identify([reading("I Believe In A Thing Called Love", "The Darkness", "Some Other Album", year: 2003),
                               reading("I Believe In A Thing Called Love", "The Darkness", "Some Other Album", year: 2003)], darkness).get()
        precondition(!e.albumConfirmed && e.track.album == nil && e.track.releaseYear == nil && e.track.artworkURL == nil)

        // Two different confirmed albums (deluxe vs compilation names differ) → omit album, keep song.
        let twoAlbums = [song("Hello", "Adele Adkins", "25", art: art), song("Hello", "Adele Adkins", "Hits 2015", art: art)]
        let f = try! identify([reading("Hello", "Adele Adkins", "25"), reading("Hello", "Adele Adkins", "Hits 2015")], twoAlbums).get()
        precondition(!f.albumConfirmed && f.track.album == nil)

        // Disagreeing on-screen years are omitted.
        let g = try! identify([reading("Titanium", "David Guetta / Sia", "Nothing But The Beat", year: 2012),
                               reading("Titanium", "David Guetta / Sia", "Nothing But The Beat", year: 2017)], [titanium]).get()
        precondition(g.albumConfirmed && g.track.releaseYear == nil)

        // One OCR character error in the title is tolerated with an exact supporting reading.
        let comin = [song("I'm Comin' Over", "Chris Young", "I'm Comin' Over")]
        let h = try! identify([reading("y'm Comin' Over", "Chris Young", "I'm Comin' Over"),
                               reading("I'm Comin' Over", "Chris Young", "I'm Comin' Over")], comin).get()
        precondition(h.supportingReadings == 2 && h.exactReadings == 1)
        // …but fuzzy-only support is refused.
        precondition(identify([reading("y'm Comin' Over", "Chris Young", nil), reading("y'm Comin' Over", "Chris Young", nil)], comin)
            == .failure(.noExactMatch))
        // …and one exact reading alone is not enough support.
        precondition(identify([reading("I'm Comin' Over", "Chris Young", nil), reading("Unrelated text here", "Nobody", nil)], comin)
            == .failure(.insufficientSupport))

        // Ambiguous song or artist identities are refused.
        let covers = [song("Hallelujah Tonight", "Jeff Buckley", "Grace"), song("Hallelujah Tonite", "Jeff Buckley", "Grace")]
        precondition(identify([reading("Hallelujah Tonight", "Jeff Buckley", nil), reading("Hallelujah Tonite", "Jeff Buckley", nil)], covers)
            == .failure(.ambiguousSong))
        let artists = [song("Stay With Me Tonight", "Sam Smithers", nil), song("Stay With Me Tonight", "Sam Smithera", nil)]
        precondition(identify([reading("Stay With Me Tonight", "Sam Smithers", nil), reading("Stay With Me Tonight", "Sam Smithers", nil)], artists)
            == .failure(.ambiguousSong))

        // Credit separators do not matter; credit order and missing credits do.
        let shallow = [song("Shallow", "Lady Gaga & Bradley Cooper", "A Star Is Born Soundtrack")]
        let s = try! identify([reading("Shallow", "Lady Gaga / Bradley Cooper", nil), reading("Shallow", "Lady Gaga / Bradley Cooper", nil)], shallow).get()
        precondition(s.track.artist == "Lady Gaga & Bradley Cooper")
        precondition(identify([reading("Shallow", "Bradley Cooper / Lady Gaga", nil), reading("Shallow", "Bradley Cooper / Lady Gaga", nil)], shallow)
            == .failure(.noCatalogMatch))
        precondition(identify([reading("Shallow", "Lady Gaga", nil), reading("Shallow", "Lady Gaga", nil)], shallow) == .failure(.noCatalogMatch))

        // A trailing "!" read as a letter matches only a catalogue title with that "!".
        let heyYa = [song("Hey Ya!", "Outkast", "Speakerboxxx/The Love Below"), song("Hey Ya (Outkast)", "Lucky Voice Karaoke", nil)]
        let y = try! identify([reading("Hey Yal", "Outkast", "Speakerboxxx/The Love Below"), reading("Hey Yat", "Outkast", nil)], heyYa).get()
        precondition(y.track.title == "Hey Ya!" && y.track.album == "Speakerboxxx/The Love Below")
        precondition(identify([reading("Hey Yal", "Outkast", nil), reading("Hey Yal", "Outkast", nil)], [song("Hey Ya", "Outkast", nil)])
            == .failure(.noCatalogMatch))

        // Edition and short-value guards.
        precondition(identify([clean, clean], [song("Titanium (feat. Sia) [Live]", "David Guetta", "Live")]) == .failure(.noCatalogMatch))
        precondition(identify([reading("Stay", "Rihanna", nil), reading("Stay", "Rihanna", nil)], [song("Stax", "Rihanna", nil)])
            == .failure(.noCatalogMatch))
        precondition(identify([clean, clean], [song("Titanium", "Other Artist", "Nothing But the Beat")]) == .failure(.noCatalogMatch))
        precondition(KyroMusicChoiceCatalog.albumKey("21 - Single") == "21")
        precondition(KyroMusicChoiceCatalog.searchTerms([typo, clean, clean]).count == 1)

        // History confirmation uses song identity only, 10–40 s of stream time apart.
        var c = KyroMusicChoiceOCR.Confirmation()
        precondition(!c.consume("a|b", sourceTime: 1))
        precondition(!c.consume("a|b", sourceTime: 5))
        precondition(c.consume("a|b", sourceTime: 16))
        precondition(!c.consume(nil, sourceTime: 20))
        precondition(!c.consume("a|b", sourceTime: 30))
        precondition(!c.consume("x|y", sourceTime: 45))
        precondition(!c.consume("a|b", sourceTime: 60))
        precondition(!c.consume("a|b", sourceTime: 120))
        precondition(c.consume("a|b", sourceTime: 140))
        print("Catalog policy checks passed")
    }

    // MARK: Search actor (offline, injected fetch)

    final class Clock: @unchecked Sendable { var date = Date(timeIntervalSince1970: 1_000_000) }
    final class Counter: @unchecked Sendable { var count = 0 }

    static func searchChecks() async {
        let clock = Clock(), counter = Counter()
        let payload = try! JSONSerialization.data(withJSONObject: ["results": [
            ["artistName": "David Guetta", "trackName": "Titanium (feat. Sia)", "collectionName": "Nothing But the Beat"]]])
        let search = KyroMusicChoiceCatalogSearch(fetch: { _ in counter.count += 1; return payload }, now: { clock.date }, country: "US")
        let frame = [reading("Titanium", "David Guetta / Sia", "Noting But The Beat"), reading("Titanium", "David Guetta / Sia", "Nothing But The Beat")]
        guard case .identified = await search.identify(frame) else { fatalError("expected identification") }
        guard case .identified = await search.identify(frame) else { fatalError("expected cached identification") }
        precondition(counter.count == 1, "cached term must not refetch")
        // A new term within the pacing interval is deferred, not guessed.
        let other = [reading("Another Song Name", "Another Artist", nil), reading("Another Song Name", "Another Artist", nil)]
        do { let r = await search.identify(other); precondition(r == .deferred) }
        clock.date += 4
        do { let r = await search.identify(other); precondition(r == .refused(.noCatalogMatch)) }
        do { let r = await search.identify([frame[0]]); precondition(r == .refused(.tooFewReadings)) }
        let failing = KyroMusicChoiceCatalogSearch(fetch: { _ in throw URLError(.notConnectedToInternet) }, now: { clock.date })
        do { let r = await failing.identify(frame); precondition(r == .deferred) }
        print("Catalog search checks passed")
    }

    // MARK: Accuracy (live iTunes, responses cached on disk)

    struct Truth { let exists: Bool; let title, artist, album: String; let year: Int?; let label: String }

    static func saved(_ name: String) -> Truth? {
        switch name {
        case "design-reference.jpg": .init(exists: true, title: "I Believe in a Thing Called Love", artist: "The Darkness", album: "Permission to Land", year: nil, label: "saved design reference")
        case "broadcast-chris-young.jpg": .init(exists: true, title: "I'm Comin' Over", artist: "Chris Young", album: "I'm Comin' Over", year: 2015, label: "saved TV photo")
        case "broadcast-titanium.jpg": .init(exists: true, title: "Titanium", artist: "David Guetta / Sia", album: "Nothing But the Beat", year: 2012, label: "saved TV photo")
        case "decoded-frame.png": .init(exists: true, title: "Titanium", artist: "David Guetta / Sia", album: "Nothing But the Beat", year: 2012, label: "engine-decoded H.264")
        default: nil
        }
    }

    final class Pacer: @unchecked Sendable {
        var last = Date.distantPast
        var network = 0, cached = 0
    }

    static func accuracy(cacheDirectory: URL, inputs: [String]) async throws {
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        var frames: [(URL, Truth)] = []
        for input in inputs {
            let url = URL(fileURLWithPath: input)
            if url.pathExtension == "tsv" {
                for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n").dropFirst() {
                    let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                    frames.append((url.deletingLastPathComponent().appendingPathComponent(f[0]),
                                   Truth(exists: f[1] == "1", title: f[2], artist: f[3], album: f[4], year: Int(f[5]),
                                         label: "synthetic \(f[6]) \(f[7])")))
                }
            } else if let truth = saved(url.lastPathComponent) {
                frames.append((url, truth))
            } else { fatalError("No ground truth for \(input)") }
        }
        let pacer = Pacer()
        let fetch: KyroMusicChoiceCatalogSearch.Fetch = { url in
            let name = (url.query ?? "").addingPercentEncoding(withAllowedCharacters: .alphanumerics)!.prefix(200) + ".json"
            let file = cacheDirectory.appendingPathComponent(String(name))
            if let data = try? Data(contentsOf: file) { pacer.cached += 1; return data }
            let wait = 3.5 - Date().timeIntervalSince(pacer.last)
            if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
            pacer.last = Date()
            pacer.network += 1
            let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 12))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            try data.write(to: file)
            return data
        }
        // Production code path; pacing lives in the fetch above so frames are not deferred.
        let search = KyroMusicChoiceCatalogSearch(fetch: fetch, limits: .init(minimumInterval: 0, maxPerMinute: 1_000), country: "US")
        let n = KyroRadioArtworkMatcher.normalize
        var songCorrect = 0, songWrong = 0, songRefused = 0, fakeRefused = 0, fakeAccepted = 0, deferred = 0
        var albumCorrect = 0, albumWrong = 0, albumOmitted = 0, yearCorrect = 0, yearWrong = 0, yearOmitted = 0, artwork = 0
        var visionTimes: [Double] = [], refusals: [String: Int] = [:]
        for (url, truth) in frames {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { fatalError("Unreadable \(url.path)") }
            let start = ProcessInfo.processInfo.systemUptime
            let (readings, _) = try KyroMusicChoiceOCR.catalogCandidates(image)
            visionTimes.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
            let outcome = await search.identify(readings)
            var verdict: String
            switch outcome {
            case .deferred:
                deferred += 1; verdict = "DEFERRED"
            case .refused(let why):
                refusals[why.rawValue, default: 0] += 1
                if truth.exists { songRefused += 1; verdict = "SONG-REFUSED(\(why.rawValue)) " + readings.map { "[\($0.track.title) | \($0.track.artist ?? "")]" }.joined() } else { fakeRefused += 1; verdict = "FAKE-REFUSED(\(why.rawValue))" }
            case .identified(let id):
                let t = id.track
                let right = truth.exists && n(t.title) == n(truth.title)
                    && KyroMusicChoiceCatalog.artistKey(t.artist ?? "") == KyroMusicChoiceCatalog.artistKey(truth.artist)
                if !truth.exists { fakeAccepted += 1; verdict = "FAKE-ACCEPTED" }
                else if !right { songWrong += 1; verdict = "SONG-WRONG" }
                else {
                    songCorrect += 1; verdict = "SONG-OK"
                    if let album = t.album {
                        if KyroMusicChoiceCatalog.albumKey(album) == KyroMusicChoiceCatalog.albumKey(truth.album) { albumCorrect += 1; verdict += " album-ok" }
                        else { albumWrong += 1; verdict += " ALBUM-WRONG" }
                    } else { albumOmitted += 1; verdict += " album-omitted" }
                    if let year = t.releaseYear {
                        if year == truth.year { yearCorrect += 1 } else { yearWrong += 1; verdict += " YEAR-WRONG" }
                    } else { yearOmitted += 1 }
                    if t.artworkURL != nil { artwork += 1 }
                }
                verdict += " → \(t.title) / \(t.artist ?? "") / \(t.album ?? "-") / \(t.releaseYear.map(String.init) ?? "-")"
            }
            print("\(url.lastPathComponent) [\(truth.label)] readings=\(readings.count) vision_ms=\(Int(visionTimes.last!)) \(verdict)")
            fflush(stdout)
        }
        let positives = frames.filter { $0.1.exists }.count, negatives = frames.count - positives
        let sorted = visionTimes.sorted()
        print("""
        SUMMARY frames=\(frames.count) real-song=\(positives) fabricated=\(negatives)
        SONG  correct=\(songCorrect)/\(positives) wrong=\(songWrong) refused=\(songRefused) deferred=\(deferred) fabricated-refused=\(fakeRefused)/\(negatives) fabricated-accepted=\(fakeAccepted)
        ALBUM (of correct songs) confirmed-correct=\(albumCorrect) confirmed-wrong=\(albumWrong) omitted=\(albumOmitted)
        YEAR  correct=\(yearCorrect) wrong=\(yearWrong) omitted=\(yearOmitted)  artwork=\(artwork)
        REFUSALS \(refusals.sorted { $0.key < $1.key })
        VISION ms median=\(Int(sorted[sorted.count / 2])) p90=\(Int(sorted[min(sorted.count - 1, sorted.count * 9 / 10)])) max=\(Int(sorted.last!))
        CATALOG network=\(pacer.network) disk-cached=\(pacer.cached) actor-requests=\(await search.networkRequests)
        """)
        if songWrong > 0 || fakeAccepted > 0 || albumWrong > 0 || yearWrong > 0 { exit(1) }
    }
}
#endif
