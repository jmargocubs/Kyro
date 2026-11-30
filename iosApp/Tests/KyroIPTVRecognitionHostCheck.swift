#if KYRO_STANDALONE_TESTS
import AVFoundation
import Foundation
import ShazamKit

@main
enum KyroIPTVRecognitionHostCheck {
    enum ProbeError: Error { case invalidPCM, shortAudio, missingMatch, wrongMetadata }
    enum Answer: Sendable {
        case items([KyroRadioRecognitionItem])
        case failure(String)
    }

    static func main() async {
        do {
            try await run()
        } catch {
            print("FAIL: \(error)")
            exit(EXIT_FAILURE)
        }
    }

    static func run() async throws {
        let args = CommandLine.arguments
        guard args.count >= 3 else { throw ProbeError.shortAudio }
        let source = URL(fileURLWithPath: args[1])
        let tapped = try AVAudioFile(forReading: URL(fileURLWithPath: args[2]))
        let format = tapped.processingFormat
        guard format.channelCount == 1, format.sampleRate == 48_000,
              tapped.fileFormat.commonFormat == .pcmFormatFloat32,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_096) else {
            throw ProbeError.invalidPCM
        }
        var window = KyroRadioSignatureWindow(limit: 10)
        // A discontinuity must not join the preceding audio to the current interval.
        try tapped.read(into: buffer)
        try window.append(buffer, discontinuity: false)
        try window.append(buffer, discontinuity: true)
        guard window.duration == Double(buffer.frameLength) / format.sampleRate else { throw ProbeError.invalidPCM }
        tapped.framePosition = 0
        var first = true
        while !window.isReady || first {
            try tapped.read(into: buffer)
            guard buffer.frameLength > 0 else { throw ProbeError.shortAudio }
            try window.append(buffer, discontinuity: first)
            first = false
        }
        let query = window.signature()
        let localBounds = SHCustomCatalog()
        let defaultBounds = SHSession().catalog
        guard window.duration == 10, query.duration <= localBounds.maximumQuerySignatureDuration,
              query.duration >= defaultBounds.minimumQuerySignatureDuration,
              query.duration <= defaultBounds.maximumQuerySignatureDuration else { throw ProbeError.invalidPCM }
        print("App signature: source=engine tap rate=\(window.sampleRate) input_seconds=\(window.duration) signature_seconds=\(query.duration)")

        let title = "Local Forecast - Elevator"
        let artist = "Kevin MacLeod"
        let reference = try await SHSignatureGenerator.signature(from: AVURLAsset(url: source))
        let catalog = SHCustomCatalog()
        try catalog.addReferenceSignature(reference, representing: [SHMediaItem(properties: [.title: title, .artist: artist])])
        let result = await match(query, catalog: catalog)
        guard case .items(let items) = result else { print("Local catalog: \(result)"); throw ProbeError.missingMatch }
        guard let track = KyroRadioRecognitionItem.usableTrack(items, stationName: "Test Radio"),
              track.title == title, track.artist == artist, track.source == .recognized else { throw ProbeError.wrongMetadata }
        print("Local ShazamKit catalog matched: \(track.title) / \(track.artist ?? "") → \(track.source.rawValue) track")

        if args.contains("--apple") {
            switch await match(query, catalog: nil) {
            case .items(let items):
                let track = KyroRadioRecognitionItem.usableTrack(items, stationName: "Test Radio")
                print("Apple catalog: \(track?.title ?? "no usable title") / \(track?.artist ?? "no usable artist")")
            case .failure(let detail):
                print("Apple catalog: \(detail)")
            }
        }
    }

    static func match(_ signature: SHSignature, catalog: SHCustomCatalog?) async -> Answer {
        let session = catalog.map(SHSession.init(catalog:)) ?? SHSession()
        defer { withExtendedLifetime(session) {} }
        let answers = session.results
        session.match(signature)
        return await withTaskGroup(of: Answer.self) { group in
            group.addTask {
                var iterator = answers.makeAsyncIterator()
                switch await iterator.next() {
                case .match(let match):
                    return .items(match.mediaItems.map {
                        KyroRadioRecognitionItem(title: $0.title, artist: $0.artist, artworkURL: $0.artworkURL)
                    })
                case .error(let error, _):
                    let ns = error as NSError
                    let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError
                    return .failure("\(ns.domain) \(ns.code): \(ns.localizedDescription)" +
                        (underlying.map { "; underlying \($0.domain) \($0.code): \($0.localizedDescription)" } ?? ""))
                case .noMatch: return .failure("no match")
                case nil: return .failure("no callback")
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(15))
                return .failure("request timed out")
            }
            let result = await group.next() ?? .failure("no result")
            group.cancelAll()
            return result
        }
    }
}
#endif
