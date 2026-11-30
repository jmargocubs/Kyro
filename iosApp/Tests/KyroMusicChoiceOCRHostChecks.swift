#if KYRO_STANDALONE_TESTS
import Foundation
import ImageIO

@main @MainActor enum KyroMusicChoiceOCRHostChecks {
    static func main() async throws {
        precondition(!KyroMusicChoiceOCR.productionEnabled, "Failed-accuracy prototype must remain disabled")
        if CommandLine.arguments.dropFirst().first == "--catalog" {
            try await catalogProbe(Array(CommandLine.arguments.dropFirst(2)))
            return
        }
        guard CommandLine.arguments.count > 1 else { print("Pass authorized Music Choice image paths."); exit(64) }
        for path in CommandLine.arguments.dropFirst() {
            guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { fatalError("Unreadable image") }
            let start = ProcessInfo.processInfo.systemUptime
            let (reading, lines) = try KyroMusicChoiceOCR.recognize(image)
            print("IMAGE \(URL(fileURLWithPath: path).lastPathComponent) \(image.width)x\(image.height) vision_ms=\(Int((ProcessInfo.processInfo.systemUptime - start) * 1000))")
            for line in lines { print("TEXT \(String(format: "%.2f", line.confidence)) x=\(String(format: "%.2f", line.box.minX)) y=\(String(format: "%.2f", line.box.midY)) \(line.text)") }
            if let reading {
                if path.contains("broadcast-titanium") {
                    precondition(reading.track.title == "Titanium" && reading.track.artist == "David Guetta / Sia")
                    precondition(reading.track.album == "Nothing But The Beat" && reading.track.releaseYear == 2012)
                }
                if path.contains("broadcast-chris-young") {
                    precondition(reading.track.title == "I'm Comin' Over" && reading.track.album == "I'm Comin' Over" && reading.track.releaseYear == 2015)
                }
                print("READ title=\(reading.track.title) artist=\(reading.track.artist ?? "") album=\(reading.track.album ?? "") year=\(reading.track.releaseYear ?? 0) layout=\(reading.layout)")
                var confirmation = KyroMusicChoiceOCR.Confirmation()
                precondition(!confirmation.consume(reading, sourceTime: 1))
                precondition(!confirmation.consume(reading, sourceTime: 1))
                precondition(confirmation.consume(reading, sourceTime: 16))
                precondition(!confirmation.consume(nil, sourceTime: 31))
                precondition(!confirmation.consume(reading, sourceTime: 46))
            } else { print("READ rejected") }
            fflush(stdout)
            if path.contains("broadcast-titanium") { precondition(reading != nil) }
            // The re-encoded low-resolution photo produced conflicting Nothing/Noting album text.
            // This is a negative transport fixture, not a claimed successful end-to-end recognition.
            if path.contains("decoded-frame") { precondition(reading == nil) }
            let trivia = lines.filter { $0.text.lowercased().contains("fact") || $0.text.lowercased().contains("did you know") || $0.text.lowercased().contains("music") || $0.text.lowercased().contains("choice") }
            precondition(KyroMusicChoiceOCR.parse(trivia) == nil)
        }
        precondition(KyroMusicChoiceOCR.parse([]) == nil)
        print("Confirmation/reset checks passed for every accepted reading; unknown layouts fail closed.")
    }

