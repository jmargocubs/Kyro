import Foundation
import Synchronization

// The real LiveTVPlayerSession and LiveTVPlaybackController are compiled into this host test.
struct EPGProgram {
    let id = "", channelID = "", title = ""
    let start = Date(), end = Date()
    let summary: String? = nil
}
enum KyroPerformanceDiagnostics { static func playbackBuffering(_ value: Bool) {} }
enum KyroLifecycleJournal { static func record(_ area: String, _ event: String, _ detail: String) {} }
final class LiveTVStartupTrace {
    enum Outcome { case incomplete }
    let id = UUID()
    func record(_ event: String, detail: String? = nil) {}
    func finish(_ outcome: Outcome) {}
}
final class AetherLiveTVEngine {
    func prepareRuntimeDiagnostics(sessionID: UUID, generation: Int, route: LiveTVStreamRoute) {}
}
@MainActor
final class KyroPlaybackExclusivity {
    enum Source { case liveTV }
    static let shared = KyroPlaybackExclusivity()
    func register(_ owner: AnyObject, source: Source, stop: @escaping () -> Void) {}
    func begin(_ owner: AnyObject, source: Source) {}
}

@MainActor
private final class Clock: LiveTVScheduling {
    var now: Double = 0
    var timers: [UUID: (Double, @MainActor @Sendable () -> Void)] = [:]
    func schedule(after seconds: Double, _ action: @escaping @MainActor @Sendable () -> Void) -> LiveTVTimerHandle {
        let key = UUID()
        timers[key] = (now + seconds, action)
        return LiveTVTimerHandle { [weak self] in self?.timers[key] = nil }
    }
    func advance(to time: Double) {
        while let next = timers.min(by: { $0.value.0 < $1.value.0 }), next.value.0 <= time {
            timers[next.key] = nil
            now = next.value.0
            next.value.1()
        }
        now = time
    }
}

@MainActor
private final class Engine: LiveTVEngineDriving {
    var onPhase: ((LiveTVEnginePhase) -> Void)?
    var onLiveSourceReset: (() -> Void)?
    var onSystemInterruption: (() -> Void)?
    var onSystemInterruptionEnded: (() -> Void)?
    var onAudioRouteLost: (() -> Void)?
    var reads = 0
    func load(_ url: URL, route: LiveTVStreamRoute) async throws {}
    func recoverLiveSource() -> Bool { true }
    func play() {}
    func pause() {}
    func stop(final: Bool, releaseAudioSession: Bool) {}
    func telemetryMetrics() -> LiveTVTelemetryMetrics? {
        reads += 1
        return LiveTVTelemetryMetrics(width: 1920, height: 1080, videoCodec: "h264", audioCodec: "aac",
                                      frameRate: 59.94, targetBitrateBps: 6_000_000, measuredBitrateBps: 5_000_000)
    }
}

private final class ProbeTransport: URLProtocol, @unchecked Sendable {
    static let paths = Mutex<[String]>([])
    static let acceptsRequests = Mutex(true)
    static let authorization = "Bearer " + String(repeating: "p", count: 64)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let configured = ProcessInfo.processInfo.environment["NORTHSIDE_TELEMETRY_ORIGIN"],
              let expected = URL(string: configured) else {
            fatalError("Set NORTHSIDE_TELEMETRY_ORIGIN from an untracked local environment file before --wire tests.")
        }
        precondition(request.url?.host == expected.host)
        precondition(request.url?.port == expected.port && request.url?.scheme == "https")
        precondition(request.httpMethod == "POST")
        precondition(request.value(forHTTPHeaderField: "Authorization") == Self.authorization)
        precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        Self.paths.withLock { $0.append(request.url!.path) }
        if Self.acceptsRequests.withLock({ $0 }) {
            let response = HTTPURLResponse(url: request.url!, statusCode: 202, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        } else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        }
    }
    override func stopLoading() {}
}

