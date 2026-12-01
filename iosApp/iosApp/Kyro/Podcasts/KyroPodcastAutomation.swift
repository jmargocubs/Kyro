#if os(iOS) || KYRO_PODCAST_HOST_TESTS
import Foundation
import Observation

// Build 144: autoplay, per-show preferences, automatic refresh, downloads and
// notifications, and the Discover arrangement. Settings live under their own
// key so the Build 133 library schema and the Build 142 playlist store are
// untouched; every decoder tolerates missing fields.

// MARK: - Autoplay settings

enum PodcastAutoplayMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case newer, older, newestSubscriptions, shuffleSubscriptions, off
    var id: String { rawValue }

    var title: String {
        switch self {
        case .newer: "Newer Episodes"
        case .older: "Older Episodes"
        case .newestSubscriptions: "Newest From Subscriptions"
        case .shuffleSubscriptions: "Shuffle Subscriptions"
        case .off: "Off"
        }
    }

    var summary: String {
        switch self {
        case .newer: "Continue toward newer releases of the same show."
        case .older: "Continue through progressively older episodes of the same show."
        case .newestSubscriptions: "Play the newest unplayed episode from the shows you follow."
        case .shuffleSubscriptions: "Play a recent unplayed episode from another show you follow."
        case .off: "Stop when the episode and Up Next finish."
        }
    }

    var isSameShow: Bool { self == .newer || self == .older }
}

enum PodcastAutoplayFallback: String, Codable, CaseIterable, Identifiable, Sendable {
    case newestSubscriptions, shuffleSubscriptions, stop
    var id: String { rawValue }

    var title: String {
        switch self {
        case .newestSubscriptions: "Newest From Subscriptions"
        case .shuffleSubscriptions: "Shuffle Subscriptions"
        case .stop: "Stop Playback"
        }
    }
}

struct PodcastAutoplaySettings: Codable, Equatable, Sendable {
    var mode: PodcastAutoplayMode = .newer
    var fallback: PodcastAutoplayFallback = .newestSubscriptions
    var windowDays = 14
    var skipCompleted = true
    /// The mode Off restores when autoplay is switched back on.
    var lastMode: PodcastAutoplayMode = .newer

    static let windows = [3, 7, 14, 30, 60]

    init() {}

    private enum CodingKeys: String, CodingKey { case mode, fallback, windowDays, skipCompleted, lastMode }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        mode = (try? values.decodeIfPresent(PodcastAutoplayMode.self, forKey: .mode)).flatMap { $0 } ?? .newer
        fallback = (try? values.decodeIfPresent(PodcastAutoplayFallback.self, forKey: .fallback)).flatMap { $0 } ?? .newestSubscriptions
        let window = (try? values.decodeIfPresent(Int.self, forKey: .windowDays)).flatMap { $0 } ?? 14
        windowDays = Self.windows.contains(window) ? window : 14
        skipCompleted = (try? values.decodeIfPresent(Bool.self, forKey: .skipCompleted)).flatMap { $0 } ?? true
        lastMode = (try? values.decodeIfPresent(PodcastAutoplayMode.self, forKey: .lastMode)).flatMap { $0 } ?? .newer
        if lastMode == .off { lastMode = .newer }
    }
}

// MARK: - Per-show preferences

/// Every field nil inherits the global default.
struct PodcastShowPreferences: Codable, Equatable, Sendable {
    var autoplayMode: PodcastAutoplayMode?
    var autoplayFallback: PodcastAutoplayFallback?
    var speed: Double?
    var back: Int?
    var forward: Int?
    var autoDownload: Bool?
    var notify: Bool?
    var sort: String?
    var includeInSubscriptionAutoplay: Bool?
    var keepDownloads: Int?
    // Build 145: audio and skipping overrides.
    var trimSilence: PodcastTrimSilence?
    var voiceBoost: Bool?
    var normalize: Bool?
    var skipSegments: Bool?
    var introSkip: Int?
    var outroSkip: Int?

    static let keepOptions = [1, 2, 3, 5, 10]

    /// The Build 144 fields only (the `podcasts.showPreferences` backup).
    var core: Self {
        var value = Self()
        value.autoplayMode = autoplayMode; value.autoplayFallback = autoplayFallback; value.speed = speed
        value.back = back; value.forward = forward; value.autoDownload = autoDownload; value.notify = notify
        value.sort = sort; value.includeInSubscriptionAutoplay = includeInSubscriptionAutoplay; value.keepDownloads = keepDownloads
        return value
    }

    /// The Build 145 audio fields only (the `podcasts.showAudio` backup).
    var audio: Self {
        var value = Self()
        value.trimSilence = trimSilence; value.voiceBoost = voiceBoost; value.normalize = normalize
        value.skipSegments = skipSegments; value.introSkip = introSkip; value.outroSkip = outroSkip
        return value
    }

    mutating func replaceCore(with other: Self) {
        let audio = self.audio
        self = other.core
        trimSilence = audio.trimSilence; voiceBoost = audio.voiceBoost; normalize = audio.normalize
        skipSegments = audio.skipSegments; introSkip = audio.introSkip; outroSkip = audio.outroSkip
    }

    mutating func replaceAudio(with other: Self) {
        trimSilence = other.trimSilence; voiceBoost = other.voiceBoost; normalize = other.normalize
        skipSegments = other.skipSegments; introSkip = other.introSkip; outroSkip = other.outroSkip
    }

    var isDefault: Bool { self == Self() }

    /// Out-of-range values become "inherit".
    var normalized: Self {
        var value = self
        if let speed, !PodcastPreferences.speeds.contains(speed) { value.speed = nil }
        if let back, !PodcastPreferences.skips.contains(back) { value.back = nil }
        if let forward, !PodcastPreferences.skips.contains(forward) { value.forward = nil }
        if let sort, PodcastEpisodeSortName.all.contains(sort) == false { value.sort = nil }
        if let keepDownloads, !Self.keepOptions.contains(keepDownloads) { value.keepDownloads = nil }
        if let introSkip, !PodcastAudioSettings.lengthOptions.contains(introSkip) { value.introSkip = nil }
        if let outroSkip, !PodcastAudioSettings.lengthOptions.contains(outroSkip) { value.outroSkip = nil }
        return value
    }
}

