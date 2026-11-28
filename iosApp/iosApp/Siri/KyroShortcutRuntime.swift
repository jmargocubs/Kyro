#if os(iOS)
import Observation
import UIKit

@MainActor @Observable
final class KyroShortcutInbox {
    static let shared = KyroShortcutInbox()
    private(set) var exposeChoices = UserDefaults.standard.bool(forKey: "kyro.shortcuts.choices.v1")
    @ObservationIgnored private var pending: KyroShortcutTicket?
    @ObservationIgnored private(set) var scope: String?
    @ObservationIgnored private var choicesAllowed = false
    private(set) var guideRequest: Date?
    private(set) var continueRequest: Date?
    private(set) var internetRequest: Date?
    var problem: String?

    func setChoices(_ value: Bool) {
        exposeChoices = value
        UserDefaults.standard.set(value, forKey: "kyro.shortcuts.choices.v1")
    }

    func updateAccess(scope: String?, choicesAllowed: Bool) {
        if self.scope != scope {
            guideRequest = nil
            continueRequest = nil
            internetRequest = nil
        }
        self.scope = scope
        self.choicesAllowed = choicesAllowed
    }

    var canExposeChoices: Bool {
        exposeChoices && choicesAllowed && scope != nil && UIApplication.shared.isProtectedDataAvailable
            && ProfileLaunchPreferences.shared.behavior == .automatic
            && !ProfileLaunchPreferences.shared.requiresSelectionAfterBackground()
    }

    func submit(_ command: KyroShortcutCommand) {
        var capturedScope = scope
        // An intent can run before the root's first SwiftUI update. Only
        // capture a cold-start identity under the automatic launch policy;
        // execution still requires the root to authenticate that same profile.
        if capturedScope == nil, ProfileLaunchPreferences.shared.behavior == .automatic,
           !ProfileLaunchPreferences.shared.requiresSelectionAfterBackground() {
            let registry = ServerRegistry.shared
            capturedScope = Self.identity(server: registry.activeServerId, profile: registry.activeProfileId)
        }
        let ticket = KyroShortcutTicket(id: UUID(), command: command, scope: capturedScope, time: Date())
        pending = ticket
        SiloDeepLinkCoordinator.shared.receive(ticket.url)
    }

    func ticket(for url: URL) -> KyroShortcutTicket? {
        guard let pending, pending.accepts(url, at: Date()) else { return nil }
        return pending
    }

    func consume(_ ticket: KyroShortcutTicket) { if pending?.id == ticket.id { pending = nil } }
    func requestGuide() { guideRequest = Date() }
    func requestContinueWatching() { continueRequest = Date() }
    func requestInternetRadio() { internetRequest = Date() }
    func takeGuide() -> Bool { take(&guideRequest) }
    func takeContinueWatching() -> Bool { take(&continueRequest) }
    func takeInternetRadio() -> Bool { take(&internetRequest) }

    static func identity(server: String?, profile: String?) -> String? {
        guard let server, let profile else { return nil }
        return "\(server.count):\(server)\(profile)"
    }

    private func take(_ request: inout Date?) -> Bool {
        defer { request = nil }
        return request.map { (0..<KyroShortcutTicket.life).contains(Date().timeIntervalSince($0)) } ?? false
    }
}

