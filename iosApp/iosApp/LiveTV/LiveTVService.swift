import Foundation
import Observation
import CryptoKit

/// One memoized channel-to-guide match and the channel fields it was computed from.
struct LiveTVChannelKeyMemo {
    let guideID: String?
    let name: String
    let key: String?
}

enum LiveTVImportStage: Equatable {
    case connecting, downloading, importing, categories, guide, saving, ready, failed, cancelled
}

struct LiveTVImportProgress: Equatable {
    let providerID: UUID
    let providerName: String
    var stage: LiveTVImportStage = .connecting
    var count = LiveTVImportCount(processed: 0, total: nil, accepted: 0)
    var message: String?
    /// Only first-time setup (typed or iPhone-paired) uses the full-screen setup experience.
    /// Manual and automatic refreshes of an existing provider use compact in-page progress.
    var presentation: LiveTVImportPresentation = .compact
    var isTerminal: Bool { stage == .ready || stage == .failed || stage == .cancelled }
    var isOnboarding: Bool { presentation == .onboarding }
}

enum LiveTVImportPresentation: Equatable {
    case onboarding, compact
}

@MainActor
@Observable
final class LiveTVService {
    static let shared = LiveTVService()

    private(set) var providers: [LiveTVProvider] = []
    private(set) var selectedProviderID: UUID?
    private(set) var isLoading = false
    private(set) var importProgress: LiveTVImportProgress?
    private(set) var errorMessage: String?
    /// Soft notice for a successful import that hit the channel cap. Distinct from hard `errorMessage`
    /// failures such as an oversized playlist download.
    private(set) var catalogNotice: String?
    private(set) var guideMessage: String?
    private(set) var isGuideStale = false
    /// True while a guide download for the selected playlist is in progress.
    private(set) var isGuideLoading = false
    /// Changes whenever a full guide, provider, or source state changes, so views can drop
    /// derived layout. Single-channel short-guide publications use `guideChannelRevisions`.
    private(set) var guideRevision = 0
    /// Per-channel revisions let guide cells invalidate only the row whose short guide changed.
    /// IDs are provider-qualified, so switching providers cannot reuse a token accidentally.
    private(set) var guideChannelRevisions: [String: Int] = [:]
    /// Changes whenever a provider's guide index is installed, replaced or removed, including
    /// short-guide overlays, which leave `guideRevision` alone. Program search keys on it.
    private(set) var guideGenerations = EPGGuideGenerations()
    private(set) var favoriteChannelIDs = Set<String>()
    private(set) var recentlyWatchedRecords: [LiveTVRecentChannel] = []
    private(set) var channelCatalogRevision = 0
    private(set) var homeFavoriteChannels: [LiveTVChannel] = []
    private(set) var homeRecentChannels: [LiveTVChannel] = []
    private(set) var homeUpNext: [LiveTVUpNextItem] = []

    private var channelCatalogs: [UUID: [LiveTVChannel]] = [:]
    private var guideIndexes: [UUID: EPGIndex] = [:]
    private var categoryCatalogs: [UUID: [String]] = [:]
    /// Bumps whenever SQLite-backed guide listings finish loading, so channel rows read fresh data.
    private(set) var guideResidencyRevision = 0
    /// Channel → guide key for the installed guides. A channel without a guide-ID match is matched
    /// by its folded display name (12.8 µs per fold measured on an M2), and every guide row asked
    /// twice per build. Each entry remembers the guide ID and name it was computed from; the whole
    /// memo is dropped whenever any guide index is installed, replaced or removed.
    @ObservationIgnored private var channelKeyMemo: [String: LiveTVChannelKeyMemo] = [:]
    /// Newest requests load first; see `LiveTVGuideResidencyQueue`.
    @ObservationIgnored private var residencyPending = LiveTVGuideResidencyQueue()
    @ObservationIgnored private var residencyProviderID: UUID?
    @ObservationIgnored private var residencyGuideID: UUID?
    @ObservationIgnored private var residencyFailed = Set<String>()
    @ObservationIgnored private var residencyInFlight = Set<String>()
    @ObservationIgnored private var residencyTask: Task<Void, Never>?
    @ObservationIgnored private var pendingStartupTraces: [String: LiveTVStartupTrace] = [:]
#if DEBUG
    @ObservationIgnored var residencyPrefetchHookForTesting: (@Sendable (EPGIndex, [String]) async -> Void)?
#endif
    private static let warmGuideChannels = 96
    private static let residencyBatch = 64
    private var shortEPGInFlight = Set<String>()
    private var shortEPGFreshUntil: [String: Date] = [:]
    private let shortEPGNow: () -> Date
    private let defaults: UserDefaults
    #if os(tvOS)
    @ObservationIgnored private lazy var smartStreamHistory = TVSmartStreamHistory(defaults: defaults)
    /// Experimental 8: bumped on every stored play observation, so open stream cards (Alternate
    /// Feeds, Sports streams) re-read their summaries when a real measurement arrives.
    private(set) var smartStreamRevision = 0
    #endif
    private let secretStore: LiveTVSecretStore
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private let epg: EPGService
    /// Backend selected when this service was created. Internal preference changes take effect on
    /// the next app launch, never midway through a guide session.
    var activeEPGStorageMode: EPGStorageMode { epg.storage }
    @ObservationIgnored private let channelSnapshotStore: LiveTVChannelSnapshotStore
    @ObservationIgnored private let recentHistoryStore: LiveTVRecentHistoryStore
    /// The one playlist download in flight. Removing its provider cancels it and clears this, so a
    /// late result can no longer be applied.
    @ObservationIgnored private var playlistRefresh: (providerID: UUID, token: UUID, task: Task<LiveTVCachedCatalog, Error>)?
    /// Cached channel and guide restores, kept after they finish so each provider is read from disk once.
    @ObservationIgnored private var cacheRestores: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var guideCacheOrphanSweep: Task<Void, Never>?
    @ObservationIgnored private var homePreviewTask: Task<Void, Never>?
    @ObservationIgnored private var homePreviewWork: Task<LiveTVHomeChannelPreview.Result, Never>?
    @ObservationIgnored private var homePreviewGeneration = 0
    /// Provider whose previews are currently published; nil while they are empty.
    @ObservationIgnored private var homePreviewProviderID: UUID?
    @ObservationIgnored private var upNextTask: Task<Void, Never>?
    @ObservationIgnored private var upNextGeneration = 0
    /// Providers whose channels came from a playlist download in this process, so they can play.
    @ObservationIgnored private var liveCatalogs = Set<UUID>()
    /// Catalogs whose channels can play: downloaded this session, or restored with addresses rebuilt
    /// from the saved Xtream account. Only a download counts as fresh.
    @ObservationIgnored private var playableCatalogs = Set<UUID>()
    @ObservationIgnored private var automaticRefreshAttempts: [UUID: Date] = [:]
    /// The one Live TV player session for the process, created on first playback. Views read it
    /// from here so a SwiftUI redraw never allocates a player or registers an audio claim.
    @ObservationIgnored private(set) lazy var playerSession = makePlayerSession()

    private func makePlayerSession() -> LiveTVPlayerSession {
        let session = LiveTVPlayerSession.makeDefault()
        session.onPlayingReady = { [weak self] channelID, generation in
            self?.recordPlayingReady(channelID: channelID, generation: generation)
        }
        #if os(tvOS)
        session.controller.recordSmartStreamSample = { [weak self] id, sample, previous in
            guard let self else { return }
            self.smartStreamHistory.record(sample, for: id, replacing: previous)
            self.smartStreamRevision &+= 1
        }
        #endif
        return session
    }
    /// One full-screen player presentation and Picture in Picture hand-off, shared by the channel
    /// list and the guide.
    @ObservationIgnored let presentation = LiveTVPresentation(scheduler: LiveTVTaskScheduler())
    /// The pushed guide's filters and time position at the moment it chose a channel, read once by
    /// the watch screen's Guide tab. Never persisted.
    @ObservationIgnored var guideWatchHandoff: LiveTVGuideWatchHandoff?
    #if os(iOS) || os(tvOS)
    /// One-tap Sports Hub playback over the same session and presentation.
    @ObservationIgnored private(set) lazy var sportsPlayback: KyroSportsPlaybackCoordinator = {
        let coordinator = KyroSportsPlaybackCoordinator(scheduler: LiveTVTaskScheduler())
        coordinator.driver = self
        return coordinator
    }()
    /// Sports Hub Live Now: live events with strong local stream evidence. Metadata only; it
    /// never starts a stream. One per process so its match cache outlives a tab switch.
    @ObservationIgnored private(set) lazy var sportsLiveNow = KyroSportsLiveNowModel(source: self)
    @ObservationIgnored private var sportsIndex: (providerID: UUID, revision: Int, task: Task<KyroSportsChannelIndex?, Never>)?
    @ObservationIgnored private var sportsGuideKeyCache: (providerID: UUID, revision: Int, generation: Int, task: Task<[String: [Int32]]?, Never>)?
    @ObservationIgnored private var sportsIndexValue: KyroSportsChannelIndex?
    @ObservationIgnored private var sportsPrepare: (token: UUID, finished: Bool)?
    @ObservationIgnored private var sportsPrewarm: Task<Void, Never>?
    /// True while the Sports Hub prewarm runs. Observed, so Live Now re-reads its availability
    /// when the prewarm ends, including when its catalog download failed.
    private(set) var isPrewarmingSports = false
    @ObservationIgnored private var sportsSearchTask: Task<Void, Never>?
    @ObservationIgnored private var isObservingSportsSession = false
    private static let sportsCatalogWaitSeconds: TimeInterval = 25
    #endif
    #if os(iOS)
    @ObservationIgnored private var pictureInPictureMonitor: LiveTVPictureInPictureMonitor?
    #endif

    /// Catch-up: what each channel can replay, and what this device has seen work.
    @ObservationIgnored private(set) lazy var archive = LiveTVArchiveCenter(service: self)

    private static let providersKey = "liveTV.providers.v1"
    private static let favoritesKey = "liveTV.favorites.v1"
    private static let maximumPlaylistBytes = LiveTVCatalogLimits.maximumPlaylistBytes
    private static let maximumChannels = LiveTVCatalogLimits.maximumChannels
    /// A downloaded playlist older than this is refreshed when Live TV opens.
    private static let playlistRefreshInterval: TimeInterval = 12 * 60 * 60
    /// Opening Live TV again within this time does not retry a download that just ran or failed.
    private static let automaticRetryInterval: TimeInterval = 5 * 60

