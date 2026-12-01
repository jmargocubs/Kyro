#if os(iOS) || KYRO_PODCAST_HOST_TESTS
import Foundation
import SQLite3

/// A media cursor is evidence of playback, not a clock. Both clocks have to
/// advance at a plausible rate; explicit transport boundaries discard the anchor.
struct PodcastActivityMeter {
    struct Sample: Equatable {
        let elapsed: Double
        let media: Double
        let speed: Double
        let silence: Double
    }

    private struct Anchor {
        let uptime: Double
        let position: Double
        let rate: Double
        let base: Double
        let trimming: Bool
    }
    private var anchor: Anchor?
    private var elapsedAfterDiscontinuity = 0.0
    private var lastMeasuredPosition: Double?

    mutating func reset() { anchor = nil }

    mutating func discontinuity() {
        reset()
        elapsedAfterDiscontinuity = 0
        lastMeasuredPosition = nil
    }

    /// An end signal alone (including a seek to duration) is not a completion.
    func reachedEnd(at position: Double) -> Bool {
        guard let lastMeasuredPosition else { return false }
        return elapsedAfterDiscontinuity >= 0.12 && abs(position - lastMeasuredPosition) <= 1.5
    }

    mutating func sample(uptime: Double, position: Double, rate: Double, base: Double,
                         trimming: Bool, advancing: Bool) -> Sample? {
        let previous = anchor
        guard advancing, uptime.isFinite, position.isFinite, rate.isFinite, rate > 0,
              base.isFinite, base > 0 else { reset(); return nil }
        // A queued callback very close to a rate boundary should not replace a
        // useful anchor. Updates with new rates explicitly close the old window.
        if let previous, uptime - previous.uptime < 0.015 { return nil }
        anchor = Anchor(uptime: uptime, position: position, rate: rate, base: base, trimming: trimming)
        guard let previous else { return nil }
        let wall = uptime - previous.uptime
        let media = position - previous.position
        // Media observer callbacks can bunch up. Reject discontinuities or
        // long gaps rather than interpreting a new cursor as listening.
        guard wall <= 3, media > 0, media <= wall * previous.rate + 0.12 else { return nil }
        let elapsed = min(wall, media / previous.rate)
        let consumed = elapsed * previous.rate
        let measuredBase = previous.trimming ? min(previous.base, previous.rate) : previous.rate
        let atBase = consumed / measuredBase
        elapsedAfterDiscontinuity += elapsed
        lastMeasuredPosition = position
        return Sample(elapsed: elapsed, media: consumed,
                      speed: measuredBase > 1 ? consumed - atBase : 0,
                      silence: previous.trimming && previous.rate > previous.base ? max(0, atBase - elapsed) : 0)
    }
}

enum PodcastActivityPeriod: String, CaseIterable, Identifiable, Sendable {
    case today = "Today", week = "Week", month = "Month", year = "Year", all = "All Time"
    var id: Self { self }

    func start(now: Date, since: Date, calendar: Calendar) -> Date {
        let start: Date
        switch self {
        case .today: start = calendar.startOfDay(for: now)
        case .week: start = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? now
        case .month: start = calendar.dateInterval(of: .month, for: now)?.start ?? now
        case .year: start = calendar.dateInterval(of: .year, for: now)?.start ?? now
        case .all: start = since
        }
        return calendar.startOfDay(for: min(now, max(start, since)))
    }
}

enum PodcastActivityDay {
    static func calendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        calendar.firstWeekday = Calendar.current.firstWeekday
        calendar.minimumDaysInFirstWeek = Calendar.current.minimumDaysInFirstWeek
        return calendar
    }

    static func key(_ date: Date, calendar: Calendar) -> Int {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return (parts.year ?? 0) * 10_000 + (parts.month ?? 0) * 100 + (parts.day ?? 0)
    }

    static func date(_ key: Int, calendar: Calendar) -> Date? {
        calendar.date(from: DateComponents(year: key / 10_000, month: key / 100 % 100, day: key % 100))
    }

    /// Allocate a short measured interval to local civil days, including on DST transitions.
    static func portions(ending date: Date, elapsed: Double, calendar: Calendar) -> [(Int, Double)] {
        let start = date.addingTimeInterval(-elapsed)
        let midnight = calendar.startOfDay(for: date)
        let today = key(date, calendar: calendar)
        guard elapsed > 0, start < midnight else { return [(today, 1)] }
        let previous = midnight.timeIntervalSince(start) / elapsed
        let yesterday = key(start, calendar: calendar)
        return [(yesterday, previous), (today, 1 - previous)].filter { $0.1 > 0 }
    }
}

