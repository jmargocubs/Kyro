#if os(tvOS) || KYRO_STANDALONE_TESTS
// Marquee Experimental 4: ported from kyro/ios a0bca123 (iPhone). Keep behavior in step with the iPhone copy.
import Foundation
import Observation
import SQLite3

/// Only labels needed for aggregation. Never stores a station, URL, provider
/// credentials, guide payload, or artwork. A song must name both title and artist
/// in the playback metadata; catalogue artwork enrichment is not evidence.
struct KyroRadioActivityIdentity: Codable, Hashable, Sendable {
    struct Song: Codable, Hashable, Sendable {
        let title: String
        let artist: String

        init?(_ track: KyroRadioTrack?) {
            guard let track, !track.title.isEmpty, let artist = track.artist, !artist.isEmpty else { return nil }
            title = String(track.title.prefix(160))
            self.artist = String(artist.prefix(160))
        }
    }

    let id: String
    let title: String
    let source: String
    let genres: [KyroRadioGenre]
    var song: Song?

    init(station: KyroRadioStation, verifiedTrack: KyroRadioTrack?) {
        id = station.id
        title = String(KyroRadioStationPresentation.cleanName(station.name, collection: station.iptv?.collection).prefix(160))
        source = station.customSourceName ?? station.iptv?.collection.title ?? "Internet Radio"
        genres = KyroRadioGenre.genres(for: station).sorted { $0.rawValue < $1.rawValue }
        song = Song(verifiedTrack)
    }
}

struct KyroRadioActivitySample: Sendable {
    let identity: KyroRadioActivityIdentity
    let end: Date
    let seconds: Double
}

/// Call at playback/metadata boundaries and at coarse checkpoints while audio
/// advances. Uptime measures duration; civil time only places it on the calendar.
struct KyroRadioActivityMeter {
    private var active: (identity: KyroRadioActivityIdentity, uptime: Double)?

    mutating func boundary(_ next: KyroRadioActivityIdentity?, uptime: Double, date: Date,
                           checkpoint: Bool = false) -> KyroRadioActivitySample? {
        let previous = active
        if checkpoint == false, previous?.identity == next { return nil }
        let boundary = max(previous?.uptime ?? uptime, uptime)
        active = next.map { ($0, boundary) }
        guard let previous else { return nil }
        let seconds = boundary - previous.uptime
        // A suspended process or missed checkpoint is not evidence of listening.
        guard seconds.isFinite, seconds > 0, seconds <= 35 else { return nil }
        return .init(identity: previous.identity, end: date, seconds: seconds)
    }

    mutating func reset() { active = nil }
}

struct KyroRadioActivityTotals: Codable, Sendable {
    struct Amount: Codable, Sendable {
        var title: String
        var subtitle: String? = nil
        var seconds = 0.0
    }
    struct Day: Codable, Sendable {
        var seconds = 0.0
        var verifiedSeconds = 0.0
        var stations: [String: Amount] = [:]
        var genres: [String: Amount] = [:]
        var sources: [String: Amount] = [:]
        var artists: [String: Amount] = [:]
        var songs: [String: Amount] = [:]

        mutating func add(_ identity: KyroRadioActivityIdentity, seconds value: Double) {
            seconds += value
            Self.add(identity.id, title: identity.title, subtitle: identity.source, value, to: &stations, cap: 96)
            Self.add(identity.source, title: identity.source, value, to: &sources)
            // A station can carry several real tags. Each gets the time heard
            // on that station; genre totals therefore need not sum to 100%.
            for genre in identity.genres {
                Self.add(genre.rawValue, title: genre.title, value, to: &genres)
            }
            if let song = identity.song {
                verifiedSeconds += value
                let artist = KyroRadioArtworkMatcher.normalize(song.artist)
                let title = KyroRadioArtworkMatcher.normalize(song.title)
                Self.add(artist, title: song.artist, value, to: &artists, cap: 192)
                Self.add(artist + "|" + title, title: song.title, subtitle: song.artist, value, to: &songs, cap: 256)
            }
        }

