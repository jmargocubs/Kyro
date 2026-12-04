import Foundation

// Build 165: IPTV catch-up (archive) capability, kept separate from playback so every rule here is
// a pure function the host checks can run without an engine, a network or the provider account.
//
// Two facts are tracked separately and never merged:
// - advertised: what the provider's catalog says (`tv_archive`, M3U `catchup*` attributes);
// - verified: an archive request for this provider actually reached playing video on this device.
// Advertised support is enough to offer catch-up; verified support only changes the wording in
// diagnostics, because the only way to verify is to try once the viewer asks for it.

/// Where a channel's archive capability came from.
enum LiveTVArchiveSource: String, Codable, Hashable, Sendable {
    case xtream
    case m3u
}

/// A channel's advertised archive capability. `days` is the provider's retention window; nil means
/// the provider flagged an archive without saying how far back it reaches.
struct LiveTVArchiveSupport: Codable, Hashable, Sendable {
    /// Retention longer than this is treated as this. Real panels advertise 1 to 14 days; a larger
    /// number is almost always a placeholder and must not widen what the timeline offers.
    static let maximumDays = 30

    let source: LiveTVArchiveSource
    let days: Int?
    /// M3U only: the playlist's `catchup` mode (`default`, `append`, `shift`, `flussonic`, `xc`, ...),
    /// lowercased. Nil for Xtream and for an M3U channel that only gave a retention.
    var m3uMode: String? = nil
    /// M3U only: the `catchup-source` template. It can carry the account's credentials, so it is
    /// stored only in the protected channel catalog and never logged or shown.
    var m3uTemplate: String? = nil

    /// Kyro builds archive requests only for Xtream panels in Build 165. M3U templates vary by
    /// provider and cannot be validated without one, so M3U catch-up stays advertised-only.
    var isPlaybackImplemented: Bool { source == .xtream }

    /// The retention window, or nil when unknown or unusable.
    var retention: TimeInterval? {
        guard let days, days > 0 else { return nil }
        return TimeInterval(min(days, Self.maximumDays)) * 24 * 60 * 60
    }

    /// Xtream: `tv_archive` is 1 and `tv_archive_duration` is the retention in days. Any other
    /// `tv_archive` value means no archive.
    static func xtream(archive: Int?, durationDays: Int?) -> Self? {
        guard archive == 1 else { return nil }
        let days = durationDays.flatMap { $0 > 0 ? min($0, maximumDays) : nil }
        return Self(source: .xtream, days: days)
    }

    /// M3U: the entry's own attributes win over the `#EXTM3U` header's playlist-wide defaults.
    /// Retention comes from `catchup-days`, then `tvg-rec`, then `timeshift` (all in days).
    static func m3u(attributes: [String: String], header: [String: String]) -> Self? {
        func value(_ key: String) -> String? {
            for source in [attributes, header] {
                if let raw = source[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty { return raw }
            }
            return nil
        }
        let mode = value("catchup").map { $0.lowercased() }
        let days = ["catchup-days", "tvg-rec", "timeshift"].lazy
            .compactMap { value($0).flatMap { Int($0) } }
            .first { $0 > 0 }
            .map { min($0, maximumDays) }
        // `catchup="disabled"` (or "none", "0") turns it off even when a retention is present.
        if let mode, ["disabled", "none", "0", "false", "off"].contains(mode) { return nil }
        guard mode != nil || days != nil else { return nil }
        let template = value("catchup-source")
        return Self(source: .m3u, days: days, m3uMode: mode, m3uTemplate: template)
    }
}

/// An integer that Xtream panels send as a number, a numeric string, or a boolean.
struct XtreamFlexibleInt: Decodable, Sendable {
    let value: Int?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let number = try? container.decode(Int.self) { value = number }
        else if let number = try? container.decode(Double.self), number.isFinite { value = Int(number) }
        else if let bool = try? container.decode(Bool.self) { value = bool ? 1 : 0 }
        else if let string = try? container.decode(String.self) {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            value = Int(trimmed) ?? Double(trimmed).flatMap { $0.isFinite ? Int($0) : nil }
        } else { value = nil }
    }
}

// MARK: Panel clock

