#if os(iOS) || KYRO_LIVETV_HOST_TESTS
import Foundation
import Observation

/// What a paged channel list reads from Live TV. `LiveTVService` is the production source; host
/// checks use an in-memory catalog of the same size as the device's.
@MainActor
protocol LiveTVChannelPageSource: AnyObject {
    var selectedProviderID: UUID? { get }
    var channelCatalogRevision: Int { get }
    var favoriteChannelIDs: Set<String> { get }
    func channelPage(providerID: UUID, query: String, category: String?, favoritesOnly: Bool,
                     offset: Int, limit: Int) async -> [LiveTVChannel]
    func channelCount(providerID: UUID, query: String, category: String?, favoritesOnly: Bool) async -> Int
    func channelOffset(providerID: UUID, channelID: String, query: String, category: String?,
                       favoritesOnly: Bool) async -> Int?
}

/// Bounded iOS projection of one provider catalog query. It retains only pages the viewer has
/// reached and cancels stale work when provider, catalog generation, or filters change.
///
/// Build 162: `loadedIdentity` names the query the published rows answer. A list shows rows only
/// while that identity matches its own filters (`isShowingResults`), so a category title can no
/// longer sit over another category's channels while a reload is pending or was never started.
@MainActor
@Observable
final class LiveTVPagedChannelModel {
    static let pageSize = 200
    static let maximumRetainedChannels = 1_000

    private(set) var channels: [LiveTVChannel] = []
    private(set) var totalCount = 0
    private(set) var isLoading = false
    private(set) var hasMoreBefore = false
    private(set) var hasMoreAfter = false
    /// The query `channels` and `totalCount` belong to. Nil until a first page publishes.
    private(set) var loadedIdentity: Identity?

    @ObservationIgnored private var request: Task<Void, Never>?
    @ObservationIgnored private var identity: Identity?
    /// True while the first page of `identity` is still being fetched.
    @ObservationIgnored private var isFirstPagePending = false
    @ObservationIgnored private var startOffset = 0

    struct Identity: Equatable, Sendable {
        let providerID: UUID
        let catalogRevision: Int
        let query: String
        let category: String?
        let favoritesOnly: Bool
        /// Only a Favorites list changes when a star changes. Every other list keeps its rows and
        /// scroll position; its stars read the service directly.
        let favoritesSignature: Int

        init(providerID: UUID, catalogRevision: Int, query: String, category: String?,
             favoritesOnly: Bool, favoriteIDs: Set<String>) {
            self.providerID = providerID
            self.catalogRevision = catalogRevision
            self.query = query.trimmingCharacters(in: .whitespacesAndNewlines)
            self.category = category
            self.favoritesOnly = favoritesOnly
            favoritesSignature = favoritesOnly ? favoriteIDs.hashValue : 0
        }
    }

    var resultCount: Int { totalCount }

    var groups: [String: [LiveTVChannel]] {
        Dictionary(grouping: channels, by: \LiveTVChannel.category)
    }

    var orderedCategories: [String] {
        var seen = Set<String>()
        return channels.compactMap { seen.insert($0.category).inserted ? $0.category : nil }
    }

    /// Whether the published rows answer these filters. The search text may lag by one debounce
    /// (typing keeps the last results up); provider, catalog, category and Favorites never may.
    func isShowingResults(providerID: UUID?, catalogRevision: Int, category: String?,
                          favoritesOnly: Bool) -> Bool {
        guard let loadedIdentity, let providerID else { return false }
        return loadedIdentity.providerID == providerID
            && loadedIdentity.catalogRevision == catalogRevision
            && loadedIdentity.category == category
            && loadedIdentity.favoritesOnly == favoritesOnly
    }

    func reset(service: any LiveTVChannelPageSource, providerID: UUID?, catalogRevision: Int,
               query: String, category: String?, favoritesOnly: Bool) {
        guard let providerID else {
            request?.cancel()
            request = nil
            identity = nil
            loadedIdentity = nil
            isFirstPagePending = false
            channels = []
            totalCount = 0
            hasMoreBefore = false
            hasMoreAfter = false
            startOffset = 0
            isLoading = false
            return
        }
        let next = Identity(providerID: providerID, catalogRevision: catalogRevision, query: query,
                            category: category, favoritesOnly: favoritesOnly,
                            favoriteIDs: service.favoriteChannelIDs)
        // SwiftUI can call updateSearch from both the home tab and its pushed destination.
        // A repeated update for the same query must not cancel the in-flight request: doing so
        // left `isLoading` true forever because the cancelled task correctly refused publication.
        // Build 162: the same identity is still reloaded when its first page never published
        // (a `cancel()` dropped it), which previously left the list empty until filters changed.
        if next == identity, isFirstPagePending || loadedIdentity == next { return }
        request?.cancel()
        identity = next
        isFirstPagePending = true
        isLoading = true
        request = Task { [weak self, weak service] in
            guard let self, let service else { return }
            if !next.query.isEmpty {
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
            }
            async let page = service.channelPage(providerID: next.providerID, query: next.query,
                                                  category: next.category,
                                                  favoritesOnly: next.favoritesOnly,
                                                  offset: 0, limit: Self.pageSize)
            async let count = service.channelCount(providerID: next.providerID, query: next.query,
                                                    category: next.category,
                                                    favoritesOnly: next.favoritesOnly)
            let (loaded, total) = await (page, count)
            guard !Task.isCancelled, self.identity == next,
                  service.selectedProviderID == next.providerID,
                  service.channelCatalogRevision == next.catalogRevision else { return }
            self.channels = loaded
            self.totalCount = total
            self.startOffset = 0
            self.hasMoreBefore = false
            self.hasMoreAfter = loaded.count < total
            self.loadedIdentity = next
            self.isFirstPagePending = false
            self.isLoading = false
        }
    }