/// Episode sort names stored for a show (matching `PodcastEpisodeSort` raw values).
enum PodcastEpisodeSortName {
    static let all = ["Newest", "Oldest", "Longest", "Shortest"]
}

// MARK: - Audio and skipping settings (Build 145)

struct PodcastAudioSettings: Codable, Equatable, Sendable {
    var trimSilence: PodcastTrimSilence = .off
    var voiceBoost = false
    var normalize = false
    /// Opt-in: skip ad, sponsor and promotion segments with trusted boundaries.
    var skipSegments = false
    var segmentKinds: Set<PodcastSegmentKind> = [.ad, .sponsor]
    var introSkip = 0
    var outroSkip = 0

    static let lengthOptions = [0, 10, 15, 20, 30, 45, 60, 90, 120]

    var profile: PodcastAudioProfile { .init(trimSilence: trimSilence, voiceBoost: voiceBoost, normalize: normalize) }

    mutating func apply(_ preset: PodcastAudioPreset) {
        let profile: PodcastAudioProfile = preset == .enhancedVoice ? .enhancedVoice : .standard
        guard preset != .custom else { return }
        trimSilence = profile.trimSilence; voiceBoost = profile.voiceBoost; normalize = profile.normalize
    }

    init() {}

    private enum CodingKeys: String, CodingKey { case trimSilence, voiceBoost, normalize, skipSegments, segmentKinds, introSkip, outroSkip }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        trimSilence = (try? values.decodeIfPresent(PodcastTrimSilence.self, forKey: .trimSilence)).flatMap { $0 } ?? .off
        voiceBoost = (try? values.decodeIfPresent(Bool.self, forKey: .voiceBoost)).flatMap { $0 } ?? false
        normalize = (try? values.decodeIfPresent(Bool.self, forKey: .normalize)).flatMap { $0 } ?? false
        skipSegments = (try? values.decodeIfPresent(Bool.self, forKey: .skipSegments)).flatMap { $0 } ?? false
        let kinds = (try? values.decodeIfPresent([String].self, forKey: .segmentKinds)).flatMap { $0 }
        segmentKinds = kinds.map { Set($0.compactMap(PodcastSegmentKind.init(rawValue:))) } ?? [.ad, .sponsor]
        let intro = (try? values.decodeIfPresent(Int.self, forKey: .introSkip)).flatMap { $0 } ?? 0
        let outro = (try? values.decodeIfPresent(Int.self, forKey: .outroSkip)).flatMap { $0 } ?? 0
        introSkip = Self.lengthOptions.contains(intro) ? intro : 0
        outroSkip = Self.lengthOptions.contains(outro) ? outro : 0
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(trimSilence, forKey: .trimSilence)
        try values.encode(voiceBoost, forKey: .voiceBoost)
        try values.encode(normalize, forKey: .normalize)
        try values.encode(skipSegments, forKey: .skipSegments)
        try values.encode(segmentKinds.map(\.rawValue).sorted(), forKey: .segmentKinds)
        try values.encode(introSkip, forKey: .introSkip)
        try values.encode(outroSkip, forKey: .outroSkip)
    }
}

// MARK: - Automation settings

struct PodcastAutomationSettings: Codable, Equatable, Sendable {
    var backgroundRefresh = true
    var autoDownload = false
    var keepPerShow = 3
    var storageLimitMB = 2_048
    var notifications = false
    var notificationsSince: Date?

    static let storageOptions = [512, 1_024, 2_048, 5_120, 10_240]

    init() {}

    private enum CodingKeys: String, CodingKey { case backgroundRefresh, autoDownload, keepPerShow, storageLimitMB, notifications, notificationsSince }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        backgroundRefresh = (try? values.decodeIfPresent(Bool.self, forKey: .backgroundRefresh)).flatMap { $0 } ?? true
        autoDownload = (try? values.decodeIfPresent(Bool.self, forKey: .autoDownload)).flatMap { $0 } ?? false
        let keep = (try? values.decodeIfPresent(Int.self, forKey: .keepPerShow)).flatMap { $0 } ?? 3
        keepPerShow = PodcastShowPreferences.keepOptions.contains(keep) ? keep : 3
        let storage = (try? values.decodeIfPresent(Int.self, forKey: .storageLimitMB)).flatMap { $0 } ?? 2_048
        storageLimitMB = Self.storageOptions.contains(storage) ? storage : 2_048
        notifications = (try? values.decodeIfPresent(Bool.self, forKey: .notifications)).flatMap { $0 } ?? false
        notificationsSince = (try? values.decodeIfPresent(Date.self, forKey: .notificationsSince)).flatMap { $0 }
    }
}

// MARK: - Discover arrangement

enum PodcastDiscoverSection: String, Codable, CaseIterable, Identifiable, Sendable {
    case featured, categories, continueListening, newReleases, trending, popular, networks, collections, spotlight,
         subscriptions, latest, recommended, becauseYouListen, favoriteNetworks, discoverNew, favoriteCategories
    var id: String { rawValue }

    var title: String {
        switch self {
        case .featured: "Featured"
        case .categories: "Browse by Category"
        case .continueListening: "Continue Listening"
        case .newReleases: "New Releases"
        case .trending: "Trending"
        case .popular: "Popular"
        case .networks: "Networks"
        case .collections: "Kyro Collections"
        case .spotlight: "Today’s Collection"
        case .subscriptions: "Subscriptions"
        case .latest: "Latest Episodes"
        case .recommended: "Recommended for You"
        case .becauseYouListen: "Because You Listen To…"
        case .favoriteNetworks: "More From Your Favorite Networks"
        case .discoverNew: "Discover New Shows"
        case .favoriteCategories: "Your Favorite Categories"
        }
    }

    /// Whether the section loads public data from the network when shown.
    var usesNetwork: Bool { [.featured, .trending, .popular, .networks, .spotlight].contains(self) || (personalized && self != .favoriteCategories) }

    var personalized: Bool { Self.personalSections.contains(self) }
    static let personalSections: [Self] = [.recommended, .becauseYouListen, .favoriteNetworks, .discoverNew, .favoriteCategories]
}

