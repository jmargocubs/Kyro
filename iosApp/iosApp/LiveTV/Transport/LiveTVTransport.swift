import Foundation

/// How a live stream's bytes reach the player.
enum LiveTVTransport: String, Equatable, Sendable {
    /// The player requests the provider's address itself.
    case direct
    /// The player reads it through `LiveTVStreamRelay`, which may cross plain HTTP.
    case relayed

    var other: Self { self == .direct ? .relayed : .direct }
}

/// Which transport a channel starts on, and whether a failed start earns the other one. Pure, so the
/// rules are unit-tested without a provider.
enum LiveTVTransportPolicy {
    /// A plain HTTP address outside the local network, which ATS refuses inside the player.
    static func requiresRelay(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "http" && !isLocal(url.host ?? "")
    }

    static func isLocal(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host.isEmpty { return false }
        if host == "localhost" || host == "::1" || host.hasSuffix(".local") { return true }
        let octets = host.split(separator: ".").compactMap { Int($0) }
        if octets.count == 4, host.allSatisfy({ $0.isNumber || $0 == "." }) {
            switch (octets[0], octets[1]) {
            case (127, _), (10, _), (192, 168), (169, 254), (172, 16...31): return true
            default: return false
            }
        }
        return !host.contains(".") && !host.contains(":")
    }

    /// A playlist's relative segment addresses cannot resolve through a relay path.
    static func canRelay(_ route: LiveTVStreamRoute) -> Bool { route != .hls }

    static func initial(url: URL, route: LiveTVStreamRoute, knownDirect: Bool, providerUsesCleartext: Bool) -> LiveTVTransport {
        guard canRelay(route) else { return .direct }
        if requiresRelay(url) { return .relayed }
        return providerUsesCleartext && !knownDirect ? .relayed : .direct
    }

    /// Only a start that ended without an answer from the provider. A 403, 404 or 509 is the
    /// provider's decision, and asking again another way would only spend another connection.
    static func earnsOtherTransport(after failure: LiveTVPlaybackFailure, detail: String?) -> Bool {
        guard failure == .network else { return false }
        return !(detail?.hasPrefix("sourceRefused") ?? false) && !(detail?.hasPrefix("sourceCertificateRejected") ?? false)
    }
}

/// Chooses the address the engine loads. Nil on platforms that always play direct.
@MainActor
protocol LiveTVTransportRouting: AnyObject {
    /// A viewer's tune or retry: the one alternative is available again.
    func tuneBegan()
    func address(for url: URL, route: LiveTVStreamRoute, channelID: String) async -> URL
    func playbackStarted(channelID: String)
    /// True when the failed start should be repeated over the other transport. At most once per tune.
    func takesOtherTransport(after failure: LiveTVPlaybackFailure, detail: String?) -> Bool
    /// Whether a connection that dropped before any data is worth abandoning at once.
    var canTakeOtherTransport: Bool { get }
}

/// The engine only reports that a live connection dropped after four silent reconnects, about 15
/// seconds. Its log says so at once. The text is the pinned engine revision's; if it ever changes,
/// playback falls back to the engine's own report.
enum LiveTVConnectionWatch {
    static let droppedBeforeData = Notification.Name("KyroLiveTVConnectionDroppedBeforeData")

    static func isDropBeforeData(_ line: String) -> Bool {
        line.hasPrefix("[AVIOReader] Live source: connection ended") && line.contains("buffered=0KB")
    }

    static func inspect(_ line: String) {
        guard isDropBeforeData(line) else { return }
        NotificationCenter.default.post(name: droppedBeforeData, object: nil)
    }
}

#if os(tvOS)
/// Direct first, then the relay once. A provider seen redirecting to plain HTTP starts new channels
/// on the relay, so only its first such channel pays for finding out.
@MainActor
final class LiveTVTransportRouter: LiveTVTransportRouting {
    private static let cleartextProvidersKey = "liveTV.cleartextProviders.v1"

    private let relay: LiveTVStreamRelay
    private let defaults: UserDefaults
    private var cleartextProviders: Set<String>
    private var directChannels = Set<String>()
    private var forced: LiveTVTransport?
    private var usedOther = false
    private var lastRoute: LiveTVStreamRoute = .transportStream
    private var relayURL: URL?
    private(set) var current: LiveTVTransport = .direct

    init(relay: LiveTVStreamRelay = .shared, defaults: UserDefaults = .standard) {
        self.relay = relay
        self.defaults = defaults
        cleartextProviders = Set(defaults.stringArray(forKey: Self.cleartextProvidersKey) ?? [])
    }

    var canTakeOtherTransport: Bool { !usedOther && LiveTVTransportPolicy.canRelay(lastRoute) }

    func tuneBegan() {
        forced = nil
        usedOther = false
    }

    func address(for url: URL, route: LiveTVStreamRoute, channelID: String) async -> URL {
        if let relayURL {
            relay.release(relayURL)
            self.relayURL = nil
        }
        lastRoute = route
        let provider = String(channelID.prefix(36))
        current = forced ?? LiveTVTransportPolicy.initial(
            url: url, route: route, knownDirect: directChannels.contains(channelID),
            providerUsesCleartext: cleartextProviders.contains(provider))
        KyroLifecycleJournal.record("livetv", "transport", current.rawValue)
        guard current == .relayed else { return url }
        relay.onCleartextHop = { [weak self] in
            Task { @MainActor [weak self] in self?.remember(provider) }
        }
        guard let address = try? await relay.url(for: url) else {
            current = .direct
            return url
        }
        relayURL = address
        return address
    }

    func playbackStarted(channelID: String) {
        if current == .direct { directChannels.insert(channelID) }
    }

    func takesOtherTransport(after failure: LiveTVPlaybackFailure, detail: String?) -> Bool {
        guard canTakeOtherTransport, LiveTVTransportPolicy.earnsOtherTransport(after: failure, detail: detail) else { return false }
        usedOther = true
        forced = current.other
        // A listener that slept with the Apple TV may be dead; the next relayed tune opens a new one.
        if current == .relayed { relay.stop() }
        KyroLifecycleJournal.record("livetv", "transport_fallback", "\(current.rawValue)->\(current.other.rawValue) after=\(detail ?? "none")")
        return true
    }

    private func remember(_ provider: String) {
        guard cleartextProviders.insert(provider).inserted else { return }
        defaults.set(cleartextProviders.sorted(), forKey: Self.cleartextProvidersKey)
        KyroLifecycleJournal.record("livetv", "provider_uses_cleartext_media", "")
    }
}
#endif