    func loadPageIfNeeded(around channel: LiveTVChannel, service: any LiveTVChannelPageSource) {
        if channels.last?.id == channel.id, hasMoreAfter {
            loadNext(service: service)
        } else if channels.first?.id == channel.id, hasMoreBefore {
            loadPrevious(service: service)
        }
    }

    /// Repositions the bounded window around a stable channel identity. The store computes the
    /// channel's offset under the current filters, so restoration does not walk every preceding
    /// page and remains valid when a refreshed generation moves the channel.
    @discardableResult
    func restoreAnchor(channelID: String, service: any LiveTVChannelPageSource) async -> Bool {
        guard let identity else { return false }
        let expected = identity
        guard let anchorOffset = await service.channelOffset(
            providerID: identity.providerID, channelID: channelID, query: identity.query,
            category: identity.category, favoritesOnly: identity.favoritesOnly
        ) else { return false }
        let offset = max(0, anchorOffset - Self.pageSize / 2)
        let loaded = await service.channelPage(providerID: identity.providerID, query: identity.query,
                                               category: identity.category,
                                               favoritesOnly: identity.favoritesOnly,
                                               offset: offset, limit: Self.pageSize)
        guard !Task.isCancelled, self.identity == expected,
              service.selectedProviderID == expected.providerID,
              service.channelCatalogRevision == expected.catalogRevision,
              loaded.contains(where: { $0.id == channelID }) else { return false }
        channels = loaded
        startOffset = offset
        hasMoreBefore = offset > 0
        hasMoreAfter = offset + loaded.count < totalCount
        loadedIdentity = expected
        isFirstPagePending = false
        isLoading = false
        return true
    }

    private func loadNext(service: any LiveTVChannelPageSource) {
        guard hasMoreAfter, !isLoading, let identity, loadedIdentity == identity else { return }
        isLoading = true
        let offset = startOffset + channels.count
        request = Task { [weak self, weak service] in
            guard let self, let service else { return }
            let loaded = await service.channelPage(providerID: identity.providerID, query: identity.query,
                                                   category: identity.category,
                                                   favoritesOnly: identity.favoritesOnly,
                                                   offset: offset, limit: Self.pageSize)
            guard !Task.isCancelled, self.identity == identity,
                  service.selectedProviderID == identity.providerID,
                  service.channelCatalogRevision == identity.catalogRevision else { return }
            var known = Set(self.channels.map(\LiveTVChannel.id))
            self.channels.append(contentsOf: loaded.filter { known.insert($0.id).inserted })
            if self.channels.count > Self.maximumRetainedChannels {
                let removed = self.channels.count - Self.maximumRetainedChannels
                self.channels.removeFirst(removed)
                self.startOffset += removed
            }
            self.hasMoreBefore = self.startOffset > 0
            self.hasMoreAfter = self.startOffset + self.channels.count < self.totalCount && !loaded.isEmpty
            self.isLoading = false
        }
    }

    private func loadPrevious(service: any LiveTVChannelPageSource) {
        guard hasMoreBefore, !isLoading, let identity, loadedIdentity == identity else { return }
        isLoading = true
        let offset = max(0, startOffset - Self.pageSize)
        let limit = startOffset - offset
        request = Task { [weak self, weak service] in
            guard let self, let service else { return }
            let loaded = await service.channelPage(providerID: identity.providerID, query: identity.query,
                                                   category: identity.category,
                                                   favoritesOnly: identity.favoritesOnly,
                                                   offset: offset, limit: limit)
            guard !Task.isCancelled, self.identity == identity,
                  service.selectedProviderID == identity.providerID,
                  service.channelCatalogRevision == identity.catalogRevision else { return }
            var known = Set(self.channels.map(\LiveTVChannel.id))
            self.channels.insert(contentsOf: loaded.filter { known.insert($0.id).inserted }, at: 0)
            self.startOffset = offset
            if self.channels.count > Self.maximumRetainedChannels {
                self.channels.removeLast(self.channels.count - Self.maximumRetainedChannels)
            }
            self.hasMoreBefore = self.startOffset > 0 && !loaded.isEmpty
            self.hasMoreAfter = self.startOffset + self.channels.count < self.totalCount
            self.isLoading = false
        }
    }

    func cancel() {
        request?.cancel()
        request = nil
        // A first page that never published must be fetched again by the next identical reset.
        if isFirstPagePending {
            isFirstPagePending = false
            identity = loadedIdentity
        }
        isLoading = false
    }

    func waitForCurrentQuery() async {
        await request?.value
    }
}
#endif