struct PodcastDiscoverArrangement: Codable, Equatable, Sendable {
    static let legacyOrder = PodcastDiscoverSection.allCases.filter { !$0.personalized }
    private static let defaultOrder: [PodcastDiscoverSection] = [.recommended, .featured, .becauseYouListen, .discoverNew,
        .favoriteCategories, .categories, .continueListening, .newReleases, .trending, .popular, .favoriteNetworks,
        .networks, .collections, .spotlight, .subscriptions, .latest]
    var order: [PodcastDiscoverSection] = Self.defaultOrder
    var hidden: Set<PodcastDiscoverSection> = []

    static let standard = Self()

    /// Upgrade the untouched old default. For custom layouts, keep the old
    /// order and visibility intact and append unfamiliar sections.
    var normalized: Self {
        if hidden.isEmpty, order == Self.legacyOrder || order.isEmpty { return .standard }
        var seen = Set<PodcastDiscoverSection>()
        var value = self
        value.order = order.filter { seen.insert($0).inserted } + PodcastDiscoverSection.allCases.filter { !seen.contains($0) }
        return value
    }

    var visible: [PodcastDiscoverSection] { normalized.order.filter { !hidden.contains($0) } }

    func isVisible(_ section: PodcastDiscoverSection) -> Bool { !hidden.contains(section) }

    init() {}

    private enum CodingKeys: String, CodingKey { case order, hidden }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let order = ((try? values.decodeIfPresent([String].self, forKey: .order)) ?? nil) ?? []
        let hidden = ((try? values.decodeIfPresent([String].self, forKey: .hidden)) ?? nil) ?? []
        self.order = order.compactMap(PodcastDiscoverSection.init(rawValue:))
        self.hidden = Set(hidden.compactMap(PodcastDiscoverSection.init(rawValue:)))
        self = normalized
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(normalized.order.map(\.rawValue), forKey: .order)
        try values.encode(hidden.map(\.rawValue).sorted(), forKey: .hidden)
    }
}

// MARK: - Autoplay engine

/// Why an episode was chosen, for Up Next and the journal.
enum PodcastAutoplayReason: String, Equatable, Sendable {
    case newer, older, newest, shuffle

    var label: String {
        switch self {
        case .newer: "Next newer episode"
        case .older: "Next older episode"
        case .newest: "Newest from subscriptions"
        case .shuffle: "Shuffled from subscriptions"
        }
    }
}

struct PodcastAutoplayChoice: Equatable, Sendable {
    let entry: PodcastEntry
    let reason: PodcastAutoplayReason
}

/// Pure selection. The explicit queue is handled by the player first; this
/// only decides what plays when the queue is empty.
struct PodcastAutoplayEngine {
    var shows: [PodcastShow]
    /// Each show's cached episodes, newest first (the library's order).
    var episodes: [String: [PodcastEpisode]]
    var progress: [String: PodcastProgress]
    /// Up Next entries, episodes already played automatically this session
    /// and suggestions the listener skipped.
    var excluded: Set<String>
    var settings: PodcastAutoplaySettings
    var showPreferences: [String: PodcastShowPreferences]
    var now: Date
    var seed: UInt64
    /// Build 161: manual marks. With Skip Completed on, episodes marked played
    /// or caught up are skipped like ones finished in Kyro.
    var listening = PodcastListeningLedger()

    func mode(for showID: String) -> PodcastAutoplayMode {
        showPreferences[showID]?.autoplayMode ?? settings.mode
    }

    func fallback(for showID: String) -> PodcastAutoplayFallback {
        showPreferences[showID]?.autoplayFallback ?? settings.fallback
    }

    /// The episode to play after `current`, or nil to stop.
    func next(after current: PodcastEntry) -> PodcastAutoplayChoice? {
        let showID = current.episode.showID
        switch mode(for: showID) {
        case .off: return nil
        case .newestSubscriptions: return newest(excluding: current)
        case .shuffleSubscriptions: return shuffled(after: current)
        case .newer, .older:
            if let pick = sameShow(after: current, newer: mode(for: showID) == .newer) { return pick }
            switch fallback(for: showID) {
            case .newestSubscriptions: return newest(excluding: current)
            case .shuffleSubscriptions: return shuffled(after: current)
            case .stop: return nil
            }
        }
    }

    /// The next `count` predicted choices, each following the previous one.
    func upcoming(after current: PodcastEntry, count: Int) -> [PodcastAutoplayChoice] {
        var engine = self
        var anchor = current
        var result: [PodcastAutoplayChoice] = []
        for _ in 0..<max(0, count) {
            engine.excluded.insert(anchor.id)
            guard let choice = engine.next(after: anchor) else { break }
            result.append(choice)
            anchor = choice.entry
        }
        return result
    }

    // MARK: Rules

    private func eligible(_ episode: PodcastEpisode, current: PodcastEntry) -> Bool {
        guard episode.id != current.id, !excluded.contains(episode.id), episode.media != current.episode.media else { return false }
        if settings.skipCompleted,
           listening.kind(id: episode.id, showID: episode.showID, published: episode.published,
                          progress: progress[episode.id], isNew: false).isDone { return false }
        return true
    }

    /// One copy of each episode: the first by ID and by enclosure address.
    private func unique(_ list: [PodcastEpisode]) -> [PodcastEpisode] {
        var ids = Set<String>(), media = Set<URL>()
        return list.filter { ids.insert($0.id).inserted && media.insert($0.media).inserted }
    }

    private func entry(_ episode: PodcastEpisode) -> PodcastEntry? {
        guard let show = shows.first(where: { $0.id == episode.showID }) else { return nil }
        return PodcastEntry(episode, show: show)
    }

    func sameShow(after current: PodcastEntry, newer: Bool) -> PodcastAutoplayChoice? {
        let list = unique(episodes[current.episode.showID] ?? [])
        guard let index = list.firstIndex(where: { $0.id == current.id })
                ?? list.firstIndex(where: { $0.media == current.episode.media }) else { return nil }
        // Newest first: newer episodes sit before the current one, older after.
        let candidates = newer ? Array(list[..<index].reversed()) : Array(list[(index + 1)...])
        guard let pick = candidates.first(where: { eligible($0, current: current) }), let entry = entry(pick) else { return nil }
        return .init(entry: entry, reason: newer ? .newer : .older)
    }