/// The Xtream panel's own clock. Xtream timeshift URLs take the programme start as the panel's
/// local wall-clock time, so a UTC guide time has to be converted with the panel's zone, including
/// its daylight-saving rules, not the phone's.
///
/// `server_info` gives two independent statements: the zone's name (`timezone`) and the panel's
/// current local time next to the matching Unix time (`time_now`, `timestamp_now`). Their
/// difference is the offset the panel actually uses right now. A named zone that agrees with it is
/// used (it knows DST); a missing or contradicting name falls back to the observed fixed offset;
/// with neither, catch-up is not offered.
struct LiveTVPanelClock: Codable, Equatable, Sendable {
    var timeZoneIdentifier: String?
    /// Panel local time minus UTC at `observedAt`, rounded to the nearest 15 minutes.
    var observedOffsetSeconds: Int?
    var observedAt: Date?
    /// Panel Unix time minus the phone's clock when the account response arrived.
    var deviceSkewSeconds: Int?

    init(timeZoneIdentifier: String? = nil, observedOffsetSeconds: Int? = nil, observedAt: Date? = nil,
         deviceSkewSeconds: Int? = nil) {
        self.timeZoneIdentifier = timeZoneIdentifier
        self.observedOffsetSeconds = observedOffsetSeconds
        self.observedAt = observedAt
        self.deviceSkewSeconds = deviceSkewSeconds
    }

    /// Reads `server_info`. `received` is the phone's clock when the response arrived.
    init(serverInfo: XtreamAccountResponse.ServerInfo?, received: Date) {
        let name = serverInfo?.timezone?.trimmingCharacters(in: .whitespacesAndNewlines)
        timeZoneIdentifier = name.flatMap { $0.isEmpty ? nil : $0 }
        if let stamp = serverInfo?.timestampNow, stamp > 0 {
            let panelNow = Date(timeIntervalSince1970: TimeInterval(stamp))
            deviceSkewSeconds = Int(panelNow.timeIntervalSince(received).rounded())
            observedAt = panelNow
            if let local = serverInfo?.timeNow.flatMap(Self.parsePanelLocal) {
                let raw = local.timeIntervalSince1970 - TimeInterval(stamp)
                let quarter = (raw / 900).rounded() * 900
                // Real UTC offsets lie within -12 h ... +14 h.
                observedOffsetSeconds = abs(quarter) <= 14 * 3600 ? Int(quarter) : nil
            }
        }
    }

    /// The named zone, when the system knows it.
    var namedTimeZone: TimeZone? { timeZoneIdentifier.flatMap(TimeZone.init(identifier:)) }

    /// Whether the name and the observed offset agree at the time they were observed. Nil when
    /// either is missing.
    var isNamedZoneConsistent: Bool? {
        guard let zone = namedTimeZone, let offset = observedOffsetSeconds, let observedAt else { return nil }
        return zone.secondsFromGMT(for: observedAt) == offset
    }

    enum Resolution: String, Equatable, Sendable {
        case namedZone
        case observedOffset
        case unknown
    }

    var resolution: Resolution {
        if namedTimeZone != nil, isNamedZoneConsistent != false { return .namedZone }
        if observedOffsetSeconds != nil { return .observedOffset }
        return .unknown
    }

    /// The zone archive URLs are built in, or nil when catch-up must not be offered.
    var resolvedTimeZone: TimeZone? {
        switch resolution {
        case .namedZone: namedTimeZone
        case .observedOffset: observedOffsetSeconds.flatMap(TimeZone.init(secondsFromGMT:))
        case .unknown: nil
        }
    }

    /// `2026-12-02 13:44:00` as the panel writes `time_now`, read as if it were UTC so the
    /// difference from `timestamp_now` is the offset.
    static func parsePanelLocal(_ text: String) -> Date? {
        let digits = text.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard digits.count >= 5 else { return nil }
        var components = DateComponents()
        components.year = digits[0]; components.month = digits[1]; components.day = digits[2]
        components.hour = digits[3]; components.minute = digits[4]
        components.second = digits.count > 5 ? digits[5] : 0
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let date = calendar.date(from: components),
              calendar.component(.month, from: date) == digits[1] else { return nil }
        return date
    }
}

// MARK: Availability

