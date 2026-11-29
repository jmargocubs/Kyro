#if os(iOS)
import AetherEngine
import AVFAudio
import Foundation
import OSLog
import ShazamKit

/// Build 159: optional song recognition for IPTV music channels whose streams
/// carry no song details (Music Choice draws them into the video picture;
/// device journals from Build 158 show no title in the stream or guide).
///
/// It listens to the audio already playing, through AetherEngine's read-only
/// decoded-audio tap (mono 48 kHz): no second connection, no video decoding.
/// A window lasts at most 12 seconds; ShazamKit sends Apple an audio
/// signature, not the audio. Windows run 75–300 seconds apart
/// (`KyroRadioRecognitionPolicy`), so the tap is attached under 15% of the
/// time while matching and far less during talk or ads. Off by default.
///
/// A match shows at once as "Identified by Shazam". It is counted in Recently
/// Played Songs and listening statistics only after a second window confirms
/// the same song. If ShazamKit refuses this installation (the app's signing
/// may not carry the ShazamKit service), recognition stops for the session
/// and Station Info says so.
@MainActor
final class KyroRadioSongRecognizer {
    enum Event {
        case match(KyroRadioTrack, confirmed: Bool)
        case noMatch(consecutive: Int)
        case unavailable
    }

    var onEvent: ((Event) -> Void)?
    private(set) var isRunning = false
    private(set) var lastFailure: String?
    private var task: Task<Void, Never>?
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.cubbiestream.kyro", category: "KyroRadio")

    /// Starts windows for the playing channel. `tap` attaches the engine's
    /// tap (nil when nothing plays); `detach` removes it after each window.
    func start(stationName: String, source: String,
               tap: @escaping @MainActor () -> AsyncStream<AudioTapBuffer>?,
               detach: @escaping @MainActor () -> Void) {
        cancel()
        isRunning = true
        task = Task { [weak self] in
            var policy = KyroRadioRecognitionPolicy()
            var delay: TimeInterval = 4
            var failures = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled, let stream = tap() else { break }
                let result = await Self.window(stream, seconds: KyroRadioRecognitionPolicy.windowSeconds)
                detach()
                guard !Task.isCancelled, let self else { break }
                let outcome: KyroRadioRecognitionPolicy.Outcome
                switch result {
                case .match(let item):
                    failures = 0
                    guard var track = KyroRadioTrackParser.timed(title: item.title, artist: item.artist, album: nil,
                                                                 stationName: stationName), track.artist != nil else {
                        outcome = .noMatch
                        break
                    }
                    track.source = .recognized
                    track.artworkURL = item.artworkURL.flatMap { $0.scheme == "https" ? $0 : nil }
                    outcome = .match(item.isrc ?? track.identity)
                    delay = policy.record(outcome) ?? 300
                    self.onEvent?(.match(track, confirmed: policy.isConfirmed))
                    KyroLifecycleJournal.record("radio", "recognition", "source=\(source) result=match confirmed=\(policy.isConfirmed ? 1 : 0)")
                    continue
                case .noMatch:
                    failures = 0
                    outcome = .noMatch
                case .failed(let code):
                    failures += 1
                    self.lastFailure = code
                    // The same refusal twice in a row means this installation can't use ShazamKit.
                    outcome = .failed(permanent: failures >= 2)
                    KyroLifecycleJournal.record("radio", "recognition", "source=\(source) result=error code=\(code)")
                }
                guard let next = policy.record(outcome) else {
                    self.logger.error("song recognition unavailable: \(self.lastFailure ?? "unknown", privacy: .public)")
                    self.onEvent?(.unavailable)
                    break
                }
                if case .noMatch = outcome {
                    self.onEvent?(.noMatch(consecutive: policy.misses))
                    KyroLifecycleJournal.record("radio", "recognition", "source=\(source) result=none")
                }
                delay = next
            }
            self?.isRunning = false
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        isRunning = false
    }

    // MARK: One window

    struct Item: Sendable {
        let title: String?
        let artist: String?
        let isrc: String?
        let artworkURL: URL?
    }

    enum WindowResult: Sendable {
        case match(Item)
        case noMatch
        case failed(String)
    }

    private final class SessionBox: @unchecked Sendable {
        let session = SHSession()
    }

    /// Feeds up to `seconds` of tap audio to one ShazamKit session and returns
    /// the first answer: a match, or no match when the window ends.
    nonisolated static func window(_ stream: AsyncStream<AudioTapBuffer>, seconds: Double) async -> WindowResult {
        let box = SessionBox()
        return await withTaskGroup(of: WindowResult?.self) { group in
            group.addTask {
                var fed = 0.0
                for await buffer in stream {
                    if Task.isCancelled { return nil }
                    box.session.matchStreamingBuffer(buffer.buffer, at: nil)
                    fed += Double(buffer.buffer.frameLength) / max(1, buffer.buffer.format.sampleRate)
                    if fed >= seconds { break }
                }
                // Give the last signature a moment to come back.
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                return .noMatch
            }
            group.addTask {
                for await result in box.session.results {
                    switch result {
                    case .match(let match):
                        guard let item = match.mediaItems.first else { continue }
                        return .match(Item(title: item.title, artist: item.artist, isrc: item.isrc, artworkURL: item.artworkURL))
                    case .noMatch:
                        continue
                    case .error(let error, _):
                        let ns = error as NSError
                        return .failed("\(ns.domain.split(separator: ".").last ?? "error")-\(ns.code)")
                    }
                }
                return nil
            }
            var answer: WindowResult = .noMatch
            while let next = await group.next() {
                if let next { answer = next; break }
            }
            group.cancelAll()
            return answer
        }
    }
}
#endif