    /// Recent episodes from shows included in subscription autoplay.
    private func recent(current: PodcastEntry, otherShowsOnly: Bool) -> [PodcastEpisode] {
        let oldest = now.addingTimeInterval(-Double(settings.windowDays) * 86_400)
        let latest = now.addingTimeInterval(86_400)
        var result: [PodcastEpisode] = []
        for show in shows where showPreferences[show.id]?.includeInSubscriptionAutoplay != false {
            if otherShowsOnly, show.id == current.episode.showID { continue }
            for episode in unique(episodes[show.id] ?? []) {
                // Missing dates are never "recent"; the list is newest first.
                guard let published = episode.published else { continue }
                if published < oldest { break }
                if published <= latest, eligible(episode, current: current) { result.append(episode) }
            }
        }
        return result
    }

    func newest(excluding current: PodcastEntry) -> PodcastAutoplayChoice? {
        let pick = recent(current: current, otherShowsOnly: false).max { a, b in
            let da = a.published ?? .distantPast, db = b.published ?? .distantPast
            return da != db ? da < db : a.id > b.id
        }
        return pick.flatMap(entry).map { .init(entry: $0, reason: .newest) }
    }

    func shuffled(after current: PodcastEntry) -> PodcastAutoplayChoice? {
        let pick = recent(current: current, otherShowsOnly: true).min { a, b in
            let ha = Self.rank(a.id, seed: seed), hb = Self.rank(b.id, seed: seed)
            return ha != hb ? ha < hb : a.id < b.id
        }
        return pick.flatMap(entry).map { .init(entry: $0, reason: .shuffle) }
    }

    /// A stable pseudo-random rank (FNV-1a), so predictions match playback.
    static func rank(_ id: String, seed: UInt64) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325 ^ seed
        for byte in id.utf8 { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01B3 }
        return hash
    }
}

// MARK: - Automation store

@MainActor @Observable
final class KyroPodcastAutomation {
    static let shared = KyroPodcastAutomation()
    static let key = "kyrox.podcasts.automation.v1"
    static let maxNotified = 600

    struct RefreshStatus: Codable, Equatable, Sendable {
        var lastSuccess: Date?
        var lastAttempt: Date?
        var failures: [String: String] = [:]
        var running = false