@MainActor
enum KyroShortcutPlayback {
    /// Resolve at execution time; handles are not proof of current availability.
    static func run(_ command: KyroShortcutCommand, stillAllowed: @MainActor () -> Bool) async -> String? {
        guard stillAllowed() else { return nil }
        let podcast = KyroPodcastPlayer.shared
        let radio = KyroRadioPlayer.shared
        let library = KyroPodcastLibrary.shared
        let arbiter = SharedNowPlayingArbiter.shared
        let live = LiveTVService.shared
        let episodeID = podcast.current?.id, episodeState = podcast.state
        let stationID = radio.station?.id, stationState = radio.state
        let liveID = live.presentation.activeChannel?.id
        func unchanged() -> Bool {
            stillAllowed() && podcast.current?.id == episodeID && podcast.state == episodeState
                && radio.station?.id == stationID && radio.state == stationState
                && live.presentation.activeChannel?.id == liveID
        }
        func playEpisode(_ entry: PodcastEntry?) -> String? {
            guard let entry, KyroShortcutMedia.canPlay(entry) else { return "That podcast episode is no longer available." }
            if podcast.current?.id == entry.id, podcast.state == .playing || podcast.state == .loading { return nil }
            podcast.play(entry)
            return nil
        }

        switch command {
        case .open: return nil
        case .resumePodcast: return playEpisode(KyroWidgetPublisher.continuing())
        case .latest(let id):
            guard KyroShortcutInbox.shared.canExposeChoices else { return choiceUnavailable }
            let show = KyroShortcutMedia.podcasts().first { KyroShortcutMedia.id("show", $0.id) == id }
            return playEpisode(show.flatMap(KyroShortcutMedia.latest))
        case .episode(let id), .enqueue(let id):
            guard KyroShortcutInbox.shared.canExposeChoices else { return choiceUnavailable }
            guard let item = KyroShortcutMedia.episodes().first(where: { KyroShortcutMedia.id("episode", $0.id) == id }),
                  KyroShortcutMedia.canPlay(item) else { return "That podcast episode is no longer available." }
            if case .enqueue = command {
                if library.isQueued(item.id) { return nil }
                guard podcast.current?.id != item.id, library.queue.entries.count < 100 else {
                    return "The episode is already playing or Up Next is full."
                }
                library.enqueue(item, currentID: podcast.current?.id)
                return nil
            }
            return playEpisode(item)
        case .resumeRadio, .station:
            let requested: String?
            if case .station(let id) = command {
                guard KyroShortcutInbox.shared.canExposeChoices else { return choiceUnavailable }
                requested = id
            } else { requested = nil }
            let rows = await KyroShortcutMedia.radio()
            guard unchanged() else { return nil }
            if requested != nil, !KyroShortcutInbox.shared.canExposeChoices { return choiceUnavailable }
            let selected = requested.flatMap { id in
                (rows.favorites + rows.recent).first { KyroShortcutMedia.id("station", $0.id) == id }
            } ?? (requested == nil ? rows.recent.first : nil)
            guard let selected, KyroWidgetPublisher.isVisible(selected) else { return "That radio station is no longer available." }
            if radio.station?.id == selected.id {
                if radio.isActive { return nil }
                if radio.state == .paused { radio.resume(); return nil }
            }
            let favorite = requested != nil && rows.favorites.contains { $0.id == selected.id }
            let context = KyroRadioStationContext(title: favorite ? "Favorites" : "Recently Played",
                                                  stations: favorite ? rows.favorites : rows.recent)
            KyroRadioStationNavigator.shared.play(selected, in: context)
            return nil
        case .channel(let id):
            guard KyroShortcutInbox.shared.canExposeChoices else { return choiceUnavailable }
            let channels = await KyroShortcutMedia.liveFavorites()
            guard unchanged(), KyroShortcutInbox.shared.canExposeChoices else { return nil }
            guard let channel = channels.first(where: { KyroShortcutMedia.id("channel", $0.id) == id }),
                  KyroShortcutMedia.visibleLiveFavorite(channel) else { return "That favorite channel is no longer available." }
            if live.presentation.activeChannel?.id != channel.id { live.choose(channel, from: .shell) }
            return nil
        case .sleep(let minutes):
            if arbiter.isCurrentClaimant(podcast), podcast.hasSession {
                guard PodcastPreferences.sleepOptions.contains(minutes) else { return "Choose a supported podcast sleep timer duration." }
                podcast.setSleep(minutes)
            } else if arbiter.isCurrentClaimant(radio), radio.hasSession {
                guard KyroRadioSleepTimer.options.contains(minutes) else { return "Choose a supported radio sleep timer duration." }
                KyroRadioSleepTimer.shared.set(minutes: minutes)
            } else { return noAudio }
            return nil
        case .transport(let control):
            if arbiter.isCurrentClaimant(podcast), podcast.hasSession {
                switch control {
                case .pause: podcast.pause()
                case .resume: if podcast.state != .playing && podcast.state != .loading { podcast.resume() }
                case .stop: podcast.stop()
                case .skipForward: podcast.skip(Double(podcast.effectiveForward))
                case .skipBack: podcast.skip(-Double(podcast.effectiveBack))
                default: return "Station switching requires a Radio session."
                }
            } else if arbiter.isCurrentClaimant(radio), radio.hasSession {
                switch control {
                case .pause: radio.pause()
                case .resume: if !radio.isActive { radio.resume() }
                case .stop: radio.stop()
                case .previousStation, .nextStation:
                    let navigator = KyroRadioStationNavigator.shared
                    let offset = control == .previousStation ? -1 : 1
                    guard let neighbor = navigator.neighbor(offset), KyroWidgetPublisher.isVisible(neighbor) else {
                        return "No available station in that direction."
                    }
                    if let source = neighbor.iptv {
                        let channels = await live.musicChannels(providerID: source.providerID, ids: [source.channelID])
                        let music = KyroIPTVMusicLibrary.shared
                        await music.refresh()
                        guard unchanged(), arbiter.isCurrentClaimant(radio) else { return nil }
                        guard let channel = channels.first, let collection = music.collection(of: channel),
                              let item = music.station(for: channel, collection: collection), KyroWidgetPublisher.isVisible(item)
                        else { return "That radio station is no longer available." }
                        navigator.play(item, in: navigator.activeContext)
                    } else { navigator.step(offset) }
                default: return "Skipping by time requires a Podcast session."
                }
            } else { return noAudio }
            return nil
        }
    }

