#if os(iOS)
import BackgroundTasks
import Foundation
import Observation
import UIKit
import UserNotifications

// Build 144: the runtime side of podcast automation. Autoplay reads only
// cached feeds (no network on advance); refresh runs in small bounded batches
// through the existing library service; downloads reuse the existing download
// service; notifications are local and deduplicated.

// MARK: - Autoplay

@MainActor
enum KyroPodcastAutoplayController {
    static func engine(now: Date = Date()) -> PodcastAutoplayEngine {
        let library = KyroPodcastLibrary.shared
        return KyroPodcastAutomation.shared.engine(shows: library.shows, episodes: library.episodes, progress: library.progress,
                                                    queue: library.queue.entries.map(\.id), listening: library.listening, now: now)
    }

    /// What plays after `entry` when Up Next is empty.
    static func next(after entry: PodcastEntry) -> PodcastAutoplayChoice? {
        engine().next(after: entry)
    }

    /// The episode predictions follow: the last queued one, else the current one.
    static var anchor: PodcastEntry? {
        KyroPodcastLibrary.shared.queue.entries.last ?? KyroPodcastPlayer.shared.current
    }

    /// Predictions shown in Up Next, after the manual queue.
    static func upcoming(count: Int = 3) -> [PodcastAutoplayChoice] {
        guard let anchor else { return [] }
        return engine().upcoming(after: anchor, count: count)
    }
}

// MARK: - Refresh

@MainActor @Observable
final class KyroPodcastRefreshCoordinator {
    static let shared = KyroPodcastRefreshCoordinator()
    enum Reason: String { case open, manual, background }
    private(set) var isRunning = false
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Coalesced: a refresh already running is awaited, not repeated.
    func refresh(_ reason: Reason) async {
        if let task { await task.value; return }
        let work = Task { await perform(reason) }
        task = work
        await work.value
        task = nil
    }

    func cancel() { task?.cancel() }

    private func perform(_ reason: Reason) async {
        let library = KyroPodcastLibrary.shared
        let automation = KyroPodcastAutomation.shared
        isRunning = true
        automation.refreshStarted()
        defer { isRunning = false }
        await library.restoreAll()
        KyroPodcastPlaylists.shared.reconcile(subscribed: library.shows.map(\.id))
        let result = await library.refreshAllDetailed(automatic: reason != .manual)
        automation.refreshFinished(attempted: result.attempted, failures: result.failures)
        KyroLifecycleJournal.record("podcast", "refresh", "reason=\(reason.rawValue) attempted=\(result.attempted) failed=\(result.failures.count)")
        KyroPodcastPlaylists.shared.resolvePending { KyroPodcastDiscoveryBackup.lookup($0, library: library) }
        automation.forget(showsNotIn: Set(library.shows.map(\.id)))
        await KyroPodcastNewEpisodes.process()
    }
}

// MARK: - New episodes: downloads, cleanup and notifications

@MainActor
enum KyroPodcastNewEpisodes {
    static func process() async {
        let library = KyroPodcastLibrary.shared
        let playlists = KyroPodcastPlaylists.shared
        var announce: [(PodcastShow, [PodcastEntry])] = []
        for show in library.shows {
            let fresh = library.entries(for: show, limit: 20).filter { playlists.isNew($0, progress: library.progress[$0.id]) && !library.isDone($0) }
            if KyroPodcastAutomation.shared.autoDownload(for: show.id) { KyroPodcastAutoDownloads.shared.plan(show: show, fresh: fresh) }
            // Build 153: All Shows or Selected Shows, from Settings › Notifications › Podcasts.
            let automation = KyroPodcastAutomation.shared
            if KyroNotifications.shared.preferences.podcastNotifies(master: automation.automation.notifications,
                                                                     show: automation.preferences(for: show.id).notify),
               !fresh.isEmpty { announce.append((show, fresh)) }
        }
        KyroPodcastAutoDownloads.shared.cleanUp()
        await KyroPodcastNotifications.announce(announce)
    }
}

@MainActor @Observable
final class KyroPodcastAutoDownloads {
    static let shared = KyroPodcastAutoDownloads()
    private(set) var pending: [PodcastEntry] = []
    private var downloads: KyroPodcastDownloads { .shared }
    private var automation: KyroPodcastAutomation { .shared }

    init() {
        KyroPodcastDownloads.shared.onFinish = { [weak self] _ in self?.pump() }
    }

    var storageLimit: Int64 { Int64(automation.automation.storageLimitMB) * 1_024 * 1_024 }
    var isOverLimit: Bool { downloads.storage >= storageLimit }

    func plan(show: PodcastShow, fresh: [PodcastEntry]) {
        let wanted = PodcastDownloadPlanner.toDownload(fresh, keep: automation.keepDownloads(for: show.id),
            downloaded: downloads.hasDownload, busy: { [pending] entry in
                pending.contains { $0.id == entry.id } || self.downloads.status[entry.id] != nil
            })
        for entry in wanted {
            pending.append(entry)
            automation.markAutoDownloaded(entry.id)
        }
        pump()
    }

    /// Starts queued downloads while slots and storage allow.
    func pump() {
        while !pending.isEmpty, downloads.activeTransfers < 3, !isOverLimit {
            let entry = pending.removeFirst()
            guard !downloads.hasDownload(entry), downloads.status[entry.id] == nil else { continue }
            downloads.start(entry, wifiOnly: KyroPodcastLibrary.shared.preferences.wifiOnly)
        }
    }

    func cancelAll() { pending = [] }

