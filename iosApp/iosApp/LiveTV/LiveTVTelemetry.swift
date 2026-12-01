// Northside monitoring is a personal-build capability only. Public compiles
// retain inert model types for shared Live TV code, but no endpoint, client,
// credential handling, or event implementation.
#if KYRO_PERSONAL_BUILD
import Foundation
import CryptoKit

/// Public, route-reported diagnostics from AetherEngine. Nil means the active route does not
/// measure the value; telemetry never estimates or substitutes unrelated server statistics.
struct LiveTVTelemetryMetrics: Equatable, Sendable {
    var width: Int?
    var height: Int?
    var videoCodec: String?
    var audioCodec: String?
    var frameRate: Double?
    var targetBitrateBps: Double?
    var measuredBitrateBps: Double?
    var throughputBps: Double?
    var bufferHealthSeconds: Double?
    var droppedFrames: Int?
}

struct LiveTVTelemetryEvent: Codable, Sendable, Equatable {
    var session_id: String
    var event_id: String
    var kind: String
    var started_at: Double
    var ended_at: Double?
    var channel_id: String
    var channel_name: String
    var program_title: String?
    var program_start: String?
    var program_end: String?
    var program_progress: Double?
    var next_program_title: String?
    var next_program_start: String?
    var next_program_end: String?
    var device_name: String
    var platform: String
    var app_version: String
    var resolution: String?
    var width: Int?
    var height: Int?
    var video_codec: String?
    var audio_codec: String?
    var frame_rate: Double?
    var target_bitrate_bps: Double?
    var measured_bitrate_bps: Double?
    var throughput_bps: Double?
    var buffer_health_seconds: Double?
    var startup_ms: Double?
    var buffering_count: Int
    var buffering_seconds: Double
    var dropped_frames: Int?
    var reconnects: Int
    var playback_errors: Int
    var termination_reason: String?
    var viewing_seconds: Double
    var live: Bool
}

