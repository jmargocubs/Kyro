#if os(iOS)
import Foundation
import Observation
import UIKit
import WidgetKit

@MainActor @Observable
final class KyroWidgetPublisher {
    static let shared = KyroWidgetPublisher()
    private(set) var enabled = UserDefaults.standard.bool(forKey: "kyro.widgets.personal.v1")
    @ObservationIgnored private var authorized = false
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var lastPublish = Date.distantPast
    @ObservationIgnored private var lastReload = Date.distantPast
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var radioRevision = 0
    @ObservationIgnored private var cachedRadio: (revision: Int, date: Date, favorites: [KyroWidgetSnapshot.Item], recent: [KyroWidgetSnapshot.Item])?

    static func token(_ id: String) -> String {
        let key = "kyro.widgets.route-salt.v1"
        let defaults = UserDefaults.standard
        let salt = defaults.string(forKey: key) ?? UUID().uuidString
        if defaults.string(forKey: key) == nil { defaults.set(salt, forKey: key) }
        return KyroWidgetRoute.token(salt + ":" + id)
    }

    // MARK: Build 153 diagnostics (measured in this app only)

    /// The last time a snapshot was written, and what it held.
    private(set) var lastWrite: Date?
    private(set) var lastWriteFailed = false
    private(set) var lastContents: String?
    /// The profile may share data (signed in, Automatic profile selection).
    private(set) var isAuthorized = false

    func setEnabled(_ value: Bool) {
        enabled = value
        UserDefaults.standard.set(value, forKey: "kyro.widgets.personal.v1")
        writeStatus()
        if value { invalidate() } else { revoke() }
    }

    func setAuthorized(_ value: Bool) {
        authorized = value
        isAuthorized = value
        writeStatus()
        if value { invalidate() } else { revoke() }
    }