enum PodcastActivitySkip: Sendable { case ad, intro, outro }

/// A completed jump owns only the part of its media range not already saved
/// by a previous jump in this playback. A successful Undo releases that claim.
struct PodcastActivitySkipLedger {
    private var claims: [UUID: [Range<Double>]] = [:]

    mutating func claim(_ id: UUID, from: Double, to: Double) -> Double {
        guard from.isFinite, to.isFinite, to > from, claims[id] == nil else { return 0 }
        var unused = [from..<to]
        for used in claims.values.joined() {
            unused = unused.flatMap { range in
                guard range.overlaps(used) else { return [range] }
                var remainder: [Range<Double>] = []
                if range.lowerBound < used.lowerBound { remainder.append(range.lowerBound..<used.lowerBound) }
                if range.upperBound > used.upperBound { remainder.append(used.upperBound..<range.upperBound) }
                return remainder
            }
        }
        claims[id] = unused
        return unused.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
    }

    mutating func undo(_ id: UUID) { claims.removeValue(forKey: id) }
}

struct PodcastActivityEpisode: Codable, Sendable {
    let id: String
    let title: String
    let showID: String
    let showTitle: String
    let showArtwork: URL?
    let episodeArtwork: URL?

    init(_ entry: PodcastEntry) {
        id = entry.id
        title = entry.episode.title
        showID = entry.episode.showID
        showTitle = entry.showTitle
        showArtwork = entry.showArtwork
        episodeArtwork = entry.artwork
    }
}

struct PodcastActivityAmounts: Equatable, Sendable {
    var elapsed = 0.0
    var media = 0.0
    var speed = 0.0
    var silence = 0.0
    var ad = 0.0
    var intro = 0.0
    var outro = 0.0
    var completions = 0
    var saved: Double { speed + silence + ad + intro + outro }

    init() {}

    init(_ sample: PodcastActivityMeter.Sample, fraction: Double) {
        elapsed = sample.elapsed * fraction
        media = sample.media * fraction
        speed = sample.speed * fraction
        silence = sample.silence * fraction
    }

    init(skip: PodcastActivitySkip, seconds: Double) {
        switch skip {
        case .ad: ad = seconds
        case .intro: intro = seconds
        case .outro: outro = seconds
        }
    }

    mutating func add(_ other: Self) {
        elapsed += other.elapsed
        media += other.media
        speed += other.speed
        silence += other.silence
        ad += other.ad
        intro += other.intro
        outro += other.outro
        completions += other.completions
    }
}

struct PodcastActivityBatch: Sendable {
    struct Key: Hashable, Sendable { let day: Int; let episodeID: String }
    struct Row: Sendable { let episode: PodcastActivityEpisode; var amounts: PodcastActivityAmounts }
    private(set) var rows: [Key: Row] = [:]
    private(set) var firstRecorded: Date?
    var isEmpty: Bool { rows.isEmpty }

    mutating func add(_ amounts: PodcastActivityAmounts, day: Int, episode: PodcastActivityEpisode, recorded: Date? = nil) {
        let key = Key(day: day, episodeID: episode.id)
        rows[key, default: Row(episode: episode, amounts: .init())].amounts.add(amounts)
        if let recorded { firstRecorded = min(firstRecorded ?? recorded, recorded) }
    }

    mutating func merge(_ batch: Self) {
        for (key, row) in batch.rows { add(row.amounts, day: key.day, episode: row.episode) }
        if let recorded = batch.firstRecorded { firstRecorded = min(firstRecorded ?? recorded, recorded) }
    }
}

struct PodcastActivityReport: Sendable {
    struct Rank: Identifiable, Sendable {
        let id: String
        let title: String
        let subtitle: String?
        let artwork: URL?
        var elapsed: Double
    }

    let since: Date
    let start: Date
    let end: Date
    let calendar: Calendar
    var totals = PodcastActivityAmounts()
    var completed = 0
    var shows = 0
    var daily: [Int: Double] = [:]
    var currentStreak = 0
    var longestStreak = 0
    var topShows: [Rank] = []
    var topEpisodes: [Rank] = []
    var dayCount: Int { max(1, (calendar.dateComponents([.day], from: start, to: end).day ?? 0) + 1) }
    var average: Double { totals.elapsed / Double(dayCount) }