        private static func add(_ key: String, title: String, subtitle: String? = nil, _ seconds: Double,
                                to amounts: inout [String: Amount], cap: Int = 32) {
            guard amounts[key] != nil || amounts.count < cap else { return }
            amounts[key, default: .init(title: title, subtitle: subtitle)].seconds += seconds
        }
    }

    // Keep all daily totals for the retained window. Per-day row caps and a
    // shorter song-detail window bound even an unusually busy library.
    static let retainedDays = 1_095
    static let detailDays = 366
    var days: [Int: Day] = [:]

    @discardableResult
    mutating func add(_ samples: [KyroRadioActivitySample], now: Date, calendar: Calendar) -> Set<Int> {
        var changed = Set<Int>()
        for sample in samples {
            for (day, share) in PodcastActivityDay.portions(ending: sample.end, elapsed: sample.seconds, calendar: calendar) {
                days[day, default: Day()].add(sample.identity, seconds: sample.seconds * share)
                changed.insert(day)
            }
        }
        let start = calendar.startOfDay(for: now)
        let floor = calendar.date(byAdding: .day, value: 1 - Self.retainedDays, to: start) ?? start
        let detailFloor = calendar.date(byAdding: .day, value: 1 - Self.detailDays, to: start) ?? start
        let minimum = PodcastActivityDay.key(floor, calendar: calendar)
        let detailMinimum = PodcastActivityDay.key(detailFloor, calendar: calendar)
        for day in Array(days.keys) {
            if day < minimum {
                days[day] = nil
                changed.insert(day)
            } else if day < detailMinimum, (days[day]?.verifiedSeconds ?? 0) > 0 {
                days[day]?.artists = [:]
                days[day]?.songs = [:]
                days[day]?.verifiedSeconds = 0
                changed.insert(day)
            }
        }
        return changed
    }
}

struct KyroRadioActivityReport: Sendable {
    struct Rank: Identifiable, Sendable {
        let id: String
        let title: String
        let subtitle: String?
        let seconds: Double
    }

    let calendar: Calendar
    let start: Date
    let end: Date
    let since: Date?
    var daily: [Int: Double] = [:]
    var seconds = 0.0
    var verifiedSeconds = 0.0
    var currentStreak = 0
    var longestStreak = 0
    var stations: [Rank] = []
    var genres: [Rank] = []
    var sources: [Rank] = []
    var artists: [Rank] = []
    var songs: [Rank] = []
    var average: Double { seconds / Double(max(1, (calendar.dateComponents([.day], from: start, to: end).day ?? 0) + 1)) }

    init(_ totals: KyroRadioActivityTotals, period: PodcastActivityPeriod, now: Date, calendar: Calendar) {
        self.calendar = calendar
        end = calendar.startOfDay(for: now)
        let last = PodcastActivityDay.key(end, calendar: calendar)
        let retained = calendar.date(byAdding: .day, value: 1 - KyroRadioActivityTotals.retainedDays, to: end) ?? end
        let floor = PodcastActivityDay.key(retained, calendar: calendar)
        let days = totals.days.keys.filter { $0 >= floor && $0 <= last && (totals.days[$0]?.seconds ?? 0) > 0 }.sorted()
        since = days.first.flatMap { PodcastActivityDay.date($0, calendar: calendar) }
        start = period.start(now: now, since: since ?? now, calendar: calendar)
        let first = PodcastActivityDay.key(start, calendar: calendar)
        let detailStart = calendar.date(byAdding: .day, value: 1 - KyroRadioActivityTotals.detailDays, to: end) ?? end
        let detailFloor = PodcastActivityDay.key(detailStart, calendar: calendar)
        let daysInPeriod = days.filter { $0 >= first }.compactMap { key -> KyroRadioActivityTotals.Day? in
            guard var day = totals.days[key] else { return nil }
            daily[key] = day.seconds
            seconds += day.seconds
            if key < detailFloor { day.artists = [:]; day.songs = [:]; day.verifiedSeconds = 0 }
            verifiedSeconds += day.verifiedSeconds
            return day
        }
        stations = Self.rank(daysInPeriod, \.stations)
        genres = Self.rank(daysInPeriod, \.genres)
        sources = Self.rank(daysInPeriod, \.sources)
        artists = Self.rank(daysInPeriod, \.artists)
        songs = Self.rank(daysInPeriod, \.songs)

        var previous: Date?
        var run = 0
        for day in days.compactMap({ PodcastActivityDay.date($0, calendar: calendar) }) {
            run = previous.flatMap { calendar.date(byAdding: .day, value: 1, to: $0) } == day ? run + 1 : 1
            longestStreak = max(longestStreak, run)
            previous = day
        }
        if previous == end || previous == calendar.date(byAdding: .day, value: -1, to: end) { currentStreak = run }
    }