        private enum CodingKeys: String, CodingKey { case lastSuccess, lastAttempt, failures }
        init() {}
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            lastSuccess = (try? values.decodeIfPresent(Date.self, forKey: .lastSuccess)).flatMap { $0 }
            lastAttempt = (try? values.decodeIfPresent(Date.self, forKey: .lastAttempt)).flatMap { $0 }
            failures = (try? values.decodeIfPresent([String: String].self, forKey: .failures)).flatMap { $0 } ?? [:]
        }
    }

    private struct State: Codable {
        var autoplay = PodcastAutoplaySettings()
        var automation = PodcastAutomationSettings()
        var shows: [String: PodcastShowPreferences] = [:]
        var discover = PodcastDiscoverArrangement()
        var personalizedDiscover = true
        var refresh = RefreshStatus()
        var autoDownloaded: [String] = []
        var notified: [String] = []
        var audio = PodcastAudioSettings()
        var timeSaved: Double = 0

        init() {}
        private enum CodingKeys: String, CodingKey { case autoplay, automation, shows, discover, personalizedDiscover, refresh, autoDownloaded, notified, audio, timeSaved }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            autoplay = (try? values.decodeIfPresent(PodcastAutoplaySettings.self, forKey: .autoplay)).flatMap { $0 } ?? .init()
            automation = (try? values.decodeIfPresent(PodcastAutomationSettings.self, forKey: .automation)).flatMap { $0 } ?? .init()
            shows = ((try? values.decodeIfPresent([String: PodcastShowPreferences].self, forKey: .shows)).flatMap { $0 } ?? [:])
                .mapValues(\.normalized).filter { !$0.value.isDefault }
            discover = (try? values.decodeIfPresent(PodcastDiscoverArrangement.self, forKey: .discover)).flatMap { $0 } ?? .init()
            personalizedDiscover = (try? values.decodeIfPresent(Bool.self, forKey: .personalizedDiscover)) ?? true
            refresh = (try? values.decodeIfPresent(RefreshStatus.self, forKey: .refresh)).flatMap { $0 } ?? .init()
            autoDownloaded = (try? values.decodeIfPresent([String].self, forKey: .autoDownloaded)).flatMap { $0 } ?? []
            notified = (try? values.decodeIfPresent([String].self, forKey: .notified)).flatMap { $0 } ?? []
            audio = (try? values.decodeIfPresent(PodcastAudioSettings.self, forKey: .audio)).flatMap { $0 } ?? .init()
            timeSaved = (try? values.decodeIfPresent(Double.self, forKey: .timeSaved)).flatMap { $0 } ?? 0
        }
    }

    private(set) var autoplay: PodcastAutoplaySettings
    private(set) var automation: PodcastAutomationSettings
    private(set) var showPreferences: [String: PodcastShowPreferences]
    private(set) var discover: PodcastDiscoverArrangement
    private(set) var personalizedDiscover: Bool
    private(set) var refresh: RefreshStatus
    /// Episodes this build downloaded automatically; only these are cleaned up.
    private(set) var autoDownloaded: Set<String>
    private(set) var audio: PodcastAudioSettings
    /// Listening time saved by Trim Silence and skipping, in seconds.
    private(set) var timeSaved: Double
    /// Suggestions skipped and episodes autoplay started, this session only.
    private(set) var dismissed: Set<String> = []
    private(set) var history: [String] = []
    @ObservationIgnored private(set) var notified: [String]
    @ObservationIgnored let seed: UInt64
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, seed: UInt64 = UInt64.random(in: 1...UInt64.max)) {
        self.defaults = defaults
        self.seed = seed
        let state = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
        autoplay = state.autoplay
        automation = state.automation
        showPreferences = state.shows
        discover = state.discover.normalized
        personalizedDiscover = state.personalizedDiscover
        refresh = state.refresh
        autoDownloaded = Set(state.autoDownloaded)
        notified = state.notified
        audio = state.audio
        timeSaved = state.timeSaved.isFinite ? max(0, state.timeSaved) : 0
    }

    // MARK: Audio and skipping (Build 145)

    func updateAudio(_ change: (inout PodcastAudioSettings) -> Void) {
        var value = audio
        change(&value)
        if !PodcastAudioSettings.lengthOptions.contains(value.introSkip) { value.introSkip = 0 }
        if !PodcastAudioSettings.lengthOptions.contains(value.outroSkip) { value.outroSkip = 0 }
        guard value != audio else { return }
        audio = value
        persist()
    }

    /// The show's own audio choices over the global defaults.
    func audioProfile(for showID: String?) -> PodcastAudioProfile {
        let prefs = showID.map(preferences(for:)) ?? .init()
        return .init(trimSilence: prefs.trimSilence ?? audio.trimSilence, voiceBoost: prefs.voiceBoost ?? audio.voiceBoost,
                     normalize: prefs.normalize ?? audio.normalize)
    }

    func skipPolicy(for showID: String?) -> PodcastSkipPolicy {
        let prefs = showID.map(preferences(for:)) ?? .init()
        return .init(segmentsEnabled: prefs.skipSegments ?? audio.skipSegments, kinds: audio.segmentKinds,
                     intro: Double(prefs.introSkip ?? audio.introSkip), outro: Double(prefs.outroSkip ?? audio.outroSkip))
    }

    /// Batched by the player (on pause and every few minutes), never per tick.
    func addTimeSaved(_ seconds: Double) {
        guard seconds.isFinite, seconds > 0 else { return }
        timeSaved += seconds
        persist()
    }

    func resetTimeSaved() { timeSaved = 0; persist() }

    // MARK: Autoplay

    func updateAutoplay(_ change: (inout PodcastAutoplaySettings) -> Void) {
        var value = autoplay
        change(&value)
        if !PodcastAutoplaySettings.windows.contains(value.windowDays) { value.windowDays = 14 }
        if value.mode != .off { value.lastMode = value.mode }
        guard value != autoplay else { return }
        autoplay = value
        persist()
    }

    var isAutoplayOn: Bool { autoplay.mode != .off }

    func setAutoplay(on: Bool) {
        updateAutoplay { $0.mode = on ? $0.lastMode : .off }
    }

    func engine(shows: [PodcastShow], episodes: [String: [PodcastEpisode]], progress: [String: PodcastProgress],
                queue: [String], listening: PodcastListeningLedger = .init(), now: Date = Date()) -> PodcastAutoplayEngine {
        PodcastAutoplayEngine(shows: shows, episodes: episodes, progress: progress,
                              excluded: dismissed.union(history).union(queue), settings: autoplay,
                              showPreferences: showPreferences, now: now, seed: seed, listening: listening)
    }

    /// An episode autoplay started; never chosen again this session.
    func noteAutoplayed(_ id: String) {
        history.append(id)
        if history.count > 300 { history.removeFirst(history.count - 300) }
    }

    func dismissSuggestion(_ id: String) { dismissed.insert(id) }
    func restoreSuggestions() { dismissed = [] }

    // MARK: Show preferences

    func preferences(for showID: String) -> PodcastShowPreferences { showPreferences[showID] ?? .init() }

    func updateShow(_ showID: String, _ change: (inout PodcastShowPreferences) -> Void) {
        var value = preferences(for: showID)
        change(&value)
        value = value.normalized
        guard value != preferences(for: showID) else { return }
        showPreferences[showID] = value.isDefault ? nil : value
        persist()
    }

    func resetShow(_ showID: String) {
        guard showPreferences.removeValue(forKey: showID) != nil else { return }
        persist()
    }

    func forget(showsNotIn subscribed: Set<String>) {
        let kept = showPreferences.filter { subscribed.contains($0.key) }
        guard kept.count != showPreferences.count else { return }
        showPreferences = kept
        persist()
    }

    /// Replaces preferences for the given shows (backup restore); others stay.
    func replaceShowPreferences(_ incoming: [String: PodcastShowPreferences], replacing: Set<String>) {
        var value = showPreferences.filter { !replacing.contains($0.key) }
        for (id, prefs) in incoming where !prefs.normalized.isDefault { value[id] = prefs.normalized }
        guard value != showPreferences else { return }
        showPreferences = value
        persist()
    }

    /// Build 145: merges one backup projection into the shows in `scope`,
    /// keeping fields the other projection owns.
    func mergeShowPreferences(_ incoming: [String: PodcastShowPreferences], scope: Set<String>,
                              apply: (inout PodcastShowPreferences, PodcastShowPreferences) -> Void) {
        var value = showPreferences
        for id in scope.union(incoming.keys) {
            var prefs = value[id] ?? .init()
            apply(&prefs, incoming[id] ?? .init())
            prefs = prefs.normalized
            value[id] = prefs.isDefault ? nil : prefs
        }
        guard value != showPreferences else { return }
        showPreferences = value
        persist()
    }

    // Effective values.
    func autoDownload(for showID: String) -> Bool { preferences(for: showID).autoDownload ?? automation.autoDownload }
    func notifies(for showID: String) -> Bool { preferences(for: showID).notify ?? automation.notifications }
    func keepDownloads(for showID: String) -> Int { preferences(for: showID).keepDownloads ?? automation.keepPerShow }

    // MARK: Automation

    func updateAutomation(_ change: (inout PodcastAutomationSettings) -> Void, now: Date = Date()) {
        var value = automation
        change(&value)
        if !PodcastShowPreferences.keepOptions.contains(value.keepPerShow) { value.keepPerShow = 3 }
        if !PodcastAutomationSettings.storageOptions.contains(value.storageLimitMB) { value.storageLimitMB = 2_048 }
        // Notify only for episodes released after notifications were enabled.
        if value.notifications, !automation.notifications || value.notificationsSince == nil { value.notificationsSince = now }
        if !value.notifications { value.notificationsSince = nil }
        guard value != automation else { return }
        automation = value
        persist()
    }

    func markAutoDownloaded(_ id: String) {
        guard autoDownloaded.insert(id).inserted else { return }
        if autoDownloaded.count > 2_000 { autoDownloaded = Set(autoDownloaded.prefix(2_000)) }
        persist()
    }

    func unmarkAutoDownloaded(_ id: String) {
        guard autoDownloaded.remove(id) != nil else { return }
        persist()
    }

    /// Returns the IDs not notified before and records them.
    func claimNotifications(_ ids: [String]) -> [String] {
        let known = Set(notified)
        let fresh = ids.filter { !known.contains($0) }
        guard !fresh.isEmpty else { return [] }
        notified.append(contentsOf: fresh)
        if notified.count > Self.maxNotified { notified.removeFirst(notified.count - Self.maxNotified) }
        persist()
        return fresh
    }

    // MARK: Discover

    func updateDiscover(_ change: (inout PodcastDiscoverArrangement) -> Void) {
        var value = discover
        change(&value)
        value = value.normalized
        guard value != discover else { return }
        discover = value
        persist()
    }

    func resetDiscover() { updateDiscover { $0 = .standard } }

    func setPersonalizedDiscover(_ enabled: Bool) {
        guard enabled != personalizedDiscover else { return }
        personalizedDiscover = enabled
        persist()
    }

    // MARK: Refresh status

    func refreshStarted(now: Date = Date()) {
        refresh.running = true
        refresh.lastAttempt = now
    }

    func refreshFinished(attempted: Int, failures: [String: String], now: Date = Date()) {
        refresh.running = false
        refresh.failures = failures
        if attempted > 0, failures.count < attempted { refresh.lastSuccess = now }
        persist()
    }

    // MARK: Persistence

    private func persist() {
        var state = State()
        state.autoplay = autoplay
        state.automation = automation
        state.shows = showPreferences
        state.discover = discover
        state.personalizedDiscover = personalizedDiscover
        state.refresh = refresh
        state.autoDownloaded = Array(autoDownloaded).sorted()
        state.notified = notified
        state.audio = audio
        state.timeSaved = timeSaved
        if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: Self.key) }
    }
}