/// Settings are opt-in. The scoped write-only token is never put in UserDefaults or in telemetry
/// bodies. Its API credential can POST telemetry only; it cannot read dashboard status.
enum LiveTVTelemetrySettings {
    // The personal-only origin is injected from an ignored local xcconfig into
    // the app's Info.plist. Never place a private address in tracked source.
    static var origin: String? {
        #if KYRO_STANDALONE_TESTS
        let value = ProcessInfo.processInfo.environment["NORTHSIDE_TELEMETRY_ORIGIN"]
        #else
        let value = Bundle.main.object(forInfoDictionaryKey: "NorthsideTelemetryOrigin") as? String
        #endif
        guard let value,
              let url = URL(string: value), url.scheme == "https", url.host != nil else { return nil }
        return url.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
    static let revisionKey = "liveTV.northsideTelemetry.optIn.v1"
    private static let tokenAccount = "ingestion"
    private static var keychain: SharedKeychain {
        SharedKeychain(service: "com.cubbiestream.kyro.northside-telemetry", accessGroup: nil)
    }
    private static var preferences: UserDefaults {
        #if KYRO_STANDALONE_TESTS
        return UserDefaults(suiteName: "com.cubbiestream.kyro.northside-host-tests")!
        #else
        return .standard
        #endif
    }

    static var revision: String? {
        #if os(iOS) || os(tvOS) || KYRO_STANDALONE_TESTS
        return preferences.string(forKey: revisionKey)
        #else
        return nil
        #endif
    }

    static var isEnabled: Bool { revision != nil }

    @MainActor
    @discardableResult
    static func clear() -> Bool {
        disable()
        return keychain.delete(tokenAccount)
    }

    fileprivate static func token() -> String? {
        keychain.get(tokenAccount)
    }

    @MainActor
    private static func disable() {
        guard isEnabled else { return }
        preferences.removeObject(forKey: revisionKey)
        Task(priority: .utility) { await LiveTVTelemetryClient.shared.discardObsoleteConfiguration() }
    }

    @MainActor
    static func save(token newToken: String, enabled: Bool) -> String {
        guard enabled else {
            disable()
            return "Telemetry disabled."
        }
        if !newToken.isEmpty {
            let value = newToken.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (32...512).contains(value.utf8.count),
                  value.utf8.allSatisfy({ (33...126).contains($0) }) else {
                return "Use the separate Northside telemetry credential, without spaces."
            }
            // Never let queued events from an old opt-in use the replacement credential.
            disable()
            guard keychain.set(value, for: tokenAccount) else {
                return "The credential could not be saved. Telemetry is off."
            }
        }
        guard token() != nil else { return "Enter the separate Northside telemetry credential first." }
        if !isEnabled { preferences.set(UUID().uuidString, forKey: revisionKey) }
        return "Telemetry enabled for new playback sessions."
    }
}

/// Bounded, in-memory delivery. Playback calls only enqueue in a utility-priority task;
/// network failures are retained for the next event/heartbeat and never escape into playback.
actor LiveTVTelemetryClient {
    static let shared = LiveTVTelemetryClient()
    private static let maximumPendingEvents = 64

    private let urlSession: URLSession
    private struct Pending {
        let event: LiveTVTelemetryEvent
        let queuedAt: TimeInterval
    }
    private var pending: [Pending] = []
    private var revision: String?
    private var token: String?
    private var flushTask: Task<Void, Never>?
    private var retryAfter: TimeInterval = 0

    init(session: URLSession? = nil) {
        if let session {
            urlSession = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = nil
            configuration.timeoutIntervalForRequest = 4
            configuration.timeoutIntervalForResource = 5
            configuration.waitsForConnectivity = false
            configuration.httpShouldSetCookies = false
            configuration.urlCredentialStorage = nil
            urlSession = URLSession(configuration: configuration, delegate: NoTelemetryRedirects(), delegateQueue: nil)
        }
    }

    func discardObsoleteConfiguration() {
        guard revision != LiveTVTelemetrySettings.revision else { return }
        flushTask?.cancel()
        flushTask = nil
        pending.removeAll()
        retryAfter = 0
        revision = nil
        token = nil
    }

    func enqueue(_ event: LiveTVTelemetryEvent, revision newRevision: String) {
        discardObsoleteConfiguration()
        guard LiveTVTelemetrySettings.revision == newRevision else { return }
        revision = newRevision
        if token == nil { token = LiveTVTelemetrySettings.token() }
        guard let token else { return }
        if event.kind != "start" {
            // Coalesce pending updates; the in-flight update (if any) still completes in order.
            pending.removeAll { $0.event.session_id == event.session_id && $0.event.kind == "heartbeat" }
        }
        if pending.count >= Self.maximumPendingEvents {
            if let heartbeat = pending.firstIndex(where: { $0.event.kind == "heartbeat" }) {
                pending.remove(at: heartbeat)
            } else if event.kind == "heartbeat" {
                return
            } else {
                pending.removeFirst()
            }
        }
        pending.append(Pending(event: event, queuedAt: ProcessInfo.processInfo.systemUptime))
        if flushTask == nil, ProcessInfo.processInfo.systemUptime >= retryAfter {
            flushTask = Task { await flush(revision: newRevision, token: token) }
        }
    }

    private func flush(revision: String, token: String) async {
        defer { if self.revision == revision { flushTask = nil } }
        while !Task.isCancelled, LiveTVTelemetrySettings.revision == revision,
              let item = pending.first {
            let event = item.event
            // A replayed live event must not make an unattended session appear newly active.
            if event.kind != "end", ProcessInfo.processInfo.systemUptime - item.queuedAt >= 120 {
                pending.removeFirst()
                continue
            }
            guard ["start", "heartbeat", "end"].contains(event.kind),
                  let origin = LiveTVTelemetrySettings.origin,
                  let url = URL(string: "\(origin)/v1/iptv/sessions/\(event.kind)"),
                  let body = try? JSONEncoder().encode(event) else {
                pending.removeFirst()
                continue
            }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            do {
                // Northside's acknowledgement status is sufficient. Don't buffer a response body.
                let (bytes, response) = try await urlSession.bytes(for: request)
                bytes.task.cancel()
                guard self.revision == revision else { return }
                guard let response = response as? HTTPURLResponse,
                      (200..<300).contains(response.statusCode) || response.statusCode == 400 else {
                    if self.revision == revision { retryAfter = ProcessInfo.processInfo.systemUptime + 15 }
                    return
                }
                if let index = pending.firstIndex(where: { $0.event.event_id == event.event_id }) {
                    pending.remove(at: index)
                }
            } catch {
                if self.revision == revision { retryAfter = ProcessInfo.processInfo.systemUptime + 15 }
                return
            }
        }
    }
}

private final class NoTelemetryRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum LiveTVTelemetryEventFactory {
    static func make(
        kind: String,
        sessionID: UUID,
        startedAt: Date,
        channel: LiveTVChannel,
        program: LiveTVProgramPair,
        metrics: LiveTVTelemetryMetrics?,
        startupMilliseconds: Double?,
        bufferingCount: Int,
        bufferingSeconds: Double,
        reconnects: Int,
        playbackErrors: Int,
        viewingSeconds: Double,
        endedAt: Date? = nil,
        terminationReason: String? = nil,
        now: Date = .now
    ) -> LiveTVTelemetryEvent {
        let current = program.current
        let next = program.next
        let elapsed = current.map { max(0, min(1, now.timeIntervalSince($0.startsAt) / max(1, $0.endsAt.timeIntervalSince($0.startsAt)))) }
        let resolution: String? = metrics.flatMap { value in
            guard let width = dimension(value.width), let height = dimension(value.height) else { return nil }
            return "\(width)x\(height)"
        }
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        #if os(tvOS)
        let platform = "tvOS"
        let deviceName = "Apple TV"
        #else
        let platform = "iOS"
        let deviceName = "iPhone/iPad"
        #endif
        return LiveTVTelemetryEvent(
            session_id: sessionID.uuidString,
            event_id: UUID().uuidString,
            kind: kind,
            started_at: startedAt.timeIntervalSince1970,
            ended_at: endedAt?.timeIntervalSince1970,
            channel_id: SHA256.hash(data: Data(channel.id.utf8)).map { String(format: "%02x", $0) }.joined(),
            channel_name: cleanText(channel.name, max: 160) ?? "Unavailable",
            program_title: cleanText(current?.title, max: 200),
            program_start: current.map { ISO8601DateFormatter().string(from: $0.startsAt) },
            program_end: current.map { ISO8601DateFormatter().string(from: $0.endsAt) },
            program_progress: elapsed,
            next_program_title: cleanText(next?.title, max: 200),
            next_program_start: next.map { ISO8601DateFormatter().string(from: $0.startsAt) },
            next_program_end: next.map { ISO8601DateFormatter().string(from: $0.endsAt) },
            device_name: deviceName,
            platform: platform,
            app_version: appVersion,
            resolution: resolution,
            width: dimension(metrics?.width),
            height: dimension(metrics?.height),
            video_codec: cleanText(metrics?.videoCodec, max: 48),
            audio_codec: cleanText(metrics?.audioCodec, max: 48),
            frame_rate: bounded(metrics?.frameRate, max: 300),
            target_bitrate_bps: bounded(metrics?.targetBitrateBps, max: 1_000_000_000),
            measured_bitrate_bps: bounded(metrics?.measuredBitrateBps, max: 1_000_000_000),
            throughput_bps: bounded(metrics?.throughputBps, max: 1_000_000_000),
            buffer_health_seconds: bounded(metrics?.bufferHealthSeconds, max: 3600),
            startup_ms: bounded(startupMilliseconds, max: 600_000),
            buffering_count: min(bufferingCount, 10_000),
            buffering_seconds: min(max(0, bufferingSeconds), 604_800),
            dropped_frames: metrics?.droppedFrames.flatMap { (0...10_000_000).contains($0) ? $0 : nil },
            reconnects: min(reconnects, 10_000),
            playback_errors: min(playbackErrors, 10_000),
            termination_reason: terminationReason,
            viewing_seconds: min(max(0, viewingSeconds), 604_800),
            live: kind != "end"
        )
    }