    init(batch: PodcastActivityBatch, since: Date, period: PodcastActivityPeriod, now: Date, calendar: Calendar,
         rankedShowIDs: Set<String>? = nil, showRankLimit: Int = 5) {
        self.since = since
        self.calendar = calendar
        start = period.start(now: now, since: since, calendar: calendar)
        end = calendar.startOfDay(for: now)
        let first = PodcastActivityDay.key(start, calendar: calendar)
        let last = PodcastActivityDay.key(end, calendar: calendar)
        var lifetimeDays = Set<Int>()
        var completions = Set<String>()
        var showRanks: [String: Rank] = [:]
        var episodeRanks: [String: Rank] = [:]
        for (key, row) in batch.rows.sorted(by: { $0.key.day > $1.key.day }) where key.day <= last {
            let a = row.amounts
            if a.elapsed > 0 { lifetimeDays.insert(key.day) }
            guard key.day >= first else { continue }
            totals.add(a)
            let episode = row.episode
            if a.completions > 0 { completions.insert(episode.id) }
            guard a.elapsed > 0 else { continue }
            daily[key.day, default: 0] += a.elapsed
            showRanks[episode.showID, default: Rank(id: episode.showID, title: episode.showTitle, subtitle: nil,
                                                   artwork: episode.showArtwork, elapsed: 0)].elapsed += a.elapsed
            episodeRanks[episode.id, default: Rank(id: episode.id, title: episode.title, subtitle: episode.showTitle,
                                                   artwork: episode.episodeArtwork, elapsed: 0)].elapsed += a.elapsed
        }
        completed = completions.count
        shows = showRanks.count
        topShows = Self.rank(showRanks.filter { rankedShowIDs?.contains($0.key) ?? true }, limit: showRankLimit)
        topEpisodes = Self.rank(episodeRanks)
        let days = lifetimeDays.sorted()
        var prior: Date?
        var run = 0
        for date in days.compactMap({ PodcastActivityDay.date($0, calendar: calendar) }) {
            run = prior.flatMap { calendar.dateComponents([.day], from: $0, to: date).day } == 1 ? run + 1 : 1
            longestStreak = max(longestStreak, run)
            prior = date
        }
        if let prior, (calendar.dateComponents([.day], from: prior, to: end).day ?? 2) <= 1 { currentStreak = run }
    }

    private static func rank(_ ranks: [String: Rank], limit: Int = 5) -> [Rank] {
        Array(ranks.values.sorted {
            $0.elapsed == $1.elapsed ? $0.id < $1.id : $0.elapsed > $1.elapsed
        }.prefix(limit))
    }
}

/// Serial, device-only SQLite storage. Playback submits daily per-episode
/// deltas; SQL, JSON encoding and report calculations never run on the player.
struct PodcastActivityAffinity: Equatable, Sendable {
    let seconds: Double
    let days: Int
    let completions: Int
}

final class PodcastActivityStore: @unchecked Sendable {
    static let shared = PodcastActivityStore()
    private let queue = DispatchQueue(label: "kyro.podcasts.activity", qos: .utility)
    private let directory: URL
    private var pending = PodcastActivityBatch()

    enum StoreError: Error { case database(Int32) }

    init(directory: URL = URL.applicationSupportDirectory.appendingPathComponent("KyroPodcastActivity", isDirectory: true)) {
        self.directory = directory
    }

    func submit(_ batch: PodcastActivityBatch) {
        guard !batch.isEmpty else { return }
        queue.async {
            self.pending.merge(batch)
            try? self.withDatabase { try self.writePending($0) }
            #if os(iOS)
            Task { @MainActor in KyroWidgetPublisher.shared.invalidate() }
            #endif
        }
    }