// MARK: - Automatic downloads planning

enum PodcastDownloadPlanner {
    /// New episodes to fetch for one show, newest first, up to `keep`.
    static func toDownload(_ newest: [PodcastEntry], keep: Int, downloaded: (PodcastEntry) -> Bool,
                           busy: (PodcastEntry) -> Bool) -> [PodcastEntry] {
        let wanted = Array(newest.prefix(max(0, keep)))
        return wanted.filter { !downloaded($0) && !busy($0) }
    }

    /// Automatic downloads to remove for one show: played ones, and any beyond
    /// the newest `keep`. Saved, playing and manually downloaded episodes stay.
    static func toRemove(_ downloads: [PodcastEntry], keep: Int, automatic: Set<String>, saved: Set<String>,
                         playing: String?, played: (PodcastEntry) -> Bool) -> [PodcastEntry] {
        let candidates = downloads
            .filter { automatic.contains($0.id) && !saved.contains($0.id) && $0.id != playing }
            .sorted { ($0.episode.published ?? .distantPast) > ($1.episode.published ?? .distantPast) }
        return candidates.enumerated().filter { index, entry in played(entry) || index >= keep }.map(\.element)
    }
}

// MARK: - Settings Backup

/// Global autoplay, automation, the Discover arrangement and per-show preferences.
enum KyroPodcastAutomationBackup {
    private struct InvalidValue: Error {}
    static let maxShows = 60

    @MainActor
    static func make(automation: KyroPodcastAutomation, library: KyroPodcastLibrary) -> [BackupSetting] {
        [
            BackupSetting(id: "podcasts.autoplay", group: .podcasts, title: "Podcast autoplay",
                validate: { autoplay($0) != nil }, read: { autoplayValue(automation.autoplay) },
                write: {
                    guard let value = autoplay($0) else { throw InvalidValue() }
                    automation.updateAutoplay { $0 = value }
                }, label: { autoplay($0)?.mode.title ?? "Custom" }),
            BackupSetting(id: "podcasts.automation", group: .podcasts, title: "Podcast refresh, downloads and notifications",
                validate: { automationSettings($0) != nil }, read: { automationValue(automation.automation) },
                write: {
                    guard let value = automationSettings($0) else { throw InvalidValue() }
                    automation.updateAutomation { current in
                        let since = current.notificationsSince
                        current = value
                        current.notificationsSince = since
                    }
                }, label: { value in
                    guard let value = automationSettings(value) else { return "Custom" }
                    return value.autoDownload ? "Automatic downloads on" : "Automatic downloads off"
                }),
            BackupSetting(id: "podcasts.discoverLayout", group: .podcasts, title: "Podcast Discover layout",
                validate: { arrangement($0) != nil }, read: { arrangementValue(automation.discover) },
                write: {
                    guard let value = arrangement($0) else { throw InvalidValue() }
                    automation.updateDiscover { $0 = value }
                }, label: { "\(arrangement($0)?.visible.count ?? 0) sections shown" }),
            BackupSetting(id: "podcasts.personalizedDiscover", group: .podcasts, title: "Personalized podcast discovery",
                validate: { if case .bool = $0 { true } else { false } },
                read: { .bool(automation.personalizedDiscover) },
                write: {
                    guard case .bool(let value) = $0 else { throw InvalidValue() }
                    automation.setPersonalizedDiscover(value)
                }, label: { if case .bool(true) = $0 { "On" } else { "Off" } }),
            BackupSetting(id: "podcasts.showPreferences", group: .podcasts, title: "Podcast show preferences",
                validate: { showRows($0) != nil },
                read: { showValue(automation.showPreferences, shows: library.shows) },
                write: {
                    guard let rows = showRows($0) else { throw InvalidValue() }
                    var incoming: [String: PodcastShowPreferences] = [:]
                    for (portable, prefs) in rows {
                        let local = library.shows.first { KyroPodcastDiscoveryBackup.identity($0) == portable }?.id ?? portable
                        incoming[local] = prefs
                    }
                    automation.mergeShowPreferences(incoming, scope: portableShows(automation, library)) { $0.replaceCore(with: $1) }
                }, label: { "\(showRows($0)?.count ?? 0) shows" }),
            // Build 145.
            BackupSetting(id: "podcasts.audio", group: .podcasts, title: "Podcast audio and skipping",
                validate: { audioSettings($0) != nil }, read: { audioValue(automation.audio) },
                write: {
                    guard let value = audioSettings($0) else { throw InvalidValue() }
                    automation.updateAudio { $0 = value }
                }, label: { value in
                    guard let settings = audioSettings(value) else { return "Custom" }
                    return PodcastAudioPreset.matching(settings.profile).title + (settings.skipSegments ? ", skipping on" : "")
                }),
            BackupSetting(id: "podcasts.showAudio", group: .podcasts, title: "Podcast show audio and skipping",
                validate: { showAudioRows($0) != nil },
                read: { showAudioValue(automation.showPreferences, shows: library.shows) },
                write: {
                    guard let rows = showAudioRows($0) else { throw InvalidValue() }
                    var incoming: [String: PodcastShowPreferences] = [:]
                    for (portable, prefs) in rows {
                        let local = library.shows.first { KyroPodcastDiscoveryBackup.identity($0) == portable }?.id ?? portable
                        incoming[local] = prefs
                    }
                    automation.mergeShowPreferences(incoming, scope: portableShows(automation, library)) { $0.replaceAudio(with: $1) }
                }, label: { "\(showAudioRows($0)?.count ?? 0) shows" })
        ]
    }

