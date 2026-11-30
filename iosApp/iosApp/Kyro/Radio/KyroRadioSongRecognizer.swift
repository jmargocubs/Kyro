#if os(iOS)
import AetherEngine
import AVFAudio
import Foundation
import OSLog
import ShazamKit

/// Optional recognition using only decoded audio from the active connection.
@MainActor
final class KyroRadioSongRecognizer {
    enum Event {
        case match(KyroRadioTrack, confirmed: Bool)
        case noMatch(consecutive: Int)
        case status(KyroRadioRecognitionStatus)
    }

    var onEvent: ((Event) -> Void)?
    private(set) var isRunning = false
    private var task: Task<Void, Never>?
    private var run = UUID()
    private var detachActiveTap: (() -> Void)?

    /// Starts windows for the playing channel. `tap` attaches the engine's
    /// tap (nil when nothing plays); `detach` removes it after each window.
    func start(stationName: String, source: String,
               tap: @escaping @MainActor () -> AsyncStream<AudioTapBuffer>?,
               detach: @escaping @MainActor () -> Void) {
        cancel()
        isRunning = true
        let run = self.run
        task = Task { [weak self] in
            var policy = KyroRadioRecognitionPolicy()
            var delay: TimeInterval = 4
            var failures = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled, let self, self.run == run else { break }
                guard let stream = tap() else {
                    self.onEvent?(.status(.noTap))
                    KyroLifecycleJournal.record("radio", "recognition", "source=\(source) stage=tap_unavailable")
                    break
                }
                self.detachActiveTap = detach
                self.onEvent?(.status(.listening))
                let sample = await Self.capture(stream)
                guard !Task.isCancelled, self.run == run else { break }
                self.detachActiveTap?()
                self.detachActiveTap = nil
                let result: WindowResult
                switch sample {
                case .signature(let signature, let rate):
                    self.onEvent?(.status(.requesting))
                    KyroLifecycleJournal.record("radio", "recognition", "source=\(source) stage=signature_submitted sample_rate=\(rate)")
                    result = await Self.match(signature)
                case .failed(let status, let code):
                    result = .failed(status, code)
                }
                guard !Task.isCancelled, self.run == run else { break }
                let outcome: KyroRadioRecognitionPolicy.Outcome
                switch result {
                case .match(let item):
                    failures = 0
                    guard var track = item.lazy.compactMap({ match in
                        KyroRadioTrackParser.timed(title: match.title, artist: match.artist, album: nil, stationName: stationName)
                            .flatMap { $0.artist != nil ? $0 : nil }
                    }).first else {
                        KyroLifecycleJournal.record("radio", "recognition", "source=\(source) result=match_rejected")
                        outcome = .noMatch
                        break
                    }
                    track.source = .recognized
                    track.artworkURL = item.first {
                        KyroRadioTrackParser.timed(title: $0.title, artist: $0.artist, album: nil, stationName: stationName)?.identity == track.identity
                    }?.artworkURL.flatMap { $0.scheme == "https" ? $0 : nil }
                    outcome = .match(track.identity)
                    delay = policy.record(outcome) ?? 300
                    self.onEvent?(.match(track, confirmed: policy.isConfirmed))
                    KyroLifecycleJournal.record("radio", "recognition", "source=\(source) result=match confirmed=\(policy.isConfirmed ? 1 : 0)")
                    continue
                case .noMatch:
                    failures = 0
                    outcome = .noMatch
                case .failed(let status, let code):
                    failures += 1
                    self.onEvent?(.status(status))
                    outcome = .failed(permanent: failures >= 2)
                    KyroLifecycleJournal.record("radio", "recognition", "source=\(source) result=error stage=\(status.rawValue) code=\(code)")
                }
                guard let next = policy.record(outcome) else { break }
                if case .noMatch = outcome {
                    self.onEvent?(.noMatch(consecutive: policy.misses))
                    KyroLifecycleJournal.record("radio", "recognition", "source=\(source) result=none")
                }
                delay = next
            }
            if self?.run == run { self?.isRunning = false }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        run = UUID()
        detachActiveTap?()
        detachActiveTap = nil
        isRunning = false
    }

    // MARK: One window

    struct Item: Sendable {
        let title: String?
        let artist: String?
        let artworkURL: URL?
    }

    enum WindowResult: Sendable {
        case match([Item])
        case noMatch
        case failed(KyroRadioRecognitionStatus, String)
    }

    private enum Capture: @unchecked Sendable {
        case signature(SHSignature, Int)
        case failed(KyroRadioRecognitionStatus, String)
    }

    nonisolated private static func capture(_ stream: AsyncStream<AudioTapBuffer>) async -> Capture {
        await withTaskGroup(of: Capture.self) { group in
            group.addTask {
                let generator = SHSignatureGenerator()
                var fed = 0.0
                for await sample in stream {
                    let buffer = sample.buffer
                    guard !Task.isCancelled else { break }
                    guard buffer.frameLength > 0 else { continue }
                    let rate = buffer.format.sampleRate
                    guard buffer.format.channelCount == 1, [48_000.0, 44_100, 32_000, 16_000].contains(rate) else {
                        return .failed(.invalidAudio, "pcm_format")
                    }
                    do { try generator.append(buffer, at: nil) }
                    catch { return .failed(.invalidAudio, errorCode(error)) }
                    fed += Double(buffer.frameLength) / rate
                    if fed >= KyroRadioRecognitionPolicy.windowSeconds {
                        return .signature(generator.signature(), Int(rate))
                    }
                }
                return .failed(.noSamples, fed > 0 ? "short_pcm" : "no_pcm")
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(18))
                return .failed(.noSamples, "capture_timeout")
            }
            let result = await group.next() ?? .failed(.noSamples, "no_pcm")
            group.cancelAll()
            return result
        }
    }

    nonisolated private static func match(_ signature: SHSignature) async -> WindowResult {
        await withTaskGroup(of: WindowResult.self) { group in
            group.addTask {
                guard !Task.isCancelled else { return .failed(.noResponse, "cancelled") }
                let session = SHSession()
                var answers = session.results.makeAsyncIterator()
                session.match(signature)
                switch await answers.next() {
                case .match(let match):
                    return .match(match.mediaItems.map { Item(title: $0.title, artist: $0.artist, artworkURL: $0.artworkURL) })
                case .noMatch: return .noMatch
                case .error(let error, _): return .failed(.serviceError, errorCode(error))
                case nil: return .failed(.noResponse, "no_callback")
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(12))
                return .failed(.noResponse, "match_timeout")
            }
            let answer = await group.next() ?? .failed(.noResponse, "no_callback")
            group.cancelAll()
            return answer
        }
    }

    nonisolated private static func errorCode(_ error: Error) -> String {
        let ns = error as NSError
        return "\(ns.domain)-\(ns.code)"
    }
}
#endif
