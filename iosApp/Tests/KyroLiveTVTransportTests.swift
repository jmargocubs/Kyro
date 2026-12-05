#if os(tvOS) || KYRO_STANDALONE_TESTS
import Foundation
import Network
import XCTest
#if !KYRO_STANDALONE_TESTS
@testable import Silo
#endif

/// How a live channel's bytes reach the player. The relay tests use real sockets on the loopback
/// interface and run on the Mac without a simulator (`swiftc -D KYRO_STANDALONE_TESTS`).
final class KyroLiveTVTransportTests: XCTestCase {
    // MARK: Policy

    func testChannelsStartDirectUnlessTheirAddressOrProviderNeedsTheRelay() {
        let secure = URL(string: "https://panel.example.com/live/u/p/42.ts")!
        let plain = URL(string: "http://panel.example.com/live/u/p/42.ts")!
        func initial(_ url: URL, _ route: LiveTVStreamRoute = .transportStream, knownDirect: Bool = false,
                     cleartext: Bool = false) -> LiveTVTransport {
            LiveTVTransportPolicy.initial(url: url, route: route, knownDirect: knownDirect, providerUsesCleartext: cleartext)
        }
        XCTAssertEqual(initial(secure), .direct)
        XCTAssertEqual(initial(plain), .relayed)
        XCTAssertEqual(initial(secure, cleartext: true), .relayed)
        XCTAssertEqual(initial(secure, knownDirect: true, cleartext: true), .direct, "this channel played direct before")
        XCTAssertEqual(initial(plain, .hls), .direct, "a relayed playlist could not resolve its segments")
    }

    func testOnlyAnUnansweredStartEarnsTheOtherTransport() {
        func earns(_ failure: LiveTVPlaybackFailure, _ detail: String?) -> Bool {
            LiveTVTransportPolicy.earnsOtherTransport(after: failure, detail: detail)
        }
        XCTAssertTrue(earns(.network, "liveSourceUnavailable"))
        XCTAssertFalse(earns(.network, "sourceRefused 404"))
        XCTAssertFalse(earns(.refused, "sourceRefused 403"))
        XCTAssertFalse(earns(.rateLimited, nil))
        XCTAssertFalse(earns(.unsupportedStream, nil))
    }

    func testHostsTheAppAlreadyAllowsOverHTTPStayDirect() {
        for host in ["127.0.0.1", "localhost", "[::1]", "nas.local", "mediabox"] {
            XCTAssertFalse(LiveTVTransportPolicy.requiresRelay(URL(string: "http://\(host):8080/a.ts")!), host)
        }
        for host in ["93.184.216.34", "cdn.example.net", "[2001:db8::1]"] {
            XCTAssertTrue(LiveTVTransportPolicy.requiresRelay(URL(string: "http://\(host)/a.ts")!), host)
        }
    }

    func testOnlyAnEmptyDropIsTakenForAFailedStart() {
        XCTAssertTrue(LiveTVConnectionWatch.isDropBeforeData("[AVIOReader] Live source: connection ended buffered=0KB"))
        XCTAssertFalse(LiveTVConnectionWatch.isDropBeforeData("[AVIOReader] Live source: connection ended buffered=512KB"))
        XCTAssertFalse(LiveTVConnectionWatch.isDropBeforeData("[HLS] segment buffered=0KB"))
    }

    // MARK: Relay HTTP

    func testUpstreamRequestKeepsTheRangeAndRewritesConnectionHeaders() throws {
        let head = Data(("GET /v/\(UUID().uuidString.lowercased())/stream.mkv HTTP/1.1\r\nHost: 127.0.0.1:5000\r\n"
                         + "Range: bytes=100-199\r\nUser-Agent: AetherEngine\r\nAccept-Encoding: gzip\r\n"
                         + "Connection: keep-alive\r\nKeep-Alive: timeout=5\r\n\r\n").utf8)
        let request = try XCTUnwrap(LiveTVRelayHTTP.parseRequestHead(head))
        XCTAssertEqual(request.method, "GET")
        let url = URL(string: "http://cdn.example.net:8080/movie/a%20b/42.mkv?token=x%2By&e=1")!
        let text = String(decoding: LiveTVRelayHTTP.upstreamRequestHead(request, url: url), as: UTF8.self)
        let lines = text.components(separatedBy: "\r\n")
        XCTAssertEqual(lines.first, "GET /movie/a%20b/42.mkv?token=x%2By&e=1 HTTP/1.1", "path and query keep their encoding")
        XCTAssertTrue(lines.contains("Host: cdn.example.net:8080"))
        XCTAssertTrue(lines.contains("Range: bytes=100-199"))
        XCTAssertTrue(lines.contains("User-Agent: AetherEngine"))
        XCTAssertTrue(lines.contains("Accept-Encoding: identity"), "byte ranges stay exact")
        XCTAssertTrue(lines.contains("Connection: close"))
        XCTAssertFalse(lines.contains("Host: 127.0.0.1:5000"))
        XCTAssertFalse(text.contains("gzip") || text.contains("keep-alive") || text.contains("Keep-Alive"))
        XCTAssertTrue(text.hasSuffix("\r\n\r\n"))

        let https = String(decoding: LiveTVRelayHTTP.upstreamRequestHead(request, url: URL(string: "https://cdn.example.net/a.ts")!),
                           as: UTF8.self)
        XCTAssertTrue(https.contains("Host: cdn.example.net\r\n"), "the default port is not written")
    }