    private static func rank(_ days: [KyroRadioActivityTotals.Day],
                             _ key: KeyPath<KyroRadioActivityTotals.Day, [String: KyroRadioActivityTotals.Amount]>) -> [Rank] {
        var combined: [String: KyroRadioActivityTotals.Amount] = [:]
        for day in days {
            for (id, row) in day[keyPath: key] {
                let elapsed = combined[id]?.seconds ?? 0
                combined[id] = .init(title: row.title, subtitle: row.subtitle, seconds: elapsed + row.seconds)
            }
        }
        return combined.map { Rank(id: $0.key, title: $0.value.title, subtitle: $0.value.subtitle, seconds: $0.value.seconds) }
            .sorted { $0.seconds == $1.seconds ? $0.id < $1.id : $0.seconds > $1.seconds }
    }
}

/// Separate from Podcast activity, using the same SQLite and civil day model.
/// Atomic transactions rewrite only touched days, not the entire retained log.
actor KyroRadioActivityStore {
    static let shared = KyroRadioActivityStore(file: KyroRadioStorage.directory("KyroRadioActivity")
        .appendingPathComponent("daily-v1.sqlite"))
    private let file: URL?
    private var totals: KyroRadioActivityTotals?
    private var dirty = Set<Int>()
    private struct DatabaseError: Error {}

    init(file: URL?) { self.file = file }

    func append(_ samples: [KyroRadioActivitySample], now: Date = Date(), calendar: Calendar = PodcastActivityDay.calendar()) throws {
        try load()
        if !samples.isEmpty, let changed = totals?.add(samples, now: now, calendar: calendar) { dirty.formUnion(changed) }
        try save()
    }

    func report(_ period: PodcastActivityPeriod, now: Date = Date(), calendar: Calendar = PodcastActivityDay.calendar()) throws -> KyroRadioActivityReport {
        try load()
        return .init(totals ?? .init(), period: period, now: now, calendar: calendar)
    }

    func reset() throws {
        if let file, FileManager.default.fileExists(atPath: file.path) {
            try withDatabase(file) { db in try execute("DELETE FROM activity", db) }
        }
        totals = .init()
        dirty.removeAll()
    }

    private func load() throws {
        guard totals == nil else { return }
        var restored = KyroRadioActivityTotals()
        if let file, FileManager.default.fileExists(atPath: file.path) {
            try withDatabase(file) { db in
                try statement("SELECT day, payload FROM activity ORDER BY day DESC LIMIT \(KyroRadioActivityTotals.retainedDays)", db) { query in
                    let decoder = JSONDecoder()
                    var status = sqlite3_step(query)
                    while status == SQLITE_ROW {
                        let day = Int(sqlite3_column_int64(query, 0))
                        guard let blob = sqlite3_column_blob(query, 1) else { throw DatabaseError() }
                        let data = Data(bytes: blob, count: Int(sqlite3_column_bytes(query, 1)))
                        restored.days[day] = try decoder.decode(KyroRadioActivityTotals.Day.self, from: data)
                        status = sqlite3_step(query)
                    }
                    guard status == SQLITE_DONE else { throw DatabaseError() }
                }
            }
        }
        totals = restored
    }

    private func save() throws {
        guard !dirty.isEmpty, let file, let totals else { return }
        try withDatabase(file) { db in
            try execute("BEGIN IMMEDIATE", db)
            do {
                let encoder = JSONEncoder()
                for day in dirty {
                    if let row = totals.days[day] {
                        let payload = try encoder.encode(row)
                        try statement("INSERT OR REPLACE INTO activity(day,payload) VALUES (?,?)", db) { query in
                            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                            guard sqlite3_bind_int64(query, 1, Int64(day)) == SQLITE_OK,
                                  payload.withUnsafeBytes({ sqlite3_bind_blob(query, 2, $0.baseAddress, Int32($0.count), transient) }) == SQLITE_OK,
                                  sqlite3_step(query) == SQLITE_DONE else { throw DatabaseError() }
                        }
                    } else {
                        try execute("DELETE FROM activity WHERE day=\(day)", db)
                    }
                }
                try execute("COMMIT", db)
            } catch {
                try? execute("ROLLBACK", db)
                throw error
            }
        }
        dirty.removeAll()
    }

    private func withDatabase<T>(_ file: URL, _ body: (OpaquePointer) throws -> T) throws -> T {
        var directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        var connection: OpaquePointer?
        let status = sqlite3_open_v2(file.path, &connection, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil)
        defer { sqlite3_close(connection) }
        guard status == SQLITE_OK, let connection else { throw DatabaseError() }
        sqlite3_busy_timeout(connection, 1_000)
        try execute("PRAGMA secure_delete=ON", connection)
        try execute("CREATE TABLE IF NOT EXISTS activity (day INTEGER PRIMARY KEY, payload BLOB NOT NULL)", connection)
        return try body(connection)
    }

    private func execute(_ sql: String, _ db: OpaquePointer) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw DatabaseError() }
    }

    private func statement(_ sql: String, _ db: OpaquePointer, _ body: (OpaquePointer) throws -> Void) throws {
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK, let query else { throw DatabaseError() }
        try body(query)
    }
}