    private static func bounded(_ value: Double?, max: Double) -> Double? {
        guard let value, (0...max).contains(value) else { return nil }
        return value
    }

    private static func dimension(_ value: Int?) -> Int? {
        value.flatMap { (1...16_384).contains($0) ? $0 : nil }
    }

    private static func cleanText(_ value: String?, max: Int) -> String? {
        guard let value else { return nil }
        let text = String(String.UnicodeScalarView(value.unicodeScalars.filter { $0.value >= 32 }))
        guard !text.isEmpty, !text.contains("://") else { return nil }
        return String(String.UnicodeScalarView(text.unicodeScalars.prefix(max)))
    }

}
#else
import Foundation
struct LiveTVTelemetryMetrics: Equatable, Sendable {
    var width: Int? = nil
    var height: Int? = nil
    var videoCodec: String? = nil
    var audioCodec: String? = nil
    var frameRate: Double? = nil
    var targetBitrateBps: Double? = nil
    var measuredBitrateBps: Double? = nil
    var throughputBps: Double? = nil
    var bufferHealthSeconds: Double? = nil
    var droppedFrames: Int? = nil
}
struct LiveTVTelemetryEvent: Sendable {}
enum LiveTVTelemetrySettings {
    static let revision: String? = nil
    static let isEnabled = false
    @MainActor static func clear() -> Bool { true }
    @MainActor static func save(token: String, enabled: Bool) -> String { "Unavailable in public builds." }
    fileprivate static func token() -> String? { nil }
}
actor LiveTVTelemetryClient {
    static let shared = LiveTVTelemetryClient()
    func discardObsoleteConfiguration() {}
    func enqueue(_ event: LiveTVTelemetryEvent, revision: String) {}
}
enum LiveTVTelemetryEventFactory {
    static func make(
        kind: String, sessionID: UUID, startedAt: Date, channel: LiveTVChannel,
        program: LiveTVProgramPair, metrics: LiveTVTelemetryMetrics?, startupMilliseconds: Double?,
        bufferingCount: Int, bufferingSeconds: Double, reconnects: Int, playbackErrors: Int,
        viewingSeconds: Double, endedAt: Date? = nil, terminationReason: String? = nil,
        now: Date = .now
    ) -> LiveTVTelemetryEvent { .init() }
}
#endif
