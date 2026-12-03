#if os(iOS) || KYRO_SHORTCUT_HOST_TESTS
import Foundation

enum KyroShortcutDestination: String, CaseIterable, Sendable {
    case home, movies, series, continueWatching, sports, liveTV, guide, favorites
    case podcasts, podcastLibrary, newReleases, upNext, statistics
    case radio, internetRadio, siriusXM, musicChoice, stingray
}

enum KyroShortcutTransport: String, CaseIterable, Sendable {
    case pause, resume, stop, skipForward, skipBack, previousStation, nextStation
}

enum KyroShortcutCommand: Equatable {
    case open(KyroShortcutDestination)
    case resumePodcast, resumeRadio
    case latest(String), episode(String), enqueue(String), station(String), channel(String)
    case transport(KyroShortcutTransport), sleep(Int)

    var navigationOnly: Bool {
        if case .open = self { return true }
        return false
    }
}

/// One-shot capability, not a public command URL. A widget link carries an
/// opaque item reference; a Shortcut uses the same app inbox and admission,
/// but a caller outside the app cannot construct a valid execution ticket.
struct KyroShortcutTicket {
    let id: UUID
    let command: KyroShortcutCommand
    let scope: String?
    let time: Date

    static let host = "shortcut"
    static let life: TimeInterval = 45
    var url: URL { URL(string: "\(SiloURLScheme.current)://shortcut/v1/" + id.uuidString.lowercased())! }

    func accepts(_ url: URL, at now: Date) -> Bool {
        url.absoluteString == self.url.absoluteString && (0..<Self.life).contains(now.timeIntervalSince(time))
    }

    func mayRun(in scope: String?, authenticated: Bool, requiresSelection: Bool) -> Bool {
        guard authenticated, !requiresSelection else { return false }
        return command.navigationOnly || (scope != nil && self.scope == scope)
    }
}
#endif