    static func catalogProbe(_ paths: [String]) async throws {
        func reading(_ title: String, _ artist: String, _ album: String?) -> KyroMusicChoiceOCR.Reading {
            .init(track: .init(title: title, artist: artist, album: album, source: .visual), layout: "quoted-header")
        }
        let song = KyroITunesSong(artistName: "David Guetta", trackName: "Titanium (feat. Sia)",
                                  collectionName: "Nothing But The Beat", artworkUrl100: nil)
        let a = reading("Titanium", "David Guetta / Sia", "Noting But The Beat")
        let b = reading("Titanium", "David Guetta / Sia", "Nothing But The Beat")
        precondition(KyroMusicChoiceCatalog.match([a, b], songs: [song])?.album == song.collectionName)
        precondition(KyroMusicChoiceCatalog.match([a], songs: [song]) == nil)
        let noAlbum = reading("Titanium", "David Guetta / Sia", nil)
        precondition(KyroMusicChoiceCatalog.match([noAlbum, noAlbum], songs: [song])?.title == "Titanium")
        for other in [
            KyroITunesSong(artistName: "David Guetta", trackName: "Titanium (feat. Sia) [Live]",
                          collectionName: "Nothing But The Beat", artworkUrl100: nil),
            KyroITunesSong(artistName: "Other Artist", trackName: "Titanium",
                          collectionName: "Nothing But The Beat", artworkUrl100: nil),
        ] {
            precondition(KyroMusicChoiceCatalog.match([a, b], songs: [other]) == nil)
        }
        var compilation = song
        compilation.collectionName = "Hits Compilation"
        precondition(KyroMusicChoiceCatalog.match([noAlbum, noAlbum], songs: [song, compilation]) == nil)
        precondition(KyroMusicChoiceCatalog.match([a, noAlbum], songs: [song, compilation]) == nil)
        print("Catalog policy checks passed")
        var responses: [URL: [KyroITunesSong]] = [:]
        var failures = 0
        for path in paths {
            let url = URL(fileURLWithPath: path)
            guard let imageSource = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else { fatalError("Unreadable fixture") }
            let start = ProcessInfo.processInfo.systemUptime
            let (readings, _) = try KyroMusicChoiceOCR.catalogCandidates(image)
            let visionMs = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
            var results: [KyroITunesSong] = []
            for reading in readings.reversed() {
                guard let query = KyroRadioArtworkLookup.searchURL(
                    term: KyroRadioArtworkMatcher.searchTerm(for: reading.track), country: "US") else { continue }
                if responses[query] == nil {
                    guard responses.count < 8 else { break }
                    if !responses.isEmpty { try await Task.sleep(for: .seconds(4)) }
                    let (data, response) = try await URLSession.shared.data(for: URLRequest(url: query, timeoutInterval: 12))
                    guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 1_000_000 else {
                        fatalError("Catalog unavailable")
                    }
                    responses[query] = try JSONDecoder().decode(KyroITunesSearchResponse.self, from: data).results
                }
                results += responses[query] ?? []
            }
            let matchStart = ProcessInfo.processInfo.systemUptime
            let match = KyroMusicChoiceCatalog.match(readings, songs: results)
            let matchMs = (ProcessInfo.processInfo.systemUptime - matchStart) * 1000
            let expected: (String, String, String)
            switch url.lastPathComponent {
            case "design-reference.jpg": expected = ("I Believe in a Thing Called Love", "The Darkness", "Permission to Land")
            case "broadcast-chris-young.jpg": expected = ("I'm Comin' Over", "Chris Young", "I'm Comin' Over")
            case "broadcast-titanium.jpg", "decoded-frame.png": expected = ("Titanium", "David Guetta / Sia", "Nothing But the Beat")
            default: fatalError("Unknown ground truth: \(url.lastPathComponent)")
            }
            let normalize = KyroRadioArtworkMatcher.normalize
            let pass = match.map {
                normalize($0.title) == normalize(expected.0)
                    && $0.artist.map(normalize) == normalize(expected.1)
                    && $0.album.map(normalize) == normalize(expected.2)
            } ?? false
            if !pass { failures += 1 }
            print("\(url.lastPathComponent): \(pass ? "PASS" : "FAIL") vision_ms=\(visionMs) match_ms=\(String(format: "%.2f", matchMs)) candidates=\(readings.map { $0.track.title }) result=\(String(describing: match))")
        }
        print("Ground truth: \(paths.count - failures)/\(paths.count), catalog requests: \(responses.count)")
        if failures > 0 { exit(1) }
    }
}
#endif
