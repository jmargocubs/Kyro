#if os(tvOS) || KYRO_STANDALONE_TESTS
import Foundation

// Marquee Experimental 4: text and ordering rules for Letterboxd and the Home Radio row, kept out
// of the views so they can be host-tested.

enum TVLetterboxdText {
    /// "★★★½" for 3.5. Letterboxd ratings are whole or half stars from 0.5 to 5.
    static func stars(_ rating: Double) -> String {
        let halves = max(1, min(10, Int((rating * 2).rounded())))
        return String(repeating: "★", count: halves / 2) + (halves % 2 == 1 ? "½" : "")
    }

    static func spokenRating(_ rating: Double) -> String {
        "\(rating.formatted()) out of 5 stars"
    }

    /// "Watched Mar 4" / "Rewatched Mar 4" / "Logged Mar 4".
    static func when(_ entry: LetterboxdActivity) -> String {
        let date = (entry.watched ?? entry.published).formatted(.dateTime.month(.abbreviated).day())
        if entry.rewatched { return "Rewatched \(date)" }
        return entry.watched == nil ? "Logged \(date)" : "Watched \(date)"
    }

    /// The link written out, since Apple TV has no browser to open it in.
    static func address(_ url: URL) -> String {
        let host = url.host(percentEncoded: false) ?? "letterboxd.com"
        return (host.hasPrefix("www.") ? String(host.dropFirst(4)) : host) + url.path(percentEncoded: false)
    }

    static func summary(_ opinions: [LetterboxdActivity]) -> String {
        let ratings = opinions.compactMap(\.rating)
        let people = opinions.count == 1 ? opinions[0].displayName : "\(opinions.count) people you follow"
        guard !ratings.isEmpty else { return people }
        let average = ratings.reduce(0, +) / Double(ratings.count)
        return "\(average.formatted(.number.precision(.fractionLength(1))))★ from \(people)"
    }
}

/// Home's Radio row order: the station playing now, then favorites, then recently played, each
/// station once, at most `limit`.
enum TVHomeRadioOrder {
    static func stations(playing: KyroRadioStation?, favorites: [KyroRadioStation],
                         recents: [KyroRadioStation], limit: Int) -> [KyroRadioStation] {
        var seen = Set<String>()
        return Array(([playing].compactMap { $0 } + favorites + recents)
            .filter { seen.insert($0.id).inserted }
            .prefix(limit))
    }
}

/// One line of feedback on the Letterboxd settings page (Experimental 6). Saving and loading are
/// separate facts: a username is saved on this Apple TV at once, and its public feed is loaded (or
/// not) afterwards. A missing profile and a network failure say different things.
struct TVLetterboxdNotice: Equatable {
    enum Kind: Equatable { case saved, loaded, pending, problem }
    let kind: Kind
    let message: String
    let symbol: String

    static func saved(_ message: String) -> Self { .init(kind: .saved, message: message, symbol: "checkmark.circle.fill") }
    static func problem(_ message: String) -> Self {
        .init(kind: .problem, message: message, symbol: "exclamationmark.triangle.fill")
    }

    static func feed(_ status: LetterboxdFeedStatus?, isRefreshing: Bool) -> Self {
        if isRefreshing { return .init(kind: .pending, message: "Checking public feed…", symbol: "arrow.clockwise") }
        switch status {
        case nil:
            return .init(kind: .pending, message: "Saved. Public feed not checked yet.", symbol: "clock")
        case .loaded?:
            return .init(kind: .loaded, message: LetterboxdFeedStatus.loaded.message, symbol: "checkmark.seal.fill")
        case .unavailable?:
            return .init(kind: .problem, message: "Username not found, or its activity isn’t public.",
                         symbol: "person.crop.circle.badge.xmark")
        case .moved(let replacement)?:
            return .init(kind: .problem, message: LetterboxdFeedStatus.moved(replacement).message,
                         symbol: "arrow.right.circle")
        case .temporaryError?:
            return .init(kind: .problem, message: "Couldn’t reach Letterboxd. Check the network, then refresh.",
                         symbol: "wifi.exclamationmark")
        }
    }
}
#endif