    /// Removes automatic downloads that are played or beyond each show's limit.
    /// Saved, playing and manually downloaded episodes are never removed here.
    func cleanUp() {
        let library = KyroPodcastLibrary.shared
        let playing = KyroPodcastPlayer.shared.current?.id
        let automatic = automation.autoDownloaded
        let downloaded = library.retainedEntries.filter { automatic.contains($0.id) && downloads.hasDownload($0) }
        for (showID, entries) in Dictionary(grouping: downloaded, by: \.episode.showID) {
            let remove = PodcastDownloadPlanner.toRemove(entries, keep: automation.keepDownloads(for: showID), automatic: automatic,
                                                         saved: library.saved, playing: playing,
                                                         played: library.allowsAutomaticCleanup)
            for entry in remove {
                downloads.remove(entry)
                automation.unmarkAutoDownloaded(entry.id)
            }
        }
    }
}

// MARK: - Notifications

@MainActor
enum KyroPodcastNotifications {
    static let episodeKey = "kyroPodcastEpisodeID"
    static let showKey = "kyroPodcastShowID"

    /// Asked only when the listener turns notifications on.
    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    static func authorized() async -> Bool {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        return status == .authorized || status == .provisional
    }

    /// One notification per show, only for episodes released after
    /// notifications were turned on and never announced before.
    static func announce(_ items: [(PodcastShow, [PodcastEntry])]) async {
        let automation = KyroPodcastAutomation.shared
        guard !items.isEmpty, await authorized() else { return }
        let since = automation.automation.notificationsSince ?? .distantFuture
        // Build 151: the master switch and quiet hours. Held-back episodes are
        // still claimed, so they are never announced hours later.
        let look = KyroNotifications.shared.presentation()
        for (show, entries) in items {
            let eligible = entries.filter { ($0.episode.published ?? .distantPast) > since }
            let fresh = automation.claimNotifications(eligible.map(\.id))
            guard let look, let first = eligible.first(where: { fresh.contains($0.id) }) else { continue }
            let content = UNMutableNotificationContent()
            content.title = look.generic ? "Kyro" : (show.title.isEmpty ? "New Episode" : show.title)
            content.body = look.generic ? "A show you follow has a new episode."
                : (fresh.count == 1 ? first.episode.title : "\(first.episode.title) and \(fresh.count - 1) more")
            content.sound = look.silent ? nil : .default
            content.interruptionLevel = look.silent ? .passive : .active
            content.threadIdentifier = "kyro.podcast." + show.id
            content.userInfo = [episodeKey: first.id, showKey: show.id]
            let request = UNNotificationRequest(identifier: "kyro.podcast.\(first.id)", content: content, trigger: nil)
            try? await UNUserNotificationCenter.current().add(request)
        }
    }

    /// Build 151: a finished podcast download. Automatic and manual downloads
    /// are separate choices; one alert per episode.
    static func downloaded(_ entry: PodcastEntry) {
        let automatic = KyroPodcastAutomation.shared.autoDownloaded.contains(entry.id)
        Task {
            await KyroNotifications.shared.post(automatic ? .podcastAutoDownloads : .podcastDownloads,
                key: "podcast.download.\(entry.id)", title: entry.showTitle.isEmpty ? "Downloaded" : entry.showTitle,
                body: "Ready offline: \(entry.episode.title)", genericBody: "A podcast episode is ready offline.",
                route: nil, thread: "podcast", extraInfo: [episodeKey: entry.id, showKey: entry.episode.showID])
        }
    }

    /// The app delegate's tap handler. Returns true when the tap was ours.
    static func handleTap(_ userInfo: [AnyHashable: Any]) -> Bool {
        guard let id = userInfo[episodeKey] as? String, let showID = userInfo[showKey] as? String else { return false }
        KyroPodcastNotificationRouter.shared.open(episodeID: id, showID: showID)
        return true
    }
}

/// Opens a notified episode's details over whatever is on screen.
@MainActor @Observable
final class KyroPodcastNotificationRouter {
    static let shared = KyroPodcastNotificationRouter()
    var pending: PodcastEntry?

    func open(episodeID: String, showID: String) {
        let library = KyroPodcastLibrary.shared
        guard let show = library.shows.first(where: { $0.id == showID }) else { return }
        if let episode = library.episodes[showID]?.first(where: { $0.id == episodeID }) {
            pending = PodcastEntry(episode, show: show)
            return
        }
        Task {
            await library.restore(show)
            if let episode = library.episodes[showID]?.first(where: { $0.id == episodeID }) {
                pending = PodcastEntry(episode, show: show)
            }
        }
    }
}

// MARK: - Background refresh

/// iOS decides when, or whether, this runs. Kyro asks no more often than the
/// refresh setting and never polls while in the background.
enum KyroPodcastBackgroundRefresh {
    static let identifier = KyroInstallationIdentity.keychainService + ".podcasts-refresh"

    /// Called before launch finishes, as BGTaskScheduler requires.
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            guard let refresh = task as? BGAppRefreshTask else { task.setTaskCompleted(success: false); return }
            MainActor.assumeIsolated { handle(refresh) }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { schedule() }
        }
    }

    @MainActor
    static func schedule() {
        let hours = KyroPodcastLibrary.shared.preferences.refreshHours
        guard KyroPodcastAutomation.shared.automation.backgroundRefresh, hours > 0,
              !KyroPodcastLibrary.shared.shows.isEmpty else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: Double(max(hours, 2)) * 3600)
        try? BGTaskScheduler.shared.submit(request)
    }

    @MainActor
    private static func handle(_ task: BGAppRefreshTask) {
        schedule()
        let work = Task { @MainActor in
            await KyroPodcastRefreshCoordinator.shared.refresh(.background)
        }
        task.expirationHandler = {
            Task { @MainActor in KyroPodcastRefreshCoordinator.shared.cancel(); work.cancel() }
        }
        Task { @MainActor in
            await work.value
            task.setTaskCompleted(success: !work.isCancelled)
        }
    }
}
#endif