    func testRedirectTargetsResolveRelativeLocationsAndRejectOtherSchemes() throws {
        let base = URL(string: "https://panel.example.com/movie/u/p/42.mkv")!
        func response(_ status: Int, _ location: String?) -> LiveTVRelayHTTP.Response {
            var head = "HTTP/1.1 \(status) X\r\n"
            if let location { head += "location: \(location)\r\n" }
            return LiveTVRelayHTTP.parseResponseHead(Data((head + "\r\n").utf8))!
        }
        XCTAssertEqual(LiveTVRelayHTTP.redirectTarget(response(302, "http://cdn.example.net:8080/x.mkv?t=1"), from: base),
                       URL(string: "http://cdn.example.net:8080/x.mkv?t=1"))
        XCTAssertEqual(LiveTVRelayHTTP.redirectTarget(response(301, "/live/7.ts"), from: base),
                       URL(string: "https://panel.example.com/live/7.ts"))
        for status in [303, 307, 308] { XCTAssertNotNil(LiveTVRelayHTTP.redirectTarget(response(status, "/a"), from: base)) }
        XCTAssertNil(LiveTVRelayHTTP.redirectTarget(response(200, "/a"), from: base))
        XCTAssertNil(LiveTVRelayHTTP.redirectTarget(response(302, nil), from: base))
        XCTAssertNil(LiveTVRelayHTTP.redirectTarget(response(302, "file:///etc/passwd"), from: base))
    }

    func testPlayerResponseKeepsRangeHeadersAndClosesTheConnection() throws {
        let head = Data("HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 0-9/100\r\nContent-Length: 10\r\nConnection: keep-alive\r\nKeep-Alive: timeout=5\r\n\r\n".utf8)
        let response = try XCTUnwrap(LiveTVRelayHTTP.parseResponseHead(head))
        XCTAssertEqual(response.status, 206)
        let text = String(decoding: LiveTVRelayHTTP.clientResponseHead(response), as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("HTTP/1.1 206 Partial Content\r\n"))
        XCTAssertTrue(text.contains("Content-Range: bytes 0-9/100\r\n"))
        XCTAssertTrue(text.contains("Content-Length: 10\r\n"))
        XCTAssertTrue(text.contains("Connection: close\r\n"))
        XCTAssertFalse(text.contains("keep-alive") || text.contains("Keep-Alive"))
    }

    func testOnlyRegisteredRelayPathsCarryAToken() {
        let token = UUID().uuidString.lowercased()
        XCTAssertEqual(LiveTVRelayHTTP.token(inPath: "/v/\(token)/stream.mkv"), token)
        XCTAssertEqual(LiveTVRelayHTTP.token(inPath: "/v/\(token)/stream.mkv?x=1"), token)
        XCTAssertNil(LiveTVRelayHTTP.token(inPath: "/v/short/stream.mkv"))
        XCTAssertNil(LiveTVRelayHTTP.token(inPath: "/movie/u/p/42.mkv"))
    }

    // MARK: Relay over real sockets

    func testRelayFollowsTheRedirectAndServesTheRequestedRange() async throws {
        let origin = try await LoopbackOrigin.start()
        defer { origin.stop() }
        let relay = LiveTVStreamRelay()
        defer { relay.stop() }
        let streamURL = URL(string: "http://127.0.0.1:\(origin.port)/movie/user/pass/42.mkv")!
        let relayURL = try await relay.url(for: streamURL)
        XCTAssertEqual(relayURL.host, "127.0.0.1")
        XCTAssertEqual(relayURL.pathExtension, "mkv")
        XCTAssertFalse(relayURL.absoluteString.contains("user") || relayURL.absoluteString.contains("pass"),
                       "the player URL carries no credential")

        var request = URLRequest(url: relayURL)
        request.setValue("bytes=10-19", forHTTPHeaderField: "Range")
        request.setValue("AetherTest", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 206)
        XCTAssertEqual(http.value(forHTTPHeaderField: "Content-Range"), "bytes 10-19/\(LoopbackOrigin.body.count)")
        XCTAssertEqual(data, LoopbackOrigin.body.subdata(in: 10..<20))

        let seen = origin.requests
        XCTAssertEqual(seen.count, 2, "the redirect and the media request")
        XCTAssertTrue(seen[0].hasPrefix("GET /movie/user/pass/42.mkv HTTP/1.1\r\n"))
        XCTAssertTrue(seen[1].hasPrefix("GET /media/42.mkv?token=a%2Bb HTTP/1.1\r\n"), "the redirect's query is kept")
        for head in seen {
            XCTAssertTrue(head.contains("Host: 127.0.0.1:\(origin.port)\r\n"))
            XCTAssertTrue(head.contains("Range: bytes=10-19\r\n"))
            XCTAssertTrue(head.contains("User-Agent: AetherTest\r\n"))
            XCTAssertTrue(head.contains("Connection: close\r\n"))
        }
    }

