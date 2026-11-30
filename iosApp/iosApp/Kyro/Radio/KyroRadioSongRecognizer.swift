#if os(iOS) || KYRO_STANDALONE_TESTS
import AVFAudio
import Foundation
import ShazamKit

/// Builds a signature from one uninterrupted interval of the playing programme.
/// The tap supplies mono Float32 PCM. A seek, source reset or tap overflow starts a new interval
/// rather than making Shazam treat separated audio as a contiguous sample.
struct KyroRadioSignatureWindow {
    enum Failure: Error { case incompatiblePCM }

    private var generator = SHSignatureGenerator()
    private var frames = 0
    private let limit: Double
    private(set) var sampleRate = 0
    var duration: Double { sampleRate == 0 ? 0 : Double(frames) / Double(sampleRate) }
    var isReady: Bool { sampleRate > 0 && frames >= Int(limit * Double(sampleRate)) }

    init(limit: Double) { self.limit = limit }

    mutating func append(_ buffer: AVAudioPCMBuffer, discontinuity: Bool) throws {
        guard buffer.frameLength > 0 else { return }
        let rate = buffer.format.sampleRate
        guard buffer.format.channelCount == 1, buffer.format.commonFormat == .pcmFormatFloat32,
              [48_000.0, 44_100, 32_000, 16_000].contains(rate) else { throw Failure.incompatiblePCM }
        if frames > 0, discontinuity || sampleRate != Int(rate) {
            generator = SHSignatureGenerator()
            frames = 0
        }
        sampleRate = Int(rate)
        let count = min(Int(buffer.frameLength), Int(limit * rate) - frames)
        guard count > 0 else { return }
        if count == Int(buffer.frameLength) {
            try generator.append(buffer, at: nil)
        } else {
            guard let last = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: AVAudioFrameCount(count)),
                  let source = buffer.floatChannelData?[0], let destination = last.floatChannelData?[0] else {
                throw Failure.incompatiblePCM
            }
            last.frameLength = AVAudioFrameCount(count)
            destination.update(from: source, count: count)
            try generator.append(last, at: nil)
        }
        frames += count
    }

    func signature() -> SHSignature { generator.signature() }
}

struct KyroRadioRecognitionItem: Sendable {
    let title: String?
    let artist: String?
    let artworkURL: URL?

    static func usableTrack(_ items: [Self], stationName: String) -> KyroRadioTrack? {
        for item in items {
            guard var track = KyroRadioTrackParser.timed(title: item.title, artist: item.artist,
                                                         album: nil, stationName: stationName),
                  track.artist != nil else { continue }
            track.source = .recognized
            track.artworkURL = item.artworkURL.flatMap { $0.scheme == "https" ? $0 : nil }
            return track
        }
        return nil
    }
}

enum KyroRadioRecognitionServicePolicy {
    /// Observed deterministic service failure, not a documented proof of its underlying cause.
    /// Suspend for this process only; an authorized re-sign/relaunch gets a fresh attempt.
    static func suspends(_ code: String) -> Bool { code == "com.apple.ShazamCore-102" }
}
#endif

#if os(iOS)
import AetherEngine

/// Optional recognition using only decoded audio from the active connection.
@MainActor
final class KyroRadioSongRecognizer {
    private static var serviceSuspended = false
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
        guard !Self.serviceSuspended else {
            onEvent?(.status(.serviceError))
            KyroLifecycleJournal.record("radio", "recognition", "stage=service_suspended")
            return
        }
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
                case .match(let items):
                    failures = 0
                    guard let track = KyroRadioRecognitionItem.usableTrack(items, stationName: stationName) else {
                        KyroLifecycleJournal.record("radio", "recognition", "source=\(source) result=match_rejected")
                        outcome = .noMatch
                        break
                    }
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
                    if status == .serviceError, KyroRadioRecognitionServicePolicy.suspends(code) {
                        Self.serviceSuspended = true
                        break
                    }
                }
                if Self.serviceSuspended { break }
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

    enum WindowResult: Sendable {
        case match([KyroRadioRecognitionItem])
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
                var window = KyroRadioSignatureWindow(limit: KyroRadioRecognitionPolicy.windowSeconds)
                for await sample in stream {
                    guard !Task.isCancelled else { break }
                    do { try window.append(sample.buffer, discontinuity: sample.discontinuity) }
                    catch KyroRadioSignatureWindow.Failure.incompatiblePCM { return .failed(.invalidAudio, "pcm_format") }
                    catch { return .failed(.invalidAudio, errorCode(error)) }
                    if window.isReady {
                        return .signature(window.signature(), window.sampleRate)
                    }
                }
                return .failed(.noSamples, window.duration > 0 ? "short_pcm" : "no_pcm")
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
                defer { withExtendedLifetime(session) {} }
                var answers = session.results.makeAsyncIterator()
                session.match(signature)
                switch await answers.next() {
                case .match(let match):
                    return .match(match.mediaItems.map {
                        KyroRadioRecognitionItem(title: $0.title, artist: $0.artist, artworkURL: $0.artworkURL)
                    })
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