    /// Tells the widget why it may have no data. Holds no personal data.
    private func writeStatus() {
        guard let directory = KyroWidgetSnapshot.container else { return }
        let sharing: KyroWidgetStatus.Sharing = !enabled ? .off : (authorized ? .on : .needsProfile)
        if KyroWidgetStatus.read(from: directory)?.sharing == sharing { return }
        try? KyroWidgetStatus(sharing: sharing, date: Date()).write(to: directory)
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Settings › Widgets › Refresh Widget Data: publish now, skipping the
    /// usual one-minute and fifteen-minute spacing, then reload timelines.
    func refreshNow() async {
        writeStatus()
        guard enabled, authorized, let directory = KyroWidgetSnapshot.container else {
            WidgetCenter.shared.reloadAllTimelines()
            return
        }
        pending?.cancel()
        pending = nil
        dirty = false
        cachedRadio = nil
        let snapshot = await makeSnapshot()
        record(snapshot, written: (try? snapshot.write(to: directory)) != nil)
        lastReload = Date()
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func record(_ snapshot: KyroWidgetSnapshot, written: Bool) {
        lastPublish = Date()
        lastWriteFailed = !written
        guard written else { return }
        lastWrite = snapshot.date
        var parts: [String] = []
        parts.append(snapshot.continuing == nil ? "no unfinished episode" : "1 unfinished episode")
        parts.append("\(snapshot.releaseCount) new")
        parts.append("\(snapshot.queue.count) up next")
        parts.append("\(snapshot.favorites.count) favorite stations")
        if snapshot.week != nil { parts.append("weekly stats") }
        lastContents = parts.joined(separator: " · ")
    }

    private func revoke() {
        pending?.cancel()
        pending = nil
        dirty = false
        cachedRadio = nil
        lastPublish = .distantPast
        if let directory = KyroWidgetSnapshot.container {
            let removed = (try? FileManager.default.removeItem(at: KyroWidgetSnapshot.url(in: directory))) != nil
            if removed { WidgetCenter.shared.reloadAllTimelines() }
        }
    }

    func invalidateRadio(visibilityChange: Bool = false) {
        radioRevision &+= 1
        if visibilityChange { revoke() }
        invalidate()
    }

    func invalidate() {
        guard enabled, authorized else { return }
        dirty = true
        guard pending == nil, let directory = KyroWidgetSnapshot.container else { return }
        let delay = max(2, KyroWidgetSnapshot.minimumPublishInterval - Date().timeIntervalSince(lastPublish))
        pending = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, self.enabled, self.authorized else { return }
            self.dirty = false
            let snapshot = await self.makeSnapshot()
            guard !Task.isCancelled, self.enabled, self.authorized else { return }
            self.lastPublish = Date()
            let written = (try? snapshot.write(to: directory)) != nil
            self.record(snapshot, written: written)
            if written, Date().timeIntervalSince(self.lastReload) >= KyroWidgetSnapshot.minimumReloadInterval {
                self.lastReload = Date()
                WidgetCenter.shared.reloadAllTimelines()
            }
            self.pending = nil
            if self.dirty { self.invalidate() }
        }
    }

    static func continuing() -> PodcastEntry? {
        let player = KyroPodcastPlayer.shared
        let library = KyroPodcastLibrary.shared
        if let current = player.current, library.progress[current.id]?.played != true { return current }
        return library.continuing().first
    }

    private static func art(_ url: URL?) -> Data? {
        guard let url else { return nil }
        // Only existing decoded variants in memory. No image or stream requests.
        let size = CGSize(width: 120, height: 120)
        guard let image = PosterImageCache.cachedVariant(of: url, for: size)?.image else { return nil }
        let config = UIGraphicsImageRendererFormat()
        config.scale = 1
        let data = UIGraphicsImageRenderer(size: size, format: config).jpegData(withCompressionQuality: 0.65) { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return data.count <= 24_000 ? data : nil
    }

    private static func episode(_ entry: PodcastEntry, badge: String? = nil, artwork: Bool = true) -> KyroWidgetSnapshot.Item {
        let saved = KyroPodcastLibrary.shared.progress[entry.id]
        let duration = saved.flatMap { $0.duration > 0 ? $0.duration : nil } ?? entry.episode.duration
        let remaining = duration.flatMap { $0.isFinite && $0 > 0 ? max(0, $0 - (saved?.position ?? 0)) : nil }
        return .init(id: token(entry.id), title: String(entry.episode.title.prefix(140)),
                     subtitle: String(entry.showTitle.prefix(100)), badge: badge,
                     artwork: artwork ? art(entry.artwork) : nil, progress: saved?.fraction, remaining: remaining)
    }

    private static func stationItem(_ station: KyroRadioStation) -> KyroWidgetSnapshot.Item {
        // Build 153: "Classic Christmas" from "Music Choice", not the raw channel name.
        .init(id: token(station.id), title: KyroStationNames.title(station),
              subtitle: KyroStationNames.source(station), artwork: art(station.favicon))
    }

    static func radioRows(favoritesPerSource: Int = 6, recentLimit: Int = 8) async -> (favorites: [KyroRadioStation], recent: [KyroRadioStation]) {
        let radio = KyroRadioLibrary.shared
        let music = KyroIPTVMusicLibrary.shared
        let iptv = await music.favoriteStations().filter { isVisible($0) }
        guard !Task.isCancelled else { return ([], []) }
        let historyLimit = max(12, recentLimit)
        let entries = Array(music.history.prefix(historyLimit))
        var history = radio.history.prefix(historyLimit).map { ($0.date, $0.station) }
        for (provider, rows) in Dictionary(grouping: entries, by: \.providerID) {
            let channels = await LiveTVService.shared.musicChannels(providerID: provider, ids: rows.map(\.channelID))
            for channel in channels {
                guard let collection = music.collection(of: channel),
                      let station = music.station(for: channel, collection: collection), isVisible(station),
                      let date = rows.first(where: { $0.channelID == channel.id })?.date else { continue }
                history.append((date, station))
            }
        }
        // Alternate sources when both have favorites, rather than hiding IPTV
        // favorites whenever there are already enough Internet Radio stations.
        let internet = radio.favorites.prefix(favoritesPerSource).map(\.station)
        let other = Array(iptv.prefix(favoritesPerSource))
        let favorites = (0..<max(internet.count, other.count)).flatMap { i in
            [internet.indices.contains(i) ? internet[i] : nil, other.indices.contains(i) ? other[i] : nil].compactMap { $0 }
        }
        return (favorites, history.sorted { $0.0 > $1.0 }.prefix(recentLimit).map { $0.1 })
    }

    static func isVisible(_ station: KyroRadioStation) -> Bool {
        guard let source = station.iptv else { return true }
        let music = KyroIPTVMusicLibrary.shared
        return music.preferences.enabled && !music.preferences.excludedProviders.contains(source.providerID)
            && LiveTVService.shared.providers.contains { $0.id == source.providerID }
            && !LiveTVCategoryPreferences.load(providerID: source.providerID).hidden.contains(source.category)
    }

    private func makeSnapshot() async -> KyroWidgetSnapshot {
        var snapshot = KyroWidgetSnapshot()
        snapshot.continuing = Self.continuing().map { Self.episode($0) }
        let releases = KyroPodcastEpisodePool.newEntries()
        snapshot.releaseCount = releases.count
        snapshot.releases = releases.prefix(4).map { Self.episode($0) }
        snapshot.queue = KyroPodcastLibrary.shared.queue.entries.prefix(4).map { Self.episode($0, badge: "Manual", artwork: false) }
        snapshot.queue += KyroPodcastAutoplayController.upcoming(count: 2).map { Self.episode($0.entry, badge: "Autoplay", artwork: false) }
        let now = Date()
        if let report = try? await PodcastActivityStore.shared.report(.week, now: now),
           let interval = report.calendar.dateInterval(of: .weekOfYear, for: now) {
            let days = (0..<7).map { offset in
                report.calendar.date(byAdding: .day, value: offset, to: interval.start)
                    .map { report.daily[PodcastActivityDay.key($0, calendar: report.calendar), default: 0] } ?? 0
            }
            snapshot.week = .init(listening: report.totals.elapsed, completed: report.completed, saved: report.totals.saved,
                                  days: days, ends: interval.end)
        }
        let revision = radioRevision
        if cachedRadio?.revision != revision || now.timeIntervalSince(cachedRadio?.date ?? .distantPast) >= 15 * 60 {
            let radio = await Self.radioRows()
            if !Task.isCancelled, revision == radioRevision {
                cachedRadio = (revision, now, radio.favorites.prefix(4).map(Self.stationItem), radio.recent.prefix(4).map(Self.stationItem))
            }
        }
        if let cachedRadio, cachedRadio.revision == radioRevision {
            snapshot.favorites = cachedRadio.favorites
            snapshot.recent = cachedRadio.recent
        }
        return snapshot
    }
}
#endif
