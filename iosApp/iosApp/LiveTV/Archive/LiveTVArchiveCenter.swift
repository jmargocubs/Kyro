import Foundation
import Observation

/// The one owner of catch-up state for the process. Ported from the iPhone app (Builds 165 and 166).
///
/// - Archive listings (`get_simple_data_table`) are fetched only for a channel that advertises an
///   archive, only when its programme panel opens, one request in flight per channel, and cached
///   for 10 minutes (8 channels). A failure is cached for 2 minutes so a broken panel is not
///   hammered by reopening the panel.
/// - Verification records whether an archive request reached playing video, per provider and URL
///   format. It holds names, counts and dates only, never URLs.
@MainActor
@Observable
final class LiveTVArchiveCenter {
    struct ListingResult: Equatable, Sendable {
        let listings: [XtreamArchiveListing]
        let fetchedAt: Date
        let failed: Bool
    }

    private(set) var verification: [UUID: LiveTVArchiveVerification] = [:]
    /// Panel-local minus UTC as the listings' own `start` strings show it, per provider.
    private(set) var listingOffsets: [UUID: Int] = [:]
    /// Build 166: the last listing answer's counts, per provider, for diagnostics.
    private(set) var listingStats: [UUID: LiveTVArchiveListingStats] = [:]

    @ObservationIgnored private weak var service: LiveTVService?
    @ObservationIgnored private var listingCache: [String: ListingResult] = [:]
    @ObservationIgnored private var listingOrder: [String] = []
    @ObservationIgnored private var listingFlights: [String: Task<ListingResult, Never>] = [:]
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date

    static let verificationKey = "liveTV.archive.verification.v1"
    static let listingFreshness: TimeInterval = 10 * 60
    static let failedListingFreshness: TimeInterval = 2 * 60

    init(service: LiveTVService, defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.service = service
        self.defaults = defaults
        self.now = now
        if let data = defaults.data(forKey: Self.verificationKey),
           let stored = try? JSONDecoder().decode([String: LiveTVArchiveVerification].self, from: data) {
            verification = Dictionary(uniqueKeysWithValues: stored.compactMap { key, value in
                UUID(uuidString: key).map { ($0, value) }
            })
        }
    }

    // MARK: Capability

    func panelClock(for channel: LiveTVChannel) -> LiveTVPanelClock? {
        providerID(of: channel).flatMap { service?.panelClock(providerID: $0) }
    }

    /// The zone archive URLs use, or nil when catch-up must not be offered.
    func panelZone(for channel: LiveTVChannel) -> TimeZone? {
        panelClock(for: channel)?.resolvedTimeZone
    }

    // MARK: Listings

    func listings(for channel: LiveTVChannel, support: LiveTVArchiveSupport?) async -> ListingResult? {
        guard let support, support.source == .xtream, channel.streamID != nil else { return nil }
        if let cached = listingCache[channel.id] {
            let age = now().timeIntervalSince(cached.fetchedAt)
            if age < (cached.failed ? Self.failedListingFreshness : Self.listingFreshness) { return cached }
        }
        if let flight = listingFlights[channel.id] { return await flight.value }
        let guideID = channel.guideID ?? channel.streamID.map(String.init) ?? channel.id
        let clock = now
        let flight = Task { @MainActor [weak service] () -> ListingResult in
            do {
                guard let service else { throw CancellationError() }
                let data = try await service.fetchArchiveListingData(for: channel)
                let listings = try await Task.detached(priority: .utility) {
                    try XtreamArchiveListings.parse(data, guideID: guideID, now: clock())
                }.value
                return ListingResult(listings: listings, fetchedAt: clock(), failed: false)
            } catch {
                return ListingResult(listings: [], fetchedAt: clock(), failed: true)
            }
        }
        listingFlights[channel.id] = flight
        let result = await flight.value
        listingFlights[channel.id] = nil
        remember(listings: result, for: channel.id)
        if !result.failed, let providerID = providerID(of: channel),
           let offset = XtreamArchiveListings.consensusOffset(result.listings) {
            listingOffsets[providerID] = offset
        }
        // Build 166: counts and hours only, so a device run shows how the panel flags its archive
        // and whether its listing clock agrees with its account clock.
        let stats = LiveTVArchiveListingStats.make(result.listings, support: support,
                                                   zone: panelZone(for: channel), now: now())
        if !result.failed, let providerID = providerID(of: channel) { listingStats[providerID] = stats }
        KyroLifecycleJournal.record("livetv", "archive_listings",
                                    "ok=\(!result.failed) days=\(support.days.map(String.init) ?? "none") \(stats.journalDetail)")
        if stats.offsetsAgree == false {
            KyroLifecycleJournal.record("livetv", "archive_zone_mismatch",
                                        "listing=\(stats.listingOffsetSeconds ?? 0) clock=\(stats.clockOffsetSeconds ?? 0)")
        }
        return result
    }