    init(
        defaults: UserDefaults = .standard,
        secretStore: LiveTVSecretStore? = nil,
        session: URLSession? = nil,
        epg: EPGService? = nil,
        channelSnapshotStore: LiveTVChannelSnapshotStore = LiveTVChannelSnapshotStore(),
        recentHistoryStore: LiveTVRecentHistoryStore? = nil,
        shortEPGNow: @escaping () -> Date = { Date() }
    ) {
        self.defaults = defaults
        self.secretStore = secretStore ?? KeychainLiveTVSecretStore()
        self.channelSnapshotStore = channelSnapshotStore
        self.recentHistoryStore = recentHistoryStore ?? LiveTVRecentHistoryStore(defaults: defaults)
        self.recentlyWatchedRecords = self.recentHistoryStore.read()
        self.shortEPGNow = shortEPGNow
        self.epg = epg ?? EPGService(
            cache: .makeDefault(),
            loader: session.map { URLSessionEPGFeedLoader(session: $0) } ?? URLSessionEPGFeedLoader.makeDefault(),
            storage: EPGStorageMode.current(defaults: defaults))
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 15
            // 100,000-channel catalogs may be much larger than the original 40,000-channel feed.
            // The transfer itself is bounded by LiveTVBoundedDownload.
            configuration.timeoutIntervalForResource = 180
            configuration.urlCache = nil
            self.session = URLSession(configuration: configuration)
        }
        presentation.stopPlayback = { [weak self] in self?.endPlayback() }
        #if os(iOS)
        presentation.stopPictureInPicture = { PictureInPictureCoordinator.shared.stopPictureInPicture() }
        #endif
        favoriteChannelIDs = Set(defaults.stringArray(forKey: Self.favoritesKey) ?? [])
        if let data = defaults.data(forKey: Self.providersKey),
           let saved = try? JSONDecoder().decode([LiveTVProvider].self, from: data) {
            providers = saved
            selectedProviderID = saved.first?.id
        }
        if let selectedProviderID {
            // Cached-first startup reads a verified v2 guide. Legacy v1 migration stays off:
            // `EPGService.migrateLegacyCache(providerID:source:)` is the only switch, and nothing
            // in startup, restore, or refresh calls it.
            Task { [weak self] in await self?.restoreCachedState(for: selectedProviderID) }
        }
    }

    var channels: [LiveTVChannel] {
        guard let selectedProviderID else { return [] }
        return channelCatalogs[selectedProviderID] ?? []
    }

    /// True once this provider's channels (cached or live) are in memory. Saved browsing state must
    /// wait for its own provider: `channelCatalogRevision` also changes when another provider loads.
    func hasCatalog(for providerID: UUID) -> Bool {
        channelCatalogs[providerID] != nil
    }

    var favoriteChannels: [LiveTVChannel] { homeFavoriteChannels }

    /// Only history that resolves to the active provider's current catalog is shown.
    var recentlyWatchedChannels: [LiveTVChannel] {
        homeRecentChannels
    }

    var selectedProvider: LiveTVProvider? {
        providers.first { $0.id == selectedProviderID }
    }

    func selectProvider(_ id: UUID) {
        guard providers.contains(where: { $0.id == id }) else { return }
        #if os(tvOS)
        if id != selectedProviderID, sportsPlayback.isBusy { cancelSportsPlayback() }
        #endif
        selectedProviderID = id
        scheduleHomePreviewRebuild()
        errorMessage = nil
        catalogNotice = nil
        guideMessage = nil
        isGuideLoading = false
        updateGuideFreshness(for: id)
        Task { [weak self] in await self?.restoreCachedState(for: id) }
    }

    /// Shows the provider's cached channels and guide without touching the network. Concurrent
    /// callers share one disk read; the files are decoded off the main actor.
    func restoreCachedState(for providerID: UUID) async {
        if let restore = cacheRestores[providerID] { return await restore.value }
        guard providers.contains(where: { $0.id == providerID }) else { return }
        if let guideCacheOrphanSweep {
            await guideCacheOrphanSweep.value
        } else {
            let service = epg
            let knownProviderIDs = Set(providers.map(\.id))
            let sweep = Task { await service.removeOrphanedCacheFiles(keeping: knownProviderIDs) }
            guideCacheOrphanSweep = sweep
            await sweep.value
        }
        guard providers.contains(where: { $0.id == providerID }) else { return }
        if let restore = cacheRestores[providerID] { return await restore.value }
        let restore = Task { [weak self] in
            guard let self else { return }
            await self.loadCachedState(for: providerID)
        }
        cacheRestores[providerID] = restore
        await restore.value
    }

    private func loadCachedState(for providerID: UUID) async {
        let secrets = snapshotSecrets(providerID: providerID)
        let epgSource = loadSourceConfiguration(providerID: providerID).flatMap(Self.epgFeedSource)
        if channelCatalogs[providerID] == nil,
           let cached = await channelSnapshotStore.loadCatalog(providerID: providerID, secrets: secrets,
                                                               address: cachedStreamAddress(providerID: providerID)),
           // A download may have finished, or the provider been removed, while the file was read.
           channelCatalogs[providerID] == nil, providers.contains(where: { $0.id == providerID }) {
            channelCatalogs[providerID] = cached.channels
            categoryCatalogs[providerID] = cached.categories
            pruneRecentHistory(for: providerID, validChannels: cached.channels)
            if cached.channels.contains(where: { isPlayable($0) }) { playableCatalogs.insert(providerID) }
            channelCatalogRevision &+= 1
            if selectedProviderID == providerID { scheduleHomePreviewRebuild() }
        }
        // The guide cache is keyed by provider and only returned while still usable. Short-guide
        // listings alone never stand in for it.
        guard !showsFullGuide(providerID), let epgSource,
              let index = await epg.index(for: providerID, source: epgSource),
              !showsFullGuide(providerID), providers.contains(where: { $0.id == providerID }) else { return }
        setGuideIndex(index, for: providerID)
        invalidateAllGuideRows()
        warmGuideWindow(providerID)
        if selectedProviderID == providerID { updateGuideFreshness(for: providerID) }
    }

    /// Cached channels and guide first, then a playlist download only when one is due: no playable
    /// catalog yet this session, or the last download is old. Explicit refreshes skip this check.
    func prepareSelectedProvider(now: Date = .now) async {
        guard let providerID = selectedProviderID else { return }
        await restoreCachedState(for: providerID)
        guard selectedProviderID == providerID, needsAutomaticRefresh(providerID, now: now) else { return }
        automaticRefreshAttempts[providerID] = now
        await refresh(providerID: providerID)
    }

    private func needsAutomaticRefresh(_ providerID: UUID, now: Date) -> Bool {
        guard playlistRefresh == nil else { return false }
        if let attempt = automaticRefreshAttempts[providerID],
           now.timeIntervalSince(attempt) < Self.automaticRetryInterval { return false }
        guard liveCatalogs.contains(providerID),
              let refreshed = providers.first(where: { $0.id == providerID })?.lastRefreshed else { return true }
        return now.timeIntervalSince(refreshed) > Self.playlistRefreshInterval
    }

    @discardableResult
    func saveConfiguration(name: String, playlistURL: String, xmltvURL: String?) throws -> UUID {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPlaylistURL = playlistURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanXMLTVURL = xmltvURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty,
              Self.isWebURL(cleanPlaylistURL),
              cleanXMLTVURL?.isEmpty != false || cleanXMLTVURL.map(Self.isWebURL) == true else {
            throw LiveTVError.invalidConfiguration
        }
        let configuration = LiveTVSourceConfiguration(
            playlistURL: cleanPlaylistURL,
            xmltvURL: cleanXMLTVURL?.nilIfEmpty
        )
        return try store(configuration, name: cleanName, kind: .m3u)
    }

    @discardableResult
    func saveXtreamConfiguration(name: String, serverURL: String, username: String, password: String) throws -> UUID {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanServer = serverURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let cleanUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !cleanUsername.isEmpty, !password.isEmpty else { throw LiveTVError.invalidConfiguration }
        _ = try XtreamURLBuilder.apiURL(server: cleanServer, username: cleanUsername, password: password)
        let configuration = LiveTVSourceConfiguration(
            playlistURL: nil, xmltvURL: nil, kind: .xtream,
            serverURL: cleanServer, username: cleanUsername, password: password
        )
        return try store(configuration, name: cleanName, kind: .xtream)
    }

    private func store(_ configuration: LiveTVSourceConfiguration, name: String, kind: LiveTVProviderKind) throws -> UUID {
        let id = UUID()
        let encoded = try JSONEncoder().encode(configuration)
        guard let serialized = String(data: encoded, encoding: .utf8),
              secretStore.save(serialized, account: Self.secretAccount(id)) else {
            throw LiveTVError.keychainUnavailable
        }
        providers.append(LiveTVProvider(id: id, name: name, channelCount: 0, lastRefreshed: nil, kind: kind))
        #if os(tvOS)
        if sportsPlayback.isBusy { cancelSportsPlayback() }
        #endif
        selectedProviderID = id
        scheduleHomePreviewRebuild()
        persistProviders()
        return id
    }

    /// Forgets the provider at once, then deletes its files. Everything the UI reads (selection,
    /// channels, guide, status) is settled before the first suspension, so no view or late task can
    /// observe a selected provider that no longer exists.
    func removeProvider(_ id: UUID) async {
        forgetProvider(id)
        await deleteProviderFiles(id)
    }

    /// The synchronous half of removal: in-memory state, credentials and the selection.
    func forgetProvider(_ id: UUID) {
        presentation.providerRemoved(id, activeChannelID: playerSession.activeChannelID)
        if playlistRefresh?.providerID == id {
            playlistRefresh?.task.cancel()
            playlistRefresh = nil
            isLoading = false
        }
        if importProgress?.providerID == id { importProgress = nil }
        cacheRestores.removeValue(forKey: id)?.cancel()
        liveCatalogs.remove(id)
        playableCatalogs.remove(id)
        automaticRefreshAttempts[id] = nil
        providers.removeAll { $0.id == id }
        channelCatalogs[id] = nil
        categoryCatalogs[id] = nil
        setGuideIndex(nil, for: id)
        if residencyProviderID == id {
            residencyTask?.cancel()
            residencyPending.removeAll()
            residencyInFlight.removeAll()
            residencyFailed.removeAll()
        }
        invalidateAllGuideRows()
        channelCatalogRevision &+= 1
        favoriteChannelIDs = favoriteChannelIDs.filter { !$0.hasPrefix("\(id.uuidString):") }
        defaults.set(favoriteChannelIDs.sorted(), forKey: Self.favoritesKey)
        recentlyWatchedRecords = LiveTVRecentHistory.pruning(recentlyWatchedRecords, providerID: id,
                                                             validChannelIDs: [])
        recentHistoryStore.save(recentlyWatchedRecords)
        shortEPGInFlight = shortEPGInFlight.filter { !$0.hasPrefix("\(id.uuidString):") }
        shortEPGFreshUntil = shortEPGFreshUntil.filter { !$0.key.hasPrefix("\(id.uuidString):") }
        _ = secretStore.remove(account: Self.secretAccount(id))
        let wasSelected = selectedProviderID == id
        #if os(tvOS)
        if wasSelected, sportsPlayback.isBusy { cancelSportsPlayback() }
        #endif
        if wasSelected { selectedProviderID = providers.first?.id }
        if wasSelected { scheduleHomePreviewRebuild() }
        persistProviders()
        // Status belongs to the selected provider; removing another one leaves it alone.
        guard wasSelected else { return }
        errorMessage = nil
        catalogNotice = nil
        guideMessage = nil
        isGuideLoading = false
        if let selectedProviderID { updateGuideFreshness(for: selectedProviderID) } else { isGuideStale = true }
    }

    /// The disk half of removal: the channel snapshot and the guide cache.
    func deleteProviderFiles(_ id: UUID) async {
        await channelSnapshotStore.remove(providerID: id)
        await epg.remove(providerID: id)
        #if os(tvOS)
        // Older builds cached IPTV movies and series here. Nothing reads them any more.
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            try? FileManager.default.removeItem(at: caches.appendingPathComponent("IPTVVOD", isDirectory: true))
        }
        #endif
    }

    func refreshSelectedProvider() async {
        guard let selectedProviderID else { return }
        await refresh(providerID: selectedProviderID)
    }

    /// First-time setup of a provider that was just saved, shown full screen.
    func startSetup(providerID: UUID) async {
        guard importProgress?.isTerminal != false else { return }
        await refresh(providerID: providerID, presentation: .onboarding)
    }

    /// Whether a refresh of this provider's live channels can start right now.
    func canRefreshLive(providerID: UUID) -> Bool {
        playlistRefresh == nil && importProgress?.isTerminal != false
            && providers.contains { $0.id == providerID }
    }

    func cancelImport() {
        guard let active = playlistRefresh else { return }
        active.task.cancel()
        playlistRefresh = nil
        isLoading = false
        if importProgress?.providerID == active.providerID {
            importProgress?.stage = .cancelled
            importProgress?.message = "Setup was cancelled. Your previous channels are unchanged."
        }
    }

    /// Leaves first-time setup once the channels are usable; the guide finishes behind the page.
    func continueSetupInBackground() {
        guard importProgress?.stage == .guide || importProgress?.stage == .saving else { return }
        importProgress?.presentation = .compact
    }

    func clearFinishedImport() {
        if importProgress?.isTerminal == true { importProgress = nil }
    }

    func refresh(providerID: UUID, presentation: LiveTVImportPresentation = .compact) async {
        guard playlistRefresh == nil, importProgress?.isTerminal != false else { return }
        guard providers.contains(where: { $0.id == providerID }),
              let serialized = secretStore.read(account: Self.secretAccount(providerID)),
              let data = serialized.data(using: .utf8),
              let source = try? JSONDecoder().decode(LiveTVSourceConfiguration.self, from: data),
              (source.kind == .m3u ? source.playlistURL.map(Self.isWebURL) == true : source.serverURL.map(Self.isWebURL) == true) else {
            if selectedProviderID == providerID {
                errorMessage = "Add a valid playlist in Live TV settings to load channels."
            }
            return
        }

        let token = UUID()
        importProgress = LiveTVImportProgress(providerID: providerID,
            providerName: providers.first(where: { $0.id == providerID })?.name ?? "Provider",
            presentation: presentation)
        let work = Task { [weak self] () throws -> LiveTVCachedCatalog in
            guard let self else { throw CancellationError() }
            return try await self.downloadCatalog(source, providerID: providerID, token: token)
        }
        playlistRefresh = (providerID, token, work)
        isLoading = true
        if selectedProviderID == providerID {
            errorMessage = nil
            catalogNotice = nil
            guideMessage = nil
        }

        let result = await work.result
        // Removing the provider cancels this refresh and has already cleared the loading state.
        guard playlistRefresh?.token == token else { return }
        playlistRefresh = nil
        isLoading = false
        guard providers.contains(where: { $0.id == providerID }) else { return }

        let loaded: LiveTVCachedCatalog
        switch result {
        case .success(let catalog):
            loaded = catalog
        case .failure(let error as LiveTVError):
            if selectedProviderID == providerID { errorMessage = error.localizedDescription }
            importProgress?.stage = .failed
            importProgress?.message = error.localizedDescription
            return
        case .failure:
            if selectedProviderID == providerID {
                errorMessage = "The playlist could not be loaded. Check the provider settings and try again."
            }
            importProgress?.stage = .failed
            importProgress?.message = "The provider could not be loaded. Check the connection and try again."
            return
        }
        importProgress?.count = loaded.importCount ?? LiveTVImportCount(processed: loaded.channels.count,
                                                                         total: nil, accepted: loaded.channels.count)
        let previousChannels = channelCatalogs[providerID] ?? []
        let previousFilter = EPGChannelFilter(guideIDs: previousChannels.map(\.guideID), names: previousChannels.map(\.name))
        let updatedFilter = EPGChannelFilter(guideIDs: loaded.channels.map(\.guideID), names: loaded.channels.map(\.name))
        let guideFilterChanged = !previousChannels.isEmpty && previousFilter != updatedFilter
        channelCatalogs[providerID] = loaded.channels
        categoryCatalogs[providerID] = loaded.categories
        pruneRecentHistory(for: providerID, validChannels: loaded.channels)
        channelCatalogRevision &+= 1
        if selectedProviderID == providerID { scheduleHomePreviewRebuild() }
        liveCatalogs.insert(providerID)
        playableCatalogs.insert(providerID)
        if selectedProviderID == providerID {
            catalogNotice = loaded.hitChannelLimit
                ? LiveTVCatalogNotice.channelLimitReached(limit: Self.maximumChannels)
                : nil
        }

        await channelSnapshotStore.save(providerID: providerID, channels: loaded.channels,
                                        secrets: LiveTVSnapshotSecrets(source: source))
        // The provider may have been removed while the snapshot was written; never leave it behind.
        guard providers.contains(where: { $0.id == providerID }) else {
            await channelSnapshotStore.remove(providerID: providerID)
            return
        }
        // Channels are usable now; the guide fills in behind them.
        if Self.epgFeedSource(source) != nil { importProgress?.stage = .guide }
        await refreshGuide(providerID: providerID, source: source, force: guideFilterChanged)
        guard providers.contains(where: { $0.id == providerID }), importProgress?.providerID == providerID else { return }
        importProgress?.stage = .saving
        if let providerIndex = providers.firstIndex(where: { $0.id == providerID }) {
            providers[providerIndex].channelCount = loaded.channels.count
            providers[providerIndex].lastRefreshed = .now
            providers[providerIndex].catalogWasTruncated = loaded.hitChannelLimit
            persistProviders()
        }
        importProgress?.stage = .ready
        let channelMessage = loaded.hitChannelLimit
            ? "\(loaded.channels.count.formatted()) channels imported. The channel limit was reached."
            : "\(loaded.channels.count.formatted()) channels imported successfully."
        importProgress?.message = selectedProviderID == providerID && guideMessage == "Guide data could not be refreshed."
            ? "\(channelMessage) TV Guide could not be refreshed."
            : channelMessage
    }

    private func downloadCatalog(_ source: LiveTVSourceConfiguration, providerID: UUID, token: UUID) async throws -> LiveTVCachedCatalog {
        let loadedChannels: [LiveTVChannel]
        let hitChannelLimit: Bool
        let importCount: LiveTVImportCount
        if source.kind == .m3u, let playlistURL = source.playlistURL {
            updateImportStage(.downloading, token: token)
            guard let url = URL(string: playlistURL), Self.isWebURL(playlistURL) else { throw LiveTVError.invalidConfiguration }
            let file = try await fetchCatalogFile(url)
            defer { try? FileManager.default.removeItem(at: file) }
            let playlistData = try Data(contentsOf: file, options: .mappedIfSafe)
            try Task.checkCancellation()
            updateImportStage(.importing, token: token)
            let channelLimit = Self.maximumChannels
            let parseTask = Task.detached(priority: .utility) { [self] in
                try LiveTVM3UParser.parseResult(data: playlistData, providerID: providerID, limit: channelLimit) { count in
                    Task { @MainActor in self.publishImportCount(count, token: token) }
                }
            }
            let parsed = try await withTaskCancellationHandler {
                try await parseTask.value
            } onCancel: {
                parseTask.cancel()
            }
            loadedChannels = parsed.channels
            hitChannelLimit = parsed.hitChannelLimit
            importCount = parsed.count
        } else {
            let xtream = try await loadXtream(source, providerID: providerID, token: token)
            loadedChannels = xtream.channels
            hitChannelLimit = xtream.hitChannelLimit
            importCount = xtream.count
        }
        guard !loadedChannels.isEmpty else { throw LiveTVError.noChannels }
        updateImportStage(.categories, token: token)
        let categoryTask = Task.detached(priority: .utility) {
            LiveTVChannel.orderedCategories(of: loadedChannels)
        }
        let categories = await withTaskCancellationHandler {
            await categoryTask.value
        } onCancel: {
            categoryTask.cancel()
        }
        try Task.checkCancellation()
        return LiveTVCachedCatalog(channels: loadedChannels, categories: categories,
                                   hitChannelLimit: hitChannelLimit, importCount: importCount)
    }

    private func updateImportStage(_ stage: LiveTVImportStage, token: UUID) {
        guard playlistRefresh?.token == token else { return }
        importProgress?.stage = stage
    }

    private func publishImportCount(_ count: LiveTVImportCount, token: UUID) {
        guard playlistRefresh?.token == token, importProgress?.stage == .importing else { return }
        importProgress?.count = count
    }

    /// Shows the cached guide immediately, then refreshes it when the policy says it is due.
    private func refreshGuide(providerID: UUID, source: LiveTVSourceConfiguration, force: Bool = false) async {
        guard providers.contains(where: { $0.id == providerID }) else { return }
        let refreshID = UUID()
        let refreshStartedAt = ProcessInfo.processInfo.systemUptime
        LiveTVStartupTrace.recordEPG("guide_refresh_started", operationID: refreshID,
                                     startedAt: refreshStartedAt,
                                     backend: activeEPGStorageMode == .sqlite ? "sqlite" : "memory")
        defer {
            LiveTVStartupTrace.recordEPG("guide_refresh_finished", operationID: refreshID,
                                         startedAt: refreshStartedAt,
                                         backend: activeEPGStorageMode == .sqlite ? "sqlite" : "memory")
        }
        let feed = Self.epgFeedSource(source)
        guard let feed else {
            setGuideIndex(nil, for: providerID)
            invalidateAllGuideRows()
            await epg.clear(providerID: providerID)
            guard providers.contains(where: { $0.id == providerID }) else { return }
            if selectedProviderID == providerID {
                guideMessage = nil
                updateGuideFreshness(for: providerID)
            }
            return
        }
        if selectedProviderID == providerID { isGuideLoading = true }
        defer { if selectedProviderID == providerID { isGuideLoading = false } }
        let channels = channelCatalogs[providerID] ?? []
        let filter = EPGChannelFilter(guideIDs: channels.map(\.guideID), names: channels.map(\.name))
        let currentEPGSource = Self.epgFeedSource(source)
        if !showsFullGuide(providerID), let currentEPGSource {
            let cached = await epg.index(for: providerID, source: currentEPGSource)
            // Removal can finish while the source-verified cached read is queued on disk. Never
            // fall through and start a network refresh after that await.
            guard providers.contains(where: { $0.id == providerID }) else { return }
            if let cached, !showsFullGuide(providerID) {
                setGuideIndex(cached, for: providerID)
                invalidateAllGuideRows()
                warmGuideWindow(providerID)
                if selectedProviderID == providerID { updateGuideFreshness(for: providerID) }
            }
        }
        guard providers.contains(where: { $0.id == providerID }) else { return }
        do {
            let index = try await epg.refresh(providerID: providerID, source: feed, channels: filter, force: force)
            guard providers.contains(where: { $0.id == providerID }) else { return }
            setGuideIndex(index, for: providerID)
            invalidateAllGuideRows()
            warmGuideWindow(providerID)
            if selectedProviderID == providerID {
                guideMessage = EPGGuideStatus.message(for: index)
            }
        } catch is CancellationError {
            return
        } catch {
            // Keep a previously loaded guide; never print or surface a provider URL or transport error.
            if providers.contains(where: { $0.id == providerID }), selectedProviderID == providerID {
                guideMessage = "Guide data could not be refreshed."
            }
        }
        if providers.contains(where: { $0.id == providerID }), selectedProviderID == providerID {
            updateGuideFreshness(for: providerID)
        }
    }

    var categories: [String] {
        guard let selectedProviderID else { return [] }
        return categoryCatalogs[selectedProviderID] ?? []
    }

    private func loadXtream(_ source: LiveTVSourceConfiguration, providerID: UUID, token: UUID) async throws -> (channels: [LiveTVChannel], hitChannelLimit: Bool, count: LiveTVImportCount) {
        guard let server = source.serverURL, let username = source.username, let password = source.password else {
            throw LiveTVError.invalidConfiguration
        }
        let authURL = try XtreamURLBuilder.apiURL(server: server, username: username, password: password)
        let authData = try await fetch(authURL, maximumBytes: 1024 * 1024)
        try Task.checkCancellation()
        let account = try XtreamResponseParser.accountDetails(from: authData)
        let outputFormats = account.outputFormats

        updateImportStage(.downloading, token: token)
        var categoryNames: [String: String] = [:]
        if let categoryURL = try? XtreamURLBuilder.apiURL(server: server, username: username, password: password,
                                                           action: "get_live_categories"),
           let categoryData = try? await fetch(categoryURL, maximumBytes: 4 * 1024 * 1024) {
            categoryNames = await Task.detached(priority: .utility) {
                guard let records = try? XtreamResponseParser.categories(from: categoryData) else { return [:] }
                return Dictionary(records.compactMap { record in
                    guard let id = record.categoryID, let name = record.categoryName, !id.isEmpty, !name.isEmpty else { return nil }
                    return (id, name)
                }, uniquingKeysWith: { first, _ in first })
            }.value
        }

        let streamsURL = try XtreamURLBuilder.apiURL(server: server, username: username, password: password, action: "get_live_streams")
        let streamsFile = try await fetchCatalogFile(streamsURL)
        defer { try? FileManager.default.removeItem(at: streamsFile) }
        let streamsData = try Data(contentsOf: streamsFile, options: .mappedIfSafe)
        try Task.checkCancellation()
        updateImportStage(.importing, token: token)
        let maxChannels = Self.maximumChannels
        let parseTask = Task.detached(priority: .utility) { [self] in
            let records = try XtreamResponseParser.streams(from: streamsData)
            let total = records.count
            Task { @MainActor in
                self.publishImportCount(LiveTVImportCount(processed: 0, total: total, accepted: 0), token: token)
            }
            var channels: [LiveTVChannel] = []
            channels.reserveCapacity(min(records.count, maxChannels))
            var seen = Set<Int>()
            var accepted = 0
            var processed = 0
            var malformed = 0
            var duplicate = 0
            var limited = 0
            var hitChannelLimit = false
            for (index, record) in records.enumerated() {
                if index % 256 == 0 { try Task.checkCancellation() }
                if accepted >= maxChannels {
                    // More stream records remain after the cap; do not invent a total count.
                    hitChannelLimit = true
                    processed += 1
                    limited += 1
                    break
                }
                var outcome = 0 // 0 accepted, 1 malformed, 2 duplicate
                defer {
                    processed += 1
                    if outcome == 1 { malformed += 1 }
                    if outcome == 2 { duplicate += 1 }
                    if processed % 256 == 0 || processed == total {
                        let count = LiveTVImportCount(processed: processed, total: total, accepted: accepted,
                                                      malformed: malformed, duplicate: duplicate, limited: limited)
                        Task { @MainActor in self.publishImportCount(count, token: token) }
                    }
                }
                guard let streamID = record.streamID, streamID > 0,
                      let name = record.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
                    outcome = 1
                    continue
                }
                guard seen.insert(streamID).inserted else { outcome = 2; continue }
                let streamURL = try XtreamURLBuilder.streamURL(server: server, username: username, password: password,
                    streamID: streamID, extension: record.containerExtension, allowedOutputFormats: outputFormats)
                let digest = LiveTVM3UParser.hex(SHA256.hash(data: Data("\(providerID.uuidString)|xtream|\(streamID)".utf8)))
                channels.append(LiveTVChannel(id: "\(providerID.uuidString):\(digest)",
                    guideID: record.epgChannelID?.nilIfEmpty ?? String(streamID), name: name, streamURL: streamURL,
                    logoURL: record.streamIcon.flatMap(Self.webURL),
                    category: record.categoryID.flatMap { categoryNames[$0] } ?? "Other", streamID: streamID,
                    archive: record.archiveSupport))
                accepted += 1
            }
            let final = LiveTVImportCount(processed: processed, total: total, accepted: accepted,
                                          malformed: malformed, duplicate: duplicate, limited: limited)
            Task { @MainActor in self.publishImportCount(final, token: token) }
            return (channels: channels, hitChannelLimit: hitChannelLimit, count: final)
        }
        let parsed = try await withTaskCancellationHandler {
            try await parseTask.value
        } onCancel: {
            parseTask.cancel()
        }
        guard !parsed.channels.isEmpty else { throw LiveTVError.noChannels }
        if let providerIndex = providers.firstIndex(where: { $0.id == providerID }) {
            providers[providerIndex].allowedOutputFormats = outputFormats
            providers[providerIndex].panelClock = account.panelClock
            persistProviders()
        }
        return parsed
    }

    func refreshShortEPG(for channel: LiveTVChannel) async {
        guard let streamID = channel.streamID,
              let providerID = UUID(uuidString: String(channel.id.prefix(36))),
              !shortEPGInFlight.contains(channel.id) else { return }
        let guideID = shortGuideID(for: channel, streamID: streamID)
        if (shortEPGFreshUntil[channel.id] ?? .distantPast) > shortEPGNow(),
           await epg.hasShortGuide(providerID: providerID, guideID: guideID) {
            return
        }
        guard
              let serialized = secretStore.read(account: Self.secretAccount(providerID)),
              let data = serialized.data(using: .utf8),
              let source = try? JSONDecoder().decode(LiveTVSourceConfiguration.self, from: data),
              source.kind == .xtream, let server = source.serverURL,
              let username = source.username, let password = source.password else { return }
        shortEPGInFlight.insert(channel.id)
        defer { shortEPGInFlight.remove(channel.id) }
        let shortRefreshID = UUID()
        let shortRefreshStartedAt = ProcessInfo.processInfo.systemUptime
        LiveTVStartupTrace.recordEPG("short_refresh_started", operationID: shortRefreshID,
                                     startedAt: shortRefreshStartedAt,
                                     backend: activeEPGStorageMode == .sqlite ? "sqlite" : "memory")
        defer {
            LiveTVStartupTrace.recordEPG("short_refresh_finished", operationID: shortRefreshID,
                                         startedAt: shortRefreshStartedAt,
                                         backend: activeEPGStorageMode == .sqlite ? "sqlite" : "memory")
        }
        // The ticket is issued before the request is sent. A full refresh, source change or removal
        // that happens while the request is in flight makes the response stale, and EPGService drops it.
        guard let epgSource = Self.epgFeedSource(source),
              let ticket = await epg.beginShortRequest(providerID: providerID, source: epgSource,
                                                       guideID: guideID) else {
            return
        }
        do {
            let url = try XtreamURLBuilder.apiURL(server: server, username: username, password: password,
                                                 action: "get_short_epg", streamID: streamID, limit: 10)
            let data = try await fetch(url, maximumBytes: 512 * 1024)
            try Task.checkCancellation()
            guard providers.contains(where: { $0.id == providerID }) else { return }
            let programs = try XtreamEPG.programs(from: data, guideID: guideID, limits: epg.limits)
            guard let publication = await epg.applyShortProgramsWithRetention(programs, guideID: guideID,
                                                                                ticket: ticket) else {
                // Superseded by a newer full guide, a newer response for this channel, a source
                // change, or cancelled before publication. A later selection may request it again.
                return
            }
            let index = publication.index
            shortEPGFreshUntil[channel.id] = shortEPGNow().addingTimeInterval(programs.isEmpty ? 5 * 60 : 15 * 60)
            if shortEPGFreshUntil.count > 256,
               let oldest = shortEPGFreshUntil.min(by: { $0.value < $1.value })?.key {
                shortEPGFreshUntil.removeValue(forKey: oldest)
            }
            guard providers.contains(where: { $0.id == providerID }) else { return }
            // A short-guide result that lost the race with cache load must not replace a full guide
            // already published here. Re-read so the short listings are applied on top of it.
            let published: EPGIndex
            if index.isShortGuideOnly, showsFullGuide(providerID) {
                guard let merged = await epg.index(for: providerID, source: epgSource),
                      !merged.isShortGuideOnly,
                      providers.contains(where: { $0.id == providerID }) else {
                    return
                }
                published = merged
            } else {
                published = index
            }
            setGuideIndex(published, for: providerID)
            for evictedGuideID in publication.evictedGuideIDs {
                let evictedKey = EPGChannelKey.guideID(evictedGuideID)
                for evictedChannel in channelCatalogs[providerID] ?? []
                    where EPGChannelKey.guideID(shortGuideAlias(for: evictedChannel) ?? evictedChannel.guideID) == evictedKey {
                    guideChannelRevisions[evictedChannel.id, default: 0] &+= 1
                }
            }
            guideChannelRevisions[channel.id, default: 0] &+= 1
            if selectedProviderID == providerID {
                // An empty short response is not evidence that the full guide has no listings.
                guideMessage = EPGGuideStatus.message(for: published)
                updateGuideFreshness(for: providerID)
            }
        } catch {
            // Bound retries for transport/parse failures; cancellation remains immediately retryable.
            if !(error is CancellationError), !Task.isCancelled {
                shortEPGFreshUntil[channel.id] = shortEPGNow().addingTimeInterval(2 * 60)
                if shortEPGFreshUntil.count > 256,
                   let oldest = shortEPGFreshUntil.min(by: { $0.value < $1.value })?.key {
                    shortEPGFreshUntil.removeValue(forKey: oldest)
                }
            }
            // The shared fetch reports a cancelled download as a provider error; the task's own
            // cancellation state is authoritative. Cancellation is not a failure to report.
            guard !(error is CancellationError), !Task.isCancelled else { return }
            if providers.contains(where: { $0.id == providerID }), selectedProviderID == providerID {
                guideMessage = "Guide data could not be refreshed."
            }
        }
    }

    /// Stops the live stream and releases its Picture in Picture binding. Nothing keeps playing.
    func endPlayback() {
        KyroLifecycleJournal.record("livetv", "end_playback", LiveTVPresentation.journalName(presentation.phase))
        playerSession.stop()
        #if os(iOS)
        PictureInPictureCoordinator.shared.endSession(owner: playerSession)
        #endif
    }

    /// Build 65: Sports Hub is leaving the view hierarchy. An inline stream that automatic Picture in
    /// Picture is showing is not headless: hand it to the window, exactly as the window's own button
    /// does, so the hub's disappearance cannot close a window the viewer is watching. Returns true
    /// when it did. A restore then brings the player back over the shell.
    @discardableResult
    func inlineHostWillDisappear() -> Bool {
        #if os(iOS)
        let engaged = PictureInPictureCoordinator.shared.ownsEngagedSession(playerSession)
        KyroLifecycleJournal.record("sports", "hub_disappear",
                                    "\(LiveTVPresentation.journalName(presentation.phase)) pip_engaged=\(engaged)")
        guard presentation.isInline, engaged else { return false }
        presentation.pictureInPictureStartedFromControl()
        return true
        #else
        return false
        #endif
    }

    /// Binds Picture in Picture to the session once a tune has created its engine, and starts
    /// watching the session for failures while the window owns it.
    func attachPictureInPicture() {
        #if os(iOS)
        playerSession.bindPictureInPicture(presentation: presentation)
        if pictureInPictureMonitor == nil {
            pictureInPictureMonitor = LiveTVPictureInPictureMonitor(session: playerSession, presentation: presentation) { [weak self] in
                guard let self else { return }
                self.playerSession.bindPictureInPicture(presentation: self.presentation)
            }
        }
        #endif
    }

    /// A channel was chosen in the list or the guide. Opens the player, or retunes the Picture in
    /// Picture window in place.
    func choose(_ channel: LiveTVChannel, from presenter: LiveTVPresenter) {
        let startupTrace = LiveTVStartupTrace(channelID: channel.id,
                                              backend: activeEPGStorageMode == .sqlite ? "sqlite" : "memory")
        startupTrace.record("channel_tap_received")
        guard isPlayable(channel) else { startupTrace.record("playback_failed"); rejectCachedPlayback(); return }
        startupTrace.record("stream_url_available_and_validated")
        Task { await refreshShortEPG(for: channel) }
        // Ordinary Live TV playback never carries a Sports Hub event's Other Streams.
        #if os(iOS) || os(tvOS)
        if sportsPlaybackIsActive { cancelSportsPlayback(); sportsPlayback.ordinaryPlaybackStarted() }
        #endif
        let selection = presentation.select(channel, from: presenter)
        if selection == .playInPlace {
            playerSession.play(channel, startupTrace: startupTrace)
        } else if selection == .present {
            pendingStartupTraces.values.forEach { $0.finish(.incomplete) }
            pendingStartupTraces = [channel.id: startupTrace]
        }
    }

    /// Called by the presented player task after SwiftUI creates the cover. This records the
    /// player request boundary rather than treating presentation as playback initialization.
    func playPresentedChannel(_ channel: LiveTVChannel) {
        let trace = pendingStartupTraces.removeValue(forKey: channel.id)
        // Re-presenting the player over this channel's archive keeps the programme and its position.
        if LiveTVArchiveContinuity.keepsArchive(presentedChannelID: channel.id,
                                                activeChannelID: playerSession.activeChannelID,
                                                activeArchive: playerSession.activeArchive,
                                                state: playerSession.state) {
            trace?.finish(.incomplete)
            return
        }
        playerSession.play(channel, startupTrace: trace)
    }

    /// Shared validation and session route for channel-picker retunes inside the player.
    @discardableResult
    func playFromPlayerPicker(_ channel: LiveTVChannel) -> Bool {
        let startupTrace = LiveTVStartupTrace(channelID: channel.id,
                                              backend: activeEPGStorageMode == .sqlite ? "sqlite" : "memory")
        startupTrace.record("channel_tap_received")
        guard isPlayable(channel) else { startupTrace.record("playback_failed"); rejectCachedPlayback(); return false }
        startupTrace.record("stream_url_available_and_validated")
        Task { await refreshShortEPG(for: channel) }
        errorMessage = nil
        presentation.playerChannelChanged(to: channel)
        playerSession.play(channel, startupTrace: startupTrace)
        return true
    }

    /// The playback gate, for surfaces that should only offer channels playback will accept.
    func canPlay(_ channel: LiveTVChannel) -> Bool { isPlayable(channel) }

    #if os(tvOS)
    /// Experimental 6: the Guide page's preview plays `channel` in the page itself. Only from idle or
    /// an earlier preview; a full-screen player or Picture in Picture keeps the stream. One session:
    /// the same channel already playing is not retuned.
    @discardableResult
    func playGuidePreview(_ channel: LiveTVChannel) -> Bool {
        guard isPlayable(channel) else { return false }
        if sportsPlaybackIsActive { cancelSportsPlayback(); sportsPlayback.ordinaryPlaybackStarted() }
        guard presentation.showInline(channel) else { return false }
        errorMessage = nil
        Task { await refreshShortEPG(for: channel) }
        playerSession.play(channel, startupTrace: LiveTVStartupTrace(
            channelID: channel.id, backend: activeEPGStorageMode == .sqlite ? "sqlite" : "memory"))
        return true
    }

    /// Experimental 6: a past programme chosen in the Guide page's guide. The archive replaces the
    /// live connection in the same session (`playArchive` closes live first), then the full-screen
    /// player opens on it, where replay seeking lives. False when the provider can't address it.
    @discardableResult
    func playGuideCatchUp(_ entry: LiveTVProgrammeTimeline.Entry, on channel: LiveTVChannel) -> Bool {
        guard isPlayable(channel) else { return false }
        if sportsPlaybackIsActive { cancelSportsPlayback(); sportsPlayback.ordinaryPlaybackStarted() }
        guard playFromArchive(entry, on: channel) else { return false }
        KyroLifecycleJournal.record("livetv", "guide_catchup", "")
        _ = presentation.select(channel, from: .list)
        return true
    }

    /// The preview opens full screen over the channel list: the same session, never a new tune.
    func expandGuidePreview() {
        guard case .inline(let channel) = presentation.phase else { return }
        _ = presentation.select(channel, from: .list)
    }

    func tvSceneDidEnterBackground() {
        if sportsPlayback.isBusy { cancelSportsPlayback() }
        guard let channel = presentation.activeChannel, playerSession.activeChannelID == channel.id else { return }
        playerSession.controller.suspendLiveForBackground()
    }

    func tvSceneDidBecomeActive() {
        guard let channel = presentation.activeChannel, playerSession.activeChannelID == channel.id else { return }
        playerSession.resumeLiveAfterBackground()
    }

    private func smartFeed(_ channel: LiveTVChannel) -> TVSmartStreamSelection.Feed {
        .init(id: channel.id, url: channel.streamURL, streamID: channel.streamID,
              name: channel.name, favorite: isFavorite(channel))
    }

    private func rankTVStreams(_ candidates: [LiveTVChannel], excluding current: LiveTVChannel? = nil,
                               providerID: UUID, now: Date) -> [LiveTVChannel] {
        let channels = candidates.filter(canPlay)
        let feeds = channels.map(smartFeed)
        let byID = Dictionary(channels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return TVSmartStreamSelection.rank(feeds, excluding: current.map(smartFeed), provider: providerID,
                                           history: smartStreamHistory.observations(for: feeds), now: now)
            .compactMap { byID[$0.id] }
    }

    /// Experimental 6: the sports matches the Apple TV may start or offer as the same event.
    /// Strict event identity first (both teams in the guide title at the scheduled time, or a
    /// channel name with both teams, the league and the kickoff). Then a guide match is dropped
    /// when its listing is shared by more than one station: IPTV catalogs often give every
    /// regional affiliate of a network one guide ID, so the listing names one market's game while
    /// each affiliate airs its own. That was how unrelated local affiliates were started.
    func tvConfirmedSportsMatches(_ matches: [KyroSportsStreamMatch], game: KyroSportsGame,
                                  providerID: UUID, now: Date) async -> [KyroSportsStreamMatch] {
        let strict = matches.filter { KyroSportsStreamMatcher.hasStrictTVEventIdentity($0, game: game, now: now) }
            .sorted(by: KyroSportsStreamMatcher.rankedBefore)
        guard strict.contains(where: { $0.source == .guide }) else { return strict }
        var listing: (guide: EPGIndex, index: KyroSportsChannelIndex, keys: [String: [Int32]])?
        if let guide = guideIndexes[providerID], let index = await sportsChannelIndex(for: providerID),
           let keys = await sportsGuideKeys(index: index, guide: guide, providerID: providerID) {
            listing = (guide, index, keys)
        }
        let result = TVSmartStreamSelection.eligibleMatches(
            strict, isGuide: { $0.source == .guide }, channelName: { $0.channel.name },
            stationsOnListing: { match in
                guard let listing,
                      let key = listing.guide.channelKey(guideID: match.channel.guideID, name: match.channel.name)
                else { return nil }
                return (listing.keys[key] ?? []).compactMap {
                    listing.index.channels.indices.contains(Int($0)) ? listing.index.channels[Int($0)].name : nil
                }
            })
        if result.sharedRejected > 0 {
            KyroLifecycleJournal.record("sports", "tv_shared_listing_rejected", "count=\(result.sharedRejected)")
        }
        return result.eligible
    }

    /// The Watch Live queue: playable confirmed matches ranked by the shared engine with this Apple
    /// TV's play history, best first, at most three (tried one at a time by the coordinator).
    func tvWatchLiveQueue(_ matches: [KyroSportsStreamMatch], providerID: UUID, now: Date) -> [KyroSportsStreamMatch] {
        let playable = matches.filter { canPlay($0.channel) }
        let history = smartStreamHistory.observations(for: playable.map { smartFeed($0.channel) })
        return TVSmartStreamSelection.watchLiveQueue(playable, feed: { self.smartFeed($0.channel) }, provider: providerID,
                                                     history: history, now: now,
                                                     limit: KyroSportsStreamMatcher.maximumAutoPlayCandidates)
    }

    /// What this Apple TV has measured for each channel, for the Alternate Feeds cards. Reads only
    /// the local, salted play history: nothing is probed.
    func tvStreamSummaries(for channels: [LiveTVChannel], now: Date = .now) -> [String: TVSmartStreamSelection.Summary] {
        let feeds = channels.map(smartFeed)
        let history = smartStreamHistory.observations(for: feeds)
        var summaries: [String: TVSmartStreamSelection.Summary] = [:]
        for feed in feeds where summaries[feed.id] == nil {
            summaries[feed.id] = TVSmartStreamSelection.summary(for: feed, samples: history[feed.id] ?? [], now: now)
        }
        return summaries
    }

    /// Same-event matches from the current Sports context, or exact currently airing guide
    /// listings. Nothing here starts playback or asks the provider for a stream.
    func tvAlternateFeeds(for current: LiveTVChannel, among visible: [LiveTVChannel],
                          limit: Int, now: Date = .now) async -> [LiveTVChannel] {
        guard let providerID = UUID(uuidString: String(current.id.prefix(36))), selectedProviderID == providerID,
              playerSession.activeChannelID == current.id, playerSession.activeArchive == nil else { return [] }
        let visibleIDs = Set(visible.map(\.id))
        let revision = channelCatalogRevision
        let generation = guideGenerations.generation(for: providerID)
        func selectionIsCurrent() -> Bool {
            !Task.isCancelled && selectedProviderID == providerID && playerSession.activeChannelID == current.id
                && playerSession.activeArchive == nil && channelCatalogRevision == revision
                && guideGenerations.generation(for: providerID) == generation
        }
        func ranked(_ candidates: [LiveTVChannel]) -> [LiveTVChannel] {
            let candidates = candidates.filter { visibleIDs.contains($0.id) }
            return Array(rankTVStreams(candidates, excluding: current, providerID: providerID, now: now).prefix(limit))
        }
        if let context = sportsPlayback.context, let primary = context.match(for: current.id),
           KyroSportsPlaybackEligibility.isInProgress(context.game) {
            let latest = await liveNowMatches(for: context.game, now: now)
            guard selectionIsCurrent(), sportsPlayback.context?.id == context.id else { return [] }
            if let latest {
                let sameEvent = await tvConfirmedSportsMatches(latest.matches + latest.overflowMatches,
                                                               game: context.game, providerID: providerID, now: now)
                if sameEvent.contains(where: { $0.channel.id == primary.channel.id }) {
                    return ranked(sameEvent.compactMap { sportsResolve($0.channel) })
                }
            }
        }
        guard let guide = guideIndexes[providerID], EPGRefreshPolicy().freshness(of: guide, now: now).isUsable,
              let index = await sportsChannelIndex(for: providerID),
              let keys = await sportsGuideKeys(index: index, guide: guide, providerID: providerID),
              !Task.isCancelled else { return [] }
        let work = Task.detached(priority: .userInitiated) { () -> [LiveTVChannel] in
            guard let key = guide.channelKey(guideID: current.guideID, name: current.name) else { return [] }
            if !guide.isResident(channelKey: key) { guide.prefetch(channelKeys: [key]) }
            guard !Task.isCancelled, let programme = guide.nowNext(channelKey: key, at: now).current,
                  let anchor = TVSmartStreamSelection.words(programme.title).max(by: { $0.count < $1.count }) else { return [] }
            let window = guide.windowRows(overlapping: DateInterval(start: now, duration: 1), anchors: [anchor], limit: 500)
            guard !window.cancelled, !window.truncated else { return [] }
            return window.rows.filter { row in
                row.program.isAiring(at: now) && TVSmartStreamSelection.sameProgramme(
                    title: programme.title, subtitle: programme.subtitle, episode: programme.episode, summary: programme.summary,
                    otherTitle: row.program.title, otherSubtitle: row.program.subtitle, otherEpisode: row.program.episode,
                    otherSummary: row.program.summary, sameGuideKey: row.key == key,
                    startDifference: row.program.start.timeIntervalSince(programme.start),
                    endDifference: row.program.end.timeIntervalSince(programme.end))
            }
            .flatMap { row in
                (keys[row.key] ?? []).map { index.channels[Int($0)] }.filter { candidate in
                    // A shared fallback name isn't a provider-supplied shared guide identity.
                    row.key != key || (current.guideID != nil && candidate.guideID == current.guideID)
                }
            }
        }
        let candidates = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard selectionIsCurrent() else { return [] }
        return ranked(candidates)
    }
    #endif

    #if os(iOS) || os(tvOS)
    // MARK: Sports Hub streams

    /// Warms what an event tap needs: a downloaded (playable) catalog and its match index. Uses
    /// the same due-only refresh policy as opening Live TV, so it adds no extra downloads.
    func prewarmSportsMatching() {
        guard let providerID = selectedProviderID, sportsPrewarm == nil else { return }
        isPrewarmingSports = true
        sportsPrewarm = Task { [weak self] in
            guard let self else { return }
            defer {
                self.sportsPrewarm = nil
                self.isPrewarmingSports = false
            }
            await self.prepareSelectedProvider()
            guard self.selectedProviderID == providerID else { return }
            _ = await self.sportsChannelIndex(for: providerID)
        }
    }

    /// Local event-to-stream candidates against the selected provider. Reuses one channel index
    /// per catalog revision and one guide-key map per guide generation, and reads only guide
    /// programmes around the event; nothing here touches the network except the due-only
    /// playlist refresh that makes cached channels playable.
    func sportsStreamMatches(for game: KyroSportsGame, now: Date = .now) async -> KyroSportsStreamMatchResult {
        let request = KyroSportsStreamMatchRequest(game: game, now: now)
        guard let providerID = selectedProviderID else {
            return KyroSportsStreamMatcher.emptyResult(for: request, guide: nil, cancelled: false)
        }
        await awaitPlayableCatalog(providerID)
        guard !Task.isCancelled, selectedProviderID == providerID,
              let index = await sportsChannelIndex(for: providerID), !Task.isCancelled else {
            return KyroSportsStreamMatcher.emptyResult(for: request, guide: nil, cancelled: true)
        }
        let guide = guideIndexes[providerID]
        let keys = await guide.asyncFlatMap { await self.sportsGuideKeys(index: index, guide: $0, providerID: providerID) }
        let matcher = Task.detached(priority: .userInitiated) {
            KyroSportsStreamMatcher.match(request: request, index: index, guide: guide, guideKeys: keys)
        }
        return await withTaskCancellationHandler { await matcher.value } onCancel: { matcher.cancel() }
    }

    /// Cached rows are browseable, not playable. A tap needs this session's downloaded catalog,
    /// so wait for a due refresh, but only until the channels are in (never for the guide).
    private func awaitPlayableCatalog(_ providerID: UUID) async {
        guard !playableCatalogs.contains(providerID) else { return }
        let token = UUID()
        sportsPrepare = (token, false)
        Task { [weak self] in
            await self?.prepareSelectedProvider()
            if self?.sportsPrepare?.token == token { self?.sportsPrepare = (token, true) }
        }
        let deadline = Date().addingTimeInterval(Self.sportsCatalogWaitSeconds)
        // The refresh publishes channels before it downloads the guide; stop waiting then.
        while !playableCatalogs.contains(providerID), Date() < deadline, !Task.isCancelled,
              sportsPrepare?.token == token, sportsPrepare?.finished == false {
            try? await Task.sleep(for: .milliseconds(150))
        }
    }

    private func sportsChannelIndex(for providerID: UUID) async -> KyroSportsChannelIndex? {
        let revision = channelCatalogRevision
        if let cached = sportsIndex, cached.providerID == providerID, cached.revision == revision {
            return await cached.task.value
        }
        sportsIndex?.task.cancel()
        sportsIndexValue = nil
        sportsGuideKeyCache = nil
        let catalog = channelCatalogs[providerID] ?? []
        let isLive = playableCatalogs.contains(providerID) && providers.contains(where: { $0.id == providerID })
        let task = Task.detached(priority: .userInitiated) { () -> KyroSportsChannelIndex? in
            // A downloaded catalog holds only web stream URLs; a cached one holds none.
            let playable = isLive ? catalog.filter { ["http", "https"].contains($0.streamURL.scheme?.lowercased() ?? "") } : []
            return KyroSportsChannelIndex.build(channels: playable, providerID: providerID, catalogRevision: revision)
        }
        sportsIndex = (providerID, revision, task)
        let value = await task.value
        if sportsIndex?.revision == revision, sportsIndex?.providerID == providerID { sportsIndexValue = value }
        return value
    }

    private func sportsGuideKeys(index: KyroSportsChannelIndex, guide: EPGIndex, providerID: UUID) async -> [String: [Int32]]? {
        let generation = guideGenerations.generation(for: providerID)
        if let cached = sportsGuideKeyCache, cached.revision == index.catalogRevision,
           cached.providerID == providerID, cached.generation == generation {
            return await cached.task.value
        }
        sportsGuideKeyCache?.task.cancel()
        let task = Task.detached(priority: .userInitiated) { index.guideKeyMap(for: guide) }
        sportsGuideKeyCache = (providerID, index.catalogRevision, generation, task)
        return await task.value
    }

    #if KYRO_INTERNAL_EPG_STORAGE_TOGGLE
    /// INTERNAL TEST builds only: the Sports Match Report for one event, built from the same
    /// cached channel index, guide and guide-key map a tap uses, off the main actor. Nil when no
    /// playable catalog is loaded, or when the provider, catalog or guide changed while building.
    /// No download, no playback.
    func sportsMatchReport(for game: KyroSportsGame, now: Date = .now) async -> KyroSportsMatchReport? {
        guard let providerID = selectedProviderID, playableCatalogs.contains(providerID),
              let index = await sportsChannelIndex(for: providerID), !Task.isCancelled else { return nil }
        let generation = guideGenerations.generation(for: providerID)
        let guide = guideIndexes[providerID]
        let keys = await guide.asyncFlatMap { await self.sportsGuideKeys(index: index, guide: $0, providerID: providerID) }
        guard !Task.isCancelled, guide == nil || keys != nil, selectedProviderID == providerID,
              index.catalogRevision == channelCatalogRevision,
              guideGenerations.generation(for: providerID) == generation else { return nil }
        let mode: KyroSportsMatchReportBuilder.StorageMode = guide.map { $0.isSQLiteBacked ? .sqlite : .memory } ?? .none
        let input = KyroSportsMatchReportBuilder.Input(request: .init(game: game, now: now), index: index, guide: guide,
                                                       guideKeys: keys, guideGeneration: generation,
                                                       storageMode: mode, createdAt: now)
        let work = Task.detached(priority: .utility) { KyroSportsMatchReportBuilder.build(input) }
        let report = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard !Task.isCancelled, selectedProviderID == providerID, index.catalogRevision == channelCatalogRevision,
              guideGenerations.generation(for: providerID) == generation else { return nil }
        return report
    }
    #endif

    /// Starts one-tap playback for an event: discovery, then automatic attempts through the one
    /// Live TV session. The coordinator's phase tells the Sports Hub what to show.
    func playSportsEvent(_ game: KyroSportsGame, now: Date = .now) {
        // Build 39: upcoming, final, postponed and canceled events never start discovery or
        // playback, whichever Sports Hub surface asked.
        guard KyroSportsPlaybackEligibility.isInProgress(game) else { return }
        let coordinator = sportsPlayback
        // Build 46: the event already playing inline keeps playing; a second tap is not a retune.
        guard !(coordinator.isPlaying(game.id) && presentation.isInline) else { return }
        let token = coordinator.beginSearching(game)
        sportsSearchTask?.cancel()
        sportsSearchTask = Task { [weak self] in
            guard let self else { return }
            guard await self.prepareSportsPlayback() else {
                let result = await self.sportsStreamMatches(for: game, now: now)
                guard !Task.isCancelled, token == coordinator.generation else { return }
                coordinator.startUnavailable(result, for: game, token: token,
                                             message: "Close Picture in Picture, then try again.")
                return
            }
            var result = await self.sportsStreamMatches(for: game, now: now)
            guard !Task.isCancelled, token == coordinator.generation else { return }
            #if os(tvOS)
            if let providerID = self.selectedProviderID, !result.indexWasCancelled {
                // Experimental 6: the only automatic candidates are strict same-event matches whose
                // evidence is specific to that channel, ranked by the shared engine.
                let all = result.matches + result.overflowMatches
                let matches = await self.tvConfirmedSportsMatches(all, game: game, providerID: providerID, now: now)
                guard !Task.isCancelled, token == coordinator.generation else { return }
                result.autoPlayCandidates = self.tvWatchLiveQueue(matches, providerID: providerID, now: now)
                TVSmartStreamDiagnostics.recordSelection(considered: all.count, confirmed: matches.count,
                                                         ranked: result.autoPlayCandidates.map(\.channel.name))
            }
            #endif
            coordinator.start(result, for: game, token: token,
                              allowsAutomaticPlayback: KyroSportsPlaybackPolicy.allowsAutomaticPlayback(game, now: now))
        }
    }

    /// Plays a stream the viewer picked on the event's discovery screen. The connecting banner
    /// shows while Live TV's Picture in Picture closes; if it will not close, the discovery screen
    /// returns with the reason instead of the pick silently doing nothing.
    func playSportsStream(_ match: KyroSportsStreamMatch, for game: KyroSportsGame, result: KyroSportsStreamMatchResult) {
        let coordinator = sportsPlayback
        let token = coordinator.beginSearching(game)
        sportsSearchTask?.cancel()
        sportsSearchTask = Task { [weak self] in
            guard let self else { return }
            let ready = await self.prepareSportsPlayback()
            guard !Task.isCancelled, token == coordinator.generation else { return }
            guard ready else {
                coordinator.startUnavailable(result, for: game, token: token,
                                             message: "Close Picture in Picture, then try again.")
                return
            }
            coordinator.playChosen(match, game: game, result: result)
        }
    }

    /// What the guide shows now on each channel, for stream rows without a matched listing. Reads
    /// at most 40 channels off the main actor; never touches the network.
    func sportsCurrentProgrammes(for channels: [LiveTVChannel], at date: Date = .now) async -> [String: EPGProgram] {
        guard let providerID = selectedProviderID, let guide = guideIndexes[providerID], !channels.isEmpty else { return [:] }
        let list = Array(channels.prefix(40))
        return await Task.detached(priority: .userInitiated) {
            var found: [String: EPGProgram] = [:]
            for channel in list {
                if Task.isCancelled { break }
                guard let key = guide.channelKey(guideID: channel.guideID, name: channel.name) else { continue }
                if !guide.isResident(channelKey: key) { guide.prefetch(channelKeys: [key]) }
                if let current = guide.nowNext(channelKey: key, at: date).current { found[channel.id] = current }
            }
            return found
        }.value
    }

    func cancelSportsPlayback() {
        sportsSearchTask?.cancel()
        sportsSearchTask = nil
        sportsPlayback.cancel()
    }

    /// Live TV's own Picture in Picture window must close before the session is retuned headless;
    /// otherwise the window would show the attempts. False when it does not close in time.
    /// An inline stream for another event ends first, so its audio never runs under the attempts
    /// and an event with nothing to try leaves no stream playing behind the discovery screen.
    private func prepareSportsPlayback() async -> Bool {
        observeSportsSessionIfNeeded()
        switch presentation.phase {
        case .idle:
            return true
        case .inline:
            presentation.releaseInline()
            endPlayback()
            return true
        case .presented, .restoring:
            return false
        case .pictureInPicture:
            presentation.stopPictureInPicture?()
            for _ in 0..<30 {
                try? await Task.sleep(for: .milliseconds(100))
                if presentation.phase == .idle { return true }
            }
            return false
        }
    }

    /// Re-reads the session and presentation for the coordinator on every change.
    private func observeSportsSessionIfNeeded() {
        guard !isObservingSportsSession else { return }
        isObservingSportsSession = true
        observeSportsSession()
    }

    private func observeSportsSession() {
        withObservationTracking {
            _ = playerSession.state
            _ = playerSession.activeChannelID
            _ = presentation.phase
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.sportsPlayback.sessionDidChange()
                if self.sportsPlayback.phase == .presented, self.presentation.phase == .idle {
                    self.sportsPlayback.playerClosed()
                }
                self.observeSportsSession()
            }
        }
    }
    #endif

    private func isPlayable(_ channel: LiveTVChannel) -> Bool {
        Self.isPlayable(channel) { id in providers.contains(where: { $0.id == id }) }
    }

    /// IDs of the configured providers, so a long channel list can be checked off the main actor.
    var playableProviderIDs: Set<UUID> { Set(providers.map(\.id)) }

    /// The playback gate as a pure check: a configured provider's channel with a web stream URL.
    nonisolated static func isPlayable(_ channel: LiveTVChannel, isKnownProvider: (UUID) -> Bool) -> Bool {
        guard let providerID = UUID(uuidString: String(channel.id.prefix(36))), isKnownProvider(providerID),
              let scheme = channel.streamURL.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    private func rejectCachedPlayback() {
        if selectedProviderID != nil { errorMessage = playlistRefresh == nil
            ? "This channel isn’t available right now. Refresh the provider, then try again."
            : "Channels are still updating. Try again in a moment." }
    }

    func toggleFavorite(_ channel: LiveTVChannel) {
        if !favoriteChannelIDs.insert(channel.id).inserted { favoriteChannelIDs.remove(channel.id) }
        defaults.set(favoriteChannelIDs.sorted(), forKey: Self.favoritesKey)
        if UUID(uuidString: String(channel.id.prefix(36))) == selectedProviderID { scheduleHomePreviewRebuild() }
    }

    func isFavorite(_ channel: LiveTVChannel) -> Bool {
        favoriteChannelIDs.contains(channel.id)
    }

    /// Called only after the player session accepts a playing-ready transition for its current
    /// generation. The exact channel must still resolve in its provider's current catalog.
    private func recordPlayingReady(channelID: String, generation: Int) {
        let session = playerSession
        let providerID = UUID(uuidString: String(channelID.prefix(36)))
        guard let entry = LiveTVRecentHistory.playingReadyEntry(
                  channelID: channelID, generation: generation,
                  currentGeneration: session.controller.generation, activeChannelID: session.activeChannelID,
                  isPlaying: session.state == .playing,
                  providerIsPresent: providerID.map { id in providers.contains(where: { $0.id == id }) } ?? false,
                  validChannelIDs: providerID.flatMap { channelCatalogs[$0] }.map { Set($0.map(\.id)) } ?? []),
              recentlyWatchedRecords.first != entry else { return }
        recentlyWatchedRecords = LiveTVRecentHistory.inserting(entry, into: recentlyWatchedRecords)
        recentHistoryStore.save(recentlyWatchedRecords)
        if selectedProviderID == providerID { scheduleHomePreviewRebuild() }
    }

    private func pruneRecentHistory(for providerID: UUID, validChannels: [LiveTVChannel]) {
        let validIDs = Set(validChannels.map(\.id))
        let updated = LiveTVRecentHistory.pruning(recentlyWatchedRecords, providerID: providerID,
                                                  validChannelIDs: validIDs)
        guard updated != recentlyWatchedRecords else { return }
        recentlyWatchedRecords = updated
        recentHistoryStore.save(updated)
    }

    /// Rebuild only when the active provider's catalog, favorites, or recents change. The scan
    /// runs off-main, retains only the bounded Home selections, and rejects stale generations.
    /// Same-provider rebuilds leave the current rails on screen until the replacement lands; a
    /// provider change or a missing catalog clears them at once.
    private func scheduleHomePreviewRebuild() {
        homePreviewGeneration &+= 1
        let generation = homePreviewGeneration
        homePreviewTask?.cancel()
        homePreviewWork?.cancel()
        guard let providerID = selectedProviderID, let catalog = channelCatalogs[providerID] else {
            publishHomePreview(.empty, providerID: nil)
            return
        }
        if homePreviewProviderID != providerID { publishHomePreview(.empty, providerID: nil) }
        let favoriteIDs = favoriteChannelIDs
        let records = recentlyWatchedRecords
        let work = Task.detached(priority: .utility) {
            LiveTVHomeChannelPreview.resolve(catalog: catalog, favoriteIDs: favoriteIDs,
                                             recentRecords: records, providerID: providerID)
        }
        homePreviewWork = work
        homePreviewTask = Task { [weak self] in
            let result = await work.value
            guard !Task.isCancelled, let self,
                  self.homePreviewGeneration == generation,
                  self.selectedProviderID == providerID,
                  self.channelCatalogs[providerID] != nil else { return }
            self.publishHomePreview(result, providerID: providerID)
        }
    }

    /// Both rails change in one main-actor turn, and unchanged rails are not reassigned, so views
    /// see one consistent update rather than an intermediate half-built state.
    private func publishHomePreview(_ result: LiveTVHomeChannelPreview.Result, providerID: UUID?) {
        homePreviewProviderID = providerID
        if homeFavoriteChannels != result.favorites { homeFavoriteChannels = result.favorites }
        if homeRecentChannels != result.recents { homeRecentChannels = result.recents }
        scheduleUpNextRebuild()
    }

#if DEBUG
    /// Test-only: waits for the Home preview rebuild scheduled most recently, if any.
    func homePreviewRebuildForTesting() async {
        await homePreviewTask?.value
    }
#endif

    /// Resolves only the active provider's bounded Home favorites. SQLite misses are prefetched
    /// inside the detached task, so guide disk reads never block the main actor.
    private func scheduleUpNextRebuild() {
        upNextGeneration &+= 1
        let generation = upNextGeneration
        upNextTask?.cancel()

        guard let providerID = selectedProviderID,
              !isGuideStale,
              let index = guideIndexes[providerID],
              !homeFavoriteChannels.isEmpty else {
            homeUpNext = []
            return
        }

        let favorites = homeFavoriteChannels
        let now = Date()
        let interval = DateInterval(start: now, end: now.addingTimeInterval(7 * 24 * 60 * 60))
        let task = Task.detached(priority: .utility) {
            var candidates: [LiveTVUpNextResolver.Candidate] = []
            candidates.reserveCapacity(favorites.count)
            for channel in favorites {
                guard let key = index.channelKey(guideID: channel.guideID, name: channel.name) else { continue }
                if !index.isResident(channelKey: key) { index.prefetch(channelKeys: [key]) }
                candidates.append(.init(channel: channel, programs: index.programs(channelKey: key, overlapping: interval)))
            }
            return LiveTVUpNextResolver.resolve(candidates: candidates, providerID: providerID, now: now)
        }
        upNextTask = Task { [weak self] in
            let result = await task.value
            guard !Task.isCancelled, let self,
                  self.upNextGeneration == generation,
                  self.selectedProviderID == providerID,
                  !self.isGuideStale else { return }
            self.homeUpNext = result
        }
    }

#if DEBUG
    func upNextRebuildForTesting() async {
        await upNextTask?.value
    }
#endif

    func programPair(for channel: LiveTVChannel, at date: Date = .now) -> LiveTVProgramPair {
        guard let providerID = UUID(uuidString: String(channel.id.prefix(36))) else {
            return LiveTVProgramPair(current: nil, next: nil)
        }
        guard let index = guideIndexes[providerID] else { return LiveTVProgramPair(current: nil, next: nil) }
        if index.isSQLiteBacked {
            _ = guideResidencyRevision
            requestResidencyIfNeeded(index, providerID: providerID, channel: channel)
        }
        let key = channelKey(for: channel, in: index)
        var pair = key.map { index.nowNext(channelKey: $0, at: date) } ?? .empty
        #if os(tvOS)
        if pair.current == nil, let shortKey = shortGuideAlias(for: channel),
           index.programsByChannel[shortKey] != nil {
            let short = index.nowNext(channelKey: shortKey, at: date)
            pair = EPGNowNext(current: short.current, next: pair.next ?? short.next)
        }
        #endif
        return LiveTVProgramPair(current: pair.current.map(LiveTVProgram.init), next: pair.next.map(LiveTVProgram.init))
    }

    func guideChannelRevision(for channel: LiveTVChannel) -> Int {
        guideChannelRevisions[channel.id] ?? 0
    }

    /// True while a known SQLite channel is waiting for, or undergoing, its background load.
    /// This distinguishes a transient empty resident-window lookup from a genuinely empty guide.
    func isGuideChannelLoading(_ channel: LiveTVChannel) -> Bool {
        _ = guideResidencyRevision
        guard let providerID = UUID(uuidString: String(channel.id.prefix(36))),
              let index = guideIndexes[providerID], index.isSQLiteBacked,
              let key = channelKey(for: channel, in: index),
              !index.isResident(channelKey: key) else { return false }
        return !residencyFailed.contains(key) &&
            (residencyPending.contains(key) || residencyInFlight.contains(key))
    }

    /// True when this channel's guide row will not change until the guide itself does: its
    /// listings are loaded, it has no listings, or it has no guide at all. False while they could
    /// still arrive (queued, loading, or not yet asked for). Guide rows cache only settled values,
    /// so a row built before its listings loaded asks again on its next build (Build 61).
    func isGuideChannelSettled(_ channel: LiveTVChannel) -> Bool {
        guard let providerID = UUID(uuidString: String(channel.id.prefix(36))),
              let index = guideIndexes[providerID], index.isSQLiteBacked,
              let key = channelKey(for: channel, in: index) else { return true }
        return index.isResident(channelKey: key) || residencyFailed.contains(key)
    }

    /// Listings for one channel that overlap `interval`, in airing order. Empty when its guide is
    /// missing or no longer usable.
    func guidePrograms(for channel: LiveTVChannel, overlapping interval: DateInterval) -> [EPGProgram] {
        guard !isGuideStale,
              let providerID = UUID(uuidString: String(channel.id.prefix(36))),
              let index = guideIndexes[providerID] else { return [] }
        let base: [EPGProgram]
        if let key = channelKey(for: channel, in: index) {
            if index.isSQLiteBacked, !index.isResident(channelKey: key) {
                queueResidency(index, providerID: providerID, key: key, channelID: channel.id)
            }
            base = index.programs(channelKey: key, overlapping: interval)
        } else {
            base = []
        }
        #if os(tvOS)
        if let shortKey = shortGuideAlias(for: channel), index.programsByChannel[shortKey] != nil {
            let short = index.programs(channelKey: shortKey, overlapping: interval)
            if base.isEmpty { return short }
            // A name-matched full guide still wins when it has a listing for this time.
            let uncovered = short.filter { candidate in
                !base.contains { $0.start < candidate.end && candidate.start < $0.end }
            }
            if !uncovered.isEmpty { return (base + uncovered).sorted { $0.start < $1.start } }
        }
        #endif
        return base
    }

    private func shortGuideID(for channel: LiveTVChannel, streamID: Int) -> String {
        shortGuideAlias(for: channel) ?? channel.guideID ?? String(streamID)
    }

    private func shortGuideAlias(for channel: LiveTVChannel) -> String? {
        #if os(tvOS)
        guard AppEdition.current == .marqueeTV else { return nil }
        return TVLiveGuideShortIdentity.streamAlias(guideID: channel.guideID, streamID: channel.streamID)
        #else
        return nil
        #endif
    }

    // MARK: SQLite-backed guide residency
    //
    // A SQLite guide answers lookups from a bounded in-memory window and never reads disk on the
    // main actor. A channel outside the window reads as empty, is queued here, loaded on a background
    // task, and its row is then invalidated (the same targeted invalidation short guides use).

    /// The channel's key in `index`, memoized until the next guide publication.
    private func channelKey(for channel: LiveTVChannel, in index: EPGIndex) -> String? {
        if let memo = channelKeyMemo[channel.id], memo.guideID == channel.guideID, memo.name == channel.name {
            return memo.key
        }
        let key = index.channelKey(guideID: channel.guideID, name: channel.name)
        if channelKeyMemo.count >= LiveTVCatalogLimits.maximumChannels { channelKeyMemo.removeAll(keepingCapacity: true) }
        channelKeyMemo[channel.id] = LiveTVChannelKeyMemo(guideID: channel.guideID, name: channel.name, key: key)
        return key
    }

    private func requestResidencyIfNeeded(_ index: EPGIndex, providerID: UUID, channel: LiveTVChannel) {
        guard let key = channelKey(for: channel, in: index),
              !index.isResident(channelKey: key) else { return }
        queueResidency(index, providerID: providerID, key: key, channelID: channel.id)
    }

    private func queueResidency(_ index: EPGIndex, providerID: UUID, key: String, channelID: String) {
        guard let guideID = index.sqlite?.guide.id else { return }
        if residencyGuideID != guideID {
            residencyGuideID = guideID
            residencyFailed.removeAll()
            residencyPending.removeAll()
            residencyInFlight.removeAll()
        }
        guard !residencyFailed.contains(key) else { return }
        residencyProviderID = providerID
        // A full queue drops its oldest request, a row the viewer has most likely scrolled past.
        // That row is not marked failed, so it asks again when it is next built.
        residencyPending.request(key, channelID: channelID)
        guard residencyTask == nil else { return }
        residencyTask = Task { [weak self] in await self?.drainResidency() }
    }

    private func drainResidency() async {
        while !Task.isCancelled, !residencyPending.isEmpty {
            guard let providerID = residencyProviderID, let index = guideIndexes[providerID],
                  let guideID = index.sqlite?.guide.id, guideID == residencyGuideID else {
                residencyPending.removeAll()
                break
            }
            // Newest first: the rows on screen when a fling stops load before the ones it passed.
            let batch = residencyPending.takeNewest(Self.residencyBatch)
            residencyInFlight.formUnion(batch.map(\.key))
            let keys = batch.map(\.key)
            let prefetchID = UUID()
            let prefetchStartedAt = ProcessInfo.processInfo.systemUptime
            LiveTVStartupTrace.recordEPG("prefetch_started", operationID: prefetchID,
                                         startedAt: prefetchStartedAt, count: keys.count,
                                         backend: "sqlite")
#if DEBUG
            if let residencyPrefetchHookForTesting {
                await residencyPrefetchHookForTesting(index, keys)
            } else {
                await Task.detached(priority: .userInitiated) { index.prefetch(channelKeys: keys) }.value
            }
#else
            await Task.detached(priority: .userInitiated) { index.prefetch(channelKeys: keys) }.value
#endif
            LiveTVStartupTrace.recordEPG("prefetch_finished", operationID: prefetchID,
                                         startedAt: prefetchStartedAt, count: keys.count,
                                         backend: "sqlite")
            residencyInFlight.subtract(keys)
            guard !Task.isCancelled else {
                residencyPending.removeAll()
                residencyInFlight.removeAll()
                residencyTask = nil
                return
            }
            guard residencyProviderID == providerID, residencyGuideID == guideID,
                  guideIndexes[providerID]?.sqlite?.guide.id == guideID else { continue }
            for (key, channelIDs) in batch {
                if index.isResident(channelKey: key) {
                    for id in channelIDs { guideChannelRevisions[id, default: 0] &+= 1 }
                } else {
                    residencyFailed.insert(key)
                }
            }
            guideResidencyRevision &+= 1
            if selectedProviderID == providerID { scheduleUpNextRebuild() }
        }
        residencyTask = nil
    }

    /// Loads the first screenful of channels so a restored or refreshed SQLite guide paints complete.
    private func warmGuideWindow(_ providerID: UUID) {
        guard let index = guideIndexes[providerID], index.isSQLiteBacked else { return }
        for channel in (channelCatalogs[providerID] ?? []).prefix(Self.warmGuideChannels) {
            requestResidencyIfNeeded(index, providerID: providerID, channel: channel)
        }
    }

#if DEBUG
    /// Narrow test seam: installs a guide into the service and leaves its real residency request,
    /// batching, de-duplication, revision and stale-result logic untouched.
    func installGuideForResidencyTesting(_ index: EPGIndex, providerID: UUID, channels: [LiveTVChannel],
                                         selectProvider: Bool = true) {
        if !providers.contains(where: { $0.id == providerID }) {
            providers.append(LiveTVProvider(id: providerID, name: "Residency test", channelCount: channels.count,
                                            lastRefreshed: nil, kind: .m3u))
        }
        if selectProvider { selectedProviderID = providerID; scheduleHomePreviewRebuild() }
        channelCatalogs[providerID] = channels
        setGuideIndex(index, for: providerID)
        isGuideStale = false
        residencyFailed.removeAll()
    }

    func waitForResidencyForTesting() async {
        while let task = residencyTask { await task.value }
    }

    var pendingResidencyCountForTesting: Int { residencyPending.count }
#endif

    private func fetch(_ address: String, maximumBytes: Int) async throws -> Data {
        guard let url = URL(string: address), Self.isWebURL(address) else {
            throw LiveTVError.invalidConfiguration
        }
        return try await fetch(url, maximumBytes: maximumBytes)
    }

    private func fetchCatalogFile(_ url: URL) async throws -> URL {
        let session = self.session
        let maximumBytes = Self.maximumPlaylistBytes
        let work = Task.detached(priority: .utility) {
            try await LiveTVBoundedDownload.fetch(url, session: session, maximumBytes: maximumBytes)
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    private func fetch(_ url: URL, maximumBytes: Int) async throws -> Data {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil else {
            throw LiveTVError.invalidConfiguration
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/x-mpegURL, application/xml, text/xml, */*", forHTTPHeaderField: "Accept")
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw LiveTVError.providerRejected
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw LiveTVError.providerRejected
        }
        if http.expectedContentLength > Int64(maximumBytes) || data.count > maximumBytes {
            throw LiveTVError.responseTooLarge
        }
        return data
    }

    private func persistProviders() {
        guard let data = try? JSONEncoder().encode(providers) else { return }
        defaults.set(data, forKey: Self.providersKey)
    }

    private func snapshotSecrets(providerID: UUID) -> LiveTVSnapshotSecrets {
        guard let source = loadSourceConfiguration(providerID: providerID) else { return LiveTVSnapshotSecrets() }
        return LiveTVSnapshotSecrets(source: source)
    }

    private func loadSourceConfiguration(providerID: UUID) -> LiveTVSourceConfiguration? {
        guard let serialized = secretStore.read(account: Self.secretAccount(providerID)),
              let data = serialized.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(LiveTVSourceConfiguration.self, from: data)
    }

    /// Addresses for cached Xtream channels, so they play at launch instead of after the whole
    /// playlist has downloaded again. Built in memory; the snapshot holds no address or credential.
    private func cachedStreamAddress(providerID: UUID) -> @Sendable (Int) -> URL? {
        guard let source = loadSourceConfiguration(providerID: providerID), source.kind == .xtream,
              let server = source.serverURL, let username = source.username, let password = source.password else {
            return { _ in nil }
        }
        let formats = providers.first { $0.id == providerID }?.allowedOutputFormats ?? []
        return { streamID in
            try? XtreamURLBuilder.streamURL(server: server, username: username, password: password,
                                            streamID: streamID, extension: nil, allowedOutputFormats: formats)
        }
    }

    private static func epgFeedSource(_ source: LiveTVSourceConfiguration) -> EPGFeedSource? {
        switch source.kind {
        case .m3u:
            return source.xmltvURL.flatMap(webURL).map(EPGFeedSource.xmltv)
        case .xtream:
            guard let server = source.serverURL, let username = source.username, let password = source.password else { return nil }
            return .xtream(server: server, username: username, password: password)
        }
    }

    /// Whether the provider shows a full guide, not just Xtream short-guide listings.
    func hasFullGuide(_ providerID: UUID) -> Bool { showsFullGuide(providerID) }

    private func showsFullGuide(_ providerID: UUID) -> Bool {
        guideIndexes[providerID].map { !$0.isShortGuideOnly } ?? false
    }

    /// The provider's current guide generation; see `guideGenerations`.
    func guideGeneration(for providerID: UUID) -> Int { guideGenerations.generation(for: providerID) }

    /// The provider's published guide index, for read-only consumers such as program search.
    func guideIndex(for providerID: UUID) -> EPGIndex? { guideIndexes[providerID] }

    /// The only writer of `guideIndexes`, so no install, replacement or removal can skip
    /// `guideGenerations`. Clearing a provider that has no guide changes nothing.
    private func setGuideIndex(_ index: EPGIndex?, for providerID: UUID) {
        guard index != nil || guideIndexes[providerID] != nil else { return }
        channelKeyMemo.removeAll(keepingCapacity: true)
        guideIndexes[providerID] = index
        guideGenerations.advance(providerID)
        KyroPerformanceDiagnostics.event("Guide publish", .guidePublication)
    }

    private func invalidateAllGuideRows() {
        guideRevision &+= 1
        guideChannelRevisions.removeAll(keepingCapacity: true)
    }

    private func updateGuideFreshness(for providerID: UUID) {
        guard selectedProviderID == providerID else { return }
        guard let index = guideIndexes[providerID] else {
            isGuideStale = true
            scheduleUpNextRebuild()
            return
        }
        isGuideStale = !epg.policy.freshness(of: index, now: .now).isUsable
        scheduleUpNextRebuild()
    }

    private static func secretAccount(_ id: UUID) -> String { "provider.\(id.uuidString)" }

    nonisolated private static func isWebURL(_ value: String) -> Bool {
        guard let components = URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return false
        }
        return ["http", "https"].contains(components.scheme?.lowercased() ?? "")
            && components.host != nil
    }

    nonisolated private static func webURL(_ value: String) -> URL? {
        guard let components = URLComponents(string: value), ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
              components.host != nil else { return nil }
        return components.url
    }
}

@MainActor
protocol LiveTVSecretStore {
    func read(account: String) -> String?
    func save(_ value: String, account: String) -> Bool
    func remove(account: String) -> Bool
}

@MainActor
struct KeychainLiveTVSecretStore: LiveTVSecretStore {
    private let keychain = SharedKeychain(service: SharedStorage.keychainService + ".livetv")

    func read(account: String) -> String? { keychain.get(account) }
    func save(_ value: String, account: String) -> Bool { keychain.set(value, for: account) }
    func remove(account: String) -> Bool { keychain.delete(account) }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

#if os(iOS) || os(tvOS)
// MARK: - Sports Hub playback driver

extension LiveTVService: KyroSportsPlaybackDriving {
    /// Whether a Sports Hub event owns the current or pending playback.
    var sportsPlaybackIsActive: Bool {
        sportsPlayback.isBusy || sportsPlayback.context != nil
    }

    var sportsPlaybackState: LiveTVPlaybackState { playerSession.state }
    var sportsPlaybackChannelID: String? { playerSession.activeChannelID }
    var sportsPlaybackFailureIsTerminal: Bool {
        guard playerSession.state == .failed else { return false }
        #if os(tvOS)
        if let message = playerSession.errorMessage,
           [LiveTVPlaybackFailure.rateLimited, .refused, .authentication, .engineUnavailable]
            .contains(where: { $0.message == message }) { return true }
        #endif
        return playerSession.errorMessage == LiveTVPlaybackFailure.otherVideoActive.message
    }

    #if os(tvOS)
    var sportsPlaybackTerminalMessage: String {
        playerSession.errorMessage ?? "Playback is unavailable right now."
    }
    #endif

    func sportsResolve(_ channel: LiveTVChannel) -> LiveTVChannel? {
        #if os(tvOS)
        guard let selectedProviderID, channel.id.hasPrefix(selectedProviderID.uuidString + ":") else { return nil }
        #endif
        let resolved: LiveTVChannel?
        if let index = sportsIndexValue, index.providerID == selectedProviderID,
           index.catalogRevision == channelCatalogRevision {
            resolved = index.channel(id: channel.id)
        } else {
            resolved = channels.first { $0.id == channel.id }
        }
        guard let resolved, canPlay(resolved) else { return nil }
        return resolved
    }

    #if os(tvOS)
    func sportsStartupTimedOut(channelID: String) {
        guard playerSession.activeChannelID == channelID, playerSession.state == .connecting else { return }
        playerSession.controller.finishSmartObservation(failure: true)
    }
    #endif

    /// Picture in Picture is bound by the player once it is on screen, never here, so a stream
    /// still being tested can never end up in an automatic Picture in Picture window.
    func sportsStartPlayback(_ channel: LiveTVChannel) {
        #if os(tvOS)
        TVSmartStreamDiagnostics.recordAttempt(channel.name, outcome: "attempt")
        #endif
        playerSession.play(channel, startupTrace: LiveTVStartupTrace(
            channelID: channel.id, backend: activeEPGStorageMode == .sqlite ? "sqlite" : "memory"))
    }

    /// Build 46: the verified stream plays in Sports Hub's inline player. Expanding it presents
    /// the full-screen player over the shell, so no Live TV tab is selected first.
    func sportsPresentPlayer(_ channel: LiveTVChannel) {
        errorMessage = nil
        Task { await refreshShortEPG(for: channel) }
        #if os(tvOS)
        TVSmartStreamDiagnostics.recordAttempt(channel.name, outcome: "selected")
        // Apple TV has no inline Sports player: the verified stream opens in the shared
        // full-screen player over the Sports feed, and Back returns to the feed.
        _ = presentation.select(channel, from: .shell)
        #else
        if !presentation.showInline(channel) {
            // Only reachable if a cover or Picture in Picture took over between the attempt and
            // its success; the stream then opens full screen as before.
            _ = presentation.select(channel, from: .shell)
        }
        #endif
    }

    /// The inline player's Stop. The event context ends with it.
    func stopSportsInlinePlayback() {
        presentation.closeInline()
    }

    func sportsRetunePresentedPlayer(_ channel: LiveTVChannel) -> Bool {
        playFromPlayerPicker(channel)
    }

    func sportsStopPlayback() {
        endPlayback()
    }
}

// MARK: - Sports Hub Live Now source

extension LiveTVService: KyroSportsLiveNowSource {
    var liveNowAvailability: KyroSportsLiveNowAvailability {
        guard let providerID = selectedProviderID, providers.contains(where: { $0.id == providerID }) else {
            return .noProvider
        }
        // Cached rows are not playable; wait for this session's download (Sports Hub prewarm
        // runs the due-only refresh). Live Now itself never starts one.
        guard playableCatalogs.contains(providerID) else {
            return isLoading || playlistRefresh != nil || isPrewarmingSports ? .catalogLoading : .catalogUnavailable
        }
        return .ready(KyroSportsLiveNowRevision(providerID: providerID, catalogRevision: channelCatalogRevision,
                                                guideGeneration: guideGenerations.generation(for: providerID)))
    }

    /// The same local matcher as a tap, against the cached channel index and guide-key map, at
    /// utility priority. No playlist wait, no download, no playback.
    func liveNowMatches(for game: KyroSportsGame, now: Date) async -> KyroSportsStreamMatchResult? {
        guard case .ready(let revision) = liveNowAvailability,
              let index = await sportsChannelIndex(for: revision.providerID), !Task.isCancelled,
              index.catalogRevision == revision.catalogRevision else { return nil }
        let guide = guideIndexes[revision.providerID]
        let keys = await guide.asyncFlatMap { await self.sportsGuideKeys(index: index, guide: $0, providerID: revision.providerID) }
        guard !Task.isCancelled, guide == nil || keys != nil else { return nil }
        let request = KyroSportsStreamMatchRequest(game: game, now: now)
        let work = Task.detached(priority: .utility) {
            KyroSportsStreamMatcher.match(request: request, index: index, guide: guide, guideKeys: keys)
        }
        let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        return Task.isCancelled || result.indexWasCancelled ? nil : result
    }
}

private extension Optional {
    func asyncFlatMap<U>(_ transform: (Wrapped) async -> U?) async -> U? {
        guard let value = self else { return nil }
        return await transform(value)
    }
}
#endif

// MARK: - Archive access
//
// The only places that touch the provider account for catch-up. Every URL built here carries the
// account's credentials, so none of them is logged, stored outside the session or shown.
extension LiveTVService {
    /// The provider's panel clock, from its last account refresh.
    func panelClock(providerID: UUID) -> LiveTVPanelClock? {
        providers.first { $0.id == providerID }?.panelClock
    }

    /// `get_simple_data_table` for one channel: its past and future listings with `has_archive`.
    func fetchArchiveListingData(for channel: LiveTVChannel) async throws -> Data {
        guard let streamID = channel.streamID,
              let providerID = UUID(uuidString: String(channel.id.prefix(36))),
              let source = loadSourceConfiguration(providerID: providerID), source.kind == .xtream,
              let server = source.serverURL, let username = source.username, let password = source.password else {
            throw LiveTVError.invalidConfiguration
        }
        let url = try XtreamURLBuilder.apiURL(server: server, username: username, password: password,
                                             action: "get_simple_data_table", streamID: streamID)
        return try await fetch(url, maximumBytes: 2 * 1024 * 1024)
    }

    /// The archive address for a request, in the panel's zone.
    func archiveURL(for request: LiveTVArchiveRequest, providerID: UUID, zone: TimeZone,
                    format: XtreamArchiveURLFormat) -> URL? {
        guard let source = loadSourceConfiguration(providerID: providerID), source.kind == .xtream,
              let server = source.serverURL, let username = source.username, let password = source.password else {
            return nil
        }
        return try? XtreamArchiveURLBuilder.url(server: server, username: username, password: password,
                                                request: request, zone: zone, format: format)
    }
}

#if os(tvOS)
// MARK: - Radio (Marquee Experimental 4)

/// What Radio reads from Live TV. Radio organises the music channels already in the catalog;
/// it never imports a second copy, and never keeps a stream address after playback ends.
extension LiveTVService {
    /// One provider's channels, restoring the cached catalog first when it isn't in memory yet.
    /// The array is shared with Live TV (copy on write), so handing it to an indexer costs nothing.
    func radioCatalog(providerID: UUID) async -> [LiveTVChannel]? {
        if channelCatalogs[providerID] == nil { await restoreCachedState(for: providerID) }
        return channelCatalogs[providerID]
    }

    /// The channel by its catalog ID, when its provider's catalog is in memory.
    func radioChannel(id: String) -> LiveTVChannel? {
        guard let providerID = UUID(uuidString: String(id.prefix(36))) else { return nil }
        return channelCatalogs[providerID]?.first { $0.id == id }
    }

    /// True when the channel can be played now: a configured provider and a web stream address.
    /// A cached M3U channel whose playlist has not been downloaded again is not.
    func radioChannelIsPlayable(_ channel: LiveTVChannel) -> Bool { isPlayable(channel) }

    /// Whether the provider is Xtream and which output formats it allows (for the HLS fallback).
    func radioStreamOptions(providerID: UUID) -> (isXtream: Bool, formats: [String]) {
        let provider = providers.first { $0.id == providerID }
        return (provider?.kind == .xtream, provider?.allowedOutputFormats ?? [])
    }

    /// Live TV's favorite store is the one source of truth for IPTV music favorites, so a heart
    /// in Radio and a star in Live TV never disagree.
    func toggleRadioFavorite(channelID: String) {
        if !favoriteChannelIDs.insert(channelID).inserted { favoriteChannelIDs.remove(channelID) }
        defaults.set(favoriteChannelIDs.sorted(), forKey: Self.favoritesKey)
        if UUID(uuidString: String(channelID.prefix(36))) == selectedProviderID { scheduleHomePreviewRebuild() }
    }
}
#endif