    func report(_ period: PodcastActivityPeriod, now: Date = Date(),
                calendar: Calendar = PodcastActivityDay.calendar(), rankedShowIDs: Set<String>? = nil,
                showRankLimit: Int = 5) async throws -> PodcastActivityReport {
        try await perform {
            try self.withDatabase { db in
                try self.writePending(db)
                let since = try self.statement(db, "SELECT started FROM coverage") { statement in
                    guard sqlite3_step(statement) == SQLITE_ROW else { throw StoreError.database(sqlite3_errcode(db)) }
                    return Date(timeIntervalSince1970: sqlite3_column_double(statement, 0))
                }
                let batch = try self.statement(db, """
                    SELECT day, episodeID, metadata, elapsed, media, speed, silence, ad, intro, outro, completions
                    FROM activity WHERE elapsed > 0 OR completions > 0 OR ad > 0 OR intro > 0 OR outro > 0
                    """) { statement in
                    var batch = PodcastActivityBatch()
                    let decoder = JSONDecoder()
                    while true {
                        let result = sqlite3_step(statement)
                        if result == SQLITE_DONE { break }
                        guard result == SQLITE_ROW, let bytes = sqlite3_column_blob(statement, 2) else {
                            throw StoreError.database(result)
                        }
                        let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 2)))
                        let episode = try decoder.decode(PodcastActivityEpisode.self, from: data)
                        var a = PodcastActivityAmounts()
                        a.elapsed = sqlite3_column_double(statement, 3)
                        a.media = sqlite3_column_double(statement, 4)
                        a.speed = sqlite3_column_double(statement, 5)
                        a.silence = sqlite3_column_double(statement, 6)
                        a.ad = sqlite3_column_double(statement, 7)
                        a.intro = sqlite3_column_double(statement, 8)
                        a.outro = sqlite3_column_double(statement, 9)
                        a.completions = Int(sqlite3_column_int64(statement, 10))
                        batch.add(a, day: Int(sqlite3_column_int(statement, 0)), episode: episode)
                    }
                    return batch
                }
                return PodcastActivityReport(batch: batch, since: since, period: period, now: now, calendar: calendar,
                                             rankedShowIDs: rankedShowIDs, showRankLimit: showRankLimit)
            }
        }
    }

    func clear(now: Date = Date()) async throws {
        try await perform {
            try self.withDatabase { db in
                try self.transaction(db) {
                    try self.execute(db, "DELETE FROM activity")
                    try self.statement(db, "UPDATE coverage SET started = ?") { statement in
                        try self.check(sqlite3_bind_double(statement, 1, now.timeIntervalSince1970), equals: SQLITE_OK)
                        try self.check(sqlite3_step(statement), equals: SQLITE_DONE)
                    }
                }
                self.pending = PodcastActivityBatch()
            }
        }
        #if os(iOS)
        await KyroWidgetPublisher.shared.invalidate()
        #endif
    }

    /// Discover reads a bounded window of committed measurements. It does not
    /// flush playback, initialize coverage or build a statistics report.
    func discoveryAffinity(now: Date = Date(), calendar: Calendar = PodcastActivityDay.calendar()) async throws
        -> [String: PodcastActivityAffinity] {
        let cutoff = calendar.date(byAdding: .day, value: -89, to: now) ?? now
        let first = PodcastActivityDay.key(cutoff, calendar: calendar)
        let last = PodcastActivityDay.key(now, calendar: calendar)
        return try await perform {
            let url = self.directory.appendingPathComponent("Activity.sqlite3")
            guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
            var connection: OpaquePointer?
            let result = sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READONLY, nil)
            defer { sqlite3_close(connection) }
            guard result == SQLITE_OK, let db = connection else { throw StoreError.database(result) }
            return try self.statement(db, """
                SELECT json_extract(CAST(metadata AS TEXT), '$.showID') AS showID,
                       SUM(elapsed), COUNT(DISTINCT CASE WHEN elapsed > 0 THEN day END),
                       COUNT(DISTINCT CASE WHEN completions > 0 THEN episodeID END)
                FROM activity WHERE day BETWEEN ? AND ? AND (elapsed > 0 OR completions > 0)
                GROUP BY showID ORDER BY SUM(elapsed) DESC, showID LIMIT 150
                """) { statement in
                try self.check(sqlite3_bind_int(statement, 1, Int32(first)), equals: SQLITE_OK)
                try self.check(sqlite3_bind_int(statement, 2, Int32(last)), equals: SQLITE_OK)
                var result: [String: PodcastActivityAffinity] = [:]
                while true {
                    let step = sqlite3_step(statement)
                    if step == SQLITE_DONE { return result }
                    try self.check(step, equals: SQLITE_ROW)
                    guard let id = sqlite3_column_text(statement, 0) else { continue }
                    result[String(cString: id)] = .init(seconds: sqlite3_column_double(statement, 1),
                                                        days: Int(sqlite3_column_int(statement, 2)),
                                                        completions: Int(sqlite3_column_int(statement, 3)))
                }
            }
        }
    }

    private func perform<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: work)) }
        }
    }

    private func withDatabase<T>(_ work: (OpaquePointer) throws -> T) throws -> T {
        if !FileManager.default.fileExists(atPath: directory.path) {
            #if os(iOS)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            #else
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            #endif
        }
        var url = directory
        if try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup != true {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
        }
        var connection: OpaquePointer?
        let result = sqlite3_open(url.appendingPathComponent("Activity.sqlite3").path, &connection)
        defer { sqlite3_close(connection) }
        guard result == SQLITE_OK, let db = connection else { throw StoreError.database(result) }
        try execute(db, """
            PRAGMA secure_delete = ON;
            CREATE TABLE IF NOT EXISTS coverage (id INTEGER PRIMARY KEY, started REAL NOT NULL);
            CREATE TABLE IF NOT EXISTS activity (
              day INTEGER NOT NULL, episodeID TEXT NOT NULL, metadata BLOB NOT NULL,
              elapsed REAL NOT NULL, media REAL NOT NULL, speed REAL NOT NULL, silence REAL NOT NULL,
              ad REAL NOT NULL, intro REAL NOT NULL, outro REAL NOT NULL, completions INTEGER NOT NULL,
              PRIMARY KEY (day, episodeID)
            ) WITHOUT ROWID;
            """)
        try statement(db, "INSERT OR IGNORE INTO coverage VALUES (1, ?)") { statement in
            try check(sqlite3_bind_double(statement, 1, Date().timeIntervalSince1970), equals: SQLITE_OK)
            try check(sqlite3_step(statement), equals: SQLITE_DONE)
        }
        return try work(db)
    }

    private func writePending(_ db: OpaquePointer) throws {
        guard !pending.isEmpty else { return }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let encoder = JSONEncoder()
        try transaction(db) {
            if let recorded = pending.firstRecorded {
                try statement(db, "UPDATE coverage SET started = ?1 WHERE started > ?1") { statement in
                    try check(sqlite3_bind_double(statement, 1, recorded.timeIntervalSince1970), equals: SQLITE_OK)
                    try check(sqlite3_step(statement), equals: SQLITE_DONE)
                }
            }
            try statement(db, """
                INSERT INTO activity VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(day, episodeID) DO UPDATE SET metadata = excluded.metadata,
                  elapsed = elapsed + excluded.elapsed, media = media + excluded.media,
                  speed = speed + excluded.speed, silence = silence + excluded.silence,
                  ad = max(0, ad + excluded.ad), intro = max(0, intro + excluded.intro),
                  outro = max(0, outro + excluded.outro), completions = completions + excluded.completions
                """) { statement in
                for (key, row) in pending.rows {
                    let a = row.amounts
                    try check(sqlite3_bind_int(statement, 1, Int32(key.day)), equals: SQLITE_OK)
                    try check(sqlite3_bind_text(statement, 2, key.episodeID, -1, transient), equals: SQLITE_OK)
                    let data = try encoder.encode(row.episode)
                    try data.withUnsafeBytes { bytes in
                        try check(sqlite3_bind_blob(statement, 3, bytes.baseAddress, Int32(bytes.count), transient), equals: SQLITE_OK)
                    }
                    for (index, value) in [a.elapsed, a.media, a.speed, a.silence, a.ad, a.intro, a.outro].enumerated() {
                        try check(sqlite3_bind_double(statement, Int32(index + 4), value), equals: SQLITE_OK)
                    }
                    try check(sqlite3_bind_int64(statement, 11, Int64(a.completions)), equals: SQLITE_OK)
                    try check(sqlite3_step(statement), equals: SQLITE_DONE)
                    try check(sqlite3_reset(statement), equals: SQLITE_OK)
                }
            }
        }
        pending = PodcastActivityBatch()
    }

    private func transaction(_ db: OpaquePointer, _ work: () throws -> Void) throws {
        try execute(db, "BEGIN IMMEDIATE")
        do {
            try work()
            try execute(db, "COMMIT")
        } catch {
            try? execute(db, "ROLLBACK")
            throw error
        }
    }

    private func execute(_ db: OpaquePointer, _ sql: String) throws {
        try check(sqlite3_exec(db, sql, nil, nil, nil), equals: SQLITE_OK)
    }

    private func statement<T>(_ db: OpaquePointer, _ sql: String, _ work: (OpaquePointer) throws -> T) throws -> T {
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        guard result == SQLITE_OK, let statement else { throw StoreError.database(result) }
        return try work(statement)
    }

    private func check(_ code: Int32, equals expected: Int32) throws {
        guard code == expected else { throw StoreError.database(code) }
    }
}
#endif
