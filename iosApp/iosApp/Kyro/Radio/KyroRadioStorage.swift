#if os(tvOS) || KYRO_STANDALONE_TESTS
import Foundation

/// Where Radio keeps its files on Apple TV. Apple TV hardware refuses writes outside
/// Caches (see `LiveTVChannelSnapshotStore`), so everything Radio saves to disk lives
/// there: listening totals, custom source snapshots and Recently Played Songs. The
/// system may clear Caches under storage pressure; each store rebuilds from empty.
enum KyroRadioStorage {
    static func directory(_ name: String) -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(name, isDirectory: true)
    }
}

// The civil-day helpers the iPhone shares with Podcast statistics
// (kyro/ios a0bca123, Kyro/Podcasts/KyroPodcastActivity.swift). Podcasts are not part
// of the Apple TV app, so only these two types are copied.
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
#endif