    // MARK: Requests and verification

    /// The URL for the next attempt at `request`, with the format it used, or nil when the provider
    /// cannot be addressed (no zone, no account, or every format failed recently).
    func address(for request: LiveTVArchiveRequest, channel: LiveTVChannel) -> (url: URL, format: XtreamArchiveURLFormat)? {
        guard let providerID = providerID(of: channel), let zone = panelZone(for: channel) else { return nil }
        var record = verification[providerID] ?? LiveTVArchiveVerification()
        record.expireFailures(now: now())
        if record != (verification[providerID] ?? LiveTVArchiveVerification()) { store(record, for: providerID) }
        guard let format = record.nextFormat,
              let url = service?.archiveURL(for: request, providerID: providerID, zone: zone, format: format) else {
            return nil
        }
        KyroLifecycleJournal.record("livetv", "archive_request",
                                    "kind=\(request.kind.rawValue) format=\(format.rawValue) minutes=\(request.durationMinutes) offset_min=\(Int(request.startOffset / 60)) zone=\(panelClock(for: channel)?.resolution.rawValue ?? "unknown")")
        return (url, format)
    }

    func recordSuccess(format: XtreamArchiveURLFormat, channel: LiveTVChannel) {
        guard let providerID = providerID(of: channel) else { return }
        var record = verification[providerID] ?? LiveTVArchiveVerification()
        record.recordSuccess(format, at: now())
        store(record, for: providerID)
        KyroLifecycleJournal.record("livetv", "archive_verified", "format=\(format.rawValue) successes=\(record.successCount)")
    }

    func recordFailure(format: XtreamArchiveURLFormat, channel: LiveTVChannel) {
        guard let providerID = providerID(of: channel) else { return }
        var record = verification[providerID] ?? LiveTVArchiveVerification()
        record.recordFailure(format, at: now())
        store(record, for: providerID)
        KyroLifecycleJournal.record("livetv", "archive_failed", "format=\(format.rawValue) failures=\(record.failureCount)")
    }

    // MARK: Attempts

    /// The archive request being started or played, and the URL form it used.
    struct Attempt: Equatable {
        let request: LiveTVArchiveRequest
        let format: XtreamArchiveURLFormat
        let channelID: String
        /// Build 166: when the request went out, for the first-frame time in the journal.
        var startedAt: Date? = nil
    }

    @ObservationIgnored private(set) var attempt: Attempt?

    /// The first address for a new request, remembered so its outcome verifies the right format.
    func begin(_ request: LiveTVArchiveRequest, channel: LiveTVChannel) -> URL? {
        guard let address = address(for: request, channel: channel) else { attempt = nil; return nil }
        attempt = Attempt(request: request, format: address.format, channelID: channel.id, startedAt: now())
        return address.url
    }

    /// The request reached moving video: its format is verified for this provider.
    func attemptStarted(_ request: LiveTVArchiveRequest, channel: LiveTVChannel?) {
        guard let attempt, attempt.request == request, let channel, channel.id == attempt.channelID else { return }
        if let startedAt = attempt.startedAt {
            KyroLifecycleJournal.record("livetv", "archive_first_frame",
                                        "kind=\(request.kind.rawValue) ms=\(Int(now().timeIntervalSince(startedAt) * 1000)) age_min=\(Int(now().timeIntervalSince(request.requestStart) / 60))")
        }
        recordSuccess(format: attempt.format, channel: channel)
    }

    /// The request failed before any video. Returns the other URL form once, or nil.
    func attemptFailedBeforeStart(_ request: LiveTVArchiveRequest, channel: LiveTVChannel?) -> URL? {
        guard let current = attempt, current.request == request, let channel, channel.id == current.channelID else {
            return nil
        }
        recordFailure(format: current.format, channel: channel)
        guard let next = address(for: request, channel: channel), next.format != current.format else {
            attempt = nil
            return nil
        }
        attempt = Attempt(request: request, format: next.format, channelID: channel.id, startedAt: now())
        return next.url
    }

    func endAttempt() { attempt = nil }

    // MARK: Private

    private func providerID(of channel: LiveTVChannel) -> UUID? {
        UUID(uuidString: String(channel.id.prefix(36)))
    }

    private func store(_ record: LiveTVArchiveVerification, for providerID: UUID) {
        verification[providerID] = record
        let encoded = Dictionary(uniqueKeysWithValues: verification.map { ($0.key.uuidString, $0.value) })
        if let data = try? JSONEncoder().encode(encoded) { defaults.set(data, forKey: Self.verificationKey) }
    }

    private func remember(listings: ListingResult, for channelID: String) {
        if listingCache.updateValue(listings, forKey: channelID) == nil { listingOrder.append(channelID) }
        if listingOrder.count > 8 { listingCache.removeValue(forKey: listingOrder.removeFirst()) }
    }
}
