import Foundation

/// One programme from Xtream's `get_simple_data_table`, which lists a channel's past and future
/// programmes with the panel's own `has_archive` flag. Build 165 reads it only for channels that
/// advertise an archive, only when the in-player programme panel asks, and caches it.
struct XtreamArchiveListing: Equatable, Sendable {
    let program: EPGProgram
    /// The panel's per-programme flag; nil when the panel did not send one.
    let hasArchive: Bool?
    /// Panel-local start minus UTC start, when the entry carried both (a cross-check of the
    /// panel zone that addresses the archive). Rounded to 15 minutes.
    let observedOffsetSeconds: Int?
}

enum XtreamArchiveListings {
    /// Bounded: at most `limit` entries, nearest to `now` first kept, returned in airing order.
    static func parse(_ data: Data, guideID: String, now: Date, limit: Int = 400,
                      limits: EPGLimits = EPGLimits()) throws -> [XtreamArchiveListing] {
        let root: Any
        do { root = try JSONSerialization.jsonObject(with: data) } catch { throw EPGError.malformedFeed }
        if let list = root as? [Any], list.isEmpty { return [] }
        guard let object = root as? [String: Any] else { throw EPGError.malformedFeed }
        guard let entries = (object["epg_listings"] ?? object["epg_list"]) as? [[String: Any]] else { return [] }
        var result: [XtreamArchiveListing] = []
        result.reserveCapacity(min(entries.count, limit))
        for entry in entries {
            guard let title = XtreamEPG.text(entry["title"], limit: limits.maximumTextLength),
                  let start = number(entry["start_timestamp"]),
                  let end = number(entry["stop_timestamp"] ?? entry["end_timestamp"]),
                  start < end else { continue }
            let startDate = Date(timeIntervalSince1970: start)
            let program = EPGProgram(channelID: guideID, start: startDate,
                                     end: Date(timeIntervalSince1970: end), title: title,
                                     summary: XtreamEPG.text(entry["description"], limit: limits.maximumTextLength))
            let flag = number(entry["has_archive"]).map { $0 != 0 }
            let offset = (entry["start"] as? String).flatMap(LiveTVPanelClock.parsePanelLocal).map {
                Int((($0.timeIntervalSince1970 - start) / 900).rounded() * 900)
            }
            result.append(XtreamArchiveListing(program: program, hasArchive: flag, observedOffsetSeconds: offset))
        }
        if result.count > limit {
            result.sort { abs($0.program.start.timeIntervalSince(now)) < abs($1.program.start.timeIntervalSince(now)) }
            result = Array(result.prefix(limit))
        }
        result.sort { $0.program.start < $1.program.start }
        return result
    }

    /// The offset most entries agree on, or nil when none carried one.
    static func consensusOffset(_ listings: [XtreamArchiveListing]) -> Int? {
        var counts: [Int: Int] = [:]
        for listing in listings { if let offset = listing.observedOffsetSeconds { counts[offset, default: 0] += 1 } }
        return counts.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }?.key
    }

    private static func number(_ value: Any?) -> Double? {
        switch value {
        case let number as NSNumber: return number.doubleValue
        case let string as String: return Double(string.trimmingCharacters(in: .whitespaces))
        default: return nil
        }
    }
}

