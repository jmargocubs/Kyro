import Foundation

/// Build 162: provider event channels ("NCAAB 07: Villanova vs. Temple @ 1 Dec 06:30 PM").
///
/// Evidence from the Build 161 device session: the Southern Indiana event channel played while its
/// guide said "No EVENT Today 10:00 AM – 2:00 PM", and three Villanova event channels with the
/// same listing were refused by the provider (HTTP 404). A placeholder listing therefore says
/// nothing about whether the stream is live. It is only never shown as a programme title, and only
/// a dated event that is clearly over leaves Continue Watching. Nothing here hides a channel or a
/// category.
enum LiveTVEventChannel {
    /// Guide titles providers use when an event channel has nothing scheduled. Compared after
    /// lowercasing and collapsing punctuation, as whole phrases at the start of the title.
    private static let placeholderPrefixes = [
        "no event", "no events", "no live event", "no live events", "no event today",
        "no event scheduled", "no events scheduled", "event not started", "event not live",
        "event has ended", "event ended", "no program information", "no programme information",
        "no information available", "no program available", "no programme available",
    ]

    static func isPlaceholderTitle(_ title: String) -> Bool {
        let normalized = normalize(title)
        guard !normalized.isEmpty else { return false }
        return placeholderPrefixes.contains { prefix in
            normalized == prefix || normalized.hasPrefix(prefix + " ")
        }
    }

    /// A channel named for one event: two sides ("A vs B", "A v B", "A @ B") or a dated listing
    /// ("… @ 1 Dec 06:30 PM").
    static func isEventChannel(name: String) -> Bool {
        let normalized = " " + normalize(name) + " "
        if normalized.contains(" vs ") || normalized.contains(" v ") { return true }
        return eventDay(inName: name, reference: Date(timeIntervalSince1970: 0)) != nil
    }

    /// The day an event channel's name gives, e.g. "@ 1 Dec 06:30 PM" or "@ Dec 1". The provider's
    /// time zone is unknown, so only the calendar day is used. The year is the reference's, moved
    /// back a year when that would put the event more than six months ahead.
    static func eventDay(inName name: String, reference: Date,
                         calendar: Calendar = Calendar(identifier: .gregorian)) -> DateComponents? {
        guard let at = name.range(of: "@") else { return nil }
        let tail = name[at.upperBound...].lowercased()
        let tokens = tail.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        guard tokens.count >= 2 else { return nil }
        func month(_ token: String) -> Int? {
            guard token.count >= 3 else { return nil }
            return months.firstIndex { token.hasPrefix($0) }.map { $0 + 1 }
        }
        var day: Int?
        var monthNumber: Int?
        if let d = Int(tokens[0]), (1...31).contains(d), let m = month(tokens[1]) {
            day = d; monthNumber = m
        } else if let m = month(tokens[0]), let d = Int(tokens[1]), (1...31).contains(d) {
            day = d; monthNumber = m
        }
        guard let day, let monthNumber else { return nil }
        var year = calendar.component(.year, from: reference)
        if let candidate = calendar.date(from: DateComponents(year: year, month: monthNumber, day: day)),
           let limit = calendar.date(byAdding: .month, value: 6, to: reference), candidate > limit {
            year -= 1
        }
        return DateComponents(year: year, month: monthNumber, day: day)
    }

    /// The name dates the event at least two calendar days before `now`, so it is over in any
    /// time zone. Undated event channels are never "past".
    static func isPastEvent(name: String, now: Date,
                            calendar: Calendar = Calendar(identifier: .gregorian)) -> Bool {
        guard let components = eventDay(inName: name, reference: now, calendar: calendar),
              let day = calendar.date(from: components),
              let cutoff = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now)) else {
            return false
        }
        return day < cutoff
    }

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun",
                                 "jul", "aug", "sep", "oct", "nov", "dec"]

    private static func normalize(_ text: String) -> String {
        text.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .joined(separator: " ")
    }
}