@main
struct NorthsideChecks {
    @MainActor
    static func main() async throws {
        _ = LiveTVTelemetrySettings.clear() // isolated test defaults and in-memory test keychain
        if CommandLine.arguments.contains("--wire") {
            try wireProbe()
            return
        }
        precondition(!LiveTVTelemetrySettings.isEnabled, "default is off")
        let clock = Clock(), engine = Engine()
        let session = LiveTVPlayerSession(scheduler: clock, makeEngine: { engine }, isOtherVideoActive: { false })
        var events: [LiveTVTelemetryEvent] = []
        var guideReads = 0
        session.telemetrySink = { events.append($0) }
        session.configureTelemetryProgramProvider { _ in
            guideReads += 1
            return LiveTVProgramPair(current: nil, next: nil)
        }
        func step(_ phase: LiveTVEnginePhase) {
            session.controller.phaseChanged(phase, generation: session.controller.generation)
        }
        session.play(channel("disabled"))
        step(.playing)
        clock.advance(to: 65)
        session.stop()
        precondition(events.isEmpty && guideReads == 0 && engine.reads == 0 && clock.timers.isEmpty)
        precondition(!LiveTVTelemetrySettings.save(token: "", enabled: true).isEmpty)
        precondition(!LiveTVTelemetrySettings.isEnabled, "no implicit enable without credential")
        precondition(LiveTVTelemetrySettings.save(token: String(repeating: "p", count: 64), enabled: true)
                     == "Telemetry enabled for new playback sessions.")
        defer { _ = LiveTVTelemetrySettings.clear() }
        let revision = LiveTVTelemetrySettings.revision!

        session.play(channel("A"))
        clock.advance(to: 66)
        step(.playing)
        clock.advance(to: 106)
        step(.rebuffering)
        clock.advance(to: 108)
        step(.playing)
        clock.advance(to: 125)
        precondition(events.map(\.kind) == ["start", "heartbeat", "heartbeat"])
        precondition(events[1].startup_ms == 1_000)
        precondition(events[2].viewing_seconds == 57 && events[2].buffering_count == 1 && events[2].buffering_seconds == 2)
        precondition(events[2].reconnects == 0)
        session.controller.liveSourceReset(generation: session.controller.generation)
        session.play(channel("B"))
        precondition(events[3].kind == "end" && events[3].termination_reason == "channel_switch" && events[3].reconnects == 1)
        precondition(events[4].kind == "start" && events[4].session_id != events[3].session_id && events[4].reconnects == 0)
        step(.failed(.unknown, detail: "never send provider details"))
        precondition(events.last?.termination_reason == "playback_error" && events.last?.playback_errors == 1)
        let failedID = events.last?.session_id
        session.retry()
        precondition(events.last?.kind == "start" && events.last?.session_id != failedID)
        step(.playing)
        session.stop()
        precondition(events.last?.termination_reason == "user_stopped" && events.last?.live == false)
        precondition(clock.timers.isEmpty)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ProbeTransport.self]
        let client = LiveTVTelemetryClient(session: URLSession(configuration: config))
        let first = events[0]
        func waitForRequests(_ count: Int) async throws {
            for _ in 0..<50 {
                if ProbeTransport.paths.withLock({ $0.count >= count }) { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            preconditionFailure("Expected \(count) transport requests")
        }
        for (index, event) in [first, events[1], events[3]].enumerated() {
            await client.enqueue(event, revision: revision)
            try await waitForRequests(index + 1)
        }
        precondition(ProbeTransport.paths.withLock { $0 } == ["start", "heartbeat", "end"].map { "/v1/iptv/sessions/" + $0 })

        ProbeTransport.acceptsRequests.withLock { $0 = false }
        await client.enqueue(first, revision: revision)
        try await waitForRequests(4)
        session.play(channel("outage"))
        step(.playing)
        precondition(session.state == .playing, "receiver failure cannot fail the player")
        let count = events.count
        _ = LiveTVTelemetrySettings.clear()
        await client.enqueue(first, revision: revision)
        clock.advance(to: 200)
        precondition(session.state == .playing && events.count == count)
        session.stop()
        precondition(events.count == count && clock.timers.isEmpty)
        precondition(ProbeTransport.paths.withLock { $0.count } == 4)
        print("PASS: default-off, tune, first motion, heartbeat, viewing time, buffer, retune, switch, failure, retry, stop, authenticated request shape and outage/disable")
    }

    private static func channel(_ name: String) -> LiveTVChannel {
        LiveTVChannel(id: "synthetic-private-id-\(name)", guideID: nil, name: name,
                      streamURL: URL(string: "https://iptv.invalid/live/probe-user/probe-password/1.ts")!,
                      logoURL: URL(string: "https://iptv.invalid/probe-password/logo.png"), category: "probe-category")
    }

    // Wire probe shaped for the Northside receiver's existing loopback integration test.
    private static func wireProbe() throws {
        let now = Date()
        let a = UUID(), b = UUID(), c = UUID()
        let metrics = LiveTVTelemetryMetrics(width: 1920, height: 1080, videoCodec: "h264", frameRate: 59.94,
                                             targetBitrateBps: 6_000_000, measuredBitrateBps: 5_000_000)
        let program = LiveTVProgram(id: "private-program-id", channelID: "private-epg-channel-id",
                                   title: "Kyro guide probe", startsAt: now.addingTimeInterval(-120),
                                   endsAt: now.addingTimeInterval(120), summary: "private-summary")
        func event(_ kind: String, _ id: UUID, _ name: String, reason: String? = nil) -> LiveTVTelemetryEvent {
            LiveTVTelemetryEventFactory.make(
                kind: kind, sessionID: id, startedAt: now.addingTimeInterval(id == c ? -20 : -60),
                channel: channel(name), program: LiveTVProgramPair(current: program, next: nil),
                metrics: kind == "start" ? nil : metrics, startupMilliseconds: kind == "start" ? nil : 850,
                bufferingCount: 0, bufferingSeconds: 0, reconnects: 0, playbackErrors: 0,
                viewingSeconds: kind == "start" ? 0 : (id == c ? 15 : 40),
                endedAt: kind == "end" ? now.addingTimeInterval(id == a ? -20 : 0) : nil,
                terminationReason: reason, now: now)
        }
        let first = event("start", a, "Kyro Probe A")
        let events = [first, first, event("heartbeat", a, "Kyro Probe A"), event("start", b, "Kyro Probe B"),
                      event("end", a, "Kyro Probe A", reason: "channel_switch"), event("start", c, "Kyro Probe C"),
                      event("heartbeat", b, "Kyro Probe B"), event("heartbeat", c, "Kyro Probe C"),
                      event("end", c, "Kyro Probe C", reason: "user_stopped")]
        let json = String(decoding: try JSONEncoder().encode(events), as: UTF8.self)
        for secret in ["probe-user", "probe-password", "probe-category", "private-summary", "private-program-id",
                       "private-epg-channel-id", "synthetic-private-id", "iptv.invalid"] {
            precondition(!json.contains(secret))
        }
        print(json)
    }
}