/// Serializes batches and reset. Playback never awaits storage; layout pages
/// only observe committed batches, not individual playback or metadata events.
@MainActor @Observable
final class KyroRadioActivityRecorder {
    enum Transport { case radio, liveTV }
    static let shared = KyroRadioActivityRecorder(store: .shared)
    private(set) var revision = 0
    private(set) var resetRevision = 0
    private(set) var persistenceFailed = false
    @ObservationIgnored private let store: KyroRadioActivityStore
    @ObservationIgnored private var meter = KyroRadioActivityMeter()
    @ObservationIgnored private var activeTransport: Transport?
    @ObservationIgnored private var activeIdentity: KyroRadioActivityIdentity?
    @ObservationIgnored private var pending: [KyroRadioActivitySample] = []
    @ObservationIgnored private var writer: Task<Void, Never>?

    init(store: KyroRadioActivityStore) { self.store = store }

    func update(_ identity: KyroRadioActivityIdentity?, uptime: Double, date: Date = Date(), checkpoint: Bool = false,
                transport: Transport = .radio) {
        // A late stop or checkpoint from the former player must not close
        // or replace the other player's listening interval.
        if identity == nil || checkpoint {
            guard activeTransport == transport else { return }
        }
        activeTransport = identity == nil ? nil : transport
        activeIdentity = identity
        if let sample = meter.boundary(identity, uptime: uptime, date: date, checkpoint: checkpoint) {
            pending.append(sample)
        }
        if checkpoint || identity == nil || pending.count >= 32 { flush() }
    }

    func flush() {
        guard !pending.isEmpty else { return }
        let batch = pending
        pending.removeAll(keepingCapacity: true)
        let prior = writer
        writer = Task { [weak self, store] in
            await prior?.value
            do {
                try await store.append(batch)
                self?.persistenceFailed = false
            } catch { self?.persistenceFailed = true }
            self?.revision &+= 1
        }
    }

    func report(_ period: PodcastActivityPeriod) async throws -> KyroRadioActivityReport {
        await writer?.value
        return try await store.report(period)
    }

    func reset(restart identity: KyroRadioActivityIdentity?, uptime: Double) async -> Bool {
        meter.reset()
        _ = meter.boundary(activeTransport == .liveTV ? activeIdentity : identity, uptime: uptime, date: Date())
        pending.removeAll()
        let prior = writer
        let reset = Task { [store] in
            await prior?.value
            try await store.reset()
        }
        writer = Task { [weak self] in
            do {
                try await reset.value
                self?.persistenceFailed = false
                self?.revision &+= 1
                self?.resetRevision &+= 1
            } catch { self?.persistenceFailed = true }
        }
        return (try? await reset.value) != nil
    }
}
#endif
