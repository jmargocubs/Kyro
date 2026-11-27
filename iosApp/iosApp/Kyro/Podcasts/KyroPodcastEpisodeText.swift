#if os(iOS) || KYRO_PODCAST_HOST_TESTS
import Foundation

// Build 143: episode text for rows and the episode details page, and show-page
// search, sorting and filtering. Feed text is already plain (tags removed when
// the feed is parsed); links are recognised in that text and only http(s)
// links become tappable.

enum PodcastEpisodeText {
    /// One short line for a row: whitespace collapsed, at most `limit` characters.
    static func preview(_ text: String, limit: Int = 150) -> String {
        let head = text.prefix(limit * 3)
        let collapsed = head.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard collapsed.count > limit else { return collapsed }
        let cut = collapsed.prefix(limit)
        let word = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return word.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)) + "…"
    }

    /// Paragraphs as the feed separated them.
    static func paragraphs(_ text: String) -> [String] {
        text.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Plain text with http(s) links made tappable. Nothing else is interpreted.
    static func linked(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return result }
        let source = text as NSString
        for match in detector.matches(in: text, range: NSRange(location: 0, length: source.length)).prefix(200) {
            guard let url = match.url, let safe = safeLink(url),
                  let range = Range(match.range, in: text),
                  let lower = AttributedString.Index(range.lowerBound, within: result),
                  let upper = AttributedString.Index(range.upperBound, within: result) else { continue }
            result[lower..<upper].link = safe
        }
        return result
    }

    /// Only public web links. Mail, phone, app and file links stay plain text.
    static func safeLink(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.user == nil, url.password == nil, let host = url.host, !host.isEmpty,
              url.absoluteString.count <= 2_048 else { return nil }
        return url
    }

    /// "Nov 27, 2026 · 58 min"
    static func meta(published: Date?, duration: Double?, now: Date = Date(), calendar: Calendar = .current) -> String {
        var parts: [String] = []
        if let published {
            if calendar.isDate(published, inSameDayAs: now) { parts.append("Today") }
            else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(published, inSameDayAs: yesterday) {
                parts.append("Yesterday")
            } else {
                let sameYear = calendar.component(.year, from: published) == calendar.component(.year, from: now)
                parts.append(published.formatted(sameYear ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year()))
            }
        }
        if let duration, duration.isFinite, duration > 0 { parts.append(length(duration)) }
        return parts.joined(separator: " · ")
    }

    /// "58 min", "1 hr 4 min"
    static func length(_ seconds: Double) -> String {
        let minutes = max(1, Int((seconds / 60).rounded()))
        guard minutes >= 60 else { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) hr" : "\(minutes / 60) hr \(minutes % 60) min"
    }
}

// MARK: - Show page arrangement

enum PodcastEpisodeSort: String, CaseIterable, Identifiable, Sendable {
    case newest = "Newest", oldest = "Oldest", longest = "Longest", shortest = "Shortest"
    var id: String { rawValue }
}

enum PodcastEpisodeShowFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All", unplayed = "Unplayed", inProgress = "In Progress", downloaded = "Downloaded", saved = "Saved"
    var id: String { rawValue }

    func matches(_ facts: PodcastEpisodeFacts) -> Bool {
        switch self {
        case .all: true
        case .unplayed: facts.unplayed
        case .inProgress: facts.inProgress
        case .downloaded: facts.downloaded
        case .saved: facts.saved
        }
    }
}

enum PodcastEpisodeArrangement {
    /// Search title and notes, filter by listening state, then sort. Ties keep
    /// feed order, so the result is stable.
    static func arrange(_ entries: [PodcastEntry], query: String, sort: PodcastEpisodeSort, filter: PodcastEpisodeShowFilter,
                        facts: (PodcastEntry) -> PodcastEpisodeFacts) -> [PodcastEntry] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matched = entries.enumerated().filter { _, entry in
            (term.isEmpty || entry.episode.title.localizedCaseInsensitiveContains(term)
                || entry.episode.summary.prefix(2_000).localizedCaseInsensitiveContains(term))
                && filter.matches(facts(entry))
        }
        func date(_ entry: PodcastEntry) -> Date { entry.episode.published ?? .distantPast }
        // Unknown lengths sort last either way.
        func length(_ entry: PodcastEntry) -> Double? { entry.episode.duration.flatMap { $0 > 0 ? $0 : nil } }
        return matched.sorted { a, b in
            let (ia, ea) = a, (ib, eb) = b
            switch sort {
            case .newest: if date(ea) != date(eb) { return date(ea) > date(eb) }
            case .oldest: if date(ea) != date(eb) { return date(ea) < date(eb) }
            case .longest: if length(ea) != length(eb) { return (length(ea) ?? -1) > (length(eb) ?? -1) }
            case .shortest: if length(ea) != length(eb) { return (length(ea) ?? .infinity) < (length(eb) ?? .infinity) }
            }
            return ia < ib
        }.map(\.element)
    }
}
#endif