    func testRelayRefusesUnknownTokensAndRedirectLoops() async throws {
        let origin = try await LoopbackOrigin.start()
        defer { origin.stop() }
        let relay = LiveTVStreamRelay()
        defer { relay.stop() }
        let known = try await relay.url(for: URL(string: "http://127.0.0.1:\(origin.port)/loop")!)
        let session = URLSession(configuration: .ephemeral)

        let unknown = URL(string: "http://127.0.0.1:\(known.port!)/v/\(UUID().uuidString.lowercased())/stream.mkv")!
        let (_, missing) = try await session.data(from: unknown)
        XCTAssertEqual((missing as? HTTPURLResponse)?.statusCode, 404, "the relay is not an open proxy")

        let (_, loop) = try await session.data(from: known)
        XCTAssertEqual((loop as? HTTPURLResponse)?.statusCode, 508)

        relay.release(known)
        let (_, released) = try await session.data(from: known)
        XCTAssertEqual((released as? HTTPURLResponse)?.statusCode, 404, "a finished playback's route is gone")
    }
}

/// A tiny HTTP/1.1 origin on the loopback interface: a redirect, a ranged media file, a redirect
/// loop and a redirect to a remote HTTP host. Records each request head it receives.
private final class LoopbackOrigin: @unchecked Sendable {
    static let body = Data((0..<200).map { UInt8($0) })

    private let listener: NWListener
    private let queue = DispatchQueue(label: "test.origin")
    private let lock = NSLock()
    private var _requests: [String] = []
    private(set) var port: UInt16 = 0
    private var isReady = false

    var requests: [String] { lock.withLock { _requests } }

    private init(listener: NWListener) { self.listener = listener }

    static func start() async throws -> LoopbackOrigin {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        let origin = LoopbackOrigin(listener: try NWListener(using: parameters, on: .any))
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            origin.listener.stateUpdateHandler = { state in
                // Called on the origin's serial queue.
                guard !origin.isReady else { return }
                switch state {
                case .ready:
                    origin.isReady = true
                    origin.port = origin.listener.port?.rawValue ?? 0
                    continuation.resume()
                case .failed(let error):
                    origin.isReady = true
                    continuation.resume(throwing: error)
                default: break
                }
            }
            origin.listener.newConnectionHandler = { origin.serve($0) }
            origin.listener.start(queue: origin.queue)
        }
        return origin
    }

    func stop() { listener.cancel() }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        read(connection, Data())
    }

    private func read(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, isComplete, _ in
            var buffer = buffer
            if let data { buffer.append(data) }
            guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if isComplete { connection.cancel() } else { self.read(connection, buffer) }
                return
            }
            let head = String(decoding: buffer[..<end.upperBound], as: UTF8.self)
            self.lock.withLock { self._requests.append(head) }
            connection.send(content: self.response(for: head), contentContext: .finalMessage, isComplete: true,
                            completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    private func response(for head: String) -> Data {
        let target = head.split(separator: " ")[1]
        switch target {
        case "/movie/user/pass/42.mkv":
            return Data("HTTP/1.1 302 Found\r\nLocation: /media/42.mkv?token=a%2Bb\r\nContent-Length: 0\r\n\r\n".utf8)
        case "/loop":
            return Data("HTTP/1.1 302 Found\r\nLocation: /loop\r\nContent-Length: 0\r\n\r\n".utf8)
        case "/to-remote-http":
            return Data("HTTP/1.1 302 Found\r\nLocation: http://media.example.invalid:8080/x.mkv\r\nContent-Length: 0\r\n\r\n".utf8)
        case "/media/42.mkv?token=a%2Bb":
            var lower = 0, upper = Self.body.count - 1
            if let line = head.components(separatedBy: "\r\n").first(where: { $0.lowercased().hasPrefix("range: bytes=") }) {
                let bounds = line.dropFirst("range: bytes=".count).split(separator: "-").compactMap { Int($0) }
                if bounds.count == 2 { lower = bounds[0]; upper = bounds[1] }
            }
            let slice = Self.body.subdata(in: lower..<(upper + 1))
            return Data(("HTTP/1.1 206 Partial Content\r\nContent-Type: video/x-matroska\r\n"
                         + "Content-Range: bytes \(lower)-\(upper)/\(Self.body.count)\r\nContent-Length: \(slice.count)\r\n"
                         + "Connection: keep-alive\r\n\r\n").utf8) + slice
        default:
            return Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n".utf8)
        }
    }
}
#endif