/// The in-player programme timeline: what aired, what is on, what is next, and for each earlier
/// programme whether the archive can play it. Pure, so the boundary and availability rules are
/// testable with fixed clocks.
struct LiveTVProgrammeTimeline: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case past
        case current
        case upcoming
    }

    struct Entry: Equatable, Identifiable, Sendable {
        let id: String
        let title: String
        let subtitle: String?
        let summary: String?
        let start: Date
        let end: Date
        let phase: Phase
        /// Past: catch-up. Current: Start Over. Upcoming: always `.notStarted`.
        let availability: LiveTVCatchupAvailability

        var isPlayable: Bool { availability.isPlayable }
    }

    struct Day: Equatable, Identifiable, Sendable {
        /// Midnight in the viewer's calendar.
        let id: Date
        let title: String
        let entries: [Entry]
    }

    let entries: [Entry]
    /// True when no listing covers the current moment: never filled with a made-up programme.
    var hasCurrent: Bool { entries.contains { $0.phase == .current } }
    var current: Entry? { entries.first { $0.phase == .current } }
    var next: Entry? { entries.first { $0.phase == .upcoming } }

    /// How far back and ahead the timeline reads. The archive can reach further back than the
    /// guide keeps; the guide covers at most `EPGLimits.pastRetention` (6 h) of the past.
    static let lookahead: TimeInterval = 12 * 60 * 60
    static let maximumEntries = 160

    /// Merges guide listings with the panel's archive listings (which win for the same start,
    /// because they carry `has_archive`). Overlapping or zero-length listings are dropped rather
    /// than shown out of order.
    static func make(guide: [EPGProgram], archive: [XtreamArchiveListing], support: LiveTVArchiveSupport?,
                     panelZoneKnown: Bool, now: Date, limit: Int = maximumEntries) -> Self {
        var byStart: [Int64: (program: EPGProgram, hasArchive: Bool?)] = [:]
        for program in guide where program.end > program.start {
            byStart[Self.key(program.start)] = (program, nil)
        }
        for listing in archive where listing.program.end > listing.program.start {
            let key = Self.key(listing.program.start)
            let guideProgram = byStart[key]?.program
            // Keep the richer text from the guide when the panel's entry has none.
            var program = listing.program
            if program.summary == nil { program.summary = guideProgram?.summary }
            if program.subtitle == nil { program.subtitle = guideProgram?.subtitle }
            byStart[key] = (program, listing.hasArchive)
        }
        let horizon = now.addingTimeInterval(lookahead)
        let ordered = byStart.values.filter { $0.program.start < horizon }.sorted { $0.program.start < $1.program.start }
        var entries: [Entry] = []
        var lastEnd: Date?
        for item in ordered {
            let program = item.program
            if let lastEnd, program.start < lastEnd { continue }
            lastEnd = program.end
            let phase: Phase = program.end <= now ? .past : (program.start <= now ? .current : .upcoming)
            let availability: LiveTVCatchupAvailability = phase == .upcoming ? .notStarted
                : .evaluate(start: program.start, end: program.end, now: now, support: support,
                            panelZoneKnown: panelZoneKnown, hasArchive: item.hasArchive)
            entries.append(Entry(id: program.id, title: program.title, subtitle: program.subtitle,
                                 summary: program.summary, start: program.start, end: program.end,
                                 phase: phase, availability: availability))
        }
        // Keep the programmes nearest now when a long archive would exceed the bound.
        if entries.count > limit {
            let anchor = entries.firstIndex { $0.phase != .past } ?? entries.count
            let upcoming = min(entries.count - anchor, limit / 4)
            let past = limit - upcoming
            entries = Array(entries[max(0, anchor - past)..<min(entries.count, anchor + upcoming)])
        }
        return Self(entries: entries)
    }

    /// Entries grouped by calendar day, newest day first, for the landscape strip's day tabs.
    func days(calendar: Calendar = .current, now: Date) -> [Day] {
        var groups: [Date: [Entry]] = [:]
        for entry in entries { groups[calendar.startOfDay(for: entry.start), default: []].append(entry) }
        let today = calendar.startOfDay(for: now)
        return groups.keys.sorted(by: >).map { day in
            Day(id: day, title: Self.dayTitle(day, today: today, calendar: calendar), entries: groups[day] ?? [])
        }
    }

    static func dayTitle(_ day: Date, today: Date, calendar: Calendar = .current, longDates: Bool = false) -> String {
        if day == today { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: today), day == yesterday { return "Yesterday" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: today), day == tomorrow { return "Tomorrow" }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = calendar.locale ?? .current
        // "Tuesday, December 1" on the portrait timeline; "Tue 1" on the landscape day tabs.
        formatter.setLocalizedDateFormatFromTemplate(longDates ? "EEEEMMMMd" : "EEE d")
        return formatter.string(from: day)
    }

    /// Build 166: the portrait watch screen's timeline. One list, newest first: a few upcoming
    /// programmes, the one on now, then earlier ones back through the archive, grouped under
    /// Tomorrow / Today / Yesterday / dated headers in the viewer's calendar. No date tabs.
    ///
    /// Upcoming programmes are capped at `maximumUpcoming` (the nearest ones) so the programme on
    /// now stays near the top; everything earlier is kept, already bounded by `make`.
    func portraitSections(now: Date, calendar: Calendar = .current, maximumUpcoming: Int = 3) -> [Day] {
        let upcoming = entries.filter { $0.phase == .upcoming }.prefix(max(0, maximumUpcoming))
        let rest = entries.filter { $0.phase != .upcoming }
        let ordered = (Array(upcoming) + rest).sorted { $0.start > $1.start }
        let today = calendar.startOfDay(for: now)
        var days: [Day] = []
        for entry in ordered {
            let day = calendar.startOfDay(for: entry.start)
            if let last = days.last, last.id == day {
                days[days.count - 1] = Day(id: day, title: last.title, entries: last.entries + [entry])
            } else {
                days.append(Day(id: day, title: Self.dayTitle(day, today: today, calendar: calendar, longDates: true),
                                entries: [entry]))
            }
        }
        return days
    }

    /// Whether the timeline offers any archive playback at all, so a channel without catch-up
    /// shows its schedule without play controls or a misleading "earlier programmes" promise.
    var offersArchive: Bool { entries.contains { $0.isPlayable } }

    private static func key(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970.rounded()) }
}