/// Whether a programme can be watched from the archive, and if not, why. The reason is shown, so
/// a viewer knows the difference between "too old" and "this channel has no archive".
enum LiveTVCatchupAvailability: Equatable, Sendable {
    case playable
    case notStarted
    case noArchive
    case outsideRetention
    case providerTimeUnknown
    case notSupportedForSource
    case providerSaysUnavailable

    var isPlayable: Bool { self == .playable }

    var reason: String? {
        switch self {
        case .playable, .notStarted: nil
        case .noArchive: "This channel has no catch-up"
        case .outsideRetention: "Older than the provider keeps"
        case .providerTimeUnknown: "Provider time zone unknown"
        case .notSupportedForSource: "Catch-up for this playlist type isn't supported yet"
        case .providerSaysUnavailable: "Not in the provider's archive"
        }
    }

    /// A programme at least `minimumElapsed` old (so the archive has something), that started inside
    /// the retention window less a safety margin (an edge programme can already be rotating out),
    /// on a channel whose archive Kyro can request, with a known panel zone. `hasArchive` is the
    /// panel's own per-programme flag when it sent one; false wins over everything else.
    static func evaluate(start: Date, end: Date, now: Date, support: LiveTVArchiveSupport?,
                         panelZoneKnown: Bool, hasArchive: Bool? = nil,
                         retentionMargin: TimeInterval = 15 * 60,
                         minimumElapsed: TimeInterval = 60) -> Self {
        guard now.timeIntervalSince(start) >= minimumElapsed, end > start else { return .notStarted }
        guard let support else { return .noArchive }
        guard support.isPlaybackImplemented else { return .notSupportedForSource }
        if hasArchive == false { return .providerSaysUnavailable }
        guard let retention = support.retention else { return .outsideRetention }
        guard start >= now.addingTimeInterval(-(retention - retentionMargin)) else { return .outsideRetention }
        guard panelZoneKnown else { return .providerTimeUnknown }
        return .playable
    }
}

// MARK: Requests

/// What the viewer asked to watch from the archive.
struct LiveTVArchiveRequest: Equatable, Hashable, Sendable {
    enum Kind: String, Equatable, Hashable, Sendable {
        /// A programme that has finished.
        case catchup
        /// The programme on now, from its start.
        case startOver
    }

    let kind: Kind
    let channelID: String
    let streamID: Int
    let programmeID: String
    let programmeTitle: String
    let programmeStart: Date
    let programmeEnd: Date
    /// Seconds after the programme start where this request begins. Xtream addresses archives to
    /// the minute, so this is always a whole number of minutes.
    let startOffset: TimeInterval

    init(kind: Kind, channelID: String, streamID: Int, programmeID: String, programmeTitle: String,
         programmeStart: Date, programmeEnd: Date, startOffset: TimeInterval = 0) {
        self.kind = kind
        self.channelID = channelID
        self.streamID = streamID
        self.programmeID = programmeID
        self.programmeTitle = programmeTitle
        self.programmeStart = programmeStart
        self.programmeEnd = programmeEnd
        self.startOffset = max(0, (startOffset / 60).rounded(.down) * 60)
    }

    /// The wall-clock instant the request starts at: the programme start, floored to the minute
    /// (the URL cannot say seconds), plus the whole-minute offset.
    var requestStart: Date {
        let floored = (programmeStart.timeIntervalSince1970 / 60).rounded(.down) * 60
        return Date(timeIntervalSince1970: floored + startOffset)
    }

    /// Whole minutes requested: through the programme's end, rounded up. Start Over asks for the
    /// whole programme as well; the archive simply ends at the live edge until the programme does.
    var durationMinutes: Int {
        max(1, Int((programmeEnd.timeIntervalSince(requestStart) / 60).rounded(.up)))
    }

    /// The same programme from another point, for a seek outside what the engine holds.
    func shifted(toProgrammeOffset offset: TimeInterval) -> Self {
        let limit = max(0, programmeEnd.timeIntervalSince(programmeStart) - 60)
        return Self(kind: kind, channelID: channelID, streamID: streamID, programmeID: programmeID,
                    programmeTitle: programmeTitle, programmeStart: programmeStart, programmeEnd: programmeEnd,
                    startOffset: min(max(0, offset), limit))
    }

    /// Engine position (seconds since the request started) to programme position.
    func programmeOffset(enginePosition: TimeInterval) -> TimeInterval {
        requestStart.timeIntervalSince(programmeStart) + max(0, enginePosition)
    }