    private static let noAudio = "Start a Podcast or Radio session before using this audio control."
    private static let choiceUnavailable = "Allow media choices in Siri & Shortcuts settings and use an authenticated Automatic profile."
}

@MainActor
enum KyroShortcutMedia {
    static func id(_ type: String, _ id: String) -> String? {
        guard let scope = KyroShortcutInbox.shared.scope else { return nil }
        return KyroWidgetPublisher.token("shortcut:\(scope):\(type):\(id)")
    }

    static func podcasts() -> [PodcastShow] { Array(KyroPodcastLibrary.shared.shows.prefix(250)) }

    static func episodes() -> [PodcastEntry] {
        let library = KyroPodcastLibrary.shared
        var seen = Set<String>()
        return (podcasts().flatMap { library.entries(for: $0, limit: 60) } + library.queue.entries + library.retainedEntries)
            .filter { seen.insert($0.id).inserted }
    }

    static func latest(_ show: PodcastShow) -> PodcastEntry? {
        let library = KyroPodcastLibrary.shared
        return library.entries(for: show)
            .filter { library.progress[$0.id]?.played != true && canPlay($0) }
            .max { ($0.episode.published ?? .distantPast) < ($1.episode.published ?? .distantPast) }
    }

    static func canPlay(_ entry: PodcastEntry) -> Bool {
        KyroPodcastDownloads.shared.localURL(for: entry) != nil || PodcastAddress.url(entry.episode.media.absoluteString) != nil
    }

    static func radio() async -> (favorites: [KyroRadioStation], recent: [KyroRadioStation]) {
        let rows = await KyroWidgetPublisher.radioRows(favoritesPerSource: 100, recentLimit: 50)
        let library = KyroRadioLibrary.shared
        var favorites = Set<String>(), recent = Set<String>()
        return ((library.favorites.map(\.station) + rows.favorites)
            .filter { favorites.insert($0.id).inserted && KyroWidgetPublisher.isVisible($0) },
                (rows.recent + library.history.map(\.station))
            .filter { recent.insert($0.id).inserted && KyroWidgetPublisher.isVisible($0) })
    }

    static func liveFavorites() async -> [LiveTVChannel] {
        let service = LiveTVService.shared
        var result: [LiveTVChannel] = []
        for provider in service.providers.prefix(12) {
            guard !Task.isCancelled else { return [] }
            let ids = service.favoriteChannelIDs.filter { $0.hasPrefix(provider.id.uuidString + ":") }.sorted().prefix(200)
            guard !ids.isEmpty else { continue }
            let channels = await service.musicChannels(providerID: provider.id, ids: Array(ids))
            result += channels.filter { visibleLiveFavorite($0) }
        }
        return result
    }

    static func visibleLiveFavorite(_ channel: LiveTVChannel) -> Bool {
        let service = LiveTVService.shared
        guard let provider = KyroIPTVMusicLibrary.providerID(of: channel.id),
              service.providers.contains(where: { $0.id == provider }),
              service.isFavorite(channel), service.canPlay(channel) else { return false }
        return !LiveTVCategoryPreferences.load(providerID: provider).hidden.contains(channel.category)
    }
}
#endif