/// Build 166: the line under the portrait player. Live: the guide's programme on now (never a
/// provider placeholder or a guess) or just the channel. Archive: the requested programme, which
/// keeps its own identity even while a different programme airs live.
struct LiveTVWatchNowPlaying: Equatable, Sendable {
    let title: String
    /// "US: ESPN FHD · 8:15 – 10:15 PM", or the channel's category when nothing is listed.
    let subtitle: String
    let isLive: Bool
    /// "CATCH-UP" or "START OVER" while the archive plays.
    let tag: String?

    static func make(channelName: String, category: String, archive: LiveTVArchiveRequest?,
                     live: LiveTVNowPlayingInfo?) -> Self {
        if let archive {
            return Self(title: archive.programmeTitle,
                        subtitle: "\(channelName) · \(window(archive.programmeStart, archive.programmeEnd))",
                        isLive: false, tag: archive.kind == .startOver ? "START OVER" : "CATCH-UP")
        }
        if let live {
            return Self(title: live.title, subtitle: "\(channelName) · \(window(live.start, live.end))",
                        isLive: true, tag: nil)
        }
        let trimmed = category.trimmingCharacters(in: .whitespacesAndNewlines)
        return Self(title: channelName, subtitle: trimmed.isEmpty ? "Live TV" : trimmed, isLive: true, tag: nil)
    }

    /// "8:15 – 10:15 PM" style, in the viewer's zone.
    static func window(_ start: Date, _ end: Date) -> String {
        "\(start.formatted(date: .omitted, time: .shortened)) – \(end.formatted(date: .omitted, time: .shortened))"
    }
}

/// The player overlay's programme line: what is on, its window, what follows, and the share
/// elapsed. Built from the same listings as the timeline so both always agree, and rebuilt on a
/// timer so it rolls to the next programme at the boundary without a guide refresh.
struct LiveTVNowPlayingInfo: Equatable, Sendable {
    let title: String
    let start: Date
    let end: Date
    let nextTitle: String?
    /// 0...1 of the programme's span at `now`.
    let progress: Double
    let elapsed: TimeInterval
    let duration: TimeInterval

    /// Nil when nothing covers `now`, or the only listing is a provider placeholder. Never guesses.
    static func make(programs: [EPGProgram], fallback: LiveTVProgramPair, now: Date,
                     isPlaceholder: (String) -> Bool = { _ in false }) -> Self? {
        let sorted = programs.filter { $0.end > $0.start }.sorted { $0.start < $1.start }
        let current: (title: String, start: Date, end: Date)?
        if let program = sorted.first(where: { $0.isAiring(at: now) }) {
            current = (program.title, program.start, program.end)
        } else if let program = fallback.current, program.isCurrent(at: now) {
            current = (program.title, program.startsAt, program.endsAt)
        } else {
            current = nil
        }
        guard let current, !isPlaceholder(current.title) else { return nil }
        let next = sorted.first { $0.start >= current.end }?.title
            ?? fallback.next.flatMap { $0.startsAt >= current.end ? $0.title : nil }
        let duration = current.end.timeIntervalSince(current.start)
        let elapsed = min(max(0, now.timeIntervalSince(current.start)), duration)
        return Self(title: current.title, start: current.start, end: current.end,
                    nextTitle: next.flatMap { isPlaceholder($0) ? nil : $0 },
                    progress: duration > 0 ? elapsed / duration : 0, elapsed: elapsed, duration: duration)
    }

    /// `45:04` or `1:02:09`, as the reference overlay shows elapsed and total.
    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%d:%02d", minutes, secs)
    }
}