    /// Programme position to the engine position inside this request, or nil when it lies before
    /// the request's start (which needs a new request).
    func enginePosition(forProgrammeOffset offset: TimeInterval) -> TimeInterval? {
        let position = offset - requestStart.timeIntervalSince(programmeStart)
        return position >= 0 ? position : nil
    }
}

/// The URL shapes Xtream Codes panels serve archives on. Both take the same values; panels that
/// answer one usually answer the other, but some forks only route one of them. Kyro tries the
/// path form first and remembers per provider which one played.
enum XtreamArchiveURLFormat: String, Codable, CaseIterable, Sendable {
    /// `/timeshift/{user}/{pass}/{minutes}/{YYYY-MM-DD:HH-MM}/{stream_id}.ts`
    case path
    /// `/streaming/timeshift.php?username=&password=&stream=&start=&duration=`
    case php
}

enum XtreamArchiveURLBuilder {
    /// `YYYY-MM-DD:HH-MM` in the panel's zone.
    static func startText(_ date: Date, in zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return String(format: "%04d-%02d-%02d:%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0)
    }

    static func url(server: String, username: String, password: String, request: LiveTVArchiveRequest,
                    zone: TimeZone, format: XtreamArchiveURLFormat) throws -> URL {
        guard var components = URLComponents(string: server.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
              components.host != nil, request.streamID > 0, !username.isEmpty else {
            throw LiveTVError.invalidConfiguration
        }
        let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        guard let user = username.addingPercentEncoding(withAllowedCharacters: unreserved),
              let secret = password.addingPercentEncoding(withAllowedCharacters: unreserved) else {
            throw LiveTVError.invalidConfiguration
        }
        let basePath = components.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let start = startText(request.requestStart, in: zone)
        let minutes = String(request.durationMinutes)
        components.fragment = nil
        switch format {
        case .path:
            let segments = [basePath, "timeshift", user, secret, minutes, start, "\(request.streamID).ts"]
                .filter { !$0.isEmpty }
            components.percentEncodedPath = "/" + segments.joined(separator: "/")
            components.query = nil
        case .php:
            components.percentEncodedPath = "/" + [basePath, "streaming", "timeshift.php"].filter { !$0.isEmpty }
                .joined(separator: "/")
            // ':' is legal in a query; keep the panel's literal form.
            components.percentEncodedQuery = "username=\(user)&password=\(secret)&stream=\(request.streamID)"
                + "&start=\(start)&duration=\(minutes)"
        }
        guard let url = components.url else { throw LiveTVError.invalidConfiguration }
        return url
    }
}

// MARK: Verification

/// What this device has seen an archive request do for one provider. Small, credential-free and
/// persisted in UserDefaults: format names, counts and dates only.
struct LiveTVArchiveVerification: Codable, Equatable, Sendable {
    var verifiedFormat: XtreamArchiveURLFormat?
    var lastVerifiedAt: Date?
    var successCount = 0
    var failureCount = 0
    var lastFailureAt: Date?
    /// Formats that failed since the last success, so a fallback is tried at most once each.
    var failedFormats: [XtreamArchiveURLFormat] = []

    var isVerified: Bool { verifiedFormat != nil }

    /// The format to request next, or nil when every format has failed since the last success.
    var nextFormat: XtreamArchiveURLFormat? {
        if let verifiedFormat, !failedFormats.contains(verifiedFormat) { return verifiedFormat }
        return XtreamArchiveURLFormat.allCases.first { !failedFormats.contains($0) }
    }

    mutating func recordSuccess(_ format: XtreamArchiveURLFormat, at date: Date) {
        verifiedFormat = format
        lastVerifiedAt = date
        successCount += 1
        failedFormats = []
    }

    mutating func recordFailure(_ format: XtreamArchiveURLFormat, at date: Date) {
        failureCount += 1
        lastFailureAt = date
        if !failedFormats.contains(format) { failedFormats.append(format) }
    }

    /// A failed round stops blocking requests after a while; the provider may have been down.
    mutating func expireFailures(now: Date, after interval: TimeInterval = 30 * 60) {
        if let lastFailureAt, now.timeIntervalSince(lastFailureAt) > interval { failedFormats = [] }
    }
}

/// Build 166: what one `get_simple_data_table` answer says about the provider's archive, as counts
/// and hours only (no titles, names or URLs). It is what a device run needs to tell "the panel
/// flags only some programmes" from "the window is shorter than advertised" from "the panel's
/// listing clock disagrees with its account clock". Nothing here changes what is offered: the
/// timeline still follows the per-programme flag and the advertised retention.
struct LiveTVArchiveListingStats: Equatable, Sendable {
    var total = 0
    var past = 0
    /// Finished programmes the panel flagged `has_archive` 1, 0, or did not flag.
    var pastFlagged = 0
    var pastUnflagged = 0
    var pastUnknown = 0
    /// Finished programmes inside the advertised retention (less the 15-minute edge margin).
    var pastInsideRetention = 0
    var upcoming = 0
    /// Age of the oldest flagged programme's start, in whole hours.
    var oldestFlaggedHours: Int?
    /// Age of the oldest listed programme's start, in whole hours.
    var oldestListedHours: Int?
    /// Panel-local minus UTC as the listings' own `start` strings show it.
    var listingOffsetSeconds: Int?
    /// The account clock's offset at `now`; nil when the panel zone is unknown.
    var clockOffsetSeconds: Int?

    /// True or false when both offsets are known; nil otherwise. A false here means the panel's
    /// listings and its account clock disagree, which is reported, never corrected silently.
    var offsetsAgree: Bool? {
        guard let listingOffsetSeconds, let clockOffsetSeconds else { return nil }
        return listingOffsetSeconds == clockOffsetSeconds
    }

    static func make(_ listings: [XtreamArchiveListing], support: LiveTVArchiveSupport?, zone: TimeZone?,
                     now: Date, retentionMargin: TimeInterval = 15 * 60) -> Self {
        var stats = Self()
        stats.total = listings.count
        let cutoff = support?.retention.map { now.addingTimeInterval(-($0 - retentionMargin)) }
        for listing in listings {
            let program = listing.program
            guard program.end <= now else {
                if program.start > now { stats.upcoming += 1 }
                continue
            }
            stats.past += 1
            let hours = Int(now.timeIntervalSince(program.start) / 3600)
            stats.oldestListedHours = max(stats.oldestListedHours ?? 0, hours)
            switch listing.hasArchive {
            case true?:
                stats.pastFlagged += 1
                stats.oldestFlaggedHours = max(stats.oldestFlaggedHours ?? 0, hours)
            case false?: stats.pastUnflagged += 1
            case nil: stats.pastUnknown += 1
            }
            if let cutoff, program.start >= cutoff { stats.pastInsideRetention += 1 }
        }
        stats.listingOffsetSeconds = XtreamArchiveListings.consensusOffset(listings)
        stats.clockOffsetSeconds = zone?.secondsFromGMT(for: now)
        return stats
    }

    /// `total=51 past=40 flagged=10 unflagged=30 unknown=0 in_window=38 upcoming=11 oldest_flag_h=9
    /// oldest_h=47 offsets_agree=true`: the journal line's detail.
    var journalDetail: String {
        "total=\(total) past=\(past) flagged=\(pastFlagged) unflagged=\(pastUnflagged) unknown=\(pastUnknown)"
            + " in_window=\(pastInsideRetention) upcoming=\(upcoming)"
            + " oldest_flag_h=\(oldestFlaggedHours.map(String.init) ?? "none")"
            + " oldest_h=\(oldestListedHours.map(String.init) ?? "none")"
            + " offsets_agree=\(offsetsAgree.map { String($0) } ?? "unknown")"
    }
}

/// Counts for diagnostics. No channel names or URLs.
struct LiveTVArchiveSummary: Equatable, Sendable {
    var channelCount = 0
    var xtreamCount = 0
    var m3uCount = 0
    /// Retention in days to channel count; 0 collects channels without a stated retention.
    var byDays: [Int: Int] = [:]
    var m3uModes: [String: Int] = [:]

    var daysDescription: String {
        guard !byDays.isEmpty else { return "none" }
        return byDays.keys.sorted().map { "\($0 == 0 ? "?" : String($0)) d: \(byDays[$0] ?? 0)" }
            .joined(separator: ", ")
    }
}