    /// Shows a backup can describe; private feeds keep their own preferences.
    @MainActor
    private static func portableShows(_ automation: KyroPodcastAutomation, _ library: KyroPodcastLibrary) -> Set<String> {
        Set(automation.showPreferences.keys.filter { id in
            library.shows.first { $0.id == id }.map { KyroPodcastDiscoveryBackup.identity($0) != nil }
                ?? KyroPodcastDiscoveryBackup.isHash(Substring(id))
        })
    }

    // MARK: Audio (Build 145)

    static func audioValue(_ value: PodcastAudioSettings) -> BackupValue {
        .record(["trim": .string(value.trimSilence.rawValue), "voice": .bool(value.voiceBoost), "normalize": .bool(value.normalize),
                 "skip": .bool(value.skipSegments), "kinds": .string(value.segmentKinds.map(\.rawValue).sorted().joined(separator: ",")),
                 "intro": .int(value.introSkip), "outro": .int(value.outroSkip)])
    }

    static func audioSettings(_ value: BackupValue) -> PodcastAudioSettings? {
        guard case .record(let r) = value, Set(r.keys) == ["trim", "voice", "normalize", "skip", "kinds", "intro", "outro"],
              case .string(let trim) = r["trim"], let trimValue = PodcastTrimSilence(rawValue: trim),
              case .bool(let voice) = r["voice"], case .bool(let normalize) = r["normalize"], case .bool(let skip) = r["skip"],
              case .string(let kindsText) = r["kinds"], case .int(let intro) = r["intro"], case .int(let outro) = r["outro"],
              PodcastAudioSettings.lengthOptions.contains(intro), PodcastAudioSettings.lengthOptions.contains(outro) else { return nil }
        let raw = kindsText.isEmpty ? [] : kindsText.split(separator: ",").map(String.init)
        let kinds = raw.compactMap(PodcastSegmentKind.init(rawValue:))
        guard kinds.count == raw.count, Set(kinds).count == kinds.count else { return nil }
        var settings = PodcastAudioSettings()
        settings.trimSilence = trimValue; settings.voiceBoost = voice; settings.normalize = normalize
        settings.skipSegments = skip; settings.segmentKinds = Set(kinds); settings.introSkip = intro; settings.outroSkip = outro
        return settings
    }

    /// "portable|trim|voice|normalize|skip|intro|outro", empty = inherit.
    static func showAudioValue(_ prefs: [String: PodcastShowPreferences], shows: [PodcastShow]) -> BackupValue {
        func flag(_ value: Bool?) -> String { value.map { $0 ? "1" : "0" } ?? "" }
        let rows: [String] = prefs.compactMap { id, value -> String? in
            let audio = value.audio
            guard !audio.isDefault else { return nil }
            let portable: String?
            if let show = shows.first(where: { $0.id == id }) { portable = KyroPodcastDiscoveryBackup.identity(show) }
            else { portable = KyroPodcastDiscoveryBackup.isHash(Substring(id)) ? id : nil }
            guard let portable else { return nil }
            return [portable, audio.trimSilence?.rawValue ?? "", flag(audio.voiceBoost), flag(audio.normalize),
                    flag(audio.skipSegments), audio.introSkip.map(String.init) ?? "", audio.outroSkip.map(String.init) ?? ""]
                .joined(separator: "|")
        }.sorted()
        return .array(rows.prefix(maxShows).map { .string($0) })
    }

    static func showAudioRows(_ value: BackupValue) -> [(String, PodcastShowPreferences)]? {
        guard case .array(let rows) = value, rows.count <= maxShows else { return nil }
        var seen = Set<String>()
        var result: [(String, PodcastShowPreferences)] = []
        for row in rows {
            guard case .string(let text) = row, !SettingsBackupSafety.isSuspiciousValue(row) else { return nil }
            let parts = text.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 7, KyroPodcastDiscoveryBackup.isHash(Substring(parts[0])), seen.insert(parts[0]).inserted else { return nil }
            func flag(_ text: String) -> Bool?? { text.isEmpty ? .some(nil) : text == "1" ? .some(true) : text == "0" ? .some(false) : nil }
            func number(_ text: String) -> Int?? { text.isEmpty ? .some(nil) : Int(text).map { .some($0) } }
            var prefs = PodcastShowPreferences()
            if !parts[1].isEmpty { guard let trim = PodcastTrimSilence(rawValue: parts[1]) else { return nil }; prefs.trimSilence = trim }
            guard let voice = flag(parts[2]), let normalize = flag(parts[3]), let skip = flag(parts[4]),
                  let intro = number(parts[5]), let outro = number(parts[6]) else { return nil }
            prefs.voiceBoost = voice; prefs.normalize = normalize; prefs.skipSegments = skip
            prefs.introSkip = intro; prefs.outroSkip = outro
            guard prefs.normalized == prefs, !prefs.isDefault else { return nil }
            result.append((parts[0], prefs))
        }
        return result
    }

    // MARK: Autoplay

    static func autoplayValue(_ value: PodcastAutoplaySettings) -> BackupValue {
        .record(["mode": .string(value.mode.rawValue), "fallback": .string(value.fallback.rawValue),
                 "window": .int(value.windowDays), "skip": .bool(value.skipCompleted)])
    }

    static func autoplay(_ value: BackupValue) -> PodcastAutoplaySettings? {
        guard case .record(let r) = value, Set(r.keys) == ["mode", "fallback", "window", "skip"],
              case .string(let mode) = r["mode"], let parsedMode = PodcastAutoplayMode(rawValue: mode),
              case .string(let fallback) = r["fallback"], let parsedFallback = PodcastAutoplayFallback(rawValue: fallback),
              case .int(let window) = r["window"], PodcastAutoplaySettings.windows.contains(window),
              case .bool(let skip) = r["skip"] else { return nil }
        var settings = PodcastAutoplaySettings()
        settings.mode = parsedMode
        settings.fallback = parsedFallback
        settings.windowDays = window
        settings.skipCompleted = skip
        return settings
    }

    // MARK: Automation

    static func automationValue(_ value: PodcastAutomationSettings) -> BackupValue {
        .record(["background": .bool(value.backgroundRefresh), "downloads": .bool(value.autoDownload),
                 "keep": .int(value.keepPerShow), "storage": .int(value.storageLimitMB), "notify": .bool(value.notifications)])
    }

    static func automationSettings(_ value: BackupValue) -> PodcastAutomationSettings? {
        guard case .record(let r) = value, Set(r.keys) == ["background", "downloads", "keep", "storage", "notify"],
              case .bool(let background) = r["background"], case .bool(let downloads) = r["downloads"],
              case .int(let keep) = r["keep"], PodcastShowPreferences.keepOptions.contains(keep),
              case .int(let storage) = r["storage"], PodcastAutomationSettings.storageOptions.contains(storage),
              case .bool(let notify) = r["notify"] else { return nil }
        var settings = PodcastAutomationSettings()
        settings.backgroundRefresh = background
        settings.autoDownload = downloads
        settings.keepPerShow = keep
        settings.storageLimitMB = storage
        settings.notifications = notify
        return settings
    }

    // MARK: Discover

    static func arrangementValue(_ value: PodcastDiscoverArrangement) -> BackupValue {
        .array(value.normalized.order.map { .string((value.hidden.contains($0) ? "-" : "") + $0.rawValue) })
    }

    static func arrangement(_ value: BackupValue) -> PodcastDiscoverArrangement? {
        guard case .array(let rows) = value,
              rows.count == PodcastDiscoverSection.allCases.count || rows.count == PodcastDiscoverArrangement.legacyOrder.count else { return nil }
        var result = PodcastDiscoverArrangement()
        result.order = []
        for row in rows {
            guard case .string(let text) = row else { return nil }
            let hidden = text.hasPrefix("-")
            guard let section = PodcastDiscoverSection(rawValue: hidden ? String(text.dropFirst()) : text),
                  !result.order.contains(section) else { return nil }
            result.order.append(section)
            if hidden { result.hidden.insert(section) }
        }
        if rows.count == PodcastDiscoverArrangement.legacyOrder.count,
           Set(result.order) != Set(PodcastDiscoverArrangement.legacyOrder) { return nil }
        return result.normalized
    }

    // MARK: Show preferences

    /// "portable|mode|fallback|speed|back|forward|download|notify|sort|include|keep", empty = inherit.
    static func showValue(_ prefs: [String: PodcastShowPreferences], shows: [PodcastShow]) -> BackupValue {
        let rows: [String] = prefs.compactMap { id, value -> String? in
            let portable: String?
            if let show = shows.first(where: { $0.id == id }) { portable = KyroPodcastDiscoveryBackup.identity(show) }
            else { portable = KyroPodcastDiscoveryBackup.isHash(Substring(id)) ? id : nil }
            guard let portable, !value.core.isDefault else { return nil }
            return row(portable, value.core)
        }.sorted()
        return .array(rows.prefix(maxShows).map { .string($0) })
    }

    static func row(_ id: String, _ value: PodcastShowPreferences) -> String {
        func flag(_ value: Bool?) -> String { value.map { $0 ? "1" : "0" } ?? "" }
        return [id, value.autoplayMode?.rawValue ?? "", value.autoplayFallback?.rawValue ?? "",
                value.speed.map { String(Int(($0 * 100).rounded())) } ?? "", value.back.map(String.init) ?? "",
                value.forward.map(String.init) ?? "", flag(value.autoDownload), flag(value.notify), value.sort ?? "",
                flag(value.includeInSubscriptionAutoplay), value.keepDownloads.map(String.init) ?? ""].joined(separator: "|")
    }

    static func showRows(_ value: BackupValue) -> [(String, PodcastShowPreferences)]? {
        guard case .array(let rows) = value, rows.count <= maxShows else { return nil }
        var seen = Set<String>()
        var result: [(String, PodcastShowPreferences)] = []
        for row in rows {
            guard case .string(let text) = row, !SettingsBackupSafety.isSuspiciousValue(row) else { return nil }
            let parts = text.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 11, KyroPodcastDiscoveryBackup.isHash(Substring(parts[0])), seen.insert(parts[0]).inserted else { return nil }
            func flag(_ text: String) -> Bool?? { text.isEmpty ? .some(nil) : text == "1" ? .some(true) : text == "0" ? .some(false) : nil }
            func number(_ text: String) -> Int?? { text.isEmpty ? .some(nil) : Int(text).map { .some($0) } }
            var prefs = PodcastShowPreferences()
            if !parts[1].isEmpty { guard let mode = PodcastAutoplayMode(rawValue: parts[1]) else { return nil }; prefs.autoplayMode = mode }
            if !parts[2].isEmpty { guard let fallback = PodcastAutoplayFallback(rawValue: parts[2]) else { return nil }; prefs.autoplayFallback = fallback }
            guard let speed = number(parts[3]), let back = number(parts[4]), let forward = number(parts[5]),
                  let download = flag(parts[6]), let notify = flag(parts[7]), let include = flag(parts[9]),
                  let keep = number(parts[10]) else { return nil }
            prefs.speed = speed.map { Double($0) / 100 }
            prefs.back = back
            prefs.forward = forward
            prefs.autoDownload = download
            prefs.notify = notify
            prefs.sort = parts[8].isEmpty ? nil : parts[8]
            prefs.includeInSubscriptionAutoplay = include
            prefs.keepDownloads = keep
            guard prefs.normalized == prefs, !prefs.isDefault else { return nil }
            result.append((parts[0], prefs))
        }
        return result
    }
}
#endif
